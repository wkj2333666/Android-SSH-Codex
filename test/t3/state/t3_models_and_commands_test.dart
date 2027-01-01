import 'dart:convert';

import 'package:android_ssh_codex/src/t3/model/t3_commands.dart';
import 'package:android_ssh_codex/src/t3/model/t3_server_config.dart';
import 'package:android_ssh_codex/src/t3/model/t3_shell_models.dart';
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

const _secretRequest = {
  'label': 'Credential',
  'reason': 'Connect an account',
  'secretStatus': 'pending',
};
const _linkRequest = {'reason': 'Link an environment', 'linkStatus': 'pending'};
const _feedbackPreview = {
  'kind': 'bug',
  'subject': 'Send failed',
  'expected': 'Message arrives',
  'actual': 'Connection closed',
  'workaround': '',
};
const _feedbackRequest = {
  'preview': _feedbackPreview,
  'feedbackStatus': 'pending',
};
const _handoffRequest = {'handoffStatus': 'pending'};
const _fork = {
  'source': {'type': 'run'},
  'targetThreadId': 'thread-2',
};
const _threadCreated = {
  'targetThreadId': 'thread-2',
  'targetRunId': null,
  'targetProviderInstanceId': 'codex',
  'targetModel': 'gpt-6.2-sol',
};
const _shellThread = <String, Object?>{
  'id': 'thread-1',
  'projectId': 'project-1',
  'title': 'Thread',
  'providerInstanceId': 'codex',
  'modelSelection': modelSelection,
  'runtimeMode': 'approval-required',
  'interactionMode': 'default',
  'branch': null,
  'worktreePath': null,
  'createdAt': timestamp,
  'updatedAt': timestamp,
  'archivedAt': null,
  'settledAt': null,
  'status': 'idle',
  'pendingRuntimeRequest': null,
  'latestVisibleMessage': null,
};

void main() {
  test('decodes delegated task lineage in shell and projection threads', () {
    const id = 'thread:delegated-task:command%3Amcp%3A'
        '077bf7af-c89a-40d3-9bea-1bc2e2106563%3Adelegate-task%3A'
        't3-android-w14-models-rpc-v1';
    final thread = <String, Object?>{
      ..._shellThread,
      'id': id,
      'title': 'W14 models and RPC',
      'branch': 't3/android-w14-models-rpc',
      'status': 'running',
    };
    const lineage = {
      'parentThreadId': 'thread-parent',
      'rootThreadId': 'thread-root',
      'relationshipToParent': 'subagent',
      'sideChat': false,
      'workflowStep': false,
    };
    final delegatedThread = {...thread, 'lineage': lineage};
    for (final shell in [
      T3ThreadShell.fromJson(delegatedThread),
      T3ThreadShell.fromProjectionJson(delegatedThread),
    ]) {
      expect(shell.id, id);
      expect(shell.parentThreadId, 'thread-parent');
      expect(shell.rootThreadId, 'thread-root');
      expect(shell.relationshipToParent, 'subagent');
      expect(shell.isSubagent, isTrue);
      expect(shell.isListed, isFalse);
    }

    for (final shell in [
      T3ThreadShell.fromJson(thread),
      T3ThreadShell.fromJson({...thread, 'lineage': null}),
    ]) {
      expect(shell.parentThreadId, isNull);
      expect(shell.rootThreadId, isNull);
      expect(shell.relationshipToParent, isNull);
      expect(shell.isSubagent, isFalse);
      expect(shell.isListed, isTrue);
    }

    expect(
      () => T3ThreadShell.fromJson({
        ...thread,
        'lineage': {...lineage, 'rootThreadId': 1},
      }),
      throwsA(
        isA<T3SchemaException>().having(
          (error) => error.path,
          'path',
          'ThreadShell.lineage.rootThreadId',
        ),
      ),
    );
  });

  group('ThreadShell status', () {
    const earlier = '2026-12-02T07:00:00.000Z';
    const later = '2026-12-02T08:00:00.000Z';
    final completed = {
      ..._shellThread,
      'status': 'completed',
      'latestRunCompletedAt': timestamp,
      'lastVisitedAt': earlier,
    };
    const message = {
      'id': 'message-1',
      'role': 'assistant',
      'text': 'New reply',
      'updatedAt': timestamp,
    };

    test('decodes the pending runtime request ID when present', () {
      final thread = T3ThreadShell.fromJson({
        ..._shellThread,
        'pendingRuntimeRequest': {
          'id': 'request-1',
          'kind': 'approval',
          'createdAt': timestamp,
        },
      });
      expect(thread.pendingRequestId, 'request-1');
      expect(T3ThreadShell.fromJson(_shellThread).pendingRequestId, isNull);
      expect(
        T3ThreadShell.fromProjectionJson(_shellThread).pendingRequestId,
        isNull,
      );
    });

    test('uses run completion and visit times without a visible message', () {
      final thread = T3ThreadShell.fromJson(completed);
      expect(thread.latestRunStatus, T3RunStatus.completed);
      expect(thread.latestRunCompletedAt, DateTime.parse(timestamp));
      expect(thread.lastVisitedAt, DateTime.parse(earlier));
      expect(thread.unread, isTrue);
      expect(thread.hasUnreadFailure, isFalse);
      for (final visitedAt in [null, timestamp, later]) {
        final visited = T3ThreadShell.fromJson({
          ...completed,
          'lastVisitedAt': visitedAt,
        });
        expect(visited.unread, isFalse, reason: 'lastVisitedAt: $visitedAt');
      }

      final projection = T3ThreadShell.fromProjectionJson(completed);
      expect(projection.latestRunStatus, isNull);
      expect(projection.unread, isFalse);
      expect(projection.displayStatus, T3ThreadDisplayStatus.idle);
    });

    test('excludes interrupted, cancelled, and quiet completions', () {
      for (final (status, quiet) in [
        ('interrupted', false),
        ('cancelled', false),
        ('completed', true),
      ]) {
        final thread = T3ThreadShell.fromJson({
          ...completed,
          'status': status,
          'latestRunQuiet': quiet,
          'latestVisibleMessage': message,
        });
        expect(thread.latestRunQuiet, quiet);
        expect(thread.unread, isFalse, reason: '$status, quiet: $quiet');
      }
    });

    test(
      'uses the legacy assistant message when completion time is absent',
      () {
        for (final (role, visitedAt, unread) in [
          ('assistant', null, true),
          ('assistant', earlier, true),
          ('assistant', timestamp, false),
          ('user', earlier, false),
        ]) {
          final thread = T3ThreadShell.fromJson({
            ..._shellThread,
            'latestVisibleMessage': {...message, 'role': role},
            'lastVisitedAt': visitedAt,
          });
          expect(thread.latestRunStatus, isNull);
          expect(thread.unread, unread, reason: '$role, visited: $visitedAt');
        }
      },
    );

    test(
      'uses the most recent run phase available to detect unread failure',
      () {
        final failed = {..._shellThread, 'status': 'failed'};
        for (final (times, unreadFailure) in <(Map<String, Object?>, bool)>[
          ({'latestRunCompletedAt': timestamp}, true),
          ({'latestRunCompletedAt': timestamp, 'lastVisitedAt': earlier}, true),
          (
            {'latestRunCompletedAt': timestamp, 'lastVisitedAt': timestamp},
            false,
          ),
          ({'latestRunCompletedAt': timestamp, 'lastVisitedAt': later}, false),
          (
            {
              'latestRunStartedAt': timestamp,
              'latestRunRequestedAt': earlier,
              'lastVisitedAt': earlier,
            },
            true,
          ),
          (
            {
              'latestRunStartedAt': timestamp,
              'latestRunRequestedAt': earlier,
              'lastVisitedAt': timestamp,
            },
            false,
          ),
          ({'latestRunRequestedAt': timestamp, 'lastVisitedAt': earlier}, true),
          ({'lastVisitedAt': timestamp}, true),
        ]) {
          final thread = T3ThreadShell.fromJson({...failed, ...times});
          expect(thread.hasUnreadFailure, unreadFailure, reason: '$times');
        }
      },
    );

    test(
      'prioritizes pending requests, activity, failure, then completion',
      () {
        final failed = {...completed, 'status': 'failed'};
        const pending = {'id': 'request-1', 'createdAt': timestamp};
        for (final (expected, changes)
            in <(T3ThreadDisplayStatus, Map<String, Object?>)>[
          (
            T3ThreadDisplayStatus.approval,
            {
              'pendingRuntimeRequest': {...pending, 'kind': 'approval'},
              'activityRunStatus': 'waiting',
            },
          ),
          (
            T3ThreadDisplayStatus.input,
            {
              'pendingRuntimeRequest': {...pending, 'kind': 'user_input'},
              'activityRunStatus': 'running',
            },
          ),
          (T3ThreadDisplayStatus.waiting, {'activityRunStatus': 'waiting'}),
          (
            T3ThreadDisplayStatus.waiting,
            {'activityRunStatus': 'running', 'blockedOnThreadWait': true},
          ),
          (
            T3ThreadDisplayStatus.preparing,
            {'activityRunStatus': 'preparing', 'blockedOnThreadWait': true},
          ),
          (T3ThreadDisplayStatus.working, {'activityRunStatus': 'running'}),
          (
            T3ThreadDisplayStatus.limited,
            {'lastErrorClass': 'usage_limit'},
          ),
          (T3ThreadDisplayStatus.failed, {}),
          (T3ThreadDisplayStatus.done, {'status': 'completed'}),
          (T3ThreadDisplayStatus.idle, {'lastVisitedAt': timestamp}),
        ]) {
          expect(
            T3ThreadShell.fromJson({...failed, ...changes}).displayStatus,
            expected,
            reason: '$changes',
          );
        }
        expect(
          T3ThreadShell.fromJson(_shellThread).displayStatus,
          T3ThreadDisplayStatus.idle,
        );
      },
    );
  });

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

    final subagentPayload = {
      ...turnItem('subagent'),
      'subagentId': 'agent-node-1',
      'origin': 'app_owned',
      'driver': 'codex',
      'providerInstanceId': 'codex',
      'childThreadId': 'child-thread-1',
      'prompt': 'Review the tests',
      'result': 'Review complete',
    };
    final subagent = T3TurnItem.fromJson(subagentPayload) as T3SubagentItem;
    expect(subagent.childThreadId, 'child-thread-1');
    expect(subagent.result, 'Review complete');
    expect(subagent.promptOmitted, isFalse);
    expect(subagent.resultOmitted, isFalse);

    final omittedPrompt = T3TurnItem.fromJson({
      ...subagentPayload,
      'prompt': '',
      'promptOmitted': true,
      'resultOmitted': null,
    }) as T3SubagentItem;
    expect(omittedPrompt.promptOmitted, isTrue);
    expect(omittedPrompt.resultOmitted, isFalse);

    final omittedResult = T3TurnItem.fromJson({
      ...subagentPayload,
      'promptOmitted': null,
      'result': null,
      'resultOmitted': true,
    }) as T3SubagentItem;
    expect(omittedResult.promptOmitted, isFalse);
    expect(omittedResult.resultOmitted, isTrue);

    final unknown = T3TurnItem.fromJson({
      ...turnItem('future_item'),
      'title': 'A future item',
    }) as T3UnknownTurnItem;
    expect(unknown.rawType, 'future_item');
    expect(unknown.title, 'A future item');
  });

  test('decodes omitted content, delivery and immutable sender attribution',
      () {
    final user = T3TurnItem.fromJson({
      ...turnItem('user_message'),
      'messageId': 'message',
      'inputIntent': 'turn_start',
      'attachments': [],
      'text': '',
      'textOmitted': true,
      'senderThreadId': 'sender',
      'linkedSender': {'title': 'Review'},
      'scheduledTaskId': 'task',
    }) as T3UserMessageItem;
    expect(user.textOmitted, isTrue);
    expect(user.senderThreadId, 'sender');
    expect(user.linkedSender?['title'], 'Review');
    expect(() => user.linkedSender!.clear(), throwsUnsupportedError);
    expect(user.scheduledTaskId, 'task');

    const omitted = {'text': '', 'streaming': false, 'textOmitted': true};
    final assistant = T3TurnItem.fromJson({
      ...turnItem('assistant_message'),
      ...omitted,
      'messageId': 'reply',
      'delivery': 'message',
    }) as T3AssistantMessageItem;
    expect(assistant.textOmitted, isTrue);
    expect(assistant.delivery, 'message');
    final reasoning = T3TurnItem.fromJson({
      ...turnItem('reasoning'),
      ...omitted,
    }) as T3ReasoningItem;
    expect(reasoning.textOmitted, isTrue);
    final command = T3TurnItem.fromJson({
      ...turnItem('command_execution'),
      'input': 'ls',
      'outputOmitted': true,
    }) as T3CommandExecutionItem;
    expect(command.outputOmitted, isTrue);
    final tool = T3TurnItem.fromJson({
      ...turnItem('dynamic_tool'),
      'viewedImagePath': 'plot.png',
      'outputExpired': true,
    }) as T3DynamicToolItem;
    expect(tool.viewedImagePath, 'plot.png');
    expect(tool.outputExpired, isTrue);
  });

  test('validates and freezes recorded question answers', () {
    T3UserInputRequestItem decode(Object? answer) => T3TurnItem.fromJson({
          ...turnItem('user_input_request'),
          'requestId': 'request',
          'questions': [],
          'questionAnswer': answer,
        }) as T3UserInputRequestItem;
    const recorded = {
      'requestId': 'request',
      'answers': {
        'mode': ['quick']
      },
      'questionTextById': {'mode': 'Mode?'},
    };
    expect(decode(null).questionAnswer, isNull);
    final answer = decode(recorded).questionAnswer!;
    expect(answer, recorded);
    expect(() => (answer['answers'] as Map).clear(), throwsUnsupportedError);
    for (final invalid in [
      {...recorded, 'requestId': ' '},
      {...recorded, 'answers': []},
      {'requestId': 'request'},
    ]) {
      expect(() => decode(invalid), throwsA(isA<T3SchemaException>()));
    }
  });

  group('promoted tool outputs', () {
    T3DynamicToolItem tool(String name, Object? output,
            {String status = 'completed'}) =>
        T3TurnItem.fromJson({
          ...turnItem('dynamic_tool'),
          'toolName': name,
          'output': output,
          'status': status,
        }) as T3DynamicToolItem;

    const sent = {'sentMessage': ' **Ready** '};
    final encoded = jsonEncode(sent);

    test('recognizes built-in names and unwraps MCP and command output', () {
      for (final name in [
        'send_to_user',
        'mcp__t3-code__send_to_user',
        't3-code.send_to_user',
        't3-code-direct.send_to_user',
        'mcp__t3_code_direct__send_to_user',
        't3_code:send_to_user',
        't3code/send_to_user',
        't3-code · send_to_user',
        'mcp-t3 code_send_to_user',
        't3-code-server_1_send_to_user',
        'send_to_user complete',
        '  send_to_user COMPLETED  ',
        'execute',
      ]) {
        expect(tool(name, sent).sentMessage, sent['sentMessage'], reason: name);
      }
      for (final output in [
        {
          'structuredContent': sent,
          'content': {'isError': true}
        },
        {
          'content': [
            {'text': '{invalid'},
            {'type': 'text', 'text': encoded},
            {
              'text': {'sentMessage': 'later'}
            },
          ]
        },
        [
          {
            'text': {'text': encoded}
          }
        ],
        [
          {'text': sent}
        ],
        encoded,
        jsonEncode(encoded),
        {'output': 'log\nCommand output:\n$encoded'},
      ]) {
        expect(tool('execute', output).sentMessage, sent['sentMessage'],
            reason: '$output');
      }
    });

    test('rejects unrelated tools, incomplete calls and errors at any level',
        () {
      for (final name in [
        'other.send_to_user',
        'mcp__other__send_to_user',
        'html_render',
        'execute complete'
      ]) {
        expect(tool(name, sent).isPromotedTimelineItem, isFalse, reason: name);
      }
      for (final status in ['running', 'failed', 'cancelled']) {
        expect(tool('send_to_user', sent, status: status).sentMessage, isNull);
      }
      for (final output in [
        {'isError': true, 'structuredContent': sent},
        {
          'structuredContent': {...sent, 'is_error': true}
        },
        {'_tag': 'OrchestratorMcpFailure', ...sent},
        [
          {'text': encoded},
          {
            'text': {'error': 'failed'}
          }
        ],
        {'sentMessage': '  '},
        {'sentMessage': 123},
        {'sentMessage': 'x' * 4001},
        {'output': encoded},
        '{broken',
      ]) {
        expect(tool('send_to_user', output).sentMessage, isNull);
      }
      expect(tool('execute', {'sentMessage': 'x' * 4000}).sentMessage,
          hasLength(4000));
    });

    test('bounds recursion, list length, total nodes and UTF-8 bytes', () {
      bool promotes(Object output) =>
          tool('execute', output).isPromotedTimelineItem;
      Object nested(int depth) =>
          depth == 0 ? sent : {'structuredContent': nested(depth - 1)};
      expect(promotes(nested(4)), isTrue);
      expect(promotes(nested(5)), isFalse);

      List<Object> parts(int count) => List.filled(count, {'text': sent});
      expect(promotes(parts(32)), isTrue);
      expect(promotes(parts(33)), isFalse);
      // One root, four nested lists, then 123 or 124 text nodes.
      for (final extra in [27, 28]) {
        expect(
            promotes([
              for (final size in [32, 32, 32, extra]) {'text': parts(size)},
            ]),
            extra == 27);
      }
      final padding = ' ' * (16384 - utf8.encode(encoded).length);
      expect(promotes('$padding$encoded'), isTrue);
      expect(promotes(' $padding$encoded'), isFalse);
      expect(
          promotes([
            {'text': '界' * 5500},
            {'text': encoded}
          ]),
          isFalse);
      expect(
          promotes([
            {'text': 'x' * 8192},
            {'text': 'y' * 8192},
            {'text': encoded}
          ]),
          isFalse);
    });

    test('validates rendered HTML, widget IDs and completed status', () {
      const html = {
        'attachmentId': 'preview',
        'title': '  Report ',
        'height': 420.5
      };
      const output = {'htmlRender': html};
      final preview = tool('t3-code.html_render', output).htmlRender!;
      expect(preview.attachmentId, 'preview');
      expect(preview.title, 'Report');
      expect(preview.height, 420.5);
      expect(
          tool('execute', {
            'htmlRender': {...html, 'title': ' '}
          }).htmlRender?.title,
          'HTML');
      expect(tool('html_render', output, status: 'running').htmlRender, isNull);
      for (final invalid in [
        {'attachmentId': ''},
        {'attachmentId': 'x' * 257},
        {'height': double.infinity},
        {'height': '420'},
        {'title': 'x' * 201},
        {'title': false},
      ]) {
        expect(
            tool('html_render', {
              'htmlRender': {...html, ...invalid}
            }).htmlRender,
            isNull);
      }
      const widget = {
        'widget': {'id': 'weather'}
      };
      expect(tool('t3_widget_set', widget).homeWidgetId, 'weather');
      expect(tool('execute', {'homeWidgetId': 'clock'}).homeWidgetId, 'clock');
      expect(tool('execute', {'homeWidgetId': ' '}).homeWidgetId, isNull);
      expect(
          tool('t3_widget_set', widget, status: 'failed').homeWidgetId, isNull);
      expect(
          tool('execute', {...widget, 'isError': true}).homeWidgetId, isNull);
    });

    test('MCP apps must match the exact server, tool and UI resource', () {
      const app = {
        'attachmentId': 'map',
        'server': 'geo',
        'tool': 'plot',
        'resourceUri': 'ui://map'
      };
      const output = {'t3McpApp': app};
      for (final name in ['geo.plot', 'mcp__geo__plot']) {
        final payload = tool(name, {'structuredContent': output}).mcpApp!;
        expect(payload.attachmentId, 'map');
        expect(payload.server, 'geo');
        expect(payload.tool, 'plot');
        expect(payload.resourceUri, 'ui://map');
      }
      for (final name in [
        'geo.other',
        'mcp__other__plot',
        'execute',
        'geo.plot completed'
      ]) {
        expect(tool(name, output).mcpApp, isNull);
      }
      for (final invalid in [
        {'attachmentId': ' '},
        {'attachmentId': 'x' * 257},
        {'resourceUri': 'https://example.com'},
        {'resourceUri': 'ui://${'x' * 4092}'},
      ]) {
        expect(
            tool('geo.plot', {
              't3McpApp': {...app, ...invalid}
            }).mcpApp,
            isNull);
      }
      expect(tool('geo.plot', {...output, 'error': 'failed'}).mcpApp, isNull);
    });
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

  test('public turn item subtypes can be matched exhaustively', () {
    Type subtype(T3TurnItem item) => switch (item) {
          T3UserMessageItem() => T3UserMessageItem,
          T3AssistantMessageItem() => T3AssistantMessageItem,
          T3ReasoningItem() => T3ReasoningItem,
          T3ProposedPlanItem() => T3ProposedPlanItem,
          T3TodoListItem() => T3TodoListItem,
          T3CommandExecutionItem() => T3CommandExecutionItem,
          T3FileChangeItem() => T3FileChangeItem,
          T3FileSearchItem() => T3FileSearchItem,
          T3WebSearchItem() => T3WebSearchItem,
          T3ApprovalRequestItem() => T3ApprovalRequestItem,
          T3UserInputRequestItem() => T3UserInputRequestItem,
          T3SecretRequestItem() => T3SecretRequestItem,
          T3LinkRequestItem() => T3LinkRequestItem,
          T3FeedbackRequestItem() => T3FeedbackRequestItem,
          T3HandoffRequestItem() => T3HandoffRequestItem,
          T3ForkItem() => T3ForkItem,
          T3ThreadCreatedItem() => T3ThreadCreatedItem,
          T3SubagentItem() => T3SubagentItem,
          T3DynamicToolItem() => T3DynamicToolItem,
          T3WorkNoteItem() => T3WorkNoteItem,
          T3ErrorItem() => T3ErrorItem,
          T3SystemNoticeItem() => T3SystemNoticeItem,
          T3RunInterruptItem() => T3RunInterruptItem,
          T3UnknownTurnItem() => T3UnknownTurnItem,
        };

    const cases = <(String, Type, Map<String, Object?>)>[
      (
        'user_message',
        T3UserMessageItem,
        {
          'messageId': 'message-1',
          'text': 'Hi',
          'inputIntent': 'turn_start',
          'attachments': [],
        },
      ),
      (
        'assistant_message',
        T3AssistantMessageItem,
        {'messageId': 'message-2', 'text': 'Hello', 'streaming': false},
      ),
      ('reasoning', T3ReasoningItem, {'text': '', 'streaming': false}),
      (
        'proposed_plan',
        T3ProposedPlanItem,
        {'planId': 'plan-1', 'markdown': '', 'streaming': false},
      ),
      ('todo_list', T3TodoListItem, {'planId': 'plan-1', 'steps': []}),
      ('command_execution', T3CommandExecutionItem, {'input': ''}),
      ('file_change', T3FileChangeItem, {'fileName': 'notes.txt'}),
      ('file_search', T3FileSearchItem, {}),
      ('web_search', T3WebSearchItem, {}),
      (
        'approval_request',
        T3ApprovalRequestItem,
        {'requestId': 'approval-1', 'requestKind': 'command'},
      ),
      (
        'user_input_request',
        T3UserInputRequestItem,
        {'requestId': 'question-1', 'questions': []},
      ),
      ('secret_request', T3SecretRequestItem, _secretRequest),
      ('link_request', T3LinkRequestItem, _linkRequest),
      ('feedback_request', T3FeedbackRequestItem, _feedbackRequest),
      ('handoff_request', T3HandoffRequestItem, _handoffRequest),
      ('fork', T3ForkItem, _fork),
      ('thread_created', T3ThreadCreatedItem, _threadCreated),
      (
        'subagent',
        T3SubagentItem,
        {
          'subagentId': 'subagent-1',
          'origin': 'app_owned',
          'driver': 'codex',
          'providerInstanceId': 'codex',
          'childThreadId': null,
          'prompt': '',
          'result': null,
        },
      ),
      ('dynamic_tool', T3DynamicToolItem, {}),
      ('checkpoint', T3WorkNoteItem, {}),
      (
        'error',
        T3ErrorItem,
        {
          'failure': {
            'class': 'unknown',
            'message': '',
            'code': null,
            'retryable': null,
          },
        },
      ),
      ('system_notice', T3SystemNoticeItem, {'message': ''}),
      ('run_interrupt_result', T3RunInterruptItem, {'message': ''}),
      ('future_item', T3UnknownTurnItem, {}),
    ];
    for (final (type, expected, fields) in cases) {
      final item = T3TurnItem.fromJson({...turnItem(type), ...fields});
      expect(subtype(item), expected, reason: type);
      if (item case T3UnknownTurnItem(:final rawType)) {
        expect(rawType, 'future_item');
      }
    }
  });

  test('secret requests support file delivery and immutable named fields', () {
    final raw = {...turnItem('secret_request'), ..._secretRequest};
    final item = T3TurnItem.fromJson({
      ...raw,
      'url': 'https://example.test/secret',
      'placeholder': 'Paste a value',
      'delivery': 'file',
      'fields': [
        {'name': 'token', 'label': 'Token'},
        {
          'name': 'account',
          'label': 'Account',
          'placeholder': 'Account name',
          'secret': false,
          'optional': true,
        },
      ],
      'secretStatus': 'saved',
    }) as T3SecretRequestItem;
    expect(item.label, 'Credential');
    expect(item.reason, 'Connect an account');
    expect(item.url, 'https://example.test/secret');
    expect(item.placeholder, 'Paste a value');
    expect(item.delivery, 'file');
    expect(item.secretStatus, 'saved');
    final [token, account] = item.fields;
    expect(
      (
        token.name,
        token.label,
        token.placeholder,
        token.secret,
        token.optional,
      ),
      ('token', 'Token', null, true, false),
    );
    expect(
      (
        account.name,
        account.label,
        account.placeholder,
        account.secret,
        account.optional,
      ),
      ('account', 'Account', 'Account name', false, true),
    );
    expect(() => item.fields.clear(), throwsUnsupportedError);

    for (final request in [
      raw,
      {...raw, 'fields': null, 'delivery': null},
    ]) {
      final single = T3TurnItem.fromJson(request) as T3SecretRequestItem;
      expect(single.fields, isEmpty);
      expect(single.delivery, isNull);
      expect(() => single.fields.add(token), throwsUnsupportedError);
    }
  });

  test('decodes link, handoff, and feedback request details', () {
    final link = T3TurnItem.fromJson({
      ...turnItem('link_request'),
      ..._linkRequest,
      'url': 'https://example.test/link',
      'environmentId': 'dev',
      'label': 'Dev',
      'hint': 'Choose a machine',
      'requestedAccess': 'read',
      'linkStatus': 'linked',
      'linkedEnvironmentId': 'dev-1',
      'linkedLabel': 'Dev 1',
      'failure': null,
    }) as T3LinkRequestItem;
    expect(link.reason, 'Link an environment');
    expect(link.url, 'https://example.test/link');
    expect(link.environmentId, 'dev');
    expect(link.label, 'Dev');
    expect(link.hint, 'Choose a machine');
    expect(link.requestedAccess, 'read');
    expect(link.linkStatus, 'linked');
    expect(link.linkedEnvironmentId, 'dev-1');
    expect(link.linkedLabel, 'Dev 1');
    expect(link.failure, isNull);

    final handoff = T3TurnItem.fromJson({
      ...turnItem('handoff_request'),
      ..._handoffRequest,
      'environmentId': 'dev',
      'label': 'Dev',
      'projectId': 'project-1',
      'continuationPrompt': 'Run the tests',
      'handoffStatus': 'accepted',
      'acceptedEnvironmentId': 'dev-1',
      'acceptedLabel': 'Dev 1',
      'failure': null,
    }) as T3HandoffRequestItem;
    expect(handoff.environmentId, 'dev');
    expect(handoff.label, 'Dev');
    expect(handoff.projectId, 'project-1');
    expect(handoff.continuationPrompt, 'Run the tests');
    expect(handoff.handoffStatus, 'accepted');
    expect(handoff.acceptedEnvironmentId, 'dev-1');
    expect(handoff.acceptedLabel, 'Dev 1');
    expect(handoff.failure, isNull);

    final preview = {
      ..._feedbackPreview,
      'extra': ['frozen'],
    };
    final raw = {
      ...turnItem('feedback_request'),
      ..._feedbackRequest,
      'preview': preview,
    };
    final feedback = T3TurnItem.fromJson({
      ...raw,
      'feedbackStatus': 'sent',
      'conversationTrace': {},
    }) as T3FeedbackRequestItem;
    expect(feedback.feedbackStatus, 'sent');
    expect(feedback.preview, preview);
    expect(feedback.hasConversationTrace, isTrue);
    expect(() => feedback.preview.clear(), throwsUnsupportedError);
    expect(
      () => (feedback.preview['extra'] as List).clear(),
      throwsUnsupportedError,
    );
    preview['subject'] = 'Changed';
    expect(feedback.preview['subject'], _feedbackPreview['subject']);
    for (final request in [
      raw,
      {...raw, 'conversationTrace': null},
    ]) {
      expect(
        (T3TurnItem.fromJson(request) as T3FeedbackRequestItem)
            .hasConversationTrace,
        isFalse,
      );
    }
  });

  test('decodes fork source types and created thread targets', () {
    for (final source in ['run', 'node', 'provider_thread']) {
      final fork = T3TurnItem.fromJson({
        ...turnItem('fork'),
        ..._fork,
        'source': {'type': source},
      }) as T3ForkItem;
      expect(fork.sourceType, source);
      expect(fork.targetThreadId, 'thread-2');
    }

    for (final runId in [null, 'run-2']) {
      final created = T3TurnItem.fromJson({
        ...turnItem('thread_created'),
        ..._threadCreated,
        'targetRunId': runId,
      }) as T3ThreadCreatedItem;
      expect(created.targetThreadId, 'thread-2');
      expect(created.targetRunId, runId);
      expect(created.targetProviderInstanceId, 'codex');
      expect(created.targetModel, 'gpt-6.2-sol');
    }
  });

  test('rejects invalid request and thread turn-item fields', () {
    const cases = <(String, Map<String, Object?>, Map<String, Object?>)>[
      (
        'secret_request',
        _secretRequest,
        {
          'label': ' ',
          'reason': null,
          'url': 1,
          'placeholder': false,
          'delivery': 'text',
          'fields': {},
          'secretStatus': 'linked',
        },
      ),
      (
        'link_request',
        _linkRequest,
        {
          'url': 1,
          'reason': false,
          'environmentId': 1,
          'label': [],
          'hint': {},
          'requestedAccess': true,
          'linkStatus': 'saved',
          'linkedEnvironmentId': false,
          'linkedLabel': 1,
          'failure': {},
        },
      ),
      (
        'feedback_request',
        _feedbackRequest,
        {'preview': [], 'feedbackStatus': 'linked'},
      ),
      (
        'handoff_request',
        _handoffRequest,
        {
          'environmentId': 1,
          'label': false,
          'projectId': [],
          'continuationPrompt': {},
          'handoffStatus': 'sent',
          'acceptedEnvironmentId': 1,
          'acceptedLabel': false,
          'failure': {},
        },
      ),
      (
        'fork',
        _fork,
        {
          'source': {'type': 'latest_stable'},
          'targetThreadId': '',
        },
      ),
      (
        'thread_created',
        _threadCreated,
        {
          'targetThreadId': '',
          'targetRunId': 42,
          'targetProviderInstanceId': ' ',
          'targetModel': null,
        },
      ),
    ];
    for (final (type, valid, invalid) in cases) {
      final raw = {...turnItem(type), ...valid};
      for (final MapEntry(:key, :value) in invalid.entries) {
        expect(
          () => T3TurnItem.fromJson({...raw, key: value}),
          throwsA(isA<T3SchemaException>()),
          reason: '$type.$key',
        );
      }
    }

    final secret = {...turnItem('secret_request'), ..._secretRequest};
    const field = {'name': 'token', 'label': 'Token'};
    const invalidField = {
      'name': ' ',
      'label': null,
      'placeholder': 123,
      'secret': 'true',
      'optional': 0,
    };
    for (final MapEntry(:key, :value) in invalidField.entries) {
      expect(
        () => T3TurnItem.fromJson({
          ...secret,
          'fields': [
            {...field, key: value},
          ],
        }),
        throwsA(
          isA<T3SchemaException>().having(
            (error) => error.path,
            'path',
            'TurnItem.fields[0].$key',
          ),
        ),
      );
    }

    final feedback = {...turnItem('feedback_request'), ..._feedbackRequest};
    for (final key in _feedbackPreview.keys) {
      expect(
        () => T3TurnItem.fromJson({
          ...feedback,
          'preview': {..._feedbackPreview, key: key == 'kind' ? 'invalid' : 42},
        }),
        throwsA(
          isA<T3SchemaException>().having(
            (error) => error.path,
            'path',
            'TurnItem.preview.$key',
          ),
        ),
      );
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

  test('decodes ranged diffs with immutable repository details', () {
    const repository = {
      'name': 'workspace',
      'repositoryPath': '/workspace',
      'relativePath': '',
      'diff': '+hello',
    };
    const raw = {
      'threadId': 'thread-1',
      'fromTurnCount': 1,
      'toTurnCount': 3,
      'diff': '+hello',
    };
    final diff = T3ThreadDiff.fromJson({
      ...raw,
      'repositories': [repository],
    });
    expect(
      (diff.threadId, diff.fromTurnCount, diff.toTurnCount, diff.diff),
      ('thread-1', 1, 3, '+hello'),
    );
    final repo = diff.repositories.single;
    expect(
      (repo.name, repo.repositoryPath, repo.relativePath, repo.diff),
      ('workspace', '/workspace', '', '+hello'),
    );
    expect(() => diff.repositories.clear(), throwsUnsupportedError);
    expect(T3ThreadDiff.fromJson(raw).repositories, isEmpty);
    expect(
      T3ThreadDiff.fromJson({...raw, 'repositories': null}).repositories,
      isEmpty,
    );
    expect(T3ThreadDiff.fromJson({...raw, 'toTurnCount': 1}).toTurnCount, 1);

    final schemaError = throwsA(isA<T3SchemaException>());
    for (final invalid in [
      {'threadId': ' '},
      {'fromTurnCount': -1},
      {'toTurnCount': -1},
      {'toTurnCount': 0},
      {'toTurnCount': 3.0},
      {'diff': null},
      {'repositories': {}},
      {
        'repositories': [42],
      },
    ]) {
      expect(() => T3ThreadDiff.fromJson({...raw, ...invalid}), schemaError);
    }
    for (final invalid in [
      {'name': ''},
      {'repositoryPath': ''},
      {'relativePath': null},
      {'diff': 42},
    ]) {
      expect(
        () => T3ThreadDiff.fromJson({
          ...raw,
          'repositories': [
            {...repository, ...invalid},
          ],
        }),
        schemaError,
      );
    }
  });

  test('decodes command output frames and prompt suggestions strictly', () {
    const output = {
      'kind': 'append',
      'text': 'part',
      'truncated': true,
      'running': false,
    };
    final frame = T3CommandOutputFrame.fromJson(output);
    expect(
      (frame.kind, frame.text, frame.truncated, frame.running),
      ('append', 'part', true, false),
    );
    expect(
      T3CommandOutputFrame.fromJson({...output, 'kind': 'replace'}).kind,
      'replace',
    );
    final schemaError = throwsA(isA<T3SchemaException>());
    for (final invalid in [
      {'kind': 'clear'},
      {'text': 1},
      {'truncated': null},
      {'running': 'false'},
    ]) {
      expect(
        () => T3CommandOutputFrame.fromJson({...output, ...invalid}),
        schemaError,
      );
    }

    const prompt = {'runId': 'run-1', 'text': 'Continue reviewing'};
    final suggestion = T3PromptSuggestion.fromJson(prompt);
    expect(
      (suggestion.runId, suggestion.text),
      ('run-1', 'Continue reviewing'),
    );
    expect(
      () => T3PromptSuggestion.fromJson({...prompt, 'runId': ''}),
      schemaError,
    );
    expect(
      () => T3PromptSuggestion.fromJson({...prompt, 'text': null}),
      schemaError,
    );
  });

  test('dispatch supports explicit steering, queuing, and a source plan', () {
    final selection = T3ModelSelection.fromJson(modelSelection);
    Map<String, Object?> dispatch(
      T3SendMode mode, {
      String? runId,
      String? planThreadId,
      String? planId,
    }) =>
        T3Commands.dispatchMessage(
          commandId: 'send',
          threadId: 'thread-1',
          messageId: 'message-1',
          text: 'Implement the plan',
          modelSelection: selection,
          sendMode: mode,
          targetRunId: runId,
          sourcePlanThreadId: planThreadId,
          sourcePlanId: planId,
        );

    final steer = dispatch(T3SendMode.steer, runId: 'run-1');
    final queue = dispatch(
      T3SendMode.queue,
      planThreadId: 'thread-2',
      planId: 'plan-1',
    );
    final auto = dispatch(T3SendMode.auto);
    expect(steer, {
      ...auto,
      'dispatchMode': {'type': 'steer_active', 'targetRunId': 'run-1'},
      'deliveryIntent': 'steer',
    });
    expect(queue, {
      ...auto,
      'dispatchMode': {'type': 'queue_after_active'},
      'explicitQueue': true,
      'sourcePlanRef': {'threadId': 'thread-2', 'planId': 'plan-1'},
    });
    for (final invalid in [null, '', ' ']) {
      expect(
        () => dispatch(T3SendMode.steer, runId: invalid),
        throwsArgumentError,
      );
      expect(
        () =>
            dispatch(T3SendMode.auto, planThreadId: invalid, planId: 'plan-1'),
        throwsArgumentError,
      );
      expect(
        () => dispatch(
          T3SendMode.auto,
          planThreadId: 'thread-2',
          planId: invalid,
        ),
        throwsArgumentError,
      );
    }
  });

  test(
    'thread lifecycle commands encode optional fields and UTC timestamps',
    () {
      const commandId = 'command-1';
      const threadId = 'thread-1';
      final time = DateTime.parse('2026-12-02T15:45:00+08:00').toLocal();
      Map<String, Object?> envelope(String type) => {
            'type': type,
            'commandId': commandId,
            'threadId': threadId,
          };

      expect(
        T3Commands.deleteThread(commandId: commandId, threadId: threadId),
        envelope('thread.delete'),
      );
      expect(
        T3Commands.deleteThread(
          commandId: commandId,
          threadId: threadId,
          onlyIfUnused: false,
        ),
        {...envelope('thread.delete'), 'onlyIfUnused': false},
      );
      expect(
        T3Commands.settleThread(commandId: commandId, threadId: threadId),
        envelope('thread.settle'),
      );
      expect(
        T3Commands.settleThread(
          commandId: commandId,
          threadId: threadId,
          expectedLatestRunId: 'run-1',
        ),
        {...envelope('thread.settle'), 'expectedLatestRunId': 'run-1'},
      );
      expect(
        T3Commands.unsettleThread(commandId: commandId, threadId: threadId),
        {...envelope('thread.unsettle'), 'reason': 'user'},
      );
      expect(
        T3Commands.visitThread(
          commandId: commandId,
          threadId: threadId,
          visitedAt: time,
        ),
        {...envelope('thread.visit'), 'visitedAt': timestamp},
      );
      expect(
        T3Commands.visitThread(
          commandId: commandId,
          threadId: threadId,
          visitedAt: time,
          opened: false,
        ),
        {...envelope('thread.visit'), 'visitedAt': timestamp, 'opened': false},
      );
      expect(
        T3Commands.markThreadUnread(commandId: commandId, threadId: threadId),
        envelope('thread.mark-unread'),
      );

      const fork = {
        'type': 'thread.fork',
        'commandId': commandId,
        'createdBy': 'user',
        'creationSource': 'mobile',
        'sourceThreadId': threadId,
        'targetThreadId': 'thread-2',
        'sourcePoint': {'type': 'latest_stable'},
      };
      expect(
        T3Commands.forkThread(
          commandId: commandId,
          sourceThreadId: threadId,
          targetThreadId: 'thread-2',
        ),
        fork,
      );
      expect(
        T3Commands.forkThread(
          commandId: commandId,
          sourceThreadId: threadId,
          targetThreadId: 'thread-2',
          title: 'Fork',
          createdAt: time,
        ),
        {...fork, 'title': 'Fork', 'createdAt': timestamp},
      );
      expect(
        () => T3Commands.forkThread(
          commandId: commandId,
          sourceThreadId: threadId,
          targetThreadId: 'thread-2',
          title: ' ',
        ),
        throwsArgumentError,
      );

      final rollback = {
        ...envelope('checkpoint.rollback'),
        'scopeId': 'scope-1',
        'checkpointId': 'checkpoint-1',
      };
      expect(
        T3Commands.rollbackCheckpoint(
          commandId: commandId,
          threadId: threadId,
          scopeId: 'scope-1',
          checkpointId: 'checkpoint-1',
        ),
        rollback,
      );
      expect(
        T3Commands.rollbackCheckpoint(
          commandId: commandId,
          threadId: threadId,
          scopeId: 'scope-1',
          checkpointId: 'checkpoint-1',
          restoreFiles: false,
        ),
        {...rollback, 'restoreFiles': false},
      );
      expect(
        () => T3Commands.rollbackCheckpoint(
          commandId: commandId,
          threadId: threadId,
          scopeId: '',
          checkpointId: 'checkpoint-1',
        ),
        throwsArgumentError,
      );
    },
  );

  test(
    'project mutations preserve explicit false and reject empty updates',
    () {
      const commandId = 'command-1';
      const projectId = 'project-1';
      const target = {'commandId': commandId, 'projectId': projectId};
      expect(
        T3Commands.createProject(
          commandId: commandId,
          projectId: projectId,
          title: 'Project',
          workspaceRoot: '/workspace',
          createWorkspaceRootIfMissing: false,
        ),
        {
          ...target,
          'type': 'project.create',
          'title': 'Project',
          'workspaceRoot': '/workspace',
          'createWorkspaceRootIfMissing': false,
        },
      );
      expect(
        T3Commands.updateProject(
          commandId: commandId,
          projectId: projectId,
          title: 'Renamed',
          pinned: false,
          archived: true,
        ),
        {
          ...target,
          'type': 'project.update',
          'title': 'Renamed',
          'pinned': false,
          'archived': true,
        },
      );
      expect(
        T3Commands.updateProject(
          commandId: commandId,
          projectId: projectId,
          archived: false,
        ),
        {...target, 'type': 'project.update', 'archived': false},
      );
      expect(
        T3Commands.deleteProject(commandId: commandId, projectId: projectId),
        {...target, 'type': 'project.delete'},
      );
      expect(
        T3Commands.deleteProject(
          commandId: commandId,
          projectId: projectId,
          force: true,
          expectedThreadIds: [],
          snapshotSequence: 0,
        ),
        {
          ...target,
          'type': 'project.delete',
          'force': true,
          'expectedThreadIds': [],
          'snapshotSequence': 0,
        },
      );
      expect(
        () => T3Commands.updateProject(
          commandId: commandId,
          projectId: projectId,
        ),
        throwsArgumentError,
      );
      expect(
        () => T3Commands.updateProject(
          commandId: commandId,
          projectId: projectId,
          title: ' ',
          pinned: true,
        ),
        throwsArgumentError,
      );
    },
  );

  test(
    'request answers validate secrets and preserve exact submitted values',
    () {
      const threadId = 'thread-1';
      const turnItemId = 'item-1';
      const target = {'threadId': threadId, 'turnItemId': turnItemId};
      expect(
        T3Commands.answerSecretRequestSingle(
          threadId: threadId,
          turnItemId: turnItemId,
          secret: ' example value ',
        ),
        {
          ...target,
          'answer': {'type': 'save', 'secret': ' example value '},
        },
      );
      expect(
        T3Commands.answerSecretRequestFields(
          threadId: threadId,
          turnItemId: turnItemId,
          values: {'user': 'example', 'token': ' demo '},
        ),
        {
          ...target,
          'answer': {
            'type': 'save',
            'values': {'user': 'example', 'token': ' demo '},
          },
        },
      );
      expect(
        T3Commands.declineSecretRequest(
          threadId: threadId,
          turnItemId: turnItemId,
        ),
        {
          ...target,
          'answer': {'type': 'decline'},
        },
      );
      for (final secret in ['', '  ']) {
        expect(
          () => T3Commands.answerSecretRequestSingle(
            threadId: threadId,
            turnItemId: turnItemId,
            secret: secret,
          ),
          throwsArgumentError,
        );
      }
      for (final values in <Map<String, String>>[
        {},
        {' ': 'demo'},
        {'token': ' '},
      ]) {
        expect(
          () => T3Commands.answerSecretRequestFields(
            threadId: threadId,
            turnItemId: turnItemId,
            values: values,
          ),
          throwsArgumentError,
        );
      }

      expect(
        T3Commands.answerFeedbackRequest(
          threadId: threadId,
          turnItemId: turnItemId,
          send: true,
        ),
        {...target, 'answer': 'send'},
      );
      expect(
        T3Commands.answerFeedbackRequest(
          threadId: threadId,
          turnItemId: turnItemId,
          send: true,
          includeConversation: false,
        ),
        {...target, 'answer': 'send', 'includeConversation': false},
      );
      expect(
        T3Commands.answerFeedbackRequest(
          threadId: threadId,
          turnItemId: turnItemId,
          send: false,
          includeConversation: true,
        ),
        {...target, 'answer': 'decline'},
      );
    },
  );
}
