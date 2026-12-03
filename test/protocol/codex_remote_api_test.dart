import 'dart:async';
import 'dart:convert';

import 'package:android_ssh_codex/src/protocol/codex_remote_api.dart';
import 'package:android_ssh_codex/src/protocol/json_rpc_client.dart';
import 'package:android_ssh_codex/src/protocol/rpc_transport.dart';
import 'package:android_ssh_codex/src/tasks/task_reducer.dart';
import 'package:android_ssh_codex/src/tasks/permission_mode.dart';
import 'package:flutter_test/flutter_test.dart';

final class _RecordingTransport implements RpcTransport {
  final incoming = StreamController<String>();
  final sent = <String>[];

  @override
  Stream<String> get messages => incoming.stream;

  @override
  void send(String message) => sent.add(message);

  @override
  Future<void> close() async {
    if (!incoming.isClosed) await incoming.close();
  }
}

void main() {
  test('native subagent activities survive live and historical parsing', () {
    final spawn = {
      'type': 'collabAgentToolCall',
      'id': 'spawn',
      'tool': 'spawnAgent',
      'status': 'completed',
      'receiverThreadIds': ['child'],
      'agentsStates': {
        'child': {'status': 'running'},
      },
    };
    final completion = {
      'type': 'subAgentActivity',
      'id': 'done',
      'kind': 'completed',
      'agentThreadId': 'child',
      'agentPath': '/root/reviewer',
    };
    final snapshot = CodexRemoteApi.parseThread({
      'id': 'parent',
      'turns': [
        {
          'id': 'turn',
          'items': [spawn, completion]
        },
      ],
    });
    expect(snapshot.items.first.subagents.single.status, 'running');
    expect(snapshot.items.last.subagents.single.label, 'reviewer');
    final event = CodexRemoteApi.parseNotification('item/completed', {
      'threadId': 'parent',
      'turnId': 'turn',
      'item': completion,
    });
    final child = event!.item!.subagents.single;
    expect(child.threadId, 'child');
    expect(child.status, 'completed');
  });

  test('subagent metadata is read without resuming or loading all turns',
      () async {
    final transport = _RecordingTransport();
    final rpc = JsonRpcClient(transport)..start();
    try {
      final reading = CodexRemoteApi(rpc).readSubagentDetails('child');
      final request = jsonDecode(transport.sent.single) as Map;
      expect(request['method'], 'thread/read');
      expect(request['params'], {'threadId': 'child', 'includeTurns': false});
      transport.incoming.add(jsonEncode({
        'id': request['id'],
        'result': {
          'thread': {
            'id': 'child',
            'agentNickname': 'Sage',
            'agentRole': 'reviewer'
          },
        },
      }));
      final details = await reading;
      expect(details.nickname, 'Sage');
      expect(details.role, 'reviewer');
    } finally {
      await rpc.close();
    }
  });

  test(
      'typed MCP mentions resolve against the task catalog and survive start and steer',
      () async {
    final transport = _RecordingTransport();
    final rpc = JsonRpcClient(transport)..start();
    final api = CodexRemoteApi(rpc);
    try {
      expect(await api.resolveMcpMentions('task', 'ordinary message'), isEmpty);
      expect(transport.sent, isEmpty);
      const text = r'Use $ssh-bridge and $camera-plugin, not $unknown';
      final resolving = api.resolveMcpMentions('task', text);
      final discovery = jsonDecode(transport.sent.single) as Map;
      expect(discovery['method'], 'mcpServerStatus/list');
      expect(discovery['params']['threadId'], 'task');
      transport.incoming.add(jsonEncode({
        'id': discovery['id'],
        'result': {
          'data': [
            {'name': 'ssh-bridge', 'tools': {}},
            {
              'name': 'plugin__camera__mcp',
              'pluginId': 'camera-plugin@local',
              'tools': {}
            },
          ]
        }
      }));
      final mentions = await resolving;
      expect(mentions.map((value) => value.toInput()['path']),
          ['mcp://ssh-bridge', 'plugin://camera-plugin@local']);
      expect(await api.resolveMcpMentions('task', text), hasLength(2));
      expect(transport.sent, hasLength(1));
      for (final steer in [false, true]) {
        final sending = steer
            ? api.steerTurn('task', 'active', text, mcpMentions: mentions)
            : api.startTurn('task', text,
                mcpMentions: mentions, serviceTier: 'ultrafast');
        final request = jsonDecode(transport.sent.last) as Map;
        expect(request['params']['input'], [
          {'type': 'text', 'text': text},
          {'type': 'mention', 'name': 'ssh-bridge', 'path': 'mcp://ssh-bridge'},
          {
            'type': 'mention',
            'name': 'camera-plugin',
            'path': 'plugin://camera-plugin@local'
          },
        ]);
        expect(request['params']['serviceTierForTurn'],
            steer ? null : 'ultrafast');
        transport.incoming.add(jsonEncode({'id': request['id'], 'result': {}}));
        await sending;
      }
    } finally {
      await rpc.close();
    }
  });
  test(
      'standalone start omits empty cwd and project instead of sending invalid cwd',
      () async {
    final transport = _RecordingTransport();
    final rpc = JsonRpcClient(transport)..start();
    try {
      final started = CodexRemoteApi(rpc).startThread(cwd: '  ');
      final request = jsonDecode(transport.sent.single) as Map;
      expect(request['params'], isEmpty);
      transport.incoming.add(jsonEncode({
        'id': request['id'],
        'result': {
          'thread': {'id': 'loose'}
        }
      }));
      expect((await started).id, 'loose');
    } finally {
      await rpc.close();
    }
  });

  test('permission choice is sent as native turn fields', () async {
    final transport = _RecordingTransport();
    final rpc = JsonRpcClient(transport)..start();
    try {
      final sent = CodexRemoteApi(rpc)
          .startTurn('task', 'hello', permissionMode: PermissionMode.workspace);
      final request = jsonDecode(transport.sent.single) as Map;
      expect(request['params']['approvalPolicy'], 'on-request');
      expect(request['params']['sandboxPolicy']['type'], 'workspaceWrite');
      transport.incoming.add(jsonEncode({'id': request['id'], 'result': {}}));
      await sent;
    } finally {
      await rpc.close();
    }
  });

  test(
      'MCP inventory uses task connection and paginates tools without executing them',
      () async {
    final transport = _RecordingTransport();
    final rpc = JsonRpcClient(transport)..start();
    try {
      final pending = CodexRemoteApi(rpc).listMcpServers('task');
      final first = jsonDecode(transport.sent.single) as Map;
      expect(first['method'], 'mcpServerStatus/list');
      expect(first['params']['threadId'], 'task');
      transport.incoming.add(jsonEncode({
        'id': first['id'],
        'result': {
          'data': [
            {
              'name': 'ssh',
              'authStatus': 'unsupported',
              'tools': {'remote_run': {}}
            }
          ],
          'nextCursor': 'next'
        }
      }));
      await Future<void>.delayed(Duration.zero);
      final second = jsonDecode(transport.sent.last) as Map;
      expect(second['params']['cursor'], 'next');
      transport.incoming.add(jsonEncode({
        'id': second['id'],
        'result': {'data': []}
      }));
      expect((await pending).single.tools, ['remote_run']);
      expect(transport.sent, hasLength(2));
    } finally {
      await rpc.close();
    }
  });
  for (final type in ['mcpToolCall', 'dynamicToolCall', 'agentMessage']) {
    test('$type retains native output images without base64 in tool details',
        () {
      const data = 'aW1hZ2U=';
      final blocks = [
        {'type': 'image', 'mimeType': 'image/png', 'data': data},
      ];
      final snapshot = CodexRemoteApi.parseThread({
        'id': 'thread',
        'turns': [
          {
            'items': [
              {
                'id': 'image',
                'type': type,
                if (type == 'mcpToolCall') 'result': {'content': blocks},
                if (type == 'dynamicToolCall')
                  'contentItems': [
                    {
                      'type': 'inputImage',
                      'imageUrl': 'data:image/png;base64,$data'
                    },
                  ],
                if (type == 'agentMessage') 'content': blocks,
              },
            ],
          },
        ],
      });
      final item = snapshot.items.single;
      expect(item.attachments.single.path, 'data:image/png;base64,$data');
      expect(item.attachments.single.isImage, isTrue);
      expect(item.detail ?? '', isNot(contains(data)));
    });
  }

  test('agent messages retain async questions from current Codex protocol', () {
    final snapshot = CodexRemoteApi.parseThread({
      'id': 'thread',
      'turns': [
        {
          'id': 'turn',
          'items': [
            {
              'id': 'question',
              'type': 'agentMessage',
              'text': '',
              'questions': [
                {
                  'title': 'Environment',
                  'options': ['Staging', 'Production'],
                },
              ],
            },
          ],
        },
      ],
    });

    expect(snapshot.items.single.questions.single.title, 'Environment');
    expect(snapshot.items.single.text, isEmpty);
    expect(
      snapshot.items.single.questions.single.options,
      ['Staging', 'Production'],
    );
  });

  test('image-only history is retained and survives item updates', () {
    final snapshot = CodexRemoteApi.parseThread({
      'id': 'thread',
      'turns': [
        {
          'id': 'turn',
          'items': [
            {
              'id': 'image',
              'type': 'userMessage',
              'content': [
                {'type': 'localImage', 'path': '/tmp/photo.png'},
              ],
            },
          ],
        },
      ],
    });
    final item = snapshot.items.single;
    expect(item.text, isEmpty);
    expect(item.attachments.single.path, '/tmp/photo.png');
    expect(
        item.copyWith(status: 'completed').attachments.single.isImage, isTrue);
  });

  test('start and steer send remote images as native inputs', () async {
    final transport = _RecordingTransport();
    final rpc = JsonRpcClient(transport)..start();
    final api = CodexRemoteApi(rpc);
    try {
      for (final steer in [false, true]) {
        final sending = steer
            ? api.steerTurn('thread', 'turn', 'look',
                imagePaths: ['/remote/image.png'])
            : api
                .startTurn('thread', 'look', imagePaths: ['/remote/image.png']);
        final request = jsonDecode(transport.sent.last) as Map<String, dynamic>;
        expect(request['method'], steer ? 'turn/steer' : 'turn/start');
        expect(request['params']['input'], [
          {'type': 'text', 'text': 'look'},
          {'type': 'localImage', 'path': '/remote/image.png'},
        ]);
        transport.incoming.add(
            jsonEncode({'id': request['id'], 'result': <String, dynamic>{}}));
        await sending;
      }
    } finally {
      await rpc.close();
    }
  });

  test('initialization opts into paged thread history', () async {
    final transport = _RecordingTransport();
    final rpc = JsonRpcClient(transport)..start();
    try {
      final initializing = CodexRemoteApi(rpc).initialize();
      final request = jsonDecode(transport.sent.single) as Map<String, dynamic>;

      expect(request['method'], 'initialize');
      expect(request['params'], {
        'clientInfo': {
          'name': 'android_ssh_codex',
          'title': 'Android SSH Codex',
          'version': '0.1.0',
        },
        'capabilities': {'experimentalApi': true},
      });
      transport.incoming.add(jsonEncode({
        'id': request['id'],
        'result': <String, dynamic>{},
      }));

      await initializing;
      expect(
        jsonDecode(transport.sent[1]),
        {
          'method': 'initialized',
          'params': <String, dynamic>{},
        },
      );
    } finally {
      await rpc.close();
    }
  });

  test('reads exactly one recent 20-item task page', () async {
    final transport = _RecordingTransport();
    final rpc = JsonRpcClient(transport)..start();
    try {
      final page = CodexRemoteApi(rpc).readTaskPage();
      final listRequest =
          jsonDecode(transport.sent.single) as Map<String, dynamic>;
      expect(listRequest, {
        'method': 'thread/list',
        'id': 1,
        'params': {
          'limit': 20,
          'archived': false,
          'sortKey': 'recency_at',
          'sortDirection': 'desc',
        },
      });
      transport.incoming.add(jsonEncode({
        'id': listRequest['id'],
        'result': {
          'data': [
            {'id': 'app-server', 'source': 'appServer'},
            {
              'id': 'import',
              'source': {'custom': 'desktop-import'},
            },
            {'id': 'old'},
            {'id': 'fork', 'forkedFromId': 'app-server'},
            {
              'id': 'spawned',
              'parentThreadId': 'app-server',
              'source': 'vscode'
            },
            {
              'id': 'review',
              'source': {'subAgent': 'review'},
            },
            {
              'id': 'legacy-spawn',
              'source': {
                'subAgent': {
                  'thread_spawn': {
                    'parent_thread_id': 'app-server',
                    'depth': 1
                  },
                },
              },
            },
          ],
          'nextCursor': 'next-page',
        },
      }));

      final result = await page;
      await pumpEventQueue();

      expect(result.tasks.map((task) => task.id),
          ['app-server', 'import', 'old', 'fork']);
      expect(result.nextCursor, 'next-page');
      expect(transport.sent, hasLength(1));
    } finally {
      await rpc.close();
    }
  });

  test('discovers project cwds across every 20-thread metadata page', () async {
    final transport = _RecordingTransport();
    final rpc = JsonRpcClient(transport)..start();
    try {
      final reading = CodexRemoteApi(rpc).readAllTaskCwds();
      final firstRequest =
          jsonDecode(transport.sent.single) as Map<String, dynamic>;
      transport.incoming.add(jsonEncode({
        'id': firstRequest['id'],
        'result': {
          'data': [
            {'id': 'one', 'cwd': '/srv/one'},
            {
              'id': 'child',
              'cwd': '/srv/child-only',
              'source': {'subAgent': 'compact'},
            },
          ],
          'nextCursor': 'page-2',
        },
      }));
      await pumpEventQueue();

      final secondRequest =
          jsonDecode(transport.sent.last) as Map<String, dynamic>;
      expect(secondRequest['params']['limit'], 20);
      expect(secondRequest['params']['cursor'], 'page-2');
      transport.incoming.add(jsonEncode({
        'id': secondRequest['id'],
        'result': {
          'data': [
            {'id': 'two', 'cwd': '/srv/two'},
            {'id': 'loose', 'cwd': ''},
          ],
          'nextCursor': null,
        },
      }));

      expect(await reading, {'/srv/one', '/srv/two'});
    } finally {
      await rpc.close();
    }
  });

  test('project activity keeps the newest task timestamp for each cwd',
      () async {
    final transport = _RecordingTransport();
    final rpc = JsonRpcClient(transport)..start();
    try {
      final reading = CodexRemoteApi(rpc).readProjectActivity();
      final firstRequest =
          jsonDecode(transport.sent.single) as Map<String, dynamic>;
      transport.incoming.add(jsonEncode({
        'id': firstRequest['id'],
        'result': {
          'data': [
            {
              'id': 'one-new',
              'cwd': '/srv/one',
              'updatedAt': '2026-09-02T08:00:00Z',
            },
            {
              'id': 'two',
              'cwd': '/srv/two',
              'updatedAt': '2026-09-01T08:00:00Z',
            },
          ],
          'nextCursor': 'page-2',
        },
      }));
      await pumpEventQueue();

      final secondRequest =
          jsonDecode(transport.sent.last) as Map<String, dynamic>;
      expect(secondRequest['params']['cursor'], 'page-2');
      transport.incoming.add(jsonEncode({
        'id': secondRequest['id'],
        'result': {
          'data': [
            {
              'id': 'one-old',
              'cwd': '/srv/one',
              'updatedAt': '2026-08-01T08:00:00Z',
            },
          ],
          'nextCursor': null,
        },
      }));

      expect(await reading, {
        '/srv/one': DateTime.utc(2026, 9, 2, 8),
        '/srv/two': DateTime.utc(2026, 9, 1, 8),
      });
    } finally {
      await rpc.close();
    }
  });

  test('project continuation adds cwd and the opaque cursor', () async {
    final transport = _RecordingTransport();
    final rpc = JsonRpcClient(transport)..start();
    try {
      final page = CodexRemoteApi(rpc).readTaskPage(
        cwd: '/srv/mobile',
        cursor: 'opaque-cursor',
      );
      final request = jsonDecode(transport.sent.single) as Map<String, dynamic>;

      expect(request['params'], {
        'limit': 20,
        'archived': false,
        'sortKey': 'recency_at',
        'sortDirection': 'desc',
        'cwd': '/srv/mobile',
        'cursor': 'opaque-cursor',
      });
      transport.incoming.add(jsonEncode({
        'id': request['id'],
        'result': {'data': []},
      }));

      await page;
      expect(transport.sent, hasLength(1));
    } finally {
      await rpc.close();
    }
  });

  test('reads at most twenty items and returns them chronologically', () async {
    final transport = _RecordingTransport();
    final rpc = JsonRpcClient(transport)..start();
    try {
      final reading = CodexRemoteApi(rpc).readThreadTurnsPage('thr_1');
      final request = jsonDecode(transport.sent.single) as Map<String, dynamic>;

      expect(request, {
        'method': 'thread/items/list',
        'id': 1,
        'params': {
          'threadId': 'thr_1',
          'limit': 20,
          'sortDirection': 'desc',
        },
      });
      transport.incoming.add(jsonEncode({
        'id': request['id'],
        'result': {
          'data': [
            {
              'turnId': 'same-large-turn',
              'item': {'id': 'new', 'type': 'agentMessage', 'text': 'Newest'},
            },
            {
              'turnId': 'same-large-turn',
              'item': {'id': 'old', 'type': 'userMessage', 'text': 'Older'},
            },
          ],
          'nextCursor': 'opaque-older-cursor',
        },
      }));

      final page = await reading;
      expect(page.items.map((item) => item.id), ['old', 'new']);
      expect(page.items.map((item) => item.turnId),
          ['same-large-turn', 'same-large-turn']);
      expect(page.nextCursor, 'opaque-older-cursor');
    } finally {
      await rpc.close();
    }
  });

  test('passes the opaque cursor when reading an older turn page', () async {
    final transport = _RecordingTransport();
    final rpc = JsonRpcClient(transport)..start();
    try {
      final reading = CodexRemoteApi(rpc).readThreadTurnsPage(
        'thr_1',
        cursor: 'opaque-older-cursor',
      );
      final request = jsonDecode(transport.sent.single) as Map<String, dynamic>;

      expect(request['params'], {
        'threadId': 'thr_1',
        'limit': 20,
        'sortDirection': 'desc',
        'cursor': 'opaque-older-cursor',
      });
      transport.incoming.add(jsonEncode({
        'id': request['id'],
        'result': {'data': <Object>[], 'nextCursor': null},
      }));

      final page = await reading;
      expect(page.items, isEmpty);
      expect(page.nextCursor, isNull);
    } finally {
      await rpc.close();
    }
  });

  test('reads legacy history through full turn pages after method unavailable',
      () async {
    final transport = _RecordingTransport();
    final rpc = JsonRpcClient(transport)..start();
    addTearDown(rpc.close);
    final api = CodexRemoteApi(rpc);
    final reading = api.readThreadTurnsPage('legacy');
    final request = jsonDecode(transport.sent.single) as Map<String, dynamic>;
    expect(request['method'], 'thread/items/list');
    transport.incoming.add(jsonEncode({
      'id': request['id'],
      'error': {
        'code': -32601,
        'message': 'thread/items/list is not supported yet'
      },
    }));
    await pumpEventQueue();
    final fallback = jsonDecode(transport.sent.last) as Map<String, dynamic>;
    expect(fallback['method'], 'thread/turns/list');
    final params = {
      'threadId': 'legacy',
      'limit': 5,
      'sortDirection': 'desc',
      'itemsView': 'full',
    };
    expect(fallback['params'], params);
    transport.incoming.add(jsonEncode({
      'id': fallback['id'],
      'result': {
        'data': [
          {
            'id': 'recent',
            'items': [
              {'id': 'u', 'type': 'userMessage', 'text': 'Question'},
              {'id': 'a', 'type': 'agentMessage', 'text': 'Answer'},
            ],
          },
          {
            'id': 'older',
            'items': [
              {'id': 'before', 'type': 'agentMessage', 'text': 'Earlier'},
            ],
          },
        ],
        'nextCursor': 'turn-cursor',
      },
    }));
    final page = await reading;
    expect(page.items.map((item) => item.id), ['before', 'u', 'a']);
    expect(
        page.items.map((item) => item.turnId), ['older', 'recent', 'recent']);
    final more = api.readThreadTurnsPage('legacy', cursor: page.nextCursor);
    final next = jsonDecode(transport.sent.last) as Map<String, dynamic>;
    expect(next['method'], 'thread/turns/list');
    expect(next['params'], {...params, 'cursor': 'turn-cursor'});
    transport.incoming.add(jsonEncode({
      'id': next['id'],
      'result': {'data': []},
    }));
    expect((await more).items, isEmpty);
    expect(transport.sent, hasLength(3));
  });

  test('loaded thread list sends an explicit empty params object', () async {
    final transport = _RecordingTransport();
    final rpc = JsonRpcClient(transport)..start();
    try {
      final loaded = CodexRemoteApi(rpc).readLoadedThreadIds();

      final loadedRequest =
          jsonDecode(transport.sent.single) as Map<String, dynamic>;
      transport.incoming.add(jsonEncode({
        'id': loadedRequest['id'],
        'result': {'data': []},
      }));
      await loaded;

      expect(loadedRequest, {
        'method': 'thread/loaded/list',
        'id': 1,
        'params': <String, dynamic>{},
      });
    } finally {
      await rpc.close();
    }
  });

  test('resumes a thread without returning its unbounded history', () async {
    final transport = _RecordingTransport();
    final rpc = JsonRpcClient(transport)..start();
    try {
      final resuming = CodexRemoteApi(rpc).resumeThread('thr_large');
      final request = jsonDecode(transport.sent.single) as Map<String, dynamic>;

      expect(request, {
        'method': 'thread/resume',
        'id': 1,
        'params': {
          'threadId': 'thr_large',
          'excludeTurns': true,
        },
      });
      transport.incoming.add(jsonEncode({
        'id': request['id'],
        'result': {
          'thread': {'id': 'thr_large', 'turns': <Object>[]},
          'model': 'actual-model',
          'reasoningEffort': 'high',
          'serviceTier': 'fast',
        },
      }));

      final settings = await resuming;
      expect(settings.model, 'actual-model');
      expect(settings.effort, 'high');
      expect(settings.serviceTier, 'fast');
    } finally {
      await rpc.close();
    }
  });

  test('maps a persisted Codex thread to a task snapshot', () {
    final snapshot = CodexRemoteApi.parseThread({
      'id': 'thr_1',
      'name': 'Fix login',
      'cwd': '/srv/app',
      'updatedAt': 1785484800,
      'status': {'type': 'active'},
      'turns': [
        {
          'items': [
            {'id': 'u1', 'type': 'userMessage', 'text': 'Fix login'},
            {'id': 'a1', 'type': 'agentMessage', 'text': 'Inspecting.'},
          ],
        },
      ],
    });

    expect(snapshot.id, 'thr_1');
    expect(snapshot.title, 'Fix login');
    expect(snapshot.status, TaskStatus.running);
    expect(snapshot.items.map((item) => item.kind), [
      TaskItemKind.user,
      TaskItemKind.agent,
    ]);
  });

  test('lists enabled skills for one stable cwd', () async {
    final transport = _RecordingTransport();
    final rpc = JsonRpcClient(transport)..start();
    try {
      final skills = CodexRemoteApi(rpc).listSkills('/srv/mobile');
      final request = jsonDecode(transport.sent.single) as Map<String, dynamic>;

      expect(request['method'], 'skills/list');
      expect(request['params'], {
        'cwds': ['/srv/mobile'],
      });
      transport.incoming.add(jsonEncode({
        'id': request['id'],
        'result': {
          'data': [
            {
              'cwd': '/srv/mobile',
              'skills': [
                {
                  'name': 'release',
                  'description': 'Prepare a release',
                  'path': '/home/pi/.codex/skills/release/SKILL.md',
                  'enabled': true,
                },
                {
                  'name': 'disabled',
                  'description': 'Disabled',
                  'path': '/tmp/disabled/SKILL.md',
                  'enabled': false,
                },
              ],
              'errors': [],
            },
          ],
        },
      }));

      final result = await skills;
      expect(result.map((skill) => skill.name), ['release']);
      expect(result.single.path, endsWith('/release/SKILL.md'));
    } finally {
      await rpc.close();
    }
  });

  test('reads every visible model and its advertised reasoning efforts',
      () async {
    final transport = _RecordingTransport();
    final rpc = JsonRpcClient(transport)..start();
    try {
      final models = CodexRemoteApi(rpc).readModelCatalog();
      final firstRequest =
          jsonDecode(transport.sent.single) as Map<String, dynamic>;

      expect(firstRequest, {
        'method': 'model/list',
        'id': 1,
        'params': {'limit': 100, 'includeHidden': false},
      });
      transport.incoming.add(jsonEncode({
        'id': firstRequest['id'],
        'result': {
          'data': [
            {
              'id': 'gpt-5.6-sol',
              'model': 'gpt-5.6-sol',
              'displayName': 'GPT-5.6 Sol',
              'description': 'Frontier coding model',
              'hidden': false,
              'isDefault': true,
              'defaultReasoningEffort': 'high',
              'serviceTiers': [
                {'id': 'fast', 'name': 'Fast', 'description': ''}
              ],
              'supportedReasoningEfforts': [
                {
                  'reasoningEffort': 'medium',
                  'description': 'Fast and capable',
                },
                {
                  'reasoningEffort': 'high',
                  'description': 'Deeper reasoning',
                },
              ],
            },
          ],
          'nextCursor': 'model-page-2',
        },
      }));
      await pumpEventQueue();

      final secondRequest =
          jsonDecode(transport.sent[1]) as Map<String, dynamic>;
      expect(secondRequest['params'], {
        'limit': 100,
        'includeHidden': false,
        'cursor': 'model-page-2',
      });
      transport.incoming.add(jsonEncode({
        'id': secondRequest['id'],
        'result': {
          'data': [
            {
              'id': 'gpt-5.6-terra',
              'model': 'gpt-5.6-terra',
              'displayName': 'GPT-5.6 Terra',
              'description': 'Balanced coding model',
              'hidden': false,
              'isDefault': false,
              'defaultReasoningEffort': 'medium',
              'supportedReasoningEfforts': [
                {
                  'reasoningEffort': 'medium',
                  'description': 'Balanced reasoning',
                },
              ],
            },
          ],
          'nextCursor': null,
        },
      }));

      final result = await models;
      expect(result.map((model) => model.id), [
        'gpt-5.6-sol',
        'gpt-5.6-terra',
      ]);
      expect(result.first.isDefault, isTrue);
      expect(result.first.defaultReasoningEffort, 'high');
      expect(result.first.supportsFast, isTrue);
      expect(result.last.supportsFast, isFalse);
      expect(
        result.first.supportedReasoningEfforts
            .map((option) => '${option.effort}:${option.description}'),
        ['medium:Fast and capable', 'high:Deeper reasoning'],
      );
    } finally {
      await rpc.close();
    }
  });

  test('starts a turn with a structured skill input', () async {
    final transport = _RecordingTransport();
    final rpc = JsonRpcClient(transport)..start();
    try {
      final turn = CodexRemoteApi(rpc).startTurn(
        'thr_1',
        r'$release Prepare version 2',
        skill: const RemoteSkill(
          name: 'release',
          description: 'Prepare a release',
          path: '/home/pi/.codex/skills/release/SKILL.md',
        ),
      );
      final request = jsonDecode(transport.sent.single) as Map<String, dynamic>;

      expect(request['params'], {
        'threadId': 'thr_1',
        'input': [
          {'type': 'text', 'text': r'$release Prepare version 2'},
          {
            'type': 'skill',
            'name': 'release',
            'path': '/home/pi/.codex/skills/release/SKILL.md',
          },
        ],
      });
      transport.incoming.add(jsonEncode({
        'id': request['id'],
        'result': {'turn': {}},
      }));
      await turn;
    } finally {
      await rpc.close();
    }
  });

  for (final tier in ['priority', 'default']) {
    test('turn start sends explicit $tier service tier', () async {
      final transport = _RecordingTransport();
      final rpc = JsonRpcClient(transport)..start();
      try {
        final turn =
            CodexRemoteApi(rpc).startTurn('thread', 'hello', serviceTier: tier);
        final request =
            jsonDecode(transport.sent.single) as Map<String, dynamic>;
        expect(request['params']['serviceTierForTurn'], tier);
        transport.incoming.add(jsonEncode({'id': request['id'], 'result': {}}));
        await turn;
      } finally {
        await rpc.close();
      }
    });
  }

  test('starts a turn with selected model and reasoning effort', () async {
    final transport = _RecordingTransport();
    final rpc = JsonRpcClient(transport)..start();
    try {
      final turn = CodexRemoteApi(rpc).startTurn(
        'thr_1',
        'Use the selected settings',
        model: 'gpt-5.6-sol',
        effort: 'high',
      );
      final request = jsonDecode(transport.sent.single) as Map<String, dynamic>;

      expect(request['params'], {
        'threadId': 'thr_1',
        'input': [
          {'type': 'text', 'text': 'Use the selected settings'},
        ],
        'model': 'gpt-5.6-sol',
        'effort': 'high',
      });
      transport.incoming.add(jsonEncode({
        'id': request['id'],
        'result': {'turn': {}},
      }));
      await turn;
    } finally {
      await rpc.close();
    }
  });

  test('finds and steers the active turn owned by another client', () async {
    final transport = _RecordingTransport();
    final rpc = JsonRpcClient(transport)..start();
    final api = CodexRemoteApi(rpc);
    try {
      final reading = api.readActiveTurnId('thr_1');
      final readRequest =
          jsonDecode(transport.sent.single) as Map<String, dynamic>;
      expect(readRequest, {
        'method': 'thread/turns/list',
        'id': 1,
        'params': {
          'threadId': 'thr_1',
          'limit': 1,
          'sortDirection': 'desc',
          'itemsView': 'notLoaded',
        },
      });
      transport.incoming.add(jsonEncode({
        'id': readRequest['id'],
        'result': {
          'data': [
            {'id': 'turn_live', 'status': 'inProgress'},
          ],
        },
      }));
      expect(await reading, 'turn_live');

      final steering = api.steerTurn(
        'thr_1',
        'turn_live',
        'Check the failing test first.',
      );
      final steerRequest =
          jsonDecode(transport.sent[1]) as Map<String, dynamic>;
      expect(steerRequest, {
        'method': 'turn/steer',
        'id': 2,
        'params': {
          'threadId': 'thr_1',
          'expectedTurnId': 'turn_live',
          'input': [
            {'type': 'text', 'text': 'Check the failing test first.'},
          ],
        },
      });
      transport.incoming.add(jsonEncode({
        'id': steerRequest['id'],
        'result': {'turnId': 'turn_live'},
      }));
      await steering;
    } finally {
      await rpc.close();
    }
  });

  test('sets and reads the persisted thread goal', () async {
    final transport = _RecordingTransport();
    final rpc = JsonRpcClient(transport)..start();
    final api = CodexRemoteApi(rpc);
    try {
      final setting = api.setThreadGoal(
        'thr_1',
        objective: 'Finish the migration',
        tokenBudget: 40000,
      );
      final setRequest =
          jsonDecode(transport.sent.single) as Map<String, dynamic>;
      expect(setRequest['params'], {
        'threadId': 'thr_1',
        'origin': 'user',
        'objective': 'Finish the migration',
        'status': 'active',
        'tokenBudget': 40000,
      });
      transport.incoming.add(jsonEncode({
        'id': setRequest['id'],
        'result': {
          'goal': {
            'threadId': 'thr_1',
            'objective': 'Finish the migration',
            'status': 'active',
            'tokenBudget': 40000,
            'tokensUsed': 12,
            'timeUsedSeconds': 3,
          },
        },
      }));
      final goal = await setting;

      expect(goal.objective, 'Finish the migration');
      expect(goal.tokensUsed, 12);

      final reading = api.readThreadGoal('thr_1');
      final getRequest = jsonDecode(transport.sent[1]) as Map<String, dynamic>;
      transport.incoming.add(jsonEncode({
        'id': getRequest['id'],
        'result': {'goal': null},
      }));

      expect(await reading, isNull);
    } finally {
      await rpc.close();
    }
  });

  test('clears a goal and starts stable context compaction', () async {
    final transport = _RecordingTransport();
    final rpc = JsonRpcClient(transport)..start();
    final api = CodexRemoteApi(rpc);
    try {
      final clearing = api.clearThreadGoal('thr_1');
      final clearRequest =
          jsonDecode(transport.sent.single) as Map<String, dynamic>;
      expect(clearRequest, {
        'method': 'thread/goal/clear',
        'id': 1,
        'params': {'threadId': 'thr_1', 'origin': 'user'},
      });
      transport.incoming.add(jsonEncode({
        'id': clearRequest['id'],
        'result': <String, dynamic>{},
      }));
      await clearing;

      final compacting = api.compactThread('thr_1');
      final compactRequest =
          jsonDecode(transport.sent[1]) as Map<String, dynamic>;
      expect(compactRequest, {
        'method': 'thread/compact/start',
        'id': 2,
        'params': {'threadId': 'thr_1'},
      });
      transport.incoming.add(jsonEncode({
        'id': compactRequest['id'],
        'result': <String, dynamic>{},
      }));
      await compacting;
    } finally {
      await rpc.close();
    }
  });

  test('preserves unknown items as visible activity instead of dropping them',
      () {
    final snapshot = CodexRemoteApi.parseThread({
      'id': 'thr_2',
      'status': {'type': 'idle'},
      'turns': [
        {
          'items': [
            {'id': 'future', 'type': 'newServerItem', 'summary': 'New event'},
          ],
        },
      ],
    });

    expect(snapshot.items.single.kind, TaskItemKind.notice);
    expect(snapshot.items.single.text, contains('New event'));
  });

  test('maps live agent deltas into reducer events with stable event ids', () {
    final mapped = CodexRemoteApi.parseNotification(
      'item/agentMessage/delta',
      {
        'threadId': 'thr_1',
        'itemId': 'a1',
        'delta': 'hello',
        'sequence': 8,
      },
    );
    final reducer = TaskReducer();
    final epoch = reducer.beginConnection();

    reducer.applyEvent(epoch, mapped!);
    reducer.applyEvent(epoch, mapped);

    expect(reducer.state.tasks['thr_1']?.items.single.text, 'hello');
  });

  test('drops an empty agent message shell before it reaches the timeline', () {
    final notification = CodexRemoteApi.parseNotification(
      'item/started',
      const {
        'threadId': 'thr_1',
        'item': {'id': 'agent-shell', 'type': 'agentMessage'},
      },
    );
    final snapshot = CodexRemoteApi.parseThread({
      'id': 'thr_1',
      'turns': [
        {
          'items': [
            {'id': 'agent-shell', 'type': 'agentMessage'},
            {'id': 'answer', 'type': 'agentMessage', 'text': 'Done'},
          ],
        },
      ],
    });

    expect(notification, isNull);
    expect(snapshot.items.map((item) => item.id), ['answer']);
    expect(snapshot.items.single.text, 'Done');
  });

  test('appends repeated identical deltas when the protocol has no sequence',
      () {
    final reducer = TaskReducer();
    final epoch = reducer.beginConnection();
    for (var index = 0; index < 2; index++) {
      reducer.applyEvent(
        epoch,
        CodexRemoteApi.parseNotification(
          'item/agentMessage/delta',
          const {
            'threadId': 'thr_1',
            'turnId': 'turn_1',
            'itemId': 'a1',
            'delta': ' ',
          },
        )!,
      );
    }

    expect(reducer.state.tasks['thr_1']?.items.single.text, '  ');
  });
}
