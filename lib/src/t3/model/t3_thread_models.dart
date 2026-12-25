import 't3_server_config.dart';
import 't3_shell_models.dart';
import 't3_turn_item.dart';

enum T3RuntimeRequestStatus { pending, resolved, expired, cancelled }

enum T3SendMode { auto, steer, queue }

enum T3ApprovalDecision {
  accept,
  acceptForSession,
  acceptAlways,
  decline,
  cancel
}

final class T3RuntimeRequest {
  const T3RuntimeRequest._({
    required this.id,
    required this.nodeId,
    required this.kind,
    required this.status,
    required this.decision,
    required this.feedback,
    required this.answers,
    required this.createdAt,
    required this.resolvedAt,
    this.responseCapability,
  });

  factory T3RuntimeRequest.fromJson(Map<String, Object?> json) {
    final wire = T3Wire(json, 'RuntimeRequest');
    final status = wire.literal(
        'status', T3RuntimeRequestStatus.values.map((value) => value.name));
    final decision = wire.nullable<String>('decision', optional: true);
    final answers =
        wire.nullable<Map<String, Object?>>('answers', optional: true);
    final capability = wire.nullable<Map<String, Object?>>('responseCapability',
        optional: true);
    return T3RuntimeRequest._(
      id: wire.id('id'),
      nodeId: wire.id('nodeId'),
      kind: wire.literal('kind', const [
        'command',
        'file-read',
        'file-change',
        'mcp-elicitation',
        'permission',
        'dynamic_tool_call',
        'user_input',
        'auth_refresh',
      ]),
      status: T3RuntimeRequestStatus.values.byName(status),
      decision: decision == null
          ? null
          : T3ApprovalDecision.values.byName(
              wire.literal('decision',
                  T3ApprovalDecision.values.map((value) => value.name)),
            ),
      feedback: wire.nullable<String>('feedback', optional: true),
      answers: answers == null ? null : T3Wire.freezeObject(answers),
      createdAt: wire.date('createdAt'),
      resolvedAt: wire.nullableDate('resolvedAt'),
      responseCapability: capability == null
          ? null
          : T3Wire(capability, '${wire.path}.responseCapability').id('type'),
    );
  }

  final String id;
  final String nodeId;
  final String kind;
  final T3RuntimeRequestStatus status;
  final T3ApprovalDecision? decision;
  final String? feedback;
  final Map<String, Object?>? answers;
  final DateTime createdAt;
  final DateTime? resolvedAt;

  /// `live`, `message` or `not_resumable`; null on servers that omit it.
  final String? responseCapability;
}

final class T3Run {
  const T3Run({
    required this.id,
    required this.threadId,
    required this.ordinal,
    required this.status,
    required this.providerInstanceId,
    required this.modelSelection,
    this.userMessageId,
    this.queuePosition,
    this.queueHeld = false,
    required this.requestedAt,
    this.startedAt,
    this.completedAt,
  });

  factory T3Run.fromJson(Map<String, Object?> json) {
    final wire = T3Wire(json, 'Run');
    final queuePosition = wire.nullable<int>('queuePosition', optional: true);
    if (queuePosition != null && queuePosition < 1) {
      wire.invalid('queuePosition', 'a positive integer or null');
    }
    return T3Run(
      id: wire.id('id'),
      threadId: wire.id('threadId'),
      ordinal: wire.integer('ordinal', minimum: 1),
      status:
          T3RunStatus.fromWire(wire.required<String>('status'), 'Run.status'),
      providerInstanceId: wire.id('providerInstanceId'),
      modelSelection:
          T3ModelSelection.fromJson(wire.object('modelSelection').json),
      userMessageId: wire.nullable<String>('userMessageId', optional: true),
      queuePosition: queuePosition,
      queueHeld: wire.nullable<bool>('queueHeld', optional: true) ?? false,
      requestedAt: wire.date('requestedAt'),
      startedAt: wire.nullableDate('startedAt'),
      completedAt: wire.nullableDate('completedAt'),
    );
  }

  final String id;
  final String threadId;
  final int ordinal;
  final T3RunStatus status;
  final String providerInstanceId;
  final T3ModelSelection modelSelection;
  final String? userMessageId;
  final int? queuePosition;
  final bool queueHeld;
  final DateTime requestedAt;
  final DateTime? startedAt;
  final DateTime? completedAt;
}

final class T3Checkpoint {
  T3Checkpoint._(T3Wire wire)
      : id = wire.id('id'),
        threadId = wire.id('threadId'),
        scopeId = wire.id('scopeId'),
        runId = wire.nullable<String>('runId', optional: true),
        ordinalWithinScope = wire.integer('ordinalWithinScope'),
        appRunOrdinal = wire.json['appRunOrdinal'] == null
            ? null
            : wire.integer('appRunOrdinal', minimum: 1),
        status = wire.literal('status', const [
          'ready',
          'missing',
          'error',
          'stale',
        ]),
        fileCount = wire.required<List<Object?>>('files').length,
        capturedAt = wire.date('capturedAt');

  factory T3Checkpoint.fromJson(Map<String, Object?> json) =>
      T3Checkpoint._(T3Wire(json, 'Checkpoint'));

  final String id;
  final String threadId;
  final String scopeId;
  final String? runId;
  final int ordinalWithinScope;
  final int? appRunOrdinal;
  final String status;
  final int fileCount;
  final DateTime capturedAt;
}

final class T3RepositoryDiff {
  T3RepositoryDiff._(T3Wire wire)
      : name = wire.id('name'),
        repositoryPath = wire.id('repositoryPath'),
        relativePath = wire.required<String>('relativePath'),
        diff = wire.required<String>('diff');

  factory T3RepositoryDiff.fromJson(Map<String, Object?> json) =>
      T3RepositoryDiff._(T3Wire(json, 'RepositoryDiff'));

  final String name;
  final String repositoryPath;
  final String relativePath;
  final String diff;
}

final class T3ThreadDiff {
  T3ThreadDiff._(T3Wire wire)
      : threadId = wire.id('threadId'),
        fromTurnCount = wire.integer('fromTurnCount'),
        toTurnCount = wire.integer('toTurnCount'),
        diff = wire.required<String>('diff'),
        repositories = wire.json['repositories'] == null
            ? const []
            : wire.objects('repositories', T3RepositoryDiff._) {
    if (fromTurnCount > toTurnCount) {
      wire.invalid('toTurnCount', 'an integer >= fromTurnCount');
    }
  }

  factory T3ThreadDiff.fromJson(Map<String, Object?> json) =>
      T3ThreadDiff._(T3Wire(json, 'ThreadTurnDiff'));

  final String threadId;
  final int fromTurnCount;
  final int toTurnCount;
  final String diff;
  final List<T3RepositoryDiff> repositories;
}

final class T3CommandOutputFrame {
  T3CommandOutputFrame._(T3Wire wire)
      : kind = wire.literal('kind', const ['replace', 'append']),
        text = wire.required<String>('text'),
        truncated = wire.required<bool>('truncated'),
        running = wire.required<bool>('running');

  factory T3CommandOutputFrame.fromJson(Map<String, Object?> json) =>
      T3CommandOutputFrame._(T3Wire(json, 'CommandOutputFrame'));

  final String kind;
  final String text;
  final bool truncated;
  final bool running;
}

final class T3PromptSuggestion {
  T3PromptSuggestion._(T3Wire wire)
      : runId = wire.id('runId'),
        text = wire.required<String>('text');

  factory T3PromptSuggestion.fromJson(Map<String, Object?> json) =>
      T3PromptSuggestion._(T3Wire(json, 'PromptSuggestion'));

  final String runId;
  final String text;
}

final class T3ThreadProjection {
  T3ThreadProjection({
    required this.thread,
    Iterable<T3Run> runs = const [],
    Iterable<T3RuntimeRequest> runtimeRequests = const [],
    Iterable<T3TurnItem> turnItems = const [],
    Iterable<T3TurnItem> visibleTurnItems = const [],
    Iterable<Map<String, Object?>> messages = const [],
    Iterable<Map<String, Object?>> plans = const [],
    Iterable<Map<String, Object?>> subagents = const [],
    Iterable<T3Checkpoint> checkpoints = const [],
  })  : runs = List.unmodifiable(runs),
        runtimeRequests = List.unmodifiable(runtimeRequests),
        turnItems = List.unmodifiable(turnItems),
        visibleTurnItems = _sort(visibleTurnItems),
        messages = List.unmodifiable(messages.map(T3Wire.freezeObject)),
        plans = List.unmodifiable(plans.map(T3Wire.freezeObject)),
        subagents = List.unmodifiable(subagents.map(T3Wire.freezeObject)),
        checkpoints = List.unmodifiable(checkpoints);

  const T3ThreadProjection._({
    required this.thread,
    required this.runs,
    required this.runtimeRequests,
    required this.turnItems,
    required this.visibleTurnItems,
    required this.messages,
    required this.plans,
    required this.subagents,
    required this.checkpoints,
  });

  factory T3ThreadProjection.fromJson(Map<String, Object?> json) {
    final wire = T3Wire(json, 'ThreadProjection');
    return T3ThreadProjection._(
      thread: T3ThreadShell.fromProjectionJson(wire.object('thread').json),
      runs: wire.objects('runs', (row) => T3Run.fromJson(row.json)),
      runtimeRequests: wire.objects(
          'runtimeRequests', (row) => T3RuntimeRequest.fromJson(row.json)),
      turnItems:
          wire.objects('turnItems', (row) => T3TurnItem.fromJson(row.json)),
      visibleTurnItems:
          _sort(wire.objects('visibleTurnItems', decodeProjectedItem)),
      messages: wire.objects('messages', decodeMessage),
      plans: wire.objects('plans', decodePlan),
      subagents: wire.objects('subagents', decodeSubagent),
      checkpoints: wire.json['checkpoints'] == null
          ? const []
          : wire.objects(
              'checkpoints',
              (row) => T3Checkpoint.fromJson(row.json),
            ),
    );
  }

  final T3ThreadShell thread;
  final List<T3Run> runs;
  final List<T3RuntimeRequest> runtimeRequests;
  final List<T3TurnItem> turnItems;
  final List<T3TurnItem> visibleTurnItems;
  final List<Map<String, Object?>> messages;
  final List<Map<String, Object?>> plans;
  final List<Map<String, Object?>> subagents;
  final List<T3Checkpoint> checkpoints;

  int get latestReadyCheckpointTurnCount {
    var latest = 0;
    for (final checkpoint in checkpoints) {
      if (checkpoint.status == 'ready' &&
          checkpoint.ordinalWithinScope > latest) {
        latest = checkpoint.ordinalWithinScope;
      }
    }
    return latest;
  }

  T3ThreadProjection copyWith({
    T3ThreadShell? thread,
    Iterable<T3Run>? runs,
    Iterable<T3RuntimeRequest>? runtimeRequests,
    Iterable<T3TurnItem>? turnItems,
    Iterable<T3TurnItem>? visibleTurnItems,
    Iterable<Map<String, Object?>>? messages,
    Iterable<Map<String, Object?>>? plans,
    Iterable<Map<String, Object?>>? subagents,
    Iterable<T3Checkpoint>? checkpoints,
  }) =>
      T3ThreadProjection._(
        thread: thread ?? this.thread,
        runs: runs == null ? this.runs : List.unmodifiable(runs),
        runtimeRequests: runtimeRequests == null
            ? this.runtimeRequests
            : List.unmodifiable(runtimeRequests),
        turnItems:
            turnItems == null ? this.turnItems : List.unmodifiable(turnItems),
        visibleTurnItems: visibleTurnItems == null
            ? this.visibleTurnItems
            : _sort(visibleTurnItems),
        messages: messages == null
            ? this.messages
            : List.unmodifiable(messages.map(T3Wire.freezeObject)),
        plans: plans == null
            ? this.plans
            : List.unmodifiable(plans.map(T3Wire.freezeObject)),
        subagents: subagents == null
            ? this.subagents
            : List.unmodifiable(subagents.map(T3Wire.freezeObject)),
        checkpoints: checkpoints == null
            ? this.checkpoints
            : List.unmodifiable(checkpoints),
      );

  static List<T3TurnItem> _sort(Iterable<T3TurnItem> items) =>
      List.unmodifiable(items.toList()..sort(T3TurnItem.compare));

  static T3TurnItem decodeProjectedItem(T3Wire row) {
    row.integer('position');
    row.literal('visibility', const ['local', 'inherited', 'synthetic']);
    row.id('sourceThreadId');
    row.id('sourceItemId');
    return T3TurnItem.fromJson(row.object('item').json);
  }

  static Map<String, Object?> decodeMessage(T3Wire row) {
    row.id('id');
    row.id('threadId');
    row.literal('role', const ['user', 'assistant', 'system']);
    row.required<String>('text');
    row.objects('attachments', (attachment) {
      attachment.id('id');
      attachment.id('type');
    });
    row.required<bool>('streaming');
    row.date('createdAt');
    row.date('updatedAt');
    return T3Wire.freezeObject(row.json);
  }

  static Map<String, Object?> decodePlan(T3Wire row) {
    row.id('id');
    row.id('threadId');
    row.id('nodeId');
    row.literal('status', const ['draft', 'active', 'completed', 'superseded']);
    final kind = row.literal('kind', const ['proposed_plan', 'todo_list']);
    if (kind == 'proposed_plan') {
      row.required<String>('markdown');
    } else {
      row.objects('steps', (step) {
        step.id('id');
        step.id('text');
        step.literal('status', const ['pending', 'running', 'completed']);
      });
    }
    return T3Wire.freezeObject(row.json);
  }

  static Map<String, Object?> decodeSubagent(T3Wire row) {
    row.id('id');
    row.id('threadId');
    row.id('parentNodeId');
    row.literal('origin', const ['provider_native', 'app_owned']);
    row.id('driver');
    row.id('providerInstanceId');
    row.required<String>('prompt');
    row.id('status');
    return T3Wire.freezeObject(row.json);
  }
}

final class T3ThreadStreamState {
  const T3ThreadStreamState({
    this.projection,
    this.sequence = -1,
    this.hasMoreHistory = false,
    this.historyCursor,
    this.isSynchronized = false,
  });

  final T3ThreadProjection? projection;
  final int sequence;
  final bool hasMoreHistory;
  final String? historyCursor;
  final bool isSynchronized;

  T3Run? get activeRun {
    T3Run? running;
    T3Run? queued;
    for (final run in projection?.runs ?? const <T3Run>[]) {
      if (!run.status.isActive) continue;
      if (run.status == T3RunStatus.queued) {
        if (queued == null || run.ordinal < queued.ordinal) queued = run;
      } else if (running == null || run.ordinal > running.ordinal) {
        running = run;
      }
    }
    return running ?? queued;
  }

  List<T3RuntimeRequest> get pendingRequests => List.unmodifiable(
        projection?.runtimeRequests.where(
              (request) => request.status == T3RuntimeRequestStatus.pending,
            ) ??
            const <T3RuntimeRequest>[],
      );
}
