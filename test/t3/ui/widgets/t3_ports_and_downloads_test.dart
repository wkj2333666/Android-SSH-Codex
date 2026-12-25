import 'dart:async';
import 'dart:io';

import 'package:android_ssh_codex/src/ports/port_forward.dart';
import 'package:android_ssh_codex/src/ports/port_forward_manager.dart';
import 'package:android_ssh_codex/src/t3/ui/widgets/t3_downloads_sheet.dart';
import 'package:android_ssh_codex/src/t3/ui/widgets/t3_port_forwards_sheet.dart';
import 'package:android_ssh_codex/src/transport/download_queue.dart';
import 'package:android_ssh_codex/src/transport/file_download.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _showSheet(WidgetTester tester, Widget sheet) async {
  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: Builder(
        builder: (context) => TextButton(
          onPressed: () => unawaited(showModalBottomSheet<void>(
            context: context,
            isScrollControlled: true,
            builder: (_) => sheet,
          )),
          child: const Text('Show sheet'),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('Show sheet'));
  await tester.pumpAndSettle();
}

Finder _field(String label) => find.widgetWithText(TextFormField, label);

Future<void> _tap(WidgetTester tester, String text) async {
  await tester.tap(find.text(text));
  await tester.pumpAndSettle();
}

Future<PortForwardChannel> _unexpectedChannel(String host, int port) async {
  throw StateError('Unexpected socket connection to $host:$port');
}

void main() {
  group('T3PortForwardsSheet', () {
    testWidgets('adds, toggles, edits and deletes host-scoped rules offline',
        (tester) async {
      final manager = PortForwardManager();
      addTearDown(manager.dispose);
      await manager.upsert(PortForwardRule(
        id: 'other-rule',
        hostId: 'other',
        label: 'Other host rule',
        remoteHost: 'localhost',
        remotePort: 3000,
      ));
      await _showSheet(
        tester,
        T3PortForwardsSheet(
          manager: manager,
          hostId: 'dev',
          hostLabel: 'Dev host',
          connected: false,
          onOpenUrl: (_) async {},
        ),
      );
      expect(find.text('Port forwards · Dev host'), findsOneWidget);
      expect(find.text('SSH disconnected'), findsOneWidget);
      expect(find.text('No forwarding rules for this host.'), findsOneWidget);
      expect(find.text('Other host rule'), findsNothing);
      expect(find.text('Discover ports'), findsNothing);

      await _tap(tester, 'Add rule');
      await tester.enterText(_field('Remote port'), '3000');
      await tester.enterText(_field('Label (optional)'), 'Dev server');
      await _tap(tester, 'Save');

      final rule = manager.forHost('dev').single;
      expect(rule.enabled, isTrue);
      expect(rule.localPort, 0);
      expect(find.text('Dev server'), findsOneWidget);
      expect(find.text('127.0.0.1:3000 → Auto'), findsOneWidget);
      expect(
          find.text('Waiting for SSH · 0 active connections'), findsOneWidget);
      expect(
        tester
            .widget<TextButton>(
                find.widgetWithText(TextButton, 'Open HTTP URL'))
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, 'Copy address'))
            .onPressed,
        isNull,
      );

      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(manager.forHost('dev').single.enabled, isFalse);
      expect(find.text('Stopped · 0 active connections'), findsOneWidget);

      await _tap(tester, 'Edit');
      await tester.enterText(_field('Remote host'), 'service.internal');
      await tester.enterText(_field('Remote port'), '4000');
      await tester.enterText(_field('Local port (0 = Auto)'), '4001');
      await tester.enterText(_field('Label (optional)'), 'Build server');
      await _tap(tester, 'Save');

      final updated = manager.forHost('dev').single;
      expect(updated.id, rule.id);
      expect(updated.enabled, isFalse);
      expect(find.text('Build server'), findsOneWidget);
      expect(
          find.text('service.internal:4000 → 127.0.0.1:4001'), findsOneWidget);

      await _tap(tester, 'Delete');
      await _tap(tester, 'Cancel');
      expect(manager.forHost('dev'), hasLength(1));
      await _tap(tester, 'Delete');
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();
      expect(manager.forHost('dev'), isEmpty);
      expect(manager.forHost('other').single.id, 'other-rule');
    });

    testWidgets('shows field validation and duplicate errors', (tester) async {
      final manager = PortForwardManager();
      addTearDown(manager.dispose);
      await manager.upsert(PortForwardRule(
        id: 'saved',
        hostId: 'dev',
        remoteHost: 'localhost',
        remotePort: 3000,
      ));
      await _showSheet(
        tester,
        T3PortForwardsSheet(
          manager: manager,
          hostId: 'dev',
          hostLabel: 'Dev host',
          connected: false,
          onOpenUrl: (_) async {},
        ),
      );

      await _tap(tester, 'Add rule');
      await tester.enterText(_field('Remote host'), 'http://localhost');
      await tester.enterText(_field('Remote port'), '0');
      await tester.enterText(_field('Local port (0 = Auto)'), '65536');
      await _tap(tester, 'Save');
      expect(find.textContaining('Enter an IP address or hostname'),
          findsOneWidget);
      expect(find.text('Enter a port from 1 to 65535.'), findsOneWidget);
      expect(find.text('Enter 0 for Auto or a port from 1 to 65535.'),
          findsOneWidget);
      expect(manager.rules, hasLength(1));

      await tester.enterText(_field('Remote host'), 'localhost');
      await tester.enterText(_field('Remote port'), '3000');
      await tester.enterText(_field('Local port (0 = Auto)'), '3001');
      await _tap(tester, 'Save');
      expect(find.text('Add forwarding rule'), findsNothing);
      expect(
        find.textContaining(
            'This remote target already has a forwarding rule.'),
        findsOneWidget,
      );
      expect(manager.rules.single.id, 'saved');
    });

    testWidgets(
        'discovers listeners, prefills a new rule and shows discovery errors',
        (tester) async {
      final manager = PortForwardManager();
      addTearDown(manager.dispose);
      var discoveryCalls = 0;
      await _showSheet(
        tester,
        T3PortForwardsSheet(
          manager: manager,
          hostId: 'dev',
          hostLabel: 'Dev host',
          connected: true,
          onOpenUrl: (_) async {},
          onDiscoverPorts: () async {
            if (++discoveryCalls == 1) {
              return const [DiscoveredPort('::1', 8787)];
            }
            throw StateError('ss and netstat are unavailable');
          },
        ),
      );

      await _tap(tester, 'Discover ports');
      await _tap(tester, '[::1]:8787');
      expect(tester.widget<TextFormField>(_field('Remote host')).initialValue,
          '::1');
      expect(tester.widget<TextFormField>(_field('Remote port')).initialValue,
          '8787');
      expect(
          tester
              .widget<TextFormField>(_field('Local port (0 = Auto)'))
              .initialValue,
          '0');
      await _tap(tester, 'Save');
      final rule = manager.forHost('dev').single;
      expect(rule.remoteHost, '::1');
      expect(rule.remotePort, 8787);
      expect(rule.localPort, 0);

      await _tap(tester, 'Discover ports');
      expect(discoveryCalls, 2);
      expect(find.textContaining('ss and netstat are unavailable'),
          findsOneWidget);
    });

    testWidgets(
        'copies and opens an active loopback port and reports open failure',
        (tester) async {
      final manager = PortForwardManager();
      addTearDown(manager.dispose);
      await manager.upsert(PortForwardRule(
        id: 'live',
        hostId: 'dev',
        remoteHost: 'localhost',
        remotePort: 80,
        scheme: 'https',
      ));
      await tester.runAsync(() => manager.attach('dev', _unexpectedChannel));
      addTearDown(() => manager.detach());
      final localPort = manager.stateFor('live').localPort!;
      final address = '127.0.0.1:$localPort';
      final copied = <String>[];
      final opened = <Uri>[];
      await _showSheet(
        tester,
        T3PortForwardsSheet(
          manager: manager,
          hostId: 'dev',
          hostLabel: 'Dev host',
          connected: true,
          onCopyAddress: (address) async => copied.add(address),
          onOpenUrl: (uri) async {
            opened.add(uri);
            if (opened.length == 2) throw StateError('Browser unavailable');
          },
        ),
      );

      expect(find.text('127.0.0.1:80 → $address'), findsOneWidget);
      expect(find.text('Listening · 0 active connections'), findsOneWidget);
      await _tap(tester, 'Copy address');
      expect(copied, [address]);
      await _tap(tester, 'Open HTTP URL');
      expect(opened, [Uri.parse('http://$address/')]);
      await _tap(tester, 'Open HTTP URL');
      expect(find.textContaining('Browser unavailable'), findsOneWidget);
    });

    testWidgets('uses the system clipboard when a copy callback is omitted',
        (tester) async {
      final manager = PortForwardManager();
      addTearDown(manager.dispose);
      await manager.upsert(PortForwardRule(
        id: 'live',
        hostId: 'dev',
        remoteHost: 'localhost',
        remotePort: 80,
      ));
      await tester.runAsync(() => manager.attach('dev', _unexpectedChannel));
      addTearDown(() => manager.detach());
      final calls = <MethodCall>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') calls.add(call);
        return null;
      });
      addTearDown(() =>
          messenger.setMockMethodCallHandler(SystemChannels.platform, null));

      await _showSheet(
        tester,
        T3PortForwardsSheet(
          manager: manager,
          hostId: 'dev',
          hostLabel: 'Dev host',
          connected: true,
          onOpenUrl: (_) async {},
        ),
      );

      await _tap(tester, 'Copy address');
      expect(calls.single.arguments, {
        'text': '127.0.0.1:${manager.stateFor('live').localPort}',
      });
    });

    testWidgets('shows errors reported by individual forwarding rules',
        (tester) async {
      late PortForwardManager manager;
      await tester.runAsync(() async {
        manager = PortForwardManager();
        addTearDown(manager.dispose);
        final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        try {
          await manager.attach('dev', _unexpectedChannel);
          await manager.upsert(PortForwardRule(
            id: 'blocked',
            hostId: 'dev',
            remoteHost: 'localhost',
            remotePort: 80,
            localPort: socket.port,
          ));
        } finally {
          await socket.close();
        }
      });
      addTearDown(() => manager.detach());
      final state = manager.stateFor('blocked');
      expect(state.listening, isFalse);
      expect(state.error, isNotNull);

      await _showSheet(
        tester,
        T3PortForwardsSheet(
          manager: manager,
          hostId: 'dev',
          hostLabel: 'Dev host',
          connected: true,
          onOpenUrl: (_) async {},
        ),
      );
      expect(find.text('Forwarding failed · 0 active connections'),
          findsOneWidget);
      expect(find.text(state.error!), findsOneWidget);
    });
  });

  group('T3DownloadsSheet', () {
    testWidgets('shows and opens the current location from the header', (
      tester,
    ) async {
      final queue = DownloadQueue(
        (_, __, ___) async => (name: '', uri: null),
        onChanged: () {},
      );
      addTearDown(queue.dispose);
      var opens = 0;
      await _showSheet(
        tester,
        T3DownloadsSheet(
          queue: queue,
          onOpenDownload: (_) async {},
          location: 'Downloads/RemoteT3/Work',
          onOpenFolder: () async {
            if (++opens == 2) throw StateError('File manager unavailable');
          },
          onChangeFolder: null,
        ),
      );

      expect(find.text('Save to: Downloads/RemoteT3/Work'), findsOneWidget);
      expect(find.text('Change'), findsNothing);
      final open = find.byTooltip('Open downloads folder');
      await tester.tap(open);
      await tester.pumpAndSettle();
      expect(opens, 1);
      await tester.tap(open);
      await tester.pumpAndSettle();
      expect(opens, 2);
      expect(find.textContaining('File manager unavailable'), findsOneWidget);
    });

    testWidgets('previews, validates and changes the download subfolder', (
      tester,
    ) async {
      final queue = DownloadQueue(
        (_, __, ___) async => (name: '', uri: null),
        onChanged: () {},
      );
      addTearDown(queue.dispose);
      final changes = <String>[];
      await _showSheet(
        tester,
        T3DownloadsSheet(
          queue: queue,
          onOpenDownload: (_) async {},
          location: 'Downloads/RemoteT3',
          downloadFolder: 'RemoteT3',
          onChangeFolder: (folder) async {
            changes.add(folder);
            if (folder == 'Unavailable') {
              throw StateError('Storage is unavailable');
            }
          },
        ),
      );

      await _tap(tester, 'Change');
      final field = _field('Subfolder');
      final save = find.widgetWithText(FilledButton, 'Save');
      expect(tester.widget<TextFormField>(field).initialValue, 'RemoteT3');
      expect(find.text('Downloads/RemoteT3'), findsOneWidget);

      await tester.enterText(field, '../Work');
      await tester.pumpAndSettle();
      expect(find.text('Invalid download folder'), findsOneWidget);
      expect(tester.widget<FilledButton>(save).onPressed, isNull);
      expect(changes, isEmpty);

      await tester.enterText(field, 'Unavailable');
      await tester.pumpAndSettle();
      await _tap(tester, 'Save');
      expect(find.textContaining('Storage is unavailable'), findsOneWidget);
      expect(find.text('Change download folder'), findsOneWidget);
      expect(find.text('Save to: Downloads/RemoteT3'), findsOneWidget);

      await tester.enterText(field, ' RemoteT3/Work ');
      await tester.pumpAndSettle();
      expect(find.text('Downloads/RemoteT3/Work'), findsOneWidget);
      await _tap(tester, 'Save');
      expect(changes, ['Unavailable', 'RemoteT3/Work']);
      expect(find.text('Save to: Downloads/RemoteT3/Work'), findsOneWidget);

      await _tap(tester, 'Change');
      expect(tester.widget<TextFormField>(field).initialValue, 'RemoteT3/Work');
      await tester.enterText(field, '');
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Downloads'),
        ),
        findsOneWidget,
      );
      await _tap(tester, 'Cancel');
      expect(find.text('Save to: Downloads/RemoteT3/Work'), findsOneWidget);
      expect(changes, ['Unavailable', 'RemoteT3/Work']);

      await _tap(tester, 'Change');
      await tester.enterText(field, '');
      await tester.pumpAndSettle();
      await _tap(tester, 'Save');
      expect(changes, ['Unavailable', 'RemoteT3/Work', '']);
      expect(find.text('Save to: Downloads'), findsOneWidget);
    });

    testWidgets('uses native download storage for the default folder actions', (
      tester,
    ) async {
      final previousFolder = PublicDownloadStorage.folder;
      PublicDownloadStorage.configureFolder(
        PublicDownloadStorage.defaultT3Folder,
      );
      addTearDown(() => PublicDownloadStorage.configureFolder(previousFolder));
      final calls = <MethodCall>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(PublicDownloadStorage.channel, (
        call,
      ) async {
        calls.add(call);
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          PublicDownloadStorage.channel,
          null,
        ),
      );
      final queue = DownloadQueue(
        (_, __, ___) async => (name: '', uri: null),
        onChanged: () {},
      );
      addTearDown(queue.dispose);
      await _showSheet(
        tester,
        T3DownloadsSheet(queue: queue, onOpenDownload: (_) async {}),
      );
      expect(find.text('Save to: Downloads/RemoteT3'), findsOneWidget);
      await _tap(tester, 'Change');
      await tester.enterText(_field('Subfolder'), 'Builds');
      await tester.pumpAndSettle();
      await _tap(tester, 'Save');
      expect(find.text('Save to: Downloads/Builds'), findsOneWidget);
      await tester.tap(find.byTooltip('Open downloads folder'));
      await tester.pumpAndSettle();
      expect(calls.map((call) => call.method), ['setFolder', 'openFolder']);
      expect(calls.map((call) => call.arguments), [
        {'folder': 'Builds'},
        {'folder': 'Builds'},
      ]);
    });

    testWidgets('tracks progress, cancels, retries, saves and opens a download',
        (tester) async {
      var attempts = 0;
      late Completer<SavedDownload> result;
      late void Function(DownloadProgress) update;
      final queue = DownloadQueue((entry, cancellation, progress) {
        attempts++;
        update = progress;
        result = Completer<SavedDownload>();
        return cancellation.wait(result.future);
      }, onChanged: () {});
      addTearDown(queue.dispose);
      final opened = <DownloadEntry>[];
      var openedFolders = 0;
      await _showSheet(
        tester,
        T3DownloadsSheet(
          queue: queue,
          onOpenFolder: () async => openedFolders++,
          onOpenDownload: (entry) async {
            opened.add(entry);
            if (opened.length == 2) {
              throw StateError('No app can open this file');
            }
          },
        ),
      );
      expect(find.text('No downloads yet'), findsOneWidget);
      expect(find.text('Clear finished'), findsNothing);

      queue.enqueue('dev', '/tmp/out.zip', 'Dev host');
      final entry = queue.entries.single;
      await tester.pump();
      final row = find.byKey(ObjectKey(entry));
      Finder within(Finder child) => find.descendant(of: row, matching: child);
      final progressBar = within(find.byType(LinearProgressIndicator));
      expect(within(find.text('out.zip')), findsOneWidget);
      expect(within(find.text('Dev host')), findsOneWidget);
      expect(within(find.widgetWithText(Chip, 'Transferring')), findsOneWidget);
      expect(within(find.text('0 B')), findsOneWidget);
      expect(tester.widget<LinearProgressIndicator>(progressBar).value, isNull);

      update(const DownloadProgress(25, 100));
      await tester.pump();
      expect(within(find.text('25 B / 100 B')), findsOneWidget);
      expect(tester.widget<LinearProgressIndicator>(progressBar).value, 0.25);

      queue.enqueue('dev', '/tmp/queued.txt', 'Dev host');
      final queued = find.byKey(ObjectKey(queue.entries.first));
      await tester.pump();
      expect(find.widgetWithText(Chip, 'Queued'), findsOneWidget);
      expect(
        tester
            .widget<LinearProgressIndicator>(find.descendant(
              of: queued,
              matching: find.byType(LinearProgressIndicator),
            ))
            .value,
        isNull,
      );
      await tester
          .tap(find.descendant(of: queued, matching: find.text('Cancel')));
      await tester.pump();
      expect(find.widgetWithText(Chip, 'Cancelled'), findsOneWidget);
      await tester.tap(within(find.text('Cancel')));
      await tester.pumpAndSettle();
      expect(within(find.widgetWithText(Chip, 'Cancelled')), findsOneWidget);
      expect(progressBar, findsNothing);
      expect(within(find.text('Show folder')), findsNothing);

      await tester.tap(within(find.text('Retry')));
      await tester.pump();
      expect(attempts, 2);
      expect(within(find.widgetWithText(Chip, 'Transferring')), findsOneWidget);
      update(const DownloadProgress(100, 100, saving: true));
      await tester.pump();
      expect(within(find.widgetWithText(Chip, 'Saving')), findsOneWidget);
      expect(tester.widget<LinearProgressIndicator>(progressBar).value, 1);
      expect(within(find.text('Cancel')), findsNothing);

      result.complete((name: 'out (1).zip', uri: 'content://downloads/1'));
      await tester.pumpAndSettle();
      expect(within(find.text('out (1).zip')), findsOneWidget);
      expect(within(find.widgetWithText(Chip, 'Completed')), findsOneWidget);
      expect(progressBar, findsNothing);
      await tester.tap(within(find.text('Show folder')));
      await tester.pumpAndSettle();
      expect(openedFolders, 1);
      await _tap(tester, 'Open');
      expect(opened, [entry]);
      await _tap(tester, 'Open');
      expect(find.textContaining('No app can open this file'), findsOneWidget);
      await _tap(tester, 'Clear finished');
      expect(queue.entries, isEmpty);
      expect(find.text('No downloads yet'), findsOneWidget);
    });

    testWidgets(
        'shows transfer failures and clears finished entries around a retry',
        (tester) async {
      final pending = Completer<SavedDownload>();
      final attempts = <String>[];
      final queue = DownloadQueue((entry, cancellation, _) async {
        attempts.add(entry.name);
        if (attempts.length <= 2) {
          throw const FileDownloadException('Remote permission denied');
        }
        return cancellation.wait(pending.future);
      }, onChanged: () {});
      addTearDown(queue.dispose);
      await _showSheet(
        tester,
        T3DownloadsSheet(queue: queue, onOpenDownload: (_) async {}),
      );

      queue.enqueue('dev', '/tmp/failed.txt', 'Dev host');
      queue.enqueue('dev', '/tmp/retry.txt', 'Dev host');
      await tester.pumpAndSettle();
      expect(find.widgetWithText(Chip, 'Failed'), findsNWidgets(2));
      expect(find.text('Remote permission denied'), findsNWidgets(2));
      final retry = queue.entries.first;
      final row = find.byKey(ObjectKey(retry));
      await tester.tap(find.descendant(of: row, matching: find.text('Retry')));
      await tester.pump();
      expect(attempts, ['failed.txt', 'retry.txt', 'retry.txt']);
      expect(find.widgetWithText(Chip, 'Transferring'), findsOneWidget);

      await tester.tap(find.text('Clear finished'));
      await tester.pump();
      expect(queue.entries, [retry]);
      expect(find.text('failed.txt'), findsNothing);
      expect(find.text('Clear finished'), findsNothing);
      pending.complete((name: 'retry.txt', uri: null));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(Chip, 'Completed'), findsOneWidget);
    });
  });
}
