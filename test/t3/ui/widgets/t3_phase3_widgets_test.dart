import 'dart:async';

import 'package:android_ssh_codex/src/t3/model/t3_server_config.dart';
import 'package:android_ssh_codex/src/t3/model/t3_shell_models.dart';
import 'package:android_ssh_codex/src/t3/ui/widgets/t3_archived_threads_sheet.dart';
import 'package:android_ssh_codex/src/t3/ui/widgets/t3_diff_sheet.dart';
import 'package:android_ssh_codex/src/t3/ui/widgets/t3_project_editor_dialog.dart';
import 'package:android_ssh_codex/src/t3/ui/widgets/t3_secret_request_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _mount(WidgetTester tester, Widget widget) =>
    tester.pumpWidget(MaterialApp(home: Scaffold(body: widget)));

Finder _field(String label) => find.widgetWithText(TextField, label);

Finder _button<T extends ButtonStyleButton>(String label) =>
    find.ancestor(of: find.text(label), matching: find.bySubtype<T>());

bool _enabled(WidgetTester tester, Finder finder) =>
    tester.widget<ButtonStyleButton>(finder).onPressed != null;

Future<void> _enter(WidgetTester tester, String label, String value) async {
  await tester.enterText(_field(label), value);
  await tester.pump();
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Finder _archiveButton<T extends ButtonStyleButton>(String id, String label) =>
    find.descendant(of: find.byKey(ValueKey(id)), matching: _button<T>(label));

T3ThreadShell _archivedThread(
  String id,
  String title,
  int day, {
  String projectId = 'project',
}) {
  return T3ThreadShell(
    id: id,
    projectId: projectId,
    title: title,
    providerInstanceId: 'provider',
    modelSelection: T3ModelSelection(
      instanceId: 'provider',
      model: 'model-slug',
    ),
    runtimeMode: T3RuntimeMode.approvalRequired,
    interactionMode: T3InteractionMode.defaultMode,
    createdAt: DateTime.utc(2026, 1),
    updatedAt: DateTime.utc(2026, 1, day),
    archivedAt: DateTime.utc(2026, 1, 5),
  );
}

void main() {
  setUp(() {
    final view =
        TestWidgetsFlutterBinding.instance.platformDispatcher.views.first;
    view.physicalSize = const Size(360, 800);
    view.devicePixelRatio = 1;
    addTearDown(view.resetPhysicalSize);
    addTearDown(view.resetDevicePixelRatio);
  });

  group('T3SecretRequestCard', () {
    testWidgets('validates, masks and retries a single secret', (tester) async {
      final firstSave = Completer<void>();
      final values = <String>[];
      final openUris = <Uri>[];
      await _mount(
        tester,
        T3SecretRequestCard(
          label: 'Access token',
          reason: 'Sign in to the service',
          delivery: 'file',
          secretStatus: 'pending',
          url: 'https://example.test/signin',
          placeholder: 'Paste token',
          onOpenUrl: (uri) async => openUris.add(uri),
          onDecline: () async {},
          onSaveSingle: (value) {
            values.add(value);
            return values.length == 1 ? firstSave.future : Future<void>.value();
          },
        ),
      );
      final save = _button<FilledButton>('Save');
      final secret = _field('Secret');
      expect(find.text('Access token'), findsOneWidget);
      expect(find.text('Sign in to the service'), findsOneWidget);
      expect(
        find.text('Saved to owner-only file for shell commands'),
        findsOneWidget,
      );
      expect(
        tester.widget<TextField>(secret).decoration!.hintText,
        'Paste token',
      );
      expect(tester.widget<TextField>(secret).obscureText, isTrue);
      expect(tester.widget<TextField>(secret).autocorrect, isFalse);
      expect(tester.widget<TextField>(secret).enableSuggestions, isFalse);
      expect(_enabled(tester, save), isFalse);

      await _tap(tester, find.byTooltip('Show secret'));
      expect(tester.widget<TextField>(secret).obscureText, isFalse);
      await _tap(tester, find.byTooltip('Hide secret'));
      expect(tester.widget<TextField>(secret).obscureText, isTrue);
      await _enter(tester, 'Secret', '   ');
      expect(_enabled(tester, save), isFalse);
      await _enter(tester, 'Secret', '  token  ');
      await tester.tap(save);
      await tester.pump();

      expect(values, ['token']);
      expect(tester.widget<TextField>(secret).enabled, isFalse);
      expect(_enabled(tester, save), isFalse);
      expect(_enabled(tester, _button<TextButton>('Decline')), isFalse);
      expect(_enabled(tester, _button<TextButton>('Open page')), isFalse);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);

      firstSave.completeError(StateError('Service unavailable'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Service unavailable'), findsOneWidget);
      expect(tester.widget<TextField>(secret).controller!.text, '  token  ');
      expect(tester.widget<TextField>(secret).enabled, isTrue);
      await _tap(tester, save);
      expect(values, ['token', 'token']);
      expect(find.textContaining('Service unavailable'), findsNothing);
      await _tap(tester, _button<TextButton>('Open page'));
      expect(openUris, [Uri.parse('https://example.test/signin')]);
    });

    testWidgets('tracks named fields and omits blank optional values', (
      tester,
    ) async {
      final values = <Map<String, String>>[];
      const token = T3SecretFieldInput(name: 'token', label: 'Token');
      const username = T3SecretFieldInput(
        name: 'username',
        label: 'Username',
        secret: false,
      );
      const note = T3SecretFieldInput(
        name: 'note',
        label: 'Note',
        placeholder: 'Extra details',
        secret: false,
        optional: true,
      );

      Widget card(List<T3SecretFieldInput> fields) => T3SecretRequestCard(
            label: 'Credentials',
            reason: 'Connect an account',
            secretStatus: 'pending',
            fields: fields,
            onSaveFields: (fields) async => values.add(fields),
          );

      final save = _button<FilledButton>('Save');
      await _mount(tester, card([token, username, note]));
      expect(tester.widget<TextField>(_field('Token')).obscureText, isTrue);
      expect(tester.widget<TextField>(_field('Username')).obscureText, isFalse);
      expect(
        tester
            .widget<TextField>(_field('Note (optional)'))
            .decoration!
            .hintText,
        'Extra details',
      );
      await _enter(tester, 'Token', ' first ');
      await _enter(tester, 'Note (optional)', '  ');
      expect(_enabled(tester, save), isFalse);
      await _enter(tester, 'Username', ' person ');
      await _tap(tester, save);
      expect(values.single, {'token': 'first', 'username': 'person'});

      const account = T3SecretFieldInput(name: 'account', label: 'Account');
      await _mount(tester, card([note, account, token]));
      expect(find.text('Username'), findsNothing);
      expect(
        tester.widget<TextField>(_field('Account')).controller!.text,
        isEmpty,
      );
      expect(
        tester.widget<TextField>(_field('Token')).controller!.text,
        ' first ',
      );
      expect(_enabled(tester, save), isFalse);
      await _enter(tester, 'Account', ' work ');
      await _enter(tester, 'Note (optional)', ' setup ');
      await _tap(tester, save);
      expect(values.last, {
        'note': 'setup',
        'account': 'work',
        'token': 'first',
      });
    });

    testWidgets('accepts only HTTP(S) with a host and surfaces action errors', (
      tester,
    ) async {
      var openAttempts = 0;
      var declines = 0;
      Widget card(String url) => T3SecretRequestCard(
            label: 'Access token',
            reason: 'Sign in',
            secretStatus: 'pending',
            url: url,
            onOpenUrl: (uri) async {
              expect(uri, Uri.parse('http://example.test'));
              if (++openAttempts == 1) throw StateError('Could not reach page');
            },
            onDecline: () async {
              if (++declines == 1) throw StateError('Decline failed');
            },
          );

      for (final url in [
        'javascript:alert(1)',
        'file:///tmp/login',
        'https:///missing-host',
        'https://[invalid',
        '//example.test',
      ]) {
        await _mount(tester, card(url));
        expect(find.text('Open page'), findsNothing, reason: url);
      }

      await _mount(tester, card('http://example.test'));
      final open = _button<TextButton>('Open page');
      final decline = _button<TextButton>('Decline');
      await _tap(tester, open);
      expect(find.textContaining('Could not reach page'), findsOneWidget);
      await _tap(tester, open);
      expect(openAttempts, 2);
      expect(find.textContaining('Could not reach page'), findsNothing);
      await _enter(tester, 'Secret', 'text');
      expect(_enabled(tester, _button<FilledButton>('Save')), isFalse);
      await _tap(tester, decline);
      expect(find.textContaining('Decline failed'), findsOneWidget);
      await _tap(tester, decline);
      expect(declines, 2);
      expect(find.textContaining('Decline failed'), findsNothing);
    });

    testWidgets('shows read-only summaries and clears resolved inputs', (
      tester,
    ) async {
      Widget card(String status) => T3SecretRequestCard(
            label: 'Access token',
            reason: 'Sign in',
            secretStatus: status,
            url: 'https://example.test',
            onOpenUrl: (_) async {},
            onSaveSingle: (_) async {},
            onDecline: () async {},
          );
      await _mount(tester, card('pending'));
      await _enter(tester, 'Secret', 'old token');
      for (final (status, badge) in [
        ('saved', 'Saved'),
        ('declined', 'Declined'),
        ('cancelled', 'Cancelled'),
      ]) {
        await _mount(tester, card(status));
        expect(find.text('Access token'), findsOneWidget);
        expect(find.text('Sign in'), findsOneWidget);
        expect(find.widgetWithText(Chip, badge), findsOneWidget);
        expect(find.byType(TextField), findsNothing);
        expect(find.bySubtype<ButtonStyleButton>(), findsNothing);
      }
      await _mount(tester, card('pending'));
      expect(
        tester.widget<TextField>(_field('Secret')).controller!.text,
        isEmpty,
      );
    });
  });

  group('T3DiffSheet', () {
    testWidgets('loads, selects and copies the visible repository diff', (
      tester,
    ) async {
      final load = Completer<T3DiffViewData>();
      const repo =
          'diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -1 +1 @@\n-old\n+new\n';
      String? copied;
      var failCopy = true;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          if (failCopy) throw PlatformException(code: 'clipboard unavailable');
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );

      await _mount(
        tester,
        T3DiffSheet(
          threadTitle: 'Changes',
          loadDiff: ({required ignoreWhitespace}) => load.future,
        ),
      );
      expect(find.text('Diff · Changes'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      load.complete(
        const T3DiffViewData(
          diff: '+thread',
          repositories: [
            T3RepoDiffViewData(name: 'App', relativePath: 'app', diff: repo),
            T3RepoDiffViewData(name: 'Docs', relativePath: 'docs', diff: ''),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('+thread'), findsOneWidget);
      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Thread'))
            .selected,
        isTrue,
      );
      await _tap(tester, find.text('App'));
      TextStyle lineStyle(String text) => tester
          .widget<SelectableText>(find.widgetWithText(SelectableText, text))
          .style!;
      final addition = lineStyle('+new');
      final deletion = lineStyle('-old');
      final header = lineStyle('+++ b/x');
      final hunk = lineStyle('@@ -1 +1 @@');
      expect(addition.fontFamily, 'monospace');
      expect(addition.color, isNot(deletion.color));
      expect(addition.color, isNot(header.color));
      expect(hunk.color, isNot(header.color));
      await _tap(tester, find.byTooltip('Copy'));
      expect(find.textContaining('clipboard unavailable'), findsOneWidget);
      failCopy = false;
      await _tap(tester, find.byTooltip('Copy'));
      expect(copied, repo);
      expect(find.text('Diff copied'), findsOneWidget);
      expect(find.textContaining('clipboard unavailable'), findsNothing);
      await _tap(tester, find.text('Docs'));
      expect(find.text('No changes'), findsOneWidget);
      final copy = find.byWidgetPredicate(
        (widget) => widget is IconButton && widget.tooltip == 'Copy',
      );
      expect(tester.widget<IconButton>(copy).onPressed, isNull);
    });

    testWidgets('shows load errors and retries with the selected filter', (
      tester,
    ) async {
      final filters = <bool>[];
      await _mount(
        tester,
        T3DiffSheet(
          threadTitle: 'Changes',
          loadDiff: ({required ignoreWhitespace}) async {
            filters.add(ignoreWhitespace);
            if (filters.length == 2) throw StateError('Network unavailable');
            return const T3DiffViewData(diff: '');
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('No changes'), findsOneWidget);
      await _tap(tester, find.text('Ignore whitespace'));
      expect(find.textContaining('Network unavailable'), findsOneWidget);
      await _tap(tester, find.text('Retry'));
      expect(filters, [false, true, true]);
      expect(find.text('No changes'), findsOneWidget);
    });

    testWidgets('keeps the newest result over stale successes and errors', (
      tester,
    ) async {
      final loads = <Completer<T3DiffViewData>>[];
      final filters = <bool>[];
      await _mount(
        tester,
        T3DiffSheet(
          threadTitle: 'Changes',
          loadDiff: ({required ignoreWhitespace}) {
            filters.add(ignoreWhitespace);
            final load = Completer<T3DiffViewData>();
            loads.add(load);
            return load.future;
          },
        ),
      );
      final toggle = find.text('Ignore whitespace');
      await tester.tap(toggle);
      await tester.pump();
      await tester.tap(toggle);
      await tester.pump();
      expect(filters, [false, true, false]);
      loads[2].complete(const T3DiffViewData(diff: '+latest'));
      await tester.pumpAndSettle();
      loads[1].completeError(StateError('Stale failure'));
      loads[0].complete(const T3DiffViewData(diff: '+stale'));
      await tester.pumpAndSettle();
      expect(find.text('+latest'), findsOneWidget);
      expect(find.text('+stale'), findsNothing);
      expect(find.textContaining('Stale failure'), findsNothing);
    });

    testWidgets('selects the first repository when the thread diff is empty', (
      tester,
    ) async {
      await _mount(
        tester,
        T3DiffSheet(
          threadTitle: 'Changes',
          loadDiff: ({required ignoreWhitespace}) async => const T3DiffViewData(
            diff: '',
            repositories: [
              T3RepoDiffViewData(
                name: 'Repo',
                relativePath: 'repo',
                diff: '+repo',
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Thread'), findsNothing);
      expect(find.text('+repo'), findsOneWidget);
      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Repo'))
            .selected,
        isTrue,
      );
    });
  });

  group('T3ArchivedThreadsSheet', () {
    testWidgets('shows a load error, retries and refreshes', (tester) async {
      final firstLoad = Completer<T3ArchivedThreadsData>();
      var loads = 0;
      await _mount(
        tester,
        T3ArchivedThreadsSheet(
          loadArchived: () async {
            if (++loads == 1) return firstLoad.future;
            return const T3ArchivedThreadsData(projects: [], threads: []);
          },
          onUnarchive: (_) async {},
          onDelete: (_) async {},
        ),
      );
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      firstLoad.completeError(StateError('Archive load failed'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Archive load failed'), findsOneWidget);
      await _tap(tester, find.text('Retry'));
      expect(find.text('No archived threads'), findsOneWidget);
      await _tap(tester, find.byTooltip('Refresh'));
      expect(loads, 3);
    });

    testWidgets('sorts, labels and independently disables busy threads', (
      tester,
    ) async {
      final unarchive = Completer<void>();
      final unarchived = <String>[];
      final older = _archivedThread(
        'older',
        'Older thread',
        2,
        projectId: 'unknown',
      );
      final newer = _archivedThread('newer', 'Newer thread', 3);
      await _mount(
        tester,
        T3ArchivedThreadsSheet(
          loadArchived: () async => T3ArchivedThreadsData(
            projects: const [
              T3ProjectShell(
                id: 'project',
                title: 'Workspace',
                workspaceRoot: '/work',
                defaultModelSelection: null,
              ),
            ],
            threads: List.unmodifiable([older, newer]),
          ),
          onUnarchive: (id) {
            unarchived.add(id);
            return unarchive.future;
          },
          onDelete: (_) async {},
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.text('Newer thread')).dy,
        lessThan(tester.getTopLeft(find.text('Older thread')).dy),
      );
      expect(find.text('Workspace'), findsOneWidget);
      expect(find.text('model-slug'), findsNWidgets(2));
      final newerUnarchive = _archiveButton<OutlinedButton>(
        'newer',
        'Unarchive',
      );
      await tester.tap(newerUnarchive);
      await tester.pump();
      expect(unarchived, ['newer']);
      expect(_enabled(tester, newerUnarchive), isFalse);
      expect(
        _enabled(tester, _archiveButton<TextButton>('newer', 'Delete')),
        isFalse,
      );
      expect(
        _enabled(tester, _archiveButton<OutlinedButton>('older', 'Unarchive')),
        isTrue,
      );
      expect(
        _enabled(tester, _archiveButton<TextButton>('older', 'Delete')),
        isTrue,
      );
      unarchive.complete();
      await tester.pumpAndSettle();
      expect(find.text('Newer thread'), findsNothing);
      expect(find.text('Older thread'), findsOneWidget);
    });

    testWidgets('confirms deletion and keeps failed actions retryable', (
      tester,
    ) async {
      var unarchiveAttempts = 0;
      final deleted = <String>[];
      await _mount(
        tester,
        T3ArchivedThreadsSheet(
          loadArchived: () async => T3ArchivedThreadsData(
            projects: const [],
            threads: [_archivedThread('archived', 'Archived item', 1)],
          ),
          onUnarchive: (_) async {
            unarchiveAttempts++;
            throw StateError('Unarchive failed');
          },
          onDelete: (id) async {
            deleted.add(id);
            if (deleted.length == 1) throw StateError('Delete failed');
          },
        ),
      );
      await tester.pumpAndSettle();
      final unarchive = _archiveButton<OutlinedButton>('archived', 'Unarchive');
      final delete = _archiveButton<TextButton>('archived', 'Delete');
      final confirmDelete = _button<FilledButton>('Delete');
      await _tap(tester, unarchive);
      expect(unarchiveAttempts, 1);
      expect(find.textContaining('Unarchive failed'), findsOneWidget);
      expect(_enabled(tester, unarchive), isTrue);

      await _tap(tester, delete);
      expect(find.text('Delete thread permanently?'), findsOneWidget);
      expect(deleted, isEmpty);
      await _tap(tester, find.text('Cancel'));
      expect(deleted, isEmpty);
      await _tap(tester, delete);
      await _tap(tester, confirmDelete);
      expect(deleted, ['archived']);
      expect(find.textContaining('Delete failed'), findsOneWidget);
      expect(find.text('Archived item'), findsOneWidget);
      expect(_enabled(tester, delete), isTrue);

      await _tap(tester, delete);
      await _tap(tester, confirmDelete);
      expect(deleted, ['archived', 'archived']);
      expect(find.text('No archived threads'), findsOneWidget);
      expect(find.textContaining('Delete failed'), findsNothing);
    });
  });

  group('T3ProjectEditorDialog', () {
    testWidgets('creates a named folder and trims the name', (tester) async {
      final result = await _openDialog(
        tester,
        T3ProjectEditorDialog.showCreate,
      );
      final create = _button<FilledButton>('Create');
      expect(_enabled(tester, create), isFalse);
      expect(_field('Remote folder path'), findsNothing);
      await _enter(tester, 'Project name', '   ');
      expect(_enabled(tester, create), isFalse);
      await _enter(tester, 'Project name', '  My project  ');
      await _tap(tester, create);

      final draft = (await result.future)!;
      expect(draft.mode, T3ProjectCreateMode.newFolder);
      expect(draft.title, 'My project');
      expect(draft.workspaceRoot, isNull);
      expect(draft.createWorkspaceRootIfMissing, isFalse);
    });

    testWidgets('validates the existing remote path and returns the checkbox', (
      tester,
    ) async {
      final result = await _openDialog(
        tester,
        T3ProjectEditorDialog.showCreate,
      );
      await _tap(tester, find.text('Existing folder'));
      final create = _button<FilledButton>('Create');
      await _enter(tester, 'Title', '  Remote project  ');
      await _enter(tester, 'Remote folder path', '   ');
      expect(_enabled(tester, create), isFalse);
      await _enter(tester, 'Remote folder path', 'relative/folder');
      expect(_enabled(tester, create), isFalse);
      expect(find.text('Enter an absolute path.'), findsOneWidget);
      await _enter(tester, 'Remote folder path', '  /srv/project  ');
      await _tap(tester, find.text('Create folder if missing'));
      await _tap(tester, create);

      final draft = (await result.future)!;
      expect(draft.mode, T3ProjectCreateMode.existingPath);
      expect(draft.title, 'Remote project');
      expect(draft.workspaceRoot, '/srv/project');
      expect(draft.createWorkspaceRootIfMissing, isTrue);
    });

    testWidgets('prefills rename, validates and trims, and supports cancel', (
      tester,
    ) async {
      Future<String?> showRename(BuildContext context) =>
          T3ProjectEditorDialog.showRename(context, initialTitle: 'Old title');
      final result = await _openDialog(tester, showRename);
      final save = _button<FilledButton>('Save');
      expect(
        tester.widget<TextField>(_field('Title')).controller!.text,
        'Old title',
      );
      await _enter(tester, 'Title', ' ');
      expect(_enabled(tester, save), isFalse);
      await _enter(tester, 'Title', ' New title ');
      await _tap(tester, save);
      expect(await result.future, 'New title');

      final cancelled = await _openDialog(tester, showRename);
      await _tap(tester, find.text('Cancel'));
      expect(await cancelled.future, isNull);
    });
  });
}

Future<Completer<T?>> _openDialog<T>(
  WidgetTester tester,
  Future<T?> Function(BuildContext) show,
) async {
  final result = Completer<T?>();
  await _mount(
    tester,
    Builder(
      builder: (context) => TextButton(
        onPressed: () async => result.complete(await show(context)),
        child: const Text('Open editor'),
      ),
    ),
  );
  await _tap(tester, find.text('Open editor'));
  return result;
}
