import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:android_ssh_codex/src/attachment_media.dart';
import 'package:android_ssh_codex/src/attachments.dart';
import 'package:android_ssh_codex/src/connection_keep_alive.dart';
import 'package:android_ssh_codex/src/connection_network.dart';
import 'package:android_ssh_codex/src/diagnostics.dart';
import 'package:android_ssh_codex/src/ports/port_discovery.dart';
import 'package:android_ssh_codex/src/ports/port_forward.dart';
import 'package:android_ssh_codex/src/ports/port_forward_manager.dart';
import 'package:android_ssh_codex/src/profiles/host_profile.dart';
import 'package:android_ssh_codex/src/profiles/profile_store.dart';
import 'package:android_ssh_codex/src/profiles/secure_key_value_store.dart';
import 'package:android_ssh_codex/src/t3/controller/t3_app_controller.dart';
import 'package:android_ssh_codex/src/t3/model/t3_server_config.dart';
import 'package:android_ssh_codex/src/t3/model/t3_shell_models.dart';
import 'package:android_ssh_codex/src/t3/model/t3_thread_models.dart';
import 'package:android_ssh_codex/src/t3/rpc/t3_rpc_errors.dart';
import 'package:android_ssh_codex/src/t3/transport/t3_asset_loader.dart';
import 'package:android_ssh_codex/src/t3/transport/t3_attachment_uploader.dart';
import 'package:android_ssh_codex/src/t3/transport/t3_errors.dart';
import 'package:android_ssh_codex/src/t3/transport/t3_http_auth_client.dart';
import 'package:android_ssh_codex/src/t3/transport/t3_thread_notifications.dart';
import 'package:android_ssh_codex/src/transport/connection_setup.dart';
import 'package:android_ssh_codex/src/transport/download_queue.dart';
import 'package:android_ssh_codex/src/transport/file_download.dart';
import 'package:android_ssh_codex/src/transport/resumable_download.dart';
import 'package:android_ssh_codex/src/transport/ssh_connector.dart';
import 'package:android_ssh_codex/src/ui/widgets/t3_thread_link_scope.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart'
    show MethodCall, MethodChannel, PlatformException, StandardMethodCodec;
import 'package:flutter_test/flutter_test.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../state/t3_models_and_commands_test.dart'
    show modelSelection, timestamp, turnItem;
import '../state/t3_shell_reducer_test.dart' show appThread;

void main() {
  _ControllerTestBinding();

  _test(
    'notifies for live shell changes and dismisses read or opened threads',
    (h) async {
      await h.connect();
      final socket = h.sockets.single;
      const shell = 'orchestration.subscribeShell';
      const completed = {
        'status': 'completed',
        'latestRunCompletedAt': timestamp,
        'lastVisitedAt': '2026-12-02T07:00:00.000Z',
      };
      socket.chunk(shell, [
        {
          'kind': 'snapshot',
          'snapshot': {
            'schemaVersion': 2,
            'snapshotSequence': 8,
            'projects': [],
            'threads': [
              {..._thread('already-done'), ...completed},
              _thread('completed'),
              _thread('approval'),
              _thread('failed'),
              _subagentThread('child', 'approval'),
            ],
            'archivedThreads': [],
          },
        },
        {'kind': 'synchronized'},
      ]);
      await pumpEventQueue(times: 1);
      expect(h.notifications.shown, isEmpty);
      expect(
        h.controller.threadById('already-done')?.displayStatus,
        T3ThreadDisplayStatus.done,
      );

      socket.chunk(shell, [
        _shellThreadUpdate(9, {..._thread('completed'), ...completed}),
        _shellThreadUpdate(10, {
          ..._thread('approval'),
          'pendingRuntimeRequest': _notificationRequest('req-1', 'approval'),
        }),
        _shellThreadUpdate(11, {
          ..._subagentThread('child', 'approval'),
          'pendingRuntimeRequest': _notificationRequest('req-2', 'user_input'),
        }),
        _shellThreadUpdate(12, {
          ..._thread('failed'),
          'status': 'failed',
          'latestRunStartedAt': timestamp,
        }),
      ]);
      await pumpEventQueue(times: 1);
      expect(
        h.notifications.shown.map((event) => (event.threadId, event.kind)),
        [
          ('completed', T3NotificationKind.completed),
          ('approval', T3NotificationKind.approval),
          ('child', T3NotificationKind.userInput),
          ('failed', T3NotificationKind.failed),
        ],
      );
      expect(h.notifications.cancelled, isEmpty);

      await h.controller.selectThread('approval');
      socket.chunk(shell, [
        _shellThreadUpdate(13, {
          ..._thread('completed'),
          ...completed,
          'lastVisitedAt': '2026-12-02T08:00:00.000Z',
        }),
      ]);
      await pumpEventQueue(times: 1);
      expect(h.notifications.cancelled, ['approval', 'completed']);
    },
  );

  _test(
    'active thread alerts are shown in the background and clear on resume',
    (h) async {
      const shell = 'orchestration.subscribeShell';
      const thread = 'orchestration.subscribeThread';
      const id = 'thread-1';
      final c = h.controller;
      await h.connect();
      final socket = h.sockets.single;
      socket.chunk(shell, [
        _shellSnapshot,
        {'kind': 'synchronized'},
      ]);
      await pumpEventQueue(times: 1);
      await c.selectThread(id);
      expect(h.notifications.cancelled, [id]);
      h.notifications.cancelled.clear();

      socket.chunk(thread, [_threadSnapshot(id)]);
      socket.chunk(shell, [
        _shellThreadUpdate(9, {
          ..._thread(id),
          'pendingRuntimeRequest': _notificationRequest('req-1', 'approval'),
        }),
      ]);
      await pumpEventQueue(times: 1);
      expect(h.notifications.shown, isEmpty);

      c.enterBackground();
      socket.chunk(shell, [
        _shellThreadUpdate(10, {
          ..._thread(id),
          'pendingRuntimeRequest': _notificationRequest('req-2', 'user_input'),
        }),
      ]);
      socket.chunk(thread, [
        {
          ..._turnUpdate,
          'event': {
            'id': 'event-12',
            'threadId': id,
            'type': 'turn-item.updated',
            'occurredAt': timestamp,
            'payload': {
              ...turnItem('secret_request', id: 'credential'),
              'label': 'Credential',
              'reason': 'Connect an account',
              'secretStatus': 'pending',
            },
          },
        },
      ]);
      socket.chunk(shell, [
        _shellThreadUpdate(11, {..._thread(id), 'status': 'running'}),
      ]);
      await pumpEventQueue(times: 1);
      expect(
        h.notifications.shown.map((event) => (event.threadId, event.kind)),
        [
          (id, T3NotificationKind.userInput),
          (id, T3NotificationKind.secretRequest),
        ],
      );
      expect(h.notifications.cancelled, isEmpty);

      final probe = c.restoreForegroundConnection();
      await pumpEventQueue(times: 1);
      expect(h.notifications.cancelled, [id]);
      socket.succeed('server.probe', value: {});
      await probe;
    },
  );

  _test('notification failures leave the SSH and WebSocket session usable', (
    h,
  ) async {
    final failures = <Map<String, Object?>>[];
    h.notifications.fail = true;
    await Diagnostics.relayWhile(
      (event, fields) {
        if (event == 't3.notificationFailed') failures.add(fields);
      },
      () async {
        await h.connect();
        final socket = h.sockets.single;
        socket.chunk('orchestration.subscribeShell', [
          _shellSnapshot,
          {'kind': 'synchronized'},
          _shellThreadUpdate(9, {
            ..._thread('thread-1'),
            'pendingRuntimeRequest': _notificationRequest('req-1', 'approval'),
          }),
        ]);
        await pumpEventQueue(times: 1);
        expect(failures, [containsPair('errorType', 'StateError')]);
        await h.controller.selectThread('thread-1');
        await pumpEventQueue(times: 1);
        expect(failures, hasLength(2));
        expect(h.controller.isConnected, isTrue);
        expect(h.ssh.single.closeCalls, 0);
        expect(socket.closeCalls, 0);
        expect(
          socket.payload('orchestration.subscribeThread')['threadId'],
          'thread-1',
        );
      },
    );
  });

  _test('opens a notification immediately with a connected session', (h) async {
    await h.connect();
    await h.controller.openThreadFromNotification('recent-thread');
    await h.controller.openThreadFromNotification('  ');
    expect(h.controller.activeThreadId, 'recent-thread');
    expect(
      h.sockets.single.payload('orchestration.subscribeThread')['threadId'],
      'recent-thread',
    );
    expect(h.notifications.cancelled, ['recent-thread']);
  });

  _test('opens a buffered notification after the first full shell snapshot', (
    h,
  ) async {
    final c = h.controller;
    const shell = 'orchestration.subscribeShell';
    await c.openThreadFromNotification('pinned-thread');
    await h.connect();
    final socket = h.sockets.single;
    socket.chunk(shell, [_shellEnrichment]);
    await pumpEventQueue(times: 1);
    expect(c.activeThreadId, isNull);

    socket.chunk(shell, [_shellSnapshot]);
    await pumpEventQueue(times: 1);
    expect(c.activeThreadId, 'pinned-thread');
    expect(
      socket.payload('orchestration.subscribeThread')['threadId'],
      'pinned-thread',
    );
    expect(h.notifications.cancelled, ['pinned-thread']);
  });

  _test(
    'opens a buffered notification when the snapshot arrives during setup',
    (h) async {
      final c = h.controller;
      var snapshotDuringSetup = false;
      c.addListener(() {
        if (c.phase == T3ConnectionPhase.connecting &&
            c.shellState.snapshotSequence == 8) {
          snapshotDuringSetup = true;
        }
      });
      h.initialShellSnapshot = _shellSnapshot;
      await c.openThreadFromNotification('pinned-thread');
      await h.connect();
      await pumpEventQueue(times: 1);
      expect(snapshotDuringSetup, isTrue);
      expect(c.activeThreadId, 'pinned-thread');
      expect(
        h.sockets.single.payload('orchestration.subscribeThread')['threadId'],
        'pinned-thread',
      );
    },
  );

  _test('foreground checks keep-alive and preserves a healthy session',
      (h) async {
    final c = h.controller;
    await h.connect();
    final socket = h.sockets.single;
    c.enterBackground();
    expect(c.isConnected, isTrue);
    expect(socket.closeCalls, 0);

    final probe = c.restoreForegroundConnection();
    await pumpEventQueue(times: 1);
    expect(h.keepAlive.verifications, 1);
    expect(socket.payload('server.probe'), isEmpty);
    socket.succeed('server.probe', value: {});
    await probe;
    expect(h.sshAttempts, 1);
    expect(c.isConnected, isTrue);

    final rejected = expectLater(
        c.restoreForegroundConnection(), throwsA(isA<T3RpcException>()));
    await pumpEventQueue(times: 1);
    socket.fail('server.probe', _rejectedRequest);
    await rejected;
    expect(c.isConnected, isTrue);
    expect(socket.closeCalls, 0);

    await c.disconnect();
    await c.restoreForegroundConnection();
    expect(c.phase, T3ConnectionPhase.disconnected);
    expect(h.sshAttempts, 1);
    expect(h.events.where((tag) => tag == 'server.probe'), hasLength(2));
  });

  _test('a foreground probe timeout triggers a reconnect', (h) async {
    await h.connect();
    final c = h.controller;
    // Expire the probe without waiting for five real seconds.
    await runZoned(
      c.restoreForegroundConnection,
      zoneSpecification: ZoneSpecification(
        createTimer: (self, parent, zone, delay, callback) =>
            parent.createTimer(
          zone,
          delay == const Duration(seconds: 5) ? Duration.zero : delay,
          callback,
        ),
      ),
    );
    expect(c.phase, T3ConnectionPhase.reconnecting);
    expect(c.lastError?.stage, T3ConnectionStage.websocket);
    expect(c.lastError?.rawError, isA<TimeoutException>());
    expect(h.sockets.single.closeCalls, 1);
    expect(h.delays, [const Duration(seconds: 1)]);
    await h.fireRetry();
    expect(c.isConnected, isTrue);
    expect(h.sshAttempts, 2);
  });

  _test('background pauses a pending retry and foreground expedites it',
      (h) async {
    await h.connect();
    await h.sockets.single.drop();
    await pumpEventQueue(times: 1);
    final c = h.controller;
    expect(c.phase, T3ConnectionPhase.reconnecting);
    expect(h.timers.single.isActive, isTrue);
    c.enterBackground();
    expect(h.timers.single.isActive, isFalse);
    await h.fireRetry();
    expect(h.sshAttempts, 1);
    await c.restoreForegroundConnection();
    expect(c.isConnected, isTrue);
    expect(h.sshAttempts, 2);
  });

  _test('foreground checks an in-flight setup deadline', (h) async {
    final tunnel = Completer<T3Tunnel>();
    h.pendingTunnel = tunnel.future;
    final connection = h.connect();
    await pumpEventQueue(times: 1);
    final c = h.controller;
    expect(c.stage, T3ConnectionStage.tunnel);
    c.enterBackground();
    h.now = h.now.add(const Duration(seconds: 31));
    await c.restoreForegroundConnection();
    await connection;
    expect(c.lastError?.stage, T3ConnectionStage.tunnel);
    expect(c.lastError?.rawError, isA<TimeoutException>());
    expect(h.sshAttempts, 1);
    tunnel.complete(h.newTunnel());
    await pumpEventQueue(times: 1);
    expect(h.tunnelCloses, 1);
  });

  _test('Android network changes probe or expedite a reconnect while active',
      (h) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(ConnectionNetwork.channel, (call) async {
      expect(call.method, 'snapshot');
      return {'networkPresent': false};
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(ConnectionNetwork.channel, null));

    Future<void> switchNetwork(
      String name, {
      bool available = true,
      bool Function()? until,
    }) async {
      const codec = StandardMethodCodec();
      await messenger.handlePlatformMessage(
        ConnectionNetwork.channel.name,
        codec.encodeMethodCall(MethodCall('networkChanged', {
          'activeNetwork': name,
          'networkPresent': available,
        })),
        null,
      );
      if (until == null) {
        await Future<void>.delayed(const Duration(milliseconds: 600));
        await pumpEventQueue(times: 20);
        return;
      }

      const timeout = Duration(seconds: 3);
      final elapsed = Stopwatch()..start();
      while (!until()) {
        if (elapsed.elapsed >= timeout) {
          throw TimeoutException(
              'Timed out waiting for network $name', timeout);
        }
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
    }

    await h.connect();
    final c = h.controller;
    c.observeNetwork();
    await pumpEventQueue(times: 1);
    final socket = h.sockets.single;
    await switchNetwork('lost', available: false);
    expect(h.events, isNot(contains('server.probe')));
    c.enterBackground();
    await switchNetwork('wifi');
    expect(h.events, isNot(contains('server.probe')));
    final foreground = c.restoreForegroundConnection();
    await pumpEventQueue(times: 1);
    socket.succeed('server.probe', value: {});
    await foreground;

    await switchNetwork(
      'mobile',
      until: () => h.events.where((tag) => tag == 'server.probe').length == 2,
    );
    expect(h.events.where((tag) => tag == 'server.probe'), hasLength(2));
    await socket.drop();
    await pumpEventQueue(times: 1);
    expect(c.phase, T3ConnectionPhase.reconnecting);
    await switchNetwork('new-wifi', until: () => c.isConnected);
    expect(c.isConnected, isTrue);
    expect(h.timers.single.isActive, isFalse);
    expect(h.sshAttempts, 2);

    await c.disconnect();
    await switchNetwork('new-mobile');
    expect(h.sshAttempts, 2);
  });

  _test('keeps separate drafts through thread switches and reconnects',
      (h) async {
    await h.connect();
    final c = h.controller;
    var changes = 0;
    c.addListener(() => changes++);
    c.setDraftTextForThread('thread-1', 'one');
    c.setDraftTextForThread('thread-2', 'two');
    expect(changes, 0);
    await c.selectThread('thread-1');
    await c.selectThread('thread-2');
    await c.reconnectNow(onHostKey: (_) async => true);
    expect(c.draftTextForThread('thread-1'), 'one');
    expect(c.draftTextForThread('thread-2'), 'two');
    c.setDraftTextForThread('thread-2', '');
    expect(c.draftTextForThread('thread-2'), '');

    final otherHost = HostProfile(
      id: 'another-host',
      label: 'Another host',
      hostName: 'other.invalid',
      user: 'me',
      port: 22,
    );
    await c.connectHost(otherHost, onHostKey: (_) async => true);
    expect(c.draftTextForThread('thread-1'), '');
    c.setDraftTextForThread('thread-1', 'another draft');
    await c.deleteProfile(otherHost.id);
    expect(c.draftTextForThread('thread-1'), '');
    await h.connect();
    c.setDraftTextForThread('thread-1', 'back home');
    await c.disconnect();
    expect(c.draftTextForThread('thread-1'), '');
  });

  _test(
    'navigates back through child threads and falls back to shell lineage',
    (h) async {
      await h.connect();
      final c = h.controller;
      final socket = h.sockets.single;
      const subscription = 'orchestration.subscribeThread';
      socket.chunk('orchestration.subscribeShell', [
        _shellSnapshot,
        {
          'kind': 'thread.updated',
          'sequence': 9,
          'location': 'active',
          'thread': {
            ..._subagentThread('child', 'thread-1'),
            'latestVisibleMessage': {
              'id': 'child-message',
              'role': 'assistant',
              'text': 'Review ready',
              'updatedAt': timestamp,
            },
          },
        },
      ]);
      await pumpEventQueue(times: 1);

      await c.selectThread('thread-1');
      await c.openChildThread('child');
      await c.openChildThread('child');
      expect(
          socket.commands.single,
          allOf(
            containsPair('type', 'thread.visit'),
            containsPair('threadId', 'child'),
          ));
      expect(c.parentThreadIdForActive, 'thread-1');
      expect(c.parentThreadTitleForActive, 'Existing thread');
      await c.openChildThread('grandchild');
      expect(c.parentThreadIdForActive, 'child');

      for (final target in ['child', 'thread-1', null]) {
        await c.navigateBackFromThread();
        expect(c.activeThreadId, target);
        if (target != null) {
          expect(socket.payload(subscription)['threadId'], target);
        }
      }
      expect(c.canNavigateToParent, isFalse);

      await c.selectThread('recent-thread');
      await c.openChildThread('child');
      expect(c.parentThreadIdForActive, 'recent-thread');
      await c.selectThread('child');
      expect(c.parentThreadIdForActive, 'thread-1');
      await c.navigateBackFromThread();
      expect(c.activeThreadId, 'thread-1');
    },
  );

  _test('merges live shell subagents, projection records, and thread family', (
    h,
  ) async {
    await h.connect();
    final c = h.controller;
    final socket = h.sockets.single;
    final running = _subagentThread('running', 'thread-1', status: 'running');
    final newer = {
      ..._subagentThread('newer', 'thread-1'),
      'updatedAt': '2026-12-03T07:45:00.000Z',
    };
    final archived = {
      ..._subagentThread('archived-child', 'thread-1'),
      'archivedAt': timestamp,
      'updatedAt': '2026-12-01T07:45:00.000Z',
    };
    socket.chunk('orchestration.subscribeShell', [
      _shellSnapshot,
      for (final (index, thread) in [running, newer, archived].indexed)
        {
          'kind': 'thread.updated',
          'sequence': 9 + index,
          'location': thread['archivedAt'] == null ? 'active' : 'archive',
          'thread': thread,
        },
    ]);
    await pumpEventQueue(times: 1);
    expect(c.activeSubagentsForParent('thread-1').map((thread) => thread.id), [
      'running',
      'newer',
    ]);
    expect(c.activeThreadSubagents, isEmpty);

    await c.selectThread('thread-1');
    final snapshot = _threadSnapshot('thread-1');
    (snapshot['projection'] as Map<String, Object?>)['subagents'] = [
      {
        'id': 'subagent-1',
        'threadId': 'thread-1',
        'parentNodeId': 'parent-node',
        'origin': 'app_owned',
        'driver': 'codex',
        'providerInstanceId': 'codex',
        'prompt': 'Review the changes',
        'childThreadId': 'running',
        'title': 'Review',
        'status': 'completed',
        'result': 'Review result',
      },
      {
        'id': 'subagent-2',
        'threadId': 'thread-1',
        'parentNodeId': 'parent-node',
        'origin': 'app_owned',
        'driver': 'codex',
        'providerInstanceId': 'codex',
        'prompt': 'Check the tests',
        'childThreadId': 'freshly-spawned',
        'status': 'queued',
        'modelSelection': {'model': 'test-model'},
      },
    ];
    socket.chunk('orchestration.subscribeThread', [snapshot]);
    await pumpEventQueue(times: 1);

    final live = c.activeThreadSubagents;
    expect(live.map((summary) => summary.threadId), [
      'running',
      'freshly-spawned',
      'newer',
    ]);
    expect(live.first.status, 'running');
    expect(live.first.resultPreview, 'Review result');
    expect(live[1].model, 'test-model');
    expect(live[1].isActive, isTrue);

    const familyTag = 'orchestration.getThreadFamily';
    final loading = c.loadSubagentsForThread('thread-1');
    expect(socket.payload(familyTag), {'threadId': 'thread-1'});
    socket.succeed(
      familyTag,
      value: {
        'threads': [
          _thread('thread-1'),
          _thread('unrelated'),
          _subagentThread('running', 'thread-1'),
          _subagentThread('descendant', 'running'),
          archived,
        ],
      },
    );
    final family = await loading;
    expect(family.map((summary) => summary.threadId), [
      'running',
      'freshly-spawned',
      'newer',
      'descendant',
      'archived-child',
    ]);
    expect(family.first.status, 'running');
    expect(family.first.resultPreview, 'Review result');
  });

  _test(
    'preserves delegated thread IDs and rejects links to other environments',
    (h) async {
      await h.connect();
      final c = h.controller;
      final socket = h.sockets.single;
      const id = 'thread:delegated-task:command%3Amcp%3A123';
      await c.selectThread('thread-1');
      await c.openThreadLink(
        parseT3ThreadUri('t3-thread://v2/environment-1/$id')!,
      );
      expect(socket.payload('orchestration.subscribeThread')['threadId'], id);
      expect(c.parentThreadIdForActive, 'thread-1');

      await expectLater(
        c.openThreadLink(
          parseT3ThreadUri('t3-thread://v2/other-env/thread-x')!,
        ),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            'This thread link belongs to another T3 environment.',
          ),
        ),
      );
      expect(c.activeThreadId, id);
      expect(c.isConnected, isTrue);
    },
  );

  _test('streams, clears, and isolates failures in prompt suggestions',
      (h) async {
    const tag = 'orchestration.subscribePromptSuggestion';
    const thread = 'orchestration.subscribeThread';
    final events = <String>[];
    await Diagnostics.relayWhile((event, _) => events.add(event), () async {
      await h.connect();
      final c = h.controller;
      final socket = h.sockets.single;
      await c.selectThread('thread-1');
      final threadStream = socket.requestId(thread);
      final suggestionStream = socket.requestId(tag);
      expect(socket.payload(tag), {'threadId': 'thread-1'});
      socket.chunk(thread, [_threadSnapshot('thread-1')]);
      const suggestion = {'runId': 'run-1', 'text': 'Continue'};
      socket.chunk(tag, [suggestion]);
      await pumpEventQueue(times: 1);
      expect(c.promptSuggestion?.runId, 'run-1');
      expect(c.promptSuggestion?.text, 'Continue');
      var changes = 0;
      c.addListener(() => changes++);
      socket.chunk(tag, [suggestion]);
      await pumpEventQueue(times: 1);
      expect(changes, 0);
      socket.chunk(tag, [null]);
      await pumpEventQueue(times: 1);
      expect(c.promptSuggestion, isNull);
      expect(changes, 1);
      socket.chunk(tag, [suggestion]);
      await pumpEventQueue(times: 1);
      c.clearPromptSuggestion();
      expect(c.promptSuggestion, isNull);

      socket.chunk(tag, [suggestion]);
      socket.fail(tag, _rejectedRequest);
      await pumpEventQueue(times: 1);
      expect(events, contains('t3.promptSuggestionFailed'));
      expect(c.promptSuggestion, isNull);
      expect(c.activeThreadError, isNull);
      expect(c.isConnected, isTrue);
      expect(socket.requestId(thread), threadStream);
      socket.chunk(thread, [_turnUpdate]);
      await pumpEventQueue(times: 1);
      expect(c.activeThreadState.sequence, 12);

      await c.selectThread('thread-2');
      expect(socket.payload(tag), {'threadId': 'thread-2'});
      expect(socket.requestId(tag), isNot(suggestionStream));
      socket.chunk(tag, [suggestion]);
      await pumpEventQueue(times: 1);
      final replacement = socket.requestId(tag);
      c.clearActiveThread();
      expect(c.promptSuggestion, isNull);
      expect(socket.sent,
          contains(equals({'_tag': 'Interrupt', 'requestId': replacement})));
      await c.selectThread('thread-3');
      socket.chunk(tag, [suggestion]);
      await pumpEventQueue(times: 1);
      await c.disconnect();
      expect(c.promptSuggestion, isNull);
    });
  });

  _test('decodes live command output frames', (h) async {
    const tag = 'orchestration.subscribeCommandOutput';
    await h.connect();
    final socket = h.sockets.single;
    final frames = h.controller
        .subscribeCommandOutput(threadId: 'thread-1', itemId: 'item-1')
        .toList();
    expect(socket.payload(tag), {'threadId': 'thread-1', 'itemId': 'item-1'});
    socket.chunk(tag, [
      {'kind': 'replace', 'text': 'first', 'truncated': true, 'running': true},
      {'kind': 'append', 'text': 'next', 'truncated': false, 'running': false},
    ]);
    socket.succeed(tag);
    expect(
      (await frames).map(
          (frame) => (frame.kind, frame.text, frame.truncated, frame.running)),
      [('replace', 'first', true, true), ('append', 'next', false, false)],
    );
  });

  _test(
      'loads authenticated image bytes and invalidates the cache on disconnect',
      (h) async {
    const tag = 'assets.createUrl';
    final http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => http.close(force: true));
    h.httpBase = Uri.parse('http://127.0.0.1:${http.port}');
    final requests = <(String, String?)>[];
    http.listen((request) async {
      requests.add((
        request.uri.path,
        request.headers.value(HttpHeaders.authorizationHeader),
      ));
      request.response.add([1, 2, 3]);
      await request.response.close();
    });
    final c = h.controller;
    Future<Uint8List> load() => c.loadAttachmentImageBytes(
        attachmentId: 'a-1', fileName: 'a.png', mimeType: 'image/png');
    const url = '/api/assets/a-1/a.png';
    await h.connect();
    final load1 = load();
    await pumpEventQueue(times: 1);
    expect(h.sockets.single.payload(tag), {
      'resource': {
        '_tag': 'attachment',
        'attachmentId': 'a-1',
        'fileName': 'a.png',
        'mimeType': 'image/png',
        'disposition': 'inline',
      },
    });
    h.sockets.single.succeed(tag, value: {'relativeUrl': url});
    expect(await load1, [1, 2, 3]);
    expect(await load(), [1, 2, 3]);
    expect(requests, [(url, 'Bearer token-1')]);

    await c.disconnect();
    await expectLater(load(), throwsStateError);
    final cacheMiss = StateError('Asset URL required');
    await expectLater(
      h.assetLoader.loadAttachmentImage(
        httpBaseUrl: h.httpBase,
        accessToken: 'token-1',
        attachmentId: 'a-1',
        createAssetUrl: (_) async => throw cacheMiss,
      ),
      throwsA(isA<T3AssetLoadException>()
          .having((error) => error.cause, 'cause', same(cacheMiss))),
    );
    await h.connect();
    final load2 = load();
    await pumpEventQueue(times: 1);
    h.sockets.last.succeed(tag, value: {'relativeUrl': url});
    expect(await load2, [1, 2, 3]);
    expect(requests, [(url, 'Bearer token-1'), (url, 'Bearer token-1')]);
  });

  _test('sends auto, steer, queue, and source-plan dispatches', (h) async {
    await h.connect();
    final c = h.controller;
    final socket = h.sockets.single;
    final model = T3ModelSelection.fromJson(modelSelection);
    Future<void> send({
      String threadId = 'thread-1',
      T3SendMode mode = T3SendMode.auto,
      String? planThreadId,
      String? planId,
    }) =>
        c.sendMessage(
          threadId: threadId,
          text: 'Message',
          modelSelection: model,
          sendMode: mode,
          sourcePlanThreadId: planThreadId,
          sourcePlanId: planId,
        );
    final cannotSteer = throwsA(isA<StateError>().having(
        (error) => error.message, 'message', 'No active run to steer.'));
    await expectLater(send(mode: T3SendMode.steer), cannotSteer);
    await c.selectThread('thread-1');
    socket.chunk('orchestration.subscribeThread', [
      _threadSnapshot('thread-1', runStatus: 'queued'),
    ]);
    await pumpEventQueue(times: 1);
    await expectLater(send(mode: T3SendMode.steer), cannotSteer);
    socket
        .chunk('orchestration.subscribeThread', [_threadSnapshot('thread-1')]);
    await pumpEventQueue(times: 1);
    await expectLater(
        send(threadId: 'another-thread', mode: T3SendMode.steer), cannotSteer);
    expect(socket.commands, isEmpty);

    await send();
    await send(mode: T3SendMode.steer);
    await send(mode: T3SendMode.queue);
    await send(planThreadId: 'planner', planId: 'plan-1');
    expect(socket.commands.map((command) => command['dispatchMode']), [
      {'type': 'start_immediately'},
      {'type': 'steer_active', 'targetRunId': 'run-1'},
      {'type': 'queue_after_active'},
      {'type': 'start_immediately'},
    ]);
    expect(socket.commands[1]['deliveryIntent'], 'steer');
    expect(socket.commands[2]['explicitQueue'], isTrue);
    expect(socket.commands[3]['sourcePlanRef'],
        {'threadId': 'planner', 'planId': 'plan-1'});
  });

  _test('answers and declines secret and feedback requests', (h) async {
    const secrets = 'secrets.answerRequest';
    const feedback = 'agentFeedback.answerRequest';
    await h.connect();
    final c = h.controller;
    final socket = h.sockets.single;
    await c.answerSecretRequestSingle(
        threadId: 'thread-1', turnItemId: 'item-1', secret: ' sample ');
    expect(socket.payload(secrets), {
      'threadId': 'thread-1',
      'turnItemId': 'item-1',
      'answer': {'type': 'save', 'secret': ' sample '},
    });
    await c.answerSecretRequestFields(
        threadId: 'thread-1', turnItemId: 'item-2', values: {'key': 'sample'});
    expect(socket.payload(secrets), {
      'threadId': 'thread-1',
      'turnItemId': 'item-2',
      'answer': {
        'type': 'save',
        'values': {'key': 'sample'},
      },
    });
    await c.declineSecretRequest(threadId: 'thread-1', turnItemId: 'item-2');
    expect(socket.payload(secrets)['answer'], {'type': 'decline'});
    await expectLater(
      c.answerSecretRequestSingle(
          threadId: 'thread-1', turnItemId: 'item-1', secret: ''),
      throwsArgumentError,
    );
    await c.answerFeedbackRequest(
      threadId: 'thread-1',
      turnItemId: 'feedback-1',
      send: true,
      includeConversation: true,
    );
    expect(socket.payload(feedback), {
      'threadId': 'thread-1',
      'turnItemId': 'feedback-1',
      'answer': 'send',
      'includeConversation': true,
    });
    await c.answerFeedbackRequest(
      threadId: 'thread-1',
      turnItemId: 'feedback-2',
      send: false,
      includeConversation: true,
    );
    expect(socket.payload(feedback), {
      'threadId': 'thread-1',
      'turnItemId': 'feedback-2',
      'answer': 'decline',
    });
  });

  _test('visits unread completions and failures without visible messages', (
    h,
  ) async {
    await h.connect();
    final controller = h.controller;
    final socket = h.sockets.single;
    socket.chunk('orchestration.subscribeShell', [
      {
        'kind': 'snapshot',
        'snapshot': {
          'schemaVersion': 2,
          'snapshotSequence': 2,
          'projects': [],
          'threads': [
            {
              ..._thread('completed'),
              'status': 'completed',
              'latestRunCompletedAt': timestamp,
              'lastVisitedAt': '2026-12-02T07:00:00.000Z',
            },
            {
              ..._thread('failed'),
              'status': 'failed',
              'latestRunStartedAt': timestamp,
              'lastVisitedAt': '2026-12-02T07:00:00.000Z',
            },
          ],
          'archivedThreads': [],
        },
      },
    ]);
    await pumpEventQueue(times: 1);
    final failed = controller.threadById('failed')!;
    expect(failed.unread, isFalse);
    expect(failed.hasUnreadFailure, isTrue);
    await controller.selectThread('completed');
    await controller.selectThread('failed');
    expect(socket.commands, [
      for (final id in ['completed', 'failed'])
        allOf(
          containsPair('type', 'thread.visit'),
          containsPair('threadId', id),
          containsPair('opened', true),
          containsPair('visitedAt', h.now.toIso8601String()),
        ),
    ]);
  });

  _test('visits unread threads and dispatches thread lifecycle commands',
      (h) async {
    const shell = 'orchestration.subscribeShell';
    const dispatch = 'orchestration.dispatchCommand';
    final diagnostics = <String>[];
    await Diagnostics.relayWhile((event, _) => diagnostics.add(event),
        () async {
      await h.connect();
      final c = h.controller;
      final socket = h.sockets.single;
      socket.chunk(shell, [
        {
          'kind': 'snapshot',
          'snapshot': {
            'schemaVersion': 2,
            'snapshotSequence': 2,
            'projects': [],
            'threads': [
              {
                ..._thread('thread-1'),
                'latestVisibleMessage': {
                  'id': 'message-1',
                  'role': 'assistant',
                  'text': 'Unread',
                  'updatedAt': timestamp,
                },
              },
            ],
            'archivedThreads': [],
          },
        },
      ]);
      await pumpEventQueue(times: 1);
      socket.holdCommands = true;
      await c.selectThread('thread-1');
      expect(socket.commands.single, {
        'type': 'thread.visit',
        'commandId': 'id-1',
        'threadId': 'thread-1',
        'visitedAt': h.now.toIso8601String(),
        'opened': true,
      });
      socket.fail(dispatch, _rejectedRequest);
      await pumpEventQueue(times: 1);
      expect(diagnostics, contains('t3.visitThreadFailed'));
      expect(c.activeThreadId, 'thread-1');
      expect(c.isConnected, isTrue);
      socket.holdCommands = false;

      await c.markThreadVisited('thread-1', opened: false);
      expect(socket.commands.last['opened'], isFalse);
      await c.setThreadSettled('thread-1', settled: true);
      await c.setThreadSettled('thread-1', settled: false);
      await c.markThreadUnread('thread-1');
      expect(socket.commands.map((command) => command['type']), [
        'thread.visit',
        'thread.visit',
        'thread.settle',
        'thread.unsettle',
        'thread.mark-unread',
      ]);
      await c.rollbackCheckpoint(
        threadId: 'thread-1',
        scopeId: 'scope-1',
        checkpointId: 'checkpoint-1',
      );
      expect(socket.commands.last, {
        'type': 'checkpoint.rollback',
        'commandId': 'id-6',
        'threadId': 'thread-1',
        'scopeId': 'scope-1',
        'checkpointId': 'checkpoint-1',
        'restoreFiles': true,
      });
      final fork = await c.forkThread('thread-1', title: 'Fork');
      expect(socket.commands.last, {
        'type': 'thread.fork',
        'commandId': 'id-8',
        'createdBy': 'user',
        'creationSource': 'mobile',
        'sourceThreadId': 'thread-1',
        'targetThreadId': fork,
        'sourcePoint': {'type': 'latest_stable'},
        'title': 'Fork',
        'createdAt': h.now.toIso8601String(),
      });
      expect(c.activeThreadId, fork);
      expect(socket.payload('orchestration.subscribeThread')['threadId'], fork);
      await c.deleteThread(fork);
      expect(socket.commands.last,
          {'type': 'thread.delete', 'commandId': 'id-9', 'threadId': fork});
      expect(c.activeThreadId, isNull);
    });
  });

  _test('strictly decodes the archive and filters unlisted threads', (h) async {
    const tag = 'orchestration.getArchivedShellSnapshot';
    await h.connect();
    final c = h.controller;
    final socket = h.sockets.single;
    final load = c.loadArchivedThreads();
    expect(socket.payload(tag), isEmpty);
    socket.succeed(tag, value: {
      'projects': [_project('project-1', 'Archived', archived: true)],
      'threads': [
        _thread('thread-1'),
        {
          ..._thread('thread-2'),
          'lineage': {'relationshipToParent': 'subagent'}
        },
      ],
    });
    final archive = await load;
    expect(archive.projects.single.id, 'project-1');
    expect(archive.threads.single.id, 'thread-1');
    final malformed =
        expectLater(c.loadArchivedThreads(), throwsA(isA<T3SchemaException>()));
    socket.succeed(tag, value: {
      'projects': [],
      'threads': [false]
    });
    await malformed;
    expect(c.isConnected, isTrue);
  });

  _test('requests thread diffs through the latest ready checkpoint', (h) async {
    const tag = 'orchestration.getFullThreadDiff';
    await h.connect();
    final c = h.controller;
    final socket = h.sockets.single;
    await c.selectThread('thread-1');
    final snapshot = _threadSnapshot('thread-1');
    final projection = snapshot['projection']! as Map<String, Object?>;
    projection['checkpoints'] = [
      for (final (ordinal, status) in [
        (1, 'ready'),
        (4, 'ready'),
        (7, 'stale')
      ])
        {
          'id': 'checkpoint-$ordinal',
          'threadId': 'thread-1',
          'scopeId': 'scope-1',
          'ordinalWithinScope': ordinal,
          'status': status,
          'files': [],
          'capturedAt': timestamp,
        },
    ];
    socket.chunk('orchestration.subscribeThread', [snapshot]);
    await pumpEventQueue(times: 1);
    for (final (id, count, ignore) in [
      ('thread-1', 4, true),
      ('other', 0, false)
    ]) {
      final diff = c.loadThreadDiff(id, ignoreWhitespace: ignore);
      expect(socket.payload(tag), {
        'threadId': id,
        'toTurnCount': count,
        'ignoreWhitespace': ignore,
      });
      socket.succeed(tag, value: {
        'threadId': id,
        'fromTurnCount': 0,
        'toTurnCount': count,
        'diff': '+line',
      });
      final result = await diff;
      expect(result.threadId, id);
      expect(result.toTurnCount, count);
      expect(result.diff, '+line');
    }
  });

  _test('creates, updates, and deletes projects with shell preconditions',
      (h) async {
    const create = 'projects.createNew';
    const mutate = 'projects.mutate';
    await h.connect();
    final c = h.controller;
    final socket = h.sockets.single;
    await expectLater(c.createNewProject(' '), throwsArgumentError);
    final created = c.createNewProject(' Project ');
    expect(socket.payload(create), {'name': 'Project'});
    socket.succeed(create, value: {'projectId': 'new-project'});
    expect(await created, 'new-project');
    final custom = await c.createProject(
        title: 'Custom',
        workspaceRoot: '/work',
        createWorkspaceRootIfMissing: true);
    expect(socket.payload(mutate), {
      'type': 'project.create',
      'commandId': 'id-2',
      'projectId': custom,
      'title': 'Custom',
      'workspaceRoot': '/work',
      'createWorkspaceRootIfMissing': true,
    });
    await c.updateProject(custom,
        title: 'Renamed', pinned: true, archived: false);
    expect(socket.payload(mutate), {
      'type': 'project.update',
      'commandId': 'id-3',
      'projectId': custom,
      'title': 'Renamed',
      'pinned': true,
      'archived': false,
    });
    socket.chunk('orchestration.subscribeShell', [
      _shellSnapshot,
      {
        'kind': 'thread.updated',
        'sequence': 9,
        'location': 'archive',
        'thread': {..._thread('older-thread'), 'archivedAt': timestamp},
      },
    ]);
    await pumpEventQueue(times: 1);
    await c.deleteProject('project-1');
    expect(socket.payload(mutate), {
      'type': 'project.delete',
      'commandId': 'id-4',
      'projectId': 'project-1',
      'force': false,
      'snapshotSequence': 9,
    });
    await c.deleteProject('project-1', force: true);
    expect(socket.payload(mutate), {
      'type': 'project.delete',
      'commandId': 'id-5',
      'projectId': 'project-1',
      'force': true,
      'snapshotSequence': 9,
      'expectedThreadIds': [
        'thread-1',
        'recent-thread',
        'pinned-thread',
        'older-thread'
      ],
    });
  });

  _test('refreshes the shell through a full snapshot and reports failures',
      (h) async {
    const shell = 'orchestration.subscribeShell';
    const thread = 'orchestration.subscribeThread';
    await h.connect();
    final c = h.controller;
    final socket = h.sockets.single;
    socket.chunk(shell, [_shellSnapshot]);
    await pumpEventQueue(times: 1);
    await c.selectThread('thread-1');
    final oldShell = socket.requestId(shell);
    final oldThread = socket.requestId(thread);
    var finished = false;
    final refresh = c.refreshShell().then((_) => finished = true);
    final concurrent = c.refreshShell();
    await pumpEventQueue(times: 1);
    expect(socket.requestId(shell), isNot(oldShell));
    expect(socket.payload(shell), isNot(contains('afterSequence')));
    expect(socket.sent,
        contains(equals({'_tag': 'Interrupt', 'requestId': oldShell})));
    expect(c.isRefreshingShell, isTrue);
    expect(c.shellState.snapshotSequence, 8);
    socket.chunk(shell, [_shellEnrichment]);
    await pumpEventQueue(times: 1);
    expect(finished, isFalse);
    socket.chunk(shell, [_shellSnapshot]);
    await refresh;
    await concurrent;
    expect(c.isShellStale, isFalse);
    expect(socket.requestId(thread), oldThread);
    final failed =
        expectLater(c.refreshShell(), throwsA(isA<T3RpcException>()));
    await pumpEventQueue(times: 1);
    socket.fail(shell, _rejectedRequest);
    await failed;
    expect(c.isRefreshingShell, isFalse);
    expect(c.isShellStale, isTrue);
    expect(c.isConnected, isTrue);

    final interrupted = expectLater(c.refreshShell(), throwsStateError);
    await pumpEventQueue(times: 1);
    await c.disconnect();
    await interrupted;
  });

  _test('persists custom and root download locations and rejects invalid paths',
      (h) async {
    final folders = <String>[];
    final c =
        T3AppController(store: h.store, onDownloadFolderChanged: folders.add);
    addTearDown(c.dispose);
    await h.store.writeWorkspace({'otherPreference': 'keep'});
    await c.initialize();
    expect(c.downloadFolder, 'RemoteT3');
    expect(c.downloadLocation, 'Downloads/RemoteT3');
    await c.setDownloadFolder('  Projects/Reports  ');
    expect(c.downloadLocation, 'Downloads/Projects/Reports');
    expect(folders.last, 'Projects/Reports');
    expect(
        await h.store.readWorkspace(), containsPair('otherPreference', 'keep'));
    expect(await h.store.readWorkspace(),
        containsPair('downloadFolder', 'Projects/Reports'));

    final restored =
        T3AppController(store: h.store, onDownloadFolderChanged: folders.add);
    addTearDown(restored.dispose);
    await restored.initialize();
    expect(restored.downloadFolder, 'Projects/Reports');
    expect(folders.last, 'Projects/Reports');
    for (final folder in [
      '.',
      '..',
      'x/../y',
      'x:/y',
      '/leading',
      'trailing/',
      'double//slash',
      r'back\slash',
      'control\u0001character',
      'x' * 81,
    ]) {
      await expectLater(
          restored.setDownloadFolder(folder), throwsArgumentError);
    }
    expect(restored.downloadFolder, 'Projects/Reports');
    await restored.setDownloadFolder(' ');
    expect(restored.downloadLocation, 'Downloads');
    expect(folders.last, '');
    expect(await h.store.readWorkspace(), containsPair('downloadFolder', ''));
  });

  _test(
      'previews remote documents, videos, and visualizations in Android staging',
      (h) async {
    final cache = await _mockDownloadStaging();
    final nativeCalls = <String>[];
    final progress = <DownloadProgress>[];
    final transfers = <(String, String, int)>[];
    h.receiveRemoteFile = ({
      required profile,
      required secret,
      required targetKey,
      required jumpKey,
      required path,
      required destination,
      required purpose,
      required maxBytes,
      required cancellation,
      onProgress,
    }) async {
      transfers.add((path, purpose, maxBytes));
      expect(profile.id, h.profile.id);
      await File(destination).writeAsBytes([1, 2, 3]);
      onProgress?.call(const DownloadProgress(3, 3));
      return 0;
    };
    const previews = MethodChannel('android_ssh_codex/previews');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    Future<bool> openNative(MethodCall call) async {
      nativeCalls.add(call.method);
      final file = File(call.arguments['path'] as String);
      expect(file.parent.path, startsWith('${cache.path}/codex-download-'));
      expect(await file.readAsBytes(), [1, 2, 3]);
      expect(call.arguments['name'],
          call.method == 'playVideo' ? 'movie.mp4' : 'report #1.html');
      return true;
    }

    for (final channel in [Attachments.channel, previews]) {
      messenger.setMockMethodCallHandler(channel, openNative);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    }
    await h.connect();
    final c = h.controller;
    expect(
        await c.previewVideo('movie.mp4',
            cwd: '/work',
            onProgress: progress.add,
            onReady: () => nativeCalls.add('ready')),
        isTrue);
    expect(
        await c.previewVisualization('report #1.html',
            cwd: '/work', onReady: () => nativeCalls.add('ready')),
        isTrue);
    expect(
        await c.previewDocument('sandbox:/work/file.pdf',
            open: (file, name, kind) async {
          expect(name, 'file.pdf');
          expect(kind, DocumentPreviewKind.pdf);
          expect(await file.readAsBytes(), [1, 2, 3]);
          return false;
        }),
        isFalse);
    expect(nativeCalls, ['ready', 'playVideo', 'ready', 'openVisualization']);
    expect(progress.single.received, 3);
    expect(transfers, [
      ('/work/movie.mp4', 'video-preview', maxDownloadBytes),
      ('/work/report #1.html', 'html-preview', 8 * 1024 * 1024),
      ('/work/file.pdf', 'document-preview', DocumentPreviewKind.pdf.maxBytes),
    ]);
    expect(await cache.list().toList(), isEmpty);
    await expectLater(
      c.previewDocument('/work/archive.zip',
          open: (file, name, kind) async => true),
      throwsStateError,
    );
  });

  _test(
      'cancels active previews and removes staged files on cancel and disconnect',
      (h) async {
    final cache = await _mockDownloadStaging();
    await h.connect();
    final c = h.controller;
    for (final cancel in [
      () async => c.cancelPreview(),
      c.disconnect,
    ]) {
      final started = Completer<void>();
      h.receiveRemoteFile = ({
        required profile,
        required secret,
        required targetKey,
        required jumpKey,
        required path,
        required destination,
        required purpose,
        required maxBytes,
        required cancellation,
        onProgress,
      }) async {
        await File(destination).writeAsBytes([1]);
        final stopped = Completer<void>();
        final detach = cancellation.onCancel(stopped.complete);
        started.complete();
        try {
          await stopped.future;
          cancellation.check();
          return 0;
        } finally {
          detach();
        }
      };
      final preview = expectLater(
          c.previewVideo('/work/movie.mp4'), throwsA(isA<DownloadCancelled>()));
      await started.future;
      await expectLater(c.previewVideo('/work/another.mp4'), throwsStateError);
      await cancel();
      await preview;
      expect(await cache.list().toList(), isEmpty);
    }
  });

  test('queued downloads publish from Android-compatible staging', () async {
    final cache = await _mockDownloadStaging();
    final h = _Harness(useDefaultDownloadWorker: true);
    final c = h.controller;
    addTearDown(() async {
      await c.disconnect();
      c.dispose();
    });
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(Attachments.channel, (call) async {
      expect(call.method, 'authorizeDownloads');
      return true;
    });
    addTearDown(
        () => messenger.setMockMethodCallHandler(Attachments.channel, null));
    messenger.setMockMethodCallHandler(PublicDownloadStorage.channel,
        (call) async {
      if (call.method == 'stagingDirectory') return cache.path;
      expect(call.method, 'publish');
      expect(call.arguments['name'], 'report.txt');
      final file = File(call.arguments['path'] as String);
      expect(file.parent.path, startsWith('${cache.path}/codex-download-'));
      expect(await file.readAsString(), 'report');
      return {'name': 'report.txt', 'uri': 'content://downloads/report'};
    });
    h.receiveRemoteFile = ({
      required profile,
      required secret,
      required targetKey,
      required jumpKey,
      required path,
      required destination,
      required purpose,
      required maxBytes,
      required cancellation,
      onProgress,
    }) async {
      expect(path, '/work/report.txt');
      expect(purpose, 'download');
      await File(destination).writeAsString('report');
      return 0;
    };
    await c.saveProfile(h.profile, const HostSecret(password: ''));
    await h.connect();
    final finished = Completer<DownloadEntry>();
    c.downloadQueue.addListener(() {
      final entry = c.downloadQueue.entries.firstOrNull;
      if (entry != null && !entry.active && !finished.isCompleted) {
        finished.complete(entry);
      }
    });
    await c.enqueueRemoteFileDownload('/work/report.txt');
    final entry = await finished.future;
    expect(entry.state, DownloadState.completed);
    expect(entry.uri, 'content://downloads/report');
    expect(await cache.list().toList(), isEmpty);
  });

  _test('dispatches queue commands and propagates a rejected action',
      (h) async {
    final controller = h.controller;
    await expectLater(controller.resumeQueue('thread-1'), throwsStateError);
    await h.connect();
    final socket = h.sockets.single;
    final model = T3ModelSelection.fromJson(modelSelection);
    final attachments = [_uploadedReport.toChatAttachmentJson()];

    await controller.promoteQueuedRunToSteer(
        threadId: 'thread-1', queuedRunId: 'queued', targetRunId: 'running');
    await controller.cancelQueuedRun(threadId: 'thread-1', runId: 'queued');
    await controller.editQueuedRun(
      threadId: 'thread-1',
      runId: 'queued',
      text: 'Updated prompt',
      modelSelection: model,
      attachments: attachments,
    );
    await controller.resumeQueue('thread-1');
    expect(socket.commands, [
      {
        'type': 'queued-message.promote-to-steer',
        'commandId': 'id-1',
        'threadId': 'thread-1',
        'queuedRunId': 'queued',
        'targetRunId': 'running',
      },
      {
        'type': 'queued-run.cancel',
        'commandId': 'id-2',
        'threadId': 'thread-1',
        'runId': 'queued',
      },
      {
        'type': 'queued-run.edit',
        'commandId': 'id-3',
        'threadId': 'thread-1',
        'runId': 'queued',
        'text': 'Updated prompt',
        'modelSelection': model.toJson(),
        'attachments': attachments,
      },
      {'type': 'queue.resume', 'commandId': 'id-4', 'threadId': 'thread-1'},
    ]);

    socket.holdCommands = true;
    final rejected = expectLater(
      controller.cancelQueuedRun(threadId: 'thread-1', runId: 'queued'),
      throwsA(isA<T3RpcException>().having(
          (error) => error.message, 'message', 'Run has already started')),
    );
    socket.fail('orchestration.dispatchCommand',
        {'_tag': 'DispatchError', 'message': 'Run has already started'});
    await rejected;
    expect(controller.isConnected, isTrue);
  });

  _test(
      'mints, uploads through the tunnel, dispatches and discards attachments',
      (h) async {
    final http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => http.close(force: true));
    h.httpBase = Uri.parse('http://127.0.0.1:${http.port}');
    final request = Completer<
        ({
          String method,
          String path,
          String? auth,
          String? mime,
          List<int> bytes
        })>();
    http.listen((incoming) async {
      request.complete((
        method: incoming.method,
        path: incoming.uri.path,
        auth: incoming.headers.value(HttpHeaders.authorizationHeader),
        mime: incoming.headers.value(HttpHeaders.contentTypeHeader),
        bytes: await incoming.expand((bytes) => bytes).toList(),
      ));
      await incoming.response.close();
    });

    await h.connect();
    final controller = h.controller;
    final socket = h.sockets.single;
    final pending = _uploadReport(controller);
    expect(socket.payload(_mintAttachment), {
      'type': 'file',
      'name': 'report.txt',
      'mimeType': 'text/plain',
      'sizeBytes': 4,
    });
    socket.succeed(_mintAttachment, value: {
      'attachmentId': 'a-1',
      'relativeUrl': '/api/attachments/upload/a-1',
      'expiresAt': 12345,
    });
    final uploaded = await pending;
    final received = await request.future;
    expect(received.method, 'POST');
    expect(received.path, '/api/attachments/upload/a-1');
    expect(received.auth, 'Bearer token-1');
    expect(received.mime, 'text/plain');
    expect(received.bytes, [1, 2, 3, 4]);
    expect(uploaded.toChatAttachmentJson(),
        _uploadedReport.toChatAttachmentJson());
    await controller.sendMessage(
      threadId: 'thread-1',
      text: '',
      modelSelection: T3ModelSelection.fromJson(modelSelection),
      attachments: [uploaded],
    );
    expect(socket.commands.single,
        containsPair('attachments', [_uploadedReport.toChatAttachmentJson()]));

    final discarded = controller.discardAttachment(uploaded.id);
    expect(socket.payload(_deleteAttachment), {'attachmentId': 'a-1'});
    socket.succeed(_deleteAttachment);
    await discarded;
    expect(controller.isConnected, isTrue);
  });

  _test(
      'attachment application errors keep the session and transport errors close it',
      (h) async {
    await h.connect();
    final controller = h.controller;
    final socket = h.sockets.single;
    final mintRejected = expectLater(
      _uploadReport(controller),
      throwsA(_attachmentError(T3AttachmentUploadStep.mint, 'Upload denied')),
    );
    socket.fail(_mintAttachment,
        {'_tag': 'AttachmentError', 'message': 'Upload denied'});
    await mintRejected;

    final discardRejected = expectLater(
      controller.discardAttachment('a-1'),
      throwsA(
          _attachmentError(T3AttachmentUploadStep.discard, 'Delete denied')),
    );
    socket.fail(_deleteAttachment,
        {'_tag': 'AttachmentError', 'message': 'Delete denied'});
    await discardRejected;
    await controller.resumeQueue('thread-1');
    expect(controller.isConnected, isTrue);
    expect(controller.lastError, isNull);
    expect(socket.closeCalls, 0);
    expect(h.ssh.single.closeCalls, 0);

    final malformed = expectLater(
      _uploadReport(controller),
      throwsA(_attachmentError(T3AttachmentUploadStep.mint, 'malformedFrame')),
    );
    socket.succeed(_mintAttachment, value: 'not an upload slot');
    await malformed;
    expect(controller.isConnected, isFalse);
    expect(controller.lastError?.stage, T3ConnectionStage.websocket);
    expect(socket.closeCalls, 1);
    expect(h.ssh.single.closeCalls, 1);
  });

  _test(
      'restores and serializes workspace writes while preserving unrelated keys',
      (h) async {
    final rule = PortForwardRule(
      id: 'saved',
      hostId: h.profile.id,
      remoteHost: 'localhost',
      remotePort: 3000,
      enabled: false,
    );
    final savedDownload = {
      'host': h.profile.id,
      'path': '/saved.txt',
      'hostLabel': h.profile.label,
      'state': 'completed',
      'size': 4,
      'name': 'saved.txt',
      'uri': 'content://downloads/saved',
    };
    await h.store.writeWorkspace({
      'otherPreference': {'value': true},
      'portForwards': [rule.toJson()],
      'downloads': [savedDownload],
    });
    final controller = h.controller;
    await controller.initialize();
    await controller.initialize();
    expect(controller.portForwards.rules.single.toJson(), rule.toJson());
    expect(controller.downloadQueue.entries.single.toJson(), savedDownload);
    expect(h.storage.workspaceWrites, 1);
    await h.connect();

    final updated = rule.copyWith(label: 'Development');
    final writeGate = Completer<void>();
    h.storage.workspaceWriteGate = writeGate.future;
    await controller.portForwards.upsert(updated);
    expect(h.storage.workspaceWrites, 2);
    controller.downloadQueue
        .removeFromHistory(controller.downloadQueue.entries.single);
    await pumpEventQueue(times: 1);
    expect(h.storage.workspaceWrites, 2);
    writeGate.complete();
    await pumpEventQueue(times: 1);
    expect(h.storage.workspaceWrites, 3);
    expect(await h.store.readWorkspace(), {
      'otherPreference': {'value': true},
      'portForwards': [updated.toJson()],
      'downloads': [],
    });

    await controller.portForwards.upsert(updated);
    await controller.portForwards.retry();
    expect(h.storage.workspaceWrites, 3);
    await controller.deleteProfile(h.profile.id);
    expect(await h.store.readWorkspace(), {
      'otherPreference': {'value': true},
      'portForwards': [],
      'downloads': [],
    });
    expect(h.storage.workspaceWrites, 4);
  });

  _test('reports workspace write failure and saves on the next change',
      (h) async {
    final controller = h.controller;
    await controller.initialize();
    final failure = StateError('Storage unavailable');
    h.storage.nextWorkspaceWriteError = failure;
    final rule = PortForwardRule(
      id: 'new',
      hostId: h.profile.id,
      remoteHost: 'localhost',
      remotePort: 3000,
    );
    await controller.portForwards.upsert(rule);
    await pumpEventQueue(times: 1);
    expect(controller.workspaceSaveError, same(failure));
    expect(await h.store.readWorkspace(), isEmpty);
    final updated = rule.copyWith(label: 'Try again');
    await controller.portForwards.upsert(updated);
    await pumpEventQueue(times: 1);
    expect(controller.workspaceSaveError, isNull);
    expect(await h.store.readWorkspace(),
        containsPair('portForwards', [updated.toJson()]));
  });

  _test('discovers on the current SSH session and rejects stale results',
      (h) async {
    final controller = h.controller;
    await expectLater(controller.discoverPorts(), throwsStateError);
    await h.connect();
    const ports = [ListeningPort('127.0.0.1', 3000)];
    h.discoveryResult = Future.value(ports);
    expect(await controller.discoverPorts(), ports);
    expect(h.discoverySsh?.client, same(h.ssh.single));

    final pending = Completer<List<ListeningPort>>();
    h.discoveryResult = pending.future;
    final rejected = expectLater(controller.discoverPorts(), throwsStateError);
    await controller.disconnect();
    pending.complete(ports);
    await rejected;
  });

  _test(
      'validates loopback links, enables matching forwards and surfaces bind errors',
      (h) async {
    final controller = h.controller;
    final manager = controller.portForwards;
    final source = Uri.parse('https://localhost:3000/app?q=1#section');
    await expectLater(
        controller.forwardLoopbackUrl(h.profile.id, source), throwsStateError);
    await h.connect();
    for (final invalid in [
      'http://remote.test:3000/',
      'http://user@localhost:3000/'
    ]) {
      await expectLater(
          controller.forwardLoopbackUrl(h.profile.id, Uri.parse(invalid)),
          throwsArgumentError);
    }
    await expectLater(
        controller.forwardLoopbackUrl('other-host', source), throwsStateError);
    expect(manager.rules, isEmpty);

    final occupied = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(occupied.close);
    final rule = PortForwardRule(
      id: 'saved',
      hostId: h.profile.id,
      remoteHost: 'localhost',
      remotePort: source.port,
      localPort: occupied.port,
      enabled: false,
    );
    await manager.upsert(rule);
    await expectLater(
        controller.forwardLoopbackUrl(h.profile.id, source),
        throwsA(isA<StateError>().having((error) => error.message, 'error',
            contains('Failed to create server socket'))));
    expect(manager.stateFor(rule.id).localPort, isNull);

    await manager.upsert(rule.copyWith(localPort: 0));
    final mapped = await controller.forwardLoopbackUrl(h.profile.id, source);
    expect(manager.rules.single.id, rule.id);
    expect(manager.rules.single.enabled, isTrue);
    expect(
        mapped,
        source.replace(
            host: '127.0.0.1', port: manager.stateFor(rule.id).localPort));
    await manager.remove(rule.id);
    final created = await controller.forwardLoopbackUrl(h.profile.id, source);
    final newRule = manager.rules.single;
    expect(newRule.label, 'From localhost link');
    expect(newRule.scheme, 'https');
    expect(created.port, manager.stateFor(newRule.id).localPort);
  });

  _test('queues and opens downloads and reports transfer and opener failures',
      (h) async {
    final controller = h.controller;
    await controller.initialize();
    await expectLater(
        controller.enqueueRemoteFileDownload('/report.txt'), throwsStateError);
    await h.connect();
    await expectLater(
        controller.enqueueRemoteFileDownload('https://example.com/report.txt'),
        throwsArgumentError);
    await expectLater(controller.enqueueRemoteFileDownload('report.txt'),
        throwsArgumentError);
    expect(controller.downloadQueue.entries, isEmpty);

    final transfer = Completer<void>();
    h.runDownload = (entry, _, progress) async {
      expect(entry.hostId, h.profile.id);
      expect(entry.hostLabel, h.profile.label);
      expect(entry.path, '/workspace/results/run file.txt');
      progress(const DownloadProgress(1, 4));
      await transfer.future;
      progress(const DownloadProgress(4, 4, saving: true));
      return (name: 'run file.txt', uri: 'content://downloads/run');
    };
    await controller.enqueueRemoteFileDownload('results/run%20file.txt:42',
        cwd: '/workspace');
    await pumpEventQueue(times: 1);
    final saved = controller.downloadQueue.entries.single;
    expect(saved.state, DownloadState.transferring);
    final writes = h.storage.workspaceWrites;
    await controller.portForwards.retry();
    await pumpEventQueue(times: 1);
    expect(h.storage.workspaceWrites, writes);
    transfer.complete();
    await pumpEventQueue(times: 1);
    expect(saved.state, DownloadState.completed);
    expect(saved.progress.total, 4);
    expect(await h.store.readWorkspace(),
        containsPair('downloads', [saved.toJson()]));
    await controller.openDownload(saved);
    expect(h.openedDownloads, [same(saved)]);
    final error = StateError('No viewer available');
    h.openDownloadError = error;
    await expectLater(controller.openDownload(saved), throwsA(same(error)));

    h.runDownload = (_, __, ___) async => throw StateError('Transfer denied');
    await controller.enqueueRemoteFileDownload('file:///unavailable.txt');
    await pumpEventQueue(times: 1);
    final failed = controller.downloadQueue.entries.first;
    expect(failed.state, DownloadState.failed);
    expect(failed.error, contains('Transfer denied'));
  });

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

  _test('retains threads when one shell chunk includes initial enrichment',
      (h) async {
    final c = h.controller;
    await h.connect();
    h.sockets.single.chunk('orchestration.subscribeShell', [
      _shellSnapshot,
      _shellEnrichment,
      {'kind': 'synchronized'},
    ]);
    await pumpEventQueue(times: 1);

    expect(c.shellState.threads.keys,
        unorderedEquals(['thread-1', 'recent-thread', 'pinned-thread']));
    expect(c.shellState.projects.keys,
        unorderedEquals(['project-1', 'pinned', 'alpha', 'archived']));
    expect(c.shellState.projects['project-1']?.title, 'Updated Workspace');
    expect(c.shellState.snapshotSequence, 8);
    expect(c.shellState.isSynchronized, isTrue);
    expect(c.isConnected, isTrue);
    expect(c.lastError, isNull);
  });

  _test('reports malformed enrichment as a shell schema error', (h) async {
    final c = h.controller;
    await h.connect();
    h.sockets.single.chunk('orchestration.subscribeShell', [
      _shellSnapshot,
      {
        ..._shellEnrichment,
        'resolvedRepositoryIdentityRoots': [1]
      },
    ]);
    await pumpEventQueue(times: 1);

    expect(c.phase, T3ConnectionPhase.disconnected);
    expect(c.lastError?.stage, T3ConnectionStage.shell);
    expect(
      c.lastError?.rawError,
      isA<T3SchemaException>().having((error) => error.path, 'path',
          'ShellStreamItem.resolvedRepositoryIdentityRoots[0]'),
    );
    expect(c.shellState.threads, hasLength(3));
  });

  _test('resumes an overflowing live shell on the existing SSH connection',
      (h) async {
    const shell = 'orchestration.subscribeShell';
    const thread = 'orchestration.subscribeThread';
    final c = h.controller;
    await h.connect();
    final socket = h.sockets.single;
    socket.chunk(shell, [
      _shellSnapshot,
      {'kind': 'synchronized'},
    ]);
    await c.selectThread('thread-1');
    socket.chunk(thread, [_threadSnapshot('thread-1')]);
    await pumpEventQueue(times: 1);
    final originalShell = socket.requestId(shell);
    final originalThread = socket.requestId(thread);

    socket.fail(shell, _shellBufferOverflow);
    await pumpEventQueue(times: 1);

    expect(socket.requestId(shell), isNot(originalShell));
    expect(socket.payload(shell)['afterSequence'], 8);
    expect(socket.requestId(thread), originalThread);
    expect(c.activeThreadError, isNull);
    expect(c.activeThreadState.projection?.thread.id, 'thread-1');
    expect(c.phase, T3ConnectionPhase.connected);
    expect(c.lastError, isNull);
    expect(h.ssh.single.closeCalls, 0);
    expect(h.tunnelCloses, 0);
    expect(socket.closeCalls, 0);
    expect(h.delays, isEmpty);

    socket.chunk(shell, [
      {
        'kind': 'thread.updated',
        'sequence': 9,
        'location': 'active',
        'thread': {..._thread('recent-thread'), 'title': 'Updated on desktop'},
      },
      {'kind': 'synchronized'},
    ]);
    socket.chunk(thread, [_turnUpdate]);
    await pumpEventQueue(times: 1);
    expect(c.shellState.threads['recent-thread']?.title, 'Updated on desktop');
    expect(c.activeThreadState.sequence, 12);

    socket.fail(shell, _shellBufferOverflow);
    await pumpEventQueue(times: 1);
    expect(socket.payload(shell)['afterSequence'], 9);
    expect(c.phase, T3ConnectionPhase.connected);

    await socket.drop();
    await pumpEventQueue(times: 1);
    expect(c.phase, T3ConnectionPhase.reconnecting);
    expect(c.lastError?.stage, T3ConnectionStage.websocket);
    expect(h.delays, [const Duration(seconds: 1)]);
    expect(h.ssh.single.closeCalls, 1);
    expect(h.tunnelCloses, 1);
  });

  _test('stops retrying a live shell overflow at the same sequence', (h) async {
    const shell = 'orchestration.subscribeShell';
    const thread = 'orchestration.subscribeThread';
    final c = h.controller;
    await h.connect();
    final socket = h.sockets.single;
    socket.chunk(shell, [_shellSnapshot]);
    await c.selectThread('thread-1');
    socket.chunk(thread, [_threadSnapshot('thread-1')]);
    await pumpEventQueue(times: 1);
    final originalThread = socket.requestId(thread);
    final cachedThreads = c.shellState.threads;

    socket.fail(shell, _shellBufferOverflow);
    await pumpEventQueue(times: 1);
    final retry = socket.requestId(shell);
    socket.chunk(shell, [
      {'kind': 'synchronized'},
    ]);
    socket.fail(shell, _shellBufferOverflow);
    await pumpEventQueue(times: 1);

    expect(socket.requestId(shell), retry);
    expect(c.isShellStale, isTrue);
    expect(c.isRefreshingShell, isFalse);
    expect(c.shellState.threads, same(cachedThreads));
    expect(c.phase, T3ConnectionPhase.connected);
    expect(c.lastError, isNull);
    expect(h.ssh.single.closeCalls, 0);
    expect(h.tunnelCloses, 0);
    expect(socket.closeCalls, 0);
    expect(h.delays, isEmpty);

    socket.chunk(thread, [_turnUpdate]);
    await pumpEventQueue(times: 1);
    expect(c.activeThreadState.sequence, 12);
    expect(c.activeThreadError, isNull);

    c.retryShell();
    final refresh = socket.requestId(shell);
    c.retryShell();
    expect(refresh, isNot(retry));
    expect(socket.requestId(shell), refresh);
    expect(socket.payload(shell), isNot(contains('afterSequence')));
    expect(c.isRefreshingShell, isTrue);
    expect(c.shellState.threads, same(cachedThreads));

    socket.fail(shell, _shellBufferOverflow);
    await pumpEventQueue(times: 1);
    expect(socket.requestId(shell), refresh);
    expect(c.isShellStale, isTrue);
    expect(c.isRefreshingShell, isFalse);

    c.retryShell();
    socket.chunk(shell, [
      {
        'kind': 'snapshot',
        'snapshot': {
          'schemaVersion': 2,
          'snapshotSequence': 13,
          'projects': [_project('project-1', 'Fresh Workspace')],
          'threads': [_thread('new-thread')],
          'archivedThreads': [],
        },
      },
      {'kind': 'synchronized'},
    ]);
    await pumpEventQueue(times: 1);
    expect(c.isShellStale, isFalse);
    expect(c.isRefreshingShell, isFalse);
    expect(c.shellState.threads.keys, ['new-thread']);
    expect(c.projects.single.title, 'Fresh Workspace');
    expect(c.activeThreadId, 'thread-1');
    expect(c.activeThreadState.sequence, 12);
    expect(socket.requestId(thread), originalThread);
  });

  _test('handles overflow during shell setup before the first snapshot',
      (h) async {
    const shell = 'orchestration.subscribeShell';
    final c = h.controller;
    h.initialShellError = _shellBufferOverflow;
    await h.connect();

    final socket = h.sockets.single;
    expect(c.phase, T3ConnectionPhase.connected);
    expect(c.shellState.snapshotSequence, -1);
    expect(c.isShellStale, isTrue);
    expect(c.isRefreshingShell, isFalse);
    expect(h.events.where((event) => event == shell), [shell]);
    expect(h.delays, isEmpty);

    await socket.drop();
    await pumpEventQueue(times: 1);
    expect(c.phase, T3ConnectionPhase.reconnecting);
    expect(c.lastError?.stage, T3ConnectionStage.websocket);
    expect(h.delays, [const Duration(seconds: 1)]);

    h.initialShellError = null;
    await h.fireRetry();
    expect(c.phase, T3ConnectionPhase.connected);
    expect(c.isRefreshingShell, isTrue);
    expect(h.sockets.last.payload(shell), isNot(contains('afterSequence')));
    h.sockets.last.chunk(shell, [_shellSnapshot]);
    await pumpEventQueue(times: 1);
    expect(c.isShellStale, isFalse);
  });

  _test('reports WebSocket protocol defects while the shell is stale',
      (h) async {
    h.initialShellError = _shellBufferOverflow;
    await h.connect();
    expect(h.controller.isShellStale, isTrue);

    h.sockets.single.receive({'_tag': 'Defect', 'defect': 'server failed'});
    await pumpEventQueue(times: 1);

    expect(h.controller.phase, T3ConnectionPhase.disconnected);
    expect(
        h.controller.lastError?.rawError,
        isA<T3RpcTransportException>().having((error) => error.reason, 'reason',
            T3RpcTransportFailureReason.serverDefect));
    expect(h.delays, isEmpty);
  });

  _test('looks up projects and sorts recent active threads across projects',
      (h) async {
    final c = h.controller;
    await h.connect();
    h.sockets.single.chunk('orchestration.subscribeShell', [
      {
        'kind': 'snapshot',
        'snapshot': {
          'schemaVersion': 2,
          'snapshotSequence': 8,
          'projects': [
            _project('project-1', 'Workspace'),
            _project('alpha', 'Alpha'),
            _project('archived', 'Archived', archived: true),
          ],
          'threads': [
            _thread('older'),
            _thread('pinned-older', pinned: true),
            {..._thread('newer', recent: true), 'projectId': 'alpha'},
            {
              ..._thread('pinned-newer', pinned: true, recent: true),
              'projectId': 'alpha',
            },
            {..._thread('no-project'), 'projectId': 'missing-project'},
            {..._thread('archived-active-row'), 'archivedAt': timestamp},
            {..._thread('archived-project-thread'), 'projectId': 'archived'},
          ],
          'archivedThreads': [
            {..._thread('archived-thread'), 'archivedAt': timestamp},
          ],
        },
      },
    ]);
    await pumpEventQueue(times: 1);

    expect(c.projectById('alpha'), same(c.shellState.projects['alpha']));
    expect(c.projectById('archived')?.archivedAt, DateTime.parse(timestamp));
    expect(c.projectById('missing-project'), isNull);
    final recent = c.recentThreads.map((thread) => thread.id).toList();
    expect(recent.take(3), ['pinned-newer', 'pinned-older', 'newer']);
    expect(recent.skip(3), unorderedEquals(['older', 'no-project']));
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
      'dispatchMode': {'type': 'start_immediately'},
      'deliveryIntent': 'auto',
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

  _test('a malformed thread snapshot leaves the shell and other threads usable',
      (h) async {
    const subscription = 'orchestration.subscribeThread';
    const shell = 'orchestration.subscribeShell';
    const imported = 'import:codex:fixture';
    final c = h.controller;
    await h.connect();
    final socket = h.sockets.single;
    socket.chunk(shell, [_shellSnapshot]);
    await c.selectThread(imported);
    final request = socket.requestId(subscription);
    socket.chunk(subscription, [
      {..._threadSnapshot(imported), 'projection': null},
      _threadSnapshot(imported),
    ]);
    await pumpEventQueue(times: 1);

    expect(c.activeThreadError, isA<T3SchemaException>());
    expect(c.activeThreadState.projection, isNull);
    expect(c.activeThreadId, imported);
    expect(c.isConnected, isTrue);
    expect(c.lastError, isNull);
    expect(socket.closeCalls, 0);
    expect(h.ssh.single.closeCalls, 0);
    expect(h.tunnelCloses, 0);
    expect(socket.sent,
        contains(equals({'_tag': 'Interrupt', 'requestId': request})));
    socket.chunk(shell, [
      _shellEnrichment,
      {'kind': 'synchronized'}
    ]);
    await pumpEventQueue(times: 1);
    expect(c.shellState.isSynchronized, isTrue);
    expect(c.projectById('project-1')?.title, 'Updated Workspace');

    await c.selectThread('thread-1');
    expect(c.activeThreadError, isNull);
    socket.chunk(subscription, [_threadSnapshot('thread-1')]);
    await pumpEventQueue(times: 1);
    expect(c.activeThreadState.projection?.thread.id, 'thread-1');
    await c.selectThread(imported);
    socket.chunk(subscription, [_threadSnapshot(imported)]);
    await pumpEventQueue(times: 1);
    expect(c.activeThreadState.projection?.thread.id, imported);
    expect(c.activeThreadError, isNull);
    expect(h.sockets, [socket]);
  });

  _test(
      'retrying a failed live thread gets a fresh snapshot on the same socket',
      (h) async {
    const subscription = 'orchestration.subscribeThread';
    final c = h.controller;
    await h.connect();
    await c.selectThread('thread-1');
    final socket = h.sockets.single;
    final request = socket.requestId(subscription);
    socket.chunk(subscription, [
      _threadSnapshot('thread-1'),
      {'kind': 'synchronized'},
      _turnUpdate,
    ]);
    await pumpEventQueue(times: 1);
    final projection = c.activeThreadState.projection;
    expect(c.activeThreadState.isSynchronized, isTrue);
    socket.chunk(subscription, [
      {'kind': 'event', 'sequence': 13, 'event': <String, Object?>{}},
    ]);
    await pumpEventQueue(times: 1);

    expect(c.activeThreadError, isA<T3SchemaException>());
    expect(c.activeThreadState.projection, same(projection));
    expect(c.activeThreadState.sequence, 12);
    expect(c.activeThreadState.isSynchronized, isFalse);
    expect(c.isConnected, isTrue);
    await c.selectThread('thread-1');
    expect(socket.requestId(subscription), isNot(request));
    expect(socket.payload(subscription), isNot(contains('afterSequence')));
    expect(c.activeThreadError, isNull);
    socket.chunk(subscription, [
      _threadSnapshot('thread-1'),
      {'kind': 'synchronized'},
    ]);
    await pumpEventQueue(times: 1);
    expect(c.activeThreadState.projection?.thread.id, 'thread-1');
    expect(c.activeThreadState.isSynchronized, isTrue);
    expect(h.sockets, [socket]);
  });

  for (final unexpectedEnd in [false, true]) {
    _test(
        unexpectedEnd
            ? 'a thread stream ending is local to the active thread'
            : 'a thread projection RPC failure is local to the active thread',
        (h) async {
      const subscription = 'orchestration.subscribeThread';
      final c = h.controller;
      await h.connect();
      await c.selectThread('thread-1');
      final socket = h.sockets.single;
      if (unexpectedEnd) {
        socket.succeed(subscription);
      } else {
        socket.fail(subscription, {
          '_tag': 'OrchestrationV2GetThreadProjectionError',
          'message': 'Failed to load thread projection',
        });
      }
      await pumpEventQueue(times: 1);
      expect(c.activeThreadError,
          unexpectedEnd ? isA<StateError>() : isA<T3RpcException>());
      expect(c.activeThreadId, 'thread-1');
      expect(c.isConnected, isTrue);
      expect(c.lastError, isNull);
      expect(socket.closeCalls, 0);
      c.clearActiveThread();
      expect(c.activeThreadError, isNull);
    });
  }

  _test('clears the active thread, cancels its stream and invalidates old work',
      (h) async {
    final c = h.controller;
    await h.connect();
    await c.selectThread('thread-1');
    final socket = h.sockets.single;
    const subscription = 'orchestration.subscribeThread';
    final request = socket.requestId(subscription);
    socket.chunk(subscription, [_threadSnapshot('thread-1')]);
    await pumpEventQueue(times: 1);

    final page = Completer<Map<String, Object?>>();
    h.historyPage = page.future;
    final loading = c.loadOlderHistory();
    expect(c.isLoadingOlderHistory, isTrue);
    final selections = <String?>[];
    void trackSelection() => selections.add(c.activeThreadId);
    c.addListener(trackSelection);

    c.clearActiveThread();
    c.removeListener(trackSelection);
    expect(selections, [null]);
    expect(c.activeThreadId, isNull);
    expect(c.activeThreadState, same(const T3ThreadStreamState()));
    expect(c.isLoadingOlderHistory, isFalse);
    expect(socket.sent,
        contains(equals({'_tag': 'Interrupt', 'requestId': request})));

    socket.chunk(subscription, [_turnUpdate]);
    page.complete({
      'snapshotSequence': 12,
      'items': [_visible(_assistant('older', 1))],
      'nextCursor': null,
      'hasMoreHistory': false,
    });
    await loading;
    await pumpEventQueue(times: 1);
    expect(c.activeThreadState, same(const T3ThreadStreamState()));
    expect(c.isConnected, isTrue);

    final selecting = c.selectThread('thread-2');
    expect(c.activeThreadId, 'thread-2');
    c.clearActiveThread();
    await selecting;
    expect(c.activeThreadId, isNull);
    expect(socket.requestId(subscription), request);
  });

  _test('clears the active thread while reconnecting or disconnected',
      (h) async {
    final c = h.controller;
    await h.connect();
    await c.selectThread('thread-1');
    await h.sockets.single.drop();
    await pumpEventQueue(times: 1);
    expect(c.phase, T3ConnectionPhase.reconnecting);
    expect(c.activeThreadId, 'thread-1');

    c.clearActiveThread();
    expect(c.phase, T3ConnectionPhase.reconnecting);
    expect(c.activeThreadId, isNull);
    expect(c.activeThreadState, same(const T3ThreadStreamState()));
    await h.fireRetry();
    expect(c.isConnected, isTrue);
    expect(h.sockets.last.sent.map((frame) => frame['tag']),
        isNot(contains('orchestration.subscribeThread')));

    await c.disconnect();
    c.clearActiveThread();
    expect(c.phase, T3ConnectionPhase.disconnected);
    expect(c.activeThreadId, isNull);
    expect(c.activeThreadState, same(const T3ThreadStreamState()));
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
    h.initialShellError = {
      '_tag': 'EnvironmentAuthorizationError',
      'message': 'Missing shell permission',
      'requiredScope': 'orchestration:read',
    };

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

final class _ControllerTestBinding extends AutomatedTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

Future<Directory> _mockDownloadStaging() async {
  debugDefaultTargetPlatformOverride = TargetPlatform.android;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
  final cache = await Directory.systemTemp.createTemp('t3-preview-test-');
  addTearDown(() => cache.delete(recursive: true));
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(PublicDownloadStorage.channel,
      (call) async {
    expect(call.method, 'stagingDirectory');
    return cache.path;
  });
  addTearDown(() =>
      messenger.setMockMethodCallHandler(PublicDownloadStorage.channel, null));
  return cache;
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

const _mintAttachment = 'attachments.createUploadUrl';
const _deleteAttachment = 'attachments.delete';
const _rejectedRequest = {'_tag': 'UnsupportedRequest', 'message': 'Rejected'};
const _uploadedReport = T3UploadedAttachment(
    id: 'a-1',
    type: 'file',
    name: 'report.txt',
    mimeType: 'text/plain',
    sizeBytes: 4);

Future<T3UploadedAttachment> _uploadReport(T3AppController controller) =>
    controller.uploadAttachment(
      name: 'report.txt',
      mimeType: 'text/plain',
      bytes: [1, 2, 3, 4],
      isImage: false,
    );

Matcher _attachmentError(T3AttachmentUploadStep step, String message) =>
    isA<T3AttachmentUploadException>()
        .having((error) => error.step, 'step', step)
        .having((error) => error.message, 'message', contains(message));

final class _WorkspaceStorage implements SecureKeyValueStore {
  final _values = <String, String?>{};
  Future<void>? workspaceWriteGate;
  Object? nextWorkspaceWriteError;
  int workspaceWrites = 0;

  @override
  Future<String?> read({required String key}) async => _values[key];

  @override
  Future<void> write({required String key, required String? value}) async {
    if (key == 'workspace.v1') {
      workspaceWrites++;
      if (nextWorkspaceWriteError case final error?) {
        nextWorkspaceWriteError = null;
        throw error;
      }
      final gate = workspaceWriteGate;
      workspaceWriteGate = null;
      await gate;
    }
    _values[key] = value;
  }

  @override
  Future<void> delete({required String key}) async {
    _values.remove(key);
  }
}

final class _Harness {
  _Harness({bool useDefaultDownloadWorker = false}) {
    controller = T3AppController(
      store: store,
      keepAlive: keepAlive,
      assetLoader: assetLoader,
      notifications: notifications,
      idGenerator: () => 'id-${++ids}',
      clock: () => now,
      sshConnect: _connect,
      tunnelOpener: _openTunnel,
      discoverListeningPortsFn: (ssh) {
        discoverySsh = ssh;
        return discoveryResult!;
      },
      downloadWorker: useDefaultDownloadWorker
          ? null
          : (entry, cancellation, progress) =>
              runDownload(entry, cancellation, progress),
      remoteFileReceiveFn: ({
        required profile,
        required secret,
        required targetKey,
        required jumpKey,
        required path,
        required destination,
        required purpose,
        required maxBytes,
        required cancellation,
        onProgress,
      }) =>
          receiveRemoteFile(
        profile: profile,
        secret: secret,
        targetKey: targetKey,
        jumpKey: jumpKey,
        path: path,
        destination: destination,
        purpose: purpose,
        maxBytes: maxBytes,
        cancellation: cancellation,
        onProgress: onProgress,
      ),
      openDownloadFn: (entry) async {
        if (openDownloadError case final error?) throw error;
        openedDownloads.add(entry);
      },
      httpRequests: (
        descriptor: _descriptor,
        exchange: _exchange,
        ticket: _ticket,
        history: _history,
      ),
      webSocketOpener: (uri) {
        events.add('websocket');
        wsUri = uri;
        final socket = _Socket(events, config, initialShellError,
            initialShellSnapshot: initialShellSnapshot);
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
  DateTime now = DateTime.parse(timestamp);
  Uri httpBase = Uri.parse('http://127.0.0.1:32000');
  final storage = _WorkspaceStorage();
  late final store = SecureProfileStore(storage);
  SshConnection? discoverySsh;
  Future<List<ListeningPort>>? discoveryResult;
  late DownloadWorker runDownload;
  late T3RemoteFileReceiveFn receiveRemoteFile;
  final openedDownloads = <DownloadEntry>[];
  Object? openDownloadError;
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
  final assetLoader = T3AssetLoader();
  final notifications = _Notifications();
  late final T3AppController controller;
  late Uri wsUri;
  Future<T3Tunnel>? pendingTunnel;
  Future<Map<String, Object?>>? historyPage;
  Object? sshError;
  Object? descriptorError;
  Map<String, Object?> config = _config;
  Map<String, Object?>? initialShellError;
  Map<String, Object?>? initialShellSnapshot;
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
  int verifications = 0;

  @override
  bool isEnabled = false;

  @override
  Future<void> setEnabled(
    bool enabled, {
    bool verifyNative = false,
    bool downloadActive = false,
  }) async {
    events.add('keepAlive:$enabled');
    if (verifyNative) verifications++;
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

final class _Notifications extends T3ThreadNotifications {
  final shown = <T3ThreadNotificationEvent>[];
  final cancelled = <String>[];
  bool fail = false;

  @override
  Future<bool> show(T3ThreadNotificationEvent event) {
    if (fail) throw StateError('Notification delivery failed');
    shown.add(event);
    return Future.value(true);
  }

  @override
  Future<void> cancel(String threadId) async {
    if (fail) throw StateError('Notification cancellation failed');
    cancelled.add(threadId);
  }
}

final class _Socket extends Fake implements WebSocketChannel {
  _Socket(this.events, this.config, this.initialShellError,
      {this.initialShellSnapshot});
  final List<String> events;
  final Map<String, Object?> config;
  final Map<String, Object?>? initialShellError;
  final Map<String, Object?>? initialShellSnapshot;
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

  void chunk(String tag, List<Object?> items) => receive({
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

  void succeed(String tag, {Object? value}) => receive({
        '_tag': 'Exit',
        'requestId': requestId(tag),
        'exit': {'_tag': 'Success', if (value != null) 'value': value},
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
    if (tag == 'orchestration.subscribeShell') {
      if (socket.initialShellError case final error?) {
        socket.fail(tag, error);
        return;
      }
      if (socket.initialShellSnapshot case final snapshot?) {
        socket.chunk(tag, [snapshot]);
      }
    }
    final result = switch (tag) {
      'server.getConfig' => socket.config,
      'orchestration.dispatchCommand' when !socket.holdCommands => {
          'sequence': 13
        },
      'orchestration.forceStopThread' => {'stopped': true},
      'secrets.answerRequest' ||
      'agentFeedback.answerRequest' ||
      'projects.mutate' =>
        <String, Object?>{},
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

Map<String, Object?> _subagentThread(
  String id,
  String parentId, {
  String status = 'idle',
}) =>
    {
      ..._thread(id),
      'status': status,
      'lineage': {
        'parentThreadId': parentId,
        'rootThreadId': 'thread-1',
        'relationshipToParent': 'subagent',
      },
    };

Map<String, Object?> _shellThreadUpdate(
  int sequence,
  Map<String, Object?> thread,
) =>
    {
      'kind': 'thread.updated',
      'sequence': sequence,
      'location': 'active',
      'thread': thread,
    };

Map<String, Object?> _notificationRequest(String id, String kind) => {
      'id': id,
      'kind': kind,
      'createdAt': timestamp,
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

final _shellEnrichment = <String, Object?>{
  'kind': 'snapshot',
  'resolvedRepositoryIdentityRoots': ['/workspace/project-1'],
  'snapshot': {
    'schemaVersion': 2,
    'snapshotSequence': 8,
    'projects': [_project('project-1', 'Updated Workspace')],
    'threads': [],
    'archivedThreads': [],
  },
};

const _shellBufferOverflow = <String, Object?>{
  '_tag': 'OrchestrationV2GetShellSnapshotError',
  'message': 'Failed while streaming the application shell',
  'cause': {
    'name': 'LiveStreamBufferError',
    'message':
        'The live event buffer is full. Resume from the last received sequence.',
  },
};

Map<String, Object?> _threadSnapshot(String id,
        {String runStatus = 'running'}) =>
    {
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
            'status': runStatus,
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
