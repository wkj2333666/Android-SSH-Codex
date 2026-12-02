import 'dart:async';
import 'dart:io';

import '../../diagnostics.dart';
import '../../ports/port_forward_manager.dart';

final class T3TunnelSession {
  T3TunnelSession._(
      this._server, this._openForward, this._remoteHost, this.remotePort)
      : localPort = _server.port;

  final ServerSocket _server;
  final PortForwardOpener _openForward;
  final String _remoteHost;
  final Map<Socket, PortForwardChannel?> _clients = {};
  late final StreamSubscription<Socket> _subscription;
  Future<void>? _closing;

  final int localPort;
  final int remotePort;

  Uri get httpBaseUrl =>
      Uri(scheme: 'http', host: '127.0.0.1', port: localPort);
  Uri get wsBaseUrl => Uri(scheme: 'ws', host: '127.0.0.1', port: localPort);
  bool get isClosed => _closing != null;

  static Future<T3TunnelSession> open({
    required PortForwardOpener openForward,
    required int remotePort,
    String remoteHost = '127.0.0.1',
  }) async {
    RangeError.checkValueInInterval(remotePort, 1, 65535, 'remotePort');
    if (remoteHost == 'localhost') remoteHost = '127.0.0.1';
    if (InternetAddress.tryParse(remoteHost)?.isLoopback != true) {
      throw ArgumentError.value(remoteHost, 'remoteHost', 'Expected loopback');
    }
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final session =
        T3TunnelSession._(server, openForward, remoteHost, remotePort);
    session._subscription = server.listen(
      (socket) => unawaited(session._forward(socket)),
      onError: (Object error) {
        Diagnostics.record(
            't3.tunnelListenerFailed', Diagnostics.errorFields(error));
        unawaited(session.close());
      },
    );
    return session;
  }

  Future<void> _forward(Socket socket) async {
    _clients[socket] = null;
    try {
      final channel = await _openForward(_remoteHost, remotePort);
      if (isClosed) {
        channel.destroy();
        return;
      }
      _clients[socket] = channel;
      await Future.wait(
        [_upload(socket, channel), _download(socket, channel), channel.done],
        eagerError: true,
      );
    } catch (error) {
      if (!isClosed) {
        Diagnostics.record(
            't3.tunnelForwardFailed', Diagnostics.errorFields(error));
      }
    } finally {
      socket.destroy();
      _clients.remove(socket)?.destroy();
    }
  }

  static Future<void> _upload(Socket socket, PortForwardChannel channel) async {
    await channel.sink.addStream(socket);
    await channel.flush();
    await channel.sink.close();
  }

  static Future<void> _download(
      Socket socket, PortForwardChannel channel) async {
    await socket.addStream(channel.stream);
    await socket.flush();
    await socket.close();
  }

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    for (final entry in _clients.entries) {
      entry.key.destroy();
      entry.value?.destroy();
    }
    _clients.clear();
    await _subscription.cancel();
    await _server.close();
  }
}
