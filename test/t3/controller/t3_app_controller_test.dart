import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:android_ssh_codex/src/connection_keep_alive.dart';
import 'package:android_ssh_codex/src/diagnostics.dart';
import 'package:android_ssh_codex/src/ports/port_forward_manager.dart';
import 'package:android_ssh_codex/src/profiles/host_profile.dart';
import 'package:android_ssh_codex/src/profiles/profile_store.dart';
import 'package:android_ssh_codex/src/t3/controller/t3_app_controller.dart';
import 'package:android_ssh_codex/src/t3/model/t3_server_config.dart';
import 'package:android_ssh_codex/src/t3/model/t3_thread_models.dart';
import 'package:android_ssh_codex/src/t3/rpc/t3_rpc_errors.dart';
import 'package:android_ssh_codex/src/t3/transport/t3_errors.dart';
import 'package:android_ssh_codex/src/t3/transport/t3_http_auth_client.dart';
import 'package:android_ssh_codex/src/transport/connection_setup.dart';
import 'package:android_ssh_codex/src/transport/ssh_connector.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../state/t3_models_and_commands_test.dart'
    show modelSelection, timestamp, turnItem;
import '../state/t3_shell_reducer_test.dart' show appThread;

void main() {
  _test('connects in stage order and tears down the local session', (h) async {
    final c = h.controller;
    final stages = <T3ConnectionStage>[];
    c.addListener(() {
      final stage = c.stage;
      if (stage != null && (stages.isEmpty || stages.last != stage)) {
        stages.add(stage);
      }
    });

    await h.connect();
    expect(c.phase, T3ConnectionPhase.connected, reason: c.lastError?.message);
    expect(c.lastError, isNull);
    expect(c.selectedHost, h.profile);
    expect(c.discoveredServer?.serverKind, 'external');
    expect(c.environment?.environmentId, 'environment-1');
    expect(c.serverConfig?.cwd, '/workspace');
    expect(stages, T3ConnectionStage.values);
    expect(h.events, [
      'keepAlive:true',
      'ssh',
      'find',
      'runtime',
      'probe',
      'tunnel',
      'descriptor',
      'pairing',
      'exchange',
      'ticket:token-1',
      'websocket',
      'server.getConfig',
      'orchestration.subscribeShell',
    ]);
    expect(h.wsUri.path, '/ws');
    expect(h.wsUri.queryParameters, containsPair('wsTicket', 'ticket-1'));
    expect(h.wsUri.queryParameters, containsPair('orchestrationProtocol', '2'));
    expect(c.webUiBaseUrl, h.httpBase);
    expect(await c.buildAuthenticatedWebUiUri(), h.httpBase.resolve('/'));
    expect(
      (await c.buildAuthenticatedWebUiUri(threadId: 'thread/a')).pathSegments,
      ['threads', 'thread/a'],
    );

    await c.disconnect();
    expect(c.phase, T3ConnectionPhase.disconnected);
    expect(c.webUiBaseUrl, isNull);
    expect(c.stage, isNull);
    expect(c.discoveredServer, isNull);
    expect(c.environment, isNull);
    expect(c.serverConfig, isNull);
    await expectLater(c.buildAuthenticatedWebUiUri(), throwsStateError);
    expect(h.ssh.single.closeCalls, 1);
    expect(h.tunnelCloses, 1);
    expect(h.sockets.single.closeCalls, 1);
    expect(h.keepAlive.isEnabled, isFalse);
    expect(h.starts, 0);
    expect(h.remoteRunning, isTrue);
  });

  _test('connects when enabling keep-alive fails', (h) async {
    final failure = PlatformException(code: 'keep_alive_failed');
    h.keepAlive.enableError = failure;
    final failures = <Map<String, Object?>>[];

    await Diagnostics.relayWhile((event, fields) {
      if (event == 't3.keepAliveEnableFailed') failures.add(fields);
    }, h.connect);

    expect(h.controller.isConnected, isTrue);
    expect(h.controller.lastError, isNull);
    expect(h.sshAttempts, 1);
    expect(h.keepAlive.isEnabled, isFalse);
    expect(failures, [Diagnostics.errorFields(failure)]);
  });

  _test('server start requires explicit opt-in', (h) async {
    h.remoteRunning = false;
    final c = h.controller;
    await h.connect();
    expect(c.phase, T3ConnectionPhase.disconnected);
    expect(c.lastError?.stage, T3ConnectionStage.discovery);
    expect(c.lastError?.rawError, isA<T3DiscoveryException>());
    expect(c.lastError?.canAutoStartServer, isTrue);
    expect(h.starts, 0);
    expect(h.events, isNot(contains('tunnel')));
    expect(h.ssh.single.closeCalls, 1);
    expect(h.keepAlive.isEnabled, isFalse);

    await h.connect(allowAutoStart: true);
    expect(c.isConnected, isTrue);
    expect(c.discoveredServer?.serverKind, 'started');
    expect(h.starts, 1);
    await c.disconnect();
    expect(h.remoteRunning, isTrue);
  });

  _test('retry ticket authorization once with a new bearer token', (h) async {
    await h.connect();
    await h.controller.disconnect();
    h.rejectedTickets = 1;

    await h.connect();

    expect(h.controller.isConnected, isTrue);
    expect(h.tickets, ['token-1', 'token-1', 'token-2']);
    expect(h.pairings, 2);
  });

  _test('second ticket 401 fails explicitly and evicts both tokens', (h) async {
    h.rejectedTickets = 2;
    final c = h.controller;

    await h.connect();
    expect(c.phase, T3ConnectionPhase.disconnected);
    expect(c.lastError?.stage, T3ConnectionStage.auth);
    expect(c.lastError?.canAutoStartServer, isFalse);
    expect(c.lastError?.rawError,
        isA<T3AuthException>().having((e) => e.statusCode, 'status', 401));
    expect(h.tickets, ['token-1', 'token-2']);
    expect(h.pairings, 2);
    expect(h.sockets, isEmpty);
    expect(h.ssh.single.closeCalls, 1);
    expect(h.tunnelCloses, 1);
    expect(h.keepAlive.isEnabled, isFalse);

    await h.connect();
    expect(c.isConnected, isTrue);
    expect(h.tickets.last, 'token-3');
  });

  _test('rejects incompatible descriptor before authentication', (h) async {
    const failure = T3ProtocolMismatchException(
      expectedVersion: 2,
      actualVersion: 3,
      message: 'Expected orchestration protocol 2, received 3.',
    );
    h.descriptorError = failure;
    final c = h.controller;

    await h.connect();

    expect(c.phase, T3ConnectionPhase.disconnected);
    expect(c.lastError?.stage, T3ConnectionStage.descriptor);
    expect(c.lastError?.rawError, same(failure));
    expect(c.lastError?.message, contains(failure.message));
    expect(c.lastError?.canAutoStartServer, isFalse);
    expect(h.pairings, 0);
    expect(h.ssh.single.closeCalls, 1);
    expect(h.tunnelCloses, 1);
    expect(h.keepAlive.isEnabled, isFalse);
  });

  _test('collects shell, thread and history updates, and dispatches commands',
      (h) async {
    final c = h.controller;
    await h.connect();
    final socket = h.sockets.single;
    socket.chunk('orchestration.subscribeShell', [
      _shellSnapshot,
      {'kind': 'synchronized'},
    ]);
    await c.selectThread('thread-1');
    await pumpEventQueue(times: 1);
    expect(c.projects.map((project) => project.id),
        ['pinned', 'alpha', 'project-1']);
    expect(c.threadsForProject('project-1').map((thread) => thread.id),
        ['pinned-thread', 'recent-thread', 'thread-1']);
    expect(c.shellState.isSynchronized, isTrue);
    expect(socket.payload('orchestration.subscribeThread'), {
      'threadId': 'thread-1',
      'requestCompletionMarker': true,
      'acceptBoundedSnapshot': true,
    });
    socket.chunk('orchestration.subscribeThread', [
      _threadSnapshot('thread-1'),
      {'kind': 'synchronized'},
      _turnUpdate,
    ]);
    await pumpEventQueue(times: 1);
    expect(c.activeThreadState.sequence, 12);
    expect(c.activeThreadState.isSynchronized, isTrue);
    expect(
        c.activeThreadState.projection?.visibleTurnItems.single.id, 'latest');

    final page = Completer<Map<String, Object?>>();
    h.historyPage = page.future;
    final loading = c.loadOlderHistory();
    expect(c.isLoadingOlderHistory, isTrue);
    await c.loadOlderHistory();
    expect(h.historyRequests, [('token-1', 'thread-1', 'older/page')]);
    page.complete({
      'snapshotSequence': 12,
      'items': [_visible(_assistant('older', 1))],
      'nextCursor': null,
      'hasMoreHistory': false,
    });
    await loading;
    expect(
        c.activeThreadState.projection?.visibleTurnItems.map((item) => item.id),
        ['older', 'latest']);
    expect(c.isLoadingOlderHistory, isFalse);
    await c.loadOlderHistory();
    expect(h.historyRequests, hasLength(1));

    final originalStream = socket.requestId('orchestration.subscribeThread');
    final selection = T3ModelSelection.fromJson(modelSelection);
    final id = await c.createThread(
      projectId: 'project-1',
      title: 'New thread',
      modelSelection: selection,
      runtimeMode: T3RuntimeMode.approvalRequired,
      interactionMode: T3InteractionMode.defaultMode,
      branch: 'main',
    );
    expect(id, 'id-1');
    expect(c.activeThreadId, id);
    expect(c.activeThreadState.projection, isNull);
    expect(socket.sent,
        contains(equals({'_tag': 'Interrupt', 'requestId': originalStream})));
    expect(socket.payload('orchestration.subscribeThread')['threadId'], id);
    socket.chunk('orchestration.subscribeThread', [_threadSnapshot(id)]);
    await pumpEventQueue(times: 1);

    final sending =
        c.sendMessage(threadId: id, text: 'Hello', modelSelection: selection);
    expect(c.isDispatchingCommand, isTrue);
    await sending;
    expect(c.isDispatchingCommand, isFalse);
    await c.interruptActiveRun(id);
    await c.forceStopThread(id);
    await c.respondToApproval(
      threadId: id,
      requestId: 'approval-1',
      decision: T3ApprovalDecision.acceptForSession,
      feedback: 'Continue',
    );
    await c.respondToUserInput(
      threadId: id,
      requestId: 'input-1',
      answers: {
        'choice': ['A']
      },
    );
    await c.dismissUserInput(threadId: id, requestId: 'input-2');
    await c.updateModelSelection(id, selection);
    await c.updateRuntimeMode(id, T3RuntimeMode.autoAcceptEdits);
    await c.updateInteractionMode(id, T3InteractionMode.plan);
    await c.renameThread(id, 'Renamed');
    await c.setThreadArchived(id, archived: true);
    await c.setThreadArchived(id, archived: false);
    await c.setThreadPinned(id, pinned: true);
    await c.setThreadPinned(id, pinned: false);
    expect(socket.payload('orchestration.forceStopThread'), {'threadId': id});
    final commands = socket.commands;
    expect(commands.map((command) => command['type']), [
      'thread.create',
      'message.dispatch',
      'run.interrupt',
      'runtime-request.respond',
      'runtime-request.respond',
      'thread.user-input.dismiss',
      'thread.model-selection.set',
      'thread.runtime-mode.set',
      'thread.interaction-mode.set',
      'thread.metadata.update',
      'thread.archive',
      'thread.unarchive',
      'thread.pin',
      'thread.unpin',
    ]);
    expect(commands.first, {
      'type': 'thread.create',
      'commandId': 'id-2',
      'threadId': id,
      'createdBy': 'user',
      'creationSource': 'mobile',
      'projectId': 'project-1',
      'title': 'New thread',
      'modelSelection': modelSelection,
      'runtimeMode': 'approval-required',
      'interactionMode': 'default',
      'branch': 'main',
      'worktreePath': null,
      'createdAt': timestamp,
    });
    expect(commands[1], {
      'type': 'message.dispatch',
      'commandId': 'id-3',
      'threadId': id,
      'createdBy': 'user',
      'creationSource': 'mobile',
      'messageId': 'id-4',
      'text': 'Hello',
      'attachments': [],
      'modelSelection': modelSelection,
      'createdAt': timestamp,
    });
    expect(commands[2]['runId'], 'run-1');
    expect(commands[3]['decision'], 'acceptForSession');
    expect(commands[3]['feedback'], 'Continue');
    expect(commands[4]['answers'], {
      'choice': ['A']
    });
    expect(commands[5]['requestId'], 'input-2');
    expect(commands[9]['title'], 'Renamed');
    expect(commands.map((command) => command['commandId']).toSet(),
        hasLength(commands.length));
  });

  _test('command errors reach the caller and leave live streams open',
      (h) async {
    final c = h.controller;
    await h.connect();
    await c.selectThread('thread-1');
    final socket = h.sockets.single..holdCommands = true;
    socket.chunk('orchestration.subscribeShell', [_shellSnapshot]);
    socket
        .chunk('orchestration.subscribeThread', [_threadSnapshot('thread-1')]);
    await pumpEventQueue(times: 1);

    const dispatch = 'orchestration.dispatchCommand';
    final sending = expectLater(
      c.sendMessage(
        threadId: 'thread-1',
        text: 'Hello',
        modelSelection: T3ModelSelection.fromJson(modelSelection),
      ),
      throwsA(isA<T3RpcException>()
          .having((error) => error.errorTag, 'errorTag', 'DispatchError')),
    );
    socket.fail(dispatch, {'_tag': 'DispatchError', 'message': 'Rejected'});
    await sending;
    expect(c.isConnected, isTrue);
    expect(c.isDispatchingCommand, isFalse);

    final renaming = expectLater(
      c.renameThread('thread-1', 'Renamed'),
      throwsA(isA<T3RpcAuthorizationException>()),
    );
    socket.fail(dispatch, {
      '_tag': 'EnvironmentAuthorizationError',
      'message': 'Missing write permission',
      'requiredScope': 'orchestration:write',
    });
    await renaming;
    expect(c.isConnected, isTrue);
    expect(c.isDispatchingCommand, isFalse);
    expect(c.lastError, isNull);

    socket.chunk('orchestration.subscribeShell', [
      {'kind': 'synchronized'},
    ]);
    socket.chunk('orchestration.subscribeThread', [_turnUpdate]);
    await pumpEventQueue(times: 1);

    expect(c.shellState.isSynchronized, isTrue);
    expect(c.activeThreadState.sequence, 12);
    expect(socket.closeCalls, 0);
    expect(h.ssh.single.closeCalls, 0);
    expect(h.tunnelCloses, 0);
    expect(h.delays, isEmpty);
  });

  _test('HTTP history errors clear loading and preserve the connection',
      (h) async {
    final c = h.controller;
    await h.connect();
    await c.selectThread('thread-1');
    final socket = h.sockets.single;
    socket
        .chunk('orchestration.subscribeThread', [_threadSnapshot('thread-1')]);
    await pumpEventQueue(times: 1);

    final page = Completer<Map<String, Object?>>();
    h.historyPage = page.future;
    final failure = T3HttpException(
      uri: h.httpBase,
      statusCode: 503,
      message: 'History unavailable',
    );
    final loadingStates = <bool>[];
    void trackLoading() => loadingStates.add(c.isLoadingOlderHistory);
    c.addListener(trackLoading);
    final loading = expectLater(c.loadOlderHistory(), throwsA(same(failure)));
    expect(c.isLoadingOlderHistory, isTrue);
    page.completeError(failure);
    await loading;
    c.removeListener(trackLoading);

    expect(loadingStates, [true, false]);
    expect(c.isLoadingOlderHistory, isFalse);
    expect(c.activeThreadState.historyCursor, 'older/page');
    expect(c.isConnected, isTrue);
    expect(c.lastError, isNull);
    expect(socket.closeCalls, 0);
    expect(h.ssh.single.closeCalls, 0);
    expect(h.tunnelCloses, 0);
  });

  _test('retries with backoff and resumes streams without replaying a command',
      (h) async {
    final c = h.controller;
    await h.connect();
    final first = h.sockets.single;
    first.chunk('orchestration.subscribeShell', [_shellSnapshot]);
    await c.selectThread('thread-1');
    first.chunk('orchestration.subscribeThread',
        [_threadSnapshot('thread-1'), _turnUpdate]);
    await pumpEventQueue(times: 1);

    first.holdCommands = true;
    final rejected = expectLater(
        c.sendMessage(
          threadId: 'thread-1',
          text: 'Try once',
          modelSelection: T3ModelSelection.fromJson(modelSelection),
        ),
        throwsA(isA<T3RpcTransportException>()));
    expect(first.commands, hasLength(1));
    await first.drop();
    await rejected;
    await pumpEventQueue(times: 1);
    expect(c.phase, T3ConnectionPhase.reconnecting);
    expect(c.lastError?.stage, T3ConnectionStage.websocket);
    expect(c.activeThreadId, 'thread-1');
    expect(h.ssh.single.closeCalls, 1);
    expect(h.keepAlive.isEnabled, isFalse);
    expect(h.delays, [const Duration(seconds: 1)]);

    h.sshFailures = 1;
    expect(h.sshAttempts, 1);
    await h.fireRetry();
    expect(h.sshAttempts, 2);
    expect(c.phase, T3ConnectionPhase.reconnecting);
    expect(c.lastError?.stage, T3ConnectionStage.ssh);
    expect(h.delays, [const Duration(seconds: 1), const Duration(seconds: 2)]);
    await h.fireRetry();

    expect(c.isConnected, isTrue);
    expect(c.lastError, isNull);
    expect(h.pairings, 1);
    final resumed = h.sockets.last;
    expect(resumed.payload('orchestration.subscribeShell')['afterSequence'], 8);
    expect(resumed.payload('orchestration.subscribeThread'), {
      'threadId': 'thread-1',
      'afterSequence': 12,
      'requestCompletionMarker': true,
      'acceptBoundedSnapshot': true,
    });
    expect(resumed.commands, isEmpty);
    expect(c.activeThreadState.sequence, 12);

    await resumed.drop();
    await pumpEventQueue(times: 1);
    expect(h.delays.last, const Duration(seconds: 1));
    await c.disconnect();
    expect(h.timers.last.isActive, isFalse);
    await h.fireRetry();
    expect(c.phase, T3ConnectionPhase.disconnected);
    expect(c.lastError, isNull);
    expect(h.sshAttempts, 3);
    expect(h.ssh.map((client) => client.closeCalls), [1, 1]);
    expect(h.tunnelCloses, 2);
    expect(h.sockets.map((socket) => socket.closeCalls), [1, 1]);
    expect(h.keepAlive.isEnabled, isFalse);
    expect(h.remoteRunning, isTrue);
    expect(h.starts, 0);
  });

  for (final (stage, failure) in [
    (
      T3ConnectionStage.descriptor,
      const T3ProtocolMismatchException(
        expectedVersion: 2,
        actualVersion: 3,
        message: 'Expected orchestration protocol 2, received 3.',
      ),
    ),
    (
      T3ConnectionStage.ssh,
      const HostKeyMismatchException('Test host', 'expected', 'actual'),
    ),
  ]) {
    _test('stops reconnecting on ${failure.runtimeType}', (h) async {
      final c = h.controller;
      await h.connect();
      await h.sockets.single.drop();
      await pumpEventQueue(times: 1);
      expect(c.phase, T3ConnectionPhase.reconnecting);

      if (stage == T3ConnectionStage.ssh) {
        h.sshError = failure;
      } else {
        h.descriptorError = failure;
      }
      await h.fireRetry();

      expect(c.phase, T3ConnectionPhase.disconnected);
      expect(c.lastError?.stage, stage);
      expect(c.lastError?.rawError, same(failure));
      expect(h.delays, [const Duration(seconds: 1)]);
      expect(h.timers.single.isActive, isFalse);
      expect(h.sshAttempts, 2);
    });
  }

  _test('stops after five reconnect attempts', (h) async {
    await h.connect();
    h.sshFailures = 10;
    await h.sockets.single.drop();
    await pumpEventQueue(times: 1);
    for (final seconds in [1, 2, 4, 8, 15]) {
      expect(h.delays.last, Duration(seconds: seconds));
      await h.fireRetry();
    }
    expect(h.sshAttempts, 6);
    expect(h.delays, hasLength(5));
    expect(h.controller.phase, T3ConnectionPhase.disconnected);
    expect(h.controller.lastError?.stage, T3ConnectionStage.ssh);
    expect(h.keepAlive.isEnabled, isFalse);
  });

  _test('protocol defects surface without retrying the socket', (h) async {
    await h.connect();

    h.sockets.single.receive({'_tag': 'Defect', 'defect': 'server failed'});
    await pumpEventQueue(times: 1);

    expect(h.controller.phase, T3ConnectionPhase.disconnected);
    expect(h.controller.lastError?.stage, T3ConnectionStage.shell);
    expect(
        h.controller.lastError?.rawError,
        isA<T3RpcTransportException>().having((e) => e.reason, 'reason',
            T3RpcTransportFailureReason.serverDefect));
    expect(h.delays, isEmpty);
    expect(h.tunnelCloses, 1);
    expect(h.ssh.single.closeCalls, 1);
  });

  _test('malformed server config fails at config and closes the session',
      (h) async {
    h.config = {..._config, 'providers': 'invalid'};

    await h.connect();

    expect(h.controller.phase, T3ConnectionPhase.disconnected);
    expect(h.controller.lastError?.stage, T3ConnectionStage.config);
    expect(h.controller.lastError?.rawError, isA<T3SchemaException>());
    expect(h.sockets.single.closeCalls, 1);
    expect(h.tunnelCloses, 1);
    expect(h.ssh.single.closeCalls, 1);
    expect(h.keepAlive.isEnabled, isFalse);
  });

  _test('preserves a shell authorization failure during setup', (h) async {
    h.rejectShell = true;

    await h.connect();

    expect(h.controller.phase, T3ConnectionPhase.disconnected);
    expect(h.controller.lastError?.stage, T3ConnectionStage.shell);
    expect(
        h.controller.lastError?.rawError, isA<T3RpcAuthorizationException>());
    expect(h.tickets, ['token-1']);
    expect(h.delays, isEmpty);
    expect(h.sockets.single.closeCalls, 1);
    expect(h.tunnelCloses, 1);
    expect(h.ssh.single.closeCalls, 1);
    expect(h.keepAlive.isEnabled, isFalse);
  });

  _test('disconnect closes a tunnel that arrives after cancellation',
      (h) async {
    final tunnel = Completer<T3Tunnel>();
    h.pendingTunnel = tunnel.future;
    final connecting = h.connect();
    await pumpEventQueue(times: 1);
    expect(h.controller.stage, T3ConnectionStage.tunnel);

    await h.controller.disconnect();
    await connecting;
    tunnel.complete(h.newTunnel());
    await pumpEventQueue(times: 1);

    expect(h.controller.phase, T3ConnectionPhase.disconnected);
    expect(h.controller.lastError, isNull);
    expect(h.events, isNot(contains('descriptor')));
    expect(h.tunnelCloses, 1);
    expect(h.ssh.single.closeCalls, 1);
  });
}

void _test(String name, Future<void> Function(_Harness) body) {
  test(name, () async {
    final h = _Harness();
    try {
      await body(h);
    } finally {
      await h.controller.disconnect();
      h.controller.dispose();
    }
  });
}

final class _Harness {
  _Harness() {
    controller = T3AppController(
      store: MemoryProfileStore(),
      keepAlive: keepAlive,
      idGenerator: () => 'id-${++ids}',
      clock: () => now,
      sshConnect: _connect,
      tunnelOpener: _openTunnel,
      httpRequests: (
        descriptor: _descriptor,
        exchange: _exchange,
        ticket: _ticket,
        history: _history,
      ),
      webSocketOpener: (uri) {
        events.add('websocket');
        wsUri = uri;
        final socket = _Socket(events, config, rejectShell: rejectShell);
        sockets.add(socket);
        return socket;
      },
      reconnectTimer: (delay, callback) {
        final timer = _ManualTimer(delay, callback);
        timers.add(timer);
        return timer;
      },
    );
  }

  final profile = HostProfile(
    id: 'test-host',
    label: 'Test host',
    hostName: 'test.invalid',
    user: 'me',
    port: 22,
  );
  final now = DateTime.parse(timestamp);
  final httpBase = Uri.parse('http://127.0.0.1:32000');
  final events = <String>[];
  final ssh = <_Ssh>[];
  final sockets = <_Socket>[];
  final timers = <_ManualTimer>[];
  List<Duration> get delays => timers.map((timer) => timer.delay).toList();

  Future<void> fireRetry() async {
    timers.last.fire();
    await pumpEventQueue(times: 1);
  }

  final historyRequests = <(String, String, String?)>[];
  late final keepAlive = _KeepAlive(events);
  late final T3AppController controller;
  late Uri wsUri;
  Future<T3Tunnel>? pendingTunnel;
  Future<Map<String, Object?>>? historyPage;
  Object? sshError;
  Object? descriptorError;
  Map<String, Object?> config = _config;
  bool rejectShell = false;
  bool remoteRunning = true;
  int starts = 0;
  int pairings = 0;
  int sshAttempts = 0;
  int sshFailures = 0;
  int rejectedTickets = 0;
  int tunnelCloses = 0;
  int ids = 0;
  List<String> get tickets => events
      .where((e) => e.startsWith('ticket:'))
      .map((e) => e.split(':')[1])
      .toList();

  Future<void> connect({bool allowAutoStart = false}) => controller.connectHost(
        profile,
        onHostKey: (_) async => true,
        allowAutoStart: allowAutoStart,
      );

  Future<SshConnection> _connect(
    HostProfile host,
    HostSecret secret, {
    required HostKeyPrompt prompt,
    ConnectionSetup? setup,
  }) async {
    sshAttempts++;
    events.add('ssh');
    if (sshError case final error?) throw error;
    if (sshFailures > 0) {
      sshFailures--;
      throw StateError('SSH connection failed');
    }
    final client = _Ssh(this);
    ssh.add(client);
    return SshConnection(client: client);
  }

  Future<T3Tunnel> _openTunnel({
    required PortForwardOpener openForward,
    required int remotePort,
  }) async {
    expectSync(remotePort, 4388);
    events.add('tunnel');
    return pendingTunnel ?? newTunnel();
  }

  T3Tunnel newTunnel() => (
        httpBaseUrl: httpBase,
        wsBaseUrl: httpBase.replace(scheme: 'ws'),
        close: () async {
          tunnelCloses++;
        },
      );

  Future<T3EnvironmentDescriptor> _descriptor(Uri url) async {
    expectSync(url, httpBase);
    events.add('descriptor');
    if (descriptorError case final error?) throw error;
    return const T3EnvironmentDescriptor(
      environmentId: 'environment-1',
      label: 'Test host',
      serverVersion: '0.1.13',
      orchestrationProtocolVersion: 2,
      os: 'linux',
      arch: 'arm64',
    );
  }

  Future<T3AccessToken> _exchange(Uri url, {required String credential}) async {
    expectSync(credential, 'credential-$pairings');
    expectSync(url, httpBase);
    events.add('exchange');
    return T3AccessToken(
      accessToken: 'token-$pairings',
      tokenType: 'Bearer',
      expiresInSeconds: 3600,
      scope: 'orchestration:read',
      issuedAt: now,
    );
  }

  Future<T3WebSocketTicket> _ticket(Uri url,
      {required String accessToken}) async {
    expectSync(url, httpBase);
    events.add('ticket:$accessToken');
    if (rejectedTickets > 0) {
      rejectedTickets--;
      throw const T3AuthException(
        reason: T3AuthFailureReason.unauthorized,
        message: 'HTTP 401',
        statusCode: 401,
      );
    }
    return T3WebSocketTicket(ticket: 'ticket-$pairings', expiresAt: now);
  }

  Future<Map<String, Object?>> _history(
    Uri url, {
    required String accessToken,
    required String threadId,
    String? cursor,
  }) {
    expectSync(url, httpBase);
    historyRequests.add((accessToken, threadId, cursor));
    return historyPage!;
  }
}

final class _ManualTimer implements Timer {
  _ManualTimer(this.delay, this.callback);

  final Duration delay;
  final void Function() callback;
  @override
  bool isActive = true;
  @override
  int tick = 0;

  @override
  void cancel() => isActive = false;

  void fire() {
    if (!isActive) return;
    isActive = false;
    tick++;
    callback();
  }
}

final class _KeepAlive extends ConnectionKeepAlive {
  _KeepAlive(this.events);
  final List<String> events;
  Object? enableError;

  @override
  bool isEnabled = false;

  @override
  Future<void> setEnabled(
    bool enabled, {
    bool verifyNative = false,
    bool downloadActive = false,
  }) async {
    events.add('keepAlive:$enabled');
    final error = enableError;
    if (enabled && error != null) throw error;
    isEnabled = enabled;
  }
}

final class _Ssh extends Fake implements SSHClient {
  _Ssh(this.harness);
  final _Harness harness;
  final _done = Completer<void>();
  int closeCalls = 0;

  @override
  Future<void> get done => _done.future;

  @override
  void close() {
    closeCalls++;
    _done.complete();
  }

  @override
  Future<SSHRunResult> runWithResult(
    String command, {
    bool runInPty = false,
    bool stdout = true,
    bool stderr = true,
    Map<String, String>? environment,
  }) async {
    if (command.contains('command -v t3')) {
      harness.events.add('find');
      return _result('/usr/bin/t3\n');
    }
    if (command.contains('nohup')) {
      expectSync(command, contains('/usr/bin/t3'));
      harness.events.add('start');
      harness.starts++;
      harness.remoteRunning = true;
      return _result('1234\n');
    }
    if (command.contains('kill -0')) {
      harness.events.add('probe');
      final kind = harness.starts > 0 ? 'started' : 'external';
      return _result(
        '{"executable":"/usr/bin/t3","pid":1234,"remotePort":4388,'
        '"origin":"http://127.0.0.1:4388","serverKind":"$kind"}\n',
      );
    }
    if (command.contains('cat') && command.contains('server-runtime.json')) {
      harness.events.add('runtime');
      return harness.remoteRunning
          ? _result('{"pid":1234,"port":4388,"origin":"http://127.0.0.1:4388"}')
          : _result('', exitCode: 40);
    }
    if (command.contains('auth pairing create')) {
      expectSync(command, contains('/usr/bin/t3'));
      harness.events.add('pairing');
      return _result('{"credential":"credential-${++harness.pairings}"}');
    }
    throw StateError('Unexpected SSH command: $command');
  }

  static SSHRunResult _result(String text, {int exitCode = 0}) {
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
  _Socket(this.events, this.config, {required this.rejectShell});
  final List<String> events;
  final Map<String, Object?> config;
  final bool rejectShell;
  final _incoming = StreamController<Object?>();
  final sent = <Map<String, Object?>>[];
  int closeCalls = 0;
  bool holdCommands = false;

  @override
  final Future<void> ready = Future.value();

  @override
  Stream<Object?> get stream => _incoming.stream;

  @override
  late final WebSocketSink sink = _Sink(this);

  Map<String, Object?> _request(String tag) =>
      sent.lastWhere((frame) => frame['tag'] == tag);
  String requestId(String tag) => _request(tag)['id'] as String;
  Map<String, Object?> payload(String tag) =>
      _request(tag)['payload'] as Map<String, Object?>;
  List<Map<String, Object?>> get commands => [
        for (final frame in sent)
          if (frame['tag'] == 'orchestration.dispatchCommand')
            frame['payload'] as Map<String, Object?>,
      ];

  void receive(Object? frame) => _incoming.add(jsonEncode(frame));
  Future<void> drop() => _incoming.close();

  void chunk(String tag, List<Map<String, Object?>> items) => receive({
        '_tag': 'Chunk',
        'requestId': requestId(tag),
        'values': items,
      });

  void fail(String tag, Map<String, Object?> error) => receive({
        '_tag': 'Exit',
        'requestId': requestId(tag),
        'exit': {
          '_tag': 'Failure',
          'cause': [
            {'_tag': 'Fail', 'error': error},
          ],
        },
      });
}

final class _Sink extends Fake implements WebSocketSink {
  _Sink(this.socket);
  final _Socket socket;

  @override
  void add(Object? data) {
    final frame = jsonDecode(data as String) as Map<String, Object?>;
    socket.sent.add(frame);
    if (frame['_tag'] != 'Request') return;
    final tag = frame['tag'] as String;
    socket.events.add(tag);
    if (tag == 'orchestration.subscribeShell' && socket.rejectShell) {
      socket.fail(tag, {
        '_tag': 'EnvironmentAuthorizationError',
        'message': 'Missing shell permission',
        'requiredScope': 'orchestration:read',
      });
      return;
    }
    final result = switch (tag) {
      'server.getConfig' => socket.config,
      'orchestration.dispatchCommand' when !socket.holdCommands => {
          'sequence': 13
        },
      'orchestration.forceStopThread' => {'stopped': true},
      _ => null,
    };
    if (result != null) {
      socket.receive({
        '_tag': 'Exit',
        'requestId': frame['id'],
        'exit': {'_tag': 'Success', 'value': result},
      });
    }
  }

  @override
  Future<void> close([int? closeCode, String? closeReason]) async {
    socket.closeCalls++;
    if (!socket._incoming.isClosed) unawaited(socket._incoming.close());
  }
}

const _config = {
  'environment': {
    'environmentId': 'environment-1',
    'label': 'Test host',
    'serverVersion': '0.1.13',
  },
  'cwd': '/workspace',
  'providers': <Object?>[],
};

Map<String, Object?> _project(String id, String title,
        {bool pinned = false, bool archived = false}) =>
    {
      'id': id,
      'title': title,
      'workspaceRoot': '/workspace/$id',
      'defaultModelSelection': modelSelection,
      if (pinned) 'pinnedAt': timestamp,
      if (archived) 'archivedAt': timestamp,
    };

Map<String, Object?> _thread(String id,
        {bool pinned = false, bool recent = false}) =>
    {
      ...appThread(id),
      'status': 'idle',
      'latestRunId': null,
      'activeRunId': null,
      'pendingRuntimeRequest': null,
      'latestVisibleMessage': null,
      'latestUserMessageAt': null,
      'hasActionableProposedPlan': false,
      'itemCount': 0,
      'visibleItemCount': 0,
      if (pinned) 'pinnedAt': timestamp,
      if (recent) 'updatedAt': '2026-12-03T07:45:00.000Z',
    };

final _shellSnapshot = <String, Object?>{
  'kind': 'snapshot',
  'snapshot': {
    'schemaVersion': 2,
    'snapshotSequence': 8,
    'projects': [
      _project('project-1', 'Workspace'),
      _project('pinned', 'Zebra', pinned: true),
      _project('alpha', 'Alpha'),
      _project('archived', 'Archived', archived: true),
    ],
    'threads': [
      _thread('thread-1'),
      _thread('recent-thread', recent: true),
      _thread('pinned-thread', pinned: true),
    ],
    'archivedThreads': <Object?>[],
  },
};

Map<String, Object?> _threadSnapshot(String id) => {
      'kind': 'snapshot',
      'snapshotSequence': 11,
      'hasMoreHistory': true,
      'historyCursor': 'older/page',
      'projection': {
        'thread': appThread(id),
        'runs': [
          {
            'id': 'run-1',
            'threadId': id,
            'ordinal': 1,
            'providerInstanceId': 'codex',
            'modelSelection': modelSelection,
            'status': 'running',
            'requestedAt': timestamp,
            'startedAt': timestamp,
            'completedAt': null,
          },
        ],
        'runtimeRequests': <Object?>[],
        'turnItems': <Object?>[],
        'visibleTurnItems': <Object?>[],
        'messages': <Object?>[],
        'plans': <Object?>[],
        'subagents': <Object?>[],
      },
    };

Map<String, Object?> _assistant(String id, int ordinal) => {
      ...turnItem('assistant_message', id: id, ordinal: ordinal),
      'messageId': 'message-$id',
      'text': 'Response',
      'streaming': false,
    };

Map<String, Object?> _visible(Map<String, Object?> item) => {
      'position': item['ordinal'],
      'visibility': 'local',
      'sourceThreadId': item['threadId'],
      'sourceItemId': item['id'],
      'item': item,
    };

final _turnUpdate = <String, Object?>{
  'kind': 'event',
  'sequence': 12,
  'event': {
    'id': 'event-12',
    'threadId': 'thread-1',
    'type': 'turn-item.updated',
    'occurredAt': timestamp,
    'payload': _assistant('latest', 2),
  },
};
