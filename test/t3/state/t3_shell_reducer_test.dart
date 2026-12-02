import 'package:android_ssh_codex/src/t3/model/t3_server_config.dart';
import 'package:android_ssh_codex/src/t3/model/t3_shell_models.dart';
import 'package:android_ssh_codex/src/t3/state/t3_shell_reducer.dart';
import 'package:flutter_test/flutter_test.dart';

import 't3_models_and_commands_test.dart' show modelSelection, timestamp;

Map<String, Object?> appThread(String id, {String title = 'Existing thread'}) =>
    {
      'id': id,
      'projectId': 'project-1',
      'title': title,
      'createdBy': 'user',
      'creationSource': 'mobile',
      'providerInstanceId': 'codex',
      'modelSelection': modelSelection,
      'runtimeMode': 'approval-required',
      'interactionMode': 'default',
      'branch': 'main',
      'worktreePath': null,
      'activeProviderThreadId': null,
      'lineage': {
        'parentThreadId': null,
        'relationshipToParent': null,
        'rootThreadId': id
      },
      'forkedFrom': null,
      'createdAt': timestamp,
      'updatedAt': timestamp,
      'archivedAt': null,
      'pinnedAt': null,
      'settledOverride': null,
      'settledAt': null,
      'lastVisitedAt': null,
      'deletedAt': null,
    };

Map<String, Object?> _thread(String id) => {
      ...appThread(id),
      'status': 'idle',
      'latestRunId': null,
      'activeRunId': null,
      'pendingRuntimeRequest': null,
      'latestVisibleMessage': null,
      'latestUserMessageAt': null,
      'hasActionableProposedPlan': false,
      'itemCount': 0,
      'visibleItemCount': 0,
    };

const _project = <String, Object?>{
  'id': 'project-1',
  'title': 'Workspace',
  'workspaceRoot': '/home/user/workspace',
  'defaultModelSelection': modelSelection,
  'pinnedAt': null,
  'archivedAt': null,
  'scripts': [],
  'createdAt': timestamp,
  'updatedAt': timestamp,
};

Map<String, Object?> _snapshot(int sequence, {bool populated = true}) => {
      'kind': 'snapshot',
      'snapshot': {
        'schemaVersion': 2,
        'snapshotSequence': sequence,
        'projects': populated ? [_project] : [],
        'threads': populated
            ? [
                {
                  ..._thread('thread-1'),
                  'status': 'waiting',
                  'activityRunStatus': 'waiting',
                  'activeRunId': 'run-1',
                  'pendingRuntimeRequest': {
                    'id': 'approval-1',
                    'kind': 'command',
                    'createdAt': timestamp,
                  },
                  'latestVisibleMessage': {
                    'id': 'message-1',
                    'role': 'assistant',
                    'text': 'I will verify.',
                    'updatedAt': timestamp,
                  },
                },
              ]
            : [],
        'archivedThreads': populated
            ? [
                {..._thread('thread-2'), 'archivedAt': timestamp}
              ]
            : [],
      },
    };

void main() {
  test('snapshot replaces shell collections and synchronized marks catch-up',
      () {
    final initial = T3ShellState();
    final snapshot = T3ShellReducer.apply(initial, _snapshot(0));
    expect(snapshot.snapshotSequence, 0);
    expect(
        snapshot.projects['project-1']?.workspaceRoot, '/home/user/workspace');
    final thread = snapshot.threads['thread-1']!;
    expect(thread.activeRunStatus, T3RunStatus.waiting);
    expect(thread.pendingRequestCount, 1);
    expect(thread.unread, isTrue);
    expect(snapshot.archivedThreads.keys, ['thread-2']);
    expect(snapshot.isSynchronized, isFalse);
    expect(initial.projects, isEmpty);
    expect(() => snapshot.threads.clear(), throwsUnsupportedError);

    final synchronized =
        T3ShellReducer.apply(snapshot, {'kind': 'synchronized'});
    expect(synchronized.isSynchronized, isTrue);
    expect(synchronized.projects, same(snapshot.projects));
    expect(synchronized.snapshotSequence, 0);

    final replacement =
        T3ShellReducer.apply(synchronized, _snapshot(7, populated: false));
    expect(replacement.snapshotSequence, 7);
    expect(replacement.projects, isEmpty);
    expect(replacement.threads, isEmpty);
    expect(replacement.archivedThreads, isEmpty);
    expect(replacement.isSynchronized, isFalse);
  });

  test(
    'reconnect snapshots replace shell state at equal or lower sequences',
    () {
      final snapshot = T3ShellReducer.apply(T3ShellState(), _snapshot(10));
      final synchronized = T3ShellReducer.apply(snapshot, {
        'kind': 'synchronized',
      });

      for (final sequence in [10, 9]) {
        final replacement = T3ShellReducer.apply(
          synchronized,
          _snapshot(sequence, populated: false),
        );
        expect(replacement.snapshotSequence, sequence);
        expect(replacement.projects, isEmpty);
        expect(replacement.threads, isEmpty);
        expect(replacement.archivedThreads, isEmpty);
        expect(replacement.isSynchronized, isFalse);
      }
    },
  );

  test('shell events update their collections with idempotent replay', () {
    final snapshot = T3ShellReducer.apply(T3ShellState(), _snapshot(10));
    final projectUpdate = {
      'kind': 'project.updated',
      'sequence': 12,
      'project': {..._project, 'title': 'Updated Workspace'},
    };
    final projectUpdated = T3ShellReducer.apply(snapshot, projectUpdate);
    expect(projectUpdated.projects['project-1']?.title, 'Updated Workspace');
    expect(projectUpdated.threads, same(snapshot.threads));
    expect(T3ShellReducer.apply(projectUpdated, projectUpdate),
        same(projectUpdated));
    expect(
      T3ShellReducer.apply(projectUpdated, {
        'kind': 'project.removed',
        'sequence': 11,
        'projectId': 'project-1',
      }),
      same(projectUpdated),
    );
    final removed = T3ShellReducer.apply(projectUpdated, {
      'kind': 'project.removed',
      'sequence': 15,
      'projectId': 'project-1',
    });
    expect(removed.projects, isEmpty);
    expect(removed.snapshotSequence, 15);
  });

  test('shell moves threads between locations and removes the named row', () {
    final snapshot = T3ShellReducer.apply(T3ShellState(), _snapshot(1));
    final archived = T3ShellReducer.apply(snapshot, {
      'kind': 'thread.updated',
      'sequence': 2,
      'location': 'archive',
      'thread': {..._thread('thread-1'), 'archivedAt': timestamp},
    });
    expect(archived.threads, isEmpty);
    expect(archived.archivedThreads.keys,
        unorderedEquals(['thread-1', 'thread-2']));

    final active = T3ShellReducer.apply(archived, {
      'kind': 'thread.updated',
      'sequence': 3,
      'location': 'active',
      'thread': _thread('thread-1'),
    });
    expect(active.threads.keys, ['thread-1']);
    expect(active.archivedThreads.keys, ['thread-2']);
    final removed = T3ShellReducer.apply(active, {
      'kind': 'thread.removed',
      'sequence': 4,
      'location': 'active',
      'threadId': 'thread-1',
    });
    expect(removed.threads, isEmpty);
    expect(removed.archivedThreads.keys, ['thread-2']);
    expect(removed.snapshotSequence, 4);
  });

  test('shell rejects malformed discriminators, sequences and identifiers', () {
    final state = T3ShellState();
    final schemaError = throwsA(isA<T3SchemaException>());
    for (final invalid in <Map<String, Object?>>[
      {'kind': 1},
      {'kind': 'project.removed', 'projectId': 'project-1'},
      {'kind': 'project.removed', 'sequence': '1', 'projectId': 'project-1'},
      {'kind': 'project.removed', 'sequence': 1},
      {
        'kind': 'thread.removed',
        'sequence': 1,
        'location': 'other',
        'threadId': 'thread-1'
      },
      {
        'kind': 'thread.removed',
        'sequence': 1,
        'location': 'active',
        'threadId': 1
      },
      {
        'kind': 'thread.updated',
        'sequence': 1,
        'location': 'active',
        'thread': {..._thread('thread-1')}..remove('projectId'),
      },
      {
        'kind': 'snapshot',
        'snapshot': {'snapshotSequence': 1, 'projects': [], 'threads': []},
      },
    ]) {
      expect(() => T3ShellReducer.apply(state, invalid), schemaError,
          reason: '$invalid');
    }
  });
}
