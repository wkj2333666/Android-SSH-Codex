import '../model/t3_server_config.dart';
import '../model/t3_shell_models.dart';

final class T3ShellState {
  T3ShellState({
    this.snapshotSequence = -1,
    Map<String, T3ProjectShell> projects = const {},
    Map<String, T3ThreadShell> threads = const {},
    Map<String, T3ThreadShell> archivedThreads = const {},
    this.isSynchronized = false,
  })  : projects = Map.unmodifiable(projects),
        threads = Map.unmodifiable(threads),
        archivedThreads = Map.unmodifiable(archivedThreads);

  const T3ShellState._(
    this.snapshotSequence,
    this.projects,
    this.threads,
    this.archivedThreads,
    this.isSynchronized,
  );

  final int snapshotSequence;
  final Map<String, T3ProjectShell> projects;
  final Map<String, T3ThreadShell> threads;
  final Map<String, T3ThreadShell> archivedThreads;
  final bool isSynchronized;
}

abstract final class T3ShellReducer {
  static T3ShellState apply(
    T3ShellState state,
    Map<String, Object?> rawStreamItem,
  ) {
    final wire = T3Wire(rawStreamItem, 'ShellStreamItem');
    final kind = wire.literal('kind', const [
      'snapshot',
      'snapshot-required',
      'synchronized',
      'project.updated',
      'project.removed',
      'thread.updated',
      'thread.removed',
    ]);

    if (kind == 'snapshot-required') return state;
    if (kind == 'synchronized') {
      return state.isSynchronized
          ? state
          : T3ShellState._(
              state.snapshotSequence,
              state.projects,
              state.threads,
              state.archivedThreads,
              true,
            );
    }
    if (kind == 'snapshot') {
      final snapshot = wire.object('snapshot');
      final sequence = snapshot.integer('snapshotSequence');
      snapshot.integer('schemaVersion', minimum: 1);
      final projects = snapshot.objects(
          'projects', (row) => T3ProjectShell.fromJson(row.json));
      final threads = _threads(snapshot, 'threads');
      final archivedThreads = _threads(snapshot, 'archivedThreads');
      if (rawStreamItem.containsKey('resolvedRepositoryIdentityRoots') &&
          rawStreamItem['resolvedRepositoryIdentityRoots'] != null) {
        wire.list('resolvedRepositoryIdentityRoots', T3Wire.asString);
        final mergedProjects = Map<String, T3ProjectShell>.unmodifiable({
          ...state.projects,
          for (final project in projects)
            if (state.projects[project.id]?.workspaceRoot ==
                project.workspaceRoot)
              project.id: project,
        });
        return T3ShellState._(
          state.snapshotSequence,
          mergedProjects,
          state.threads,
          state.archivedThreads,
          state.isSynchronized,
        );
      }
      return T3ShellState(
        snapshotSequence: sequence,
        projects: {for (final project in projects) project.id: project},
        threads: threads,
        archivedThreads: archivedThreads,
      );
    }

    final sequence = wire.integer('sequence');
    if (sequence <= state.snapshotSequence) return state;
    var projects = state.projects;
    var threads = state.threads;
    var archived = state.archivedThreads;
    switch (kind) {
      case 'project.updated':
        final project = T3ProjectShell.fromJson(wire.object('project').json);
        projects = Map.unmodifiable({...projects, project.id: project});
      case 'project.removed':
        projects = _remove(projects, wire.id('projectId'));
      case 'thread.updated':
        final location = wire.literal('location', const ['active', 'archive']);
        final thread = T3ThreadShell.fromJson(wire.object('thread').json);
        if (location == 'active') {
          threads = Map.unmodifiable({...threads, thread.id: thread});
          archived = _remove(archived, thread.id);
        } else {
          threads = _remove(threads, thread.id);
          archived = Map.unmodifiable({...archived, thread.id: thread});
        }
      case 'thread.removed':
        final location = wire.literal('location', const ['active', 'archive']);
        final id = wire.id('threadId');
        if (location == 'active') {
          threads = _remove(threads, id);
        } else {
          archived = _remove(archived, id);
        }
    }
    return T3ShellState._(
        sequence, projects, threads, archived, state.isSynchronized);
  }

  static Map<String, T3ThreadShell> _threads(T3Wire snapshot, String field) => {
        for (final thread in snapshot.objects(
            field, (row) => T3ThreadShell.fromJson(row.json)))
          thread.id: thread,
      };

  static Map<String, T> _remove<T>(Map<String, T> records, String id) =>
      records.containsKey(id)
          ? Map.unmodifiable({...records}..remove(id))
          : records;
}
