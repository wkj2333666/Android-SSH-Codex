class T3RpcException implements Exception {
  const T3RpcException({
    required this.method,
    required this.errorTag,
    required this.message,
    required this.rawError,
  });

  final String method;
  final String errorTag;
  final String message;
  final Object? rawError;

  @override
  String toString() => 'T3 RPC $method failed ($errorTag): $message';
}

final class T3RpcAuthorizationException extends T3RpcException {
  const T3RpcAuthorizationException({
    required super.method,
    required super.message,
    required super.rawError,
    required this.requiredScope,
    this.requiredPermission,
  }) : super(errorTag: 'EnvironmentAuthorizationError');

  final String requiredScope;
  final String? requiredPermission;
}

enum T3RpcTransportFailureReason {
  closed,
  pingTimeout,
  protocolError,
  serverDefect,
  malformedFrame,
}

final class T3RpcTransportException implements Exception {
  const T3RpcTransportException({
    required this.reason,
    required this.message,
  });

  final T3RpcTransportFailureReason reason;
  final String message;

  @override
  String toString() => 'T3 RPC transport failed (${reason.name}): $message';
}
