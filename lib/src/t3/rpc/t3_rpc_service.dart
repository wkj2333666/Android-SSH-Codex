import 't3_effect_rpc_client.dart';
import 't3_rpc_errors.dart';

final class T3RpcService {
  const T3RpcService(this._client);

  final T3EffectRpcClient _client;

  Future<Map<String, Object?>> serverProbe() => _request('server.probe', {});

  Future<Map<String, Object?>> serverGetConfig() =>
      _request('server.getConfig', {});

  Stream<Map<String, Object?>> subscribeShell({
    int? afterSequence,
    bool requestCompletionMarker = true,
    bool omitIdleSubagents = true,
  }) =>
      _subscribe('orchestration.subscribeShell', {
        if (afterSequence != null) 'afterSequence': afterSequence,
        if (requestCompletionMarker) 'requestCompletionMarker': true,
        if (omitIdleSubagents) 'omitIdleSubagents': true,
      });

  Stream<Map<String, Object?>> subscribeThread(
    String threadId, {
    int? afterSequence,
    bool requestCompletionMarker = true,
    bool acceptBoundedSnapshot = true,
  }) =>
      _subscribe('orchestration.subscribeThread', {
        'threadId': threadId,
        if (afterSequence != null) 'afterSequence': afterSequence,
        if (requestCompletionMarker) 'requestCompletionMarker': true,
        if (acceptBoundedSnapshot) 'acceptBoundedSnapshot': true,
      });

  Future<Map<String, Object?>> dispatchCommand(Map<String, Object?> command) =>
      _request('orchestration.dispatchCommand', command);

  Future<Map<String, Object?>> forceStopThread(String threadId) =>
      _request('orchestration.forceStopThread', {'threadId': threadId});

  Future<Map<String, Object?>> attachmentsCreateUploadUrl(
    Map<String, Object?> payload,
  ) =>
      _request('attachments.createUploadUrl', payload);

  Future<void> attachmentsDelete(String attachmentId) async {
    await _client.request('attachments.delete', {'attachmentId': attachmentId});
  }

  Future<Map<String, Object?>> _request(
    String tag,
    Map<String, Object?> payload,
  ) async =>
      _expectObject(tag, await _client.request(tag, payload));

  Stream<Map<String, Object?>> _subscribe(
    String tag,
    Map<String, Object?> payload,
  ) =>
      _client.subscribe(tag, payload).map((value) => _expectObject(tag, value));

  Map<String, Object?> _expectObject(String tag, Object? value) {
    if (value is Map<String, Object?>) return value;
    throw T3RpcTransportException(
      reason: T3RpcTransportFailureReason.malformedFrame,
      message: '$tag returned a value that is not a JSON object',
    );
  }
}
