import 't3_server_config.dart';
import 't3_thread_models.dart';

/// Builds dispatch payloads with the caller's unique command and entity IDs.
abstract final class T3Commands {
  static Map<String, Object?> createThread({
    required String commandId,
    required String threadId,
    required String projectId,
    required String title,
    required T3ModelSelection modelSelection,
    required T3RuntimeMode runtimeMode,
    required T3InteractionMode interactionMode,
    String? branch,
    String? worktreePath,
    required DateTime createdAt,
  }) =>
      {
        ..._command('thread.create', commandId, threadId),
        'createdBy': 'user',
        'creationSource': 'mobile',
        'projectId': _nonEmpty(projectId, 'projectId'),
        'title': _nonEmpty(title, 'title'),
        'modelSelection': modelSelection.toJson(),
        'runtimeMode': runtimeMode.wire,
        'interactionMode': interactionMode.wire,
        'branch': branch,
        'worktreePath': worktreePath,
        'createdAt': createdAt.toUtc().toIso8601String(),
      };

  static Map<String, Object?> dispatchMessage({
    required String commandId,
    required String threadId,
    required String messageId,
    required String text,
    List<Map<String, Object?>> attachments = const [],
    required T3ModelSelection modelSelection,
  }) =>
      {
        ..._command('message.dispatch', commandId, threadId),
        'createdBy': 'user',
        'creationSource': 'mobile',
        'messageId': _nonEmpty(messageId, 'messageId'),
        'text': text,
        'attachments': attachments,
        'modelSelection': modelSelection.toJson(),
        'dispatchMode': {'type': 'start_immediately'},
        // Let the server resolve sends against its current active run.
        'deliveryIntent': 'auto',
      };

  static Map<String, Object?> interruptRun({
    required String commandId,
    required String threadId,
    required String runId,
  }) =>
      {
        ..._command('run.interrupt', commandId, threadId),
        'runId': _nonEmpty(runId, 'runId'),
      };

  static Map<String, Object?> respondToRuntimeRequest({
    required String commandId,
    required String threadId,
    required String requestId,
    T3ApprovalDecision? decision,
    String? feedback,
    Map<String, List<String>>? answers,
  }) =>
      {
        ..._command('runtime-request.respond', commandId, threadId),
        'requestId': _nonEmpty(requestId, 'requestId'),
        if (decision != null) 'decision': decision.name,
        if (feedback != null) 'feedback': feedback,
        if (answers != null) 'answers': answers,
      };

  static Map<String, Object?> dismissUserInput({
    required String commandId,
    required String threadId,
    required String requestId,
  }) =>
      {
        ..._command('thread.user-input.dismiss', commandId, threadId),
        'requestId': _nonEmpty(requestId, 'requestId'),
      };

  static Map<String, Object?> setModelSelection({
    required String commandId,
    required String threadId,
    required T3ModelSelection modelSelection,
  }) =>
      {
        ..._command('thread.model-selection.set', commandId, threadId),
        'modelSelection': modelSelection.toJson(),
      };

  static Map<String, Object?> setRuntimeMode({
    required String commandId,
    required String threadId,
    required T3RuntimeMode runtimeMode,
  }) =>
      {
        ..._command('thread.runtime-mode.set', commandId, threadId),
        'runtimeMode': runtimeMode.wire,
      };

  static Map<String, Object?> setInteractionMode({
    required String commandId,
    required String threadId,
    required T3InteractionMode interactionMode,
  }) =>
      {
        ..._command('thread.interaction-mode.set', commandId, threadId),
        'interactionMode': interactionMode.wire,
      };

  static Map<String, Object?> renameThread({
    required String commandId,
    required String threadId,
    required String title,
  }) =>
      {
        ..._command('thread.metadata.update', commandId, threadId),
        'title': _nonEmpty(title, 'title'),
      };

  static Map<String, Object?> archiveThread({
    required String commandId,
    required String threadId,
  }) =>
      _command('thread.archive', commandId, threadId);

  static Map<String, Object?> unarchiveThread({
    required String commandId,
    required String threadId,
  }) =>
      _command('thread.unarchive', commandId, threadId);

  static Map<String, Object?> pinThread({
    required String commandId,
    required String threadId,
  }) =>
      _command('thread.pin', commandId, threadId);

  static Map<String, Object?> unpinThread({
    required String commandId,
    required String threadId,
  }) =>
      _command('thread.unpin', commandId, threadId);

  static Map<String, Object?> _command(
    String type,
    String commandId,
    String threadId,
  ) =>
      {
        'type': type,
        'commandId': _nonEmpty(commandId, 'commandId'),
        'threadId': _nonEmpty(threadId, 'threadId'),
      };

  static String _nonEmpty(String value, String name) {
    if (value.trim().isEmpty) {
      throw ArgumentError.value(value, name, 'Must be non-empty');
    }
    return value;
  }
}
