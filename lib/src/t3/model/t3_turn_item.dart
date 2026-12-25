import 't3_server_config.dart';

// The T3 JSON codec can encode explicitly undefined optional fields as null.
sealed class T3TurnItem {
  T3TurnItem._(T3Wire wire)
      : id = wire.id('id'),
        threadId = wire.id('threadId'),
        runId = wire.nullable<String>('runId'),
        nodeId = wire.nullable<String>('nodeId'),
        ordinal = wire.integer('ordinal'),
        type = wire.id('type'),
        title = wire.nullable<String>('title'),
        status = wire.literal('status', const [
          'idle',
          'pending',
          'running',
          'waiting',
          'completed',
          'failed',
          'cancelled',
          'interrupted',
        ]),
        startedAt = wire.nullableDate('startedAt'),
        completedAt = wire.nullableDate('completedAt'),
        updatedAt = wire.date('updatedAt');

  factory T3TurnItem.fromJson(Map<String, Object?> json) {
    final wire = T3Wire(json, 'TurnItem');
    return switch (wire.id('type')) {
      'user_message' => T3UserMessageItem._(wire),
      'assistant_message' => T3AssistantMessageItem._(wire),
      'reasoning' => T3ReasoningItem._(wire),
      'proposed_plan' => T3ProposedPlanItem._(wire),
      'todo_list' => T3TodoListItem._(wire),
      'command_execution' => T3CommandExecutionItem._(wire),
      'file_change' => T3FileChangeItem._(wire),
      'file_search' => T3FileSearchItem._(wire),
      'web_search' => T3WebSearchItem._(wire),
      'approval_request' => T3ApprovalRequestItem._(wire),
      'user_input_request' => T3UserInputRequestItem._(wire),
      'secret_request' => T3SecretRequestItem._(wire),
      'link_request' => T3LinkRequestItem._(wire),
      'feedback_request' => T3FeedbackRequestItem._(wire),
      'handoff_request' => T3HandoffRequestItem._(wire),
      'fork' => T3ForkItem._(wire),
      'thread_created' => T3ThreadCreatedItem._(wire),
      'subagent' => T3SubagentItem._(wire),
      'dynamic_tool' => T3DynamicToolItem._(wire),
      'checkpoint' ||
      'notification' ||
      'compaction' ||
      'handoff' =>
        T3WorkNoteItem._(wire),
      'error' => T3ErrorItem._(wire),
      'system_notice' => T3SystemNoticeItem._(wire),
      'run_interrupt_request' ||
      'run_interrupt_result' =>
        T3RunInterruptItem._(wire),
      _ => T3UnknownTurnItem._(wire),
    };
  }

  final String id;
  final String threadId;
  final String? runId;
  final String? nodeId;
  final int ordinal;
  final String type;
  final String? title;
  final String status;
  final DateTime? startedAt;
  final DateTime? completedAt;
  final DateTime updatedAt;

  static int compare(T3TurnItem a, T3TurnItem b) {
    final byOrdinal = a.ordinal.compareTo(b.ordinal);
    return byOrdinal == 0 ? a.id.compareTo(b.id) : byOrdinal;
  }
}

final class T3UserMessageItem extends T3TurnItem {
  T3UserMessageItem._(super.wire)
      : messageId = wire.id('messageId'),
        text = wire.required<String>('text'),
        inputIntent = wire.literal('inputIntent', const [
          'turn_start',
          'queued_turn',
          'steer',
          'promoted_queued_to_steer',
        ]),
        attachments = _records(wire, 'attachments', (attachment) {
          attachment.id('id');
          attachment.id('type');
        }),
        super._();

  final String messageId;
  final String text;
  final String inputIntent;
  final List<Map<String, Object?>> attachments;
}

final class T3AssistantMessageItem extends T3TurnItem {
  T3AssistantMessageItem._(super.wire)
      : messageId = wire.id('messageId'),
        text = wire.required<String>('text'),
        streaming = wire.required<bool>('streaming'),
        phase = wire.nullable<String>('phase', optional: true),
        attachments = wire.json['attachments'] != null
            ? _records(wire, 'attachments', (attachment) {
                attachment.id('id');
                attachment.id('type');
              })
            : const [],
        super._();

  final String messageId;
  final String text;
  final bool streaming;
  final String? phase;
  final List<Map<String, Object?>> attachments;
}

final class T3ReasoningItem extends T3TurnItem {
  T3ReasoningItem._(super.wire)
      : text = wire.required<String>('text'),
        streaming = wire.required<bool>('streaming'),
        super._();

  final String text;
  final bool streaming;
}

final class T3ProposedPlanItem extends T3TurnItem {
  T3ProposedPlanItem._(super.wire)
      : planId = wire.id('planId'),
        markdown = wire.required<String>('markdown'),
        streaming = wire.required<bool>('streaming'),
        super._();

  final String planId;
  final String markdown;
  final bool streaming;
}

final class T3TodoListItem extends T3TurnItem {
  T3TodoListItem._(super.wire)
      : planId = wire.id('planId'),
        steps = _records(wire, 'steps', (step) {
          step.id('id');
          step.id('text');
          step.literal('status', const ['pending', 'running', 'completed']);
        }),
        explanation = wire.nullable<String>('explanation', optional: true),
        super._();

  final String planId;
  final List<Map<String, Object?>> steps;
  final String? explanation;
}

final class T3CommandExecutionItem extends T3TurnItem {
  T3CommandExecutionItem._(super.wire)
      : input = wire.required<String>('input'),
        output = wire.nullable<String>('output', optional: true),
        exitCode = wire.nullable<int>('exitCode', optional: true),
        super._();

  final String input;
  final String? output;
  final int? exitCode;
}

final class T3FileChangeItem extends T3TurnItem {
  T3FileChangeItem._(super.wire)
      : fileName = wire.id('fileName'),
        additions = wire.nullable<int>('additions', optional: true),
        deletions = wire.nullable<int>('deletions', optional: true),
        diffStr = wire.nullable<String>('diffStr', optional: true),
        oldStr = wire.nullable<String>('oldStr', optional: true),
        newStr = wire.nullable<String>('newStr', optional: true),
        changes = wire.json['changes'] != null
            ? _records(wire, 'changes', (change) {
                change.id('operation');
                change.id('path');
              })
            : const [],
        super._();

  final String fileName;
  final int? additions;
  final int? deletions;
  final String? diffStr;
  final String? oldStr;
  final String? newStr;
  final List<Map<String, Object?>> changes;
}

final class T3FileSearchItem extends T3TurnItem {
  T3FileSearchItem._(super.wire)
      : pattern = wire.nullable<String>('pattern', optional: true),
        results = wire.json['results'] != null
            ? _records(wire, 'results', (result) => result.id('fileName'))
            : const [],
        super._();

  final String? pattern;
  final List<Map<String, Object?>> results;
}

final class T3WebSearchItem extends T3TurnItem {
  T3WebSearchItem._(super.wire)
      : patterns = wire.json['patterns'] != null
            ? wire.list('patterns', T3Wire.asString)
            : const [],
        results = wire.json['results'] != null
            ? wire.objects(
                'results', (result) => T3Wire.freezeObject(result.json))
            : const [],
        super._();

  final List<String> patterns;
  final List<Map<String, Object?>> results;
}

final class T3ApprovalRequestItem extends T3TurnItem {
  T3ApprovalRequestItem._(super.wire)
      : requestId = wire.id('requestId'),
        requestKind = wire.literal('requestKind', const [
          'command',
          'file-read',
          'file-change',
          'mcp-elicitation',
          'permission',
        ]),
        prompt = wire.nullable<String>('prompt', optional: true),
        reason = wire.nullable<String>('reason', optional: true),
        options = wire.json['options'] != null
            ? _records(wire, 'options', (option) {
                option.literal('decision', const [
                  'accept',
                  'acceptForSession',
                  'acceptAlways',
                  'decline',
                  'cancel',
                ]);
                option.id('label');
              })
            : const [],
        super._();

  final String requestId;
  final String requestKind;
  final String? prompt;
  final String? reason;
  final List<Map<String, Object?>> options;
}

final class T3UserInputRequestItem extends T3TurnItem {
  T3UserInputRequestItem._(super.wire)
      : requestId = wire.id('requestId'),
        questions = _records(wire, 'questions', (question) {
          question.id('id');
          question.id('header');
          question.id('question');
          question.objects('options', (option) {
            option.id('label');
            option.id('description');
          });
        }),
        responseMode = wire.nullable<String>('responseMode', optional: true),
        super._();

  final String requestId;
  final List<Map<String, Object?>> questions;
  final String? responseMode;
}

final class T3SecretRequestField {
  T3SecretRequestField._(T3Wire wire)
      : name = wire.id('name'),
        label = wire.id('label'),
        placeholder = wire.nullable<String>('placeholder', optional: true),
        secret = wire.optional<bool>('secret') ?? true,
        optional = wire.optional<bool>('optional') ?? false;

  final String name;
  final String label;
  final String? placeholder;
  final bool secret;
  final bool optional;
}

final class T3SecretRequestItem extends T3TurnItem {
  T3SecretRequestItem._(super.wire)
      : label = wire.id('label'),
        reason = wire.required<String>('reason'),
        url = wire.nullable<String>('url', optional: true),
        placeholder = wire.nullable<String>('placeholder', optional: true),
        delivery = wire.json['delivery'] == null
            ? null
            : wire.literal('delivery', const ['file']),
        fields = wire.json['fields'] == null
            ? const []
            : wire.objects('fields', T3SecretRequestField._),
        secretStatus = wire.literal('secretStatus', const [
          'pending',
          'saved',
          'declined',
          'cancelled',
        ]),
        super._();

  final String label;
  final String reason;
  final String? url;
  final String? placeholder;
  final String? delivery;
  final List<T3SecretRequestField> fields;
  final String secretStatus;
}

final class T3LinkRequestItem extends T3TurnItem {
  T3LinkRequestItem._(super.wire)
      : url = wire.nullable<String>('url', optional: true),
        reason = wire.required<String>('reason'),
        environmentId = wire.nullable<String>('environmentId', optional: true),
        label = wire.nullable<String>('label', optional: true),
        hint = wire.nullable<String>('hint', optional: true),
        requestedAccess = wire.nullable<String>(
          'requestedAccess',
          optional: true,
        ),
        linkStatus = wire.literal('linkStatus', const [
          'pending',
          'linked',
          'declined',
          'cancelled',
          'failed',
        ]),
        linkedEnvironmentId = wire.nullable<String>(
          'linkedEnvironmentId',
          optional: true,
        ),
        linkedLabel = wire.nullable<String>('linkedLabel', optional: true),
        failure = wire.nullable<String>('failure', optional: true),
        super._();

  final String? url;
  final String reason;
  final String? environmentId;
  final String? label;
  final String? hint;
  final String? requestedAccess;
  final String linkStatus;
  final String? linkedEnvironmentId;
  final String? linkedLabel;
  final String? failure;
}

final class T3FeedbackRequestItem extends T3TurnItem {
  T3FeedbackRequestItem._(super.wire)
      : preview = _decodePreview(wire.object('preview')),
        hasConversationTrace = wire.json['conversationTrace'] != null,
        feedbackStatus = wire.literal('feedbackStatus', const [
          'pending',
          'sent',
          'declined',
          'cancelled',
        ]),
        super._();

  final Map<String, Object?> preview;
  final bool hasConversationTrace;
  final String feedbackStatus;

  static Map<String, Object?> _decodePreview(T3Wire wire) {
    wire.literal('kind', const [
      'bug',
      'confusing',
      'missing_capability',
      'wrong_docs',
      'other',
    ]);
    wire.required<String>('subject');
    wire.required<String>('expected');
    wire.required<String>('actual');
    wire.required<String>('workaround');
    return T3Wire.freezeObject(wire.json);
  }
}

final class T3HandoffRequestItem extends T3TurnItem {
  T3HandoffRequestItem._(super.wire)
      : environmentId = wire.nullable<String>('environmentId', optional: true),
        label = wire.nullable<String>('label', optional: true),
        projectId = wire.nullable<String>('projectId', optional: true),
        continuationPrompt = wire.nullable<String>(
          'continuationPrompt',
          optional: true,
        ),
        handoffStatus = wire.literal('handoffStatus', const [
          'pending',
          'accepted',
          'declined',
          'cancelled',
        ]),
        acceptedEnvironmentId = wire.nullable<String>(
          'acceptedEnvironmentId',
          optional: true,
        ),
        acceptedLabel = wire.nullable<String>('acceptedLabel', optional: true),
        failure = wire.nullable<String>('failure', optional: true),
        super._();

  final String? environmentId;
  final String? label;
  final String? projectId;
  final String? continuationPrompt;
  final String handoffStatus;
  final String? acceptedEnvironmentId;
  final String? acceptedLabel;
  final String? failure;
}

final class T3ForkItem extends T3TurnItem {
  T3ForkItem._(super.wire)
      : sourceType = wire.object('source').literal('type', const [
          'run',
          'node',
          'provider_thread',
        ]),
        targetThreadId = wire.id('targetThreadId'),
        super._();

  final String sourceType;
  final String targetThreadId;
}

final class T3ThreadCreatedItem extends T3TurnItem {
  T3ThreadCreatedItem._(super.wire)
      : targetThreadId = wire.id('targetThreadId'),
        targetRunId = wire.nullable<String>('targetRunId', optional: true),
        targetProviderInstanceId = wire.id('targetProviderInstanceId'),
        targetModel = wire.id('targetModel'),
        super._();

  final String targetThreadId;
  final String? targetRunId;
  final String targetProviderInstanceId;
  final String targetModel;
}

final class T3SubagentItem extends T3TurnItem {
  T3SubagentItem._(super.wire)
      : subagentId = wire.id('subagentId'),
        origin = wire.literal('origin', const ['provider_native', 'app_owned']),
        driver = wire.id('driver'),
        providerInstanceId = wire.id('providerInstanceId'),
        childThreadId = wire.nullable<String>('childThreadId'),
        prompt = wire.required<String>('prompt'),
        promptOmitted =
            wire.nullable<bool>('promptOmitted', optional: true) ?? false,
        progress = wire.nullable<String>('progress', optional: true),
        result = wire.nullable<String>('result'),
        resultOmitted =
            wire.nullable<bool>('resultOmitted', optional: true) ?? false,
        super._();

  final String subagentId;
  final String origin;
  final String driver;
  final String providerInstanceId;
  final String? childThreadId;
  final String prompt;
  final bool promptOmitted;
  final String? progress;
  final String? result;
  final bool resultOmitted;
}

/// An MCP, integration or provider tool call.
final class T3DynamicToolItem extends T3TurnItem {
  T3DynamicToolItem._(super.wire)
      : toolName = wire.nullable<String>('toolName', optional: true),
        input = T3Wire.freezeValue(wire.json['input']),
        output = T3Wire.freezeValue(wire.json['output']),
        outputOmitted =
            wire.nullable<bool>('outputOmitted', optional: true) ?? false,
        super._();

  final String? toolName;
  final Object? input;
  final Object? output;
  final bool outputOmitted;
}

/// Bookkeeping that belongs with the work log: checkpoints, background
/// notifications, context compaction and provider handoffs.
final class T3WorkNoteItem extends T3TurnItem {
  T3WorkNoteItem._(super.wire)
      : summary = _summary(wire),
        super._();

  final String? summary;

  static String? _summary(T3Wire wire) => switch (wire.json) {
        {'summary': final String summary} when summary.trim().isNotEmpty =>
          summary,
        {'detail': final String detail} when detail.trim().isNotEmpty => detail,
        {'files': final List<Object?> files} when files.isNotEmpty =>
          '${files.length} changed ${files.length == 1 ? 'file' : 'files'}',
        _ => null,
      };
}

final class T3ErrorItem extends T3TurnItem {
  T3ErrorItem._(super.wire)
      : failure = _failure(wire.object('failure')),
        super._();

  final Map<String, Object?> failure;

  String get message => failure['message'] as String;

  static Map<String, Object?> _failure(T3Wire failure) {
    failure.id('class');
    failure.required<String>('message');
    failure.nullable<String>('code');
    failure.nullable<bool>('retryable');
    return T3Wire.freezeObject(failure.json);
  }
}

final class T3SystemNoticeItem extends T3TurnItem {
  T3SystemNoticeItem._(super.wire)
      : message = wire.required<String>('message'),
        level = wire.nullable<String>('level', optional: true),
        super._();

  final String message;
  final String? level;
}

final class T3RunInterruptItem extends T3TurnItem {
  T3RunInterruptItem._(super.wire)
      : message = wire.required<String>('message'),
        unresponsiveAt = wire.json.containsKey('unresponsiveAt')
            ? wire.date('unresponsiveAt')
            : null,
        super._();

  final String message;
  final DateTime? unresponsiveAt;
}

/// A turn item type without a dedicated model.
final class T3UnknownTurnItem extends T3TurnItem {
  T3UnknownTurnItem._(super.wire) : super._();

  String get rawType => type;
}

List<Map<String, Object?>> _records(
  T3Wire wire,
  String field,
  void Function(T3Wire) validate,
) =>
    wire.objects(field, (record) {
      validate(record);
      return T3Wire.freezeObject(record.json);
    });
