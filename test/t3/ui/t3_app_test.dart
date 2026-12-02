import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:android_ssh_codex/src/connection_keep_alive.dart';
import 'package:android_ssh_codex/src/profiles/host_profile.dart';
import 'package:android_ssh_codex/src/profiles/profile_store.dart';
import 'package:android_ssh_codex/src/t3/controller/t3_app_controller.dart';
import 'package:android_ssh_codex/src/t3/model/t3_server_config.dart';
import 'package:android_ssh_codex/src/t3/transport/t3_http_auth_client.dart';
import 'package:android_ssh_codex/src/t3/ui/t3_app.dart';
import 'package:android_ssh_codex/src/t3/ui/t3_thread_view.dart';
import 'package:android_ssh_codex/src/t3/ui/widgets/t3_model_picker_sheet.dart';
import 'package:android_ssh_codex/src/t3/ui/widgets/t3_provider_badge.dart';
import 'package:android_ssh_codex/src/t3/ui/widgets/t3_turn_item_tile.dart';
import 'package:android_ssh_codex/src/transport/ssh_connector.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/material.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../state/t3_models_and_commands_test.dart' show timestamp, turnItem;
import '../state/t3_shell_reducer_test.dart' show appThread;

const _subscribeShell = 'orchestration.subscribeShell';
const _subscribeThread = 'orchestration.subscribeThread';
const _dispatchCommand = 'orchestration.dispatchCommand';
const _forceStopThread = 'orchestration.forceStopThread';

const _codex = {'instanceId': 'codex', 'model': 'gpt-6.2-sol'};
const _antigravity = {'instanceId': 'antigravity', 'model': 'gemini-pro'};

void main() {
  _testApp('adds and connects an SSH host after fingerprint approval',
      (tester, server) async {
    server.requiresHostKey = true;
    await server.mount(tester, withHost: false);
    expect(find.text('No saved SSH hosts'), findsOneWidget);
    await _tap(tester, 'Add host');
    await tester.enterText(_field('Name'), 'Build machine');
    await tester.enterText(_field('Host name or IP'), 'builder.invalid');
    await tester.enterText(_field('User'), 'developer');
    final password = _field('Password');
    await tester.ensureVisible(password);
    await tester.enterText(password, 'test-password');
    await _tap(tester, 'Save');

    expect(find.text('developer@builder.invalid:22'), findsOneWidget);
    await tester.tap(find.text('Connect'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('Connecting to Build machine'), findsOneWidget);
    expect(find.text('Opening SSH connection'), findsOneWidget);
    expect(find.text('Trust this SSH host key?'), findsOneWidget);
    expect(
        find.text('ssh-ed25519\nSHA256:example-fingerprint'), findsOneWidget);
    expect(server.hostKeyAccepted, isFalse);
    expect(server.sshCommands, isEmpty);

    await _tap(tester, 'Trust and connect');
    expect(server.hostKeyAccepted, isTrue);
    expect(server.connectedHost?.hostName, 'builder.invalid');
    expect(server.connectedSecret?.password, 'test-password');
    expect(find.text('Open T3 Web UI'), findsOneWidget);
  });

  _testApp('offers an explicit remote start after discovery fails',
      (tester, server) async {
    server.remoteRunning = false;
    await server.mount(tester);
    await _tap(tester, 'Connect');
    expect(server.controller.lastError?.canAutoStartServer, isTrue);
    expect(find.textContaining('Connection failed'), findsOneWidget);
    expect(server.starts, 0);
    await _tap(tester, 'Start remote T3 server');
    expect(server.starts, 1);
    expect(server.controller.isConnected, isTrue);
    expect(find.text('Open T3 Web UI'), findsOneWidget);
  });

  _testApp('lists projects and provider badges and opens both Web UI paths',
      (tester, server) async {
    await server.mountWorkspace(tester);
    expect(find.text('Build environment'), findsOneWidget);
    expect(find.text('0.1.13'), findsOneWidget);
    expect(find.text('App project'), findsOneWidget);
    expect(find.text('Codex thread'), findsOneWidget);
    expect(find.text('Antigravity thread'), findsOneWidget);
    expect(find.byType(T3ProviderBadge), findsNWidgets(2));
    expect(find.text('Codex'), findsOneWidget);
    expect(find.text('Antigravity'), findsOneWidget);
    expect(find.byTooltip('Active run'), findsOneWidget);
    expect(find.byTooltip('1 pending request'), findsOneWidget);
    expect(find.byTooltip('Pinned'), findsOneWidget);
    await _tap(tester, 'Open T3 Web UI');

    await server.openExistingThread(tester);
    expect(find.byType(T3ThreadView), findsOneWidget);
    expect(find.text('Open T3 Web UI'), findsNothing);
    await _tapThreadMenu(tester, 'Open in T3 Web UI');
    expect(server.openedUris, [
      Uri.parse('http://127.0.0.1:32000/'),
      Uri.parse('http://127.0.0.1:32000/threads/thread-1'),
    ]);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(T3ThreadView), findsNothing);
    expect(find.text('App project'), findsOneWidget);
    await _tap(tester, 'App project');
    await _tap(tester, 'Other project');
    expect(find.text('No threads in this project'), findsOneWidget);
    expect(find.text('Codex thread'), findsNothing);

    server.webUiOpens = false;
    await _tap(tester, 'Open T3 Web UI');
    expect(find.widgetWithText(SnackBar, 'Could not open T3 Web UI.'),
        findsOneWidget);
  });

  _testApp(
      'selects a new thread with the project model and supports split view',
      (tester, server) async {
    await tester.binding.setSurfaceSize(const Size(390, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await server.mountWorkspace(tester);
    await _tap(tester, 'New thread');
    await tester.enterText(_field('Title'), 'Build a widget');
    await _tap(tester, 'Model · gpt-6.2-sol');
    expect(find.byType(T3ModelPickerSheet), findsOneWidget);
    await _tap(tester, 'Apply');
    await _tap(tester, 'Create');
    final create = server.socket.commands.single;
    expect(create, containsPair('type', 'thread.create'));
    expect(create, containsPair('projectId', 'project-1'));
    expect(create, containsPair('title', 'Build a widget'));
    expect(create['modelSelection'], {..._codex, 'options': []});
    final id = create['threadId'] as String;
    expect(server.socket.payload(_subscribeThread)['threadId'], id);
    server.socket.chunk(
      _subscribeThread,
      [_threadSnapshot(id: id, title: 'Build a widget')],
    );
    await tester.pumpAndSettle();

    expect(find.byType(T3ThreadView), findsOneWidget);
    expect(find.text('Build a widget'), findsOneWidget);
    expect(find.byType(BackButton), findsOneWidget);
    expect(find.text('Open T3 Web UI'), findsNothing);
    await tester.binding.setSurfaceSize(const Size(840, 800));
    await tester.pumpAndSettle();
    expect(find.text('Build a widget'), findsOneWidget);
    expect(find.text('App project'), findsOneWidget);
    expect(find.text('Open T3 Web UI'), findsOneWidget);
    expect(find.byType(BackButton), findsNothing);
  });

  _testApp('renders a streaming turn with math and loads earlier turns',
      (tester, server) async {
    final streaming = find.byWidgetPredicate(
      (widget) =>
          widget is LinearProgressIndicator &&
          widget.semanticsLabel == 'Streaming',
    );
    await server.mountWorkspace(tester);
    await server.openExistingThread(tester, hasHistory: true);
    expect(find.text('Load earlier turns'), findsOneWidget);
    server.socket.chunk(_subscribeThread, [
      _turnUpdate(
        _assistant('latest', 2, r'Energy is $E=mc^2$.', streaming: true),
        sequence: 12,
      ),
    ]);
    await tester.pump();
    await tester.pump();
    expect(find.byType(T3TurnItemTile), findsOneWidget);
    expect(find.byType(Math), findsOneWidget);
    expect(streaming, findsOneWidget);

    await tester.tap(find.text('Load earlier turns'));
    await tester.pump();
    expect(server.historyRequests, [('thread-1', 'earlier/1')]);
    expect(
      tester
          .widget<TextButton>(
            _button<TextButton>('Load earlier turns'),
          )
          .onPressed,
      isNull,
    );

    server.history.complete({
      'snapshotSequence': 12,
      'items': [_visible(_assistant('earlier', 1, 'An earlier reply'))],
      'nextCursor': null,
      'hasMoreHistory': false,
    });
    server.socket.chunk(_subscribeThread, [
      _turnUpdate(_assistant('latest', 2, r'Energy is $E=mc^2$.'),
          sequence: 13),
    ]);
    await tester.pumpAndSettle();
    final earlier = find.byKey(const ValueKey('earlier'));
    final latest = find.byKey(const ValueKey('latest'));
    expect(find.byType(T3TurnItemTile), findsNWidgets(2));
    expect(
        tester.getTopLeft(earlier).dy, lessThan(tester.getTopLeft(latest).dy));
    expect(find.text('Load earlier turns'), findsNothing);
    expect(streaming, findsNothing);
  });

  _testApp('clears a sent message and preserves a rejected draft',
      (tester, server) async {
    await server.mountWorkspace(tester);
    await server.openExistingThread(tester);
    final composer = _field('Message');
    await tester.enterText(composer, 'Hello\nfrom Android');
    await _tap(tester, 'Send');
    expect(
      server.socket.commands.single,
      containsPair('type', 'message.dispatch'),
    );
    expect(
      server.socket.commands.single['text'],
      'Hello\nfrom Android',
    );
    expect(tester.widget<TextField>(composer).controller!.text, isEmpty);

    await tester.enterText(composer, 'Keep this draft');
    server.socket.nextDispatchError = 'Message rejected by the server';
    await _tap(tester, 'Send');
    expect(
      tester.widget<TextField>(composer).controller!.text,
      'Keep this draft',
    );
    expect(
      find.descendant(
        of: find.byType(SnackBar),
        matching: find.textContaining('Message rejected by the server'),
      ),
      findsOneWidget,
    );
    expect(server.controller.isConnected, isTrue);
  });

  _testApp('interrupts the active run and force-stops the thread',
      (tester, server) async {
    await server.mountWorkspace(tester);
    await server.openExistingThread(tester, activeRun: true);
    await _tap(tester, 'Stop');
    expect(
        server.socket.commands.single, containsPair('type', 'run.interrupt'));
    expect(server.socket.commands.single, containsPair('runId', 'run-1'));
    await _tapThreadMenu(tester, 'Force stop');
    expect(server.socket.payload(_forceStopThread), {'threadId': 'thread-1'});
  });

  _testApp('dispatches the response to a matching inline approval',
      (tester, server) async {
    await server.mountWorkspace(tester);
    await server.openExistingThread(
      tester,
      items: [
        {
          ...turnItem('approval_request', id: 'approval-item', ordinal: 1),
          'requestId': 'approval-1',
          'requestKind': 'command',
          'prompt': 'Run the widget checks?',
          'status': 'waiting',
        },
      ],
      requests: [
        _runtimeRequest('other-request', status: 'resolved'),
        _runtimeRequest('approval-1'),
      ],
    );

    expect(find.text('Run the widget checks?'), findsOneWidget);
    await tester.enterText(_field('Feedback (optional)'), 'Run the tests');
    await _tap(tester, 'Accept');
    final response = server.socket.commands.single;
    expect(response, containsPair('type', 'runtime-request.respond'));
    expect(response, containsPair('requestId', 'approval-1'));
    expect(response, containsPair('decision', 'accept'));
    expect(response, containsPair('feedback', 'Run the tests'));
  });

  _testApp('submits and dismisses inline user input', (tester, server) async {
    await server.mountWorkspace(tester);
    await server.openExistingThread(
      tester,
      items: [
        {
          ...turnItem('user_input_request', id: 'input-item', ordinal: 1),
          'requestId': 'input-1',
          'questions': [
            {
              'id': 'scope',
              'header': 'Scope',
              'question': 'Which checks should run?',
              'options': [],
            },
          ],
          'status': 'waiting',
        },
      ],
      requests: [_runtimeRequest('input-1', kind: 'user_input')],
    );
    await tester.enterText(_field('Answer'), 'Unit tests');
    await _tap(tester, 'Submit');
    expect(server.socket.commands.single, containsPair('requestId', 'input-1'));
    expect(server.socket.commands.single['answers'], {
      'scope': ['Unit tests'],
    });
    await _tap(tester, 'Dismiss');
    expect(
      server.socket.commands.last,
      containsPair('type', 'thread.user-input.dismiss'),
    );
    expect(server.socket.commands.last, containsPair('requestId', 'input-1'));
  });

  _testApp('dispatches the model and mode changes made in the picker',
      (tester, server) async {
    await server.mountWorkspace(tester);
    await server.openExistingThread(tester);
    await _tap(tester, 'gpt-6.2-sol · approval-required · default');
    await _tap(tester, 'Apply');
    expect(server.socket.commands, isEmpty);
    await _tap(tester, 'gpt-6.2-sol · approval-required · default');
    await tester.tap(find.byType(DropdownButtonFormField<String>).first);
    await tester.pumpAndSettle();
    await _tap(tester, 'Antigravity');
    await tester.tap(find.byType(DropdownButtonFormField<T3RuntimeMode>));
    await tester.pumpAndSettle();
    await _tap(tester, 'Auto-accept edits');
    await _tap(tester, 'Plan mode');
    await _tap(tester, 'Apply');
    final commands = server.socket.commands;
    expect(commands.map((command) => command['type']), [
      'thread.model-selection.set',
      'thread.runtime-mode.set',
      'thread.interaction-mode.set',
    ]);
    expect(commands[0]['modelSelection'], {..._antigravity, 'options': []});
    expect(commands[1], containsPair('runtimeMode', 'auto-accept-edits'));
    expect(commands[2], containsPair('interactionMode', 'plan'));
  });

  _testApp('renames, pins, unpins, and archives threads from their menus',
      (tester, server) async {
    await server.mountWorkspace(tester);
    await _tapThreadMenu(tester, 'Rename');
    await tester.enterText(_field('Title'), 'Renamed thread');
    await _tap(tester, 'Save');
    await _tapThreadMenu(tester, 'Pin');
    await tester.tap(find.byTooltip('Thread actions').first);
    await tester.pumpAndSettle();
    await _tap(tester, 'Unpin');
    await _tapThreadMenu(tester, 'Archive');
    final commands = server.socket.commands;
    expect(commands.map((command) => command['type']), [
      'thread.metadata.update',
      'thread.pin',
      'thread.unpin',
      'thread.archive',
    ]);
    expect(commands.first, containsPair('title', 'Renamed thread'));
    expect(commands[2], containsPair('threadId', 'thread-1'));
    expect(commands.last, containsPair('threadId', 'thread-2'));
  });

  _testApp('keeps the active thread and composer available while reconnecting',
      (tester, server) async {
    await server.mountWorkspace(tester);
    await server.openExistingThread(tester);
    await tester.enterText(_field('Message'), 'Unsent draft');
    unawaited(server.socket.drop());
    await tester.pump();
    expect(find.text('Reconnecting to T3…'), findsOneWidget);
    expect(find.byType(T3ThreadView), findsOneWidget);
    expect(tester.widget<TextField>(_field('Message')).controller!.text,
        'Unsent draft');
    expect(
      tester.widget<FilledButton>(_button<FilledButton>('Send')).onPressed,
      isNull,
    );

    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('Reconnecting to T3…'), findsNothing);
    expect(find.byType(T3ThreadView), findsOneWidget);
    expect(server.socket.payload(_subscribeThread)['afterSequence'], 11);
    expect(tester.widget<TextField>(_field('Message')).controller!.text,
        'Unsent draft');
  });
}

Finder _field(String label) => find.byWidgetPredicate(
      (widget) => widget is TextField && widget.decoration?.labelText == label,
      description: 'field labeled "$label"',
    );

Finder _button<T extends ButtonStyleButton>(String label) => find.ancestor(
      of: find.text(label),
      matching: find.byWidgetPredicate((widget) => widget is T),
    );

Future<void> _tap(WidgetTester tester, String label) async {
  await tester.pump();
  final target = find.text(label).last;
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _tapThreadMenu(WidgetTester tester, String action) async {
  await tester.tap(find.byTooltip('Thread actions').last);
  await tester.pumpAndSettle();
  await _tap(tester, action);
}

void _testApp(
  String name,
  Future<void> Function(WidgetTester, _Server) test,
) {
  testWidgets(name, (tester) async {
    final server = _Server();
    try {
      await test(tester, server);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      final disconnect = server.controller.disconnect();
      await tester.pump(const Duration(seconds: 3));
      await disconnect;
      server.controller.dispose();
      await tester.pump();
    }
  });
}

final class _Server {
  final _store = MemoryProfileStore();
  final _now = DateTime.parse(timestamp);
  final _httpBase = Uri.parse('http://127.0.0.1:32000');
  final openedUris = <Uri>[];
  final sshCommands = <String>[];
  final historyRequests = <(String, String?)>[];
  final history = Completer<Map<String, Object?>>();
  late _Socket socket;
  HostProfile? connectedHost;
  HostSecret? connectedSecret;
  bool webUiOpens = true;
  bool requiresHostKey = false;
  bool hostKeyAccepted = false;
  bool remoteRunning = true;
  int starts = 0;
  int _ids = 0;

  late final controller = T3AppController(
    store: _store,
    keepAlive: _KeepAlive(),
    sshConnect: (profile, secret, {required prompt, setup}) async {
      connectedHost = profile;
      connectedSecret = secret;
      if (requiresHostKey && !hostKeyAccepted) {
        hostKeyAccepted = await prompt(const HostKeyChallenge(
          label: 'builder.invalid',
          algorithm: 'ssh-ed25519',
          fingerprint: 'SHA256:example-fingerprint',
        ));
        if (!hostKeyAccepted) throw StateError('Host key rejected');
      }
      return SshConnection(client: _Ssh(this));
    },
    tunnelOpener: ({required openForward, required remotePort}) async => (
      httpBaseUrl: _httpBase,
      wsBaseUrl: _httpBase.replace(scheme: 'ws'),
      close: () async {},
    ),
    httpRequests: (
      descriptor: (_) async => const T3EnvironmentDescriptor(
            environmentId: 'build',
            label: 'Build environment',
            serverVersion: '0.1.13',
            orchestrationProtocolVersion: 2,
            os: 'linux',
            arch: 'arm64',
          ),
      exchange: (_, {required credential}) async => T3AccessToken(
            accessToken: 'session-token',
            tokenType: 'Bearer',
            expiresInSeconds: 1800,
            scope: 'orchestration:write',
            issuedAt: _now,
          ),
      ticket: (_, {required accessToken}) async =>
          T3WebSocketTicket(ticket: 'ws-ticket', expiresAt: _now),
      history: (_, {required accessToken, required threadId, cursor}) {
        historyRequests.add((threadId, cursor));
        return history.future;
      },
    ),
    webSocketOpener: (_) => socket = _Socket(),
    idGenerator: () => 'test-${++_ids}',
    clock: () => _now,
  );

  Future<void> mount(WidgetTester tester, {bool withHost = true}) async {
    if (withHost) {
      await _store.writeProfile(
        HostProfile(
          id: 'host-1',
          label: 'Build machine',
          hostName: 'builder.invalid',
          user: 'developer',
          port: 22,
        ),
        const HostSecret(password: 'test-password'),
      );
    }
    await tester.pumpWidget(T3App(
      controller: controller,
      openWebUi: (uri) async {
        openedUris.add(uri);
        return webUiOpens;
      },
    ));
    await tester.pumpAndSettle();
  }

  Future<void> mountWorkspace(WidgetTester tester) async {
    await mount(tester);
    await _tap(tester, 'Connect');
    socket.chunk(_subscribeShell, [
      _shellSnapshot,
      {'kind': 'synchronized'}
    ]);
    await tester.pumpAndSettle();
  }

  Future<void> openExistingThread(
    WidgetTester tester, {
    bool hasHistory = false,
    bool activeRun = false,
    List<Map<String, Object?>> items = const [],
    List<Map<String, Object?>> requests = const [],
  }) async {
    await _tap(tester, 'Codex thread');
    socket.chunk(_subscribeThread, [
      _threadSnapshot(
        hasHistory: hasHistory,
        activeRun: activeRun,
        items: items,
        requests: requests,
      ),
    ]);
    await tester.pumpAndSettle();
  }
}

final class _KeepAlive extends ConnectionKeepAlive {
  @override
  Future<void> setEnabled(
    bool enabled, {
    bool verifyNative = false,
    bool downloadActive = false,
  }) async {}
}

final class _Ssh extends Fake implements SSHClient {
  _Ssh(this.server);

  final _Server server;
  final _done = Completer<void>();

  @override
  Future<void> get done => _done.future;

  @override
  void close() => _done.complete();

  @override
  Future<SSHRunResult> runWithResult(
    String command, {
    bool runInPty = false,
    bool stdout = true,
    bool stderr = true,
    Map<String, String>? environment,
  }) async {
    server.sshCommands.add(command);
    if (command.contains('command -v t3')) return _result('/usr/bin/t3\n');
    if (command.contains('nohup')) {
      server.starts++;
      server.remoteRunning = true;
      return _result('1234\n');
    }
    if (command.contains('kill -0')) {
      final kind = server.starts > 0 ? 'started' : 'external';
      return _result(
        '{"executable":"/usr/bin/t3","pid":1234,"remotePort":4388,'
        '"origin":"http://127.0.0.1:4388","serverKind":"$kind"}\n',
      );
    }
    if (command.contains('server-runtime.json') && command.contains('cat')) {
      return server.remoteRunning
          ? _result('{"pid":1234,"port":4388,"origin":"http://127.0.0.1:4388"}')
          : _result('', exitCode: 40);
    }
    if (command.contains('auth pairing create')) {
      return _result('{"credential":"test-credential"}');
    }
    throw StateError('Unexpected SSH command: $command');
  }

  SSHRunResult _result(String text, {int exitCode = 0}) {
    final bytes = Uint8List.fromList(utf8.encode(text));
    return SSHRunResult(
      output: bytes,
      stdout: bytes,
      stderr: Uint8List(0),
      exitCode: exitCode,
      exitSignal: null,
    );
  }
}

final class _Socket extends Fake implements WebSocketChannel {
  final _incoming = StreamController<String>();
  final _sent = <Map<String, Object?>>[];
  String? nextDispatchError;

  @override
  final Future<void> ready = Future.value();

  @override
  Stream<String> get stream => _incoming.stream;

  @override
  late final WebSocketSink sink = _Sink(this);

  Map<String, Object?> _request(String tag) =>
      _sent.lastWhere((frame) => frame['tag'] == tag);

  Map<String, Object?> payload(String tag) =>
      _request(tag)['payload'] as Map<String, Object?>;

  List<Map<String, Object?>> get commands => [
        for (final frame in _sent)
          if (frame['tag'] == _dispatchCommand)
            frame['payload'] as Map<String, Object?>,
      ];

  void _receive(Map<String, Object?> frame) => _incoming.add(jsonEncode(frame));

  void chunk(String tag, List<Map<String, Object?>> items) => _receive({
        '_tag': 'Chunk',
        'requestId': _request(tag)['id'],
        'values': items,
      });

  Future<void> drop() => _incoming.close();

  void write(String data) {
    final frame = jsonDecode(data) as Map<String, Object?>;
    _sent.add(frame);
    final tag = frame['tag'];
    final result = switch (tag) {
      'server.getConfig' => _config,
      _dispatchCommand => {'sequence': 13},
      _forceStopThread => {'stopped': true},
      _ => null,
    };
    if (result == null) return;

    final error = tag == _dispatchCommand ? nextDispatchError : null;
    if (error != null) nextDispatchError = null;
    _receive({
      '_tag': 'Exit',
      'requestId': frame['id'],
      'exit': error == null
          ? {'_tag': 'Success', 'value': result}
          : {
              '_tag': 'Failure',
              'cause': [
                {
                  '_tag': 'Fail',
                  'error': {'_tag': 'DispatchError', 'message': error},
                },
              ],
            },
    });
  }
}

final class _Sink extends Fake implements WebSocketSink {
  _Sink(this.socket);

  final _Socket socket;

  @override
  void add(Object? data) => socket.write(data as String);

  @override
  Future<void> close([int? closeCode, String? closeReason]) async {
    if (!socket._incoming.isClosed) unawaited(socket.drop());
  }
}

Map<String, Object?> _provider(String id, String label, String model) => {
      'instanceId': id,
      'driver': id,
      'displayName': label,
      'enabled': true,
      'installed': true,
      'status': 'ready',
      'supportedRuntimeModes': ['approval-required', 'auto-accept-edits'],
      'showInteractionModeToggle': true,
      'models': [
        {'slug': model, 'name': model, 'capabilities': null},
      ],
    };

final _config = {
  'environment': {
    'environmentId': 'build',
    'label': 'Build environment',
    'serverVersion': '0.1.13',
  },
  'cwd': '/workspace',
  'providers': [
    _provider('codex', 'Codex', 'gpt-6.2-sol'),
    _provider('antigravity', 'Antigravity', 'gemini-pro'),
  ],
};

Map<String, Object?> _project(String id, String title,
        {Map<String, Object?>? model}) =>
    {
      'id': id,
      'title': title,
      'workspaceRoot': '/workspace/$id',
      'defaultModelSelection': model,
      'pinnedAt': null,
      'archivedAt': null,
    };

Map<String, Object?> _shellThread(
  String id,
  String title,
  Map<String, Object?> model, {
  bool active = false,
}) =>
    {
      ...appThread(id, title: title),
      'providerInstanceId': model['instanceId'],
      'modelSelection': model,
      'status': active ? 'waiting' : 'idle',
      'pinnedAt': active ? timestamp : null,
      'pendingRuntimeRequest': active
          ? {'id': 'approval-1', 'kind': 'command', 'createdAt': timestamp}
          : null,
      'latestVisibleMessage': null,
    };

final _shellSnapshot = <String, Object?>{
  'kind': 'snapshot',
  'snapshot': {
    'schemaVersion': 2,
    'snapshotSequence': 8,
    'projects': [
      _project('project-1', 'App project', model: _codex),
      _project('project-2', 'Other project'),
    ],
    'threads': [
      _shellThread('thread-1', 'Codex thread', _codex, active: true),
      _shellThread('thread-2', 'Antigravity thread', _antigravity),
    ],
    'archivedThreads': [],
  },
};

Map<String, Object?> _threadSnapshot({
  String id = 'thread-1',
  String title = 'Codex thread',
  bool hasHistory = false,
  bool activeRun = false,
  List<Map<String, Object?>> items = const [],
  List<Map<String, Object?>> requests = const [],
}) =>
    {
      'kind': 'snapshot',
      'snapshotSequence': 11,
      'hasMoreHistory': hasHistory,
      'historyCursor': hasHistory ? 'earlier/1' : null,
      'projection': {
        'thread': {...appThread(id, title: title), 'modelSelection': _codex},
        'runs': [
          if (activeRun)
            {
              'id': 'run-1',
              'threadId': id,
              'ordinal': 1,
              'providerInstanceId': 'codex',
              'modelSelection': _codex,
              'status': 'running',
              'requestedAt': timestamp,
              'startedAt': timestamp,
              'completedAt': null,
            },
        ],
        'runtimeRequests': requests,
        'turnItems': items,
        'visibleTurnItems': items.map(_visible).toList(),
        'messages': [],
        'plans': [],
        'subagents': [],
      },
    };

Map<String, Object?> _runtimeRequest(
  String id, {
  String kind = 'command',
  String status = 'pending',
}) =>
    {
      'id': id,
      'nodeId': 'node-1',
      'kind': kind,
      'status': status,
      'createdAt': timestamp,
      'resolvedAt': status == 'pending' ? null : timestamp,
    };

Map<String, Object?> _assistant(
  String id,
  int ordinal,
  String text, {
  bool streaming = false,
}) =>
    {
      ...turnItem('assistant_message', id: id, ordinal: ordinal),
      'messageId': 'message-$id',
      'text': text,
      'streaming': streaming,
    };

Map<String, Object?> _visible(Map<String, Object?> item) => {
      'position': item['ordinal'],
      'visibility': 'local',
      'sourceThreadId': item['threadId'],
      'sourceItemId': item['id'],
      'item': item,
    };

Map<String, Object?> _turnUpdate(
  Map<String, Object?> item, {
  required int sequence,
}) =>
    {
      'kind': 'event',
      'sequence': sequence,
      'event': {
        'id': 'event-$sequence',
        'threadId': item['threadId'],
        'type': 'turn-item.updated',
        'occurredAt': timestamp,
        'payload': item,
      },
    };
