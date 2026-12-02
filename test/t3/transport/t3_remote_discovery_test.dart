import 'dart:convert';
import 'dart:io';

import 'package:android_ssh_codex/src/t3/transport/t3_errors.dart';
import 'package:android_ssh_codex/src/t3/transport/t3_remote_discovery.dart';
import 'package:android_ssh_codex/src/transport/codex_daemon.dart';
import 'package:flutter_test/flutter_test.dart';

SshCommandResult _result(int code, {String stdout = '', String stderr = ''}) =>
    SshCommandResult(
      stdout: utf8.encode(stdout),
      stderr: utf8.encode(stderr),
      exitCode: code,
      exitSignal: null,
    );

TypeMatcher<T3DiscoveryException> _discoveryFailure(
        T3DiscoveryFailureReason reason) =>
    isA<T3DiscoveryException>()
        .having((error) => error.reason, 'reason', reason);

void main() {
  const discovery = T3RemoteDiscovery();

  group('remote shell', () {
    late Directory home;
    late File runtime;
    late HttpServer http;
    late int probeStatus;
    late List<String> probes;

    Future<SshCommandResult> shell(String command,
        {Map<String, String>? environment}) async {
      final result = await Process.run('/bin/sh', [
        '-c',
        command
      ], environment: {
        'HOME': home.path,
        'PATH': '${home.path}/bin',
        ...?environment,
      });
      return _result(result.exitCode,
          stdout: result.stdout as String, stderr: result.stderr as String);
    }

    Future<File> executable(String path, [String lines = 'exit 1']) async {
      final file = File('${home.path}/$path');
      await file.create(recursive: true);
      await file.writeAsString('#!/bin/sh\n$lines\n');
      final result = await Process.run('chmod', ['+x', file.path]);
      expect(result.exitCode, 0);
      return file;
    }

    Future<void> record({int? processId, int? port, String? origin}) async {
      await runtime.writeAsString(jsonEncode({
        'pid': processId ?? pid,
        'port': port ?? http.port,
        'origin': origin ?? 'http://127.0.0.1:${http.port}',
      }));
    }

    setUp(() async {
      home = await Directory.systemTemp.createTemp("t3 remote ' ");
      addTearDown(() => home.delete(recursive: true));
      await Directory('${home.path}/bin').create();
      for (final tool in [
        'cat',
        'sort',
        'ps',
        'curl',
        'mkdir',
        'nohup',
        'env'
      ]) {
        final result = await Process.run('/bin/sh', ['-c', 'command -v $tool']);
        expect(result.exitCode, 0, reason: 'Fixture requires $tool');
        await Link('${home.path}/bin/$tool')
            .create((result.stdout as String).trim());
      }
      runtime = File('${home.path}/.t3/userdata/server-runtime.json');
      await runtime.parent.create(recursive: true);
      http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => http.close(force: true));
      probeStatus = 200;
      probes = [];
      http.listen((request) async {
        probes.add(request.uri.path);
        request.response.statusCode = probeStatus;
        await request.response.close();
      });
    });

    test('adopts the recorded loopback server and prefers the PATH binary',
        () async {
      final path = await executable('bin/t3');
      await executable('.t3/runtime/0.1.13/t3');
      await File('${home.path}/.t3/runtime/0.1.13/.install-complete').create();
      await record(origin: 'http://localhost:${http.port}');

      final server = await discovery.discover(shell);
      expect(server.executable, path.path);
      expect(server.pid, pid);
      expect(server.remotePort, http.port);
      expect(server.origin, Uri.parse('http://localhost:${http.port}'));
      expect(server.serverKind, 'external');
      expect(probes, ['/.well-known/t3/environment']);
    });

    test('uses newest complete executable runtime, then the launch script',
        () async {
      final old = await executable('.t3/runtime/0.1.9/t3');
      final current = await executable('.t3/runtime/0.1.13/t3');
      await executable('.t3/runtime/0.2.0/t3');
      await File('${old.parent.path}/.install-complete').create();
      await File('${current.parent.path}/.install-complete').create();
      final launcher = await executable('.t3/ssh-launch/key/run-t3.sh');
      await record();

      expect((await discovery.discover(shell)).executable, current.path);
      await current.delete();
      expect((await discovery.discover(shell)).executable, old.path);
      await old.delete();
      expect((await discovery.discover(shell)).executable, launcher.path);
    });

    test('reports a missing executable', () async {
      await Directory('${home.path}/.t3/runtime/0.1.13/t3')
          .create(recursive: true);
      await File('${home.path}/.t3/runtime/0.1.13/.install-complete').create();
      await record();

      await expectLater(discovery.discover(shell),
          throwsA(_discoveryFailure(T3DiscoveryFailureReason.binaryNotFound)));
    });

    test('missing runtime never guesses a port or starts a server', () async {
      await executable('bin/t3');
      await expectLater(
          discovery.discover(shell),
          throwsA(
              _discoveryFailure(T3DiscoveryFailureReason.serverNotRunning)));
      expect(probes, isEmpty);
      expect(await runtime.exists(), isFalse);
    });

    test('rejects corrupt records and invalid record fields before probing',
        () async {
      await executable('bin/t3');
      for (final contents in [
        '{',
        '[]',
        '{"pid":0,"port":3773,"origin":"http://127.0.0.1:3773"}',
        '{"pid":1,"port":"3773","origin":"http://127.0.0.1:3773"}',
        '{"pid":1,"port":65536,"origin":"http://127.0.0.1:65536"}',
      ]) {
        await runtime.writeAsString(contents);
        await expectLater(
          discovery.discover(shell),
          throwsA(_discoveryFailure(T3DiscoveryFailureReason.serverNotRunning)),
        );
      }
      for (final origin in [
        'http://127.0.0.1.example:${http.port}',
        'https://127.0.0.1:${http.port}',
        'http://127.0.0.1:3773',
      ]) {
        await record(origin: origin);
        await expectLater(
          discovery.discover(shell),
          throwsA(_discoveryFailure(T3DiscoveryFailureReason.serverNotRunning)),
        );
      }
      expect(probes, isEmpty);
    });

    test('rejects a dead PID and a zombie without probing', () async {
      await executable('bin/t3');
      final exited = await Process.start('/bin/sh', ['-c', 'exit 0']);
      await exited.exitCode;
      await record(processId: exited.pid);
      await expectLater(
          discovery.discover(shell),
          throwsA(
              _discoveryFailure(T3DiscoveryFailureReason.serverNotRunning)));

      await Link('${home.path}/bin/ps').delete();
      await executable('bin/ps', "printf '%s\\n' Z+");
      await record();
      await expectLater(
          discovery.discover(shell),
          throwsA(
              _discoveryFailure(T3DiscoveryFailureReason.serverNotRunning)));
      expect(probes, isEmpty);
    });

    test('requires a successful HTTP probe even with a live PID', () async {
      await executable('bin/t3');
      await record();
      probeStatus = 503;
      await expectLater(
          discovery.discover(shell),
          throwsA(
              _discoveryFailure(T3DiscoveryFailureReason.serverNotRunning)));
      expect(probes, ['/.well-known/t3/environment']);
    });

    test('rejects malformed output from the verified discovery command',
        () async {
      await executable('bin/t3');
      await record();
      await expectLater(
        discovery.discover((command, {environment}) async {
          final result = await shell(command, environment: environment);
          return command.contains('kill -0') && result.exitCode == 0
              ? _result(0, stdout: '{')
              : result;
        }),
        throwsA(
            _discoveryFailure(T3DiscoveryFailureReason.invalidRuntimeRecord)),
      );
    });

    test('start adopts a live owner and leaves its runtime untouched',
        () async {
      final binary = await executable('bin/t3', r'''
printf called > "$HOME/launch-called"
''');
      await record();
      final original = await runtime.readAsString();

      final observed =
          await discovery.startServer(shell, executable: binary.path);
      expect(observed.pid, pid);
      expect(observed.serverKind, 'external');
      expect(await runtime.readAsString(), original);
      expect(await File('${home.path}/launch-called').exists(), isFalse);
      expect(await Directory('${home.path}/.t3/ssh-launch').exists(), isFalse);
    });

    test('start never launches over a live PID whose HTTP probe fails',
        () async {
      final binary = await executable('bin/t3');
      await record();
      probeStatus = 503;

      await expectLater(
        discovery.startServer(shell, executable: binary.path),
        throwsA(_discoveryFailure(T3DiscoveryFailureReason.serverNotRunning)),
      );
      expect(await Directory('${home.path}/.t3/ssh-launch').exists(), isFalse);
    });

    test('pairing quotes the discovered executable and uses the exact CLI',
        () async {
      final binary = await executable("bin/t3 'paired'", r'''
[ "$#" -eq 6 ] &&
[ "$1 $2 $3 $4" = "auth pairing create --base-dir" ] &&
[ "$5" = "$HOME/.t3" ] &&
[ "$6" = "--json" ] || exit 10
printf '%s\n' '{"credential":"pairing-credential"}'
''');

      expect(
          await discovery.createPairingCredential(shell,
              executable: binary.path),
          'pairing-credential');
    });
  });

  test('remote command failure preserves exit code and stderr tail', () async {
    final stderr = '${List.filled(2100, 'a').join()}\npermission denied';
    await expectLater(
      discovery
          .discover((_, {environment}) async => _result(23, stderr: stderr)),
      throwsA(_discoveryFailure(T3DiscoveryFailureReason.commandFailed)
          .having((error) => error.exitCode, 'exit code', 23)
          .having((error) => error.stderrTail, 'stderr tail',
              allOf(hasLength(2048), endsWith('permission denied')))),
    );
  });

  for (final response in [
    _result(1),
    _result(0, stdout: '{'),
    _result(0, stdout: '{}'),
    _result(0, stdout: '{"credential":" "}'),
  ]) {
    test(
        'pairing rejection is typed for ${response.exitCode} ${utf8.decode(response.stdout)}',
        () async {
      await expectLater(
        discovery.createPairingCredential(
          (_, {environment}) async => response,
          executable: '/path/to/t3',
        ),
        throwsA(isA<T3AuthException>().having((error) => error.reason, 'reason',
            T3AuthFailureReason.pairingFailed)),
      );
    });
  }

  test('opt-in start polls for the recorded port and launched PID', () async {
    var reads = 0;
    final server = await discovery.startServer(
      (command, {environment}) async {
        if (command.contains('nohup')) {
          expect(command, contains('T3CODE_NO_BROWSER=1'));
          expect(command, contains('serve --host 127.0.0.1 --port 4567'));
          expect(command, contains('android-t3.log'));
          return _result(0, stdout: '12345\n');
        }
        if (command.contains('cat')) {
          return ++reads < 3
              ? _result(40)
              : _result(0,
                  stdout:
                      '{"pid":12345,"port":4568,"origin":"http://127.0.0.1:4568"}');
        }
        expect(command, contains('kill -0'));
        expect(command, contains('http://127.0.0.1:4568/'));
        return _result(0,
            stdout: '{"executable":"/usr/bin/t3","pid":12345,"remotePort":4568,'
                '"origin":"http://127.0.0.1:4568","serverKind":"started"}\n');
      },
      executable: '/usr/bin/t3',
      preferredPort: 4567,
    );

    expect(reads, 3);
    expect(server.remotePort, 4568);
    expect(server.serverKind, 'started');
  });

  test('start timeout includes the remote log tail', () async {
    await expectLater(
      discovery.startServer(
        (command, {environment}) async {
          if (command.contains('nohup')) return _result(0, stdout: '12345\n');
          if (command.contains('tail')) {
            return _result(0, stderr: 'address already in use\n');
          }
          expect(command, contains('server-runtime.json'));
          return _result(40);
        },
        executable: '/usr/bin/t3',
        readyTimeout: const Duration(milliseconds: 20),
      ),
      throwsA(_discoveryFailure(T3DiscoveryFailureReason.startFailed).having(
          (error) => error.stderrTail,
          'stderr tail',
          'address already in use')),
    );
  });
}
