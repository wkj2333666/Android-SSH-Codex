import 'dart:async';
import 'dart:convert';

import 'package:android_ssh_codex/src/t3/model/t3_server_config.dart';
import 'package:android_ssh_codex/src/t3/model/t3_thread_models.dart';
import 'package:android_ssh_codex/src/t3/model/t3_turn_item.dart';
import 'package:android_ssh_codex/src/t3/ui/widgets/t3_approval_card.dart';
import 'package:android_ssh_codex/src/t3/ui/widgets/t3_model_picker_sheet.dart';
import 'package:android_ssh_codex/src/t3/ui/widgets/t3_provider_badge.dart';
import 'package:android_ssh_codex/src/t3/ui/widgets/t3_secret_request_card.dart';
import 'package:android_ssh_codex/src/t3/ui/widgets/t3_turn_item_tile.dart';
import 'package:android_ssh_codex/src/t3/ui/widgets/t3_user_input_card.dart';
import 'package:android_ssh_codex/src/ui/preview_browser.dart';
import 'package:android_ssh_codex/src/ui/widgets/markdown_content.dart';
import 'package:android_ssh_codex/src/ui/widgets/t3_thread_link_scope.dart';
import 'package:android_ssh_codex/src/ui/widgets/timeline_item.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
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

T3TurnItem _subagent(Map<String, Object?> fields) => _item('subagent', {
      'subagentId': 'subagent-1',
      'origin': 'app_owned',
      'driver': 'codex',
      'providerInstanceId': 'codex',
      'childThreadId': null,
      'prompt': '',
      'result': null,
      ...fields,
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
    testWidgets('${entry.key} renders shared Markdown and LaTeX', (
      tester,
    ) async {
      await _pumpCard(
        tester,
        T3TurnItemTile(item: _item(entry.key, entry.value)),
      );

      expect(
        tester.widget<MarkdownContent>(find.byType(MarkdownContent)).text,
        _markdown,
      );
      final markdown = find.descendant(
        of: find.byType(SelectionArea),
        matching: find.byType(MarkdownBody),
      );
      expect(tester.widget<MarkdownBody>(markdown).selectable, isFalse);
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

  const linkedThreadId = 'thread:delegated-task:command%3Amcp%3A123';
  const threadLink = 't3-thread://v2/env-1/$linkedThreadId';
  const linkChipsKey = Key('t3-message-thread-links');

  testWidgets(
      'send_to_user is a copyable assistant bubble with working thread links',
      (tester) async {
    const text = '**Result** \$x^2\$\n\n[Review]($threadLink)';
    final opened = <T3ThreadLinkTarget>[];
    T3TurnItem sent(String status) => _item('dynamic_tool', {
          'status': status,
          'toolName': 'send_to_user',
          'output': {'sentMessage': text},
        });
    for (final status in ['running', 'failed']) {
      expect(T3TurnItemTile.groupedActivityLabel(sent(status)), 'send_to_user');
    }
    final item = sent('completed');
    expect(T3TurnItemTile.groupedActivityLabel(item), isNull);
    await _pumpCard(
        tester,
        T3ThreadLinkScope(
          onOpen: (_, target) async => opened.add(target),
          child: T3TurnItemTile(item: item),
        ));
    expect(find.byType(ExpansionTile), findsNothing);
    final bubble = tester
        .widget<TimelineMessageBubble>(find.byType(TimelineMessageBubble));
    expect(bubble.user, isFalse);
    expect(bubble.copyableText, text);
    expect(find.text('T3 Code'), findsOneWidget);
    final markdown = find.descendant(
        of: find.byType(SelectionArea), matching: find.byType(MarkdownBody));
    expect(tester.widget<MarkdownBody>(markdown).selectable, isFalse);
    expect(tester.widget<Math>(find.byType(Math)).parseError, isNull);
    await _tap(
        tester,
        find.descendant(
            of: markdown, matching: find.text('Review', findRichText: true)));
    await _tap(
        tester,
        find.descendant(
            of: find.byKey(linkChipsKey), matching: find.byType(ActionChip)));
    const target = (environmentId: 'env-1', threadId: linkedThreadId);
    expect(opened, [target, target]);
  });

  testWidgets(
      'promoted app, HTML and widget cards open the Web UI when available',
      (tester) async {
    var opens = 0;
    for (final (name, output, icon, title, subtitle) in [
      (
        'html_render',
        {
          'htmlRender': {
            'attachmentId': 'html',
            'title': 'Report',
            'height': 300
          }
        },
        Icons.web_outlined,
        'Report',
        'Rendered HTML preview'
      ),
      (
        't3_widget_set',
        {
          'widget': {'id': 'clock'}
        },
        Icons.widgets_outlined,
        'Home Screen widget',
        "Home Screen widgets aren't supported on this platform."
      ),
      (
        'geo.plot',
        {
          't3McpApp': {
            'attachmentId': 'app',
            'server': 'geo',
            'tool': 'plot',
            'resourceUri': 'ui://plot'
          }
        },
        Icons.apps_outlined,
        'geo · plot',
        'Interactive MCP app'
      ),
    ]) {
      final item = _item('dynamic_tool', {'toolName': name, 'output': output});
      expect(T3TurnItemTile.groupedActivityLabel(item), isNull);
      await _pumpCard(
          tester, T3TurnItemTile(item: item, onOpenWebUi: () => opens++));
      expect(find.byType(ExpansionTile), findsNothing);
      expect(find.byIcon(icon), findsOneWidget);
      expect(find.text(title), findsOneWidget);
      expect(find.text(subtitle), findsOneWidget);
      await _tap(tester, find.text('Open in T3 Web UI'));
      await _pumpCard(tester, T3TurnItemTile(item: item));
      expect(find.text('Open in T3 Web UI'), findsNothing);
    }
    expect(opens, 3);
  });

  testWidgets(
      'message omissions and sender captions respect thread attribution',
      (tester) async {
    final opened = <String>[];
    Future<void> pumpUser(Map<String, Object?> fields) => _pumpCard(
          tester,
          T3TurnItemTile(
            onOpenThread: opened.add,
            item: _item('user_message', {
              ...messages['user_message']!,
              'text': '',
              'textOmitted': true,
              'scheduledTaskId': 'daily',
              ...fields,
            }),
          ),
        );
    await pumpUser({'senderThreadId': 'parent'});
    expect(find.text('Message text omitted'), findsOneWidget);
    expect(find.text('Scheduled task'), findsNothing);
    await _tap(tester, find.text('From another thread'));
    expect(opened, ['parent']);
    await pumpUser({
      'senderThreadId': 'remote',
      'linkedSender': {'title': 'Reviewer'}
    });
    expect(find.text('Reviewer'), findsOneWidget);
    expect(find.byType(TextButton), findsNothing);
    await pumpUser({});
    expect(find.text('Scheduled task'), findsOneWidget);
    await _pumpCard(
        tester,
        T3TurnItemTile(
            item: _item('assistant_message', {
          'messageId': 'reply',
          'text': '',
          'streaming': false,
          'textOmitted': true,
        })));
    expect(find.text('Message text omitted'), findsOneWidget);
    expect(find.byType(MarkdownContent), findsNothing);
  });

  testWidgets(
      'activity details report missing output, image paths and reasoning',
      (tester) async {
    for (final (type, fields, label, detail) in [
      (
        'dynamic_tool',
        {
          'toolName': 'view_image',
          'viewedImagePath': 'plot.png',
          'outputExpired': true
        },
        'view_image',
        'Output expired'
      ),
      (
        'reasoning',
        {'text': '', 'streaming': false, 'textOmitted': true},
        'Reasoning',
        'Reasoning omitted'
      ),
      (
        'command_execution',
        {'input': 'ls', 'outputOmitted': true},
        'Command execution',
        'Output omitted'
      ),
    ]) {
      await _pumpCard(tester, T3TurnItemTile(item: _item(type, fields)));
      await _tap(tester, find.text(label));
      expect(find.text(detail), findsOneWidget);
      if (type == 'dynamic_tool') {
        expect(_selectable('plot.png'), findsOneWidget);
      }
    }
  });

  testWidgets('assistant Markdown links and chips open the exact T3 thread', (
    tester,
  ) async {
    final opened = <T3ThreadLinkTarget>[];
    await _pumpCard(
      tester,
      T3ThreadLinkScope(
        onOpen: (_, target) async => opened.add(target),
        child: T3TurnItemTile(
          item: _item('assistant_message', {
            ...messages['assistant_message']!,
            'text': '[Delegated thread]($threadLink)\n\n'
                '[Another thread](t3-thread://v2/env-1/other)\n\n'
                '[Duplicate]($threadLink)',
            'streaming': false,
          }),
        ),
      ),
    );

    final markdown = find.descendant(
      of: find.byType(SelectionArea),
      matching: find.byType(MarkdownBody),
    );
    final inlineLink = find.descendant(
      of: markdown,
      matching: find.text('Delegated thread', findRichText: true),
    );
    const target = (environmentId: 'env-1', threadId: linkedThreadId);
    await _tap(tester, inlineLink);
    expect(opened, [target]);

    final chips = find.descendant(
      of: find.byKey(linkChipsKey),
      matching: find.byType(ActionChip),
    );
    expect(chips, findsNWidgets(2));
    expect(
      find.descendant(of: chips.first, matching: find.text('Delegated thread')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: chips.last, matching: find.text('Another thread')),
      findsOneWidget,
    );
    await _tap(tester, chips.first);
    expect(opened, [target, target]);
  });

  testWidgets('assistant thread chips require a scope and valid thread links', (
    tester,
  ) async {
    T3TurnItemTile message(String text) => T3TurnItemTile(
          item: _item('assistant_message', {
            ...messages['assistant_message']!,
            'text': text,
            'streaming': false,
          }),
        );
    await _pumpCard(tester, message('[Delegated thread]($threadLink)'));
    expect(find.byKey(linkChipsKey), findsNothing);
    expect(find.byType(ActionChip), findsNothing);

    await _pumpCard(
      tester,
      T3ThreadLinkScope(
        onOpen: (_, __) async => fail('Opened an invalid thread link'),
        child: message(
          '[Broken](t3-thread://v2/env-1/) '
          '[Web](https://example.com)',
        ),
      ),
    );
    expect(find.byKey(linkChipsKey), findsNothing);
    expect(find.byType(ActionChip), findsNothing);
  });

  final imageBytes = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII=',
  );
  const attachments = [
    {
      'id': 'image-42',
      'type': 'image',
      'name': 'photo.png',
      'mimeType': 'image/png',
    },
    {'id': 'file-23', 'type': 'file', 'name': 'notes.txt', 'sizeBytes': 2048},
  ];

  for (final type in ['user_message', 'assistant_message']) {
    testWidgets(
        '$type loads images and shows file attachments inside the bubble',
        (tester) async {
      final isUser = type == 'user_message';
      final item = _item(type, {
        ...messages[type]!,
        'text': isUser ? '' : 'Attached below',
        'streaming': false,
        'attachments': attachments,
      });
      final reads = <(String, String?, String?)>[];
      final attempts = [Completer<Uint8List>(), Completer<Uint8List>()];

      await _pumpCard(
        tester,
        T3TurnItemTile(
          item: item,
          loadAttachmentImage: ({required attachmentId, fileName, mimeType}) {
            reads.add((attachmentId, fileName, mimeType));
            return attempts[reads.length - 1].future;
          },
        ),
      );
      final bubble = find.byType(TimelineMessageBubble);
      Finder inside(Finder finder) =>
          find.descendant(of: bubble, matching: finder);
      expect(inside(find.byType(MarkdownContent)),
          isUser ? findsNothing : findsOneWidget);
      expect(inside(find.byType(CircularProgressIndicator)), findsOneWidget);
      expect(inside(find.byIcon(Icons.attach_file)), findsOneWidget);
      expect(inside(find.text('notes.txt · 2.0 KiB')), findsOneWidget);

      attempts.first.completeError(StateError('Image fetch failed'));
      await tester.pumpAndSettle();
      final retry = inside(find.text('Image unavailable · Retry'));
      expect(retry, findsOneWidget);
      await tester.tap(retry);
      await tester.pump();
      expect(inside(find.byType(CircularProgressIndicator)), findsOneWidget);
      attempts.last.complete(imageBytes);
      final thumbnail = inside(find.byType(Image));
      // Image validation uses the engine's real asynchronous decoder.
      for (var attempt = 0;
          attempt < 20 && thumbnail.evaluate().isEmpty;
          attempt++) {
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(
              const Duration(milliseconds: 20),
            ));
      }
      await tester.pump();
      expect(retry, findsNothing);
      expect(reads, List.filled(2, ('image-42', 'photo.png', 'image/png')));
      final image = tester.widget<Image>(thumbnail);
      expect(image.image, isA<MemoryImage>());
      expect(image.semanticLabel, 'photo.png');
      expect(tester.getSize(thumbnail).width, lessThanOrEqualTo(320));
      expect(tester.getSize(thumbnail).height, lessThanOrEqualTo(220));

      await _tap(tester, thumbnail);
      expect(find.byType(ImagePreviewPage), findsOneWidget);
      expect(find.text('photo.png'), findsOneWidget);
    });
  }

  testWidgets('message shows a named image chip when no loader is available',
      (tester) async {
    await _pumpCard(
      tester,
      T3TurnItemTile(
        item: _item('user_message', {
          ...messages['user_message']!,
          'text': '',
          'attachments': [
            ...attachments,
            {'id': 'unnamed', 'type': 'file'},
          ],
        }),
      ),
    );
    expect(find.byIcon(Icons.image_outlined), findsOneWidget);
    expect(find.text('photo.png'), findsOneWidget);
    expect(find.text('unnamed'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('secret tile wires single save, open page and decline',
      (tester) async {
    final item = _item('secret_request', {
      'label': 'API token',
      'reason': 'Authenticate the request',
      'placeholder': 'Paste token',
      'url': 'https://example.test/account',
      'delivery': 'file',
      'secretStatus': 'pending',
    });
    final saved = <(String, String)>[];
    final opened = <Uri>[];
    final declined = <String>[];
    await _pumpCard(
      tester,
      T3TurnItemTile(
        item: item,
        onSaveSecretSingle: (id, secret) async => saved.add((id, secret)),
        onOpenExternalUrl: (uri) async => opened.add(uri),
        onDeclineSecret: (id) async => declined.add(id),
      ),
    );
    expect(find.byType(T3SecretRequestCard), findsOneWidget);
    expect(find.text('API token'), findsOneWidget);
    expect(find.text('Authenticate the request'), findsOneWidget);
    expect(find.text('Saved to owner-only file for shell commands'),
        findsOneWidget);
    final input = find.byType(TextField);
    expect(tester.widget<TextField>(input).obscureText, isTrue);
    expect(tester.widget<TextField>(input).decoration?.hintText, 'Paste token');

    await _tap(tester, find.text('Open page'));
    await tester.enterText(input, ' sample-token ');
    await tester.pump();
    await _tap(tester, find.text('Save'));
    await _tap(tester, find.text('Decline'));
    expect(opened, [Uri.parse('https://example.test/account')]);
    expect(saved, [(item.id, 'sample-token')]);
    expect(declined, [item.id]);
  });

  testWidgets('secret tile maps field metadata and submits named values',
      (tester) async {
    final item = _item('secret_request', {
      'label': 'Login',
      'reason': 'Authenticate the request',
      'secretStatus': 'pending',
      'fields': [
        {
          'name': 'user',
          'label': 'User',
          'placeholder': 'Account name',
          'secret': false
        },
        {'name': 'token', 'label': 'Token'},
        {'name': 'notes', 'label': 'Notes', 'optional': true},
      ],
    });
    final saved = <(String, Map<String, String>)>[];
    await _pumpCard(
      tester,
      T3TurnItemTile(
        item: item,
        onSaveSecretFields: (id, values) async => saved.add((id, values)),
      ),
    );
    final user = find.byKey(const ValueKey<String?>('user'));
    final token = find.byKey(const ValueKey<String?>('token'));
    expect(tester.widget<TextField>(user).obscureText, isFalse);
    expect(tester.widget<TextField>(user).decoration?.hintText, 'Account name');
    expect(tester.widget<TextField>(token).obscureText, isTrue);
    expect(find.text('Notes (optional)'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull);

    await tester.enterText(user, 'sample-user');
    await tester.enterText(token, 'sample-token');
    await tester.pump();
    await _tap(tester, find.text('Save'));
    expect(saved.single.$1, item.id);
    expect(saved.single.$2, {'user': 'sample-user', 'token': 'sample-token'});
  });

  T3TurnItem feedback(String status, {bool trace = true}) =>
      _item('feedback_request', {
        'preview': {
          'kind': 'bug',
          'subject': 'Editor loses focus',
          'expected': 'Keep focus',
          'actual': 'Focus moves',
          'workaround': 'Tap the editor',
        },
        'feedbackStatus': status,
        if (trace) 'conversationTrace': <String, Object?>{},
      });

  testWidgets('feedback sends with or without conversation and can be declined',
      (tester) async {
    final item = feedback('pending');
    final responses = <(String, bool, bool?)>[];
    await _pumpCard(
      tester,
      T3TurnItemTile(
        item: item,
        onRespondFeedback: (id, {required send, includeConversation}) async {
          responses.add((id, send, includeConversation));
        },
      ),
    );
    for (final label in [
      'Feedback request',
      'Kind: bug',
      'Subject: Editor loses focus',
      'Expected: Keep focus',
      'Actual: Focus moves',
      'Workaround: Tap the editor',
    ]) {
      expect(find.text(label), findsOneWidget);
    }
    await _tap(tester, find.text('Send'));
    await _tap(tester, find.text('Include conversation'));
    await _tap(tester, find.text('Send'));
    await _tap(tester, find.text('Decline'));
    expect(responses, [
      (item.id, true, false),
      (item.id, true, true),
      (item.id, false, null),
    ]);
  });

  testWidgets('feedback shows submission errors and enables retry',
      (tester) async {
    final item = feedback('pending', trace: false);
    final first = Completer<void>();
    final responses = <(String, bool, bool?)>[];
    await _pumpCard(
      tester,
      T3TurnItemTile(
        item: item,
        onRespondFeedback: (id, {required send, includeConversation}) async {
          responses.add((id, send, includeConversation));
          if (responses.length == 1) await first.future;
        },
      ),
    );
    expect(find.text('Include conversation'), findsNothing);
    await _tap(tester, find.text('Send'));
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull);
    expect(
        tester.widget<TextButton>(find.byType(TextButton)).onPressed, isNull);
    first.completeError(StateError('Feedback service unavailable'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Feedback service unavailable'), findsOneWidget);
    await _tap(tester, find.text('Send'));
    expect(responses, List.filled(2, (item.id, true, null)));
    expect(find.textContaining('Feedback service unavailable'), findsNothing);
  });

  testWidgets('terminal feedback shows its status without response controls',
      (tester) async {
    for (final (status, label) in [
      ('sent', 'Sent'),
      ('declined', 'Declined'),
      ('cancelled', 'Cancelled'),
    ]) {
      await _pumpCard(tester, T3TurnItemTile(item: feedback(status)));
      expect(find.widgetWithText(Chip, label), findsOneWidget);
      expect(find.text('Send'), findsNothing);
      expect(find.text('Decline'), findsNothing);
      expect(find.byType(CheckboxListTile), findsNothing);
    }
  });

  testWidgets(
      'link card opens pending requests and shows linked and failed states',
      (tester) async {
    var opens = 0;
    Future<void> pump(String status, Map<String, Object?> extra) => _pumpCard(
          tester,
          T3TurnItemTile(
            item: _item('link_request', {
              'reason': 'Access the remote workspace',
              'linkStatus': status,
              ...extra,
            }),
            onOpenWebUi: () => opens++,
          ),
        );
    await pump('pending', {
      'label': 'Link build environment',
      'url': 'https://example.test/link',
      'hint': 'Build machine',
      'requestedAccess': 'workspace',
    });
    for (final label in [
      'Link build environment',
      'Access the remote workspace',
      'https://example.test/link',
      'Build machine',
      'Requested access: workspace',
    ]) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.widgetWithText(Chip, 'Pending'), findsOneWidget);
    await _tap(tester, find.text('Open in T3 Web UI'));
    expect(opens, 1);

    await pump('linked', {'linkedLabel': 'Build host'});
    expect(find.text('Environment link request'), findsOneWidget);
    expect(find.widgetWithText(Chip, 'Build host'), findsOneWidget);
    expect(find.text('Open in T3 Web UI'), findsNothing);

    await pump('failed', {'failure': 'Environment unavailable'});
    expect(find.widgetWithText(Chip, 'Failed'), findsOneWidget);
    final error = find.text('Environment unavailable');
    expect(tester.widget<Text>(error).style?.color,
        Theme.of(tester.element(error)).colorScheme.error);
    expect(find.text('Open in T3 Web UI'), findsNothing);
  });

  testWidgets('handoff opens in Web UI and shows accepted and failure details',
      (tester) async {
    var opens = 0;
    Future<void> pump(String status, Map<String, Object?> extra) => _pumpCard(
          tester,
          T3TurnItemTile(
            item: _item('handoff_request', {
              'handoffStatus': status,
              ...extra,
            }),
            onOpenWebUi: () => opens++,
          ),
        );
    await pump('pending', {
      'title': 'Move the current thread',
      'continuationPrompt': 'Continue reviewing the tests',
    });
    expect(find.text('Move the current thread'), findsOneWidget);
    expect(_selectable('Continue reviewing the tests'), findsOneWidget);
    expect(find.widgetWithText(Chip, 'Pending'), findsOneWidget);
    await _tap(tester, find.text('Open in T3 Web UI'));
    expect(opens, 1);

    await pump('accepted', {'acceptedLabel': 'Desktop'});
    expect(find.text('Thread handoff request'), findsOneWidget);
    expect(find.widgetWithText(Chip, 'Desktop'), findsOneWidget);
    expect(find.text('Open in T3 Web UI'), findsNothing);

    await pump('cancelled', {'failure': 'Destination disconnected'});
    expect(find.widgetWithText(Chip, 'Cancelled'), findsOneWidget);
    final error = find.text('Destination disconnected');
    expect(tester.widget<Text>(error).style?.color,
        Theme.of(tester.element(error)).colorScheme.error);
    expect(find.text('Open in T3 Web UI'), findsNothing);
  });

  testWidgets('thread creation, fork and subagent actions open their targets', (
    tester,
  ) async {
    final fork = _item('fork', {
      'source': {'type': 'node'},
      'targetThreadId': 'fork-target',
    });
    final created = _item('thread_created', {
      'targetThreadId': 'created-target',
      'targetProviderInstanceId': 'codex',
      'targetModel': 'gpt-sol',
    });
    final subagent = _subagent({
      'childThreadId': 'subagent-target',
      'prompt': 'Review the release notes',
    });
    final opened = <String>[];
    Future<void> pump(T3TurnItem item) =>
        _pumpCard(tester, T3TurnItemTile(item: item, onOpenThread: opened.add));

    expect(T3TurnItemTile.groupedActivityLabel(fork), isNull);
    expect(T3TurnItemTile.groupedActivityLabel(created), isNull);
    expect(T3TurnItemTile.groupedActivityLabel(subagent), isNull);
    await pump(fork);
    expect(find.text('fork-target'), findsOneWidget);
    expect(find.byIcon(Icons.call_split), findsOneWidget);
    await _tap(tester, find.byTooltip('Open thread'));
    await pump(created);
    expect(find.text('created-target · gpt-sol'), findsOneWidget);
    expect(find.byIcon(Icons.forum_outlined), findsOneWidget);
    await _tap(tester, find.byTooltip('Open thread'));
    await pump(subagent);
    expect(find.byTooltip('Open child thread'), findsOneWidget);
    expect(find.text('Show details'), findsOneWidget);
    await _tap(tester, find.text('Subagent'));
    expect(opened, ['fork-target', 'created-target', 'subagent-target']);
    expect(_selectable('Thread subagent-target'), findsNothing);
    expect(find.text('Show details'), findsOneWidget);
  });

  testWidgets('subagent card restores fields from its projection record', (
    tester,
  ) async {
    final opened = <String>[];
    await _pumpCard(
      tester,
      T3TurnItemTile(
        item: _subagent({'title': '  '}),
        subagentRecord: const {
          'title': 'Review fixtures',
          'prompt': 'Prompt from the record',
          'result': 'Result from the record',
          'childThreadId': 'record-thread',
        },
        onOpenThread: opened.add,
      ),
    );

    expect(find.text('Review fixtures'), findsOneWidget);
    expect(find.text('Result from the record'), findsOneWidget);
    await _tap(tester, find.byTooltip('Open child thread'));
    expect(opened, ['record-thread']);

    await _tap(tester, find.text('Show details'));
    expect(_selectable('Prompt from the record'), findsOneWidget);
    expect(_selectable('Result from the record'), findsOneWidget);
    expect(_selectable('Thread record-thread'), findsOneWidget);
  });

  testWidgets('subagent card previews progress and scrolls full item details', (
    tester,
  ) async {
    final prompt = List.generate(40, (i) => 'Prompt line $i').join('\n');
    const progress = 'Read fixtures\nRun checks\nReport results';
    const result = 'The checks passed';
    final opened = <String>[];
    await _pumpCard(
      tester,
      T3TurnItemTile(
        item: _subagent({
          'title': 'Check fixtures',
          'childThreadId': 'item-thread',
          'prompt': prompt,
          'progress': progress,
          'result': result,
        }),
        subagentRecord: const {
          'title': 'Record title',
          'childThreadId': 'record-thread',
          'prompt': 'Record prompt',
          'result': 'Record result',
        },
        onOpenThread: opened.add,
      ),
    );

    expect(find.text('Check fixtures'), findsOneWidget);
    expect(find.text('Codex'), findsOneWidget);
    final preview = tester.widget<Text>(find.text(progress));
    expect(preview.maxLines, 2);
    expect(preview.overflow, TextOverflow.ellipsis);
    expect(_selectable(prompt), findsNothing);

    await _tap(tester, find.text(progress));
    expect(opened, ['item-thread']);
    final openButton = find.text('Open');
    await _tap(tester, openButton);
    expect(opened, ['item-thread', 'item-thread']);
    expect(find.text('Show details'), findsOneWidget);
    expect(_selectable(prompt), findsNothing);

    await _tap(tester, find.text('Show details'));
    final viewport = find.byType(SingleChildScrollView);
    expect(tester.getSize(viewport).height, 280);
    for (final detail in ['Thread item-thread', prompt, progress, result]) {
      expect(
        find.descendant(of: viewport, matching: _selectable(detail)),
        findsOneWidget,
      );
    }

    expect(openButton.hitTestable(), findsOneWidget);
    expect(find.text('Open child thread'), findsNothing);

    await _tap(tester, find.text('Hide details'));
    expect(viewport, findsNothing);
    expect(find.text(progress), findsOneWidget);
  });

  testWidgets('subagent card shows the indicator for each status', (
    tester,
  ) async {
    Future<void> pump(String status) async {
      final item = _subagent({'status': status});
      expect(T3TurnItemTile.groupedActivityLabel(item), isNull);
      await _pumpCard(tester, T3TurnItemTile(item: item));
      expect(find.text(status), findsOneWidget);
      expect(find.byTooltip('Open child thread'), findsNothing);
      expect(find.text('Open'), findsNothing);
    }

    final spinner = find.byType(CircularProgressIndicator);
    for (final status in ['pending', 'running', 'waiting']) {
      await pump(status);
      expect(tester.getSize(spinner), const Size.square(18));
      expect(tester.widget<CircularProgressIndicator>(spinner).strokeWidth, 2);
    }
    for (final (status, icon) in [
      ('failed', Icons.error_outline),
      ('completed', Icons.check_circle_outline),
      ('interrupted', Icons.stop_circle_outlined),
      ('cancelled', Icons.stop_circle_outlined),
      ('idle', Icons.hub_outlined),
    ]) {
      await pump(status);
      final indicator = find.byIcon(icon);
      expect(indicator, findsOneWidget);
      expect(spinner, findsNothing);
      if (status == 'failed') {
        expect(
          tester.widget<Icon>(indicator).color,
          Theme.of(tester.element(indicator)).colorScheme.error,
        );
      }
    }
  });

  testWidgets('completed plan can be implemented and retried after an error',
      (tester) async {
    final first = Completer<void>();
    final calls = <(String, String)>[];
    Future<void> implement(String threadId, String planId) async {
      calls.add((threadId, planId));
      if (calls.length == 1) await first.future;
    }

    await _pumpCard(
      tester,
      T3TurnItemTile(
        item: _item('proposed_plan',
            {...messages['proposed_plan']!, 'streaming': true}),
        onImplementPlan: implement,
      ),
    );
    expect(find.text('Implement plan'), findsNothing);
    final item = _item('proposed_plan', messages['proposed_plan']!);
    await _pumpCard(tester, T3TurnItemTile(item: item));
    expect(find.text('Implement plan'), findsNothing);
    await _pumpCard(
      tester,
      T3TurnItemTile(item: item, onImplementPlan: implement),
    );
    final button = find.text('Implement plan');
    final control = find.byWidgetPredicate((widget) => widget is FilledButton);
    await _tap(tester, button);
    expect(tester.widget<FilledButton>(control).onPressed, isNull);
    first.completeError(StateError('Plan dispatch unavailable'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Plan dispatch unavailable'), findsOneWidget);
    await _tap(tester, button);
    expect(calls, List.filled(2, ('thread-1', 'plan-1')));
    expect(find.textContaining('Plan dispatch unavailable'), findsNothing);
  });

  testWidgets('live command output follows expansion and running state',
      (tester) async {
    var cancellations = 0;
    final streams = <StreamController<T3CommandOutputFrame>>[];
    Stream<T3CommandOutputFrame> subscribe(String threadId, String itemId) {
      expect((threadId, itemId), ('thread-1', 'item-command_execution'));
      final controller = StreamController<T3CommandOutputFrame>(
        onCancel: () => cancellations++,
      );
      streams.add(controller);
      return controller.stream;
    }

    Future<void> pump(String status) => _pumpCard(
          tester,
          T3TurnItemTile(
            item: _item('command_execution', {
              'status': status,
              'input': 'echo hello',
              'output': 'Saved output',
            }),
            subscribeCommandOutput: subscribe,
          ),
        );
    Future<void> frame(String kind, String text,
        {bool truncated = false}) async {
      streams.last.add(T3CommandOutputFrame.fromJson({
        'kind': kind,
        'text': text,
        'truncated': truncated,
        'running': true,
      }));
      await tester.pump();
    }

    final header = find.text('Command execution');
    await pump('completed');
    await _tap(tester, header);
    expect(streams, isEmpty);
    expect(_selectable('Saved output'), findsOneWidget);
    await _tap(tester, header);
    await pump('running');
    expect(streams, isEmpty);
    await _tap(tester, header);
    expect(streams, hasLength(1));

    await frame('replace', 'Old live output');
    await frame('replace', 'Live output', truncated: true);
    await frame('append', '\nSecond line');
    expect(_selectable('Live output\nSecond line'), findsOneWidget);
    expect(_selectable('Old live output'), findsNothing);
    expect(_selectable('Saved output'), findsNothing);
    expect(find.text('[earlier output truncated]'), findsOneWidget);

    await frame('replace', 'Fresh snapshot');
    expect(find.text('[earlier output truncated]'), findsNothing);
    streams.last.addError(StateError('Lost connection'));
    await tester.pump();
    expect(find.textContaining('Lost connection'), findsOneWidget);
    await tester.tap(header);
    expect(cancellations, 1);
    await tester.pumpAndSettle();

    await _tap(tester, header);
    expect(streams, hasLength(2));
    expect(find.textContaining('Lost connection'), findsNothing);
    await pump('completed');
    expect(cancellations, 2);
    expect(streams, hasLength(2));

    await pump('running');
    expect(streams, hasLength(3));
    await _pumpCard(tester, const SizedBox.shrink());
    expect(cancellations, 3);
    await pump('running');
    expect(streams, hasLength(4));
    await _pumpCard(tester, const SizedBox.shrink());
    expect(cancellations, 4);
    for (final stream in streams) {
      unawaited(stream.close());
    }
    await tester.pump();
  });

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

  const todoSteps = [
    {'id': 'step-1', 'text': 'Run tests', 'status': 'completed'},
    {'id': 'step-2', 'text': 'Report results', 'status': 'pending'},
    {'id': 'step-3', 'text': 'Review output', 'status': 'running'},
  ];
  T3TurnItem todoList([Map<String, Object?> fields = const {}]) =>
      _item('todo_list', {'planId': 'plan-1', 'steps': todoSteps, ...fields});

  test('todo lists stay outside work groups for every item status', () {
    for (final status in [
      'pending',
      'running',
      'completed',
      'failed',
      'cancelled',
      'interrupted',
    ]) {
      expect(
        T3TurnItemTile.groupedActivityLabel(
          todoList({'status': status, 'title': 'Test checklist'}),
        ),
        isNull,
        reason: 'todo_list $status',
      );
    }
  });

  testWidgets('todo cards show checklist progress and steps by default',
      (tester) async {
    final item = todoList();
    await _pumpCard(tester, T3TurnItemTile(item: item));

    final card = find.byKey(ValueKey((item.threadId, item.id)));
    final theme = Theme.of(tester.element(card));
    final colors = theme.colorScheme;
    expect(
        find.descendant(of: card, matching: find.byType(Card)), findsOneWidget);
    expect(find.byType(ExpansionTile), findsNothing);
    expect(find.text('Todo list').hitTestable(), findsOneWidget);
    expect(find.byTooltip('Collapse todo list'), findsOneWidget);
    final checklist = tester.widget<Icon>(find.byIcon(Icons.checklist));
    expect(checklist.size, 18);
    expect(checklist.color, colors.primary);
    expect(tester.widget<Text>(find.text('1/3')).style?.color,
        colors.onSurfaceVariant);
    final progress = tester
        .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator));
    expect(progress.value, 1 / 3);
    expect(progress.minHeight, 2);

    for (final (text, status, data, color) in [
      ('Run tests', 'completed', Icons.check_circle_outline, colors.primary),
      ('Review output', 'running', Icons.pending_outlined, colors.tertiary),
      (
        'Report results',
        'pending',
        Icons.radio_button_unchecked,
        colors.onSurfaceVariant
      ),
    ]) {
      expect(find.text(text).hitTestable(), findsOneWidget);
      final icon = tester.widget<Icon>(find.byIcon(data).hitTestable());
      expect(icon.size, 18);
      expect(icon.semanticLabel, status);
      expect(icon.color, color);
    }
    final completedStyle = tester.widget<Text>(find.text('Run tests')).style!;
    expect(completedStyle.color, colors.onSurfaceVariant);
    expect(completedStyle.decoration, TextDecoration.lineThrough);
    expect(tester.widget<Text>(find.text('Review output')).style?.fontWeight,
        FontWeight.w600);
    expect(tester.widget<Text>(find.text('Report results')).style,
        theme.textTheme.bodyMedium);

    await _pumpCard(
      tester,
      T3TurnItemTile(
        item: todoList({
          'title': '  Release checklist  ',
          'explanation': 'Verify the release before publishing.',
        }),
      ),
    );
    expect(find.text('Release checklist').hitTestable(), findsOneWidget);
    expect(find.text('Verify the release before publishing.').hitTestable(),
        findsOneWidget);
  });

  testWidgets('todo cards collapse to a running or pending step preview',
      (tester) async {
    await _pumpCard(tester, T3TurnItemTile(item: todoList()));

    await _tap(tester, find.text('Todo list'));
    expect(find.byTooltip('Expand todo list'), findsOneWidget);
    expect(find.byType(SingleChildScrollView), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.text('Run tests'), findsNothing);
    expect(find.text('Report results'), findsNothing);
    final preview = tester.widget<Text>(find.text('Review output'));
    expect(preview.maxLines, 1);
    expect(preview.overflow, TextOverflow.ellipsis);

    await _pumpCard(
      tester,
      T3TurnItemTile(
        item: todoList({
          'steps': [
            ...todoSteps.take(2),
            {...todoSteps.last, 'status': 'completed'},
          ],
        }),
      ),
    );
    expect(find.text('Report results').hitTestable(), findsOneWidget);
    expect(find.text('Review output'), findsNothing);

    await _tap(tester, find.byTooltip('Expand todo list'));
    expect(find.byTooltip('Collapse todo list'), findsOneWidget);
    for (final step in todoSteps) {
      expect(find.text(step['text']!).hitTestable(), findsOneWidget);
    }
  });

  testWidgets('empty todo cards show an explanation or empty state',
      (tester) async {
    for (final (explanation, body) in [
      ('  ', 'No tasks'),
      ('Awaiting the next run.', 'Awaiting the next run.'),
    ]) {
      await _pumpCard(
        tester,
        T3TurnItemTile(
          item: todoList(
              {'title': '  ', 'steps': [], 'explanation': explanation}),
        ),
      );
      expect(find.text('Todo list').hitTestable(), findsOneWidget);
      expect(find.text(body).hitTestable(), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
    }
    expect(find.text('No tasks'), findsNothing);
  });

  testWidgets('long todo lists scroll within a bounded card', (tester) async {
    await _pumpCard(
      tester,
      T3TurnItemTile(
        item: todoList({
          'steps': [
            for (var i = 1; i <= 25; i++)
              {'id': 'step-$i', 'text': 'Task $i', 'status': 'pending'},
          ],
        }),
      ),
    );

    final viewport = find.byType(SingleChildScrollView);
    expect(tester.widget<SingleChildScrollView>(viewport).primary, isFalse);
    expect(tester.getSize(viewport).height, lessThanOrEqualTo(280));
    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: viewport, matching: find.byType(Scrollable)),
    );
    expect(scrollable.position.maxScrollExtent, greaterThan(0));
    scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.text('Task 25').hitTestable(), findsOneWidget);
    expect(find.text('Todo list').hitTestable(), findsOneWidget);
  });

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

  testWidgets(
      'resolved input uses recorded answers per question after runtime answers',
      (tester) async {
    final item = _item('user_input_request', {
      'requestId': 'input-1',
      'responseMode': 'message',
      'questions': [
        _singleQuestion,
        {..._singleQuestion, 'id': 'other'}
      ],
      'questionAnswer': {
        'requestId': 'input-1',
        'answers': {
          'speed': ['unit'],
          'other': ['Recorded response']
        },
      },
    }) as T3UserInputRequestItem;
    await _pumpCard(tester, T3UserInputCard(item: item));
    expect(find.text('Quick'), findsOneWidget);
    expect(find.text('Recorded response'), findsOneWidget);
    await _pumpCard(
        tester,
        T3UserInputCard(
          item: item,
          runtimeRequest:
              _request('input-1', 'user_input', status: 'resolved', response: {
            'answers': {
              'speed': ['Thorough']
            },
          }),
        ));
    expect(find.text('Thorough'), findsOneWidget);
    expect(find.text('Quick'), findsNothing);
    expect(find.text('Recorded response'), findsOneWidget);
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
