import 'package:android_ssh_codex/src/t3/model/t3_server_config.dart';
import 'package:android_ssh_codex/src/t3/ui/widgets/t3_model_picker_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('a missing agent stays selected until an explicit switch',
      (tester) async {
    final selection = T3ModelSelection(
      instanceId: 'claudeAgent_retired',
      model: 'saved-model',
      options: [T3OptionSelection(id: 'legacy', value: true)],
    );
    final picker = await _open(tester, selection, [_codex('codex')]);

    expect(_dropdown(tester, 0).value, isNull);
    expect(find.text('claudeAgent_retired'), findsOneWidget);
    expect(find.text('saved-model'), findsOneWidget);
    await _tap(tester, find.text('Apply'));
    expect(picker.result?.modelSelection.toJson(), selection.toJson());

    await _tap(tester, find.text('Open picker'));
    await _chooseAgent(tester, 'Codex');
    await _tap(tester, find.text('Apply'));
    expect(picker.result?.modelSelection.instanceId, 'codex');
    expect(picker.result?.modelSelection.model, 'primary');
  });

  testWidgets('single-agent apply preserves saved model options and modes',
      (tester) async {
    final selection = T3ModelSelection(
      instanceId: 'codex',
      model: 'primary',
      options: [T3OptionSelection(id: 'legacy', value: 'keep-this')],
    );
    final picker = await _open(
      tester,
      selection,
      [_codex('codex', showInteractionModeToggle: false)],
      runtime: T3RuntimeMode.fullAccess,
      interaction: T3InteractionMode.plan,
    );

    expect(_dropdown(tester, 0).value, 'codex');
    expect(_dropdown(tester, 0).onChanged, isNull);
    expect(find.text('Deep'), findsOneWidget);
    expect(find.text('Full access'), findsOneWidget);
    await _tap(tester, find.text('Apply'));
    expect(picker.result?.modelSelection.toJson(), selection.toJson());
    expect(picker.result?.runtimeMode, T3RuntimeMode.fullAccess);
    expect(picker.result?.interactionMode, T3InteractionMode.plan);
  });

  testWidgets('same-driver agents select distinct models on a narrow screen',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final picker = await _open(
      tester,
      T3ModelSelection(instanceId: 'codex', model: 'primary'),
      [_codex('codex'), _codex('codex_work', slug: 'work-model')],
    );
    expect(find.text('Codex (codex)'), findsOneWidget);
    await _chooseAgent(tester, 'Codex (codex_work)');
    expect(_dropdown(tester, 0).value, 'codex_work');
    expect(_dropdown(tester, 1).value, 'work-model');
    expect(find.text('Work model'), findsOneWidget);
    await _tap(tester, find.text('Cancel'));
    expect(picker.result, isNull);

    await _tap(tester, find.text('Open picker'));
    expect(_dropdown(tester, 0).value, 'codex');
    await _chooseAgent(tester, 'Codex (codex_work)');
    await _tap(tester, find.text('Apply'));
    expect(picker.result?.modelSelection.toJson(), {
      'instanceId': 'codex_work',
      'model': 'work-model',
      'options': [
        {'id': 'effort', 'value': 'deep'},
      ],
    });
    expect(tester.takeException(), isNull);
  });

  testWidgets('picker preserves an unlisted model with an available agent',
      (tester) async {
    final selection = T3ModelSelection(instanceId: 'codex', model: 'archived');
    final picker = await _open(tester, selection, [_codex('codex')]);

    expect(_dropdown(tester, 0).value, 'codex');
    expect(_dropdown(tester, 1).value, isNull);
    expect(find.text('archived'), findsOneWidget);
    await _tap(tester, find.text('Apply'));
    expect(picker.result?.modelSelection.toJson(), selection.toJson());
  });
}

class _PickerResult {
  T3ModelPickerResult? result;
}

Future<_PickerResult> _open(
  WidgetTester tester,
  T3ModelSelection selection,
  List<T3Provider> providers, {
  T3RuntimeMode runtime = T3RuntimeMode.approvalRequired,
  T3InteractionMode interaction = T3InteractionMode.defaultMode,
}) async {
  final picker = _PickerResult();
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              picker.result = await showModalBottomSheet<T3ModelPickerResult>(
                context: context,
                isScrollControlled: true,
                builder: (_) => T3ModelPickerSheet(
                  providers: providers,
                  currentSelection: selection,
                  currentRuntimeMode: runtime,
                  currentInteractionMode: interaction,
                ),
              );
            },
            child: const Text('Open picker'),
          ),
        ),
      ),
    ),
  );
  await _tap(tester, find.text('Open picker'));
  return picker;
}

DropdownButton<String> _dropdown(WidgetTester tester, int index) =>
    tester.widget(find.byType(DropdownButton<String>).at(index));

Future<void> _chooseAgent(WidgetTester tester, String label) async {
  await _tap(tester, find.byType(DropdownButton<String>).first);
  await _tap(tester, find.text(label).hitTestable().last);
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

T3Provider _codex(
  String instanceId, {
  String slug = 'primary',
  bool showInteractionModeToggle = true,
}) =>
    T3Provider(
      instanceId: instanceId,
      driver: 'codex',
      displayName: 'Codex',
      installed: true,
      enabled: true,
      status: 'ready',
      supportedRuntimeModes: const [T3RuntimeMode.approvalRequired],
      showInteractionModeToggle: showInteractionModeToggle,
      models: [
        T3ProviderModel(
          slug: slug,
          name: slug == 'primary' ? 'Primary model' : 'Work model',
          options: [
            T3ProviderOptionDescriptor.fromJson({
              'id': 'effort',
              'label': 'Effort',
              'type': 'select',
              'currentValue': 'deep',
              'options': [
                {'id': 'light', 'label': 'Light'},
                {'id': 'deep', 'label': 'Deep'},
              ],
            }),
          ],
        ),
      ],
    );
