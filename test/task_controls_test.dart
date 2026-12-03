import 'dart:async';
import 'dart:convert';

import 'package:android_ssh_codex/src/app_controller.dart';
import 'package:android_ssh_codex/src/attachments.dart';
import 'package:android_ssh_codex/src/profiles/profile_store.dart';
import 'package:android_ssh_codex/src/protocol/codex_remote_api.dart';
import 'package:android_ssh_codex/src/protocol/json_rpc_client.dart';
import 'package:android_ssh_codex/src/protocol/rpc_transport.dart';
import 'package:android_ssh_codex/src/tasks/task_draft.dart';
import 'package:android_ssh_codex/src/tasks/task_message_queue.dart';
import 'package:android_ssh_codex/src/tasks/task_reducer.dart';
import 'package:android_ssh_codex/src/tasks/turn_settings.dart';
import 'package:android_ssh_codex/src/ui/task_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class Transport implements RpcTransport {
  final input = StreamController<String>();
  final calls = <Map<String, dynamic>>[];
  final Set<String> withheldMethods = {};
  bool threadLoaded = false;
  Map<String, dynamic> Function(Map<String, dynamic>)? handle;
  @override
  Stream<String> get messages => input.stream;
  @override
  void send(String value) {
    final request = (jsonDecode(value) as Map).cast<String, dynamic>();
    calls.add(request);
    if (withheldMethods.contains(request['method'])) return;
    final result = request['method'] == 'thread/read' && threadLoaded
        ? {
            'thread': {
              'status': {'type': 'idle'},
            },
          }
        : handle?.call(request) ?? <String, dynamic>{};
    if (request.containsKey('id')) {
      input.add(jsonEncode({'id': request['id'], 'result': result}));
    }
  }

  void notify(String method, Map<String, dynamic> params) =>
      input.add(jsonEncode({'method': method, 'params': params}));
  @override
  Future<void> close() async {
    if (!input.isClosed) await input.close();
  }
}

TaskSnapshot task() => TaskSnapshot(
    id: 'task',
    title: 'Test',
    status: TaskStatus.completed,
    cwd: '/repo',
    updatedAt: DateTime.utc(2026),
    items: const []);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final keyboard in [false, true]) {
    testWidgets(
        'composer prediction fills an editable draft via ${keyboard ? 'Tab' : 'tap'} without sending',
        (tester) async {
      final transport = Transport()
        ..threadLoaded = true
        ..handle = (call) => switch (call['method']) {
              'thread/sample' => {
                  'sourceTurnId': 'finished',
                  'responseId': 'sample-response',
                  'text': 'Check the result.',
                },
              // The tap case opens a thread already completed on Desktop.
              'thread/turns/list' when !keyboard => {
                  'data': [
                    {'id': 'finished', 'status': 'completed'},
                  ],
                },
              _ => {},
            };
      late JsonRpcClient rpc;
      late AppController controller;
      await tester.runAsync(() async {
        rpc = JsonRpcClient(transport)..start();
        controller =
            AppController.connectedForTesting(rpc: rpc, cachedTasks: [task()]);
        await controller.selectTask('task');
        await Future<void>.delayed(Duration.zero);
        expect(
          transport.calls.where((call) => call['method'] == 'thread/sample'),
          hasLength(keyboard ? 0 : 1),
        );
      });
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: AnimatedBuilder(
            animation: controller,
            builder: (context, _) => TaskView(
              controller: controller,
              task: controller.selectedTask!,
            ),
          ),
        ),
      ));
      await tester.runAsync(() async {
        transport.notify('turn/completed', {
          'threadId': 'task',
          'turn': {'id': 'finished', 'status': 'completed'},
        });
        await Future<void>.delayed(Duration.zero);
        final sample = transport.calls
            .singleWhere((call) => call['method'] == 'thread/sample');
        final params =
            Map<String, dynamic>.of(sample['params'] as Map<String, dynamic>);
        expect(params.remove('prompt'), contains('follow-up message'));
        expect(params, {
          'threadId': 'task',
          'expectedTurnId': 'finished',
          'disableMcp': true,
        });
      });
      await tester.pumpAndSettle();
      final suggestion = find.byKey(const Key('composer-prediction'));
      final draft = controller.draftForTask('task').composer;
      expect(suggestion, findsOneWidget);
      expect(draft.text, isEmpty);
      if (keyboard) {
        await tester.showKeyboard(find.byType(TextField));
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.tab, platform: 'android');
      } else {
        await tester.tap(suggestion);
      }
      await tester.pumpAndSettle();
      expect(suggestion, findsNothing);
      expect(draft.text, 'Check the result.');
      expect(draft.selection.baseOffset, draft.text.length);
      expect(
          transport.calls.where((c) => c['method'] == 'turn/start'), isEmpty);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async {
        controller.dispose();
        await rpc.close();
      });
    });
  }

  test('reopening a completed task reuses the suggestion without resampling',
      () async {
    final transport = Transport()
      ..threadLoaded = true
      ..handle = (call) => switch (call['method']) {
            'thread/turns/list' => {
                'data': [
                  {'id': 'finished', 'status': 'completed'},
                ],
              },
            'thread/sample' => {
                'sourceTurnId': 'finished',
                'text': 'Check the result.',
              },
            _ => {},
          };
    final rpc = JsonRpcClient(transport)..start();
    final controller =
        AppController.connectedForTesting(rpc: rpc, cachedTasks: [task()]);
    addTearDown(() async {
      controller.dispose();
      await rpc.close();
    });
    for (var i = 0; i < 2; i++) {
      await controller.selectTask('task');
      await Future<void>.delayed(Duration.zero);
      expect(controller.composerPredictionFor('task'), 'Check the result.');
      controller.clearSelectedTask();
    }
    expect(transport.calls.where((call) => call['method'] == 'thread/sample'),
        hasLength(1));
  });

  test('history cannot sample an older turn after a newer live turn starts',
      () async {
    final transport = Transport()..threadLoaded = true;
    final rpc = JsonRpcClient(transport)..start();
    final controller =
        AppController.connectedForTesting(rpc: rpc, cachedTasks: [task()]);
    addTearDown(() async {
      controller.dispose();
      await rpc.close();
    });
    await controller.selectTask('task');
    await pumpEventQueue();
    transport.withheldMethods.add('thread/turns/list');
    await controller.retrySelectedTaskDetails();
    final read = transport.calls
        .lastWhere((call) => call['method'] == 'thread/turns/list');
    transport.notify('turn/started', {
      'threadId': 'task',
      'turn': {'id': 'new', 'status': 'inProgress'},
    });
    transport.input.add(jsonEncode({
      'id': read['id'],
      'result': {
        'data': [
          {'id': 'old', 'status': 'completed'},
        ],
      },
    }));
    await Future<void>.delayed(Duration.zero);
    expect(transport.calls.where((call) => call['method'] == 'thread/sample'),
        isEmpty);
  });

  test(
      'history refresh catches a missed completion despite a stale active turn',
      () async {
    var finished = false;
    final transport = Transport()
      ..threadLoaded = true
      ..handle = (call) => switch (call['method']) {
            'thread/turns/list' => {
                'data': [
                  {
                    'id': 'turn',
                    'status': finished ? 'completed' : 'inProgress',
                  },
                ],
              },
            'thread/sample' => {
                'sourceTurnId': 'turn',
                'text': 'Check the result.',
              },
            _ => {},
          };
    final rpc = JsonRpcClient(transport)..start();
    final controller =
        AppController.connectedForTesting(rpc: rpc, cachedTasks: [task()]);
    addTearDown(() async {
      controller.dispose();
      await rpc.close();
    });
    await controller.selectTask('task');
    transport.notify('turn/started', {
      'threadId': 'task',
      'turn': {'id': 'turn', 'status': 'inProgress'},
    });
    await Future<void>.delayed(Duration.zero);
    expect(transport.calls.where((call) => call['method'] == 'thread/sample'),
        isEmpty);

    finished = true;
    await controller.retrySelectedTaskDetails();
    await Future<void>.delayed(Duration.zero);
    expect(controller.composerPredictionFor('task'), 'Check the result.');
    expect(transport.calls.where((call) => call['method'] == 'thread/sample'),
        hasLength(1));
  });

  test('opening a completed task with a draft does not sample', () async {
    final transport = Transport()
      ..threadLoaded = true
      ..handle = (call) => call['method'] == 'thread/turns/list'
          ? {
              'data': [
                {'id': 'finished', 'status': 'completed'},
              ],
            }
          : {};
    final rpc = JsonRpcClient(transport)..start();
    final controller =
        AppController.connectedForTesting(rpc: rpc, cachedTasks: [task()]);
    addTearDown(() async {
      controller.dispose();
      await rpc.close();
    });
    final draft = controller.draftForTask('task').composer..text = 'My draft';
    await controller.selectTask('task');
    await Future<void>.delayed(Duration.zero);
    expect(draft.text, 'My draft');
    expect(transport.calls.where((call) => call['method'] == 'thread/sample'),
        isEmpty);
  });

  test('drops mismatched and late predictions after the draft is edited',
      () async {
    final transport = Transport()..withheldMethods.add('thread/sample');
    final rpc = JsonRpcClient(transport)..start();
    final controller =
        AppController.connectedForTesting(rpc: rpc, cachedTasks: [task()]);
    addTearDown(() async {
      controller.dispose();
      await rpc.close();
    });
    await controller.selectTask('task');
    Iterable<Map<String, dynamic>> samples() =>
        transport.calls.where((call) => call['method'] == 'thread/sample');
    void completeTurn(String turnId) {
      transport.notify('turn/completed', {
        'threadId': 'task',
        'turn': {'id': turnId, 'status': 'completed'},
      });
    }

    void deliver(String turnId) {
      transport.input.add(jsonEncode({
        'id': samples().last['id'],
        'result': {
          'sourceTurnId': turnId,
          'responseId': 'sample-response',
          'text': 'Suggestion',
        },
      }));
    }

    completeTurn('latest');
    await Future<void>.delayed(Duration.zero);
    deliver('old');
    await Future<void>.delayed(Duration.zero);
    expect(controller.composerPredictionFor('task'), isNull);

    completeTurn('next');
    await Future<void>.delayed(Duration.zero);
    final draft = controller.draftForTask('task').composer;
    draft.text = 'My draft';
    draft.clear(); // Even clearing it must not revive an obsolete request.
    deliver('next');
    await Future<void>.delayed(Duration.zero);
    expect(controller.composerPredictionFor('task'), isNull);
    expect(controller.acceptComposerPrediction('task', 'Suggestion'), isFalse);
    expect(draft.text, isEmpty);

    draft.text = 'Do not replace';
    completeTurn('has-draft');
    await Future<void>.delayed(Duration.zero);
    expect(samples(), hasLength(2));
    expect(draft.text, 'Do not replace');
  });

  test('an older server without thread/sample leaves the composer usable',
      () async {
    final transport = Transport()..withheldMethods.add('thread/sample');
    final rpc = JsonRpcClient(transport)..start();
    final controller =
        AppController.connectedForTesting(rpc: rpc, cachedTasks: [task()]);
    addTearDown(() async {
      controller.dispose();
      await rpc.close();
    });
    await controller.selectTask('task');
    transport.notify('turn/completed', {
      'threadId': 'task',
      'turn': {'id': 'first', 'status': 'completed'},
    });
    await Future<void>.delayed(Duration.zero);
    final request = transport.calls
        .singleWhere((call) => call['method'] == 'thread/sample');
    transport.input.add(jsonEncode({
      'id': request['id'],
      'error': {'code': -32601, 'message': 'Method not found'},
    }));
    await Future<void>.delayed(Duration.zero);
    transport.notify('turn/completed', {
      'threadId': 'task',
      'turn': {'id': 'second', 'status': 'completed'},
    });
    await Future<void>.delayed(Duration.zero);
    expect(transport.calls.where((call) => call['method'] == 'thread/sample'),
        hasLength(1));
    expect(controller.composerPredictionFor('task'), isNull);
    expect(controller.isConnected, isTrue);
    await controller.sendPrompt('Continue normally');
    expect(transport.calls.where((call) => call['method'] == 'turn/start'),
        hasLength(1));
  });

  test('restores the latest failed turn without opening a historical popup',
      () async {
    final transport = Transport()
      ..handle = (call) => call['method'] == 'thread/turns/list'
          ? {
              'data': [
                {
                  'id': 'old',
                  'status': 'failed',
                  'error': {
                    'message':
                        'This request was blocked by our safety systems.',
                    'codexErrorInfo': 'misalignmentPolicyViolation',
                  },
                }
              ],
            }
          : {};
    final rpc = JsonRpcClient(transport)..start();
    final controller =
        AppController.connectedForTesting(rpc: rpc, cachedTasks: [task()]);
    addTearDown(() async {
      controller.dispose();
      await rpc.close();
    });
    await controller.selectTask('task');
    await Future<void>.delayed(Duration.zero);
    expect(controller.turnIssueForTask('task')?.code,
        'misalignmentPolicyViolation');
    expect(controller.hasTurnIssuePopup('task', 'old'), isFalse);
  });

  test(
      'retrying errors stay quiet and terminal notifications pop once per turn',
      () async {
    final transport = Transport();
    final rpc = JsonRpcClient(transport)..start();
    final controller =
        AppController.connectedForTesting(rpc: rpc, cachedTasks: [task()]);
    addTearDown(() async {
      controller.dispose();
      await rpc.close();
    });
    await controller.selectTask('task');
    final error = {
      'threadId': 'task',
      'turnId': 'new',
      'error': {'message': 'Codex reply failed'},
    };
    transport.notify('error', {...error, 'willRetry': true});
    await Future<void>.delayed(Duration.zero);
    expect(controller.turnIssueForTask('task'), isNull);

    transport.notify('error', {...error, 'willRetry': false});
    await Future<void>.delayed(Duration.zero);
    expect(controller.takeTurnIssuePopup('task', 'new'), isTrue);
    transport.notify('turn/completed', {
      'threadId': 'task',
      'turn': {
        'id': 'new',
        'status': 'failed',
        'error': {
          'message': 'Codex reply failed',
          'codexErrorInfo': {
            'httpConnectionFailed': {'httpStatusCode': 503}
          },
          'additionalDetails': 'Service unavailable',
        },
      },
    });
    await Future<void>.delayed(Duration.zero);
    final issue = controller.turnIssueForTask('task')!;
    expect(issue.code, 'httpConnectionFailed');
    expect(issue.details, 'Service unavailable');
    expect(controller.takeTurnIssuePopup('task', 'new'), isFalse);

    transport.notify('error', {
      ...error,
      'threadId': 'other',
      'willRetry': false,
    });
    await Future<void>.delayed(Duration.zero);
    expect(controller.turnIssueForTask('other'), isNotNull);
    expect(controller.hasTurnIssuePopup('other', 'new'), isFalse);
  });

  test('inherits remote Fast without overriding it on new turns', () async {
    final transport = Transport()
      ..threadLoaded = true
      ..handle = (call) => switch (call['method']) {
            'thread/resume' => {
                'model': 'model',
                'reasoningEffort': 'high',
                'serviceTier': 'fast',
              },
            _ => {},
          };
    final rpc = JsonRpcClient(transport)..start();
    final controller =
        AppController.connectedForTesting(rpc: rpc, cachedTasks: [task()]);
    await controller.selectTask('task');
    await pumpEventQueue();
    expect(controller.selectedTask!.serviceTier, 'fast');
    expect(controller.draftForTask('task').settings.serviceTier, isNull);
    await controller.sendPrompt('Use remote settings');
    final start =
        transport.calls.singleWhere((c) => c['method'] == 'turn/start');
    expect((start['params'] as Map).containsKey('serviceTierForTurn'), isFalse);
    transport.notify('thread/settings/updated', {
      'threadId': 'task',
      'threadSettings': {
        'model': 'model',
        'effort': 'high',
        'serviceTier': null
      },
    });
    await Future<void>.delayed(Duration.zero);
    expect(controller.selectedTask!.serviceTier, isNull);
    controller.dispose();
    await rpc.close();
  });

  test('Fast overrides survive queueing but never change a steered turn',
      () async {
    final transport = Transport();
    final rpc = JsonRpcClient(transport)..start();
    final controller =
        AppController.connectedForTesting(rpc: rpc, cachedTasks: [task()]);
    await controller.selectTask('task');
    await controller.sendPrompt('Fast next turn', serviceTier: 'fast');
    expect(
        transport.calls.lastWhere((c) => c['method'] == 'turn/start')['params'],
        containsPair('serviceTierForTurn', 'fast'));
    transport.handle = (call) => call['method'] == 'thread/turns/list'
        ? {
            'data': [
              {'id': 'active', 'status': 'inProgress'}
            ]
          }
        : {};
    await controller.sendPrompt('Steer',
        mode: TaskSendMode.steer, serviceTier: 'default');
    final steer = transport.calls.lastWhere((c) => c['method'] == 'turn/steer');
    expect((steer['params'] as Map).containsKey('serviceTierForTurn'), isFalse);
    await controller.disconnect();
    await controller.sendPrompt('Queued Fast', serviceTier: 'fast');
    expect(controller.queuedMessagesForTask('task').single.serviceTier, 'fast');
    controller.dispose();
    await rpc.close();
  });

  test('Desktop Fast update wins over an older resume response', () async {
    final transport = Transport()
      ..threadLoaded = true
      ..withheldMethods.add('thread/resume');
    final rpc = JsonRpcClient(transport)..start();
    final controller =
        AppController.connectedForTesting(rpc: rpc, cachedTasks: [task()]);
    final selecting = controller.selectTask('task');
    await Future<void>.delayed(Duration.zero);
    final resume =
        transport.calls.singleWhere((c) => c['method'] == 'thread/resume');
    transport.notify('thread/settings/updated', {
      'threadId': 'task',
      'threadSettings': {'serviceTier': 'fast'},
    });
    transport.input.add(jsonEncode({
      'id': resume['id'],
      'result': {
        'model': 'model',
        'reasoningEffort': 'high',
        'serviceTier': null
      },
    }));
    await selecting;
    await pumpEventQueue();
    expect(controller.selectedTask!.serviceTier, 'fast');
    controller.dispose();
    await rpc.close();
  });

  test('new tasks retain the server tier without forcing standard', () async {
    final transport = Transport()
      ..handle = (call) => call['method'] == 'thread/start'
          ? {
              'thread': {'id': 'new'},
              'serviceTier': 'fast'
            }
          : {};
    final rpc = JsonRpcClient(transport)..start();
    final controller = AppController.connectedForTesting(rpc: rpc);
    await controller.startNewTask(cwd: '/repo', prompt: 'Hello');
    expect(controller.selectedTask!.serviceTier, 'fast');
    final start =
        transport.calls.singleWhere((c) => c['method'] == 'turn/start');
    expect((start['params'] as Map).containsKey('serviceTierForTurn'), isFalse);
    controller.dispose();
    await rpc.close();
  });

  test('anonymous workspace creation failure never starts in the home folder',
      () async {
    final transport = Transport();
    final rpc = JsonRpcClient(transport)..start();
    final controller = AppController.connectedForTesting(
      rpc: rpc,
      createAnonymousWorkspace: () async => throw StateError('No workspace'),
    );
    try {
      await expectLater(controller.startNewTask(cwd: '  ', prompt: 'Hello'),
          throwsStateError);
      expect(transport.calls, isEmpty);
      expect(controller.selectedTask, isNull);
    } finally {
      controller.dispose();
      await rpc.close();
    }
  });

  test('queued videos retain media metadata but never create image inputs',
      () async {
    final transport = Transport();
    final rpc = JsonRpcClient(transport)..start();
    final controller =
        AppController.connectedForTesting(rpc: rpc, cachedTasks: [task()]);
    await controller.selectTask('task');
    await controller.disconnect();
    await controller
        .sendPrompt('Inspect', mode: TaskSendMode.queue, attachments: const [
      RemoteAttachment(
          path: '/remote/clip', isImage: true, mimeType: 'video/mp4'),
    ]);
    final pending = controller.queuedMessagesForTask('task').single;
    expect(pending.imagePaths, isEmpty);
    expect(pending.text, contains('Video file (video/mp4):\n/remote/clip'));
    controller.dispose();
    await rpc.close();
  });

  test('disposing before initialization does not erase saved drafts', () async {
    final store = MemoryProfileStore();
    await store.writeWorkspace({
      'drafts': ['existing state']
    });
    AppController(store: store).dispose();
    await Future<void>.delayed(Duration.zero);
    expect((await store.readWorkspace())['drafts'], ['existing state']);
  });

  test('timed-out submission is durable and refresh never resends it',
      () async {
    final store = MemoryProfileStore();
    final transport = Transport()..withheldMethods.add('turn/start');
    final rpc = JsonRpcClient(transport,
        requestTimeout: const Duration(milliseconds: 50))
      ..start();
    final controller = AppController.connectedForTesting(
        rpc: rpc, store: store, cachedTasks: [task()]);
    await controller.selectTask('task');
    await controller.sendPrompt('Do this once');
    final pending = controller.queuedMessagesForTask('task').single;
    expect(controller.deliveryState(pending.id), 'uncertain');
    final saved = await store.readWorkspace();
    expect((saved['outbox'] as List).single['state'], 'uncertain');
    await controller.refreshTasks();
    await Future<void>.delayed(Duration.zero);
    expect(
        transport.calls.where((call) => call['method'] == 'turn/start').length,
        1);
    controller.dispose();
    await rpc.close();
  });

  test('project change notifications refresh without waiting for timer polling',
      () async {
    final transport = Transport();
    final rpc = JsonRpcClient(transport)..start();
    final controller = AppController.connectedForTesting(rpc: rpc);
    transport.notify('project/changed', {});
    await Future<void>.delayed(const Duration(milliseconds: 350));
    expect(transport.calls.any((call) => call['method'] == 'project/list'),
        isTrue);
    expect(
        transport.calls.any((call) => call['method'] == 'thread/list'), isTrue);
    controller.dispose();
    await rpc.close();
  });

  test('search, pin, fork and revert use bounded server operations', () async {
    final transport = Transport()
      ..handle = (call) => switch (call['method']) {
            'thread/list' => {'data': [], 'nextCursor': null},
            'thread/metadata/update' => {
                'thread': {'id': 'task', 'isPinned': true}
              },
            'thread/fork' => {
                'thread': {'id': 'fork', 'cwd': '/repo'}
              },
            _ => {},
          };
    final rpc = JsonRpcClient(transport)..start();
    final api = CodexRemoteApi(rpc);
    await api.readTaskPage(
        searchTerm: 'needle', archived: true, isPinned: true, cursor: 'next');
    expect(
        transport.calls.last['params'], containsPair('searchTerm', 'needle'));
    expect(transport.calls.last['params'], containsPair('limit', 20));
    await api.pinThread('task', true);
    expect((await api.forkThread('task', lastTurnId: 'turn')).id, 'fork');
    expect(transport.calls.last['params'],
        {'threadId': 'task', 'lastTurnId': 'turn', 'excludeTurns': true});
    await api.revertThread('task', 'turn');
    expect(transport.calls.last['params'],
        {'threadId': 'task', 'beforeTurnId': 'turn'});
    await rpc.close();
  });

  test('old servers must not silently pretend to pin tasks', () async {
    final transport = Transport();
    final rpc = JsonRpcClient(transport)..start();
    await expectLater(
        CodexRemoteApi(rpc).pinThread('task', true), throwsUnsupportedError);
    await rpc.close();
  });

  test(
      'goal status update preserves objective and usage; notifications refresh UI state',
      () async {
    final transport = Transport()
      ..handle = (call) => {
            if (call['method'] == 'thread/goal/set')
              'goal': {
                'objective': 'Keep going',
                'status': call['params']['status'],
                'tokensUsed': 100,
                'timeUsedSeconds': 12,
                'tokenBudget': 900,
              },
          };
    final rpc = JsonRpcClient(transport)..start();
    final controller =
        AppController.connectedForTesting(rpc: rpc, cachedTasks: [task()]);
    await controller.selectTask('task');
    await controller.setGoalPaused(true);
    expect(transport.calls.last['params'],
        {'threadId': 'task', 'status': 'paused', 'origin': 'user'});
    expect(controller.selectedGoal!.tokensUsed, 100);
    transport.notify('thread/goal/updated', {
      'threadId': 'task',
      'goal': {
        'objective': 'Keep going',
        'status': 'active',
        'tokensUsed': 150,
      }
    });
    await Future<void>.delayed(Duration.zero);
    expect(controller.selectedGoal!.tokensUsed, 150);
    transport.notify('thread/goal/cleared', {'threadId': 'task'});
    await Future<void>.delayed(Duration.zero);
    expect(controller.selectedGoal, isNull);
    controller.dispose();
    await rpc.close();
  });

  test('draft and queue survive disconnect and controller recreation',
      () async {
    final store = MemoryProfileStore();
    final transport = Transport();
    final rpc = JsonRpcClient(transport)..start();
    final first = AppController.connectedForTesting(
        rpc: rpc, store: store, cachedTasks: [task()]);
    await first.selectTask('task');
    await first.disconnect();
    final draft = first.draftForTask('task');
    draft.composer.text = 'Remember this draft';
    draft.settings = const TurnSettings(
        model: 'model', effort: 'high', serviceTier: 'priority');
    draft.changed();
    await first.sendPrompt('Send when connected', mode: TaskSendMode.queue);
    await first.flushWorkspace();
    expect(first.queuedMessagesForTask('task').length, 1);
    first.dispose();

    final secondRpc = JsonRpcClient(Transport())..start();
    final second = AppController.connectedForTesting(
        rpc: secondRpc, store: store, cachedTasks: [task()]);
    await second.initialize();
    expect(second.draftForTask('task').composer.text, 'Remember this draft');
    expect(second.draftForTask('task').settings.fast, isTrue);
    expect(second.queuedMessagesForTask('task').single.text,
        'Send when connected');
    second.dispose();
    await secondRpc.close();
  });

  test('in-flight messages restore as uncertain and remain scoped to host',
      () async {
    final store = MemoryProfileStore();
    await store.writeWorkspace({
      'outbox': [
        {
          'host': 'test',
          'task': 'task',
          'state': 'sending',
          'message':
              const QueuedTaskMessage(id: 'pending', text: 'Do work').toJson(),
        }
      ]
    });
    final rpc = JsonRpcClient(Transport())..start();
    final controller =
        AppController.connectedForTesting(rpc: rpc, store: store);
    await controller.initialize();
    expect(controller.deliveryState('pending'), 'uncertain');
    expect(controller.queuedMessagesForTask('task').length, 1);
    controller.dispose();
    await rpc.close();
    final otherRpc = JsonRpcClient(Transport())..start();
    final other = AppController.connectedForTesting(
        rpc: otherRpc, store: store, hostId: 'another');
    await other.initialize();
    expect(other.queuedMessagesForTask('task'), isEmpty);
    other.dispose();
    await otherRpc.close();
  });

  test('attachment restore retains upload token for resumable transfer', () {
    Future<RemoteAttachment> upload(attachment, target, cancellation,
            {onProgress}) async =>
        const RemoteAttachment(path: '/remote/file', isImage: false);
    final first = TaskDraft(
        upload: upload, canUpload: () => false, retainFilesOnDispose: true);
    first.addAttachment(const LocalAttachment(
        name: 'file', path: '/private/file', size: 12, isImage: false));
    final saved = first.toJson();
    final next = TaskDraft(
        upload: upload, canUpload: () => false, retainFilesOnDispose: true)
      ..restore(saved);
    expect(next.attachments.single.target.token,
        first.attachments.single.target.token);
    expect(next.attachments.single.state, AttachmentState.waiting);
    first.dispose();
    next.dispose();
  });
}
