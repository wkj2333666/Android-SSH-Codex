import 'package:android_ssh_codex/src/ui/widgets/markdown_content.dart';
import 'package:android_ssh_codex/src/ui/widgets/t3_thread_link_scope.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _render(
  WidgetTester tester,
  String text, {
  Future<void> Function(BuildContext, T3ThreadLinkTarget)? onOpen,
}) {
  final markdown = MarkdownContent(text: text);
  return tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: onOpen == null
            ? markdown
            : T3ThreadLinkScope(onOpen: onOpen, child: markdown),
      ),
    ),
  );
}

void main() {
  const threadId = 'thread:delegated-task:command%3Amcp%3A123';
  const v2Link = 't3-thread://v2/env-1/$threadId';

  test('parses T3 thread links with exact IDs and optional suffixes', () {
    const target = (environmentId: 'env-1', threadId: threadId);
    expect(parseT3ThreadUri(v2Link), target);
    expect(parseT3ThreadUri('T3-Thread://v2/env-1/$threadId'), target);
    expect(parseT3ThreadUri('$v2Link?source=/chat#fragment'), target);
    expect(parseT3ThreadUri('$v2Link#fragment?source=/chat'), target);
    expect(parseT3ThreadUri('t3-thread://$threadId?source=chat'), (
      environmentId: null,
      threadId: threadId,
    ));
  });

  test('rejects malformed T3 thread links', () {
    for (final link in [
      'https://v2/env-1/thread-1',
      't3-thread:/thread-1',
      't3-thread://',
      't3-thread://v2',
      't3-thread://v2/',
      't3-thread://v2/env-1',
      't3-thread://v2/env-1/',
      't3-thread://v2//thread-1',
      't3-thread:///thread-1',
      't3-thread://v2/env-1/thread-1/extra',
      't3-thread://v2/env-1/thread-1/',
      't3-thread://v3/env-1/thread-1',
      't3-thread://thread-1/',
      ' $v2Link',
      '$v2Link#fragment with spaces',
      't3-thread://v2/env-1/thread\t1',
      't3-thread://v2/env-1/thread\u00a01',
      't3-thread://v2/env-1/thread\u00001',
      't3-thread://v2/env-1/thread\u007f1',
    ]) {
      expect(parseT3ThreadUri(link), isNull, reason: link);
    }
  });

  test('extracts T3 links in first-seen order with their exact IDs', () {
    final links = extractT3ThreadLinks(
      [
        '[First]($v2Link)',
        '[Second](T3-THREAD://v2/env-2/$threadId)',
        '[Duplicate]($v2Link?source=chat#fragment)',
        '[Legacy](t3-thread://$threadId)',
        '[   ](t3-thread://thread-2)',
      ].join('\n'),
    );

    expect(links, [
      (label: 'First', target: (environmentId: 'env-1', threadId: threadId)),
      (label: 'Second', target: (environmentId: 'env-2', threadId: threadId)),
      (label: 'Legacy', target: (environmentId: null, threadId: threadId)),
      (label: 'thread-2', target: (environmentId: null, threadId: 'thread-2')),
    ]);
  });

  test('unescapes punctuation and trims T3 link labels', () {
    final links = extractT3ThreadLinks(
      r'[  GPT-6.3-Astra Audit: Module Claims #2/#3 \& Proposals  ]'
      '($v2Link)\n'
      r'[\[brackets\] \\ \* \_ \`](t3-thread://thread-2)',
    );

    expect(links.map((link) => link.label), [
      'GPT-6.3-Astra Audit: Module Claims #2/#3 & Proposals',
      r'[brackets] \ * _ `',
    ]);
  });

  test('ignores malformed T3 links and other destinations', () {
    expect(
      extractT3ThreadLinks('''
[Empty](t3-thread://)
[Missing thread](t3-thread://v2/env-1/)
[Missing environment](t3-thread://v2//thread-1)
[Extra segment](t3-thread://v2/env-1/thread-1/extra)
[Whitespace](t3-thread://v2/env-1/thread 1)
[Web](https://example.com)
'''),
      isEmpty,
    );
  });

  testWidgets('opens the exact delegated thread from a Markdown link', (
    tester,
  ) async {
    final opened = <T3ThreadLinkTarget>[];
    await _render(
      tester,
      '[W14]($v2Link)',
      onOpen: (_, target) async {
        opened.add(target);
      },
    );

    await tester.tap(find.text('W14'));
    await tester.pumpAndSettle();

    expect(opened, [(environmentId: 'env-1', threadId: threadId)]);
  });

  testWidgets('shows an error for a malformed T3 link inside the scope', (
    tester,
  ) async {
    await _render(
      tester,
      '[Broken](t3-thread://v2/)',
      onOpen: (_, __) async => fail('Opened a malformed T3 thread link'),
    );

    await tester.tap(find.text('Broken'));
    await tester.pumpAndSettle();

    expect(find.byType(SnackBar), findsOneWidget);
    expect(find.text('Invalid T3 thread link.'), findsOneWidget);
  });

  testWidgets('uses the web link fallback outside the scope', (tester) async {
    await _render(tester, '[W14]($v2Link)');

    await tester.tap(find.text('W14'));
    await tester.pumpAndSettle();

    expect(
      find.text('Only HTTP and HTTPS links can be opened.'),
      findsOneWidget,
    );
  });
}
