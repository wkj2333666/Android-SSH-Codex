import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:android_ssh_codex/src/diagnostics.dart';
import 'package:android_ssh_codex/src/ports/port_forward_manager.dart';
import 'package:android_ssh_codex/src/t3/transport/t3_tunnel_session.dart';
import 'package:flutter_test/flutter_test.dart';

class _SocketChannel implements PortForwardChannel {
  _SocketChannel(this.socket);

  final Socket socket;
  final destroyed = Completer<void>();

  @override
  Stream<List<int>> get stream => socket;
  @override
  StreamSink<List<int>> get sink => socket;
  @override
  Future<void> get done => socket.done;
  @override
  Future<void> flush() => socket.flush();

  @override
  void destroy() {
    socket.destroy();
    destroyed.complete();
  }
}

Future<void> _echo(Socket socket) async {
  try {
    await socket.addStream(socket);
    await socket.flush();
    await socket.close();
  } finally {
    socket.destroy();
  }
}

void main() {
  late ServerSocket target;

  setUp(() async {
    target = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  });

  tearDown(() async {
    await target.close();
  });

  test('forwards loopback TCP bytes in both directions after a half-close',
      () async {
    target.listen((socket) => unawaited(_echo(socket)));
    final opened = <(String, int)>[];
    final tunnel = await T3TunnelSession.open(
      openForward: (host, port) async {
        opened.add((host, port));
        return _SocketChannel(await Socket.connect(host, port));
      },
      remotePort: target.port,
    );
    addTearDown(tunnel.close);
    expect(tunnel.localPort, isNot(target.port));
    expect(tunnel.remotePort, target.port);
    expect(
        tunnel.httpBaseUrl.toString(), 'http://127.0.0.1:${tunnel.localPort}');
    expect(tunnel.wsBaseUrl.toString(), 'ws://127.0.0.1:${tunnel.localPort}');
    expect(tunnel.isClosed, isFalse);

    final socket = await Socket.connect('127.0.0.1', tunnel.localPort);
    addTearDown(socket.destroy);
    expect(socket.remoteAddress, InternetAddress.loopbackIPv4);
    final bytes = Uint8List.fromList(List.generate(512 * 1024, (i) => i % 251));
    final receiving = socket.fold<BytesBuilder>(
        BytesBuilder(), (buffer, chunk) => buffer..add(chunk));
    socket.add(bytes);
    await socket.flush();
    await socket.close();

    expect((await receiving).takeBytes(), bytes);
    expect(opened, [('127.0.0.1', target.port)]);
  });

  test('closing clears active sockets and stops accepting locally', () async {
    final accepted = target.first;
    final forwarded = Completer<_SocketChannel>();
    final tunnel = await T3TunnelSession.open(
      openForward: (host, port) async {
        final channel = _SocketChannel(await Socket.connect(host, port));
        forwarded.complete(channel);
        return channel;
      },
      remotePort: target.port,
    );
    addTearDown(tunnel.close);
    final socket = await Socket.connect('127.0.0.1', tunnel.localPort);
    addTearDown(socket.destroy);
    final remote = await accepted;
    addTearDown(remote.destroy);
    final channel = await forwarded.future;
    final localFinished = socket.drain<void>();
    final remoteFinished = remote.drain<void>();

    final closing = tunnel.close();
    expect(tunnel.isClosed, isTrue);
    expect(tunnel.close(), same(closing));
    await closing;
    await channel.destroyed.future;
    await localFinished;
    await remoteFinished;
    await expectLater(
      Socket.connect('127.0.0.1', tunnel.localPort),
      throwsA(isA<SocketException>()),
    );
  });

  test('destroys a forwarding channel returned after the tunnel closes',
      () async {
    final accepted = target.first;
    final entered = Completer<void>();
    final pending = Completer<PortForwardChannel>();
    final tunnel = await T3TunnelSession.open(
      openForward: (_, __) {
        entered.complete();
        return pending.future;
      },
      remotePort: target.port,
    );
    addTearDown(tunnel.close);
    final socket = await Socket.connect('127.0.0.1', tunnel.localPort);
    addTearDown(socket.destroy);
    final finished = socket.drain<void>();
    await entered.future;
    await tunnel.close();
    await finished;

    final channel = _SocketChannel(
      await Socket.connect('127.0.0.1', target.port),
    );
    final remote = await accepted;
    addTearDown(remote.destroy);
    pending.complete(channel);
    await channel.destroyed.future;
  });

  test('failed SSH channel closes the local connection and records the error',
      () async {
    final events = <String>[];
    await Diagnostics.relayWhile((event, _) => events.add(event), () async {
      final tunnel = await T3TunnelSession.open(
        openForward: (_, __) async => throw StateError('SSH open failed'),
        remotePort: target.port,
      );
      addTearDown(tunnel.close);
      final socket = await Socket.connect('127.0.0.1', tunnel.localPort);
      addTearDown(socket.destroy);
      await socket.drain<void>();
      expect(events, ['t3.tunnelForwardFailed']);
      expect(tunnel.isClosed, isFalse);
    });
  });

  test('rejects a non-loopback target', () async {
    await expectLater(
      T3TunnelSession.open(
        openForward: (_, __) async => throw StateError('unused'),
        remotePort: target.port,
        remoteHost: '192.0.2.1',
      ),
      throwsArgumentError,
    );
  });
}
