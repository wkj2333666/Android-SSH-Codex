import 't3_server_config.dart';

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
      'subagent' => T3SubagentItem._(wire),
      'error' => T3ErrorItem._(wire),
      'system_notice' => T3SystemNoticeItem._(wire),
      'run_interrupt_request' ||
      'run_interrupt_result' =>
        T3RunInterruptItem._(wire),
      'notification' ||
      'checkpoint' ||
      'compaction' ||
      'handoff' ||
      'fork' ||
      'thread_created' ||
      'secret_request' ||
      'link_request' ||
      'feedback_request' ||
      'dynamic_tool' =>
        _T3OtherTurnItem(wire),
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
        phase = wire.optional<String>('phase'),
        attachments = wire.json.containsKey('attachments')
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
        explanation = wire.optional<String>('explanation'),
        super._();

  final String planId;
  final List<Map<String, Object?>> steps;
  final String? explanation;
}

final class T3CommandExecutionItem extends T3TurnItem {
  T3CommandExecutionItem._(super.wire)
      : input = wire.required<String>('input'),
        output = wire.optional<String>('output'),
        exitCode = wire.optional<int>('exitCode'),
        super._();

  final String input;
  final String? output;
  final int? exitCode;
}

final class T3FileChangeItem extends T3TurnItem {
  T3FileChangeItem._(super.wire)
      : fileName = wire.id('fileName'),
        additions = wire.optional<int>('additions'),
        deletions = wire.optional<int>('deletions'),
        diffStr = wire.optional<String>('diffStr'),
        oldStr = wire.optional<String>('oldStr'),
        newStr = wire.optional<String>('newStr'),
        changes = wire.json.containsKey('changes')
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
      : pattern = wire.optional<String>('pattern'),
        results = wire.json.containsKey('results')
            ? _records(wire, 'results', (result) => result.id('fileName'))
            : const [],
        super._();

  final String? pattern;
  final List<Map<String, Object?>> results;
}

final class T3WebSearchItem extends T3TurnItem {
  T3WebSearchItem._(super.wire)
      : patterns = wire.json.containsKey('patterns')
            ? wire.list('patterns', T3Wire.asString)
            : const [],
        results = wire.json.containsKey('results')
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
        prompt = wire.optional<String>('prompt'),
        reason = wire.optional<String>('reason'),
        options = wire.json.containsKey('options')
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
        responseMode = wire.optional<String>('responseMode'),
        super._();

  final String requestId;
  final List<Map<String, Object?>> questions;
  final String? responseMode;
}

final class T3SubagentItem extends T3TurnItem {
  T3SubagentItem._(super.wire)
      : subagentId = wire.id('subagentId'),
        origin = wire.literal('origin', const ['provider_native', 'app_owned']),
        driver = wire.id('driver'),
        providerInstanceId = wire.id('providerInstanceId'),
        childThreadId = wire.nullable<String>('childThreadId'),
        prompt = wire.required<String>('prompt'),
        progress = wire.optional<String>('progress'),
        result = wire.nullable<String>('result'),
        super._();

  final String subagentId;
  final String origin;
  final String driver;
  final String providerInstanceId;
  final String? childThreadId;
  final String prompt;
  final String? progress;
  final String? result;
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
        level = wire.optional<String>('level'),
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

/// Known v0.1.13 items that have no dedicated W3 presentation model.
final class _T3OtherTurnItem extends T3TurnItem {
  _T3OtherTurnItem(super.wire) : super._();
}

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
