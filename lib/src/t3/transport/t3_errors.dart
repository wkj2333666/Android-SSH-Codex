enum T3DiscoveryFailureReason {
  binaryNotFound,
  serverNotRunning,
  invalidRuntimeRecord,
  startFailed,
  commandFailed,
}

final class T3DiscoveryException implements Exception {
  const T3DiscoveryException({
    required this.reason,
    required this.message,
    this.exitCode,
    this.stderrTail,
  });

  final T3DiscoveryFailureReason reason;
  final String message;
  final int? exitCode;
  final String? stderrTail;

  @override
  String toString() => 'T3DiscoveryException(${reason.name}): $message';
}

enum T3AuthFailureReason {
  pairingFailed,
  tokenExchangeFailed,
  unauthorized,
  ticketFailed,
  invalidResponse,
}

final class T3AuthException implements Exception {
  const T3AuthException({
    required this.reason,
    required this.message,
    this.statusCode,
  });

  final T3AuthFailureReason reason;
  final String message;
  final int? statusCode;

  @override
  String toString() => 'T3AuthException(${reason.name}): $message';
}

final class T3ProtocolMismatchException implements Exception {
  const T3ProtocolMismatchException({
    required this.expectedVersion,
    required this.actualVersion,
    required this.message,
  });

  final int expectedVersion;
  final Object? actualVersion;
  final String message;

  @override
  String toString() => 'T3ProtocolMismatchException: $message';
}

final class T3HttpException implements Exception {
  const T3HttpException({
    required this.uri,
    required this.message,
    this.statusCode,
    this.body,
  });

  final int? statusCode;
  final Uri uri;
  final String message;
  final String? body;

  @override
  String toString() => 'T3HttpException: $message';
}
