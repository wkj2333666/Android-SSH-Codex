import 'package:android_ssh_codex/src/transport/download_queue.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  final calls = <MethodCall>[];

  setUp(() {
    calls.clear();
    PublicDownloadStorage.configureFolder(
      PublicDownloadStorage.defaultCodexFolder,
    );
    messenger.setMockMethodCallHandler(PublicDownloadStorage.channel, (
      call,
    ) async {
      calls.add(call);
      return switch (call.method) {
        'publish' => {'name': 'report.pdf', 'uri': 'content://downloads/1'},
        'setFolder' => 'Downloads/${call.arguments['folder']}',
        _ => null,
      };
    });
  });

  tearDown(() {
    PublicDownloadStorage.configureFolder(
      PublicDownloadStorage.defaultCodexFolder,
    );
    messenger.setMockMethodCallHandler(PublicDownloadStorage.channel, null);
  });

  test('normalizes the root, single and nested folder names', () {
    expect(PublicDownloadStorage.normalizeFolder(''), '');
    expect(PublicDownloadStorage.normalizeFolder(' \t '), '');
    expect(PublicDownloadStorage.normalizeFolder('\uFEFFRemoteT3\u0085'),
        'RemoteT3');
    expect(PublicDownloadStorage.normalizeFolder(' RemoteT3 '), 'RemoteT3');
    expect(
      PublicDownloadStorage.normalizeFolder(' RemoteT3/Work files '),
      'RemoteT3/Work files',
    );
    expect(PublicDownloadStorage.normalizeFolder('a' * 80), 'a' * 80);
    expect(PublicDownloadStorage.locationFor(''), 'Downloads');
  });

  test(
    'rejects traversal, empty segments, forbidden characters and long paths',
    () {
      for (final folder in [
        '..',
        '.',
        'work/../reports',
        'work/./reports',
        '/work',
        'work/',
        'work//reports',
        'a:b',
        'a*b',
        'a?b',
        r'a\b',
        'a"b',
        'a<b',
        'a>b',
        'a|b',
        'a\x00b',
        'a\x1fb',
        '\x1fwork',
        'a\x7fb',
        'a\x85b',
        'a' * 81,
      ]) {
        expect(
          () => PublicDownloadStorage.normalizeFolder(folder),
          throwsArgumentError,
          reason: 'Invalid folder: $folder',
        );
      }
    },
  );

  test('preserves the default Codex location and method arguments', () async {
    expect(PublicDownloadStorage.location, 'Downloads/RemoteCodex');
    expect(PublicDownloadStorage.currentLocation, 'Downloads/RemoteCodex');
    expect(
      await PublicDownloadStorage.save('/cache/payload.bin', 'report.pdf'),
      (name: 'report.pdf', uri: 'content://downloads/1'),
    );
    await PublicDownloadStorage.showFolder();
    expect(calls.map((call) => call.method), ['publish', 'openFolder']);
    expect(calls.first.arguments, {
      'path': '/cache/payload.bin',
      'name': 'report.pdf',
    });
    expect(calls.last.arguments, isNull);
  });

  test(
    'sends a configured T3 folder and honors explicit folder overrides',
    () async {
      PublicDownloadStorage.configureFolder(' RemoteT3/Reports ');
      expect(PublicDownloadStorage.folder, 'RemoteT3/Reports');
      expect(
        PublicDownloadStorage.currentLocation,
        'Downloads/RemoteT3/Reports',
      );
      await PublicDownloadStorage.save('/cache/payload.bin', 'report.pdf');
      await PublicDownloadStorage.showFolder();
      await PublicDownloadStorage.save(
        '/cache/payload.bin',
        'report.pdf',
        folder: ' ',
      );
      await PublicDownloadStorage.showFolder(folder: ' RemoteCodex ');
      expect(calls.map((call) => call.method), [
        'publish',
        'openFolder',
        'publish',
        'openFolder',
      ]);
      expect(calls.map((call) => call.arguments['folder']), [
        'RemoteT3/Reports',
        'RemoteT3/Reports',
        '',
        'RemoteCodex',
      ]);
      expect(PublicDownloadStorage.folder, 'RemoteT3/Reports');
    },
  );

  test('synchronizes the Downloads root with Android', () async {
    await PublicDownloadStorage.syncFolder(' ');
    expect(PublicDownloadStorage.folder, isEmpty);
    expect(PublicDownloadStorage.currentLocation, 'Downloads');
    await PublicDownloadStorage.save('/cache/payload.bin', 'report.pdf');
    await PublicDownloadStorage.showFolder();
    expect(calls.map((call) => call.method), [
      'setFolder',
      'publish',
      'openFolder',
    ]);
    expect(calls.map((call) => call.arguments['folder']), ['', '', '']);
  });

  test(
    'rejects invalid configuration and overrides before calling Android',
    () async {
      expect(
        () => PublicDownloadStorage.configureFolder('..'),
        throwsArgumentError,
      );
      await expectLater(
        PublicDownloadStorage.syncFolder('..'),
        throwsArgumentError,
      );
      await expectLater(
        PublicDownloadStorage.save(
          '/cache/payload.bin',
          'report.pdf',
          folder: 'x//y',
        ),
        throwsArgumentError,
      );
      await expectLater(
        PublicDownloadStorage.showFolder(folder: '/work'),
        throwsArgumentError,
      );
      expect(calls, isEmpty);
      expect(
        PublicDownloadStorage.folder,
        PublicDownloadStorage.defaultCodexFolder,
      );
    },
  );

  test(
    'surfaces native errors and keeps the active folder on failure',
    () async {
      messenger.setMockMethodCallHandler(PublicDownloadStorage.channel, (
        call,
      ) async {
        throw PlatformException(
          code: 'INVALID_FOLDER',
          message: 'Folder rejected',
        );
      });
      await expectLater(
        PublicDownloadStorage.syncFolder('RemoteT3'),
        throwsA(
          isA<PlatformException>().having(
            (error) => error.code,
            'code',
            'INVALID_FOLDER',
          ),
        ),
      );
      expect(
        PublicDownloadStorage.folder,
        PublicDownloadStorage.defaultCodexFolder,
      );
    },
  );

  test(
    'synchronizes local state on a host without the Android plugin',
    () async {
      messenger.setMockMethodCallHandler(PublicDownloadStorage.channel, null);
      await PublicDownloadStorage.syncFolder('RemoteT3');
      expect(PublicDownloadStorage.currentLocation, 'Downloads/RemoteT3');
    },
  );
}
