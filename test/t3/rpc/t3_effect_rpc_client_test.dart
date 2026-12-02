import 'dart:async';
import 'dart:convert';

import 'package:android_ssh_codex/src/t3/rpc/t3_effect_rpc_client.dart';
import 'package:android_ssh_codex/src/t3/rpc/t3_rpc_errors.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

void main() {
  group('RPC on an open socket', () {
    late FakeRpcChannel channel;
    late T3EffectRpcClient client;

    setUp(() async {
      channel = FakeRpcChannel();
      client = T3EffectRpcClient(channel);
      await channel.ready;
    });
    tearDown(() => client.close());

    test('sends exact requests and correlates single and batched exits',
        () async {
      final config = client.request('server.getConfig', {});
      final stopped = client.request('orchestration.forceStopThread', {
        'threadId': 'test-thread',
      });
      final probe = client.request('server.probe', {});
      expect(channel.sent, [
        {
          '_tag': 'Request',
          'id': '1',
          'tag': 'server.getConfig',
          'payload': {},
          'headers': [],
        },
        {
          '_tag': 'Request',
          'id': '2',
          'tag': 'orchestration.forceStopThread',
          'payload': {'threadId': 'test-thread'},
          'headers': [],
        },
        {
          '_tag': 'Request',
          'id': '3',
          'tag': 'server.probe',
          'payload': {},
          'headers': [],
        },
      ]);

      channel.receive(_success('2', {'stopped': true}));
      channel.receive([
        _success('3', null),
        _success('1', {'environmentId': 'test-env'}),
      ]);
      expect(await config, {'environmentId': 'test-env'});
      expect(await stopped, {'stopped': true});
      expect(await probe, isNull);
    });

    test('maps a tagged failure and leaves other requests usable', () async {
      const error = {'_tag': 'CommandError', 'message': 'Thread is missing'};
      final failure = expectLater(
        client.request('orchestration.dispatchCommand', {}),
        throwsA(isA<T3RpcException>()
            .having((error) => error.method, 'method',
                'orchestration.dispatchCommand')
            .having((error) => error.errorTag, 'errorTag', 'CommandError')
            .having((error) => error.message, 'message', 'Thread is missing')
            .having((error) => error.rawError, 'rawError', error)),
      );
      final probe = client.request('server.probe', {});
      channel.receive([
        _failure('1', [
          {'_tag': 'Fail', 'error': error},
        ]),
        _success('2', {}),
      ]);
      await failure;
      expect(await probe, {});
      expect(client.isClosed, isFalse);
    });

    test('maps authorization inside a composite stream failure', () async {
      const error = {
        '_tag': 'EnvironmentAuthorizationError',
        'message': 'Missing orchestration permission',
        'requiredScope': 'orchestration:read',
        'requiredPermission': 'diagnostics:read',
      };
      final events = expectLater(
        client.subscribe('orchestration.subscribeShell', {}),
        emitsInOrder([
          emitsError(isA<T3RpcAuthorizationException>()
              .having((error) => error.method, 'method',
                  'orchestration.subscribeShell')
              .having((error) => error.errorTag, 'errorTag',
                  'EnvironmentAuthorizationError')
              .having((error) => error.requiredScope, 'requiredScope',
                  'orchestration:read')
              .having((error) => error.requiredPermission, 'requiredPermission',
                  'diagnostics:read')
              .having((error) => error.rawError, 'rawError', error)),
          emitsDone,
        ]),
      );
      channel.receive(_failure('1', [
        {'_tag': 'Interrupt', 'fiberId': 123},
        {'_tag': 'Fail', 'error': error},
      ]));
      await events;
      expect(channel.sent, hasLength(1));
      expect(client.isClosed, isFalse);
    });

    for (final cause in [
      {'_tag': 'Die', 'defect': 'unexpected exception'},
      {'_tag': 'Interrupt', 'fiberId': 123},
    ]) {
      test('fails the request on an Exit with a ${cause['_tag']} cause',
          () async {
        final failure = expectLater(
          client.request('server.probe', {}),
          throwsA(isA<T3RpcException>()
              .having((error) => error.errorTag, 'errorTag', cause['_tag'])),
        );
        channel.receive(_failure('1', [cause]));
        await failure;
        expect(client.isClosed, isFalse);
      });
    }

    test('delivers split and batched chunks in order and acks every chunk',
        () async {
      final values = client.subscribe('orchestration.subscribeShell', {});
      final completed = values.toList();
      channel.receiveText(
        '\u001e{"_tag":"Chunk","requestId":"1","values":["你好',
      );
      expect(channel.sent, hasLength(1));
      channel.receiveText('🌏",2]}');
      expect(channel.sent.last, {'_tag': 'Ack', 'requestId': '1'});
      channel.receive([
        _chunk('1', [3]),
        _chunk('1', [4]),
        _success('1', null),
      ]);
      expect(await completed, ['你好🌏', 2, 3, 4]);
      expect(channel.sent.skip(1), [
        {'_tag': 'Ack', 'requestId': '1'},
        {'_tag': 'Ack', 'requestId': '1'},
        {'_tag': 'Ack', 'requestId': '1'},
      ]);
    });

    test('acks a paused subscription and interrupts it on cancellation',
        () async {
      final values = <Object?>[];
      final subscription = client.subscribe('orchestration.subscribeThread',
          {'threadId': 'one'}).listen(values.add)
        ..pause();
      channel.receive(_chunk('1', [1, 2]));
      expect(values, isEmpty);
      expect(channel.sent.last, {'_tag': 'Ack', 'requestId': '1'});
      await subscription.cancel();
      expect(channel.sent.last, {'_tag': 'Interrupt', 'requestId': '1'});
      channel.receive(_chunk('1', [3]));
      expect(channel.sent.last, {'_tag': 'Ack', 'requestId': '1'});
      channel.receive(_success('1', null));
      expect(client.isClosed, isFalse);
    });

    test('manual close fails pending calls and allows safe cancellation',
        () async {
      final failure = expectLater(
        client.request('server.probe', {}),
        throwsA(transportError(T3RpcTransportFailureReason.closed)),
      );
      final subscription = client
          .subscribe('orchestration.subscribeShell', {}).listen(null)
        ..pause();
      await client.close();
      await subscription.cancel();
      await failure;
      expect(channel.sent, hasLength(2));
      expect(channel.closeCalls, 1);
      await expectLater(
        client.request('server.probe', {}),
        throwsA(transportError(T3RpcTransportFailureReason.closed)),
      );
    });

    test('unexpected peer close fails pending calls', () async {
      final failure = expectLater(
        client.request('server.probe', {}),
        throwsA(transportError(T3RpcTransportFailureReason.closed)),
      );
      await channel.disconnect();
      await failure;
      await client.done;
      expect(client.isClosed, isTrue);
    });

    for (final (name, frame) in <(String, Object?)>[
      ('binary frame', <int>[0x7b, 0x7d]),
      ('invalid JSON', '{"_tag":'),
      ('non-object batch entry', '[{"_tag":"Pong"},true]'),
      ('legacy Chunk field', '{"_tag":"Chunk","requestId":"2","chunk":[1]}'),
      (
        'legacy Exit id',
        '{"_tag":"Exit","id":"1","exit":{"_tag":"Success","value":null}}'
      ),
      (
        'Exit without a value',
        '{"_tag":"Exit","requestId":"1","exit":{"_tag":"Success"}}'
      ),
      (
        'invalid Exit cause',
        '{"_tag":"Exit","requestId":"1","exit":{"_tag":"Failure","cause":[{"_tag":"Fail"}]}}'
      ),
    ]) {
      test('$name fails pending requests and streams', () async {
        final expected =
            transportError(T3RpcTransportFailureReason.malformedFrame);
        final request =
            expectLater(client.request('server.probe', {}), throwsA(expected));
        final stream = expectLater(
          client.subscribe('orchestration.subscribeShell', {}),
          emitsInOrder([emitsError(expected), emitsDone]),
        );
        channel.receiveText(frame);
        await Future.wait([request, stream, client.done]);
        expect(client.isClosed, isTrue);
        expect(channel.closeCalls, 1);
        expect(channel.sent, hasLength(2));
      });
    }

    for (final (frame, reason) in [
      (
        {'_tag': 'Defect', 'defect': 'server crashed'},
        T3RpcTransportFailureReason.serverDefect,
      ),
      (
        {'_tag': 'ClientProtocolError', 'error': 'RPC protocol rejected'},
        T3RpcTransportFailureReason.protocolError,
      ),
    ]) {
      test('${frame['_tag']} fails all calls and closes the socket', () async {
        final expected = transportError(reason);
        final request =
            expectLater(client.request('server.probe', {}), throwsA(expected));
        final stream = expectLater(
          client.subscribe('orchestration.subscribeShell', {}),
          emitsInOrder([emitsError(expected), emitsDone]),
        );
        channel.receive([frame, _success('1', {})]);
        await Future.wait([request, stream, client.done]);
        expect(client.isClosed, isTrue);
        expect(channel.closeCalls, 1);
      });
    }
  });

  test('waits for the handshake and drops a subscription cancelled before it',
      () async {
    final ready = Completer<void>();
    final channel = FakeRpcChannel(ready: ready.future);
    final client = T3EffectRpcClient(channel);
    addTearDown(client.close);

    final request = client.request('server.probe', {});
    await client
        .subscribe('orchestration.subscribeShell', {})
        .listen(null)
        .cancel();
    expect(channel.sent, isEmpty);
    ready.complete();
    await channel.ready;
    expect(channel.sent.single, containsPair('id', '1'));
    channel.receive(_success('1', {}));
    expect(await request, {});
  });

  test('handshake failure reaches pending callers as a transport error',
      () async {
    final ready = Completer<void>();
    final channel = FakeRpcChannel(ready: ready.future);
    final client = T3EffectRpcClient(channel);
    addTearDown(client.close);

    final failure = expectLater(
      client.request('server.probe', {}),
      throwsA(transportError(T3RpcTransportFailureReason.closed)),
    );
    ready.completeError(WebSocketChannelException('Handshake rejected'));
    await failure;
    await client.done;
    expect(channel.sent, isEmpty);
  });

  testWidgets('pings every 5 seconds and treats all text frames as liveness',
      (tester) async {
    final channel = FakeRpcChannel();
    final client = T3EffectRpcClient(channel);
    await tester.pump();
    Object? requestError;
    unawaited(client.request('server.getConfig', {}).then<void>(
      (_) => fail('The request should fail when the socket times out'),
      onError: (Object error) {
        requestError = error;
      },
    ));
    final values = <Object?>[];
    var streamClosed = false;
    var clientDone = false;
    unawaited(client.done.then((_) {
      clientDone = true;
    }));
    final errors = <Object>[];
    client.subscribe('orchestration.subscribeShell', {}).listen(
      values.add,
      onError: errors.add,
      onDone: () => streamClosed = true,
    );

    await tester.pump(const Duration(seconds: 5));
    expect(channel.sent.last, {'_tag': 'Ping'});
    await tester.pump(const Duration(seconds: 9));
    expect(channel.sent.where((message) => message['_tag'] == 'Ping'),
        hasLength(2));
    channel.receive({'_tag': 'Pong'});
    await tester.pump(const Duration(seconds: 14));
    expect(client.isClosed, isFalse);
    channel.receiveText('\u001e{"_tag":"Chunk","requestId":"2","values":[');
    await tester.pump(const Duration(seconds: 14));
    expect(client.isClosed, isFalse);
    expect(values, isEmpty);
    channel.receiveText('"live"]}');
    await tester.pump(const Duration(seconds: 14));
    expect(values, ['live']);
    expect(client.isClosed, isFalse);

    await tester.pump(const Duration(seconds: 1));
    final timeout = transportError(T3RpcTransportFailureReason.pingTimeout);
    expect(requestError, timeout);
    expect(errors, [timeout]);
    expect(streamClosed, isTrue);
    expect(clientDone, isTrue);
    expect(client.isClosed, isTrue);
    expect(channel.closeCalls, 1);
  });
}

Map<String, Object?> _chunk(String id, List<Object?> values) => {
      '_tag': 'Chunk',
      'requestId': id,
      'values': values,
    };

Map<String, Object?> _success(String id, Object? value) => {
      '_tag': 'Exit',
      'requestId': id,
      'exit': {'_tag': 'Success', 'value': value},
    };

Map<String, Object?> _failure(String id, List<Object?> cause) => {
      '_tag': 'Exit',
      'requestId': id,
      'exit': {'_tag': 'Failure', 'cause': cause},
    };

Matcher transportError(T3RpcTransportFailureReason reason) =>
    isA<T3RpcTransportException>()
        .having((error) => error.reason, 'reason', reason);

final class FakeRpcChannel extends Fake implements WebSocketChannel {
  FakeRpcChannel({Future<void>? ready}) : ready = ready ?? Future<void>.value();

  final _incoming = StreamController<Object?>(
    sync: true,
    // Keep cancellation completion in the test's clock zone.
    onCancel: () => Future<void>.value(),
  );
  final _sink = _RecordingSink();

  @override
  final Future<void> ready;

  @override
  Stream<Object?> get stream => _incoming.stream;

  @override
  WebSocketSink get sink => _sink;

  List<Map<String, Object?>> get sent => _sink.sent;
  int get closeCalls => _sink.closeCalls;

  void receive(Object? message) => receiveText(jsonEncode(message));
  void receiveText(Object? frame) => _incoming.add(frame);
  Future<void> disconnect() async => await _incoming.close();
}

final class _RecordingSink extends Fake implements WebSocketSink {
  final sent = <Map<String, Object?>>[];
  int closeCalls = 0;

  @override
  void add(Object? data) {
    if (closeCalls != 0) throw StateError('Sink is closed');
    sent.add(jsonDecode(data as String) as Map<String, Object?>);
  }

  @override
  Future<void> close([int? closeCode, String? closeReason]) async {
    closeCalls++;
  }
}
