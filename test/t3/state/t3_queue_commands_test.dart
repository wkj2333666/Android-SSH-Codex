import 'package:android_ssh_codex/src/t3/model/t3_queue_commands.dart';
import 'package:android_ssh_codex/src/t3/model/t3_server_config.dart';
import 'package:android_ssh_codex/src/t3/model/t3_thread_models.dart';
import 'package:flutter_test/flutter_test.dart';

import 't3_models_and_commands_test.dart'
    show modelSelection, timestamp, turnItem;
import 't3_shell_reducer_test.dart' show appThread;

const _commandId = 'command-1';
const _threadId = 'thread-1';
const _queuedRunId = 'queued-run-1';
const _targetRunId = 'running-run-1';
const _basePayload = {'commandId': _commandId, 'threadId': _threadId};

Map<String, Object?> _run(
  String id,
  int ordinal, {
  int? position,
  String status = 'queued',
  String? userMessageId,
}) =>
    {
      'id': id,
      'threadId': _threadId,
      'ordinal': ordinal,
      'status': status,
      'providerInstanceId': 'codex',
      'modelSelection': modelSelection,
      if (userMessageId != null) 'userMessageId': userMessageId,
      if (position != null) 'queuePosition': position,
      'requestedAt': timestamp,
      'startedAt': status == 'running' ? timestamp : null,
      'completedAt': null,
    };

Map<String, Object?> _message(String id, String text) => {
      'id': id,
      'threadId': _threadId,
      'role': 'user',
      'text': text,
      'attachments': [],
      'streaming': false,
      'createdAt': timestamp,
      'updatedAt': timestamp,
    };

void main() {
  test('promote to steer uses the queued and target run IDs', () {
    expect(
      T3QueueCommands.promoteToSteer(
        commandId: _commandId,
        threadId: _threadId,
        queuedRunId: _queuedRunId,
        targetRunId: _targetRunId,
      ),
      {
        ..._basePayload,
        'type': 'queued-message.promote-to-steer',
        'queuedRunId': _queuedRunId,
        'targetRunId': _targetRunId,
      },
    );
  });

  test('cancel uses the queued run ID', () {
    expect(
      T3QueueCommands.cancelQueuedRun(
        commandId: _commandId,
        threadId: _threadId,
        runId: _queuedRunId,
      ),
      {..._basePayload, 'type': 'queued-run.cancel', 'runId': _queuedRunId},
    );
  });

  test('edit preserves text and includes only supplied optional fields', () {
    const text = '  Updated prompt\n';
    const attachments = [
      {'id': 'attachment-1', 'type': 'file', 'name': 'notes.txt'},
    ];
    const expected = {
      ..._basePayload,
      'type': 'queued-run.edit',
      'runId': _queuedRunId,
      'text': text,
    };
    expect(
      T3QueueCommands.editQueuedRun(
        commandId: _commandId,
        threadId: _threadId,
        runId: _queuedRunId,
        text: text,
      ),
      expected,
    );
    expect(
      T3QueueCommands.editQueuedRun(
        commandId: _commandId,
        threadId: _threadId,
        runId: _queuedRunId,
        text: text,
        modelSelection: T3ModelSelection.fromJson(modelSelection),
        attachments: attachments,
      ),
      {
        ...expected,
        'modelSelection': modelSelection,
        'attachments': attachments
      },
    );
    expect(
      T3QueueCommands.editQueuedRun(
        commandId: _commandId,
        threadId: _threadId,
        runId: _queuedRunId,
        text: text,
        attachments: const [],
      ),
      {...expected, 'attachments': []},
    );
  });

  test('resume uses only the command and thread IDs', () {
    expect(
      T3QueueCommands.resumeQueue(commandId: _commandId, threadId: _threadId),
      {..._basePayload, 'type': 'queue.resume'},
    );
  });

  test('every ID argument rejects empty and whitespace-only values', () {
    final builders = {
      'promote': (Map<String, String> ids) => T3QueueCommands.promoteToSteer(
            commandId: ids['commandId']!,
            threadId: ids['threadId']!,
            queuedRunId: ids['queuedRunId']!,
            targetRunId: ids['targetRunId']!,
          ),
      'cancel': (Map<String, String> ids) => T3QueueCommands.cancelQueuedRun(
            commandId: ids['commandId']!,
            threadId: ids['threadId']!,
            runId: ids['runId']!,
          ),
      'edit': (Map<String, String> ids) => T3QueueCommands.editQueuedRun(
            commandId: ids['commandId']!,
            threadId: ids['threadId']!,
            runId: ids['runId']!,
            text: 'Edit',
          ),
      'resume': (Map<String, String> ids) => T3QueueCommands.resumeQueue(
            commandId: ids['commandId']!,
            threadId: ids['threadId']!,
          ),
    };
    const ids = {
      ..._basePayload,
      'runId': _queuedRunId,
      'queuedRunId': _queuedRunId,
      'targetRunId': _targetRunId,
    };
    for (final entry in builders.entries) {
      final builder = entry.value;
      for (final field in builder(ids).keys.where(ids.containsKey)) {
        for (final invalid in ['', ' \t\n ']) {
          expect(
            () => builder({...ids, field: invalid}),
            throwsA(isA<ArgumentError>()
                .having((error) => error.name, 'name', field)),
            reason: '${entry.key} validates $field',
          );
        }
      }
    }
  });

  test('projection orders queued runs and resolves only matching prompts', () {
    final projection = T3ThreadProjection.fromJson({
      'thread': appThread(_threadId),
      'runs': [
        _run('tied-later', 6, position: 2, userMessageId: 'item-message'),
        _run('missing', 7),
        _run('lower-ordinal', 2, userMessageId: 'message-only'),
        _run('first', 4, position: 1, userMessageId: 'unsynced-message'),
        _run('running', 1, status: 'running'),
      ],
      'turnItems': [
        {
          ...turnItem('user_message'),
          'runId': 'tied-later',
          'messageId': 'item-message',
          'inputIntent': 'queued_turn',
          'text': 'Turn item prompt',
          'attachments': [],
        },
      ],
      'messages': [
        _message('unrelated', 'Unrelated text'),
        _message('item-message', 'Older message text'),
        _message('message-only', 'Message prompt'),
      ],
      'visibleTurnItems': [],
      'runtimeRequests': [],
      'plans': [],
      'subagents': [],
    });

    final views = T3QueuedRunView.fromProjection(projection);
    expect(
      views.map((view) => (view.run.id, view.position, view.prompt)),
      [
        ('first', 1, ''),
        ('lower-ordinal', 2, 'Message prompt'),
        ('tied-later', 2, 'Turn item prompt'),
        ('missing', 7, ''),
      ],
    );
    expect(views.first.run, same(projection.runs[3]));
  });

  test('run decoding retains queue hold and defaults omitted queue fields', () {
    final held = T3Run.fromJson({
      ..._run(_queuedRunId, 1),
      'userMessageId': null,
      'queueHeld': true,
    });
    final unheld = T3Run.fromJson(_run(_queuedRunId, 1));
    expect(held.userMessageId, isNull);
    expect(held.queueHeld, isTrue);
    expect(unheld.userMessageId, isNull);
    expect(unheld.queueHeld, isFalse);
  });

  test('malformed queue fields fail with their wire field path', () {
    for (final field in ['userMessageId', 'queueHeld']) {
      expect(
        () => T3Run.fromJson({..._run(_queuedRunId, 1), field: 1}),
        throwsA(
          isA<T3SchemaException>()
              .having((error) => error.path, 'path', 'Run.$field'),
        ),
      );
    }
  });
}
