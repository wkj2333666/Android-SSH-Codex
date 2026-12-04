import 'package:android_ssh_codex/src/t3/model/t3_commands.dart';
import 'package:android_ssh_codex/src/t3/model/t3_server_config.dart';
import 'package:android_ssh_codex/src/t3/model/t3_thread_models.dart';
import 'package:android_ssh_codex/src/t3/model/t3_turn_item.dart';
import 'package:flutter_test/flutter_test.dart';

const timestamp = '2026-12-02T07:45:00.000Z';
const modelSelection = <String, Object?>{
  'instanceId': 'codex',
  'model': 'gpt-6.2-sol',
  'options': [
    {'id': 'reasoningEffort', 'value': 'high'},
  ],
};

Map<String, Object?> turnItem(String type,
        {String id = 'item-1', int ordinal = 0}) =>
    {
      'id': id,
      'threadId': 'thread-1',
      'runId': 'run-1',
      'nodeId': 'node-1',
      'providerThreadId': 'provider-thread-1',
      'providerTurnId': 'provider-turn-1',
      'nativeItemRef': null,
      'parentItemId': null,
      'type': type,
      'ordinal': ordinal,
      'status': 'completed',
      'title': null,
      'startedAt': timestamp,
      'completedAt': timestamp,
      'updatedAt': timestamp,
    };

void main() {
  test('ServerConfig decodes Codex and Antigravity from the tagged wire layout',
      () {
    final config = T3ServerConfig.fromJson({
      'environment': {
        'environmentId': 'environment-1',
        'label': 'Build machine',
        'platform': {'os': 'linux', 'arch': 'arm64'},
        'serverVersion': '0.1.13',
        'orchestrationProtocolVersion': 2,
        'capabilities': <String, Object?>{},
      },
      'cwd': '/home/user/workspace',
      'providers': [
        {
          'instanceId': 'codex',
          'driver': 'codex',
          'displayName': 'Codex',
          'enabled': true,
          'installed': true,
          'status': 'ready',
          'version': '0.134.0',
          'auth': {'status': 'authenticated'},
          'checkedAt': timestamp,
          'supportedRuntimeModes': ['approval-required', 'full-access'],
          'showInteractionModeToggle': true,
          'models': [
            {
              'slug': 'gpt-6.2-sol',
              'name': 'GPT-6.2 Sol',
              'shortName': 'Sol',
              'isDefault': true,
              'isCustom': false,
              'capabilities': {
                'optionDescriptors': [
                  {
                    'id': 'reasoningEffort',
                    'label': 'Reasoning',
                    'type': 'select',
                    'role': 'reasoning',
                    'currentValue': 'high',
                    'options': [
                      {'id': 'high', 'label': 'High', 'isDefault': true},
                    ],
                  },
                ],
              },
            },
          ],
        },
        {
          'instanceId': 'antigravity',
          'driver': 'antigravity',
          'displayName': 'Antigravity',
          'enabled': true,
          'installed': false,
          'status': 'warning',
          'version': null,
          'auth': {'status': 'unknown'},
          'checkedAt': timestamp,
          'models': [
            {
              'slug': 'antigravity-default',
              'name': 'Antigravity default',
              'isCustom': false,
              'capabilities': null,
            },
          ],
        },
      ],
    });
    expect(config.environmentId, 'environment-1');
    expect(config.environmentLabel, 'Build machine');
    expect(config.serverVersion, '0.1.13');
    expect(config.cwd, '/home/user/workspace');

    final codex = config.providers.first;
    expect(codex.instanceId, 'codex');
    expect(codex.supportedRuntimeModes, [
      T3RuntimeMode.approvalRequired,
      T3RuntimeMode.fullAccess,
    ]);
    expect(codex.showInteractionModeToggle, isTrue);
    final model = codex.models.single;
    expect(model.slug, 'gpt-6.2-sol');
    expect(model.isDefault, isTrue);
    expect(model.options.single.currentValue, 'high');
    expect(model.options.single.options.single.isDefault, isTrue);

    final antigravity = config.providers.last;
    expect(antigravity.driver, 'antigravity');
    expect(antigravity.status, 'warning');
    expect(antigravity.installed, isFalse);
    expect(antigravity.models.single.options, isEmpty);
    expect(() => config.providers.clear(), throwsUnsupportedError);
  });

  test('normalizes legacy option maps and always emits a canonical array', () {
    final canonical = T3ModelSelection.fromJson(modelSelection);
    expect(canonical.toJson(), modelSelection);
    final legacy = T3ModelSelection.fromJson({
      ...modelSelection,
      'options': {
        ' reasoningEffort ': ' high ',
        'fastMode': false,
        '': 'ignored',
        'unsupported': <String, Object?>{},
        'blank': '   ',
      },
    });
    expect(legacy.toJson(), {
      ...modelSelection,
      'options': [
        {'id': 'reasoningEffort', 'value': 'high'},
        {'id': 'fastMode', 'value': false},
      ],
    });
    expect(() => legacy.options.clear(), throwsUnsupportedError);
  });

  test('rejects malformed config, selection and known items', () {
    final schemaError = throwsA(isA<T3SchemaException>());
    expect(() => T3ServerConfig.fromJson({'environment': false}), schemaError);
    expect(
      () => T3ModelSelection.fromJson(
          {'provider': 'codex', 'model': 'gpt-6.2-sol'}),
      schemaError,
    );
    expect(
      () => T3ModelSelection.fromJson({
        ...modelSelection,
        'options': [
          {'id': 'reasoningEffort', 'value': 1},
        ],
      }),
      schemaError,
    );
    expect(
      () => T3ProviderOptionDescriptor.fromJson({
        'id': 'effort',
        'label': 'Effort',
        'type': 'select',
      }),
      schemaError,
    );

    final assistant = {
      ...turnItem('assistant_message'),
      'messageId': 'message-1',
      'text': 'Hello',
      'streaming': false,
    };
    for (final field in [
      'type',
      'id',
      'threadId',
      'ordinal',
      'messageId',
      'streaming'
    ]) {
      expect(
        () => T3TurnItem.fromJson({...assistant}..remove(field)),
        schemaError,
        reason: 'missing $field',
      );
      expect(
        () => T3TurnItem.fromJson({...assistant, field: []}),
        schemaError,
        reason: 'wrong type for $field',
      );
    }
  });

  test('decodes user input, command execution, subagent and future items', () {
    final question = T3TurnItem.fromJson({
      ...turnItem('user_input_request'),
      'requestId': 'question-request',
      'questions': [
        {
          'id': 'test-level',
          'header': 'Tests',
          'question': 'Which checks should run?',
          'options': [
            {'label': 'Quick', 'description': 'Runs unit tests'},
          ],
        },
      ],
    }) as T3UserInputRequestItem;
    expect(question.requestId, 'question-request');
    expect(question.questions.single['id'], 'test-level');
    expect(() => question.questions.single.clear(), throwsUnsupportedError);
    expect(
      () => (question.questions.single['options'] as List).clear(),
      throwsUnsupportedError,
    );

    final command = T3TurnItem.fromJson({
      ...turnItem('command_execution'),
      'input': 'dart format --output=none lib',
      'output': 'Formatted 7 files',
      'exitCode': 0,
    }) as T3CommandExecutionItem;
    expect(command.input, startsWith('dart format'));
    expect(command.exitCode, 0);

    final subagent = T3TurnItem.fromJson({
      ...turnItem('subagent'),
      'subagentId': 'agent-node-1',
      'origin': 'app_owned',
      'driver': 'codex',
      'providerInstanceId': 'codex',
      'childThreadId': 'child-thread-1',
      'prompt': 'Review the tests',
      'result': 'Review complete',
    }) as T3SubagentItem;
    expect(subagent.childThreadId, 'child-thread-1');
    expect(subagent.result, 'Review complete');

    final unknown = T3TurnItem.fromJson({
      ...turnItem('future_item'),
      'title': 'A future item',
    }) as T3UnknownTurnItem;
    expect(unknown.rawType, 'future_item');
    expect(unknown.title, 'A future item');
  });

  test('decodes tool calls and work notes shown in the work log', () {
    final tool = T3TurnItem.fromJson({
      ...turnItem('dynamic_tool'),
      'toolName': 'ssh-bridge.remote_run',
      'input': {'host': 'dev', 'command': 'ls'},
      'output': {'content': 'ok'},
    }) as T3DynamicToolItem;
    expect(tool.toolName, 'ssh-bridge.remote_run');
    expect((tool.input as Map)['host'], 'dev');
    expect(tool.outputOmitted, isFalse);
    expect(() => (tool.input as Map).clear(), throwsUnsupportedError);

    final bare =
        T3TurnItem.fromJson(turnItem('dynamic_tool')) as T3DynamicToolItem;
    expect(bare.toolName, isNull);
    expect(bare.input, isNull);
    expect(bare.output, isNull);

    final notes = {
      'checkpoint': {'files': []},
      'notification': {'summary': 'Command finished'},
      'compaction': {'summary': 'Compacted'},
      'handoff': {'summary': 'Handed off'},
    };
    for (final MapEntry(:key, :value) in notes.entries) {
      final note = T3TurnItem.fromJson({...turnItem(key), ...value});
      expect(note, isA<T3WorkNoteItem>(), reason: key);
      expect(note.type, key);
    }
    expect(
      (T3TurnItem.fromJson({...turnItem('notification'), 'summary': 'Done'})
              as T3WorkNoteItem)
          .summary,
      'Done',
    );
  });

  test('unsupported turn items use the public fallback subtype', () {
    String? fallbackType(T3TurnItem item) => switch (item) {
          T3UnknownTurnItem(:final rawType) => rawType,
          T3UserMessageItem() ||
          T3AssistantMessageItem() ||
          T3ReasoningItem() ||
          T3ProposedPlanItem() ||
          T3TodoListItem() ||
          T3CommandExecutionItem() ||
          T3FileChangeItem() ||
          T3FileSearchItem() ||
          T3WebSearchItem() ||
          T3ApprovalRequestItem() ||
          T3UserInputRequestItem() ||
          T3SubagentItem() ||
          T3DynamicToolItem() ||
          T3WorkNoteItem() ||
          T3ErrorItem() ||
          T3SystemNoticeItem() ||
          T3RunInterruptItem() =>
            null,
        };

    for (final type in [
      'fork',
      'thread_created',
      'secret_request',
      'link_request',
      'feedback_request',
    ]) {
      final item = T3TurnItem.fromJson({...turnItem(type), 'title': type});
      expect(fallbackType(item), type);
      expect(item.title, type);
    }
  });

  test('command builders encode the frozen payloads', () {
    final selection = T3ModelSelection.fromJson(modelSelection);
    final createdAt = DateTime.parse('2026-12-02T15:45:00+08:00');
    Map<String, Object?> envelope(String type, String id) => {
          'type': type,
          'commandId': id,
          'threadId': 'thread-1',
        };

    expect(
      T3Commands.createThread(
        commandId: 'create',
        threadId: 'thread-1',
        projectId: 'project-1',
        title: 'New thread',
        modelSelection: selection,
        runtimeMode: T3RuntimeMode.fullAccess,
        interactionMode: T3InteractionMode.defaultMode,
        createdAt: createdAt,
      ),
      {
        ...envelope('thread.create', 'create'),
        'createdBy': 'user',
        'creationSource': 'mobile',
        'projectId': 'project-1',
        'title': 'New thread',
        'modelSelection': modelSelection,
        'runtimeMode': 'full-access',
        'interactionMode': 'default',
        'branch': null,
        'worktreePath': null,
        'createdAt': timestamp,
      },
    );
    expect(
      T3Commands.dispatchMessage(
        commandId: 'send',
        threadId: 'thread-1',
        messageId: 'message-1',
        text: 'Hello',
        modelSelection: selection,
      ),
      {
        ...envelope('message.dispatch', 'send'),
        'createdBy': 'user',
        'creationSource': 'mobile',
        'messageId': 'message-1',
        'text': 'Hello',
        'attachments': [],
        'modelSelection': modelSelection,
        'dispatchMode': {'type': 'start_immediately'},
        'deliveryIntent': 'auto',
      },
    );
    expect(
      T3Commands.interruptRun(
          commandId: 'interrupt', threadId: 'thread-1', runId: 'run-1'),
      {...envelope('run.interrupt', 'interrupt'), 'runId': 'run-1'},
    );
    expect(
      T3Commands.respondToRuntimeRequest(
        commandId: 'approve',
        threadId: 'thread-1',
        requestId: 'request-1',
        decision: T3ApprovalDecision.acceptForSession,
      ),
      {
        ...envelope('runtime-request.respond', 'approve'),
        'requestId': 'request-1',
        'decision': 'acceptForSession',
      },
    );
    expect(
      T3Commands.respondToRuntimeRequest(
        commandId: 'answer',
        threadId: 'thread-1',
        requestId: 'request-2',
        feedback: 'Use unit tests',
        answers: {
          'test-level': ['Quick']
        },
      ),
      {
        ...envelope('runtime-request.respond', 'answer'),
        'requestId': 'request-2',
        'feedback': 'Use unit tests',
        'answers': {
          'test-level': ['Quick']
        },
      },
    );
    expect(
      T3Commands.dismissUserInput(
          commandId: 'dismiss', threadId: 'thread-1', requestId: 'request-2'),
      {
        ...envelope('thread.user-input.dismiss', 'dismiss'),
        'requestId': 'request-2'
      },
    );
    expect(
      T3Commands.setModelSelection(
          commandId: 'model', threadId: 'thread-1', modelSelection: selection),
      {
        ...envelope('thread.model-selection.set', 'model'),
        'modelSelection': modelSelection
      },
    );
    expect(
      T3Commands.setRuntimeMode(
          commandId: 'runtime',
          threadId: 'thread-1',
          runtimeMode: T3RuntimeMode.autoAcceptEdits),
      {
        ...envelope('thread.runtime-mode.set', 'runtime'),
        'runtimeMode': 'auto-accept-edits'
      },
    );
    expect(
      T3Commands.setInteractionMode(
          commandId: 'plan',
          threadId: 'thread-1',
          interactionMode: T3InteractionMode.plan),
      {
        ...envelope('thread.interaction-mode.set', 'plan'),
        'interactionMode': 'plan'
      },
    );
    expect(
      T3Commands.renameThread(
          commandId: 'rename', threadId: 'thread-1', title: 'Renamed'),
      {...envelope('thread.metadata.update', 'rename'), 'title': 'Renamed'},
    );
    expect(
      T3Commands.archiveThread(commandId: 'archive', threadId: 'thread-1'),
      envelope('thread.archive', 'archive'),
    );
    expect(
      T3Commands.unarchiveThread(commandId: 'unarchive', threadId: 'thread-1'),
      envelope('thread.unarchive', 'unarchive'),
    );
    expect(
      T3Commands.pinThread(commandId: 'pin', threadId: 'thread-1'),
      envelope('thread.pin', 'pin'),
    );
    expect(
      T3Commands.unpinThread(commandId: 'unpin', threadId: 'thread-1'),
      envelope('thread.unpin', 'unpin'),
    );
    expect(
      () => T3Commands.unpinThread(commandId: ' ', threadId: 'thread-1'),
      throwsArgumentError,
    );
  });
}
