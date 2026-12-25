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
    T3SendMode sendMode = T3SendMode.auto,
    String? targetRunId,
    String? sourcePlanThreadId,
    String? sourcePlanId,
  }) =>
      {
        ..._command('message.dispatch', commandId, threadId),
        'createdBy': 'user',
        'creationSource': 'mobile',
        'messageId': _nonEmpty(messageId, 'messageId'),
        'text': text,
        'attachments': attachments,
        'modelSelection': modelSelection.toJson(),
        'dispatchMode': switch (sendMode) {
          T3SendMode.auto => {'type': 'start_immediately'},
          T3SendMode.steer => {
              'type': 'steer_active',
              'targetRunId': _nonEmpty(targetRunId, 'targetRunId'),
            },
          T3SendMode.queue => {'type': 'queue_after_active'},
        },
        if (sendMode == T3SendMode.queue) 'explicitQueue': true,
        'deliveryIntent': sendMode == T3SendMode.steer ? 'steer' : 'auto',
        if (sourcePlanThreadId != null || sourcePlanId != null)
          'sourcePlanRef': {
            'threadId': _nonEmpty(sourcePlanThreadId, 'sourcePlanThreadId'),
            'planId': _nonEmpty(sourcePlanId, 'sourcePlanId'),
          },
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

  static Map<String, Object?> deleteThread({
    required String commandId,
    required String threadId,
    bool? onlyIfUnused,
  }) =>
      {
        ..._command('thread.delete', commandId, threadId),
        if (onlyIfUnused != null) 'onlyIfUnused': onlyIfUnused,
      };

  static Map<String, Object?> settleThread({
    required String commandId,
    required String threadId,
    String? expectedLatestRunId,
  }) =>
      {
        ..._command('thread.settle', commandId, threadId),
        if (expectedLatestRunId != null)
          'expectedLatestRunId': _nonEmpty(
            expectedLatestRunId,
            'expectedLatestRunId',
          ),
      };

  static Map<String, Object?> unsettleThread({
    required String commandId,
    required String threadId,
  }) =>
      {..._command('thread.unsettle', commandId, threadId), 'reason': 'user'};

  static Map<String, Object?> visitThread({
    required String commandId,
    required String threadId,
    required DateTime visitedAt,
    bool? opened,
  }) =>
      {
        ..._command('thread.visit', commandId, threadId),
        'visitedAt': visitedAt.toUtc().toIso8601String(),
        if (opened != null) 'opened': opened,
      };

  static Map<String, Object?> markThreadUnread({
    required String commandId,
    required String threadId,
  }) =>
      _command('thread.mark-unread', commandId, threadId);

  static Map<String, Object?> forkThread({
    required String commandId,
    required String sourceThreadId,
    required String targetThreadId,
    String? title,
    DateTime? createdAt,
  }) =>
      {
        'type': 'thread.fork',
        'commandId': _nonEmpty(commandId, 'commandId'),
        'createdBy': 'user',
        'creationSource': 'mobile',
        'sourceThreadId': _nonEmpty(sourceThreadId, 'sourceThreadId'),
        'targetThreadId': _nonEmpty(targetThreadId, 'targetThreadId'),
        'sourcePoint': {'type': 'latest_stable'},
        if (title != null) 'title': _nonEmpty(title, 'title'),
        if (createdAt != null) 'createdAt': createdAt.toUtc().toIso8601String(),
      };

  static Map<String, Object?> rollbackCheckpoint({
    required String commandId,
    required String threadId,
    required String scopeId,
    required String checkpointId,
    bool? restoreFiles,
  }) =>
      {
        ..._command('checkpoint.rollback', commandId, threadId),
        'scopeId': _nonEmpty(scopeId, 'scopeId'),
        'checkpointId': _nonEmpty(checkpointId, 'checkpointId'),
        if (restoreFiles != null) 'restoreFiles': restoreFiles,
      };

  static Map<String, Object?> createProject({
    required String commandId,
    required String projectId,
    required String title,
    required String workspaceRoot,
    bool? createWorkspaceRootIfMissing,
  }) =>
      {
        ..._projectMutation('project.create', commandId, projectId),
        'title': _nonEmpty(title, 'title'),
        'workspaceRoot': _nonEmpty(workspaceRoot, 'workspaceRoot'),
        if (createWorkspaceRootIfMissing != null)
          'createWorkspaceRootIfMissing': createWorkspaceRootIfMissing,
      };

  static Map<String, Object?> updateProject({
    required String commandId,
    required String projectId,
    String? title,
    bool? pinned,
    bool? archived,
  }) {
    if (title == null && pinned == null && archived == null) {
      throw ArgumentError('At least one project update field is required');
    }
    return {
      ..._projectMutation('project.update', commandId, projectId),
      if (title != null) 'title': _nonEmpty(title, 'title'),
      if (pinned != null) 'pinned': pinned,
      if (archived != null) 'archived': archived,
    };
  }

  static Map<String, Object?> deleteProject({
    required String commandId,
    required String projectId,
    bool? force,
    List<String>? expectedThreadIds,
    int? snapshotSequence,
  }) =>
      {
        ..._projectMutation('project.delete', commandId, projectId),
        if (force != null) 'force': force,
        if (expectedThreadIds != null) 'expectedThreadIds': expectedThreadIds,
        if (snapshotSequence != null) 'snapshotSequence': snapshotSequence,
      };

  static Map<String, Object?> answerSecretRequestSingle({
    required String threadId,
    required String turnItemId,
    required String secret,
  }) {
    if (secret.trim().isEmpty) {
      throw ArgumentError('Secret must be non-empty', 'secret');
    }
    return {
      ..._requestTarget(threadId, turnItemId),
      'answer': {'type': 'save', 'secret': secret},
    };
  }

  static Map<String, Object?> answerSecretRequestFields({
    required String threadId,
    required String turnItemId,
    required Map<String, String> values,
  }) {
    if (values.isEmpty ||
        values.entries.any(
          (entry) => entry.key.trim().isEmpty || entry.value.trim().isEmpty,
        )) {
      throw ArgumentError('Provide non-empty field names and values', 'values');
    }
    return {
      ..._requestTarget(threadId, turnItemId),
      'answer': {
        'type': 'save',
        'values': Map<String, String>.unmodifiable(values),
      },
    };
  }

  static Map<String, Object?> declineSecretRequest({
    required String threadId,
    required String turnItemId,
  }) =>
      {
        ..._requestTarget(threadId, turnItemId),
        'answer': {'type': 'decline'},
      };

  static Map<String, Object?> answerFeedbackRequest({
    required String threadId,
    required String turnItemId,
    required bool send,
    bool? includeConversation,
  }) =>
      {
        ..._requestTarget(threadId, turnItemId),
        'answer': send ? 'send' : 'decline',
        if (send && includeConversation != null)
          'includeConversation': includeConversation,
      };

  static Map<String, Object?> _requestTarget(
    String threadId,
    String turnItemId,
  ) =>
      {
        'threadId': _nonEmpty(threadId, 'threadId'),
        'turnItemId': _nonEmpty(turnItemId, 'turnItemId'),
      };

  static Map<String, Object?> _projectMutation(
    String type,
    String commandId,
    String projectId,
  ) =>
      {
        'type': type,
        'commandId': _nonEmpty(commandId, 'commandId'),
        'projectId': _nonEmpty(projectId, 'projectId'),
      };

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

  static String _nonEmpty(String? value, String name) {
    if (value == null || value.trim().isEmpty) {
      throw ArgumentError.value(value, name, 'Must be non-empty');
    }
    return value;
  }
}
