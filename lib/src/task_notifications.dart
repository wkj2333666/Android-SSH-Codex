import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'protocol/codex_remote_api.dart';
import 'protocol/user_input_request.dart';
import 'tasks/task_reducer.dart';
import 'tasks/task_turn_issue.dart';

enum TaskNotificationKind { completed, failed, limited, approval, userInput }

final class TaskNotificationEvent {
  const TaskNotificationEvent({
    required this.threadId,
    required this.kind,
    required this.title,
    required this.body,
  });

  final String threadId;
  final TaskNotificationKind kind;
  final String title;
  final String body;

  @override
  bool operator ==(Object other) =>
      other is TaskNotificationEvent &&
      other.threadId == threadId &&
      other.kind == kind &&
      other.title == title &&
      other.body == body;

  @override
  int get hashCode => Object.hash(threadId, kind, title, body);

  @override
  String toString() =>
      'TaskNotificationEvent($threadId, ${kind.name}, $title, $body)';
}

class TaskNotifications {
  TaskNotifications({MethodChannel? channel, bool? supportedOverride})
      : _channel = channel ?? TaskNotifications.channel,
        _supportedOverride = supportedOverride;

  static const channel = MethodChannel(
    'android_ssh_codex/thread_notifications',
  );

  final MethodChannel _channel;
  final bool? _supportedOverride;

  bool get supported =>
      _supportedOverride ??
      (!kIsWeb && defaultTargetPlatform == TargetPlatform.android);

  Future<bool> show(TaskNotificationEvent event) async {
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
      if (call.arguments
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

class TaskNotificationDetector {
  final _notifiedKeys = <String, Set<String>>{};
  final _activeRequestNotifications = <String>{};
  final _activeTurnNotifications = <String>{};
  int _fallbackSequence = 0;

  TaskNotificationEvent? onApprovalRequested(
    PendingApproval approval, {
    required String taskTitle,
    required String? activeTaskId,
    required bool viewingTasks,
    required bool inBackground,
  }) {
    final threadId = approval.threadId;
    if (threadId.trim().isEmpty ||
        !_recordKey(threadId, 'approval:${approval.requestId}') ||
        _isSuppressed(
          threadId,
          activeTaskId: activeTaskId,
          viewingTasks: viewingTasks,
          inBackground: inBackground,
        )) {
      return null;
    }
    _activeRequestNotifications.add(threadId);
    final title = _displayTitle(taskTitle, threadId);
    return TaskNotificationEvent(
      threadId: threadId,
      kind: TaskNotificationKind.approval,
      title: approval.title.trim().isEmpty
          ? 'Approval needed'
          : approval.title.trim(),
      body: _composeBody(title, approval.detail),
    );
  }

  TaskNotificationEvent? onUserInputRequested(
    UserInputRequest request, {
    required String taskTitle,
    required String? activeTaskId,
    required bool viewingTasks,
    required bool inBackground,
  }) {
    final threadId = request.threadId;
    if (threadId.trim().isEmpty ||
        !_recordKey(threadId, 'input:${request.id}') ||
        _isSuppressed(
          threadId,
          activeTaskId: activeTaskId,
          viewingTasks: viewingTasks,
          inBackground: inBackground,
        )) {
      return null;
    }
    _activeRequestNotifications.add(threadId);
    return TaskNotificationEvent(
      threadId: threadId,
      kind: TaskNotificationKind.userInput,
      title: 'Input needed',
      body: _composeBody(
        _displayTitle(taskTitle, threadId),
        request.questions.first.question,
      ),
    );
  }

  TaskNotificationEvent? onTurnCompleted({
    required String threadId,
    required TaskStatus status,
    required String taskTitle,
    String? turnId,
    TaskTurnIssue? issue,
    required String? activeTaskId,
    required bool viewingTasks,
    required bool inBackground,
  }) {
    if (status != TaskStatus.completed && status != TaskStatus.failed) {
      return null;
    }
    final failed = status == TaskStatus.failed;
    return _onTurnEnded(
      threadId: threadId,
      taskTitle: taskTitle,
      turnId: failed ? issue?.turnId ?? turnId : turnId,
      failed: failed,
      issue: failed ? issue : null,
      activeTaskId: activeTaskId,
      viewingTasks: viewingTasks,
      inBackground: inBackground,
    );
  }

  TaskNotificationEvent? onTurnIssue({
    required String threadId,
    required TaskTurnIssue issue,
    required String taskTitle,
    required String? activeTaskId,
    required bool viewingTasks,
    required bool inBackground,
  }) =>
      _onTurnEnded(
        threadId: threadId,
        taskTitle: taskTitle,
        turnId: issue.turnId,
        failed: true,
        issue: issue,
        activeTaskId: activeTaskId,
        viewingTasks: viewingTasks,
        inBackground: inBackground,
      );

  TaskNotificationEvent? _onTurnEnded({
    required String threadId,
    required String taskTitle,
    required String? turnId,
    required bool failed,
    required TaskTurnIssue? issue,
    required String? activeTaskId,
    required bool viewingTasks,
    required bool inBackground,
  }) {
    if (threadId.trim().isEmpty) return null;
    final prefix = failed ? 'fail' : 'done';
    final id =
        turnId != null && turnId.isNotEmpty ? turnId : ++_fallbackSequence;
    if (!_recordKey(threadId, '$prefix:$id') ||
        _isSuppressed(
          threadId,
          activeTaskId: activeTaskId,
          viewingTasks: viewingTasks,
          inBackground: inBackground,
        )) {
      return null;
    }
    final code = issue?.code?.toLowerCase() ?? '';
    final limited = code.contains('usagelimit') || code.contains('usage_limit');
    final kind = limited
        ? TaskNotificationKind.limited
        : failed
            ? TaskNotificationKind.failed
            : TaskNotificationKind.completed;
    return _trackTurnNotification(
      threadId,
      kind,
      _composeBody(_displayTitle(taskTitle, threadId), issue?.message),
    );
  }

  ({List<TaskNotificationEvent> notify, List<String> cancelThreadIds})
      onTasksRefreshed({
    required Map<String, TaskRecord> previous,
    required Map<String, TaskRecord> next,
    required bool initialized,
    required String? activeTaskId,
    required bool viewingTasks,
    required bool inBackground,
  }) {
    final cancelThreadIds = <String>[];
    for (final id in {
      ..._activeRequestNotifications,
      ..._activeTurnNotifications,
    }) {
      if (!next.containsKey(id)) {
        markDismissed(id);
        cancelThreadIds.add(id);
      }
    }
    if (!initialized) {
      return (notify: const [], cancelThreadIds: cancelThreadIds);
    }

    final notify = <TaskNotificationEvent>[];
    for (final MapEntry(key: id, value: task) in next.entries) {
      if (previous[id]?.status != TaskStatus.running) continue;
      final kind = switch (task.status) {
        TaskStatus.completed => TaskNotificationKind.completed,
        TaskStatus.failed => TaskNotificationKind.failed,
        _ => null,
      };
      if (kind == null) continue;
      final stamp = task.updatedAt.toUtc().toIso8601String();
      if (_recordKey(id, 'refresh-${task.status.name}:$stamp') &&
          !_isSuppressed(
            id,
            activeTaskId: activeTaskId,
            viewingTasks: viewingTasks,
            inBackground: inBackground,
          )) {
        notify.add(
          _trackTurnNotification(id, kind, _displayTitle(task.title, id)),
        );
      }
    }
    return (notify: notify, cancelThreadIds: cancelThreadIds);
  }

  bool onRequestsRemaining(
    String threadId, {
    required bool hasPendingRequests,
  }) =>
      !hasPendingRequests &&
      _activeRequestNotifications.remove(threadId) &&
      !_activeTurnNotifications.contains(threadId);

  bool onTurnStarted(String threadId) =>
      _activeTurnNotifications.remove(threadId) &&
      !_activeRequestNotifications.contains(threadId);

  bool onTaskViewed(String threadId) {
    final hadTurnNotification = _activeTurnNotifications.remove(threadId);
    final hadRequestNotification = _activeRequestNotifications.remove(threadId);
    return hadTurnNotification || hadRequestNotification;
  }

  void markDismissed(String threadId) => onTaskViewed(threadId);

  List<String> takeAllActiveNotificationThreadIds() {
    final ids = {..._activeRequestNotifications, ..._activeTurnNotifications};
    _activeRequestNotifications.clear();
    _activeTurnNotifications.clear();
    return ids.toList();
  }

  void reset() {
    _notifiedKeys.clear();
    _activeRequestNotifications.clear();
    _activeTurnNotifications.clear();
    _fallbackSequence = 0;
  }

  TaskNotificationEvent _trackTurnNotification(
    String threadId,
    TaskNotificationKind kind,
    String body,
  ) {
    _activeTurnNotifications.add(threadId);
    return TaskNotificationEvent(
      threadId: threadId,
      kind: kind,
      title: switch (kind) {
        TaskNotificationKind.completed => 'Task completed',
        TaskNotificationKind.limited => 'Usage limit reached',
        _ => 'Task failed',
      },
      body: body,
    );
  }

  bool _recordKey(String threadId, String key) =>
      _notifiedKeys.putIfAbsent(threadId, () => {}).add(key);

  bool _isSuppressed(
    String threadId, {
    required String? activeTaskId,
    required bool viewingTasks,
    required bool inBackground,
  }) =>
      !inBackground && viewingTasks && activeTaskId == threadId;

  String _displayTitle(String taskTitle, String threadId) =>
      taskTitle.trim().isEmpty ? 'Task $threadId' : taskTitle.trim();

  String _composeBody(String title, String? detail) {
    final text = detail?.trim();
    return text == null || text.isEmpty || text == title
        ? title
        : '$title · $text';
  }
}
