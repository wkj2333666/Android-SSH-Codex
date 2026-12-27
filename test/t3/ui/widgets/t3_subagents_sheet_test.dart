import 'dart:async';

import 'package:android_ssh_codex/src/t3/ui/widgets/t3_provider_badge.dart';
import 'package:android_ssh_codex/src/t3/ui/widgets/t3_subagents_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _completed = T3SubagentSummary(
  threadId: 'completed-thread',
  title: 'Completed agent',
  status: 'completed',
  isActive: false,
  providerInstanceId: 'codex',
);

const _review = T3SubagentSummary(
  threadId: 'child-42',
  title: 'Review agent',
  status: 'failed',
  isActive: false,
  providerInstanceId: 'claudeAgent',
  model: 'sonnet',
);

Future<void> _showSheet(WidgetTester tester, T3SubagentsSheet sheet) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => unawaited(
              showModalBottomSheet<void>(
                context: context,
                isScrollControlled: true,
                sheetAnimationStyle: AnimationStyle.noAnimation,
                builder: (_) => sheet,
              ),
            ),
            child: const Text('Show sheet'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Show sheet'));
  await tester.pump();
}

IconButton _refreshButton(WidgetTester tester) =>
    tester.widget<IconButton>(find.widgetWithIcon(IconButton, Icons.refresh));

ListTile _row(WidgetTester tester, String title) =>
    tester.widget<ListTile>(find.widgetWithText(ListTile, title));

void main() {
  testWidgets('loads and sorts active, newer, then alphabetical rows', (
    tester,
  ) async {
    final load = Completer<List<T3SubagentSummary>>();
    final updatedAt = DateTime.utc(2026, 12, 26);
    final newer = T3SubagentSummary(
      threadId: 'newer-thread',
      title: 'Newly completed agent',
      status: 'completed',
      isActive: false,
      providerInstanceId: 'codex',
      updatedAt: updatedAt,
    );
    final earlierTitle = T3SubagentSummary(
      threadId: 'earlier-title-thread',
      title: 'Another completed agent',
      status: 'completed',
      isActive: false,
      providerInstanceId: 'codex',
      updatedAt: updatedAt,
    );
    final running = T3SubagentSummary(
      threadId: 'running-thread',
      title: 'Running agent',
      status: 'running',
      isActive: true,
      providerInstanceId: 'claudeAgent',
      model: 'sonnet',
      updatedAt: DateTime.utc(2026, 12, 25),
      resultPreview: 'Checking rendering',
    );
    await _showSheet(
      tester,
      T3SubagentsSheet(
        loadSubagents: () => load.future,
        onSelectThread: (_) async {},
        activeThreadId: running.threadId,
      ),
    );

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(_refreshButton(tester).onPressed, isNull);

    load.complete([_completed, newer, running, earlierTitle]);
    await tester.pump();

    expect(
      tester
          .widgetList<ListTile>(find.byType(ListTile))
          .map((tile) => (tile.title! as Text).data),
      [running.title, earlierTitle.title, newer.title, _completed.title],
    );
    final runningRow = find.widgetWithText(ListTile, running.title);
    final provider = find.descendant(
      of: runningRow,
      matching: find.byType(T3ProviderBadge),
    );
    expect(
      tester.widget<T3ProviderBadge>(provider).providerInstanceId,
      running.providerInstanceId,
    );
    expect(_row(tester, running.title).selected, isTrue);
    expect(find.text('4'), findsOneWidget);
    expect(find.text('sonnet'), findsOneWidget);
    expect(find.text('running'), findsOneWidget);
    expect(tester.widget<Text>(find.text('Checking rendering')).maxLines, 2);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byIcon(Icons.check_circle_outline), findsNWidgets(3));
    expect(_refreshButton(tester).onPressed, isNotNull);
  });

  testWidgets('shows the empty state after a successful empty load', (
    tester,
  ) async {
    var loadCount = 0;
    await _showSheet(
      tester,
      T3SubagentsSheet(
        loadSubagents: () async {
          loadCount++;
          return [];
        },
        onSelectThread: (_) async {},
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('No subagents in this thread'), findsOneWidget);
    expect(find.byType(Badge), findsNothing);
    expect(_refreshButton(tester).onPressed, isNotNull);
    await tester.tap(find.byTooltip('Refresh'));
    await tester.pumpAndSettle();

    expect(loadCount, 2);
    expect(find.text('No subagents in this thread'), findsOneWidget);
  });

  testWidgets('retries an initial load failure with an empty list', (
    tester,
  ) async {
    var loadCount = 0;
    await _showSheet(
      tester,
      T3SubagentsSheet(
        loadSubagents: () async {
          if (++loadCount == 1) throw StateError('Connection lost');
          return [_completed];
        },
        onSelectThread: (_) async {},
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('Connection lost'), findsOneWidget);
    expect(find.byType(ListTile), findsNothing);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();

    expect(loadCount, 2);
    expect(find.text(_completed.title), findsOneWidget);
    expect(find.textContaining('Connection lost'), findsNothing);
    expect(find.text('Retry'), findsNothing);
  });

  testWidgets('shows cached rows during refresh and retries inline', (
    tester,
  ) async {
    final initialLoad = Completer<List<T3SubagentSummary>>();
    final retry = Completer<List<T3SubagentSummary>>();
    var loadCount = 0;
    const refreshed = T3SubagentSummary(
      threadId: 'failed-thread',
      title: 'Failed agent',
      status: 'failed',
      isActive: false,
      providerInstanceId: 'codex',
    );
    await _showSheet(
      tester,
      T3SubagentsSheet(
        initialSubagents: const [_completed],
        loadSubagents: () =>
            ++loadCount == 1 ? initialLoad.future : retry.future,
        onSelectThread: (_) async {},
      ),
    );

    expect(find.text(_completed.title), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(_refreshButton(tester).onPressed, isNull);

    initialLoad.completeError(StateError('Refresh failed'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Refresh failed'), findsOneWidget);
    expect(_row(tester, _completed.title).onTap, isNotNull);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(find.text(_completed.title), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);

    retry.complete([refreshed]);
    await tester.pumpAndSettle();

    expect(loadCount, 2);
    expect(find.text(refreshed.title), findsOneWidget);
    expect(find.byIcon(Icons.error_outline), findsOneWidget);
    expect(find.text(_completed.title), findsNothing);
    expect(find.text('Retry'), findsNothing);
  });

  testWidgets('opens the tapped thread and closes the sheet on success', (
    tester,
  ) async {
    final open = Completer<void>();
    final opened = <String>[];
    await _showSheet(
      tester,
      T3SubagentsSheet(
        loadSubagents: () async => [_completed],
        onSelectThread: (threadId) {
          opened.add(threadId);
          return open.future;
        },
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(_completed.title));
    await tester.pump();

    expect(opened, [_completed.threadId]);
    expect(find.byType(T3SubagentsSheet), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(_row(tester, _completed.title).onTap, isNull);
    expect(_refreshButton(tester).onPressed, isNull);

    open.complete();
    await tester.pumpAndSettle();

    expect(find.byType(T3SubagentsSheet), findsNothing);
    expect(find.text('Show sheet'), findsOneWidget);
  });

  testWidgets('opens a cached row while the initial load is pending', (
    tester,
  ) async {
    final load = Completer<List<T3SubagentSummary>>();
    final open = Completer<void>();
    final opened = <String>[];
    await _showSheet(
      tester,
      T3SubagentsSheet(
        initialSubagents: const [_completed, _review],
        loadSubagents: () => load.future,
        onSelectThread: (threadId) {
          opened.add(threadId);
          return open.future;
        },
      ),
    );

    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    await tester.tap(find.text(_completed.title));
    expect(opened, [_completed.threadId]);
    await tester.pump();

    expect(find.byType(T3SubagentsSheet), findsOneWidget);
    expect(_row(tester, _review.title).onTap, isNull);
    await tester.tap(find.text(_review.title));
    expect(opened, [_completed.threadId]);

    open.complete();
    await tester.pumpAndSettle();

    expect(find.byType(T3SubagentsSheet), findsNothing);
    expect(load.isCompleted, isFalse);
    load.complete([_completed, _review]);
    await tester.pump();
  });

  testWidgets('filters subagents by title, model, provider, status and ID', (
    tester,
  ) async {
    await _showSheet(
      tester,
      T3SubagentsSheet(
        loadSubagents: () async => [_completed, _review],
        onSelectThread: (_) async {},
      ),
    );
    await tester.pumpAndSettle();

    final search = find.byKey(const Key('t3-subagents-search'));
    expect(find.byType(ListTile), findsNWidgets(2));
    expect(find.byTooltip('Clear filter'), findsNothing);

    for (final query in [
      'REVIEW',
      'SONNET',
      'CLAUDEAGENT',
      'FAILED',
      'CHILD',
    ]) {
      await tester.enterText(search, query);
      await tester.pump();

      expect(find.text(_review.title), findsOneWidget, reason: query);
      expect(find.text(_completed.title), findsNothing, reason: query);
    }

    await tester.enterText(search, 'no-such-agent');
    await tester.pump();

    expect(find.text('No matching subagents'), findsOneWidget);
    expect(find.byType(ListTile), findsNothing);
    await tester.tap(find.byTooltip('Clear filter'));
    await tester.pump();

    expect(tester.widget<TextField>(search).controller!.text, isEmpty);
    expect(find.byType(ListTile), findsNWidgets(2));
    expect(find.text('No matching subagents'), findsNothing);
    expect(find.byTooltip('Clear filter'), findsNothing);
  });

  testWidgets('keeps the sheet open on selection failure and allows retry', (
    tester,
  ) async {
    final opened = <String>[];
    await _showSheet(
      tester,
      T3SubagentsSheet(
        loadSubagents: () async => [_completed],
        onSelectThread: (threadId) async {
          opened.add(threadId);
          if (opened.length == 1) throw StateError('Thread unavailable');
        },
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(_completed.title));
    await tester.pumpAndSettle();

    expect(find.byType(T3SubagentsSheet), findsOneWidget);
    expect(find.textContaining('Thread unavailable'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(_refreshButton(tester).onPressed, isNotNull);
    await tester.tap(find.text(_completed.title));
    await tester.pumpAndSettle();

    expect(opened, [_completed.threadId, _completed.threadId]);
    expect(find.byType(T3SubagentsSheet), findsNothing);
  });
}
