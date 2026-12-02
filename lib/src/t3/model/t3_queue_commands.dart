import 't3_server_config.dart';
import 't3_shell_models.dart';
import 't3_thread_models.dart';
import 't3_turn_item.dart';

/// Builds queue dispatch payloads using the caller's command and entity IDs.
abstract final class T3QueueCommands {
  static Map<String, Object?> promoteToSteer({
    required String commandId,
    required String threadId,
    required String queuedRunId,
    required String targetRunId,
  }) =>
      {
        ..._command('queued-message.promote-to-steer', commandId, threadId),
        'queuedRunId': _requireId(queuedRunId, 'queuedRunId'),
        'targetRunId': _requireId(targetRunId, 'targetRunId'),
      };

  static Map<String, Object?> cancelQueuedRun({
    required String commandId,
    required String threadId,
    required String runId,
  }) =>
      {
        ..._command('queued-run.cancel', commandId, threadId),
        'runId': _requireId(runId, 'runId'),
      };

  static Map<String, Object?> editQueuedRun({
    required String commandId,
    required String threadId,
    required String runId,
    required String text,
    T3ModelSelection? modelSelection,
    List<Map<String, Object?>>? attachments,
  }) =>
      {
        ..._command('queued-run.edit', commandId, threadId),
        'runId': _requireId(runId, 'runId'),
        'text': text,
        if (modelSelection != null) 'modelSelection': modelSelection.toJson(),
        if (attachments != null) 'attachments': attachments,
      };

  static Map<String, Object?> resumeQueue({
    required String commandId,
    required String threadId,
  }) =>
      _command('queue.resume', commandId, threadId);

  static Map<String, Object?> _command(
    String type,
    String commandId,
    String threadId,
  ) =>
      {
        'type': type,
        'commandId': _requireId(commandId, 'commandId'),
        'threadId': _requireId(threadId, 'threadId'),
      };

  static String _requireId(String value, String name) {
    if (value.trim().isEmpty) {
      throw ArgumentError.value(value, name, 'Must be non-empty');
    }
    return value;
  }
}

final class T3QueuedRunView {
  const T3QueuedRunView({
    required this.run,
    required this.prompt,
    required this.position,
  });

  final T3Run run;
  final String prompt;
  final int position;

  static List<T3QueuedRunView> fromProjection(T3ThreadProjection projection) {
    final promptsByRunId = <String, String>{};
    for (final item in projection.turnItems.whereType<T3UserMessageItem>()) {
      if (item.runId case final runId?) {
        promptsByRunId.putIfAbsent(runId, () => item.text);
      }
    }
    final messagesById = {
      for (final message in projection.messages) message['id']: message,
    };

    String promptFor(T3Run run) {
      if (promptsByRunId[run.id] case final prompt?) return prompt;
      final messageId = run.userMessageId;
      final message = messageId == null ? null : messagesById[messageId];
      return message == null
          ? ''
          : T3Wire.asString(message['text'], 'Message.text');
    }

    final queuedRuns = [
      for (final run in projection.runs)
        if (run.status == T3RunStatus.queued)
          T3QueuedRunView(
            run: run,
            prompt: promptFor(run),
            position: run.queuePosition ?? run.ordinal,
          ),
    ];
    queuedRuns.sort((a, b) {
      final byPosition = a.position.compareTo(b.position);
      return byPosition != 0
          ? byPosition
          : a.run.ordinal.compareTo(b.run.ordinal);
    });
    return List.unmodifiable(queuedRuns);
  }
}
