import 'dart:async';
import 'dart:convert';

import 'package:android_ssh_codex/src/app_controller.dart';
import 'package:android_ssh_codex/src/profiles/host_profile.dart';
import 'package:android_ssh_codex/src/profiles/profile_store.dart';
import 'package:android_ssh_codex/src/profiles/secure_key_value_store.dart';
import 'package:android_ssh_codex/src/protocol/json_rpc_client.dart';
import 'package:android_ssh_codex/src/protocol/rpc_transport.dart';
import 'package:flutter_test/flutter_test.dart';

const _anonymous =
    '/home/user/.local/share/android-ssh-codex/workspaces/session.Abc123Xyz456';

Map<String, Object> _thread(String id, String cwd,
        {String? project, String updatedAt = '2026-08-01T00:00:00Z'}) =>
    {
      'id': id,
      'cwd': cwd,
      'updatedAt': updatedAt,
      if (project != null) 'projectId': project,
    };

Map<String, Object?> _page(List<Object> data, [String? cursor]) =>
    {'data': data, 'nextCursor': cursor};

final class _Server implements RpcTransport {
  final _incoming = StreamController<String>();
  final calls = <Map<String, dynamic>>[];
  final deepPageRequested = Completer<Map<String, dynamic>>();
  var newHeadDirectory = false;
  var registerHistoryRoot = false;

  @override
  Stream<String> get messages => _incoming.stream;

  @override
  void send(String message) {
    final call = jsonDecode(message) as Map<String, dynamic>;
    calls.add(call);
    final params = call['params'] as Map<String, dynamic>;
    if (params['cursor'] == 'history') {
      deepPageRequested.complete(call);
      return;
    }
    final result = switch (call['method']) {
      'project/list' => _page([
          {
            'id': 'registered',
            'name': 'Registered',
            'roots': [
              {'path': '/srv/registered'},
              {'path': '/srv/secondary/'},
              if (registerHistoryRoot) {'path': '/srv/older'},
            ],
          }
        ]),
      'thread/list' when params['projectId'] == 'registered' => _page([
          _thread(params['cursor'] == null ? 'primary' : 'secondary',
              '/srv/registered',
              project: 'registered')
        ], params['cursor'] == null ? 'registered-2' : 'registered-3'),
      'thread/list' when params['cwd'] == '/srv/older' => params['cursor'] ==
              null
          ? _page(
              [_thread('owned-at-older', '/srv/older', project: 'registered')],
              'directory-2')
          : _page([_thread('directory-task', '/srv/older/')]),
      'thread/list' when !params.containsKey('cwd') => _page([
          _thread('loose-at-root', '/srv/secondary/'),
          _thread('anonymous', _anonymous),
          if (newHeadDirectory)
            _thread('new', '/srv/new', updatedAt: '2026-09-01T00:00:00Z'),
        ], 'history'),
      _ => throw StateError('Unexpected RPC ${call['method']}'),
    };
    reply(call, result);
  }

  void reply(Map<String, dynamic> call, Map<String, dynamic> result) {
    _incoming.add(jsonEncode({'id': call['id'], 'result': result}));
  }

  void finishDiscovery(Map<String, dynamic> call) {
    reply(
        call,
        _page([
          _thread('directory-task', '/srv/older/'),
          _thread('owned-only', '/srv/owned-only', project: 'registered'),
          _thread('nested-anonymous', '$_anonymous/nested'),
        ]));
  }

  @override
  Future<void> close() => _incoming.close();
}

final class _Storage implements SecureKeyValueStore {
  final _values = <String, String>{};

  @override
  Future<String?> read({required String key}) async => _values[key];

  @override
  Future<void> delete({required String key}) async => _values.remove(key);

  @override
  Future<void> write({required String key, required String? value}) async {
    if (value == null) {
      _values.remove(key);
    } else {
      _values[key] = value;
    }
  }
}

HostProfile _offlineHost(String id) => HostProfile(
    id: id, label: id, hostName: '127.0.0.1', user: 'codex', port: -1);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Server server;
  late JsonRpcClient rpc;
  late _Storage storage;
  late SecureProfileStore store;
  late AppController controller;

  setUp(() {
    server = _Server();
    rpc = JsonRpcClient(server)..start();
    storage = _Storage();
    store = SecureProfileStore(storage);
    controller = AppController.connectedForTesting(rpc: rpc, store: store);
  });

  tearDown(() async {
    controller.dispose();
    await rpc.close();
  });

  test('shared projects coexist with paged unassigned directories', () async {
    await controller.refreshTasks();
    final deepPage = await server.deepPageRequested.future;
    expect(controller.projects.single.remoteId, 'registered');
    await controller.loadMoreProjectTasks();

    server.newHeadDirectory = true;
    await controller.refreshTasks();
    expect(
        controller.projects.map((p) => p.cwd), ['/srv/registered', '/srv/new']);

    server.finishDiscovery(deepPage);
    await pumpEventQueue();
    expect(controller.projects.map((p) => p.cwd),
        ['/srv/registered', '/srv/new', '/srv/older']);
    expect(controller.projectTasks.map((t) => t.id),
        unorderedEquals(['primary', 'secondary']));
    expect(controller.hasMoreProjectTasks, isTrue);
    expect(controller.hasMoreRecentTasks, isTrue);
    expect(controller.hasMoreUnassignedTasks, isTrue);
    expect(controller.unassignedTasks.map((t) => t.id),
        unorderedEquals(['loose-at-root', 'anonymous']));

    await controller.refreshTasks();
    expect(controller.projectTasks.map((t) => t.id),
        unorderedEquals(['primary', 'secondary']));
    expect(server.calls.where((c) => c['params']['cursor'] == 'history'),
        hasLength(1));

    final group = controller.projects.singleWhere((p) => p.cwd == '/srv/older');
    expect(group.isDirectoryGroup, isTrue);
    await controller.selectProject(group.id);
    expect(controller.projectTasks, isEmpty);
    expect(controller.hasMoreProjectTasks, isTrue);
    await controller.loadMoreProjectTasks();
    expect(controller.projectTasks.single.id, 'directory-task');
    await expectLater(
      controller.saveProject(
          projectId: group.id, name: 'Rename', cwd: '/srv/secondary'),
      throwsStateError,
    );
    await expectLater(controller.deleteProject(group.id), throwsStateError);

    server.registerHistoryRoot = true;
    await controller.refreshTasks();
    expect(
        controller.projects.map((p) => p.cwd), ['/srv/registered', '/srv/new']);
    expect(controller.selectedProject?.remoteId, 'registered');
    await expectLater(
      controller.saveProject(
          projectId: group.id, name: 'Stale edit', cwd: '/srv/older'),
      throwsStateError,
    );
    expect(server.calls.map((c) => c['method']).toSet(),
        {'project/list', 'thread/list'});
    expect((await store.readProjects('test')).single.remoteId, 'registered');
    await controller.disconnect();
    expect(
        controller.projects.map((p) => p.cwd), ['/srv/registered', '/srv/new']);
    await controller.selectProject(null);
    await controller.selectProject('remote:registered');
    expect(controller.projectTasks.single.id, 'primary');
    expect(controller.hasMoreProjectTasks, isFalse);

    final offline = AppController(store: SecureProfileStore(storage));
    addTearDown(offline.dispose);
    await offline.connectHost(_offlineHost('test'));
    expect(offline.isConnected, isFalse);
    expect(offline.projects.map((p) => p.cwd), ['/srv/registered', '/srv/new']);
  });

  test('late discovery cannot update another host or its cache', () async {
    await controller.refreshTasks();
    final deepPage = await server.deepPageRequested.future;
    await store
        .writeProjectActivity('other', {'/other/cache': DateTime.utc(2026)});

    server.finishDiscovery(deepPage);
    await controller.connectHost(_offlineHost('other'));
    expect(controller.isConnected, isFalse);
    expect(controller.projects.single.cwd, '/other/cache');
    expect(controller.projects.single.hostId, 'other');
    expect((await store.readProjectActivity('test')).keys, ['/srv/secondary']);
    expect((await store.readProjectActivity('other')).keys, ['/other/cache']);
  });
}
