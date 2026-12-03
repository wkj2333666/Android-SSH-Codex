import 'dart:async';
import 'dart:convert';

import 'package:web_socket_channel/web_socket_channel.dart';

import '../../diagnostics.dart';
import 't3_rpc_errors.dart';
import 't3_socket_frame_joiner.dart';

final class T3EffectRpcClient {
  T3EffectRpcClient(
    this._channel, {
    Duration pingInterval = const Duration(seconds: 5),
    Duration pingTimeout = const Duration(seconds: 15),
  }) : _pingTimeout = pingTimeout {
    _incoming = _channel.stream.listen(
      _receive,
      onError: _socketError,
      onDone: () => _shutdown(const T3RpcTransportException(
        reason: T3RpcTransportFailureReason.closed,
        message: 'WebSocket disconnected',
      )),
    );
    _resetLiveness();
    unawaited(_channel.ready.then<void>((_) {
      if (isClosed) return;
      _ready = true;
      _pingTimer =
          Timer.periodic(pingInterval, (_) => _send('{"_tag":"Ping"}'));
      for (final id in _pending.keys.toList()) {
        final call = _pending[id];
        if (call == null) continue;
        final frame = call.queuedFrame!;
        call.queuedFrame = null;
        if (!_send(frame)) return;
      }
    }, onError: _socketError));
  }

  final WebSocketChannel _channel;
  final Duration _pingTimeout;
  final _joiner = T3SocketFrameJoiner();
  final _pending = <String, _PendingCall>{};
  final _done = Completer<void>();
  final _closed = Completer<T3RpcTransportException>();
  late final StreamSubscription<Object?> _incoming;
  Timer? _pingTimer;
  Timer? _livenessTimer;
  T3RpcTransportException? _closeReason;
  bool _ready = false;
  int _lastId = 0;

  bool get isClosed => _closeReason != null;

  /// Reports shutdown before the channel finishes closing.
  Future<T3RpcTransportException> get closed => _closed.future;
  Future<void> get done => _done.future;

  Future<Object?> request(String tag, Map<String, Object?> payload) {
    final result = Completer<Object?>();
    _start(
      (++_lastId).toString(),
      _PendingCall(tag, result.complete, result.completeError),
      payload,
    );
    return result.future;
  }

  Stream<Object?> subscribe(String tag, Map<String, Object?> payload) {
    String? requestId;
    final stream = StreamController<Object?>();
    stream.onListen = () {
      final id = requestId = (++_lastId).toString();
      _start(
        id,
        _PendingCall(
          tag,
          (_) => unawaited(stream.close()),
          (error) {
            stream.addError(error);
            unawaited(stream.close());
          },
          onChunk: stream.add,
        ),
        payload,
      );
    };
    stream.onCancel = () {
      final call = _pending.remove(requestId);
      if (call != null && call.queuedFrame == null && !isClosed) {
        _send(jsonEncode({'_tag': 'Interrupt', 'requestId': requestId}));
      }
    };
    return stream.stream;
  }

  Future<void> close() {
    _shutdown(const T3RpcTransportException(
      reason: T3RpcTransportFailureReason.closed,
      message: 'RPC client closed',
    ));
    return done;
  }

  void _start(
    String id,
    _PendingCall call,
    Map<String, Object?> payload,
  ) {
    if (_closeReason case final reason?) {
      call.fail(reason);
      return;
    }
    final String frame;
    try {
      frame = jsonEncode({
        '_tag': 'Request',
        'id': id,
        'tag': call.method,
        'payload': payload,
        'headers': [],
      });
    } on JsonUnsupportedObjectError catch (error) {
      call.fail(T3RpcException(
        method: call.method,
        errorTag: 'InvalidPayload',
        message: 'Request payload is not JSON encodable',
        rawError: error,
      ));
      return;
    }
    _pending[id] = call;
    if (_ready) {
      _send(frame);
    } else {
      call.queuedFrame = frame;
    }
  }

  bool _send(String frame) {
    try {
      _channel.sink.add(frame);
      return true;
    } catch (error) {
      _socketError(error);
      return false;
    }
  }

  void _resetLiveness() {
    _livenessTimer?.cancel();
    _livenessTimer = Timer(_pingTimeout, () {
      _shutdown(T3RpcTransportException(
        reason: T3RpcTransportFailureReason.pingTimeout,
        message: 'No WebSocket frames received for $_pingTimeout',
      ));
    });
  }

  void _receive(Object? incoming) {
    if (isClosed) return;
    _resetLiveness();
    try {
      if (incoming is! String) {
        _malformed('Expected a WebSocket text frame');
      }
      final frame = _joiner.add(incoming);
      if (frame == null) return;
      final Object? decoded = jsonDecode(frame);
      final messages = decoded is List<Object?> ? decoded : [decoded];
      for (final message in messages) {
        _handleMessage(message);
        if (isClosed) return;
      }
    } on FormatException catch (error) {
      _shutdown(T3RpcTransportException(
        reason: T3RpcTransportFailureReason.malformedFrame,
        message: error.message,
      ));
    } on T3RpcTransportException catch (error) {
      _shutdown(error);
    }
  }

  void _handleMessage(Object? message) {
    switch (message) {
      case {'_tag': 'Pong'}:
        return;
      case {
            '_tag': 'Chunk',
            'requestId': final String id,
            'values': final List<Object?> values,
          }
          when id.isNotEmpty && values.isNotEmpty:
        final call = _pending[id];
        if (call != null) {
          final emit = call.onChunk;
          if (emit == null) _malformed('Chunk for unary RPC ${call.method}');
          values.forEach(emit);
          _send(jsonEncode({'_tag': 'Ack', 'requestId': id}));
        }
      case {'_tag': 'Exit', 'requestId': final String id, 'exit': final exit}
          when id.isNotEmpty:
        _handleExit(id, exit);
      case {'_tag': 'Defect', 'defect': final defect}:
        throw T3RpcTransportException(
          reason: T3RpcTransportFailureReason.serverDefect,
          message: 'Server Defect: $defect',
        );
      case {'_tag': 'ClientProtocolError', 'error': final error}:
        throw T3RpcTransportException(
          reason: T3RpcTransportFailureReason.protocolError,
          message: 'Server ClientProtocolError: $error',
        );
      default:
        final tag = message is Map<String, Object?> ? message['_tag'] : null;
        _malformed('Invalid server RPC envelope (tag: $tag)');
    }
  }

  void _handleExit(String id, Object? exit) {
    final call = _pending[id];
    switch (exit) {
      case final Map<String, Object?> success when success['_tag'] == 'Success':
        final value = success['value'];
        if (call?.onChunk != null && value != null) {
          _malformed('Stream Exit.Success must have a null value');
        }
        _pending.remove(id);
        call?.succeed(value);
      case {'_tag': 'Failure', 'cause': final List<Object?> cause}:
        final failure = _decodeFailure(call?.method ?? 'request $id', cause);
        _pending.remove(id);
        call?.fail(failure);
      default:
        _malformed('Invalid Exit for request $id');
    }
  }

  T3RpcException _decodeFailure(String method, List<Object?> cause) {
    T3RpcException? failure;
    for (final reason in cause) {
      final error = switch (reason) {
        {'_tag': 'Fail', 'error': final error} => _decodeFail(method, error),
        {'_tag': 'Die', 'defect': final defect} => T3RpcException(
            method: method,
            errorTag: 'Die',
            message: 'RPC handler defect: $defect',
            rawError: defect,
          ),
        final Map<String, Object?> interrupt
            when interrupt['_tag'] == 'Interrupt' =>
          _decodeInterrupt(method, interrupt),
        _ => _malformed('Invalid Exit.Failure cause for $method'),
      };
      if (failure == null || error is T3RpcAuthorizationException) {
        failure = error;
      }
    }
    return failure ??
        T3RpcException(
          method: method,
          errorTag: 'Failure',
          message: 'RPC failed with an empty cause',
          rawError: cause,
        );
  }

  T3RpcException _decodeInterrupt(String method, Map<String, Object?> reason) {
    final fiberId = reason['fiberId'];
    if (fiberId != null && fiberId is! num) {
      _malformed('Invalid Exit.Failure cause for $method');
    }
    return T3RpcException(
      method: method,
      errorTag: 'Interrupt',
      message: fiberId == null
          ? 'RPC handler interrupted'
          : 'RPC handler interrupted by fiber $fiberId',
      rawError: reason,
    );
  }

  T3RpcException _decodeFail(String method, Object? error) {
    if (error is Map<String, Object?>) {
      final tag = error['_tag'];
      final message = error['message'];
      if (tag == 'EnvironmentAuthorizationError') {
        final scope = error['requiredScope'];
        final permission = error['requiredPermission'];
        if (message is! String ||
            scope is! String ||
            (permission != null && permission is! String)) {
          _malformed('Invalid EnvironmentAuthorizationError for $method');
        }
        return T3RpcAuthorizationException(
          method: method,
          message: message,
          rawError: error,
          requiredScope: scope,
          requiredPermission: permission as String?,
        );
      }
      if (tag is String && message is String) {
        return T3RpcException(
          method: method,
          errorTag: tag,
          message: message,
          rawError: error,
        );
      }
    }
    return T3RpcException(
      method: method,
      errorTag: 'Fail',
      message: 'RPC handler failed: $error',
      rawError: error,
    );
  }

  Never _malformed(String message) => throw T3RpcTransportException(
        reason: T3RpcTransportFailureReason.malformedFrame,
        message: message,
      );

  void _socketError(Object error) => _shutdown(T3RpcTransportException(
        reason: T3RpcTransportFailureReason.closed,
        message: 'WebSocket failed: $error',
      ));

  void _shutdown(T3RpcTransportException reason) {
    if (isClosed) return;
    _closeReason = reason;
    _closed.complete(reason);
    _pingTimer?.cancel();
    _livenessTimer?.cancel();
    _joiner.reset();
    for (final call in _pending.values) {
      call.fail(reason);
    }
    _pending.clear();
    _done.complete(_closeChannel());
  }

  Future<void> _closeChannel() => Future.wait<void>([
        _cleanup(() async {
          await _channel.sink.close();
        }),
        _cleanup(_incoming.cancel),
      ]);

  Future<void> _cleanup(Future<void> Function() action) async {
    try {
      await action();
    } catch (error) {
      Diagnostics.record('t3.rpc.closeError', {'error': error.toString()});
    }
  }
}

final class _PendingCall {
  _PendingCall(this.method, this.succeed, this.fail, {this.onChunk});

  final String method;
  final void Function(Object?) succeed;
  final void Function(Exception) fail;
  final void Function(Object?)? onChunk;
  String? queuedFrame;
}
