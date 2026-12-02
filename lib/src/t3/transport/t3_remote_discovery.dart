import 'dart:async';
import 'dart:convert';

import '../../transport/codex_daemon.dart';
import 't3_errors.dart';

final class T3DiscoveredServer {
  const T3DiscoveredServer({
    required this.executable,
    required this.pid,
    required this.remotePort,
    required this.origin,
    required this.serverKind,
  });

  final String executable;
  final int pid;
  final int remotePort;
  final Uri origin;
  final String serverKind;
}

final class T3RemoteDiscovery {
  const T3RemoteDiscovery();

  static const _runtimePath = r'$HOME/.t3/userdata/server-runtime.json';
  static const _logPath = r'$HOME/.t3/ssh-launch/android-t3.log';
  static const _missing = 40;
  static const _dead = 41;
  static const _unreachable = 42;
  static const _live = 43;

  Future<T3DiscoveredServer> discover(SshCommandRunner run) async {
    final result = await _run(run, _findExecutable);
    if (_exited(result, _missing)) {
      throw _failure(
        'No executable t3 installation found.',
        result,
        T3DiscoveryFailureReason.binaryNotFound,
      );
    }
    _requireSuccess(result, 'Could not locate the remote t3 executable.');
    final executable = _stdout(result).replaceFirst(RegExp(r'\n$'), '');
    if (executable.isEmpty) {
      throw _failure(
        'SSH returned an empty t3 executable path.',
        result,
        T3DiscoveryFailureReason.commandFailed,
      );
    }
    return _discoverServer(run, executable);
  }

  Future<String> createPairingCredential(
    SshCommandRunner run, {
    required String executable,
  }) async {
    try {
      final result = await run(_shell(
        'exec ${_quote(executable)} auth pairing create '
        r'--base-dir "$HOME/.t3" --json',
      ));
      if (!_exited(result, 0)) {
        throw T3AuthException(
          reason: T3AuthFailureReason.pairingFailed,
          message: 'Remote t3 pairing command failed '
              '(${result.exitSignal ?? result.exitCode ?? 'no exit status'}).',
        );
      }
      final json = _jsonObject(utf8.decode(result.stdout));
      final credential = json['credential'];
      if (credential is! String || credential.trim().isEmpty) {
        throw const FormatException('missing credential');
      }
      return credential;
    } on T3AuthException {
      rethrow;
    } on FormatException {
      throw const T3AuthException(
        reason: T3AuthFailureReason.pairingFailed,
        message: 'Remote t3 pairing returned invalid credential JSON.',
      );
    } catch (error) {
      throw T3AuthException(
        reason: T3AuthFailureReason.pairingFailed,
        message: 'Could not run remote t3 pairing (${error.runtimeType}).',
      );
    }
  }

  Future<T3DiscoveredServer> startServer(
    SshCommandRunner run, {
    required String executable,
    int preferredPort = 3773,
    Duration readyTimeout = const Duration(seconds: 20),
  }) async {
    if (preferredPort < 1 ||
        preferredPort > 65535 ||
        readyTimeout <= Duration.zero) {
      throw const T3DiscoveryException(
        reason: T3DiscoveryFailureReason.startFailed,
        message: 'Server start requires a valid port and positive timeout.',
      );
    }
    final snapshotBytes = await _readRuntime(run);
    final String? snapshot;
    final int? pid;
    try {
      snapshot = snapshotBytes == null ? null : utf8.decode(snapshotBytes);
      pid =
          snapshot == null ? null : _positivePid(_jsonObject(snapshot)['pid']);
    } on FormatException {
      throw const T3DiscoveryException(
        reason: T3DiscoveryFailureReason.startFailed,
        message: 'Cannot verify server ownership from server-runtime.json.',
      );
    }

    // Recheck the record and its PID immediately before launching. The T3
    // server also acquires its state directory's ownership lock on startup.
    final guard = snapshot == null
        ? '[ ! -e "$_runtimePath" ] || exit 1'
        : 'current=\$(cat "$_runtimePath" && printf .) || exit 1\n'
            '[ "\$current" = ${_quote('$snapshot.')} ] || exit 1\n'
            'pid=$pid\n'
            '$_pidCheck\n'
            'if pid_not_zombie; then exit $_live; fi';
    final result = await _run(
      run,
      '$guard\n'
      r'mkdir -p "$HOME/.t3/ssh-launch" || exit 1'
      '\nnohup env T3CODE_NO_BROWSER=1 ${_quote(executable)} serve '
      '--host 127.0.0.1 --port $preferredPort '
      '--base-dir "\$HOME/.t3" >>"$_logPath" 2>&1 </dev/null &\n'
      r'printf "%s\n" "$!"',
      reason: T3DiscoveryFailureReason.startFailed,
    );
    if (_exited(result, _live)) {
      return _discoverServer(run, executable);
    }
    _requireSuccess(
      result,
      'Could not launch t3 from the current runtime state.',
      T3DiscoveryFailureReason.startFailed,
    );
    final launchPid = int.tryParse(
      _stdout(result, T3DiscoveryFailureReason.startFailed).trim(),
    );
    if (launchPid == null || launchPid <= 0) {
      throw _failure(
        'Remote t3 launch did not return a process ID.',
        result,
        T3DiscoveryFailureReason.startFailed,
      );
    }

    final clock = Stopwatch()..start();
    var lastFailure = 'No ready runtime record.';
    while (clock.elapsed < readyTimeout) {
      try {
        return await _discoverServer(run, executable, launchPid: launchPid)
            .timeout(readyTimeout - clock.elapsed);
      } on TimeoutException {
        lastFailure = 'Timed out checking the remote T3 server.';
        break;
      } on T3DiscoveryException catch (error) {
        if (error.reason != T3DiscoveryFailureReason.serverNotRunning) rethrow;
        lastFailure = error.message;
      }
      final remaining = readyTimeout - clock.elapsed;
      const interval = Duration(milliseconds: 200);
      if (remaining > Duration.zero) {
        await Future<void>.delayed(remaining < interval ? remaining : interval);
      }
    }

    final log = await _run(run, 'tail -n 20 "$_logPath" >&2',
            reason: T3DiscoveryFailureReason.startFailed)
        .timeout(const Duration(seconds: 2), onTimeout: () {
      throw T3DiscoveryException(
        reason: T3DiscoveryFailureReason.startFailed,
        message: 'T3 was not ready. $lastFailure Timed out reading $_logPath.',
      );
    });
    throw _failure(
      'T3 was not ready. $lastFailure Log: $_logPath.',
      log,
      T3DiscoveryFailureReason.startFailed,
    );
  }

  Future<T3DiscoveredServer> _discoverServer(
    SshCommandRunner run,
    String executable, {
    int? launchPid,
  }) async {
    final record = await _readRuntime(run);
    if (record == null) {
      throw const T3DiscoveryException(
        reason: T3DiscoveryFailureReason.serverNotRunning,
        message: 'Remote server-runtime.json is missing or not a regular file.',
      );
    }
    final Map<String, Object?> runtime;
    final int pid;
    final int port;
    final Uri origin;
    try {
      runtime = _jsonObject(utf8.decode(record));
      pid = _positivePid(runtime['pid']);
      port = _remotePort(runtime['port']);
      origin = _loopbackOrigin(runtime['origin'], port);
    } on FormatException catch (error) {
      throw T3DiscoveryException(
        reason: T3DiscoveryFailureReason.serverNotRunning,
        message: 'Invalid remote server-runtime.json (${error.message}).',
      );
    }

    final serverKind = pid == launchPid ? 'started' : 'external';
    final json = jsonEncode({
      'executable': executable,
      'pid': pid,
      'remotePort': port,
      'origin': origin.toString(),
      'serverKind': serverKind,
    });
    final result = await _run(
      run,
      'pid=$pid\n$_pidCheck\n'
      'kill -0 "\$pid" 2>/dev/null && pid_not_zombie || exit $_dead\n'
      'command -v curl >/dev/null || exit 1\n'
      'status=\$(curl -q --noproxy "*" --max-time 2 --silent --show-error '
      '--output /dev/null --write-out "%{http_code}" '
      'http://127.0.0.1:$port/.well-known/t3/environment) || exit $_unreachable\n'
      '[ "\$status" = 200 ] || exit $_unreachable\n'
      'printf "%s\\n" ${_quote(json)}',
    );
    if (_exited(result, _dead) || _exited(result, _unreachable)) {
      throw _failure(
        _exited(result, _dead)
            ? 'Remote T3 PID $pid is dead or a zombie.'
            : 'Remote T3 PID $pid did not answer on loopback port $port.',
        result,
        T3DiscoveryFailureReason.serverNotRunning,
      );
    }
    _requireSuccess(result, 'Could not check the remote T3 server.');
    // The remote check emits the pre-validated record only after both probes.
    if (_stdout(result, T3DiscoveryFailureReason.invalidRuntimeRecord)
            .trimRight() !=
        json) {
      throw _failure(
        'SSH returned an invalid verified T3 runtime record.',
        result,
        T3DiscoveryFailureReason.invalidRuntimeRecord,
      );
    }
    return T3DiscoveredServer(
      executable: executable,
      pid: pid,
      remotePort: port,
      origin: origin,
      serverKind: serverKind,
    );
  }

  static Future<List<int>?> _readRuntime(SshCommandRunner run) async {
    final result = await _run(
      run,
      '[ -f "$_runtimePath" ] || exit $_missing\ncat "$_runtimePath"',
    );
    if (_exited(result, _missing)) return null;
    _requireSuccess(result, 'Could not read remote server-runtime.json.');
    return result.stdout;
  }

  static Future<SshCommandResult> _run(
    SshCommandRunner run,
    String script, {
    T3DiscoveryFailureReason reason = T3DiscoveryFailureReason.commandFailed,
  }) async {
    try {
      return await run(_shell(script));
    } catch (error) {
      throw T3DiscoveryException(
        reason: reason,
        message: 'Remote T3 SSH command failed (${error.runtimeType}).',
      );
    }
  }

  static String _stdout(
    SshCommandResult result, [
    T3DiscoveryFailureReason reason = T3DiscoveryFailureReason.commandFailed,
  ]) {
    try {
      return utf8.decode(result.stdout);
    } on FormatException {
      throw _failure(
          'Remote T3 command returned invalid UTF-8.', result, reason);
    }
  }

  static bool _exited(SshCommandResult result, int code) =>
      result.exitSignal == null && result.exitCode == code;

  static void _requireSuccess(
    SshCommandResult result,
    String message, [
    T3DiscoveryFailureReason reason = T3DiscoveryFailureReason.commandFailed,
  ]) {
    if (!_exited(result, 0)) throw _failure(message, result, reason);
  }

  static T3DiscoveryException _failure(
    String message,
    SshCommandResult result,
    T3DiscoveryFailureReason reason,
  ) {
    final stderr = utf8.decode(result.stderr, allowMalformed: true).trimRight();
    return T3DiscoveryException(
      reason: reason,
      message: result.exitSignal == null
          ? message
          : '$message SSH command received ${result.exitSignal}.',
      exitCode: result.exitCode,
      stderrTail: stderr.length > 2048
          ? stderr.substring(stderr.length - 2048)
          : stderr,
    );
  }

  static Map<String, Object?> _jsonObject(String text) {
    final Object? json;
    try {
      json = jsonDecode(text);
    } on FormatException {
      throw const FormatException('malformed JSON');
    }
    if (json is! Map<String, Object?>) {
      throw const FormatException('expected a JSON object');
    }
    return json;
  }

  static int _positivePid(Object? value) {
    if (value is! int || value <= 0) {
      throw const FormatException('expected a positive PID');
    }
    return value;
  }

  static int _remotePort(Object? value) {
    if (value is! int || value < 1 || value > 65535) {
      throw const FormatException('expected a port between 1 and 65535');
    }
    return value;
  }

  static Uri _loopbackOrigin(Object? value, int port) {
    final uri = value is String ? Uri.tryParse(value) : null;
    if (uri == null ||
        uri.scheme != 'http' ||
        (uri.host != '127.0.0.1' && uri.host != 'localhost') ||
        uri.port != port ||
        uri.userInfo.isNotEmpty ||
        (uri.path.isNotEmpty && uri.path != '/') ||
        uri.hasQuery ||
        uri.hasFragment) {
      throw const FormatException('expected an HTTP loopback origin on port');
    }
    return uri;
  }

  static String _shell(String script) => '/bin/sh -c ${_quote(script)}';
  static String _quote(String value) => "'${value.replaceAll("'", "'\\''")}'";

  static const _pidCheck = r'''
command -v ps >/dev/null || exit 1
pid_not_zombie() {
  state=$(ps -o stat= -p "$pid") || return 1
  case "$state" in ''|*Z*) return 1;; esac
}
''';

  static const _findExecutable = '''
executable=\$(command -v t3)
if [ -x "\$executable" ] && [ ! -d "\$executable" ]; then
  printf '%s\\n' "\$executable"
  exit 0
fi
versions=\$(for binary in "\$HOME"/.t3/runtime/*/t3; do
  if [ -x "\$binary" ] && [ ! -d "\$binary" ] &&
      [ -f "\${binary%/t3}/.install-complete" ]; then
    printf '%s\\n' "\$binary"
  fi
done | LC_ALL=C sort -Vr) || exit 1
if [ -n "\$versions" ]; then
  printf '%s\\n' "\${versions%%'
'*}"
  exit 0
fi
for executable in "\$HOME"/.t3/ssh-launch/*/run-t3.sh; do
  if [ -x "\$executable" ] && [ ! -d "\$executable" ]; then
    printf '%s\\n' "\$executable"
    exit 0
  fi
done
exit $_missing
''';
}
