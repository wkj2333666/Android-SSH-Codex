import 't3_server_config.dart';

final class T3ProjectShell {
  const T3ProjectShell({
    required this.id,
    required this.title,
    required this.workspaceRoot,
    required this.defaultModelSelection,
    this.pinnedAt,
    this.archivedAt,
  });

  factory T3ProjectShell.fromJson(Map<String, Object?> json) {
    final wire = T3Wire(json, 'ProjectShell');
    final selection =
        wire.nullable<Map<String, Object?>>('defaultModelSelection');
    return T3ProjectShell(
      id: wire.id('id'),
      title: wire.id('title'),
      workspaceRoot: wire.id('workspaceRoot'),
      defaultModelSelection:
          selection == null ? null : T3ModelSelection.fromJson(selection),
      pinnedAt: wire.nullableDate('pinnedAt', optional: true),
      archivedAt: wire.nullableDate('archivedAt', optional: true),
    );
  }

  final String id;
  final String title;
  final String workspaceRoot;
  final T3ModelSelection? defaultModelSelection;
  final DateTime? pinnedAt;
  final DateTime? archivedAt;
}

enum T3RunStatus {
  preparing,
  queued,
  starting,
  running,
  waiting,
  completed,
  interrupted,
  failed,
  cancelled,
  rolledBack;

  String get wire => this == rolledBack ? 'rolled_back' : name;

  bool get isActive => switch (this) {
        preparing || queued || starting || running || waiting => true,
        _ => false,
      };

  static T3RunStatus fromWire(Object? value, String path) => values.firstWhere(
        (status) => status.wire == value,
        orElse: () => throw T3SchemaException(path, 'Expected a run status'),
      );
}

enum T3ThreadDisplayStatus {
  approval,
  input,
  waiting,
  preparing,
  working,
  limited,
  failed,
  done,
  idle,
}

final class T3ThreadShell {
  const T3ThreadShell({
    required this.id,
    required this.projectId,
    required this.title,
    required this.providerInstanceId,
    required this.modelSelection,
    required this.runtimeMode,
    required this.interactionMode,
    required this.createdAt,
    required this.updatedAt,
    this.branch,
    this.worktreePath,
    this.archivedAt,
    this.pinnedAt,
    this.settledAt,
    this.activeRunStatus,
    this.latestRunStatus,
    this.pendingRequestId,
    this.pendingRequestKind,
    this.blockedOnThreadWait = false,
    this.lastErrorClass,
    this.latestRunRequestedAt,
    this.latestRunStartedAt,
    this.latestRunCompletedAt,
    this.lastVisitedAt,
    this.latestRunQuiet = false,
    this.pendingRequestCount = 0,
    this.unread = false,
    this.isListed = true,
    this.parentThreadId,
    this.rootThreadId,
    this.relationshipToParent,
  });

  factory T3ThreadShell.fromJson(Map<String, Object?> json) {
    final wire = T3Wire(json, 'ThreadShell');
    final status = wire.required<String>('status');
    final runStatus = status == 'idle'
        ? null
        : T3RunStatus.fromWire(status, '${wire.path}.status');
    final activity = wire.nullable<String>('activityRunStatus', optional: true);
    final pending =
        wire.nullable<Map<String, Object?>>('pendingRuntimeRequest');
    String? pendingRequestId;
    String? pendingRequestKind;
    if (pending != null) {
      final request = wire.object('pendingRuntimeRequest');
      pendingRequestId = request.id('id');
      pendingRequestKind = request.id('kind');
      request.date('createdAt');
    }
    final latest = wire.nullable<Map<String, Object?>>('latestVisibleMessage');
    final lastVisitedAt = wire.nullableDate('lastVisitedAt', optional: true);
    final latestRunCompletedAt =
        wire.nullableDate('latestRunCompletedAt', optional: true);
    final latestRunQuiet =
        wire.nullable<bool>('latestRunQuiet', optional: true) ?? false;
    var unreadMessage = false;
    if (latest != null) {
      final message = wire.object('latestVisibleMessage');
      message.id('id');
      final role =
          message.literal('role', const ['user', 'assistant', 'system']);
      message.required<String>('text');
      final updatedAt = message.date('updatedAt');
      unreadMessage = role == 'assistant' &&
          (lastVisitedAt == null || updatedAt.isAfter(lastVisitedAt));
    }
    final unread = latestRunCompletedAt == null
        ? unreadMessage
        : runStatus != T3RunStatus.interrupted &&
            runStatus != T3RunStatus.cancelled &&
            !latestRunQuiet &&
            lastVisitedAt != null &&
            latestRunCompletedAt.isAfter(lastVisitedAt);
    return T3ThreadShell._decode(
      wire,
      activeRunStatus: activity == null
          ? runStatus?.isActive == true
              ? runStatus
              : null
          : T3RunStatus.fromWire(
              wire.literal('activityRunStatus',
                  const ['preparing', 'starting', 'running', 'waiting']),
              '${wire.path}.activityRunStatus',
            ),
      latestRunStatus: runStatus,
      pendingRequestId: pendingRequestId,
      pendingRequestKind: pendingRequestKind,
      blockedOnThreadWait:
          wire.nullable<bool>('blockedOnThreadWait', optional: true) ?? false,
      lastErrorClass: wire.nullable<String>('lastErrorClass', optional: true),
      latestRunRequestedAt:
          wire.nullableDate('latestRunRequestedAt', optional: true),
      latestRunStartedAt:
          wire.nullableDate('latestRunStartedAt', optional: true),
      latestRunCompletedAt: latestRunCompletedAt,
      lastVisitedAt: lastVisitedAt,
      latestRunQuiet: latestRunQuiet,
      pendingRequestCount: pending == null ? 0 : 1,
      unread: unread,
    );
  }

  /// Thread projections carry an app thread. Run and request state live in
  /// separate projection collections.
  factory T3ThreadShell.fromProjectionJson(Map<String, Object?> json) =>
      T3ThreadShell._decode(T3Wire(json, 'AppThread'));

  factory T3ThreadShell._decode(
    T3Wire wire, {
    T3RunStatus? activeRunStatus,
    T3RunStatus? latestRunStatus,
    String? pendingRequestId,
    String? pendingRequestKind,
    bool blockedOnThreadWait = false,
    String? lastErrorClass,
    DateTime? latestRunRequestedAt,
    DateTime? latestRunStartedAt,
    DateTime? latestRunCompletedAt,
    DateTime? lastVisitedAt,
    bool latestRunQuiet = false,
    int pendingRequestCount = 0,
    bool unread = false,
  }) {
    final lineage = wire.nullable<Map<String, Object?>>(
      'lineage',
      optional: true,
    );
    final lineageWire =
        lineage == null ? null : T3Wire(lineage, '${wire.path}.lineage');
    return T3ThreadShell(
      id: wire.id('id'),
      projectId: wire.id('projectId'),
      title: wire.required<String>('title'),
      providerInstanceId: wire.id('providerInstanceId'),
      modelSelection: T3ModelSelection.fromJson(
        wire.object('modelSelection').json,
      ),
      runtimeMode: T3RuntimeMode.fromWire(
        wire.required<String>('runtimeMode'),
        '${wire.path}.runtimeMode',
      ),
      interactionMode: T3InteractionMode.fromWire(
        wire.required<String>('interactionMode'),
        '${wire.path}.interactionMode',
      ),
      branch: wire.nullable<String>('branch'),
      worktreePath: wire.nullable<String>('worktreePath'),
      createdAt: wire.date('createdAt'),
      updatedAt: wire.date('updatedAt'),
      archivedAt: wire.nullableDate('archivedAt'),
      pinnedAt: wire.nullableDate('pinnedAt', optional: true),
      settledAt: wire.nullableDate(
        'settledAt',
        optional: wire.path == 'AppThread',
      ),
      activeRunStatus: activeRunStatus,
      latestRunStatus: latestRunStatus,
      pendingRequestId: pendingRequestId,
      pendingRequestKind: pendingRequestKind,
      blockedOnThreadWait: blockedOnThreadWait,
      lastErrorClass: lastErrorClass,
      latestRunRequestedAt: latestRunRequestedAt,
      latestRunStartedAt: latestRunStartedAt,
      latestRunCompletedAt: latestRunCompletedAt,
      lastVisitedAt: lastVisitedAt,
      latestRunQuiet: latestRunQuiet,
      pendingRequestCount: pendingRequestCount,
      unread: unread,
      isListed: _isListedLineage(lineage),
      parentThreadId: lineageWire?.nullable<String>(
        'parentThreadId',
        optional: true,
      ),
      rootThreadId: lineageWire?.nullable<String>(
        'rootThreadId',
        optional: true,
      ),
      relationshipToParent: lineageWire?.nullable<String>(
        'relationshipToParent',
        optional: true,
      ),
    );
  }

  // Mirrors T3 Desktop's isListedThreadLineage.
  static bool _isListedLineage(Map<String, Object?>? lineage) =>
      lineage?['relationshipToParent'] != 'subagent' &&
      lineage?['sideChat'] != true &&
      lineage?['workflowStep'] != true;

  final String id;
  final String projectId;
  final String title;
  final String providerInstanceId;
  final T3ModelSelection modelSelection;
  final T3RuntimeMode runtimeMode;
  final T3InteractionMode interactionMode;
  final String? branch;
  final String? worktreePath;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? archivedAt;
  final DateTime? pinnedAt;
  final DateTime? settledAt;
  final T3RunStatus? activeRunStatus;
  final T3RunStatus? latestRunStatus;
  final String? pendingRequestId;
  final String? pendingRequestKind;
  final bool blockedOnThreadWait;
  final String? lastErrorClass;
  final DateTime? latestRunRequestedAt;
  final DateTime? latestRunStartedAt;
  final DateTime? latestRunCompletedAt;
  final DateTime? lastVisitedAt;
  final bool latestRunQuiet;
  final int pendingRequestCount;
  final bool unread;
  final bool isListed;
  final String? parentThreadId;
  final String? rootThreadId;
  final String? relationshipToParent;

  bool get isSubagent => relationshipToParent == 'subagent';

  bool get hasUnreadFailure {
    if (latestRunStatus != T3RunStatus.failed) return false;
    final visitedAt = lastVisitedAt;
    if (visitedAt == null) return true;
    final failureAt =
        latestRunCompletedAt ?? latestRunStartedAt ?? latestRunRequestedAt;
    return failureAt == null || failureAt.isAfter(visitedAt);
  }

  T3ThreadDisplayStatus get displayStatus {
    if (pendingRequestKind == 'approval') return T3ThreadDisplayStatus.approval;
    if (pendingRequestKind == 'user_input') return T3ThreadDisplayStatus.input;
    final active = activeRunStatus;
    if (active != null) {
      if (active == T3RunStatus.waiting ||
          (active == T3RunStatus.running && blockedOnThreadWait)) {
        return T3ThreadDisplayStatus.waiting;
      }
      if (active == T3RunStatus.preparing) {
        return T3ThreadDisplayStatus.preparing;
      }
      return T3ThreadDisplayStatus.working;
    }
    if (hasUnreadFailure) {
      return lastErrorClass == 'usage_limit'
          ? T3ThreadDisplayStatus.limited
          : T3ThreadDisplayStatus.failed;
    }
    return unread ? T3ThreadDisplayStatus.done : T3ThreadDisplayStatus.idle;
  }
}
