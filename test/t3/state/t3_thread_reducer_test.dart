import 'package:android_ssh_codex/src/t3/model/t3_server_config.dart';
import 'package:android_ssh_codex/src/t3/model/t3_shell_models.dart';
import 'package:android_ssh_codex/src/t3/model/t3_thread_models.dart';
import 'package:android_ssh_codex/src/t3/model/t3_turn_item.dart';
import 'package:android_ssh_codex/src/t3/state/t3_thread_reducer.dart';
import 'package:flutter_test/flutter_test.dart';

import 't3_models_and_commands_test.dart'
    show modelSelection, timestamp, turnItem;
import 't3_shell_reducer_test.dart' show appThread;

Map<String, Object?> _assistant(String id, int ordinal, String text,
        {bool streaming = false}) =>
    {
      ...turnItem('assistant_message', id: id, ordinal: ordinal),
      'messageId': 'message-$id',
      'phase': 'final_answer',
      'text': text,
      'streaming': streaming,
      if (streaming) 'status': 'running',
      if (streaming) 'completedAt': null,
    };

Map<String, Object?> _visible(
  Map<String, Object?> item,
  int position, {
  String visibility = 'local',
}) =>
    {
      'position': position,
      'visibility': visibility,
      'sourceThreadId': item['threadId'],
      'sourceItemId': item['id'],
      'item': item,
    };

Map<String, Object?> _snapshot({
  int sequence = 5,
  List<Map<String, Object?>> items = const [],
}) =>
    {
      'kind': 'snapshot',
      'snapshotSequence': sequence,
      'hasMoreHistory': true,
      'historyCursor': 'page-1',
      'latestLocalTurnOrdinal': 10,
      'projection': <String, Object?>{
        'thread': appThread('thread-1'),
        'runs': [],
        'attempts': [],
        'nodes': [],
        'subagents': [],
        'providerSessions': [],
        'providerThreads': [],
        'providerTurns': [],
        'runtimeRequests': [],
        'messages': [],
        'plans': [],
        'turnItems': items,
        'checkpointScopes': [],
        'checkpoints': [],
        'contextHandoffs': [],
        'contextTransfers': [],
        'visibleTurnItems': [
          for (var index = 0; index < items.length; index++)
            _visible(items[index], index),
        ],
        'updatedAt': timestamp,
      },
    };

Map<String, Object?> _event(
  int sequence,
  String type,
  Map<String, Object?> payload, {
  String threadId = 'thread-1',
}) =>
    {
      'kind': 'event',
      'sequence': sequence,
      'event': {
        'id': 'event-$sequence',
        'threadId': threadId,
        'type': type,
        'occurredAt': timestamp,
        'payload': payload,
      },
    };

Map<String, Object?> _run(String id, int ordinal, String status) => {
      'id': id,
      'threadId': 'thread-1',
      'ordinal': ordinal,
      'providerInstanceId': 'codex',
      'modelSelection': modelSelection,
      'providerThreadId': 'provider-thread-1',
      'userMessageId': 'user-message-1',
      'rootNodeId': 'node-1',
      'activeAttemptId': null,
      'status': status,
      if (status == 'queued') 'queuePosition': 1,
      'requestedAt': timestamp,
      'startedAt': status == 'queued' ? null : timestamp,
      'completedAt': status == 'completed' ? timestamp : null,
      'checkpointId': null,
      'contextHandoffId': null,
    };

Map<String, Object?> _checkpoint(
  String id,
  int ordinal, {
  String status = 'ready',
}) =>
    {
      'id': id,
      'threadId': 'thread-1',
      'scopeId': 'scope-1',
      'runId': 'run-1',
      'ordinalWithinScope': ordinal,
      'appRunOrdinal': 1,
      'status': status,
      'files': [
        {'path': 'notes.txt'},
        {'path': 'README.md'},
      ],
      'capturedAt': timestamp,
    };

const _request = <String, Object?>{
  'id': 'approval-1',
  'nodeId': 'node-1',
  'providerTurnId': 'provider-turn-1',
  'nativeRequestRef': null,
  'kind': 'command',
  'status': 'pending',
  'responseCapability': {'type': 'live', 'providerSessionId': 'session-1'},
  'createdAt': timestamp,
  'resolvedAt': null,
};

const _subagent = <String, Object?>{
  'id': 'subagent-node',
  'threadId': 'thread-1',
  'runId': 'run-1',
  'parentNodeId': 'node-1',
  'origin': 'app_owned',
  'createdBy': 'agent',
  'driver': 'codex',
  'providerInstanceId': 'codex',
  'providerThreadId': null,
  'childThreadId': 'child-thread-1',
  'nativeTaskRef': null,
  'prompt': 'Run tests',
  'title': 'Test runner',
  'model': null,
  'status': 'running',
  'result': null,
  'startedAt': timestamp,
  'completedAt': null,
  'updatedAt': timestamp,
};

void main() {
  test(
    'snapshots decode checkpoints and accept legacy absent or null lists',
    () {
      final raw = _snapshot();
      final projection = raw['projection']! as Map<String, Object?>;
      final legacy = {...projection}..remove('checkpoints');
      for (final json in [
        legacy,
        {...legacy, 'checkpoints': null},
      ]) {
        final decoded = T3ThreadProjection.fromJson(json);
        expect(decoded.checkpoints, isEmpty);
        expect(decoded.latestReadyCheckpointTurnCount, 0);
      }

      final decoded = T3ThreadProjection.fromJson({
        ...projection,
        'checkpoints': [
          _checkpoint('latest', 4),
          _checkpoint('stale', 9, status: 'stale'),
          {..._checkpoint('initial', 0), 'runId': null, 'appRunOrdinal': null},
        ],
      });
      expect(decoded.checkpoints.map((row) => row.id), [
        'latest',
        'stale',
        'initial',
      ]);
      expect(decoded.latestReadyCheckpointTurnCount, 4);
      final checkpoint = decoded.checkpoints.first;
      expect(checkpoint.threadId, 'thread-1');
      expect(checkpoint.scopeId, 'scope-1');
      expect(checkpoint.runId, 'run-1');
      expect(checkpoint.ordinalWithinScope, 4);
      expect(checkpoint.appRunOrdinal, 1);
      expect(checkpoint.status, 'ready');
      expect(checkpoint.fileCount, 2);
      expect(checkpoint.capturedAt, DateTime.parse(timestamp));
      expect(decoded.checkpoints.last.runId, isNull);
      expect(decoded.checkpoints.last.appRunOrdinal, isNull);
      expect(() => decoded.checkpoints.clear(), throwsUnsupportedError);
      final replacement = decoded.copyWith(
        checkpoints: [decoded.checkpoints[1]],
      );
      expect(replacement.latestReadyCheckpointTurnCount, 0);
      expect(() => replacement.checkpoints.clear(), throwsUnsupportedError);
      expect(T3ThreadProjection(thread: decoded.thread).checkpoints, isEmpty);

      for (final invalid in [
        false,
        [null],
        [<String, Object?>{}],
      ]) {
        expect(
          () => T3ThreadProjection.fromJson({
            ...projection,
            'checkpoints': invalid,
          }),
          throwsA(isA<T3SchemaException>()),
        );
      }
    },
  );

  test('checkpoint events insert and replace captures by ID', () {
    final snapshot = T3ThreadReducer.apply(
      const T3ThreadStreamState(),
      _snapshot(),
    );
    final synchronized = T3ThreadReducer.apply(snapshot, {
      'kind': 'synchronized',
    });
    final first = T3ThreadReducer.apply(
      synchronized,
      _event(6, 'checkpoint.captured', _checkpoint('capture-1', 2)),
    );
    final second = T3ThreadReducer.apply(
      first,
      _event(7, 'checkpoint.captured', _checkpoint('capture-2', 3)),
    );
    final recaptured = T3ThreadReducer.apply(
      second,
      _event(
        8,
        'checkpoint.captured',
        _checkpoint('capture-2', 3, status: 'error'),
      ),
    );

    expect(first.projection!.latestReadyCheckpointTurnCount, 2);
    expect(second.projection!.latestReadyCheckpointTurnCount, 3);
    expect(recaptured.projection!.latestReadyCheckpointTurnCount, 2);
    expect(recaptured.projection!.checkpoints.map((row) => row.id), [
      'capture-1',
      'capture-2',
    ]);
    expect(recaptured.projection!.checkpoints.last.status, 'error');
    expect(recaptured.sequence, 8);
    expect(recaptured.isSynchronized, isTrue);
    expect(recaptured.hasMoreHistory, isTrue);
    expect(recaptured.historyCursor, 'page-1');
    expect(
      T3ThreadReducer.apply(
        recaptured,
        _event(7, 'checkpoint.captured', _checkpoint('capture-2', 3)),
      ),
      same(recaptured),
    );
  });

  test('rejects malformed and mismatched checkpoint captures', () {
    final snapshot = T3ThreadReducer.apply(
      const T3ThreadStreamState(),
      _snapshot(),
    );
    final checkpoint = _checkpoint('capture-1', 0);
    const badValues = {
      'id': '',
      'threadId': ' ',
      'scopeId': '',
      'runId': 123,
      'ordinalWithinScope': -1,
      'appRunOrdinal': 0,
      'status': 'pending',
      'files': {},
      'capturedAt': '2026-12-02T07:45:00',
    };
    for (final MapEntry(:key, :value) in badValues.entries) {
      expect(
        () => T3ThreadReducer.apply(
          snapshot,
          _event(6, 'checkpoint.captured', {...checkpoint, key: value}),
        ),
        throwsA(
          isA<T3SchemaException>().having(
            (error) => error.path,
            'path',
            'Checkpoint.$key',
          ),
        ),
      );
    }
    expect(
      () => T3ThreadReducer.apply(
        snapshot,
        _event(6, 'checkpoint.captured', {
          ...checkpoint,
          'threadId': 'thread-2',
        }),
      ),
      throwsA(
        isA<T3SchemaException>().having(
          (error) => error.path,
          'path',
          'ThreadStreamItem.event.payload.threadId',
        ),
      ),
    );
    expect(snapshot.projection!.checkpoints, isEmpty);
    expect(snapshot.sequence, 5);
  });

  test('replays desktop import history with a subagent and tool calls', () {
    const threadId = 'import:codex:fixture';
    final subagent = {
      ...turnItem('subagent', id: 'delegated', ordinal: 1),
      'threadId': threadId,
      'subagentId': 'subagent-node',
      'origin': 'app_owned',
      'driver': 'codex',
      'providerInstanceId': 'codex',
      'childThreadId': 'child-thread',
      'prompt': 'Inspect the fixture',
      // v0.1.13 sends an explicit null for projected undefined progress.
      'progress': null,
      'result': 'Completed',
    };
    final tool = {
      ...turnItem('dynamic_tool', id: 'tool', ordinal: 2),
      'threadId': threadId,
      'toolName': 'inspect',
      'input': {'target': 'fixture'},
      'output': [
        {'type': 'text', 'text': 'Result'},
      ],
    };
    final command = {
      ...turnItem('command_execution', id: 'command', ordinal: 3),
      'threadId': threadId,
      'input': 'test-example',
      'exitCode': null,
      'output': null,
    };
    final answer = {
      ..._assistant('answer', 4, 'Done'),
      'threadId': threadId,
      'phase': null,
    };
    final snapshot = _snapshot(items: [subagent, tool, command, answer]);
    (snapshot['projection']! as Map<String, Object?>).addAll({
      'thread': appThread(threadId),
      'runs': [
        {
          ..._run('run-1', 1, 'completed'),
          'threadId': threadId,
          'queueHeld': null
        },
      ],
      'subagents': [
        {..._subagent, 'threadId': threadId},
      ],
    });
    final state = T3ThreadReducer.apply(const T3ThreadStreamState(), snapshot);
    final projection = state.projection!;
    expect(projection.thread.id, threadId);
    expect(projection.runs.single.queueHeld, isFalse);
    expect(projection.subagents.single['id'], 'subagent-node');
    expect(projection.visibleTurnItems.map((item) => item.id),
        ['delegated', 'tool', 'command', 'answer']);
    expect((projection.visibleTurnItems[0] as T3SubagentItem).progress, isNull);
    final toolItem = projection.visibleTurnItems[1] as T3DynamicToolItem;
    expect(toolItem.toolName, 'inspect');
    expect((toolItem.input as Map)['target'], 'fixture');
    expect((projection.visibleTurnItems[2] as T3CommandExecutionItem).exitCode,
        isNull);

    final live = T3ThreadReducer.apply(
      state,
      _event(6, 'turn-item.updated', {...subagent, 'progress': 'Inspected'},
          threadId: threadId),
    );
    final earlier = {...subagent, 'id': 'earlier', 'ordinal': 0};
    final history = T3ThreadReducer.prependHistoryPage(
      live,
      cursor: 'page-1',
      rawPage: {
        'snapshotSequence': 6,
        'items': [_visible(earlier, 0)],
        'hasMoreHistory': false,
        'nextCursor': null,
      },
    );
    expect(history.sequence, 6);
    expect(history.projection!.visibleTurnItems.map((item) => item.id),
        ['earlier', 'delegated', 'tool', 'command', 'answer']);
    expect((history.projection!.visibleTurnItems[1] as T3SubagentItem).progress,
        'Inspected');
    expect(
        () => T3TurnItem.fromJson({...subagent, 'progress': false}),
        throwsA(isA<T3SchemaException>()
            .having((error) => error.path, 'path', 'TurnItem.progress')));
  });

  test(
      'snapshot ordering, catch-up, and streaming replacements are deterministic',
      () {
    final snapshot = T3ThreadReducer.apply(
      const T3ThreadStreamState(),
      _snapshot(
          items: [_assistant('z', 8, 'Second'), _assistant('a', 8, 'First')]),
    );
    expect(snapshot.sequence, 5);
    expect(snapshot.historyCursor, 'page-1');
    expect(snapshot.hasMoreHistory, isTrue);
    expect(snapshot.isSynchronized, isFalse);
    expect(snapshot.projection!.visibleTurnItems.map((item) => item.id),
        ['a', 'z']);

    final caughtUp = T3ThreadReducer.apply(snapshot, {'kind': 'synchronized'});
    expect(caughtUp.isSynchronized, isTrue);
    expect(caughtUp.projection, same(snapshot.projection));
    expect(caughtUp.sequence, 5);

    final streaming = _event(
        7, 'turn-item.updated', _assistant('b', 6, 'Hel', streaming: true));
    final streamed = T3ThreadReducer.apply(caughtUp, streaming);
    expect(
        (streamed.projection!.visibleTurnItems.first as T3AssistantMessageItem)
            .streaming,
        isTrue);
    expect(T3ThreadReducer.apply(streamed, streaming), same(streamed));
    expect(
      T3ThreadReducer.apply(streamed,
          _event(6, 'turn-item.updated', _assistant('old', 6, 'Old'))),
      same(streamed),
    );
    expect(
      T3ThreadReducer.apply(
          streamed,
          _event(8, 'turn-item.updated', _assistant('other', 6, 'Other'),
              threadId: 'other')),
      same(streamed),
    );

    final completed = T3ThreadReducer.apply(
      streamed,
      _event(8, 'turn-item.updated', _assistant('b', 8, 'Hello')),
    );
    final projection = completed.projection!;
    expect(projection.turnItems.map((item) => item.id), ['z', 'a', 'b']);
    expect(projection.visibleTurnItems.map((item) => item.id), ['a', 'b', 'z']);
    final answer = projection.visibleTurnItems[1] as T3AssistantMessageItem;
    expect(answer.text, 'Hello');
    expect(answer.streaming, isFalse);
    expect(
        (streamed.projection!.visibleTurnItems.first as T3AssistantMessageItem)
            .text,
        'Hel');
    expect(() => projection.visibleTurnItems.clear(), throwsUnsupportedError);
  });

  test(
    'reconnect snapshots replace thread state at equal or lower sequences',
    () {
      final snapshot = T3ThreadReducer.apply(
        const T3ThreadStreamState(),
        _snapshot(items: [_assistant('old', 1, 'Before reconnect')]),
      );
      final synchronized = T3ThreadReducer.apply(snapshot, {
        'kind': 'synchronized',
      });

      for (final sequence in [5, 4]) {
        final replacement = T3ThreadReducer.apply(synchronized, {
          ..._snapshot(
            sequence: sequence,
            items: [_assistant('new', 1, 'After reconnect')],
          ),
          'hasMoreHistory': false,
          'historyCursor': null,
        });
        expect(replacement.sequence, sequence);
        expect(replacement.projection!.turnItems.single.id, 'new');
        expect(replacement.projection!.visibleTurnItems.single.id, 'new');
        expect(replacement.hasMoreHistory, isFalse);
        expect(replacement.historyCursor, isNull);
        expect(replacement.isSynchronized, isFalse);
      }
    },
  );

  test('run and request updates leave the timeline alone', () {
    final snapshot =
        T3ThreadReducer.apply(const T3ThreadStreamState(), _snapshot());
    final waiting = T3ThreadReducer.apply(
        snapshot, _event(6, 'run.created', _run('run-1', 1, 'waiting')));
    final queued = T3ThreadReducer.apply(
        waiting, _event(7, 'run.created', _run('run-2', 2, 'queued')));
    expect(queued.activeRun?.id, 'run-1');
    expect(queued.activeRun?.status, T3RunStatus.waiting);

    final approvalCard = T3ThreadReducer.apply(
        queued,
        _event(8, 'turn-item.updated', {
          ...turnItem('approval_request'),
          'requestId': 'approval-1',
          'requestKind': 'command',
          'prompt': 'Run unit tests?',
          'options': [
            {'decision': 'accept', 'label': 'Run tests'}
          ],
        }));
    final card = approvalCard.projection!.visibleTurnItems.single
        as T3ApprovalRequestItem;
    expect(card.requestKind, 'command');

    final pending = T3ThreadReducer.apply(
        approvalCard, _event(9, 'runtime-request.updated', _request));
    expect(pending.pendingRequests.single.id, card.requestId);
    final resolved = T3ThreadReducer.apply(
        pending,
        _event(10, 'runtime-request.updated', {
          ..._request,
          'status': 'resolved',
          'decision': 'accept',
          'resolvedAt': timestamp,
        }));
    expect(resolved.pendingRequests, isEmpty);
    expect(resolved.projection!.runtimeRequests.single.decision,
        T3ApprovalDecision.accept);
    expect(resolved.projection!.visibleTurnItems,
        same(approvalCard.projection!.visibleTurnItems));
    final finished = T3ThreadReducer.apply(
        resolved, _event(11, 'run.updated', _run('run-1', 1, 'completed')));
    expect(finished.projection!.runs.length, 2);
    expect(finished.activeRun?.id, 'run-2');
  });

  test(
      'message, plan, subagent, and thread events update their own collections',
      () {
    final snapshot =
        T3ThreadReducer.apply(const T3ThreadStreamState(), _snapshot());
    final message = T3ThreadReducer.apply(
        snapshot,
        _event(6, 'message.updated', {
          'id': 'message-a',
          'threadId': 'thread-1',
          'runId': 'run-1',
          'nodeId': 'node-1',
          'createdBy': 'agent',
          'creationSource': 'provider',
          'role': 'assistant',
          'text': 'Here is the plan.',
          'attachments': [],
          'streaming': false,
          'createdAt': timestamp,
          'updatedAt': timestamp,
        }));
    final plan = T3ThreadReducer.apply(
        message,
        _event(7, 'plan.updated', {
          'id': 'plan-a',
          'threadId': 'thread-1',
          'runId': 'run-1',
          'nodeId': 'node-1',
          'kind': 'proposed_plan',
          'markdown': '# Verify',
          'status': 'active',
        }));
    final subagent =
        T3ThreadReducer.apply(plan, _event(8, 'subagent.updated', _subagent));
    final changed = T3ThreadReducer.apply(
        subagent,
        _event(9, 'thread.metadata-updated',
            appThread('thread-1', title: 'Renamed')));
    final projection = changed.projection!;
    expect(projection.messages.single['text'], 'Here is the plan.');
    expect(projection.plans.single['markdown'], '# Verify');
    expect(projection.subagents.single['id'], 'subagent-node');
    expect(projection.thread.title, 'Renamed');
    expect(projection.turnItems, same(snapshot.projection!.turnItems));
    expect(projection.runs, same(snapshot.projection!.runs));
    expect(changed.sequence, 9);
  });

  test(
      'unknown events advance the resume cursor and future items preserve titles',
      () {
    final snapshot =
        T3ThreadReducer.apply(const T3ThreadStreamState(), _snapshot());
    final unknown = T3ThreadReducer.apply(snapshot, {
      'kind': 'unknown-event',
      'sequence': 6,
      'eventType': 'future.updated',
    });
    expect(unknown.sequence, 6);
    expect(unknown.projection, same(snapshot.projection));
    for (final sequence in [6, 5]) {
      expect(
        T3ThreadReducer.apply(unknown, {
          'kind': 'unknown-event',
          'sequence': sequence,
          'eventType': 'future.updated',
        }),
        same(unknown),
      );
    }
    final rawUnknown =
        T3ThreadReducer.apply(unknown, _event(7, 'future.updated', {}));
    expect(rawUnknown.sequence, 7);
    expect(rawUnknown.projection, same(snapshot.projection));

    final newItem = T3ThreadReducer.apply(
        rawUnknown,
        _event(8, 'turn-item.updated', {
          ...turnItem('future_card'),
          'title': 'Future card',
        }));
    final card =
        newItem.projection!.visibleTurnItems.single as T3UnknownTurnItem;
    expect(card.rawType, 'future_card');
    expect(card.title, 'Future card');
  });

  test('history honors the request cursor and keeps existing live records', () {
    final snapshot = T3ThreadReducer.apply(
      const T3ThreadStreamState(),
      _snapshot(items: [_assistant('live', 8, 'Live body')]),
    );
    final live = T3ThreadReducer.apply(
        snapshot, _event(6, 'subagent.updated', _subagent));
    expect(
      T3ThreadReducer.prependHistoryPage(live,
          cursor: 'stale-cursor', rawPage: {}),
      same(live),
    );

    final page = {
      'snapshotSequence': 4,
      'nextCursor': 'page-2',
      'hasMoreHistory': true,
      'items': [
        _visible(_assistant('live', 8, 'Stale body'), 4),
        _visible(_assistant('old-z', 2, 'Second'), 3),
        _visible(_assistant('old-a', 2, 'First'), 2),
        _visible(_assistant('old-z', 2, 'Duplicate'), 3),
        _visible({
          ..._assistant('inherited', 1, 'Inherited'),
          'threadId': 'parent-thread',
        }, 1, visibility: 'inherited'),
      ],
      'subagents': [
        {..._subagent, 'prompt': 'Stale prompt'},
        {..._subagent, 'id': 'old-subagent'},
      ],
    };
    final prepended = T3ThreadReducer.prependHistoryPage(live,
        cursor: 'page-1', rawPage: page);
    final projection = prepended.projection!;
    expect(projection.visibleTurnItems.map((item) => item.id),
        ['inherited', 'old-a', 'old-z', 'live']);
    expect(projection.turnItems.map((item) => item.id),
        ['old-a', 'old-z', 'live']);
    expect((projection.visibleTurnItems.last as T3AssistantMessageItem).text,
        'Live body');
    expect(projection.subagents.map((item) => item['id']),
        ['old-subagent', 'subagent-node']);
    expect(projection.subagents.last['prompt'], 'Run tests');
    expect(prepended.sequence, 6);
    expect(prepended.historyCursor, 'page-2');
    expect(prepended.hasMoreHistory, isTrue);
    expect(
        T3ThreadReducer.prependHistoryPage(prepended,
            cursor: 'page-1', rawPage: page),
        same(prepended));

    final exhausted = T3ThreadReducer.prependHistoryPage(prepended,
        cursor: 'page-2',
        rawPage: {
          'snapshotSequence': 6,
          'items': [],
          'nextCursor': null,
          'hasMoreHistory': false,
        });
    expect(exhausted.historyCursor, isNull);
    expect(exhausted.hasMoreHistory, isFalse);
    expect(exhausted.sequence, 6);
  });

  test(
      'malformed stream fields and the matching history page throw schema errors',
      () {
    final snapshot =
        T3ThreadReducer.apply(const T3ThreadStreamState(), _snapshot());
    final schemaError = throwsA(isA<T3SchemaException>());
    final event = _event(6, 'runtime-request.updated', _request);
    final inner = event['event']! as Map<String, Object?>;
    for (final invalid in <Map<String, Object?>>[
      {},
      {...event}..remove('sequence'),
      {...event, 'sequence': 6.0},
      {
        ...event,
        'event': {...inner}..remove('id')
      },
      {
        ...event,
        'event': {...inner}..remove('type')
      },
      {
        ...event,
        'event': {...inner, 'threadId': 1}
      },
      _event(6, 'runtime-request.updated', {..._request}..remove('kind')),
      _event(6, 'runtime-request.updated',
          {..._request, 'status': 'unrecognized'}),
      _event(6, 'run.created',
          {..._run('run-1', 1, 'running')}..remove('threadId')),
    ]) {
      expect(() => T3ThreadReducer.apply(snapshot, invalid), schemaError,
          reason: '$invalid');
    }
    expect(
      () => T3ThreadReducer.prependHistoryPage(snapshot,
          cursor: 'page-1',
          rawPage: {
            'snapshotSequence': 4,
            'items': [_assistant('bare', 0, 'Wrong record shape')],
            'nextCursor': null,
            'hasMoreHistory': false,
          }),
      schemaError,
    );
  });
}
