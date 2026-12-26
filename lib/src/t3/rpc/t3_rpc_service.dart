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

  Future<void> secretsAnswerRequest(Map<String, Object?> payload) async {
    await _client.request('secrets.answerRequest', payload);
  }

  Future<void> agentFeedbackAnswerRequest(Map<String, Object?> payload) async {
    await _client.request('agentFeedback.answerRequest', payload);
  }

  Future<Map<String, Object?>> assetsCreateUrl(Map<String, Object?> payload) =>
      _request('assets.createUrl', payload);

  Future<Map<String, Object?>> getArchivedShellSnapshot() =>
      _request('orchestration.getArchivedShellSnapshot', {});

  Future<Map<String, Object?>> getThreadFamily(String threadId) =>
      _request('orchestration.getThreadFamily', {'threadId': threadId});

  Future<Map<String, Object?>> getFullThreadDiff({
    required String threadId,
    required int toTurnCount,
    bool? ignoreWhitespace,
  }) =>
      _request('orchestration.getFullThreadDiff', {
        'threadId': threadId,
        'toTurnCount': toTurnCount,
        if (ignoreWhitespace != null) 'ignoreWhitespace': ignoreWhitespace,
      });

  Future<Map<String, Object?>> getTurnDiff({
    required String threadId,
    required int fromTurnCount,
    required int toTurnCount,
    bool? ignoreWhitespace,
  }) =>
      _request('orchestration.getTurnDiff', {
        'threadId': threadId,
        'fromTurnCount': fromTurnCount,
        'toTurnCount': toTurnCount,
        if (ignoreWhitespace != null) 'ignoreWhitespace': ignoreWhitespace,
      });

  Stream<Map<String, Object?>> subscribeCommandOutput({
    required String threadId,
    required String itemId,
  }) =>
      _subscribe('orchestration.subscribeCommandOutput', {
        'threadId': threadId,
        'itemId': itemId,
      });

  Stream<Map<String, Object?>?> subscribePromptSuggestion(String threadId) {
    const tag = 'orchestration.subscribePromptSuggestion';
    return _client.subscribe(tag, {'threadId': threadId}).map(
        (value) => value == null ? null : _expectObject(tag, value));
  }

  Future<Map<String, Object?>> projectsCreateNew({required String name}) =>
      _request('projects.createNew', {'name': name});

  Future<Map<String, Object?>> projectsMutate(Map<String, Object?> mutation) =>
      _request('projects.mutate', mutation);

  Future<Map<String, Object?>> searchThreads({
    required String query,
    List<String>? projectIds,
    int? limit,
    bool? titlesOnly,
  }) =>
      _request('orchestration.searchThreads', {
        'query': query,
        if (projectIds != null) 'projectIds': projectIds,
        if (limit != null) 'limit': limit,
        if (titlesOnly != null) 'titlesOnly': titlesOnly,
      });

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
