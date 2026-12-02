import 'dart:async';

import 'package:android_ssh_codex/src/t3/model/t3_queue_commands.dart';
import 'package:android_ssh_codex/src/t3/model/t3_server_config.dart';
import 'package:android_ssh_codex/src/t3/model/t3_shell_models.dart';
import 'package:android_ssh_codex/src/t3/model/t3_thread_models.dart';
import 'package:android_ssh_codex/src/t3/ui/widgets/t3_queue_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../state/t3_models_and_commands_test.dart'
    show modelSelection, timestamp;

const _queuedId = 'queued-1';
const _targetId = 'running-1';
const _prompt = 'Original prompt';

T3QueuedRunView _queuedRun({
  String id = _queuedId,
  String prompt = _prompt,
  int position = 1,
}) =>
    T3QueuedRunView(
      run: T3Run(
        id: id,
        threadId: 'thread-1',
        ordinal: position,
        status: T3RunStatus.queued,
        providerInstanceId: 'codex',
        modelSelection: T3ModelSelection.fromJson(modelSelection),
        queuePosition: position,
        requestedAt: DateTime.parse(timestamp),
      ),
      prompt: prompt,
      position: position,
    );

Future<void> _unused() async {}
Future<void> _unusedRun(String runId) async {}
Future<void> _unusedPair(String runId, String value) async {}

Future<void> _pumpPanel(
  WidgetTester tester, {
  List<T3QueuedRunView>? queuedRuns,
  String? activeRunningRunId = _targetId,
  bool queueHeld = false,
  bool enabled = true,
  Future<void> Function(String, String) onPromoteToSteer = _unusedPair,
  Future<void> Function(String, String) onEdit = _unusedPair,
  Future<void> Function(String) onCancel = _unusedRun,
  Future<void> Function() onResumeQueue = _unused,
}) =>
    tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: T3QueuePanel(
            queuedRuns: queuedRuns ?? [_queuedRun()],
            activeRunningRunId: activeRunningRunId,
            queueHeld: queueHeld,
            enabled: enabled,
            onPromoteToSteer: onPromoteToSteer,
            onEdit: onEdit,
            onCancel: onCancel,
            onResumeQueue: onResumeQueue,
          ),
        ),
      ),
    );

Finder _button(String label) => find.widgetWithText(TextButton, label);

void main() {
  testWidgets('an empty queue shrinks unless held, when it can be resumed',
      (tester) async {
    await _pumpPanel(tester, queuedRuns: []);
    final child = find.descendant(
      of: find.byType(T3QueuePanel),
      matching: find.byType(SizedBox),
    );
    expect(tester.getSize(child), Size.zero);
    expect(find.text('Resume queue'), findsNothing);

    var resumeCalls = 0;
    await _pumpPanel(
      tester,
      queuedRuns: [],
      queueHeld: true,
      onResumeQueue: () async => resumeCalls++,
    );
    expect(find.text('0 queued'), findsOneWidget);
    await tester.tap(_button('Resume queue'));
    await tester.pumpAndSettle();
    expect(resumeCalls, 1);
  });

  testWidgets('steer requires a running target and passes both run IDs',
      (tester) async {
    final steered = <(String, String)>[];
    Future<void> steer(String queuedRunId, String targetRunId) async {
      steered.add((queuedRunId, targetRunId));
    }

    await _pumpPanel(tester, activeRunningRunId: null, onPromoteToSteer: steer);
    expect(find.text('1 queued'), findsOneWidget);
    expect(find.text(_prompt), findsOneWidget);
    expect(tester.widget<TextButton>(_button('Steer now')).onPressed, isNull);
    expect(tester.widget<TextButton>(_button('Edit')).onPressed, isNotNull);
    expect(tester.widget<TextButton>(_button('Cancel')).onPressed, isNotNull);
    expect(find.text('Resume queue'), findsNothing);

    await _pumpPanel(tester, onPromoteToSteer: steer);
    await tester.tap(_button('Steer now'));
    await tester.pumpAndSettle();
    expect(steered, [(_queuedId, _targetId)]);
  });

  testWidgets('edit preloads the prompt and sends only a saved edit',
      (tester) async {
    final edits = <(String, String)>[];
    await _pumpPanel(
      tester,
      onEdit: (runId, text) async => edits.add((runId, text)),
    );

    final dialog = find.byType(AlertDialog);
    final field = find.descendant(of: dialog, matching: find.byType(TextField));
    await tester.tap(_button('Edit'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).controller!.text, _prompt);
    await tester.enterText(field, 'Discarded draft');
    await tester.tap(find.descendant(of: dialog, matching: _button('Cancel')));
    await tester.pumpAndSettle();
    expect(edits, isEmpty);

    await tester.tap(_button('Edit'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).controller!.text, _prompt);
    const draft = '  Revised prompt\nSecond line  ';
    await tester.enterText(field, draft);
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(dialog, findsNothing);
    expect(edits, [(_queuedId, draft)]);
  });

  testWidgets('all queue actions honor the enabled flag', (tester) async {
    await _pumpPanel(tester, queueHeld: true, enabled: false);
    for (final label in ['Steer now', 'Edit', 'Cancel', 'Resume queue']) {
      expect(tester.widget<TextButton>(_button(label)).onPressed, isNull);
    }
  });

  testWidgets('cancel locks all rows, reports errors inline, and allows retry',
      (tester) async {
    final pending = Completer<void>();
    final cancelledRuns = <String>[];
    await _pumpPanel(
      tester,
      queuedRuns: [_queuedRun(), _queuedRun(id: 'queued-2', position: 2)],
      queueHeld: true,
      onCancel: (runId) {
        cancelledRuns.add(runId);
        return cancelledRuns.length == 1 ? pending.future : Future.value();
      },
    );

    expect(find.text('2 queued'), findsOneWidget);
    await tester.tap(_button('Cancel').first);
    await tester.pump();
    expect(cancelledRuns, [_queuedId]);
    for (final label in ['Steer now', 'Edit', 'Cancel', 'Resume queue']) {
      final buttons = tester.widgetList<TextButton>(_button(label));
      expect(buttons, hasLength(label == 'Resume queue' ? 1 : 2));
      expect(buttons.every((button) => button.onPressed == null), isTrue);
    }

    pending.completeError(StateError('Server rejected the cancellation'));
    await tester.pumpAndSettle();
    final error = find.text(
      'Could not cancel queued run. Bad state: Server rejected the cancellation',
    );
    expect(error, findsOneWidget);
    expect(tester.widget<TextButton>(_button('Cancel').first).onPressed,
        isNotNull);
    expect(tester.widget<TextButton>(_button('Resume queue')).onPressed,
        isNotNull);

    await tester.tap(_button('Cancel').first);
    await tester.pumpAndSettle();
    expect(cancelledRuns, [_queuedId, _queuedId]);
    expect(error, findsNothing);
  });
}
