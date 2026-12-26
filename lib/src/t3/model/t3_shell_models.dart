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
    if (pending != null) {
      final request = wire.object('pendingRuntimeRequest');
      request.id('id');
      request.id('kind');
      request.date('createdAt');
    }
    final latest = wire.nullable<Map<String, Object?>>('latestVisibleMessage');
    final lastVisitedAt = wire.nullableDate('lastVisitedAt', optional: true);
    var unread = false;
    if (latest != null) {
      final message = wire.object('latestVisibleMessage');
      message.id('id');
      final role =
          message.literal('role', const ['user', 'assistant', 'system']);
      message.required<String>('text');
      final updatedAt = message.date('updatedAt');
      unread = role == 'assistant' &&
          (lastVisitedAt == null || updatedAt.isAfter(lastVisitedAt));
    }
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
  final int pendingRequestCount;
  final bool unread;
  final bool isListed;
  final String? parentThreadId;
  final String? rootThreadId;
  final String? relationshipToParent;

  bool get isSubagent => relationshipToParent == 'subagent';
}
