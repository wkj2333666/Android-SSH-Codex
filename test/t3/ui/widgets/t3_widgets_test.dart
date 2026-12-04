import 'dart:async';

import 'package:android_ssh_codex/src/t3/model/t3_server_config.dart';
import 'package:android_ssh_codex/src/t3/model/t3_thread_models.dart';
import 'package:android_ssh_codex/src/t3/model/t3_turn_item.dart';
import 'package:android_ssh_codex/src/t3/ui/widgets/t3_approval_card.dart';
import 'package:android_ssh_codex/src/t3/ui/widgets/t3_model_picker_sheet.dart';
import 'package:android_ssh_codex/src/t3/ui/widgets/t3_provider_badge.dart';
import 'package:android_ssh_codex/src/t3/ui/widgets/t3_turn_item_tile.dart';
import 'package:android_ssh_codex/src/t3/ui/widgets/t3_user_input_card.dart';
import 'package:android_ssh_codex/src/ui/widgets/markdown_content.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_test/flutter_test.dart';

const _timestamp = '2026-12-02T07:45:00.000Z';
const _markdown = r'Energy is $E=mc^2$.'
    '\n\n'
    '| Input | Output |\n| --- | --- |\n| 1 | 2 |\n\n'
    '```dart\nfinal value = 2;\n```';

T3TurnItem _item(String type, Map<String, Object?> payload) =>
    T3TurnItem.fromJson({
      'id': 'item-$type',
      'threadId': 'thread-1',
      'runId': 'run-1',
      'nodeId': 'node-1',
      'providerThreadId': 'provider-thread-1',
      'providerTurnId': 'provider-turn-1',
      'parentItemId': null,
      'nativeItemRef': null,
      'type': type,
      'ordinal': 1,
      'title': null,
      'status': 'completed',
      'startedAt': _timestamp,
      'completedAt': _timestamp,
      'updatedAt': _timestamp,
      ...payload,
    });

T3RuntimeRequest _request(
  String id,
  String kind, {
  String status = 'pending',
  Map<String, Object?> response = const {},
}) =>
    T3RuntimeRequest.fromJson({
      'id': id,
      'nodeId': 'node-1',
      'kind': kind,
      'status': status,
      'createdAt': _timestamp,
      'resolvedAt': status == 'pending' ? null : _timestamp,
      ...response,
    });

const _messageCapability = {
  'responseCapability': {'type': 'message'},
};

T3ApprovalRequestItem _approval({
  String id = 'approval-1',
  List<Map<String, Object?>> options = const [],
}) =>
    _item('approval_request', {
      'status': 'waiting',
      'requestId': id,
      'requestKind': 'command',
      'prompt': 'Run the widget checks?',
      'reason': 'Verify the widget library',
      'options': options,
    }) as T3ApprovalRequestItem;

T3UserInputRequestItem _userInput(
  List<Map<String, Object?>> questions, {
  String? responseMode,
}) =>
    _item('user_input_request', {
      'status': 'waiting',
      'requestId': 'input-1',
      'questions': questions,
      if (responseMode != null) 'responseMode': responseMode,
    }) as T3UserInputRequestItem;

const _singleQuestion = {
  'id': 'speed',
  'header': 'Speed',
  'question': 'Which test mode?',
  'allowCustomAnswer': false,
  'options': [
    {'label': 'Quick', 'description': 'Runs unit tests', 'value': 'unit'},
    {'label': 'Thorough', 'description': 'Runs the full suite'},
  ],
};

Future<void> _pumpCard(WidgetTester tester, Widget card) =>
    tester.pumpWidget(MaterialApp(
      home: Scaffold(body: ListView(children: [card])),
    ));

Finder _selectable(String text) => find.byWidgetPredicate(
      (widget) => widget is SelectableText && widget.data == text,
      description: 'selectable text "$text"',
    );

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('provider badge distinguishes known and custom instances',
      (tester) async {
    await _pumpCard(
      tester,
      const Wrap(
        children: [
          T3ProviderBadge(providerInstanceId: 'codex'),
          T3ProviderBadge(providerInstanceId: 'antigravity'),
          T3ProviderBadge(
            providerInstanceId: 'claudeAgent_work',
            label: 'Work Claude',
          ),
          T3ProviderBadge(providerInstanceId: 'other'),
        ],
      ),
    );

    expect(find.text('Codex'), findsOneWidget);
    expect(find.text('Antigravity'), findsOneWidget);
    expect(find.text('Work Claude'), findsOneWidget);
    expect(find.text('other'), findsOneWidget);
    expect(find.byIcon(Icons.terminal), findsOneWidget);
    expect(find.byIcon(Icons.auto_awesome), findsOneWidget);
    expect(find.byIcon(Icons.hub_outlined), findsOneWidget);
  });

  const messages = {
    'user_message': {
      'messageId': 'user-1',
      'inputIntent': 'turn_start',
      'text': _markdown,
      'attachments': <Object?>[],
    },
    'assistant_message': {
      'messageId': 'assistant-1',
      'text': _markdown,
      'streaming': true,
    },
    'proposed_plan': {
      'planId': 'plan-1',
      'markdown': _markdown,
      'streaming': false,
    },
  };

  for (final entry in messages.entries) {
    testWidgets('${entry.key} renders shared Markdown and LaTeX',
        (tester) async {
      await _pumpCard(
        tester,
        T3TurnItemTile(item: _item(entry.key, entry.value)),
      );

      expect(tester.widget<MarkdownContent>(find.byType(MarkdownContent)).text,
          _markdown);
      expect(tester.widget<Math>(find.byType(Math)).parseError, isNull);
      expect(find.byType(Table), findsOneWidget);
      expect(find.byTooltip('Copy code'), findsOneWidget);
      expect(
        find.byType(LinearProgressIndicator),
        entry.key == 'assistant_message' ? findsOneWidget : findsNothing,
      );

      if (entry.key == 'assistant_message') {
        await _pumpCard(
          tester,
          T3TurnItemTile(
            item: _item(entry.key, {...entry.value, 'streaming': false}),
          ),
        );
        expect(find.byType(LinearProgressIndicator), findsNothing);
      }
    });
  }

  testWidgets('T3 message bubbles align by speaker and copy the raw Markdown',
      (tester) async {
    final copied = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add((call.arguments as Map)['text'] as String);
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));

    final user = _item('user_message', {
      ...messages['user_message']!,
      'text': '**Run tests**',
    });
    final assistant = _item('assistant_message', {
      ...messages['assistant_message']!,
      'text': '**Tests passed**',
      'streaming': false,
    });
    await _pumpCard(
      tester,
      Column(children: [
        T3TurnItemTile(item: user),
        T3TurnItemTile(item: assistant),
      ]),
    );

    final buttons = find.byTooltip('Copy message');
    expect(buttons, findsNWidgets(2));
    expect(tester.getCenter(buttons.first).dx,
        greaterThan(tester.getCenter(buttons.last).dx));
    await tester.tap(buttons.first);
    await tester.pump();
    expect(find.byTooltip('Message copied'), findsOneWidget);
    await tester.tap(buttons);
    await tester.pump();
    expect(copied, ['**Run tests**', '**Tests passed**']);
  });

  final toolItems = [
    (
      _item('reasoning', {'text': 'Checking the fixture', 'streaming': false}),
      'Reasoning',
      _selectable('Checking the fixture'),
    ),
    (
      _item('command_execution', {
        'input': 'flutter analyze',
        'exitCode': 0,
        'output': 'No issues found',
      }),
      'Command execution',
      _selectable('No issues found'),
    ),
    (
      _item('file_change', {
        'fileName': 'widget.dart',
        'additions': 2,
        'deletions': 1,
        'diffStr': '+ new line',
        'changes': [
          {'operation': 'modify', 'path': 'lib/widget.dart'},
        ],
      }),
      'File change',
      _selectable('+ new line'),
    ),
    (
      _item('file_search', {
        'pattern': '*.dart',
        'results': [
          {'fileName': 'lib/widget.dart', 'line': 5, 'column': 2},
        ],
      }),
      'File search',
      _selectable('lib/widget.dart:5:2'),
    ),
    (
      _item('web_search', {
        'patterns': ['Flutter widgets'],
        'results': [
          {'title': 'Flutter documentation', 'url': 'https://flutter.dev'},
        ],
      }),
      'Web search',
      find.text('Flutter documentation'),
    ),
    (
      _item('todo_list', {
        'planId': 'plan-1',
        'steps': [
          {'id': 'step-1', 'text': 'Run tests', 'status': 'completed'},
          {'id': 'step-2', 'text': 'Review output', 'status': 'running'},
          {'id': 'step-3', 'text': 'Report results', 'status': 'pending'},
        ],
      }),
      'Todo list',
      find.text('Run tests'),
    ),
    (
      _item('subagent', {
        'subagentId': 'agent-1',
        'origin': 'app_owned',
        'driver': 'codex',
        'providerInstanceId': 'codex',
        'childThreadId': 'child-1',
        'prompt': 'Review the fixtures',
        'progress': 'Reviewing',
        'result': 'Review complete',
      }),
      'Subagent',
      _selectable('Review complete'),
    ),
  ];

  for (final (item, label, detail) in toolItems) {
    testWidgets('${item.type} expands into bounded scrollable details',
        (tester) async {
      await _pumpCard(tester, T3TurnItemTile(item: item));

      expect(detail, findsNothing);
      await _tap(tester, find.text(label));
      expect(detail, findsOneWidget);
      final scroll = find.descendant(
        of: find.byType(ExpansionTile),
        matching: find.byType(SingleChildScrollView),
      );
      expect(scroll, findsOneWidget);
      expect(tester.getSize(scroll).height, lessThanOrEqualTo(280));

      await _tap(tester, find.text(label));
      expect(detail, findsNothing);
    });
  }

  testWidgets('long tool output scrolls inside its timeline row',
      (tester) async {
    final timeline = ScrollController();
    addTearDown(timeline.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ListView(
          controller: timeline,
          children: [
            T3TurnItemTile(
              item: _item('command_execution', {
                'input': 'flutter test',
                'output':
                    List.generate(100, (index) => 'Line $index').join('\n'),
              }),
            ),
            const SizedBox(height: 900),
          ],
        ),
      ),
    ));
    await tester.tap(find.text('Command execution'));
    await tester.pumpAndSettle();

    final viewport = find.byType(SingleChildScrollView);
    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: viewport, matching: find.byType(Scrollable)).first,
    );
    expect(tester.getSize(viewport).height, 280);
    expect(scrollable.position.pixels, 0);
    await tester.drag(viewport, const Offset(0, -180));
    await tester.pumpAndSettle();

    expect(scrollable.position.pixels, greaterThan(0));
    expect(timeline.offset, 0);
  });

  final notices = [
    (
      _item('error', {
        'failure': {
          'class': 'provider_error',
          'message': 'Provider disconnected',
          'code': null,
          'retryable': true,
        },
      }),
      'Error',
      _selectable('Provider disconnected'),
    ),
    (
      _item('system_notice', {'message': 'History was loaded'}),
      'System notice',
      _selectable('History was loaded'),
    ),
    for (final type in ['run_interrupt_request', 'run_interrupt_result'])
      (
        _item(type, {'message': 'Interrupt updated'}),
        'Run interruption',
        _selectable('Interrupt updated'),
      ),
    (
      _item('future_item', {}),
      'Unsupported turn item',
      find.text('future_item · completed'),
    ),
  ];

  for (final (item, label, message) in notices) {
    testWidgets('${item.type} shows its notice', (tester) async {
      await _pumpCard(tester, T3TurnItemTile(item: item));

      expect(find.text(label), findsOneWidget);
      expect(message, findsOneWidget);
    });
  }

  testWidgets('approval tile only acts on its own pending runtime request',
      (tester) async {
    final item = _approval();
    final calls = <(String, T3ApprovalDecision, String?)>[];
    Future<void> pump(T3RuntimeRequest? request) => _pumpCard(
          tester,
          T3TurnItemTile(
            item: item,
            runtimeRequest: request,
            onRespondApproval: (id, decision, feedback) async {
              calls.add((id, decision, feedback));
            },
          ),
        );

    for (final request in [null, _request('other-approval', 'command')]) {
      await pump(request);
      expect(find.byType(T3ApprovalCard), findsOneWidget);
      expect(find.text('Resolved'), findsOneWidget);
      expect(find.byType(OutlinedButton), findsNothing);
    }

    await pump(_request(item.requestId, 'command'));
    expect(find.text('Accept'), findsOneWidget);
    expect(find.text('Session'), findsOneWidget);
    expect(find.text('Decline'), findsOneWidget);
    await _tap(tester, find.text('Session'));
    expect(
        calls, [(item.requestId, T3ApprovalDecision.acceptForSession, null)]);

    await pump(_request(
      item.requestId,
      'command',
      status: 'resolved',
      response: {'decision': 'acceptForSession', 'feedback': 'Tests only'},
    ));
    expect(find.text('Accepted for session'), findsOneWidget);
    expect(find.text('Tests only'), findsOneWidget);
    expect(find.byType(OutlinedButton), findsNothing);
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('approval uses advertised options and retries visible failures',
      (tester) async {
    final item = _approval(options: [
      {
        'decision': 'acceptAlways',
        'label': 'Always allow',
        'warning': 'Persistent'
      },
      {'decision': 'cancel', 'label': 'Stop request'},
    ]);
    final first = Completer<void>();
    final calls = <(String, T3ApprovalDecision, String?)>[];
    await _pumpCard(
      tester,
      T3ApprovalCard(
        item: item,
        runtimeRequest: _request(item.requestId, 'command'),
        onRespond: (id, decision, feedback) async {
          calls.add((id, decision, feedback));
          if (calls.length == 1) await first.future;
        },
      ),
    );

    expect(_selectable('Run the widget checks?'), findsOneWidget);
    expect(find.text('Accept'), findsNothing);
    expect(find.text('Persistent'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '  Only for this project  ');
    await _tap(tester, find.text('Always allow'));
    expect(calls, [
      (
        item.requestId,
        T3ApprovalDecision.acceptAlways,
        'Only for this project'
      ),
    ]);
    expect(
      tester.widgetList<OutlinedButton>(find.byType(OutlinedButton)).every(
            (button) => button.onPressed == null,
          ),
      isTrue,
    );
    expect(tester.widget<TextField>(find.byType(TextField)).enabled, isFalse);

    first.completeError(StateError('Connection closed'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Connection closed'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).enabled, isTrue);

    await _tap(tester, find.text('Stop request'));
    expect(calls.last,
        (item.requestId, T3ApprovalDecision.cancel, 'Only for this project'));
    expect(find.textContaining('Connection closed'), findsNothing);
  });

  testWidgets('user input submits single, multiple and custom answers',
      (tester) async {
    final item = _userInput([
      _singleQuestion,
      {
        'id': 'platforms',
        'header': 'Platforms',
        'question': 'Which targets?',
        'multiSelect': true,
        'allowCustomAnswer': false,
        'required': true,
        'options': [
          {'label': 'Android', 'description': 'APK', 'value': 'android'},
          {'label': 'Linux', 'description': 'Desktop', 'value': 'linux'},
        ],
      },
      {
        'id': 'note',
        'header': 'Note',
        'question': 'Add a note',
        'allowCustomAnswer': true,
        'required': true,
        'options': [
          {'label': 'Standard note', 'description': 'Use the default note'},
        ],
      },
    ]);
    final calls = <(String, Map<String, List<String>>)>[];
    Future<void> pump(T3RuntimeRequest request) => _pumpCard(
          tester,
          T3TurnItemTile(
            item: item,
            runtimeRequest: request,
            onRespondUserInput: (id, answers) async => calls.add((id, answers)),
          ),
        );

    await pump(_request(item.requestId, 'user_input'));
    expect(find.byType(T3UserInputCard), findsOneWidget);
    expect(find.byType(RadioListTile<String>), findsNWidgets(3));
    expect(find.byType(CheckboxListTile), findsNWidgets(2));
    expect(find.byType(TextField), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull);
    await _tap(tester, find.text('Thorough'));
    await _tap(tester, find.text('Quick'));
    await _tap(tester, find.text('Linux'));
    await _tap(tester, find.text('Android'));
    await _tap(tester, find.text('Standard note'));
    await tester.ensureVisible(find.byType(TextField));
    await tester.enterText(
        find.byType(TextField), '  Check the widget suite  ');
    await _tap(tester, find.text('Submit'));
    final answers = {
      'speed': ['unit'],
      'platforms': ['android', 'linux'],
      'note': ['Check the widget suite'],
    };
    expect(calls.single.$1, item.requestId);
    expect(calls.single.$2, answers);

    await pump(_request(
      item.requestId,
      'user_input',
      status: 'resolved',
      response: {'answers': answers},
    ));
    expect(find.text('Resolved'), findsOneWidget);
    expect(find.text('Quick'), findsOneWidget);
    expect(find.text('Android, Linux'), findsOneWidget);
    expect(find.text('Check the widget suite'), findsOneWidget);
    expect(find.text('Submit'), findsNothing);
    expect(find.text('Dismiss'), findsNothing);
  });

  testWidgets('tool calls and work notes expand with bounded details',
      (tester) async {
    final huge = 'x' * 10000;
    final tool = _item('dynamic_tool', {
      'toolName': 'ssh-bridge.remote_run',
      'input': {'host': 'dev', 'command': 'ls'},
      'output': {'content': huge},
    });
    await _pumpCard(tester, T3TurnItemTile(item: tool));
    expect(find.text('ssh-bridge.remote_run'), findsOneWidget);
    await _tap(tester, find.text('ssh-bridge.remote_run'));
    expect(find.textContaining('"command": "ls"'), findsOneWidget);
    expect(find.textContaining(huge), findsNothing);
    expect(find.textContaining('…'), findsOneWidget);

    final omitted = _item('dynamic_tool', {
      'id': 'tool-omitted',
      'title': 'Remote Run',
      'toolName': 'x',
      'input': {'a': 1},
      'outputOmitted': true,
    });
    await _pumpCard(tester, T3TurnItemTile(item: omitted));
    await _tap(tester, find.text('Remote Run'));
    expect(find.text('Output omitted'), findsOneWidget);

    final note = _item('notification', {
      'id': 'note-1',
      'summary': 'Command finished',
    });
    await _pumpCard(tester, T3TurnItemTile(item: note));
    await _tap(tester, find.text('Notification'));
    expect(_selectable('Command finished'), findsOneWidget);
  });

  test('routine tool failures group, real failures stay visible', () {
    T3TurnItem item(String type, String status,
            [Map<String, Object?> extra = const {}]) =>
        _item(type, {'status': status, ...extra});

    for (final status in ['completed', 'failed', 'cancelled', 'interrupted']) {
      expect(
        T3TurnItemTile.groupedActivityLabel(item('dynamic_tool', status)),
        'Tool call',
        reason: 'dynamic_tool $status',
      );
      expect(
        T3TurnItemTile.groupedActivityLabel(item('compaction', status)),
        'Context compaction',
        reason: 'compaction $status',
      );
    }
    expect(
      T3TurnItemTile.groupedActivityLabel(
          item('dynamic_tool', 'completed', {'toolName': 'view_image'})),
      'view_image',
    );
    for (final (type, label) in [
      ('checkpoint', 'Checkpoint'),
      ('notification', 'Notification'),
      ('handoff', 'Provider handoff'),
    ]) {
      expect(
          T3TurnItemTile.groupedActivityLabel(item(type, 'completed')), label);
    }
    expect(
        T3TurnItemTile.groupedActivityLabel(
            item('command_execution', 'failed', {'input': 'ls'})),
        isNull);
  });

  testWidgets('user input only offers Dismiss when the agent can go on',
      (tester) async {
    final item = _userInput([_singleQuestion]);
    Future<void> pump(T3RuntimeRequest request, {T3UserInputRequestItem? it}) =>
        _pumpCard(
          tester,
          T3UserInputCard(
            item: it ?? item,
            runtimeRequest: request,
            onRespond: (_, __) async {},
            onDismiss: (_) async {},
          ),
        );

    await pump(_request(item.requestId, 'user_input', response: {
      'responseCapability': {
        'type': 'live',
        'providerSessionId': 'session-1',
      },
    }));
    expect(find.text('Dismiss'), findsNothing);
    expect(find.textContaining('Answer it, or stop the turn'), findsOneWidget);
    expect(find.text('Submit'), findsOneWidget);

    await pump(_request(item.requestId, 'user_input', response: {
      'responseCapability': {
        'type': 'not_resumable',
        'reason': 'Provider session ended',
      },
    }));
    expect(find.text('Dismiss'), findsNothing);

    await pump(_request(item.requestId, 'user_input'));
    expect(find.text('Dismiss'), findsNothing);

    await pump(
        _request(item.requestId, 'user_input', response: _messageCapability));
    expect(find.text('Dismiss'), findsOneWidget);
    expect(find.textContaining('Answer it, or stop the turn'), findsNothing);

    await pump(
      _request(item.requestId, 'user_input'),
      it: _userInput([_singleQuestion], responseMode: 'message'),
    );
    expect(find.text('Dismiss'), findsOneWidget);
  });

  testWidgets('user input restores controls after submit and dismiss failures',
      (tester) async {
    final item = _userInput([_singleQuestion]);
    final submission = Completer<void>();
    final dismissals = <String>[];
    await _pumpCard(
      tester,
      T3UserInputCard(
        item: item,
        runtimeRequest: _request(
          item.requestId,
          'user_input',
          response: _messageCapability,
        ),
        onRespond: (_, __) => submission.future,
        onDismiss: (id) async {
          dismissals.add(id);
          if (dismissals.length == 1) throw StateError('Dismiss rejected');
        },
      ),
    );

    await _tap(tester, find.text('Quick'));
    await _tap(tester, find.text('Submit'));
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull);
    expect(
        tester.widget<TextButton>(find.byType(TextButton)).onPressed, isNull);
    expect(
      tester
          .widgetList<RadioListTile<String>>(find.byType(RadioListTile<String>))
          .every((radio) => radio.enabled == false),
      isTrue,
    );

    submission.completeError(StateError('Submit rejected'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Submit rejected'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNotNull);
    await _tap(tester, find.text('Dismiss'));
    expect(find.textContaining('Submit rejected'), findsNothing);
    expect(find.textContaining('Dismiss rejected'), findsOneWidget);
    await _tap(tester, find.text('Dismiss'));
    expect(dismissals, [item.requestId, item.requestId]);
    expect(find.textContaining('Dismiss rejected'), findsNothing);
  });

  testWidgets('picker switches provider, model, options and allowed modes',
      (tester) async {
    final result = await _openPicker(tester, _providers);
    expect(find.text('GPT Sol'), findsOneWidget);
    expect(find.text('Effort'), findsOneWidget);
    expect(find.text('High'), findsOneWidget);
    expect(find.text('Thinking'), findsNothing);
    expect(find.text('Claude Agent: Not installed'), findsOneWidget);

    await _choose(tester, 'GPT Sol', 'GPT Astra');
    expect(find.text('Effort'), findsNothing);
    expect(find.text('Fast reply'), findsOneWidget);
    expect(find.text('Plan mode'), findsOneWidget);

    await _choose(tester, 'Codex', 'Antigravity');
    expect(find.text('Gemini Pro'), findsOneWidget);
    expect(find.text('Fast reply'), findsNothing);
    expect(find.text('Thinking'), findsOneWidget);
    expect(find.text('Deep'), findsOneWidget);
    expect(find.text('Plan mode'), findsNothing);
    expect(find.text('Auto-accept edits'), findsOneWidget);
    final modes = tester.widget<DropdownButton<T3RuntimeMode>>(
      find.byType(DropdownButton<T3RuntimeMode>),
    );
    expect(modes.items!.map((item) => item.value),
        [T3RuntimeMode.autoAcceptEdits]);

    await _choose(tester, 'Deep', 'Light');
    await _tap(tester, find.text('Search grounding'));
    await _tap(tester, find.text('Apply'));

    final selection = await result.future;
    expect(selection?.modelSelection.toJson(), {
      'instanceId': 'antigravity',
      'model': 'gemini-pro',
      'options': [
        {'id': 'thinking', 'value': 'light'},
        {'id': 'grounding', 'value': true},
      ],
    });
    expect(selection?.runtimeMode, T3RuntimeMode.autoAcceptEdits);
    expect(selection?.interactionMode, T3InteractionMode.defaultMode);
  });

  testWidgets('picker disables apply when every provider is unavailable',
      (tester) async {
    await _openPicker(tester, [_providers.last]);
    expect(find.text('Claude Agent: Not installed'), findsOneWidget);
    expect(find.text('Runtime mode'), findsNothing);
    expect(find.text('Plan mode'), findsNothing);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull);
  });

  testWidgets(
    'picker switches from Codex full access to Antigravity approval',
    (tester) async {
      final antigravity = T3Provider(
        instanceId: 'antigravity',
        driver: 'antigravity',
        displayName: 'Antigravity',
        enabled: true,
        installed: true,
        status: 'ready',
        models: [T3ProviderModel(slug: 'gemini-4-neon', name: 'gemini-4-neon')],
        supportedRuntimeModes: [
          T3RuntimeMode.approvalRequired,
          T3RuntimeMode.auto,
        ],
        showInteractionModeToggle: false,
      );
      final result = await _openPicker(
        tester,
        [_codexWithOmittedModes, antigravity],
        currentSelection: _codexSolSelection,
        currentRuntimeMode: T3RuntimeMode.fullAccess,
      );
      expect(find.text('gpt-6.2-sol'), findsOneWidget);
      expect(find.text('Full access'), findsOneWidget);

      await _choose(tester, 'Codex', 'Antigravity');

      expect(tester.takeException(), isNull);
      expect(find.text('Antigravity'), findsOneWidget);
      expect(find.text('gemini-4-neon'), findsOneWidget);
      expect(find.text('Approval required'), findsOneWidget);
      expect(find.text('Full access'), findsNothing);
      final runtime = tester.widget<DropdownButton<T3RuntimeMode>>(
        find.byType(DropdownButton<T3RuntimeMode>),
      );
      expect(runtime.value, T3RuntimeMode.approvalRequired);
      expect(runtime.items!.map((item) => item.value), [
        T3RuntimeMode.approvalRequired,
        T3RuntimeMode.auto,
      ]);

      await _tap(tester, find.text('Apply'));
      final selection = await result.future;
      expect(selection?.modelSelection.toJson(), {
        'instanceId': 'antigravity',
        'model': 'gemini-4-neon',
        'options': [],
      });
      expect(selection?.runtimeMode, T3RuntimeMode.approvalRequired);
      expect(selection?.interactionMode, T3InteractionMode.defaultMode);
    },
  );

  testWidgets('picker offers all runtime modes when Codex omits its list',
      (tester) async {
    await _openPicker(
      tester,
      [_codexWithOmittedModes],
      currentSelection: _codexSolSelection,
    );

    final runtimeDropdown = find.byType(DropdownButton<T3RuntimeMode>);
    final runtime = tester.widget<DropdownButton<T3RuntimeMode>>(
      runtimeDropdown,
    );
    expect(runtime.items!.map((item) => item.value), T3RuntimeMode.values);

    await _tap(tester, runtimeDropdown);
    for (final label in [
      'Approval required',
      'Auto-accept edits',
      'Auto',
      'Full access',
    ]) {
      expect(find.text(label).hitTestable(), findsOneWidget);
    }
  });

  testWidgets('picker offers all runtime modes with an empty provider list',
      (tester) async {
    final result = await _openPicker(tester, []);
    final modes = tester.widget<DropdownButton<T3RuntimeMode>>(
      find.byType(DropdownButton<T3RuntimeMode>),
    );
    expect(modes.items!.map((item) => item.value), T3RuntimeMode.values);
    await _choose(tester, 'Approval required', 'Auto');
    await _tap(tester, find.text('Apply'));
    final selection = await result.future;
    expect(selection?.modelSelection.model, 'gpt-sol');
    expect(selection?.runtimeMode, T3RuntimeMode.auto);
    expect(selection?.interactionMode, T3InteractionMode.plan);
  });
}

Future<Completer<T3ModelPickerResult?>> _openPicker(
  WidgetTester tester,
  List<T3Provider> providers, {
  T3ModelSelection? currentSelection,
  T3RuntimeMode currentRuntimeMode = T3RuntimeMode.approvalRequired,
}) async {
  final result = Completer<T3ModelPickerResult?>();
  final selection = currentSelection ??
      T3ModelSelection(
        instanceId: 'codex',
        model: 'gpt-sol',
        options: [T3OptionSelection(id: 'effort', value: 'high')],
      );
  await _pumpCard(
    tester,
    Builder(
      builder: (context) => TextButton(
        onPressed: () async {
          result.complete(await showModalBottomSheet<T3ModelPickerResult>(
            context: context,
            isScrollControlled: true,
            builder: (context) => T3ModelPickerSheet(
              providers: providers,
              currentSelection: selection,
              currentRuntimeMode: currentRuntimeMode,
              currentInteractionMode: T3InteractionMode.plan,
            ),
          ));
        },
        child: const Text('Open picker'),
      ),
    ),
  );
  await _tap(tester, find.text('Open picker'));
  return result;
}

Future<void> _choose(WidgetTester tester, String current, String next) async {
  await _tap(tester, find.text(current));
  await _tap(tester, find.text(next).hitTestable().last);
}

final _codexSolSelection = T3ModelSelection(
  instanceId: 'codex',
  model: 'gpt-6.2-sol',
);

final _codexWithOmittedModes = T3Provider.fromJson({
  'instanceId': 'codex',
  'driver': 'codex',
  'displayName': 'Codex',
  'enabled': true,
  'installed': true,
  'status': 'ready',
  'models': [
    {'slug': 'gpt-6.2-sol', 'name': 'gpt-6.2-sol', 'capabilities': null},
  ],
});

final _providers = [
  T3Provider.fromJson({
    'instanceId': 'codex',
    'driver': 'codex',
    'displayName': 'Codex',
    'enabled': true,
    'installed': true,
    'status': 'ready',
    'supportedRuntimeModes': ['approval-required', 'full-access'],
    'showInteractionModeToggle': true,
    'models': [
      {
        'slug': 'gpt-sol',
        'name': 'GPT Sol',
        'isDefault': true,
        'capabilities': {
          'optionDescriptors': [
            {
              'id': 'effort',
              'label': 'Effort',
              'type': 'select',
              'currentValue': 'low',
              'options': [
                {'id': 'low', 'label': 'Low'},
                {'id': 'high', 'label': 'High'},
              ],
            },
          ],
        },
      },
      {
        'slug': 'gpt-astra',
        'name': 'GPT Astra',
        'capabilities': {
          'optionDescriptors': [
            {'id': 'fast', 'label': 'Fast reply', 'type': 'boolean'},
          ],
        },
      },
    ],
  }),
  T3Provider.fromJson({
    'instanceId': 'antigravity',
    'driver': 'antigravity',
    'displayName': 'Antigravity',
    'enabled': true,
    'installed': true,
    'status': 'ready',
    'supportedRuntimeModes': ['auto-accept-edits'],
    'showInteractionModeToggle': false,
    'models': [
      {
        'slug': 'gemini-pro',
        'name': 'Gemini Pro',
        'isDefault': true,
        'capabilities': {
          'optionDescriptors': [
            {
              'id': 'thinking',
              'label': 'Thinking',
              'type': 'select',
              'options': [
                {'id': 'light', 'label': 'Light'},
                {'id': 'deep', 'label': 'Deep', 'isDefault': true},
              ],
            },
            {
              'id': 'grounding',
              'label': 'Search grounding',
              'type': 'boolean',
              'currentValue': false,
            },
          ],
        },
      },
    ],
  }),
  T3Provider.fromJson({
    'instanceId': 'claudeAgent',
    'driver': 'claudeAgent',
    'displayName': 'Claude Agent',
    'enabled': true,
    'installed': false,
    'status': 'warning',
    'models': <Object?>[],
  }),
];
