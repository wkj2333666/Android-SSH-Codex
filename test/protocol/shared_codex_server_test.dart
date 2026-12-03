import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:android_ssh_codex/src/app_controller.dart';
import 'package:android_ssh_codex/src/protocol/codex_remote_api.dart';
import 'package:android_ssh_codex/src/protocol/json_rpc_client.dart';
import 'package:android_ssh_codex/src/protocol/rpc_transport.dart';
import 'package:flutter_test/flutter_test.dart';

final class _UnixWebSocketTransport implements RpcTransport {
  _UnixWebSocketTransport(this._http, this._socket);

  final HttpClient _http;
  final WebSocket _socket;
  final methods = <String>[];

  static Future<_UnixWebSocketTransport> connect(String path) async {
    final http = HttpClient();
    http.findProxy = (_) => 'DIRECT';
    http.connectionFactory = (_, __, ___) => Socket.startConnect(
        InternetAddress(path, type: InternetAddressType.unix), 0);
    try {
      final socket =
          await WebSocket.connect('ws://127.0.0.1/', customClient: http);
      return _UnixWebSocketTransport(http, socket);
    } catch (_) {
      http.close(force: true);
      rethrow;
    }
  }

  @override
  Stream<String> get messages => _socket.cast<String>();

  @override
  void send(String message) {
    final method = (jsonDecode(message) as Map)['method'];
    if (method is String) methods.add(method);
    _socket.add(message);
  }

  @override
  Future<void> close() async {
    try {
      await _socket.close();
    } finally {
      _http.close(force: true);
    }
  }
}

Future<void> _waitUntil(bool Function() ready, String description) async {
  final deadline = DateTime.now().add(const Duration(seconds: 8));
  while (!ready()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('Timed out waiting for $description');
    }
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
}

void main() {
  final codex = Platform.environment['ANDROID_CODEX_TEST_BINARY'];
  test(
    'clients read one active thread on shared and separate app-servers',
    () async {
      final workspace = await Directory.systemTemp.createTemp('codex-share.');
      addTearDown(() => workspace.delete(recursive: true));
      final permissions = await Process.run('chmod', ['700', workspace.path]);
      expect(permissions.exitCode, 0, reason: permissions.stderr.toString());
      final codexHome = await Directory('${workspace.path}/codex').create();
      final env = {
        'PATH': Platform.environment['PATH']!,
        'HOME': workspace.path,
        'CODEX_HOME': codexHome.path,
        'TMPDIR': workspace.path,
      };

      final provider = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final started = Completer<void>();
      final finish = Completer<void>();
      provider.listen((request) async {
        await request.drain<void>();
        request.response.headers.contentType =
            ContentType('text', 'event-stream');
        const response = {
          'id': 'resp-fixture',
          'object': 'response',
          'model': 'gpt-6.2-sol',
          'created_at': 1,
          'output': [],
        };
        void emit(String type, String status) =>
            request.response.write('event: $type\ndata: ${jsonEncode({
                  'type': type,
                  'response': {...response, 'status': status},
                })}\n\n');
        emit('response.created', 'in_progress');
        await request.response.flush();
        if (!started.isCompleted) started.complete();
        await finish.future;
        try {
          emit('response.completed', 'completed');
          await request.response.close();
        } on SocketException {
          // Teardown may stop app-server before the fixture finishes.
        }
      });
      addTearDown(() async {
        finish.complete();
        await provider.close(force: true);
      });

      Future<String> startServer(String name) async {
        final socket = '${workspace.path}/$name.sock';
        final process = await Process.start(
          codex!,
          [
            'app-server',
            '--listen',
            'unix://$socket',
            '-c',
            'model_provider="fixture"',
            '-c',
            'model_providers.fixture.name="Fixture"',
            '-c',
            'model_providers.fixture.base_url="http://127.0.0.1:${provider.port}/v1"',
            '-c',
            'model_providers.fixture.wire_api="responses"',
            '-c',
            'model_providers.fixture.request_max_retries=0',
            '-c',
            'model_providers.fixture.stream_max_retries=0',
          ],
          workingDirectory: workspace.path,
          environment: env,
          includeParentEnvironment: false,
        );
        unawaited(process.stdout.drain<void>());
        final stderr = process.stderr.transform(utf8.decoder).join();
        addTearDown(() async {
          process.kill(ProcessSignal.sigkill);
          await process.exitCode;
          await stderr;
        });
        try {
          await _waitUntil(
            () =>
                FileSystemEntity.typeSync(socket) ==
                FileSystemEntityType.unixDomainSock,
            'Codex app-server $name',
          );
        } on TimeoutException {
          process.kill(ProcessSignal.sigkill);
          fail('Codex app-server $name did not start. ${await stderr}');
        }
        return socket;
      }

      Future<(JsonRpcClient, CodexRemoteApi, _UnixWebSocketTransport)> connect(
          String socket) async {
        final transport = await _UnixWebSocketTransport.connect(socket);
        final rpc = JsonRpcClient(transport)..start();
        addTearDown(rpc.close);
        final api = CodexRemoteApi(rpc);
        await api.initialize();
        return (rpc, api, transport);
      }

      final firstSocket = await startServer('a');
      final (_, ownerApi, _) = await connect(firstSocket);
      final (sharedRpc, sharedApi, sharedWire) = await connect(firstSocket);
      final (foreignRpc, foreignApi, foreignWire) =
          await connect(await startServer('b'));
      final thread = await ownerApi.startThread(cwd: workspace.path);
      const prompt = 'Read this shared conversation.';
      await ownerApi.startTurn(thread.id, prompt);
      await started.future.timeout(const Duration(seconds: 8));
      final turnId = await ownerApi.readActiveTurnId(thread.id);
      expect(turnId, isNotNull);

      final shared = AppController.connectedForTesting(
          rpc: sharedRpc,
          cachedTasks: [
            await sharedApi.readThread(thread.id, includeTurns: false)
          ]);
      final foreign = AppController.connectedForTesting(
          rpc: foreignRpc,
          cachedTasks: [
            await foreignApi.readThread(thread.id, includeTurns: false)
          ]);
      addTearDown(shared.dispose);
      addTearDown(foreign.dispose);
      await Future.wait(
          [shared.selectTask(thread.id), foreign.selectTask(thread.id)]);
      for (final controller in [shared, foreign]) {
        expect(controller.selectedTask!.items.map((item) => item.text),
            contains(prompt));
        expect(controller.taskDetailError(thread.id), isNull);
      }
      await _waitUntil(
          () =>
              sharedWire.methods
                  .where((method) => method == 'thread/items/list')
                  .length >=
              2,
          'the shared client to rejoin and catch up');
      expect(sharedWire.methods.where((method) => method == 'thread/resume'),
          hasLength(1));
      expect(foreignWire.methods, isNot(contains('thread/resume')));

      await expectLater(
        foreign.sendPrompt('A writer conflict must leave this RPC open.'),
        throwsA(isA<RpcRemoteException>()
            .having((error) => error.code, 'code', -32600)
            .having((error) => error.message, 'message',
                contains('already has an active writer'))),
      );
      expect(foreignWire.methods.where((method) => method == 'thread/resume'),
          hasLength(1));
      expect(foreignWire.methods, isNot(contains('turn/start')));
      expect(foreignWire.methods, isNot(contains('turn/steer')));
      await foreign.retrySelectedTaskDetails();
      expect(foreign.selectedTask!.items.map((item) => item.text),
          contains(prompt));
      expect(foreign.taskDetailError(thread.id), isNull);
      expect((await foreignApi.readTaskPage()).tasks.map((task) => task.id),
          contains(thread.id));
      expect(await ownerApi.readActiveTurnId(thread.id), turnId);
    },
    skip: codex == null
        ? 'Set ANDROID_CODEX_TEST_BINARY to run this test.'
        : false,
  );
}
