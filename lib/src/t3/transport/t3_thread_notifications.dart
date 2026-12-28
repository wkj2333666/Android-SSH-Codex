import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../model/t3_shell_models.dart';
import '../model/t3_thread_models.dart';
import '../model/t3_turn_item.dart';
import '../state/t3_shell_reducer.dart';

enum T3NotificationKind {
  completed,
  failed,
  limited,
  approval,
  userInput,
  secretRequest,
  feedbackRequest,
  linkRequest,
  handoffRequest,
}

final class T3ThreadNotificationEvent {
  const T3ThreadNotificationEvent({
    required this.threadId,
    required this.kind,
    required this.title,
    required this.body,
  });

  final String threadId;
  final T3NotificationKind kind;
  final String title;
  final String body;

  @override
  bool operator ==(Object other) =>
      other is T3ThreadNotificationEvent &&
      other.threadId == threadId &&
      other.kind == kind &&
      other.title == title &&
      other.body == body;

  @override
  int get hashCode => Object.hash(threadId, kind, title, body);

  @override
  String toString() =>
      'T3ThreadNotificationEvent($threadId, ${kind.name}, $title, $body)';
}

class T3ThreadNotifications {
  T3ThreadNotifications({MethodChannel? channel, bool? supportedOverride})
      : _channel = channel ?? T3ThreadNotifications.channel,
        _supportedOverride = supportedOverride;

  static const channel = MethodChannel(
    'android_ssh_codex/thread_notifications',
  );

  final MethodChannel _channel;
  final bool? _supportedOverride;

  bool get supported =>
      _supportedOverride ??
      (!kIsWeb && defaultTargetPlatform == TargetPlatform.android);

  Future<bool> show(T3ThreadNotificationEvent event) async {
    if (!supported) return false;
    final result = await _channel.invokeMethod<bool>('show', {
      'threadId': event.threadId,
      'title': event.title,
      'body': event.body,
      'category': event.kind.name,
    });
    return result == true;
  }

  Future<void> cancel(String threadId) async {
    if (!supported) return;
    await _channel.invokeMethod<void>('cancel', {'threadId': threadId});
  }

  Future<void> attachOpenHandler(
    void Function(String threadId) onOpenThread,
  ) async {
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'openThread') return;
      final arguments = call.arguments;
      if (arguments
          case {
            'threadId': final String threadId,
          } when threadId.isNotEmpty) {
        onOpenThread(threadId);
      }
    });
    if (!supported) return;
    final pending = await _channel.invokeMethod<String>('consumePendingThread');
    if (pending != null && pending.isNotEmpty) onOpenThread(pending);
  }

  void detachOpenHandler() => _channel.setMethodCallHandler(null);
}

class T3NotificationDetector {
  final _notifiedKeys = <String, Set<String>>{};
  final _activeShellNotifications = <String>{};
  final _activeItemNotifications = <String>{};

  ({List<T3ThreadNotificationEvent> notify, List<String> cancelThreadIds})
      onShellTransition({
    required T3ShellState previous,
    required T3ShellState next,
    required String? activeThreadId,
    required bool inBackground,
  }) {
    final cancelThreadIds = <String>[];
    // Android shares a single notification slot between both sources.
    for (final id in {
      ..._activeShellNotifications,
      ..._activeItemNotifications,
    }) {
      final thread = next.threads[id];
      if (thread == null) {
        markDismissed(id);
        cancelThreadIds.add(id);
      } else if (!thread.unread &&
          !thread.hasUnreadFailure &&
          thread.pendingRequestId == null &&
          _activeShellNotifications.remove(id) &&
          !_activeItemNotifications.contains(id)) {
        cancelThreadIds.add(id);
      }
    }
    if (!previous.isSynchronized || !next.isSynchronized) {
      return (notify: const [], cancelThreadIds: cancelThreadIds);
    }

    final notify = <T3ThreadNotificationEvent>[];
    for (final thread in next.threads.values) {
      final prev = previous.threads[thread.id];
      final suppressed = !inBackground && activeThreadId == thread.id;
      final requestId = thread.pendingRequestId;
      final String key;
      final T3NotificationKind kind;
      final String title;
      if (requestId != null && requestId != prev?.pendingRequestId) {
        final approval = thread.pendingRequestKind == 'approval';
        key = 'req:$requestId';
        kind = approval
            ? T3NotificationKind.approval
            : T3NotificationKind.userInput;
        title = approval ? 'Approval needed' : 'Input needed';
      } else if (thread.isListed &&
          thread.hasUnreadFailure &&
          prev?.hasUnreadFailure != true) {
        final stamp = (thread.latestRunCompletedAt ??
                thread.latestRunStartedAt ??
                thread.latestRunRequestedAt ??
                thread.updatedAt)
            .toIso8601String();
        final limited = thread.lastErrorClass == 'usage_limit';
        key = 'fail:$stamp';
        kind = limited ? T3NotificationKind.limited : T3NotificationKind.failed;
        title = limited ? 'Usage limit reached' : 'Thread failed';
      } else if (thread.isListed &&
          thread.displayStatus == T3ThreadDisplayStatus.done &&
          prev?.displayStatus != T3ThreadDisplayStatus.done) {
        final stamp =
            (thread.latestRunCompletedAt ?? thread.updatedAt).toIso8601String();
        key = 'done:$stamp';
        kind = T3NotificationKind.completed;
        title = 'Thread completed';
      } else {
        continue;
      }
      if (_recordKey(thread.id, key) && !suppressed) {
        notify.add(
          T3ThreadNotificationEvent(
            threadId: thread.id,
            kind: kind,
            title: title,
            body: thread.title,
          ),
        );
        _activeShellNotifications.add(thread.id);
      }
    }
    return (notify: notify, cancelThreadIds: cancelThreadIds);
  }

  ({List<T3ThreadNotificationEvent> notify, List<String> cancelThreadIds})
      onActiveThreadTransition({
    required T3ThreadStreamState previous,
    required T3ThreadStreamState next,
    required bool inBackground,
  }) {
    final before = previous.projection;
    final after = next.projection;
    if (before == null ||
        after == null ||
        before.thread.id != after.thread.id ||
        (!inBackground &&
            !_activeItemNotifications.contains(after.thread.id))) {
      return (notify: const [], cancelThreadIds: const []);
    }

    final thread = after.thread;
    final previouslyPending = {
      for (final item in before.turnItems)
        if (_pendingKind(item) != null) item.id,
    };
    final notify = <T3ThreadNotificationEvent>[];
    var hasPending = false;
    for (final item in after.turnItems) {
      final kind = _pendingKind(item);
      if (kind == null) continue;
      hasPending = true;
      if (!inBackground ||
          previouslyPending.contains(item.id) ||
          !_recordKey(thread.id, 'item:${item.id}')) {
        continue;
      }

      notify.add(
        T3ThreadNotificationEvent(
          threadId: thread.id,
          kind: kind,
          title: switch (kind) {
            T3NotificationKind.linkRequest ||
            T3NotificationKind.handoffRequest =>
              'Action needed',
            _ => 'Input needed',
          },
          body: item is T3SecretRequestItem
              ? '${thread.title} · ${item.label}'
              : thread.title,
        ),
      );
      _activeItemNotifications.add(thread.id);
    }
    final cancel = !hasPending &&
        _activeItemNotifications.remove(thread.id) &&
        !_activeShellNotifications.contains(thread.id);
    return (notify: notify, cancelThreadIds: cancel ? [thread.id] : const []);
  }

  static T3NotificationKind? _pendingKind(T3TurnItem item) => switch (item) {
        T3SecretRequestItem(secretStatus: 'pending') =>
          T3NotificationKind.secretRequest,
        T3FeedbackRequestItem(feedbackStatus: 'pending') =>
          T3NotificationKind.feedbackRequest,
        T3LinkRequestItem(linkStatus: 'pending') =>
          T3NotificationKind.linkRequest,
        T3HandoffRequestItem(handoffStatus: 'pending') =>
          T3NotificationKind.handoffRequest,
        _ => null,
      };

  bool _recordKey(String threadId, String key) =>
      _notifiedKeys.putIfAbsent(threadId, () => {}).add(key);

  void markDismissed(String threadId) {
    _activeShellNotifications.remove(threadId);
    _activeItemNotifications.remove(threadId);
  }

  void reset() {
    _notifiedKeys.clear();
    _activeShellNotifications.clear();
    _activeItemNotifications.clear();
  }
}
