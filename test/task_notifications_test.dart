import 'dart:async';
import 'dart:convert';

import 'package:android_ssh_codex/src/app.dart';
import 'package:android_ssh_codex/src/app_controller.dart';
import 'package:android_ssh_codex/src/connection_keep_alive.dart';
import 'package:android_ssh_codex/src/diagnostics.dart';
import 'package:android_ssh_codex/src/profiles/host_profile.dart';
import 'package:android_ssh_codex/src/profiles/profile_store.dart';
import 'package:android_ssh_codex/src/protocol/codex_remote_api.dart';
import 'package:android_ssh_codex/src/protocol/json_rpc_client.dart';
import 'package:android_ssh_codex/src/protocol/rpc_transport.dart';
import 'package:android_ssh_codex/src/protocol/user_input_request.dart';
import 'package:android_ssh_codex/src/task_notifications.dart';
import 'package:android_ssh_codex/src/tasks/task_reducer.dart';
import 'package:android_ssh_codex/src/tasks/task_turn_issue.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

const _task = 'task';
const _other = 'other';
const _title = 'Build report';
const _approvalMethod = 'item/commandExecution/requestApproval';
const _inputMethod = 'item/tool/requestUserInput';
const _question = 'Which report format?';

const _completed = TaskNotificationEvent(
  threadId: _task,
  kind: TaskNotificationKind.completed,
  title: 'Task completed',
  body: _title,
);
const _failed = TaskNotificationEvent(
  threadId: _task,
  kind: TaskNotificationKind.failed,
  title: 'Task failed',
  body: _title,
);
const _limited = TaskNotificationEvent(
  threadId: _task,
  kind: TaskNotificationKind.limited,
  title: 'Usage limit reached',
  body: '$_title · Try again tomorrow',
);
const _approval = TaskNotificationEvent(
  threadId: _task,
  kind: TaskNotificationKind.approval,
  title: 'Approve command',
  body: '$_title · dart format',
);
const _input = TaskNotificationEvent(
  threadId: _task,
  kind: TaskNotificationKind.userInput,
  title: 'Input needed',
  body: '$_title · $_question',
);
const _limitIssue = TaskTurnIssue(
  turnId: 'limited',
  message: ' Try again tomorrow ',
  code: 'UsageLimitExceeded',
);
const _approvalParams = {
  'threadId': _task,
  'command': ['dart', 'format'],
};
const _inputParams = {
  'threadId': _task,
  'turnId': 'current',
  'questions': [
    {'id': 'format', 'header': 'Format', 'question': _question},
  ],
};

TaskSnapshot _snapshot(String id, {TaskStatus status = TaskStatus.completed}) =>
    TaskSnapshot(
      id: id,
      title: id == _task ? _title : 'Other report',
      status: status,
      cwd: '',
      updatedAt: DateTime.utc(2026),
      items: const [],
    );

Map<String, Object?> _taskJson(String id, [String status = 'completed']) => {
      'id': id,
      'name': _snapshot(id).title,
      'status': {'type': status},
      'updatedAt': '2026-12-02T10:00:00Z',
    };

TaskRecord _record(String id, TaskStatus status) =>
    TaskRecord.placeholder(id, 0).copyWith(
      title: _snapshot(id).title,
      status: status,
      updatedAt: DateTime.utc(2026),
    );

final class _RecordingNotifications extends TaskNotifications {
  final shown = <TaskNotificationEvent>[];
  final cancelled = <String>[];
  bool failCalls = false;

  @override
  Future<bool> show(TaskNotificationEvent event) async {
    if (failCalls) throw PlatformException(code: 'SHOW_FAILED');
    shown.add(event);
    return true;
  }

  @override
  Future<void> cancel(String threadId) async {
    if (failCalls) throw PlatformException(code: 'CANCEL_FAILED');
    cancelled.add(threadId);
  }
}

final class _Server implements RpcTransport {
  final _incoming = StreamController<String>();
  final requests = <Map<String, dynamic>>[];
  final responses = <Map<String, dynamic>>[];
  final initializeRequested = Completer<int>();
  bool deferInitialize = false;
  List<Map<String, Object?>> tasks = [_taskJson(_task), _taskJson(_other)];
  String? nextCursor;

  @override
  Stream<String> get messages => _incoming.stream;

  @override
  void send(String message) {
    final call = jsonDecode(message) as Map<String, dynamic>;
    if (!call.containsKey('method')) {
      responses.add(call);
      return;
    }
    requests.add(call);
    final id = call['id'] as int?;
    if (id == null) return;
    if (call['method'] == 'initialize') {
      initializeRequested.complete(id);
      if (deferInitialize) return;
    }
    final result = switch (call['method']) {
      'thread/list' when call['params']['cursor'] == null => {
          'data': tasks,
          'nextCursor': nextCursor
        },
      'thread/list' => {
          'data': [_taskJson(_other)]
        },
      'thread/read' => {
          'thread': {
            'status': {'type': 'notLoaded'},
          },
        },
      _ => <String, Object?>{},
    };
    reply(id, result);
  }

  void reply(int id, Map<String, Object?> result) =>
      _incoming.add(jsonEncode({'id': id, 'result': result}));

  void request(String id, String method, Map<String, Object?> params) =>
      _incoming.add(jsonEncode({'id': id, 'method': method, 'params': params}));

  void notify(String method, Map<String, Object?> params) =>
      _incoming.add(jsonEncode({'method': method, 'params': params}));

  void turn(String method, String status, String id,
      {String threadId = _task}) {
    notify(method, {
      'threadId': threadId,
      'turn': {'id': id, 'status': status},
    });
  }

  void resolve(String id) =>
      notify('serverRequest/resolved', {'threadId': _task, 'requestId': id});

  void limit({bool willRetry = false}) {
    notify('error', {
      'threadId': _task,
      'turnId': 'limited',
      'willRetry': willRetry,
      'error': {
        'message': 'Try again tomorrow',
        'codexErrorInfo': {'usage_limit_exceeded': {}},
      },
    });
  }

  @override
  Future<void> close() async {
    if (!_incoming.isClosed) await _incoming.close();
  }
}

final _host = HostProfile(
  id: 'host',
  label: 'Host',
  hostName: 'host.example.test',
  user: 'codex',
  port: 22,
);
final _otherHost = HostProfile(
  id: 'other-host',
  label: 'Other host',
  hostName: 'other.example.test',
  user: 'codex',
  port: 22,
);

Future<MemoryProfileStore> _storeWithHosts() async {
  final store = MemoryProfileStore();
  await store.writeProfile(_host, const HostSecret());
  await store.writeProfile(_otherHost, const HostSecret());
  return store;
}

AppController _connected(
  _Server server,
  TaskNotifications notifications, {
  List<TaskSnapshot>? cachedTasks,
}) =>
    AppController.connectedForTesting(
      rpc: JsonRpcClient(server)..start(),
      cachedTasks: cachedTasks ?? [_snapshot(_task), _snapshot(_other)],
      notifications: notifications,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = TaskNotifications.channel;

  Future<void> receiveOpen(Object? arguments, {String method = 'openThread'}) =>
      messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(MethodCall(method, arguments)),
        null,
      );

  group('TaskNotifications channel', () {
    final notifications = TaskNotifications(supportedOverride: true);

    tearDown(() {
      notifications.detachOpenHandler();
      messenger.setMockMethodCallHandler(channel, null);
    });

    test('shows and cancels on the shared Android channel', () async {
      expect(channel.name, 'android_ssh_codex/thread_notifications');
      final calls = <MethodCall>[];
      bool? showResult = true;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return call.method == 'show' ? showResult : null;
      });

      expect(await notifications.show(_input), isTrue);
      await notifications.cancel(_task);
      expect(calls.map((call) => call.method), ['show', 'cancel']);
      expect(calls.first.arguments, {
        'threadId': _task,
        'title': 'Input needed',
        'body': '$_title · $_question',
        'category': 'userInput',
      });
      expect(calls.last.arguments, {'threadId': _task});
      showResult = false;
      expect(await notifications.show(_completed), isFalse);
      showResult = null;
      expect(await notifications.show(_completed), isFalse);
    });

    test('forwards buffered and live opens until detached', () async {
      var pending = _task;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'consumePendingThread');
        expect(call.arguments, isNull);
        return pending;
      });
      final opened = <String>[];
      await notifications.attachOpenHandler(opened.add);
      await receiveOpen({'threadId': _other});
      await receiveOpen({'threadId': ''});
      await receiveOpen({'threadId': 42});
      await receiveOpen('invalid arguments');
      await receiveOpen({'threadId': _other}, method: 'unknown');
      notifications.detachOpenHandler();
      await receiveOpen({'threadId': 'detached'});
      pending = '';
      await notifications.attachOpenHandler(opened.add);
      expect(opened, [_task, _other]);
    });

    test('skips outgoing calls on non-Android platforms', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      messenger.setMockMethodCallHandler(
          channel, (call) async => fail('Unexpected call: ${call.method}'));

      final desktop = TaskNotifications();
      expect(desktop.supported, isFalse);
      expect(await desktop.show(_completed), isFalse);
      await desktop.cancel(_task);
      await desktop.attachOpenHandler((id) => fail('Unexpected open: $id'));
    });
  });

  group('TaskNotificationDetector', () {
    late TaskNotificationDetector detector;

    setUp(() => detector = TaskNotificationDetector());

    TaskNotificationEvent? approval({
      String threadId = _task,
      String taskTitle = _title,
      String title = 'Approve command',
      String detail = 'dart format',
    }) =>
        detector.onApprovalRequested(
          PendingApproval(
            requestId: 'request',
            method: _approvalMethod,
            threadId: threadId,
            title: title,
            detail: detail,
            availableDecisions: const ['accept', 'decline'],
          ),
          taskTitle: taskTitle,
          activeTaskId: null,
          viewingTasks: true,
          inBackground: false,
        );

    TaskNotificationEvent? input({
      String threadId = _task,
      String taskTitle = _title,
    }) =>
        detector.onUserInputRequested(
          UserInputRequest(RpcServerRequest('request', _inputMethod,
              {..._inputParams, 'threadId': threadId})),
          taskTitle: taskTitle,
          activeTaskId: null,
          viewingTasks: false,
          inBackground: false,
        );

    TaskNotificationEvent? finish(
      TaskStatus status, {
      String threadId = _task,
      String? turnId = 'turn',
      TaskTurnIssue? issue,
      String? activeTaskId,
      bool viewingTasks = true,
      bool background = false,
    }) =>
        detector.onTurnCompleted(
          threadId: threadId,
          turnId: turnId,
          status: status,
          taskTitle: _title,
          issue: issue,
          activeTaskId: activeTaskId,
          viewingTasks: viewingTasks,
          inBackground: background,
        );

    TaskNotificationEvent? error(TaskTurnIssue issue) => detector.onTurnIssue(
          threadId: _task,
          issue: issue,
          taskTitle: _title,
          activeTaskId: null,
          viewingTasks: true,
          inBackground: false,
        );

    ({List<TaskNotificationEvent> notify, List<String> cancelThreadIds})
        refresh(
      Map<String, TaskRecord> previous,
      Map<String, TaskRecord> next, {
      bool initialized = true,
      String? activeTaskId,
    }) =>
            detector.onTasksRefreshed(
              previous: previous,
              next: next,
              initialized: initialized,
              activeTaskId: activeTaskId,
              viewingTasks: true,
              inBackground: false,
            );

    test('builds request alerts with title fallback and per-kind deduplication',
        () {
      expect(approval(threadId: ' '), isNull);
      expect(input(threadId: ' '), isNull);
      expect(
          approval(taskTitle: ' $_title ', detail: ' dart format '), _approval);
      expect(approval(), isNull);
      expect(input(), _input);
      expect(input(), isNull);

      detector.reset();
      expect(
          approval(title: ' ', taskTitle: ' ', detail: ' Task $_task '),
          const TaskNotificationEvent(
            threadId: _task,
            kind: TaskNotificationKind.approval,
            title: 'Approval needed',
            body: 'Task $_task',
          ));
      expect(input(taskTitle: _question)?.body, _question);
    });

    test('records suppressed turns and delivers in every other view', () {
      expect(finish(TaskStatus.completed, activeTaskId: _task), isNull);
      expect(finish(TaskStatus.completed, background: true), isNull);
      expect(
          finish(TaskStatus.completed,
              turnId: 'background', activeTaskId: _task, background: true),
          _completed);
      expect(
          finish(TaskStatus.completed,
              turnId: 'hosts', activeTaskId: _task, viewingTasks: false),
          _completed);
      expect(finish(TaskStatus.completed, turnId: 'list'), _completed);
      expect(
          finish(TaskStatus.completed, turnId: 'other', activeTaskId: _other),
          _completed);
    });

    test('deduplicates failures in both event orders and detects usage limits',
        () {
      expect(error(_limitIssue), _limited);
      expect(finish(TaskStatus.failed, turnId: _limitIssue.turnId), isNull);
      expect(finish(TaskStatus.failed), _failed);
      expect(error(const TaskTurnIssue(turnId: 'turn', message: 'Late error')),
          isNull);
      const limitFromCompletion = TaskTurnIssue(
          turnId: 'limit-2',
          message: 'Try again tomorrow',
          code: 'USAGE_LIMIT');
      expect(finish(TaskStatus.failed, issue: limitFromCompletion), _limited);
      expect(error(limitFromCompletion), isNull);
    });

    test('ignores nonterminal and interrupted turns and handles missing IDs',
        () {
      for (final status in [
        TaskStatus.interrupted,
        TaskStatus.running,
        TaskStatus.queued,
        TaskStatus.unknown,
      ]) {
        expect(finish(status), isNull);
      }
      expect(finish(TaskStatus.completed, threadId: ''), isNull);
      expect(finish(TaskStatus.completed), _completed);
      expect(finish(TaskStatus.completed), isNull);
      expect(finish(TaskStatus.completed, turnId: null), _completed);
      expect(finish(TaskStatus.completed, turnId: ''), _completed);
    });

    test('only reports live refresh transitions and cancels removed tasks', () {
      final running = {
        _task: _record(_task, TaskStatus.running),
        _other: _record(_other, TaskStatus.running),
      };
      final ended = {
        _task: _record(_task, TaskStatus.completed),
        _other: _record(_other, TaskStatus.failed),
        'history': _record('history', TaskStatus.failed),
      };
      expect(refresh(running, ended, initialized: false).notify, isEmpty);
      expect(refresh(running, ended).notify, [
        _completed,
        const TaskNotificationEvent(
          threadId: _other,
          kind: TaskNotificationKind.failed,
          title: 'Task failed',
          body: 'Other report',
        ),
      ]);
      expect(refresh(running, ended).notify, isEmpty);
      expect(refresh(ended, {}, initialized: false).cancelThreadIds,
          unorderedEquals([_task, _other]));
      expect(refresh(ended, {}).cancelThreadIds, isEmpty);

      detector.reset();
      expect(
          refresh(running, ended, activeTaskId: _other).notify, [_completed]);
      expect(refresh(running, ended).notify, isEmpty);
    });

    test('tracks request and turn dismissals independently', () {
      expect(approval(), _approval);
      expect(detector.onRequestsRemaining(_task, hasPendingRequests: true),
          isFalse);
      expect(finish(TaskStatus.failed), _failed);
      expect(detector.onRequestsRemaining(_task, hasPendingRequests: false),
          isFalse);
      expect(detector.onTurnStarted(_task), isTrue);
      expect(detector.onTurnStarted(_task), isFalse);

      expect(input(), _input);
      expect(finish(TaskStatus.completed), _completed);
      expect(detector.onTurnStarted(_task), isFalse);
      expect(detector.onRequestsRemaining(_task, hasPendingRequests: false),
          isTrue);

      expect(finish(TaskStatus.completed, turnId: 'viewed'), _completed);
      expect(detector.onTaskViewed(_task), isTrue);
      expect(detector.onTaskViewed(_task), isFalse);
      expect(finish(TaskStatus.completed, turnId: 'tracked'), _completed);
      expect(detector.takeAllActiveNotificationThreadIds(), [_task]);
      expect(detector.takeAllActiveNotificationThreadIds(), isEmpty);
      expect(finish(TaskStatus.completed, turnId: 'tracked'), isNull);
      detector.reset();
      expect(finish(TaskStatus.completed, turnId: 'tracked'), _completed);
    });
  });

  group('AppController notification delivery', () {
    late _Server server;
    late _RecordingNotifications notifications;
    late AppController controller;

    setUp(() {
      server = _Server();
      notifications = _RecordingNotifications();
      controller = _connected(server, notifications);
      addTearDown(() async {
        controller.dispose();
        await pumpEventQueue();
      });
    });

    test('delivers requests and cancels after the last local answer', () async {
      server.request('approve', _approvalMethod, _approvalParams);
      server.request('input', _inputMethod, _inputParams);
      await pumpEventQueue();
      expect(notifications.shown, [_approval, _input]);

      controller.answerApproval(controller.approvals.single, 'accept');
      expect(notifications.cancelled, isEmpty);
      controller.answerUserInput(
          controller.userInputRequests.single, {'format': 'PDF'});
      expect(notifications.cancelled, [_task]);
      expect(
          server.responses.map((reply) => reply['id']), ['approve', 'input']);

      server.request('file-change', 'item/fileChange/requestApproval',
          {'threadId': _other, 'reason': 'Update the report'});
      await pumpEventQueue();
      expect(notifications.shown.last.title, 'Approve file changes');
      controller.answerApproval(controller.approvals.single, 'decline');
      expect(notifications.cancelled, [_task, _other]);
    });

    test('remote request resolution leaves a concurrent turn alert active',
        () async {
      server.request('approval', _approvalMethod, _approvalParams);
      server.request('question', _inputMethod, _inputParams);
      await pumpEventQueue();
      server.resolve('approval');
      await pumpEventQueue();
      expect(controller.approvals, isEmpty);
      expect(controller.userInputRequests, hasLength(1));
      expect(notifications.cancelled, isEmpty);
      server.resolve('question');
      await pumpEventQueue();
      expect(controller.userInputRequests, isEmpty);
      expect(notifications.cancelled, [_task]);

      server.request('next', _approvalMethod, _approvalParams);
      await pumpEventQueue();
      server.turn('turn/completed', 'completed', 'done');
      await pumpEventQueue();
      expect(notifications.shown.last, _completed);
      server.resolve('next');
      await pumpEventQueue();
      expect(notifications.cancelled, [_task]);
      server.turn('turn/started', 'inProgress', 'next-turn');
      await pumpEventQueue();
      expect(notifications.cancelled, [_task, _task]);
    });

    test('delivers live completions, failures and terminal usage limits',
        () async {
      server.limit(willRetry: true);
      server.turn('turn/completed', 'interrupted', 'cancelled');
      await pumpEventQueue();
      expect(notifications.shown, isEmpty);

      server.turn('turn/completed', 'completed', 'done');
      server.turn('turn/completed', 'completed', 'done');
      server.turn('turn/completed', 'failed', 'failed');
      server.limit();
      server.turn('turn/completed', 'failed', 'limited');
      await pumpEventQueue();
      expect(notifications.shown, [_completed, _failed, _limited]);
    });

    test('suppresses only the foreground task and dismisses on viewing',
        () async {
      await controller.selectTask(_task);
      expect(notifications.cancelled, [_task]);
      notifications.cancelled.clear();
      server.request('viewed', _approvalMethod, _approvalParams);
      server.turn('turn/completed', 'completed', 'viewed');
      await pumpEventQueue();
      expect(notifications.shown, isEmpty);

      controller.enterBackground();
      server.turn('turn/completed', 'completed', 'background');
      await pumpEventQueue();
      expect(notifications.shown, [_completed]);
      await controller.restoreForegroundConnection();
      expect(notifications.cancelled, [_task]);

      controller.selectSection(AppSection.hosts);
      server.turn('turn/completed', 'completed', 'hosts');
      await pumpEventQueue();
      expect(notifications.shown, [_completed, _completed]);
      controller.selectSection(AppSection.tasks);
      expect(notifications.cancelled, [_task, _task]);

      controller.clearSelectedTask();
      server.request('from-list', _approvalMethod, _approvalParams);
      await pumpEventQueue();
      expect(notifications.shown.last, _approval);
      await controller.selectTask(_other);
      server.request('other-is-open', _inputMethod, _inputParams);
      await pumpEventQueue();
      expect(notifications.shown.last, _input);
      await controller.selectTask(_task);
      expect(notifications.cancelled, [_task, _task, _other, _task]);
    });

    test('detects live refresh transitions and dismisses missing tasks',
        () async {
      server.tasks = [_taskJson(_task, 'running'), _taskJson(_other, 'failed')];
      await controller.refreshTasks();
      expect(notifications.shown, isEmpty);

      server.tasks = [_taskJson(_task)];
      server.nextCursor = 'more';
      await controller.refreshTasks();
      expect(notifications.shown, [_completed]);

      server.tasks = [_taskJson(_other, 'running')];
      await controller.refreshTasks();
      expect(notifications.cancelled, isEmpty);
      server.tasks = [_taskJson(_other, 'failed')];
      server.nextCursor = null;
      await controller.refreshTasks();
      expect(
          notifications.shown.last,
          const TaskNotificationEvent(
            threadId: _other,
            kind: TaskNotificationKind.failed,
            title: 'Task failed',
            body: 'Other report',
          ));
      expect(notifications.cancelled, [_task]);
    });

    test('opens the exact connected task even outside cached pages', () async {
      await controller.openTaskFromNotification(' ');
      expect(controller.section, AppSection.hosts);
      await controller.openTaskFromNotification('uncached');
      expect(controller.section, AppSection.tasks);
      expect(controller.selectedTask?.id, 'uncached');
      expect(notifications.cancelled, ['uncached']);
      expect(
        server.requests.firstWhere(
                (call) => call['method'] == 'thread/turns/list')['params']
            ['threadId'],
        'uncached',
      );
    });
  });

  group('AppController connection and notification state', () {
    setUp(() {
      messenger.setMockMethodCallHandler(
          ConnectionKeepAlive.channel, (_) async => true);
    });

    tearDown(() {
      messenger.setMockMethodCallHandler(ConnectionKeepAlive.channel, null);
    });

    test('buffers a tap during connection initialization', () async {
      final server = _Server()..deferInitialize = true;
      final notifications = _RecordingNotifications();
      final controller = AppController.withRpcTransportForTesting(
        store: await _storeWithHosts(),
        openTransport: (_) async => server,
        notifications: notifications,
      );
      addTearDown(controller.dispose);
      await controller.initialize();
      final connecting = controller.connectHost(_host);
      final initializeId = await server.initializeRequested.future;
      controller.selectSection(AppSection.hosts);
      await controller.openTaskFromNotification(_other);
      expect(controller.section, AppSection.tasks);
      expect(controller.selectedTaskId, isNull);
      server.reply(initializeId, {});
      await connecting;
      await pumpEventQueue();
      expect(controller.selectedTask?.id, _other);
      expect(notifications.cancelled, [_other]);
    });

    test(
        'clears tracked alerts and deduplication on switch, disconnect and delete',
        () async {
      final first = _Server();
      final second = _Server()
        ..tasks = [_taskJson(_task, 'running'), _taskJson(_other)];
      final reconnected = _Server();
      final afterDelete = _Server();
      final transports = [first, second, reconnected, afterDelete].iterator;
      final notifications = _RecordingNotifications();
      final controller = AppController.withRpcTransportForTesting(
        store: await _storeWithHosts(),
        openTransport: (_) async {
          expect(transports.moveNext(), isTrue);
          return transports.current;
        },
        notifications: notifications,
      );
      addTearDown(controller.dispose);
      await controller.initialize();

      Future<void> alert(_Server server) async {
        await pumpEventQueue();
        expect(controller.taskState.tasks[_task]?.title, _title);
        server.request('reused', _approvalMethod, _approvalParams);
        await pumpEventQueue();
        expect(notifications.shown.last, _approval);
      }

      await controller.connectHost(_host);
      await alert(first);
      await controller.connectHost(_otherHost);
      expect(notifications.cancelled, [_task]);
      await alert(second);
      await controller.disconnect();
      expect(notifications.cancelled, [_task, _task]);
      await controller.connectHost(_otherHost);
      await alert(reconnected);
      await controller.deleteProfile(_otherHost.id);
      expect(notifications.cancelled, [_task, _task, _task]);
      await controller.connectHost(_host);
      await alert(afterDelete);
      expect(notifications.shown, List.filled(4, _approval));
    });

    test('keeps failure deduplication and refresh synchronization on reconnect',
        () async {
      final first = _Server()
        ..tasks = [_taskJson(_task, 'running'), _taskJson(_other, 'running')];
      final second = _Server()
        ..tasks = [_taskJson(_task, 'running'), _taskJson(_other)];
      final notifications = _RecordingNotifications();
      var opens = 0;
      final controller = AppController.withRpcTransportForTesting(
        store: await _storeWithHosts(),
        openTransport: (_) async => opens++ == 0 ? first : second,
        notifications: notifications,
      );
      addTearDown(controller.dispose);
      await controller.initialize();
      await controller.connectHost(_host);
      await pumpEventQueue();
      first.limit();
      await pumpEventQueue();
      expect(notifications.shown, [_limited]);

      await first.close();
      await pumpEventQueue();
      expect(controller.connectionPhase, RemoteConnectionPhase.reconnecting);
      await controller.restoreForegroundConnection();
      await second.initializeRequested.future
          .timeout(const Duration(seconds: 2));
      await pumpEventQueue();
      expect(controller.isConnected, isTrue);
      expect(notifications.cancelled, isEmpty);
      expect(notifications.shown.map((alert) => (alert.threadId, alert.kind)), [
        (_task, TaskNotificationKind.limited),
        (_other, TaskNotificationKind.completed),
      ]);

      second.turn('turn/completed', 'failed', 'limited');
      await pumpEventQueue();
      expect(notifications.shown, hasLength(2));
    });

    test('records channel errors without dropping the connection', () async {
      final events = <String>[];
      await Diagnostics.relayWhile((event, fields) {
        if (event == 'codex.notificationFailed') {
          expect(fields['errorType'], 'PlatformException');
          events.add(event);
        }
      }, () async {
        final server = _Server();
        final notifications = _RecordingNotifications()..failCalls = true;
        final controller = _connected(server, notifications);
        addTearDown(controller.dispose);
        server.request('request', _approvalMethod, _approvalParams);
        await pumpEventQueue();
        await controller.selectTask(_task);
        expect(controller.isConnected, isTrue);
      });
      expect(events, hasLength(2));
    });
  });

  for (final coldStart in [false, true]) {
    testWidgets(
        'app opens a ${coldStart ? 'buffered' : 'live'} native tap from Hosts',
        (tester) async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'consumePendingThread' && coldStart) return _other;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final server = _Server();
      final controller =
          _connected(server, TaskNotifications(supportedOverride: true));
      addTearDown(controller.dispose);

      expect(controller.section, AppSection.hosts);
      await tester.pumpWidget(AndroidSshCodexApp(controller: controller));
      if (!coldStart) {
        expect(controller.section, AppSection.hosts);
        await receiveOpen({'threadId': _other});
      }
      await tester.pumpAndSettle();
      expect(controller.section, AppSection.tasks);
      expect(controller.selectedTask?.id, _other);

      await tester.pumpWidget(const SizedBox());
      controller.selectSection(AppSection.hosts);
      await receiveOpen({'threadId': _task});
      expect(controller.section, AppSection.hosts);
      expect(controller.selectedTaskId, _other);
    });
  }

  testWidgets('replaces the native handler when the controller changes',
      (tester) async {
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final oldController =
        _connected(_Server(), TaskNotifications(supportedOverride: true));
    final controller =
        _connected(_Server(), TaskNotifications(supportedOverride: true));
    addTearDown(oldController.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(AndroidSshCodexApp(controller: oldController));
    await tester.pumpWidget(AndroidSshCodexApp(controller: controller));
    await receiveOpen({'threadId': _other});
    await tester.pumpAndSettle();
    expect(oldController.section, AppSection.hosts);
    expect(controller.section, AppSection.tasks);
    expect(controller.selectedTaskId, _other);
    await tester.pumpWidget(const SizedBox());
  });
}
