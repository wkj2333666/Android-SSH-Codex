import 'package:android_ssh_codex/src/projects/remote_project.dart';
import 'package:android_ssh_codex/src/tasks/task_catalog.dart';
import 'package:android_ssh_codex/src/tasks/task_reducer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('interrupted initial history can restore its head after reconnect', () {
    final state = TaskHistoryLoadState();
    final pending = state.beginInitial('cached');
    state.cancelPending();
    expect(state.taskId, isNull);
    expect(state.isInitialLoading, isFalse);
    expect(state.complete(pending, nextCursor: 'stale'), isFalse);
    final retry = state.beginInitial('cached');
    expect(state.complete(retry, nextCursor: 'older'), isTrue);
  });

  test('disconnect cancels pending history without discarding the cursor', () {
    final state = TaskHistoryLoadState();
    final initial = state.beginInitial('cached');
    state.complete(initial, nextCursor: 'older');
    final pending = state.beginOlder()!;
    state.cancelPending();
    expect(state.isLoadingOlder, isFalse);
    expect(state.nextCursor, 'older');
    expect(state.complete(pending, nextCursor: null), isFalse);
    expect(state.beginOlder()!.cursor, 'older');
  });

  test('cached project membership restores without a stale remote cursor', () {
    final catalog = TaskCatalog();
    catalog.restoreCachedProjectPage(['one', 'two']);
    expect(catalog.projectTaskIds, ['one', 'two']);
    expect(catalog.projectContinuation, isNull);
    catalog.clear();
    expect(catalog.projectTaskIds, isEmpty);
  });

  TaskSnapshot snapshot(String id, String cwd) => TaskSnapshot(
        id: id,
        title: 'Task $id',
        status: TaskStatus.completed,
        cwd: cwd,
        updatedAt: DateTime.utc(2026, 8, 1),
        items: const [],
      );

  test(
    'project pages replace then append in server order without duplicates',
    () {
      final catalog = TaskCatalog();

      catalog.replaceProjectPage(
        [snapshot('one', '/repo'), snapshot('two', '/repo')],
        nextCursor: 'page-2',
      );
      final continuation = catalog.projectContinuation!;
      catalog.appendProjectPage(
        continuation,
        [snapshot('two', '/repo'), snapshot('three', '/repo')],
        nextCursor: null,
      );

      expect(catalog.projectTaskIds, ['one', 'two', 'three']);
      expect(catalog.projectNextCursor, isNull);
    },
  );

  test(
    'automatic cwd projects leave only empty-cwd tasks unassigned',
    () {
      final catalog = TaskCatalog();
      final tasks = [
        snapshot('repo-task', '/srv/repo'),
        snapshot('scratch-task', '/tmp/scratch/'),
        snapshot('loose-task', ''),
      ];
      final projects = mergeRemoteProjects(
        hostId: 'pi',
        existing: const [],
        discoveredCwds: tasks.map((task) => task.cwd),
      );

      catalog.replaceUnassignedPage(
        tasks,
        projects: projects,
        nextCursor: 'next',
      );

      expect(catalog.unassignedTaskIds, ['loose-task']);
      expect(catalog.unassignedNextCursor, 'next');
    },
  );

  test('unassigned tasks are collapsed until explicitly expanded', () {
    final catalog = TaskCatalog();

    expect(catalog.unassignedExpanded, isFalse);
    catalog.toggleUnassigned();
    expect(catalog.unassignedExpanded, isTrue);
  });

  test('shared membership overrides directory grouping', () {
    final catalog = TaskCatalog();
    catalog.replaceUnassignedPage(
      [
        snapshot('unassigned-same-root', '/repo'),
        TaskSnapshot(
          id: 'assigned-elsewhere',
          title: 'Assigned',
          status: TaskStatus.completed,
          cwd: '/other',
          updatedAt: DateTime.utc(2026),
          items: const [],
          projectId: 'shared',
        ),
      ],
      projects: const [
        RemoteProject(
          id: 'remote:shared',
          remoteId: 'shared',
          hostId: 'pi',
          name: 'Project',
          cwd: '/repo',
        )
      ],
      nextCursor: null,
    );
    expect(catalog.unassignedTaskIds, ['unassigned-same-root']);
  });

  test('a remote move removes stale project and unassigned entries', () {
    final catalog = TaskCatalog();
    final old = snapshot('moved', '/repo');
    catalog.replaceProjectPage([old], nextCursor: null);
    catalog.replaceUnassignedPage([old], projects: const [], nextCursor: null);
    catalog.reconcileProjectMembership(
        [
          TaskSnapshot(
            id: 'moved',
            title: 'Moved',
            status: TaskStatus.completed,
            cwd: '/repo',
            updatedAt: DateTime.utc(2026),
            items: const [],
            projectId: 'destination',
          ),
        ],
        const RemoteProject(
          id: 'remote:source',
          hostId: 'pi',
          name: 'Source',
          cwd: '/repo',
          remoteId: 'source',
        ));
    expect(catalog.projectTaskIds, isEmpty);
    expect(catalog.unassignedTaskIds, isEmpty);
  });

  test('refreshing the project head keeps explicitly loaded older tasks', () {
    final catalog = TaskCatalog();
    catalog.replaceProjectPage(
      [snapshot('one', '/repo'), snapshot('two', '/repo')],
      nextCursor: 'page-2',
    );

    catalog.mergeProjectHead(
      [snapshot('new', '/repo'), snapshot('one', '/repo')],
      nextCursor: 'new-page-2',
    );

    expect(catalog.projectTaskIds, ['new', 'one', 'two']);
    expect(catalog.projectNextCursor, 'page-2');
  });

  test('recent tasks stay ordered by latest update across pages', () {
    final catalog = TaskCatalog();
    final older = snapshot('older', '/repo');
    final newest = TaskSnapshot(
      id: 'newest',
      title: 'Newest',
      status: TaskStatus.completed,
      cwd: '/repo',
      updatedAt: DateTime.utc(2026, 9, 2),
      items: const [],
    );
    final middle = TaskSnapshot(
      id: 'middle',
      title: 'Middle',
      status: TaskStatus.completed,
      cwd: '/repo',
      updatedAt: DateTime.utc(2026, 8, 15),
      items: const [],
    );

    catalog.replaceRecentPage([older, newest], nextCursor: 'page-2');
    catalog.appendRecentPage(
      catalog.recentContinuation!,
      [middle],
      nextCursor: null,
    );

    expect(catalog.recentTaskIds, ['newest', 'middle', 'older']);
    expect(catalog.recentNextCursor, isNull);
  });

  test('a project head replacement rejects an older continuation', () {
    final catalog = TaskCatalog();
    catalog.replaceProjectPage(
      [snapshot('old-head', '/repo')],
      nextCursor: 'old-page-2',
    );
    final continuation = catalog.projectContinuation!;

    catalog.replaceProjectPage(
      [snapshot('new-head', '/repo')],
      nextCursor: 'new-page-2',
    );
    final applied = catalog.appendProjectPage(
      continuation,
      [snapshot('stale-page', '/repo')],
      nextCursor: null,
    );

    expect(applied, isFalse);
    expect(catalog.projectTaskIds, ['new-head']);
    expect(catalog.projectNextCursor, 'new-page-2');
  });

  test('a recent head replacement rejects an older continuation', () {
    final catalog = TaskCatalog();
    catalog.replaceRecentPage(
      [snapshot('old-head', '/repo')],
      nextCursor: 'old-page-2',
    );
    final continuation = catalog.recentContinuation!;

    catalog.replaceRecentPage(
      [snapshot('new-head', '/repo')],
      nextCursor: 'new-page-2',
    );
    final applied = catalog.appendRecentPage(
      continuation,
      [snapshot('stale-page', '/repo')],
      nextCursor: null,
    );

    expect(applied, isFalse);
    expect(catalog.recentTaskIds, ['new-head']);
    expect(catalog.recentNextCursor, 'new-page-2');
  });

  test('a stale detail completion cannot clear a newer selection', () {
    final state = TaskDetailLoadState();
    final first = state.begin('first');
    final second = state.begin('second');

    state.complete(first);
    expect(state.loadingTaskId, 'second');

    state.fail(second, 'Could not read task');
    expect(state.loadingTaskId, isNull);
    expect(state.taskId, 'second');
    expect(state.error, 'Could not read task');
  });

  test('starting initial history for a new task rejects the stale page', () {
    final state = TaskHistoryLoadState();
    final first = state.beginInitial('first');
    final second = state.beginInitial('second');

    expect(state.complete(first, nextCursor: 'stale'), isFalse);
    expect(state.taskId, 'second');
    expect(state.isInitialLoading, isTrue);

    expect(state.complete(second, nextCursor: 'older'), isTrue);
    expect(state.isInitialLoading, isFalse);
    expect(state.hasOlder, isTrue);
  });

  test('older history requests are single flight and advance the cursor', () {
    final state = TaskHistoryLoadState();
    final initial = state.beginInitial('task');
    state.complete(initial, nextCursor: 'page-2');

    final older = state.beginOlder();

    expect(older?.taskId, 'task');
    expect(older?.cursor, 'page-2');
    expect(state.beginOlder(), isNull);
    expect(state.isLoadingOlder, isTrue);

    expect(state.complete(older!, nextCursor: 'page-3'), isTrue);
    expect(state.isLoadingOlder, isFalse);
    expect(state.nextCursor, 'page-3');
  });

  test('an older page failure stays inline and preserves its retry cursor', () {
    final state = TaskHistoryLoadState();
    final initial = state.beginInitial('task');
    state.complete(initial, nextCursor: 'page-2');
    final older = state.beginOlder()!;

    expect(state.fail(older, 'Could not load earlier context'), isTrue);

    expect(state.isLoadingOlder, isFalse);
    expect(state.olderError, 'Could not load earlier context');
    expect(state.nextCursor, 'page-2');
    expect(state.beginOlder()?.cursor, 'page-2');
  });
}
