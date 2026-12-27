import 'package:android_ssh_codex/src/t3/model/t3_shell_models.dart';
import 'package:android_ssh_codex/src/t3/model/t3_thread_models.dart';
import 'package:android_ssh_codex/src/t3/model/t3_turn_item.dart';
import 'package:android_ssh_codex/src/t3/state/t3_shell_reducer.dart';
import 'package:android_ssh_codex/src/t3/transport/t3_thread_notifications.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _threadId = 'thread-1';
const _threadTitle = 'Build report';
const _completedAt = '2026-12-02T07:45:00.000Z';
const _earlier = '2026-12-02T07:00:00.000Z';
const _later = '2026-12-02T08:00:00.000Z';

T3ThreadShell _thread([Map<String, Object?> changes = const {}]) =>
    T3ThreadShell.fromJson({
      'id': _threadId,
      'title': _threadTitle,
      'projectId': 'project-1',
      'providerInstanceId': 'codex',
      'modelSelection': {'instanceId': 'codex', 'model': 'gpt-6.2-sol'},
      'runtimeMode': 'approval-required',
      'interactionMode': 'default',
      'createdAt': _earlier,
      'updatedAt': _completedAt,
      'branch': null,
      'worktreePath': null,
      'archivedAt': null,
      'settledAt': null,
      'status': 'running',
      'lastVisitedAt': _earlier,
      'pendingRuntimeRequest': null,
      'latestVisibleMessage': null,
      ...changes,
    });

const _done = {'status': 'completed', 'latestRunCompletedAt': _completedAt};
const _subagent = {
  'lineage': {'relationshipToParent': 'subagent', 'parentThreadId': 'parent'},
};

Map<String, Object?> _request(String id, String kind) => {
      'pendingRuntimeRequest': {
        'id': id,
        'kind': kind,
        'createdAt': _completedAt
      },
    };

T3ShellState _shell(List<T3ThreadShell> threads, {bool synchronized = true}) =>
    T3ShellState(
      threads: {for (final thread in threads) thread.id: thread},
      isSynchronized: synchronized,
    );

T3ThreadStreamState _projection(
  List<T3TurnItem> items, {
  String id = _threadId,
}) =>
    T3ThreadStreamState(
      projection:
          T3ThreadProjection(thread: _thread({'id': id}), turnItems: items),
    );

T3TurnItem _item(String type, Map<String, Object?> fields) =>
    T3TurnItem.fromJson({
      'id': '$type-1',
      'threadId': _threadId,
      'type': type,
      'runId': null,
      'nodeId': null,
      'ordinal': 0,
      'status': 'completed',
      'title': null,
      'startedAt': _earlier,
      'completedAt': _completedAt,
      'updatedAt': _completedAt,
      ...fields,
    });

T3ThreadNotificationEvent _event(
  T3NotificationKind kind,
  String title, {
  String body = _threadTitle,
}) =>
    T3ThreadNotificationEvent(
      threadId: _threadId,
      kind: kind,
      title: title,
      body: body,
    );

void main() {
  group('T3NotificationDetector', () {
    late T3NotificationDetector detector;
    late T3ShellState running;
    late T3ShellState done;
    final completed = _event(T3NotificationKind.completed, 'Thread completed');

    setUp(() {
      detector = T3NotificationDetector();
      running = _shell([_thread()]);
      done = _shell([_thread(_done)]);
    });

    ({List<T3ThreadNotificationEvent> notify, List<String> cancelThreadIds})
        transition(
      T3ShellState previous,
      T3ShellState next, {
      String? activeThreadId,
      bool inBackground = true,
    }) =>
            detector.onShellTransition(
              previous: previous,
              next: next,
              activeThreadId: activeThreadId,
              inBackground: inBackground,
            );

    test(
      'suppresses initial and reconnect snapshots through synchronization',
      () {
        final snapshot = _shell([_thread(_done)], synchronized: false);
        expect(transition(T3ShellState(), snapshot).notify, isEmpty);
        expect(transition(snapshot, done).notify, isEmpty);
        expect(transition(running, snapshot).notify, isEmpty);
        expect(transition(snapshot, done).notify, isEmpty);
        expect(transition(done, done).notify, isEmpty);
        expect(transition(running, done).notify, [completed]);
      },
    );

    test('notifies for a live Done transition', () {
      final result = transition(running, done);
      expect(result.notify, [completed]);
      expect(result.cancelThreadIds, isEmpty);
    });

    test('excludes interrupted, cancelled, and quiet runs', () {
      for (final change in [
        {'status': 'interrupted'},
        {'status': 'cancelled'},
        {'latestRunQuiet': true},
      ]) {
        final next = _shell([
          _thread({..._done, ...change}),
        ]);
        expect(transition(running, next).notify, isEmpty, reason: '$change');
      }
    });

    test(
      'ignores subagent completion and failure, and notifies for requests',
      () {
        final subagent = _shell([_thread(_subagent)]);
        final finished = _shell([
          _thread({..._subagent, ..._done}),
        ]);
        final failed = _shell([
          _thread({..._subagent, 'status': 'failed'}),
        ]);
        final approval = _shell([
          _thread({..._subagent, ..._request('req-1', 'approval')}),
        ]);
        final input = _shell([
          _thread({..._subagent, ..._request('req-2', 'user_input')}),
        ]);
        expect(transition(subagent, finished).notify, isEmpty);
        expect(transition(subagent, failed).notify, isEmpty);
        expect(transition(subagent, approval).notify, [
          _event(T3NotificationKind.approval, 'Approval needed'),
        ]);
        expect(transition(approval, input).notify, [
          _event(T3NotificationKind.userInput, 'Input needed'),
        ]);
      },
    );

    test('distinguishes unread failures and usage limits', () {
      final failed = _shell([
        _thread({..._done, 'status': 'failed'}),
      ]);
      final limited = _shell([
        _thread({
          ..._done,
          'status': 'failed',
          'lastErrorClass': 'usage_limit',
          'latestRunCompletedAt': _later,
        }),
      ]);
      expect(transition(running, failed).notify, [
        _event(T3NotificationKind.failed, 'Thread failed'),
      ]);
      expect(transition(failed, limited).notify, isEmpty);
      expect(transition(running, limited).notify, [
        _event(T3NotificationKind.limited, 'Usage limit reached'),
      ]);
    });

    test(
      'prioritizes a new runtime request over a simultaneous unread failure',
      () {
        final next = _shell([
          _thread({
            ..._done,
            'status': 'failed',
            ..._request('req-1', 'approval'),
          }),
        ]);
        expect(transition(running, next).notify, [
          _event(T3NotificationKind.approval, 'Approval needed'),
        ]);
        expect(transition(running, next).notify, isEmpty);
      },
    );

    test(
      'suppresses the foreground active thread and still records its key',
      () {
        expect(
          transition(
            running,
            done,
            activeThreadId: _threadId,
            inBackground: false,
          ).notify,
          isEmpty,
        );
        expect(
          transition(running, done, activeThreadId: _threadId).notify,
          isEmpty,
        );
        expect(transition(done, _shell([])).cancelThreadIds, isEmpty);
      },
    );

    test(
      'notifies the background active thread and foreground other threads',
      () {
        expect(transition(running, done, activeThreadId: _threadId).notify, [
          completed,
        ]);
        detector.reset();
        expect(
          transition(
            running,
            done,
            activeThreadId: 'other',
            inBackground: false,
          ).notify,
          [completed],
        );
      },
    );

    test(
      'deduplicates repeated completions and allows a new completion stamp',
      () {
        expect(transition(running, done).notify, [completed]);
        expect(transition(done, done).notify, isEmpty);
        expect(transition(running, done).notify, isEmpty);
        final nextRun = _shell([
          _thread({..._done, 'latestRunCompletedAt': _later}),
        ]);
        expect(transition(running, nextRun).notify, [completed]);
      },
    );

    test(
      'dismisses when the thread becomes read or is removed during reconnect',
      () {
        final read = _shell([
          _thread({..._done, 'lastVisitedAt': _later}),
        ], synchronized: false);
        final missing = _shell([], synchronized: false);

        for (final snapshot in [read, missing]) {
          detector.reset();
          expect(transition(running, done).notify, [completed]);
          final result = transition(done, snapshot);
          expect(result.notify, isEmpty);
          expect(result.cancelThreadIds, [_threadId]);
          expect(transition(snapshot, snapshot).cancelThreadIds, isEmpty);
        }
      },
    );

    test(
      'keeps a read thread notification until its pending request clears',
      () {
        final request = _shell([_thread(_request('req-1', 'user_input'))]);
        expect(transition(running, request).notify, [
          _event(T3NotificationKind.userInput, 'Input needed'),
        ]);
        expect(transition(request, request).cancelThreadIds, isEmpty);
        expect(transition(request, running).cancelThreadIds, [_threadId]);
      },
    );

    test(
      'markDismissed clears active status and reset also clears dedup keys',
      () {
        final missing = _shell([]);
        expect(transition(running, done).notify, [completed]);
        detector.markDismissed(_threadId);
        expect(transition(done, missing).cancelThreadIds, isEmpty);
        expect(transition(running, done).notify, isEmpty);

        detector.reset();
        expect(transition(running, done).notify, [completed]);
        detector.reset();
        expect(transition(done, missing).cancelThreadIds, isEmpty);
        expect(transition(running, done).notify, [completed]);
      },
    );

    test(
      'notifies once for each newly pending interactive card in the background',
      () {
        final secret = _item('secret_request', {
          'label': 'Credential',
          'reason': 'Connect an account',
          'secretStatus': 'pending',
        });
        final savedSecret = _item('secret_request', {
          'label': 'Credential',
          'reason': 'Connect an account',
          'secretStatus': 'saved',
        });
        final feedback = _item('feedback_request', {
          'preview': {
            'kind': 'bug',
            'subject': 'Send failed',
            'expected': 'Message arrives',
            'actual': 'Connection closed',
            'workaround': '',
          },
          'feedbackStatus': 'pending',
        });
        final link = _item('link_request', {
          'reason': 'Link an environment',
          'linkStatus': 'pending',
        });
        final handoff = _item('handoff_request', {'handoffStatus': 'pending'});
        final resolvedLink = _item('link_request', {
          'id': 'resolved-link',
          'reason': 'Link another environment',
          'linkStatus': 'linked',
        });
        final previous = _projection([savedSecret]);
        final next = _projection([
          secret,
          feedback,
          link,
          handoff,
          resolvedLink,
        ]);
        ({List<T3ThreadNotificationEvent> notify, List<String> cancelThreadIds})
            detect(
          T3ThreadStreamState before,
          T3ThreadStreamState after, {
          bool inBackground = true,
        }) =>
                detector.onActiveThreadTransition(
                  previous: before,
                  next: after,
                  inBackground: inBackground,
                );

        expect(detect(previous, next, inBackground: false).notify, isEmpty);
        expect(detect(const T3ThreadStreamState(), next).notify, isEmpty);
        expect(detect(previous, const T3ThreadStreamState()).notify, isEmpty);
        expect(detect(_projection([], id: 'other'), next).notify, isEmpty);
        expect(detect(next, next).notify, isEmpty);
        expect(detect(previous, next).notify, [
          _event(
            T3NotificationKind.secretRequest,
            'Input needed',
            body: '$_threadTitle · Credential',
          ),
          _event(T3NotificationKind.feedbackRequest, 'Input needed'),
          _event(T3NotificationKind.linkRequest, 'Action needed'),
          _event(T3NotificationKind.handoffRequest, 'Action needed'),
        ]);
        expect(detect(previous, next).notify, isEmpty);
        expect(detect(next, _projection([feedback])).cancelThreadIds, isEmpty);
        expect(transition(running, _shell([])).cancelThreadIds, [_threadId]);
      },
    );

    test('keeps a background secret alert until the request is answered', () {
      final approval = _shell([_thread(_request('approval-1', 'approval'))]);
      expect(
        transition(running, approval).notify.single.kind,
        T3NotificationKind.approval,
      );

      final fields = {'label': 'Credential', 'reason': 'Connect an account'};
      final pending = _projection([
        _item('secret_request', {...fields, 'secretStatus': 'pending'}),
      ]);
      final shown = detector.onActiveThreadTransition(
        previous: _projection([]),
        next: pending,
        inBackground: true,
      );
      expect(shown.notify.single.kind, T3NotificationKind.secretRequest);
      expect(transition(approval, running).cancelThreadIds, isEmpty);
      expect(transition(running, running).cancelThreadIds, isEmpty);

      final answered = detector.onActiveThreadTransition(
        previous: pending,
        next: _projection([
          _item('secret_request', {...fields, 'secretStatus': 'saved'}),
        ]),
        inBackground: true,
      );
      expect(answered.notify, isEmpty);
      expect(answered.cancelThreadIds, [_threadId]);
      expect(transition(running, _shell([])).cancelThreadIds, isEmpty);
    });
  });

  group('T3ThreadNotifications', () {
    final messenger =
        TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
    const channel = MethodChannel('test/thread_notifications');
    late T3ThreadNotifications notifications;

    setUp(() {
      notifications = T3ThreadNotifications(
        channel: channel,
        supportedOverride: true,
      );
    });

    tearDown(() {
      notifications.detachOpenHandler();
      messenger.setMockMethodCallHandler(channel, null);
    });

    test(
      'show sends the event payload and returns the native result',
      () async {
        bool? result = true;
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'show');
          expect(call.arguments, {
            'threadId': _threadId,
            'title': 'Input needed',
            'body': _threadTitle,
            'category': 'secretRequest',
          });
          return result;
        });
        final event = _event(T3NotificationKind.secretRequest, 'Input needed');
        expect(await notifications.show(event), isTrue);
        result = false;
        expect(await notifications.show(event), isFalse);
        result = null;
        expect(await notifications.show(event), isFalse);
      },
    );

    test('cancel sends the thread ID on the default channel', () async {
      const defaultChannel = T3ThreadNotifications.channel;
      expect(defaultChannel.name, 'android_ssh_codex/thread_notifications');
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(defaultChannel, (call) async {
        calls.add(call);
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(defaultChannel, null),
      );

      await T3ThreadNotifications(supportedOverride: true).cancel(_threadId);
      expect(calls.single.method, 'cancel');
      expect(calls.single.arguments, {'threadId': _threadId});
    });

    test('forwards the buffered and live thread IDs until detached', () async {
      String? pending = 'buffered';
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'consumePendingThread');
        expect(call.arguments, isNull);
        return pending;
      });
      Future<void> receive(String method, Object? arguments) async {
        await messenger.handlePlatformMessage(
          channel.name,
          channel.codec.encodeMethodCall(MethodCall(method, arguments)),
          null,
        );
      }

      final opened = <String>[];
      await notifications.attachOpenHandler(opened.add);
      expect(opened, ['buffered']);
      await receive('openThread', {'threadId': 'live'});
      await receive('openThread', {'threadId': ''});
      await receive('openThread', {'threadId': 42});
      await receive('openThread', 'invalid arguments');
      await receive('other', {'threadId': 'ignored'});
      notifications.detachOpenHandler();
      await receive('openThread', {'threadId': 'detached'});
      pending = '';
      await notifications.attachOpenHandler(opened.add);
      expect(opened, ['buffered', 'live']);
    });

    test('has no outgoing channel calls on non-Android platforms', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      notifications = T3ThreadNotifications(channel: channel);
      messenger.setMockMethodCallHandler(channel, (call) async {
        fail('Unexpected platform call: ${call.method}');
      });

      expect(notifications.supported, isFalse);
      expect(
        await notifications.show(_event(T3NotificationKind.completed, 'Done')),
        isFalse,
      );
      await notifications.cancel(_threadId);
      await notifications.attachOpenHandler(
        (id) => fail('Unexpected open: $id'),
      );
    });
  });
}
