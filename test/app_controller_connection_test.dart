import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:android_ssh_codex/src/app_controller.dart';
import 'package:android_ssh_codex/src/connection_keep_alive.dart';
import 'package:android_ssh_codex/src/diagnostics.dart';
import 'package:android_ssh_codex/src/profiles/host_profile.dart';
import 'package:android_ssh_codex/src/profiles/profile_store.dart';
import 'package:android_ssh_codex/src/protocol/rpc_transport.dart';
import 'package:android_ssh_codex/src/tasks/task_message_queue.dart';
import 'package:flutter_test/flutter_test.dart';

final _host = HostProfile(
  id: 'host',
  label: 'Host',
  hostName: 'host.example.test',
  user: 'codex',
  port: 22,
);

final _otherHost = HostProfile(
  id: 'other',
  label: 'Other',
  hostName: 'other.example.test',
  user: 'codex',
  port: 22,
);

Map<String, Object?> _page(List<Object> data, {String? cursor}) =>
    {'data': data, 'nextCursor': cursor};

Map<String, Object> _task(String id) => {
      'id': id,
      'name': id,
      'cwd':
          '/home/codex/.local/share/android-ssh-codex/workspaces/session.Abc123Xyz456',
      'updatedAt': '2026-08-01T00:00:00Z',
    };

Map<String, Object> _model(String id) => {
      'id': id,
      'model': id,
      'displayName': id,
      'defaultReasoningEffort': 'medium',
    };

Map<String, Object?> _history(String text) => _page([
      {
        'item': {'id': 'answer', 'type': 'agentMessage', 'text': text},
      }
    ]);

final class _Server implements RpcTransport {
  final _incoming = StreamController<String>();
  final _changed = StreamController<void>.broadcast();
  final _pending = <Map<String, dynamic>>[];
  final calls = <String>[];
  bool get isClosed => _incoming.isClosed;

  @override
  Stream<String> get messages => _incoming.stream;

  @override
  void send(String message) {
    final call = jsonDecode(message) as Map<String, dynamic>;
    final method = call['method'] as String;
    calls.add(method);
    switch (method) {
      case 'initialized':
        break;
      case 'account/rateLimits/read':
        reply(call, {});
      case 'thread/goal/get':
        reply(call, {'goal': null});
      case 'thread/read':
        reply(call, {
          'thread': {
            'status': {'type': 'notLoaded'},
          },
        });
      case 'thread/turns/list':
        reply(
            call,
            _page([
              {'id': 'active-turn', 'status': 'inProgress'}
            ]));
      default:
        _pending.add(call);
        _changed.add(null);
    }
  }

  Future<Map<String, dynamic>> next(String method, {String? cursor}) async {
    while (true) {
      final index = _pending.indexWhere((call) =>
          call['method'] == method && call['params']?['cursor'] == cursor);
      if (index != -1) return _pending.removeAt(index);
      await _changed.stream.first.timeout(const Duration(seconds: 2));
    }
  }

  void reply(Map<String, dynamic> call, Map<String, Object?> result) {
    _incoming.add(jsonEncode({'id': call['id'], 'result': result}));
  }

  void fail(Map<String, dynamic> call, String message) {
    _incoming.add(jsonEncode({
      'id': call['id'],
      'error': {'code': -32000, 'message': message},
    }));
  }

  @override
  Future<void> close() async {
    if (!_incoming.isClosed) await _incoming.close();
    if (!_changed.isClosed) await _changed.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Queue<_Server> transports;
  late AppController controller;

  setUp(() {
    messenger.setMockMethodCallHandler(
        ConnectionKeepAlive.channel, (_) async => true);
    transports = Queue<_Server>();
  });

  Future<void> initializeController() async {
    final store = MemoryProfileStore();
    await store.writeProfile(_host, const HostSecret());
    await store.writeProfile(_otherHost, const HostSecret());
    controller = AppController.withRpcTransportForTesting(
      store: store,
      openTransport: (_) async => transports.removeFirst(),
    );
    addTearDown(controller.dispose);
    await controller.initialize();
  }

  tearDown(() async {
    await pumpEventQueue();
    messenger.setMockMethodCallHandler(ConnectionKeepAlive.channel, null);
  });

  Future<void> connect(_Server server, {HostProfile? host}) async {
    transports.add(server);
    final connecting = controller.connectHost(host ?? _host);
    server.reply(await server.next('initialize'), {});
    await connecting.timeout(const Duration(seconds: 2));
  }

  test('publishes readiness before model, project, or thread list results',
      () async {
    await initializeController();
    final server = _Server();
    transports.add(server);
    List<String>? callsAtReady;
    controller.addListener(() {
      if (controller.isConnected) callsAtReady ??= List.of(server.calls);
    });

    final connecting = controller.connectHost(_host);
    final initialize = await server.next('initialize');
    expect(controller.connectionPhase, RemoteConnectionPhase.connecting);
    expect(server.calls, ['initialize']);

    server.reply(initialize, {});
    await connecting.timeout(const Duration(seconds: 2));
    expect(callsAtReady, ['initialize', 'initialized']);
    expect(controller.isConnected, isTrue);
    expect(controller.isTaskListRefreshing, isTrue);
    final model = await server.next('model/list');
    final projects = await server.next('project/list');
    expect(controller.recentTasks, isEmpty);

    server.reply(projects, _page([]));
    final threads = await server.next('thread/list');
    expect(controller.isConnected, isTrue);
    expect(controller.isTaskListRefreshing, isTrue);
    server.reply(threads, _page([_task('recent')], cursor: 'deep'));
    final discovery = await server.next('thread/list', cursor: 'deep');
    expect(controller.recentTasks.single.id, 'recent');
    expect(controller.isTaskListRefreshing, isFalse);
    expect(
        server.calls.where((method) => method == 'thread/list'), hasLength(2));

    server.reply(discovery, _page([]));
    server.reply(model, _page([_model('current-model')]));
    await pumpEventQueue();
    expect(controller.models.single.id, 'current-model');
    expect(controller.taskListRefreshError, isNull);
  });

  test('project list failure allows task results and can be retried', () async {
    await initializeController();
    final server = _Server();
    await connect(server);
    server.reply(await server.next('model/list'), _page([]));
    server.fail(await server.next('project/list'), 'projects unavailable');
    server.reply(await server.next('thread/list'), _page([_task('recent')]));
    await pumpEventQueue();
    expect(controller.isConnected, isTrue);
    expect(controller.recentTasks.single.id, 'recent');
    expect(controller.error, isNull);
    expect(controller.taskListRefreshError,
        'Project sync failed: projects unavailable');

    final retry = controller.refreshTasks();
    server.reply(await server.next('project/list'), _page([]));
    server.reply(await server.next('thread/list'), _page([_task('recent')]));
    await retry;
    expect(controller.taskListRefreshError, isNull);
  });

  testWidgets(
      'initialize rejection is a setup failure and closes the transport',
      (tester) async {
    await tester.runAsync(() async {
      await initializeController();
      final server = _Server();
      transports.add(server);
      final connecting = controller.connectHost(_host);
      server.fail(await server.next('initialize'), 'initialize rejected');
      await connecting;
      expect(controller.connectionPhase, RemoteConnectionPhase.disconnected);
      expect(controller.error, contains('RPC initialization failed'));
      expect(controller.error, contains('initialize rejected'));
      expect(controller.isTaskListRefreshing, isFalse);
      expect(controller.taskListRefreshError, isNull);
      expect(server.calls, ['initialize']);
      expect(server.isClosed, isTrue);
    });
  });

  test('same-host reconnect keeps cache, draft and outbox during failed lists',
      () async {
    await initializeController();
    final previous = _Server();
    await connect(previous);
    previous.reply(await previous.next('project/list'), _page([]));
    previous.reply(
        await previous.next('thread/list'), _page([_task('cached')]));
    previous.reply(
        await previous.next('model/list'), _page([_model('cached-model')]));
    await pumpEventQueue();

    final selecting = controller.selectTask('cached');
    previous.reply(
        await previous.next('thread/items/list'), _history('cached reply'));
    await selecting;
    final draft = controller.draftForTask('cached');
    draft.composer.text = 'unfinished draft';
    await controller.sendPrompt('queued prompt', mode: TaskSendMode.queue);

    final server = _Server();
    await connect(server);
    final recovering = await server.next('thread/items/list');
    expect(controller.isConnected, isTrue);
    expect(controller.isTaskDetailLoading('cached'), isTrue);
    expect(controller.selectedTask!.items.first.text, 'cached reply');
    expect(controller.draftForTask('cached').composer.text, 'unfinished draft');
    expect(controller.queuedMessagesForTask('cached').single.text,
        'queued prompt');

    server.fail(
        await server.next('model/list'), 'models temporarily unavailable');
    server.reply(await server.next('project/list'), _page([]));
    server.fail(
        await server.next('thread/list'), 'threads temporarily unavailable');
    await pumpEventQueue();
    expect(controller.isConnected, isTrue);
    expect(server.isClosed, isFalse);
    expect(controller.isTaskListRefreshing, isFalse);
    expect(controller.taskListRefreshError, 'threads temporarily unavailable');
    expect(controller.error, isNull);
    expect(controller.recentTasks.single.id, 'cached');
    expect(controller.models.single.id, 'cached-model');
    expect(controller.isTaskDetailLoading('cached'), isTrue);

    final retry = controller.refreshTasks();
    expect(controller.isTaskListRefreshing, isTrue);
    expect(controller.taskListRefreshError, 'threads temporarily unavailable');
    server.reply(await server.next('project/list'), _page([]));
    server.reply(await server.next('thread/list'),
        _page([_task('cached'), _task('new')]));
    await retry;
    expect(controller.recentTasks.map((task) => task.id), contains('new'));
    expect(controller.taskListRefreshError, isNull);
    expect(controller.isTaskListRefreshing, isFalse);
    server.reply(recovering, _history('updated reply'));
    await pumpEventQueue();
    expect(controller.selectedTask!.items.first.text, 'updated reply');
  });

  test('late list and model responses cannot update a replacement host',
      () async {
    await initializeController();
    final previous = _Server();
    await connect(previous);
    final model = await previous.next('model/list');
    previous.reply(await previous.next('project/list'), _page([]));
    final threads = await previous.next('thread/list');

    final server = _Server();
    previous.reply(model, _page([_model('old-model')]));
    previous.fail(threads, 'old host failed');
    await connect(server, host: _otherHost);
    expect(previous.isClosed, isTrue);
    expect(controller.models, isEmpty);
    expect(controller.recentTasks, isEmpty);
    expect(controller.isTaskListRefreshing, isTrue);
    expect(controller.taskListRefreshError, isNull);
    expect(controller.error, isNull);

    final pendingModel = await server.next('model/list');
    server.reply(await server.next('project/list'), _page([]));
    final pendingTasks = await server.next('thread/list');
    server.reply(pendingModel, _page([_model('disconnected-model')]));
    server.reply(pendingTasks, _page([_task('disconnected-task')]));
    await controller.disconnect();
    expect(controller.connectionPhase, RemoteConnectionPhase.disconnected);
    expect(controller.isTaskListRefreshing, isFalse);
    expect(controller.taskListRefreshError, isNull);
    expect(controller.models, isEmpty);
    expect(controller.recentTasks, isEmpty);
  });

  test('foreground starts a pending reconnect with no timer delay', () async {
    final retryScheduled = Completer<void>();
    final delays = <int>[];
    await Diagnostics.relayWhile((event, fields) {
      if (event != 'connection.retryScheduled') return;
      delays.add(fields['delaySeconds'] as int);
      if (!retryScheduled.isCompleted) retryScheduled.complete();
    }, () async {
      await initializeController();
      final previous = _Server();
      await connect(previous);
      previous.reply(await previous.next('project/list'), _page([]));
      await previous.next('thread/list');
      expect(controller.isTaskListRefreshing, isTrue);

      controller.enterBackground();
      await previous.close();
      await retryScheduled.future.timeout(const Duration(seconds: 2));
      expect(controller.connectionPhase, RemoteConnectionPhase.reconnecting);
      expect(controller.isTaskListRefreshing, isFalse);
      expect(delays, [1]);

      final server = _Server();
      transports.add(server);
      await controller.restoreForegroundConnection();
      expect(delays, [1, 0]);
      server.reply(await server.next('initialize'), {});
      await pumpEventQueue();
      expect(controller.isConnected, isTrue);
      expect(controller.isTaskListRefreshing, isTrue);
      expect(controller.taskListRefreshError, isNull);
    });
  });
}
