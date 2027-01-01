import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:android_ssh_codex/src/attachments.dart';
import 'package:android_ssh_codex/src/connection_keep_alive.dart';
import 'package:android_ssh_codex/src/diagnostics.dart';
import 'package:android_ssh_codex/src/profiles/host_profile.dart';
import 'package:android_ssh_codex/src/profiles/profile_store.dart';
import 'package:android_ssh_codex/src/t3/controller/t3_app_controller.dart';
import 'package:android_ssh_codex/src/t3/model/t3_server_config.dart';
import 'package:android_ssh_codex/src/t3/model/t3_turn_item.dart';
import 'package:android_ssh_codex/src/t3/transport/t3_attachment_uploader.dart';
import 'package:android_ssh_codex/src/t3/transport/t3_http_auth_client.dart';
import 'package:android_ssh_codex/src/t3/transport/t3_thread_notifications.dart';
import 'package:android_ssh_codex/src/t3/ui/t3_app.dart';
import 'package:android_ssh_codex/src/t3/ui/t3_thread_view.dart';
import 'package:android_ssh_codex/src/t3/ui/t3_workspace_view.dart';
import 'package:android_ssh_codex/src/t3/ui/widgets/t3_attachment_strip.dart';
import 'package:android_ssh_codex/src/t3/ui/widgets/t3_diff_sheet.dart';
import 'package:android_ssh_codex/src/t3/ui/widgets/t3_downloads_sheet.dart';
import 'package:android_ssh_codex/src/t3/ui/widgets/t3_model_picker_sheet.dart';
import 'package:android_ssh_codex/src/t3/ui/widgets/t3_port_forwards_sheet.dart';
import 'package:android_ssh_codex/src/t3/ui/widgets/t3_provider_badge.dart';
import 'package:android_ssh_codex/src/t3/ui/widgets/t3_queue_panel.dart';
import 'package:android_ssh_codex/src/t3/ui/widgets/t3_subagents_sheet.dart';
import 'package:android_ssh_codex/src/t3/ui/widgets/t3_turn_item_tile.dart';
import 'package:android_ssh_codex/src/t3/ui/widgets/t3_user_input_card.dart';
import 'package:android_ssh_codex/src/transport/download_queue.dart';
import 'package:android_ssh_codex/src/transport/ssh_connector.dart';
import 'package:android_ssh_codex/src/ui/widgets/new_session_dialog.dart';
import 'package:android_ssh_codex/src/ui/widgets/workspace_pane.dart';
import 'package:android_ssh_codex/src/ui/widgets/timeline_item.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart' show LogicalKeyboardKey, MethodCall;
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../state/t3_models_and_commands_test.dart' show timestamp, turnItem;
import '../state/t3_shell_reducer_test.dart' show appThread;

const _subscribeShell = 'orchestration.subscribeShell';
const _subscribeThread = 'orchestration.subscribeThread';
const _dispatchCommand = 'orchestration.dispatchCommand';
const _archivedSnapshot = 'orchestration.getArchivedShellSnapshot';
const _fullThreadDiff = 'orchestration.getFullThreadDiff';
const _threadFamily = 'orchestration.getThreadFamily';
const _promptSuggestion = 'orchestration.subscribePromptSuggestion';
const _commandOutput = 'orchestration.subscribeCommandOutput';
const _createProject = 'projects.createNew';
const _mutateProject = 'projects.mutate';
const _answerSecret = 'secrets.answerRequest';
const _forceStopThread = 'orchestration.forceStopThread';
const _mintAttachment = 'attachments.createUploadUrl';
const _deleteAttachment = 'attachments.delete';

const _codex = {'instanceId': 'codex', 'model': 'gpt-6.2-sol'};
const _antigravity = {'instanceId': 'antigravity', 'model': 'gemini-pro'};

void main() {
  _testApp('navigates between hosts and threads on a phone',
      (tester, server) async {
    final navigation = find.byType(NavigationBar);
    await server.mount(tester);
    expect(find.byType(Scaffold), findsOneWidget);
    expect(find.text('Remote T3'), findsOneWidget);
    expect(tester.getSize(navigation).height, 56);
    expect(tester.widget<NavigationBar>(navigation).selectedIndex, 0);
    expect(tester.widget<IconButton>(_shellAction('Port forwards')).onPressed,
        isNull);
    expect(tester.widget<IconButton>(_shellAction('Open T3 Web UI')).onPressed,
        isNull);

    await _tapFinder(
        tester, find.widgetWithText(NavigationDestination, 'Threads'));
    expect(tester.widget<NavigationBar>(navigation).selectedIndex, 1);
    expect(
        find.text('Connect an SSH host to load T3 threads.'), findsOneWidget);
    await _tapFinder(
        tester, find.widgetWithText(NavigationDestination, 'Hosts'));
    await server.connectWorkspace(tester);
    expect(tester.widget<NavigationBar>(navigation).selectedIndex, 1);
    expect(find.text('Workspace'), findsOneWidget);

    await _tapFinder(
        tester, find.widgetWithText(NavigationDestination, 'Hosts'));
    expect(find.widgetWithText(CircleAvatar, 'B'), findsOneWidget);
    expect(find.text('Connected'), findsOneWidget);
    expect(server.controller.isConnected, isTrue);
    await _tapFinder(
        tester, find.widgetWithText(NavigationDestination, 'Threads'));

    await server.openExistingThread(tester);
    expect(navigation, findsNothing);
    expect(find.byType(AppBar), findsOneWidget);
    await _tapTooltip(tester, 'Back to threads');
    expect(server.controller.activeThreadId, isNull);
    expect(tester.widget<NavigationBar>(navigation).selectedIndex, 1);
  });

  _testApp('uses the desktop rail and split view at 800 pixels',
      (tester, server) async {
    await server.mountWorkspace(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    tester.view.physicalSize = const Size(800, 800);
    await server.mount(tester, withHost: false);

    final rail = find.byKey(const Key('compact-navigation'));
    expect(tester.getSize(rail).width, 72);
    expect(find.byType(AppBar), findsNothing);
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.byTooltip('Remote T3'), findsOneWidget);
    expect(
        tester.widget<IconButton>(_iconButton('Threads')).isSelected, isTrue);
    expect(find.text('Select a thread'), findsOneWidget);
    final pane = find.ancestor(
      of: _modeTab('Projects'),
      matching: find.byWidgetPredicate(
          (widget) => widget is SizedBox && widget.width == 360),
    );
    expect(tester.getSize(pane).width, 360);

    await server.openExistingThread(tester);
    final detail = find.byType(T3ThreadView);
    expect(tester.getTopLeft(detail).dx, tester.getTopRight(pane).dx + 1);
    expect(find.text('Select a thread'), findsNothing);
    expect(find.byTooltip('Back to threads'), findsNothing);
    await _tapTooltip(tester, 'Hosts');
    expect(find.text('SSH hosts'), findsOneWidget);
    await _tapTooltip(tester, 'Threads');
    expect(detail, findsOneWidget);
  });

  _testApp('opens the exact notification thread from the Hosts tab', (
    tester,
    server,
  ) async {
    await server.mountWorkspace(tester);
    await _tapFinder(
      tester,
      find.widgetWithText(NavigationDestination, 'Hosts'),
    );
    final navigation = find.byType(NavigationBar);
    expect(tester.widget<NavigationBar>(navigation).selectedIndex, 0);

    const channel = T3ThreadNotifications.channel;
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(
        const MethodCall('openThread', {'threadId': 'thread-2'}),
      ),
      null,
    );
    await _finishAnimations(tester);
    expect(server.controller.activeThreadId, 'thread-2');
    expect(server.socket.payload(_subscribeThread)['threadId'], 'thread-2');

    server.socket.chunk(_subscribeThread, [
      _threadSnapshot(
        id: 'thread-2',
        title: 'Antigravity thread',
        model: _antigravity,
      ),
    ]);
    await _finishAnimations(tester);
    expect(find.byType(T3ThreadView), findsOneWidget);
    expect(find.text('Antigravity thread'), findsOneWidget);
    await _tapTooltip(tester, 'Back to threads');
    expect(tester.widget<NavigationBar>(navigation).selectedIndex, 1);
  });

  _testApp('filters project and recent threads and creates in a chosen project',
      (tester, server) async {
    await server.mountWorkspace(tester);
    final search = _hint('Search threads');
    expect(find.byType(WorkspacePane), findsOneWidget);
    for (final action in [
      'Refresh tasks',
      'Manage tasks',
      'Add project',
      'Edit project',
      'Delete project',
    ]) {
      expect(find.byTooltip(action), findsNothing);
    }
    expect(_modeTab('Projects'), findsOneWidget);
    expect(find.text('/workspace/project-1'), findsOneWidget);
    for (final query in [
      'antigravity thread',
      'GEMINI-PRO',
      'GEMINI PRO',
      'feature/layout'
    ]) {
      await tester.enterText(search, query);
      await tester.pump();
      expect(find.text('Antigravity thread'), findsOneWidget);
      expect(find.text('Codex thread'), findsNothing);
    }
    await tester.enterText(search, 'does not match');
    await tester.pump();
    expect(find.text('No matching threads'), findsOneWidget);

    await tester.enterText(search, ' App Project ');
    await _tapFinder(tester, _modeTab('Threads'));
    expect(find.byType(DropdownButtonFormField<String>), findsNothing);
    expect(find.text('Recent threads'), findsOneWidget);
    expect(find.text('Newest activity first'), findsOneWidget);
    expect(find.widgetWithText(ListTile, 'App project'), findsNWidgets(2));
    await tester.enterText(search, 'antigravity');
    await tester.pump();
    expect(find.text('Antigravity thread'), findsOneWidget);
    expect(find.text('Codex thread'), findsNothing);

    await _tapTooltip(tester, 'New thread');
    await _tapFinder(tester, find.byType(DropdownButtonFormField<String>));
    await _tap(tester, 'Other project');
    await tester.enterText(_field('Title'), 'Another project thread');
    await _tap(tester, 'Create');
    expect(
        server.socket.commands.single, containsPair('projectId', 'project-2'));
  });

  _testApp('applies T3 lineage to thread lists, search and live updates',
      (tester, server) async {
    await server.mountWorkspace(tester);
    const forkLineage = {
      'parentThreadId': 'root',
      'relationshipToParent': 'fork',
      'rootThreadId': 'root',
      'sideChat': false,
      'workflowStep': false,
    };
    final fork = {
      ..._shellThread('fork', 'Fork discussion', _codex),
      'lineage': forkLineage,
    };
    server.socket.chunk(_subscribeShell, [
      {
        'kind': 'snapshot',
        'snapshot': {
          'schemaVersion': 2,
          'snapshotSequence': 9,
          'projects': [_project('project-1', 'App project', model: _codex)],
          'threads': [
            _shellThread('root', 'Root discussion', _codex),
            fork,
            {
              ..._shellThread('subagent', 'Subagent discussion', _codex),
              'lineage': {...forkLineage, 'relationshipToParent': 'subagent'},
            },
            {
              ..._shellThread('side-chat', 'Side chat discussion', _codex),
              'lineage': {...forkLineage, 'sideChat': true},
            },
            {
              ..._shellThread('workflow', 'Workflow step discussion', _codex),
              'lineage': {
                'parentThreadId': null,
                'relationshipToParent': null,
                'rootThreadId': 'workflow',
                'workflowStep': true,
              },
            },
          ],
          'archivedThreads': [],
        },
      },
      {'kind': 'synchronized'},
    ]);
    await _finishAnimations(tester);
    expect(server.controller.shellState.threads.keys,
        unorderedEquals(['root', 'fork', 'subagent', 'side-chat', 'workflow']));

    await _tapFinder(
      tester,
      find.byKey(const ValueKey(('t3-subagent-toggle', 'root'))),
    );
    final search = _hint('Search threads');
    for (final mode in ['Projects', 'Threads']) {
      await _tapFinder(tester, _modeTab(mode));
      for (final query in ['', 'discussion']) {
        await tester.enterText(search, query);
        await tester.pump();
        expect(find.text('Root discussion'), findsOneWidget);
        expect(find.text('Fork discussion'), findsOneWidget);
        expect(find.text('Subagent discussion'), findsOneWidget);
        expect(find.text('Side chat discussion'), findsNothing);
        expect(find.text('Workflow step discussion'), findsNothing);
      }
    }

    await tester.enterText(search, 'fork discussion');
    await tester.pump();
    for (final (sequence, sideChat) in [(10, true), (11, false)]) {
      server.socket.chunk(_subscribeShell, [
        {
          'kind': 'thread.updated',
          'sequence': sequence,
          'location': 'active',
          'thread': {
            ...fork,
            'lineage': {...forkLineage, 'sideChat': sideChat}
          },
        },
      ]);
      await _finishAnimations(tester);
      expect(find.text('Fork discussion'),
          sideChat ? findsNothing : findsOneWidget);
      expect(find.text('No matching threads'),
          sideChat ? findsOneWidget : findsNothing);
    }

    await server.controller.selectThread('subagent');
    await _finishAnimations(tester);
    expect(server.socket.payload(_subscribeThread)['threadId'], 'subagent');
    expect(tester.widget<T3ThreadView>(find.byType(T3ThreadView)).thread?.id,
        'subagent');
  });

  _testApp('opens an encoded Markdown thread link and returns to its parent', (
    tester,
    server,
  ) async {
    const childId = 'thread:delegated-task:command%3Amcp%3A123';
    await server.mountWorkspace(tester);
    await server.openExistingThread(
      tester,
      items: [
        _assistant('link', 1, 'See [W14](t3-thread://v2/env-1/$childId).'),
      ],
    );

    await _tapMarkdownLink(tester, 'W14');
    await _finishAnimations(tester);
    expect(server.socket.payload(_subscribeThread)['threadId'], childId);
    server.socket.chunk(_subscribeThread, [
      _threadSnapshot(id: childId, title: 'Delegated thread'),
    ]);
    await _finishAnimations(tester);
    expect(find.text('Delegated thread'), findsOneWidget);
    expect(find.byKey(const Key('t3-subagent-parent-bar')), findsOneWidget);
    await _tap(tester, 'Back to Codex thread');
    expect(server.socket.payload(_subscribeThread)['threadId'], 'thread-1');
    expect(find.byKey(const Key('t3-subagent-parent-bar')), findsNothing);
  });

  _testApp('opens the exact encoded thread ID from a message quick-open chip', (
    tester,
    server,
  ) async {
    const childId = 'thread:delegated-task:command%3Amcp%3A123';
    await server.mountWorkspace(tester);
    await server.openExistingThread(tester, items: [
      _assistant('link', 1, '[W14](t3-thread://v2/env-1/$childId)'),
    ]);

    await _tapFinder(
      tester,
      find.descendant(
        of: find.byKey(const Key('t3-message-thread-links')),
        matching: find.widgetWithText(ActionChip, 'W14'),
      ),
    );

    expect(server.socket.payload(_subscribeThread)['threadId'], childId);
    expect(find.byKey(const Key('t3-subagent-parent-bar')), findsOneWidget);
    expect(find.text('Back to Codex thread'), findsOneWidget);
  });

  _testApp('reports cross-environment thread links and stays connected', (
    tester,
    server,
  ) async {
    await server.mountWorkspace(tester);
    await server.openExistingThread(
      tester,
      items: [
        _assistant(
          'link',
          1,
          '[Remote thread](t3-thread://v2/other-env/thread-x)',
        ),
      ],
    );

    await _tapMarkdownLink(tester, 'Remote thread');
    await _finishAnimations(tester);
    expect(find.byType(SnackBar), findsOneWidget);
    expect(
      find.textContaining(
        'This thread link belongs to another T3 environment.',
      ),
      findsOneWidget,
    );
    expect(server.controller.isConnected, isTrue);
    expect(server.controller.activeThreadId, 'thread-1');
  });

  _testApp('nests subagents in the wide sidebar and returns via system Back', (
    tester,
    server,
  ) async {
    tester.view.physicalSize = const Size(800, 800);
    await server.mountWorkspace(tester);
    server.socket.chunk(_subscribeShell, [
      {
        'kind': 'thread.updated',
        'sequence': 9,
        'location': 'active',
        'thread': _subagentThread('child', 'Running review', running: true),
      },
    ]);
    await _finishAnimations(tester);
    final toggle =
        find.byKey(const ValueKey(('t3-subagent-toggle', 'thread-1')));
    final child = find.widgetWithText(ListTile, 'Running review');
    final parent = find.text('Codex thread');
    expect(find.text('1 subagent · 1 running'), findsOneWidget);
    expect(find.text('Running review'), findsNothing);

    await _tapFinder(tester, toggle);
    expect(
      tester.getTopLeft(child).dy,
      greaterThan(tester.getTopLeft(parent).dy),
    );
    expect(
      find.descendant(
        of: child,
        matching: find.byIcon(Icons.subdirectory_arrow_right),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: child,
        matching: find.byType(CircularProgressIndicator),
      ),
      findsOneWidget,
    );

    await _tapFinder(tester, child);
    expect(server.socket.payload(_subscribeThread)['threadId'], 'child');
    expect(tester.widget<ListTile>(child).selected, isTrue);
    expect(find.text('Back to Codex thread'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await _finishAnimations(tester);
    expect(server.socket.payload(_subscribeThread)['threadId'], 'thread-1');
    expect(server.controller.activeThreadId, 'thread-1');
    expect(find.byKey(const Key('t3-subagent-parent-bar')), findsNothing);
  });

  _testApp('bounds the wide sidebar viewport for 60 subagents', (
    tester,
    server,
  ) async {
    tester.view.physicalSize = const Size(800, 1000);
    await server.mountWorkspace(tester);
    final updatedAt = DateTime.parse(timestamp);
    server.socket.chunk(_subscribeShell, [
      for (var index = 1; index <= 60; index++)
        {
          'kind': 'thread.updated',
          'sequence': 8 + index,
          'location': 'active',
          'thread': {
            ..._subagentThread(
              'subagent-$index',
              'Subagent ${index.toString().padLeft(2, '0')}',
              running: true,
            ),
            'updatedAt':
                updatedAt.subtract(Duration(seconds: index)).toIso8601String(),
          },
        },
    ]);
    await _finishAnimations(tester);

    final toggle =
        find.byKey(const ValueKey(('t3-subagent-toggle', 'thread-1')));
    final viewport =
        find.byKey(const ValueKey(('t3-subagent-viewport', 'thread-1')));
    final nextThread = find.text('Antigravity thread');
    expect(find.text('60 subagents · 60 running'), findsOneWidget);
    expect(viewport, findsNothing);
    expect(find.text('Subagent 01'), findsNothing);
    expect(find.byIcon(Icons.subdirectory_arrow_right), findsNothing);
    expect(nextThread.hitTestable(), findsOneWidget);

    await _tapFinder(tester, toggle);
    expect(tester.getSize(viewport).height, lessThanOrEqualTo(260.0));
    expect(nextThread.hitTestable(), findsOneWidget);
    expect(
      tester.getTopLeft(nextThread).dy,
      greaterThan(tester.getBottomLeft(viewport).dy),
    );

    final lastChild = find.widgetWithText(ListTile, 'Subagent 60');
    expect(lastChild, findsNothing);
    await tester.scrollUntilVisible(
      lastChild,
      200,
      scrollable: find.descendant(
        of: viewport,
        matching: find.byType(Scrollable),
      ),
    );
    await _tapFinder(tester, lastChild);
    expect(server.socket.payload(_subscribeThread)['threadId'], 'subagent-60');

    await _tapFinder(tester, toggle);
    expect(viewport, findsNothing);
    expect(lastChild, findsNothing);
    expect(nextThread.hitTestable(), findsOneWidget);
  });

  _testApp(
    'opens running subagent chips and loads the full family in the sheet',
    (tester, server) async {
      await server.mountWorkspace(tester);
      final running = _subagentThread('child', 'Running review', running: true);
      server.socket.chunk(_subscribeShell, [
        {
          'kind': 'thread.updated',
          'sequence': 9,
          'location': 'active',
          'thread': running,
        },
      ]);
      await _finishAnimations(tester);
      await server.openExistingThread(tester);

      final strip = find.byKey(const Key('t3-active-subagents-strip'));
      final chip = find.descendant(
        of: strip,
        matching: find.widgetWithText(ActionChip, 'Running review'),
      );
      await _tapFinder(tester, chip);
      expect(server.socket.payload(_subscribeThread)['threadId'], 'child');
      await _tap(tester, 'Back to Codex thread');

      server.socket.family = [
        running,
        _subagentThread('completed', 'Completed review'),
      ];
      await _tapTooltip(tester, 'Subagents');
      final sheet = find.byType(T3SubagentsSheet);
      expect(sheet, findsOneWidget);
      expect(server.socket.payload(_threadFamily), {'threadId': 'thread-1'});
      final completed = find.descendant(
        of: sheet,
        matching: find.text('Completed review'),
      );
      await _tapFinder(tester, completed);
      expect(sheet, findsNothing);
      expect(server.socket.payload(_subscribeThread)['threadId'], 'completed');
      expect(find.text('Back to Codex thread'), findsOneWidget);
    },
  );

  _testApp('shows completed subagents in the header badge and thread strip', (
    tester,
    server,
  ) async {
    await server.mountWorkspace(tester);
    await server.openExistingThread(
      tester,
      snapshot: _threadSnapshot(subagents: [
        {
          'id': 'subagent-1',
          'threadId': 'thread-1',
          'parentNodeId': 'node-1',
          'origin': 'app_owned',
          'driver': 'codex',
          'providerInstanceId': 'codex',
          'childThreadId': 'completed',
          'title': 'Completed review',
          'prompt': 'Review the changes',
          'status': 'completed',
          'result': 'Review finished',
        },
      ]),
    );

    final badge = tester.widget<Badge>(find.descendant(
      of: _iconButton('Subagents'),
      matching: find.byType(Badge),
    ));
    expect(badge.isLabelVisible, isTrue);
    expect((badge.label as Text).data, '1');

    final strip = find.byKey(const Key('t3-active-subagents-strip'));
    final completed = find.descendant(
      of: strip,
      matching: find.widgetWithText(ActionChip, 'Completed review'),
    );
    expect(
        find.descendant(
          of: completed,
          matching: find.byIcon(Icons.check_circle_outline),
        ),
        findsOneWidget);
    await _tapFinder(
      tester,
      find.descendant(
        of: strip,
        matching: find.widgetWithText(ActionChip, 'Subagents (1)'),
      ),
    );
    final sheet = find.byType(T3SubagentsSheet);
    expect(sheet, findsOneWidget);
    expect(find.descendant(of: sheet, matching: find.text('Completed review')),
        findsOneWidget);
    await tester.binding.handlePopRoute();
    await _finishAnimations(tester);

    await _tapFinder(tester, completed);
    expect(server.socket.payload(_subscribeThread)['threadId'], 'completed');
    expect(find.byKey(const Key('t3-subagent-parent-bar')), findsOneWidget);
    expect(find.text('Back to Codex thread'), findsOneWidget);
  });

  _testApp('opens a completed subagent from the workspace thread menu', (
    tester,
    server,
  ) async {
    await server.mountWorkspace(tester);
    final completed = _subagentThread('completed', 'Completed review');
    server.socket.family = [completed];

    await _tapFinder(
      tester,
      find.descendant(
        of: find.byKey(const ValueKey('thread-1')),
        matching: find.byTooltip('Thread actions'),
      ),
    );
    await _tap(tester, 'Subagents');
    final sheet = find.byType(T3SubagentsSheet);
    expect(sheet, findsOneWidget);
    expect(server.socket.payload(_threadFamily), {'threadId': 'thread-1'});

    await _tapFinder(
      tester,
      find.descendant(of: sheet, matching: find.text('Completed review')),
    );
    expect(sheet, findsNothing);
    expect(server.socket.payload(_subscribeThread)['threadId'], 'completed');

    final snapshot =
        _threadSnapshot(id: 'completed', title: 'Completed review');
    (snapshot['projection'] as Map<String, Object?>)['thread'] = completed;
    server.socket.chunk(_subscribeThread, [snapshot]);
    await _finishAnimations(tester);
    expect(find.byKey(const Key('t3-subagent-parent-bar')), findsOneWidget);
    await _tap(tester, 'Back to Codex thread');
    expect(server.socket.payload(_subscribeThread)['threadId'], 'thread-1');
  });

  _testApp('steers, edits, cancels and resumes from the thread queue panel',
      (tester, server) async {
    await server.mountWorkspace(tester);
    await server.openExistingThread(
      tester,
      activeRun: true,
      queuedRun: true,
    );

    expect(find.byType(T3QueuePanel), findsOneWidget);
    expect(find.text('Queued prompt'), findsOneWidget);
    server.socket.nextDispatchError = 'Steer target changed';
    await _tap(tester, 'Steer now');
    expect(find.textContaining('Could not steer queued run.'), findsOneWidget);
    expect(find.textContaining('Steer target changed'), findsOneWidget);
    expect(server.controller.isConnected, isTrue);
    await _tap(tester, 'Steer now');
    expect(find.textContaining('Steer target changed'), findsNothing);

    await _tap(tester, 'Edit');
    expect(find.text('Edit queued message'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), 'Updated queued prompt');
    await _tap(tester, 'Save');
    await _tap(tester, 'Cancel');
    await _tap(tester, 'Resume queue');
    final commands = server.socket.commands;
    expect(commands.map((command) => command['type']), [
      'queued-message.promote-to-steer',
      'queued-message.promote-to-steer',
      'queued-run.edit',
      'queued-run.cancel',
      'queue.resume',
    ]);
    expect(commands[1], containsPair('queuedRunId', 'run-queued'));
    expect(commands[1], containsPair('targetRunId', 'run-1'));
    expect(commands[2], containsPair('text', 'Updated queued prompt'));
    expect(commands[2], containsPair('runId', 'run-queued'));
    expect(commands[3], containsPair('runId', 'run-queued'));
    expect(commands[4], containsPair('threadId', 'thread-1'));
  });

  _testApp(
      'retries a failed attachment and preserves it across a rejected send',
      (tester, server) async {
    server.picker = ({required image}) async {
      expect(image, isFalse);
      return _draftFile;
    };
    final firstUpload = Completer<void>();
    server.uploadGate = firstUpload.future;
    await server.mountWorkspace(tester);
    await server.openExistingThread(tester);
    final field = _hint('Message T3');
    final send = _iconButton('Send message');
    await tester.enterText(field, 'Summarize this report');

    await _chooseAttachment(tester, 'Attach file');
    expect(
        _attachments(tester).single.status, T3DraftAttachmentStatus.uploading);
    expect(tester.widget<IconButton>(send).onPressed, isNull);
    firstUpload.completeError(StateError('Upload retry needed'));
    await _finishAnimations(tester);
    expect(_attachments(tester).single.status, T3DraftAttachmentStatus.failed);
    expect(find.byTooltip('Retry report.txt'), findsOneWidget);
    expect(tester.widget<IconButton>(send).onPressed, isNull);

    server.uploadGate = null;
    await _tapTooltip(tester, 'Retry report.txt');
    final attached = _attachments(tester).single;
    expect(attached.status, T3DraftAttachmentStatus.ready);
    expect(server.uploadedBytes, [
      [1, 2, 3, 4],
      [1, 2, 3, 4]
    ]);
    expect(server.readPaths, [_draftFile.path]);
    expect(server.socket.payload(_mintAttachment), {
      'type': 'file',
      'name': 'report.txt',
      'mimeType': 'text/plain',
      'sizeBytes': 4,
    });

    server.socket.nextDispatchError = 'Attachment message rejected';
    await _tapTooltip(tester, 'Send message');
    expect(find.textContaining('Attachment message rejected'), findsOneWidget);
    expect(tester.widget<TextField>(field).controller!.text,
        'Summarize this report');
    expect(_attachments(tester).single.uploaded, same(attached.uploaded));
    expect(server.socket.deletedAttachments, isEmpty);
    expect(server.controller.isConnected, isTrue);

    await tester.pump(const Duration(seconds: 4));
    await _finishAnimations(tester);
    await _tapTooltip(tester, 'Send message');
    expect(find.byType(T3AttachmentStrip), findsNothing);
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    expect(server.socket.commands, hasLength(2));
    for (final command in server.socket.commands) {
      expect(command, containsPair('text', 'Summarize this report'));
      expect(
          command,
          containsPair(
              'attachments', [attached.uploaded!.toChatAttachmentJson()]));
    }
    expect(server.socket.deletedAttachments, isEmpty);
  });

  _testApp(
      'removes uploaded drafts, discards on close, and sends an image alone',
      (tester, server) async {
    server.picker = ({required image}) async {
      expect(image, isTrue);
      return const LocalAttachment(
        name: 'diagram.png',
        path: '/picked/diagram.png',
        size: 4,
        isImage: true,
        mimeType: 'image/png',
      );
    };
    await server.mountWorkspace(tester);
    await server.openExistingThread(tester);

    await _chooseAttachment(tester, 'Attach image');
    await _finishAnimations(tester);
    expect(_attachments(tester).single.uploaded?.type, 'image');
    final removed = _attachments(tester).single.uploaded!.id;
    await _tapTooltip(tester, 'Remove diagram.png');
    expect(find.byType(T3AttachmentStrip), findsNothing);
    expect(server.socket.deletedAttachments, [removed]);

    await _chooseAttachment(tester, 'Attach image');
    await _finishAnimations(tester);
    final sent = _attachments(tester).single.uploaded!;
    await _tapTooltip(tester, 'Send message');
    expect(server.socket.commands.single, containsPair('text', ''));
    expect(server.socket.commands.single,
        containsPair('attachments', [sent.toChatAttachmentJson()]));
    expect(server.socket.deletedAttachments, [removed]);

    await _chooseAttachment(tester, 'Attach image');
    await _finishAnimations(tester);
    final abandoned = _attachments(tester).single.uploaded!.id;
    await _tapTooltip(tester, 'Back to threads');
    expect(find.byType(T3ThreadView), findsNothing);
    expect(server.socket.deletedAttachments, [removed, abandoned]);
  });

  _testApp('opens the workspace port forwards and downloads sheets',
      (tester, server) async {
    await server.mountWorkspace(tester);
    await _tapTooltip(tester, 'Port forwards');
    expect(find.byType(T3PortForwardsSheet), findsOneWidget);
    await tester.binding.handlePopRoute();
    await _finishAnimations(tester);
    await _tapTooltip(tester, 'Downloads');
    expect(find.byType(T3DownloadsSheet), findsOneWidget);
    expect(find.text('No downloads yet'), findsOneWidget);
  });

  _testApp('confirms a Markdown localhost forward and reuses the listener',
      (tester, server) async {
    await server.mountWorkspace(tester);
    await server.openExistingThread(tester, items: [
      _assistant('dev', 1, '[Open app](http://localhost:3000/app?q=1#view)'),
    ]);
    await _tapMarkdownLink(tester, 'Open app');
    await _finishAnimations(tester);
    expect(find.text('Forward remote port?'), findsOneWidget);
    expect(server.controller.portForwards.rules, isEmpty);
    await _tap(tester, 'Cancel');
    expect(server.openedUris, isEmpty);
    expect(server.controller.portForwards.rules, isEmpty);

    final listener = _ForwardListener();
    await IOOverrides.runZoned(
      () async {
        await _tapMarkdownLink(tester, 'Open app');
        await _finishAnimations(tester);
        expect(find.text('Forward remote port?'), findsOneWidget);
        await _tap(tester, 'Forward and open');
      },
      serverSocketBind: (address, port,
          {backlog = 0, v6Only = false, shared = false}) async {
        expect(address, InternetAddress.loopbackIPv4);
        expect(port, 3000);
        return listener;
      },
    );
    final manager = server.controller.portForwards;
    final rule = manager.rules.single;
    final localPort = manager.stateFor(rule.id).localPort;
    expect(localPort, listener.port);
    final forwarded = Uri.parse('http://127.0.0.1:$localPort/app?q=1#view');
    expect(server.openedUris, [forwarded]);

    server.webUiOpens = false;
    await _tapMarkdownLink(tester, 'Open app');
    await _finishAnimations(tester);
    expect(find.text('Forward remote port?'), findsNothing);
    expect(server.openedUris, [forwarded, forwarded]);
    expect(manager.rules.single.id, rule.id);
    expect(find.textContaining('Could not open URL.'), findsOneWidget);

    await _tapTooltip(tester, 'Back to threads');
    final badge = tester.widget<Badge>(find.descendant(
      of: find.byTooltip('Port forwards'),
      matching: find.byType(Badge),
    ));
    expect(badge.isLabelVisible, isTrue);
    expect((badge.label as Text).data, '1');
    await _tapTooltip(tester, 'Port forwards');
    await _tap(tester, 'Open HTTP URL');
    expect(
        find.descendant(
          of: find.byType(T3PortForwardsSheet),
          matching: find.textContaining('Could not open URL.'),
        ),
        findsOneWidget);
  });

  _testApp('foreground lifecycle logs a rejected probe and keeps the session',
      (tester, server) async {
    await server.mountWorkspace(tester);
    final socket = server.socket..nextProbeError = 'Probe unavailable';
    final events = <String>[];
    await Diagnostics.relayWhile((event, _) => events.add(event), () async {
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await _finishAnimations(tester);
    });
    expect(events, contains('t3.connection.probeFailed'));
    expect(socket.payload('server.probe'), isEmpty);
    expect(server.controller.isConnected, isTrue);
    expect(tester.takeException(), isNull);
  });

  _testApp('visits unread threads and dispatches thread row actions',
      (tester, server) async {
    await server.mountWorkspace(tester);
    final socket = server.socket;
    final thread = _shellThread('thread-1', 'Codex thread', _codex);
    final unread = {
      ...thread,
      'latestVisibleMessage': {
        'id': 'message-1',
        'role': 'assistant',
        'text': 'New reply',
        'updatedAt': timestamp,
      },
    };
    var sequence = 8;
    Future<void> publish(Map<String, Object?> thread) async {
      socket.chunk(_subscribeShell, [
        {
          'kind': 'thread.updated',
          'sequence': ++sequence,
          'location': 'active',
          'thread': thread,
        },
      ]);
      await _finishAnimations(tester);
    }

    Future<void> menu(String action) async {
      await _tapFinder(
          tester,
          find.descendant(
            of: find.byKey(const ValueKey('thread-1')),
            matching: find.byTooltip('Thread actions'),
          ));
      await _tap(tester, action);
    }

    await publish(unread);
    expect(find.text('Done'), findsOneWidget);
    expect(find.byTooltip('Unread'), findsOneWidget);
    await server.openExistingThread(tester);
    expect(
        socket.commands.single,
        allOf(
          containsPair('type', 'thread.visit'),
          containsPair('threadId', 'thread-1'),
          containsPair('opened', true),
        ));
    await _tapTooltip(tester, 'Back to threads');
    await menu('Mark read');
    expect(socket.commands.last['type'], 'thread.visit');
    await publish({...unread, 'lastVisitedAt': timestamp});
    expect(find.text('Done'), findsNothing);
    expect(find.byTooltip('Unread'), findsNothing);
    await menu('Mark unread');
    expect(socket.commands.last['type'], 'thread.mark-unread');

    await menu('Settle');
    expect(socket.commands.last['type'], 'thread.settle');
    await publish({...thread, 'settledAt': timestamp});
    expect(find.byTooltip('Settled'), findsOneWidget);
    await menu('Unsettle');
    expect(socket.commands.last['type'], 'thread.unsettle');
    await publish(thread);
    expect(find.byTooltip('Settled'), findsNothing);

    await menu('Fork');
    final fork = socket.commands.last;
    expect(fork['type'], 'thread.fork');
    expect(fork['sourceThreadId'], 'thread-1');
    expect(
        socket.payload(_subscribeThread)['threadId'], fork['targetThreadId']);
    await _tapTooltip(tester, 'Back to threads');
    await menu('Delete');
    expect(find.text('Delete thread permanently?'), findsOneWidget);
    expect(socket.commands.last, fork);
    await _tap(tester, 'Delete');
    expect(
        socket.commands.last,
        allOf(
          containsPair('type', 'thread.delete'),
          containsPair('threadId', 'thread-1'),
        ));
  });

  _testApp('shows a green Done indicator and clears it after visiting', (
    tester,
    server,
  ) async {
    await server.mountWorkspace(tester);
    final socket = server.socket;
    final completed = {
      ..._shellThread('thread-1', 'Codex thread', _codex),
      'status': 'completed',
      'latestRunCompletedAt': timestamp,
      'lastVisitedAt': '2026-12-02T07:00:00.000Z',
    };
    var sequence = 8;
    Future<void> publish(Map<String, Object?> thread) async {
      socket.chunk(_subscribeShell, [
        {
          'kind': 'thread.updated',
          'sequence': ++sequence,
          'location': 'active',
          'thread': thread,
        },
      ]);
      await _finishAnimations(tester);
    }

    await publish(completed);
    final done = find.text('Done');
    final check = find.byIcon(Icons.check_circle);
    final unread = find.byTooltip('Unread');
    expect(done, findsOneWidget);
    expect(check, findsOneWidget);
    final colors = Theme.of(tester.element(done)).colorScheme;
    final green = colors.brightness == Brightness.dark
        ? const Color(0xFF4ADE80)
        : const Color(0xFF16A34A);
    expect(tester.widget<Text>(done).style?.color, green);
    expect(tester.widget<Icon>(check).color, green);
    expect(unread, findsOneWidget);
    expect(find.descendant(of: unread, matching: done), findsOneWidget);

    await server.openExistingThread(tester);
    final visit = socket.commands.single;
    expect(visit, containsPair('type', 'thread.visit'));
    await publish({...completed, 'lastVisitedAt': visit['visitedAt']});
    await _tapTooltip(tester, 'Back to threads');
    expect(find.text('Codex thread'), findsOneWidget);
    expect(done, findsNothing);
    expect(check, findsNothing);
    expect(unread, findsNothing);
  });

  _testApp('shows live run statuses and marks an unread failure read', (
    tester,
    server,
  ) async {
    await server.mountWorkspace(tester);
    final socket = server.socket;
    final thread = _shellThread('thread-1', 'Codex thread', _codex);
    final row = find.byKey(const ValueKey('thread-1'));
    Finder inRow(Finder target) => find.descendant(of: row, matching: target);
    var sequence = 8;
    const failure = {'status': 'failed', 'latestRunStartedAt': timestamp};
    for (final (label, icon, changes)
        in <(String, IconData?, Map<String, Object?>)>[
      ('Working', null, {'status': 'running'}),
      ('Setting up', null, {'status': 'preparing'}),
      ('Waiting', Icons.hourglass_empty, {'status': 'waiting'}),
      (
        'Input',
        Icons.help_outline,
        {
          'status': 'running',
          'pendingRuntimeRequest': {
            'id': 'input-1',
            'kind': 'user_input',
            'createdAt': timestamp,
          },
        },
      ),
      (
        'Limited',
        Icons.warning_amber_outlined,
        {...failure, 'lastErrorClass': 'usage_limit'},
      ),
      ('Failed', Icons.error_outline, failure),
    ]) {
      socket.chunk(_subscribeShell, [
        {
          'kind': 'thread.updated',
          'sequence': ++sequence,
          'location': 'active',
          'thread': {...thread, ...changes},
        },
      ]);
      await _finishAnimations(tester);
      expect(inRow(find.text(label)), findsOneWidget);
      expect(
        inRow(
          icon == null
              ? find.byType(CircularProgressIndicator)
              : find.byIcon(icon),
        ),
        findsOneWidget,
      );
    }

    await _tapFinder(tester, inRow(find.byTooltip('Thread actions')));
    await _tap(tester, 'Mark read');
    final visit = socket.commands.single;
    expect(visit, containsPair('type', 'thread.visit'));
    socket.chunk(_subscribeShell, [
      {
        'kind': 'thread.updated',
        'sequence': ++sequence,
        'location': 'active',
        'thread': {...thread, ...failure, 'lastVisitedAt': visit['visitedAt']},
      },
    ]);
    await _finishAnimations(tester);
    expect(inRow(find.text('Failed')), findsNothing);
    await _tapFinder(tester, inRow(find.byTooltip('Thread actions')));
    expect(find.text('Mark unread'), findsOneWidget);
  });

  _testApp(
      'refreshes the shell and manages archived threads from the workspace',
      (tester, server) async {
    await server.mountWorkspace(tester);
    final socket = server.socket;
    final originalSubscription = socket.requestId(_subscribeShell);
    final gesture = await tester.startGesture(
      tester.getCenter(find.text('Codex thread')),
    );
    await gesture.moveBy(const Offset(0, 24));
    await tester.pump();
    await gesture.moveBy(const Offset(0, 250));
    await tester.pump();
    expect(find.byType(RefreshProgressIndicator), findsOneWidget);
    await gesture.up();
    await _finishAnimations(tester);
    // Stream cancellation can complete on the real event loop.
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(socket.requestId(_subscribeShell), isNot(originalSubscription));
    expect(socket.payload(_subscribeShell), isNot(contains('afterSequence')));
    socket.chunk(_subscribeShell, [
      _shellSnapshot,
      {'kind': 'synchronized'},
    ]);
    await _finishAnimations(tester);
    expect(server.controller.isShellStale, isFalse);

    socket.archived = [
      {
        ..._shellThread('archived-1', 'Restore thread', _codex),
        'archivedAt': timestamp
      },
      {
        ..._shellThread('archived-2', 'Remove thread', _codex),
        'archivedAt': timestamp
      },
    ];
    await _tapTooltip(tester, 'Archived threads');
    expect(socket.payload(_archivedSnapshot), isEmpty);
    expect(find.text('Restore thread'), findsOneWidget);
    expect(find.text('Remove thread'), findsOneWidget);
    await _tapFinder(
        tester,
        find.descendant(
          of: find.byKey(const ValueKey('archived-1')),
          matching: find.text('Unarchive'),
        ));
    expect(
        socket.commands.last,
        allOf(
          containsPair('type', 'thread.unarchive'),
          containsPair('threadId', 'archived-1'),
        ));
    expect(find.text('Restore thread'), findsNothing);
    await _tap(tester, 'Delete');
    expect(find.text('Delete thread permanently?'), findsOneWidget);
    await _tap(tester, 'Delete');
    expect(
        socket.commands.last,
        allOf(
          containsPair('type', 'thread.delete'),
          containsPair('threadId', 'archived-2'),
        ));
    expect(find.text('No archived threads'), findsOneWidget);
  });

  _testApp('creates, selects, updates, archives and deletes projects',
      (tester, server) async {
    await server.mountWorkspace(tester);
    final socket = server.socket;
    var sequence = 8;
    Future<void> menu(String action) async {
      await _tapTooltip(tester, 'Project actions');
      await _tap(tester, action);
    }

    Future<void> publish(Map<String, Object?> project) async {
      socket.chunk(_subscribeShell, [
        {'kind': 'project.updated', 'sequence': ++sequence, 'project': project},
      ]);
      await _finishAnimations(tester);
    }

    String? selectedProject() => tester
        .widget<T3WorkspaceView>(find.byType(T3WorkspaceView))
        .selectedProject
        ?.id;

    await menu('New project');
    final dialogFields = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );
    await tester.enterText(dialogFields, 'Fresh project');
    await _tap(tester, 'Create');
    expect(socket.payload(_createProject), {'name': 'Fresh project'});
    await publish(_project('fresh-project', 'Fresh project'));
    expect(selectedProject(), 'fresh-project');

    await menu('New project');
    await _tap(tester, 'Existing folder');
    await tester.enterText(dialogFields.first, 'Existing project');
    await tester.enterText(dialogFields.last, '/workspace/existing');
    await _tap(tester, 'Create folder if missing');
    await _tap(tester, 'Create');
    final created = socket.payload(_mutateProject);
    final id = created['projectId'] as String;
    expect(
        created,
        allOf(
          containsPair('type', 'project.create'),
          containsPair('title', 'Existing project'),
          containsPair('workspaceRoot', '/workspace/existing'),
          containsPair('createWorkspaceRootIfMissing', true),
        ));
    var project = {
      ..._project(id, 'Existing project'),
      'workspaceRoot': '/workspace/existing',
    };
    await publish(project);
    expect(selectedProject(), id);

    await menu('Rename project');
    await tester.enterText(dialogFields, 'Renamed project');
    await _tap(tester, 'Save');
    expect(
        socket.payload(_mutateProject),
        allOf(
          containsPair('type', 'project.update'),
          containsPair('projectId', id),
          containsPair('title', 'Renamed project'),
        ));
    project = {...project, 'title': 'Renamed project'};
    await publish(project);

    await menu('Pin project');
    expect(socket.payload(_mutateProject), containsPair('pinned', true));
    project = {...project, 'pinnedAt': timestamp};
    await publish(project);
    await menu('Unpin project');
    expect(socket.payload(_mutateProject), containsPair('pinned', false));

    await menu('Archive project');
    expect(socket.payload(_mutateProject), containsPair('archived', true));
    await publish({...project, 'archivedAt': timestamp});
    expect(selectedProject(), 'project-1');

    socket.chunk(_subscribeShell, [
      {
        'kind': 'thread.updated',
        'sequence': ++sequence,
        'location': 'archive',
        'thread': {
          ..._shellThread('archived-1', 'Archived thread', _codex),
          'archivedAt': timestamp,
        },
      },
    ]);
    await _finishAnimations(tester);
    await menu('Delete project');
    expect(find.text('Delete "App project" and its threads?'), findsOneWidget);
    await _tap(tester, 'Delete');
    expect(
        socket.payload(_mutateProject),
        allOf(
          containsPair('type', 'project.delete'),
          containsPair('projectId', 'project-1'),
          containsPair('force', true),
        ));
    expect(socket.payload(_mutateProject)['expectedThreadIds'],
        unorderedEquals(['thread-1', 'thread-2', 'archived-1']));
  });

  _testApp('accepts suggestions, sends with explicit modes and restores drafts',
      (tester, server) async {
    await server.mountWorkspace(tester);
    await server.openExistingThread(tester, activeRun: true);
    final socket = server.socket;
    final composer = _hint('Message T3');
    final picker = find.byKey(const Key('t3-send-mode-picker'));
    final suggestion = find.byKey(const Key('t3-prompt-suggestion'));
    String draft() => tester.widget<TextField>(composer).controller!.text;

    socket.chunk(_promptSuggestion, [
      {'runId': 'run-1', 'text': 'Suggested follow-up'},
    ]);
    await _finishAnimations(tester);
    await _tapFinder(tester, suggestion);
    expect(draft(), 'Suggested follow-up');
    expect(suggestion, findsNothing);
    expect(server.controller.promptSuggestion, isNull);

    await _tapFinder(tester, picker);
    await _tap(tester, 'Steer — redirect active run');
    await _tapTooltip(tester, 'Steer current run');
    expect(socket.commands.last['dispatchMode'],
        {'type': 'steer_active', 'targetRunId': 'run-1'});
    expect(server.controller.draftTextForThread('thread-1'), isEmpty);

    socket.chunk(_promptSuggestion, [
      {'runId': 'run-1', 'text': 'Queue this next'},
    ]);
    await _finishAnimations(tester);
    await _tapFinder(tester, composer);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(draft(), 'Queue this next');
    await _tapFinder(tester, picker);
    await _tap(tester, 'Queue — send after active run');
    await _tapFinder(tester, composer);
    expect(find.byTooltip('Queue message'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _finishAnimations(tester);
    expect(
        socket.commands.last['dispatchMode'], {'type': 'queue_after_active'});
    expect(socket.commands.last['explicitQueue'], isTrue);

    await tester.enterText(composer, 'Draft in Codex');
    await _tapTooltip(tester, 'Back to threads');
    await _tap(tester, 'Antigravity thread');
    socket.chunk(_subscribeThread, [
      _threadSnapshot(id: 'thread-2', model: _antigravity, queuedRun: true),
    ]);
    await _finishAnimations(tester);
    expect(draft(), isEmpty);
    await _tapFinder(tester, picker);
    final steer = find.ancestor(
      of: find.text('Steer — redirect active run'),
      matching: find.byWidgetPredicate((widget) => widget is PopupMenuItem),
    );
    expect(tester.widget<PopupMenuItem>(steer).enabled, isFalse);
    await tester.binding.handlePopRoute();
    await _finishAnimations(tester);
    await tester.enterText(composer, 'Draft in Antigravity');
    await _tapTooltip(tester, 'Back to threads');
    await server.openExistingThread(tester, activeRun: true);
    expect(draft(), 'Draft in Codex');
    expect(find.byTooltip('Send message'), findsOneWidget);
    await _tapTooltip(tester, 'Back to threads');
    await _tap(tester, 'Antigravity thread');
    expect(draft(), 'Draft in Antigravity');
  });

  _testApp('loads diffs and wires secrets, plans and grouped activity',
      (tester, server) async {
    await server.mountWorkspace(tester);
    final snapshot = _threadSnapshot(items: [
      {
        ...turnItem('secret_request', id: 'secret-1', ordinal: 1),
        'label': 'API token',
        'reason': 'Authenticate the request',
        'placeholder': 'Paste token',
        'url': 'https://example.test/account',
        'secretStatus': 'pending',
      },
      {
        ...turnItem('proposed_plan', id: 'plan-item', ordinal: 2),
        'planId': 'plan-1',
        'markdown': 'Review the release notes',
        'streaming': false,
      },
      {
        ...turnItem('command_execution', id: 'command-1', ordinal: 3),
        'status': 'running',
        'input': 'echo hello',
      },
      {
        ...turnItem('subagent', id: 'subagent-item', ordinal: 4),
        'subagentId': 'subagent-1',
        'origin': 'app_owned',
        'driver': 'codex',
        'providerInstanceId': 'codex',
        'childThreadId': null,
        'prompt': '',
        'promptOmitted': true,
        'result': null,
      },
    ]);
    final projection = snapshot['projection'] as Map<String, Object?>;
    final thread = projection['thread'] as Map<String, Object?>;
    thread['interactionMode'] = 'plan';
    projection['subagents'] = [
      {
        'id': 'subagent-1',
        'threadId': 'thread-1',
        'parentNodeId': 'node-1',
        'origin': 'app_owned',
        'driver': 'codex',
        'providerInstanceId': 'codex',
        'childThreadId': 'thread-2',
        'title': 'Review subagent',
        'prompt': 'Review the changes',
        'status': 'completed',
        'result': 'Review finished',
      },
    ];
    await server.openExistingThread(tester, snapshot: snapshot);
    final socket = server.socket;

    await _tapTooltip(tester, 'View diff');
    expect(find.byType(T3DiffSheet), findsOneWidget);
    expect(find.text('+new line', findRichText: true), findsOneWidget);
    expect(
        socket.payload(_fullThreadDiff),
        allOf(
          containsPair('threadId', 'thread-1'),
          containsPair('ignoreWhitespace', false),
        ));
    await _tap(tester, 'Ignore whitespace');
    expect(socket.payload(_fullThreadDiff),
        containsPair('ignoreWhitespace', true));
    await tester.binding.handlePopRoute();
    await _finishAnimations(tester);

    await _tap(tester, 'Open page');
    expect(server.openedUris, [Uri.parse('https://example.test/account')]);
    await tester.enterText(_hint('Paste token'), 'fixture-token');
    await _tap(tester, 'Save');
    expect(socket.payload(_answerSecret), {
      'threadId': 'thread-1',
      'turnItemId': 'secret-1',
      'answer': {'type': 'save', 'secret': 'fixture-token'},
    });

    await _tap(tester, 'Implement plan');
    expect(socket.commands.map((command) => command['type']), [
      'thread.interaction-mode.set',
      'message.dispatch',
    ]);
    expect(
        socket.commands.last,
        allOf(
          containsPair('text', 'Implement the plan.'),
          containsPair(
              'sourcePlanRef', {'threadId': 'thread-1', 'planId': 'plan-1'}),
        ));

    await _tap(tester, '1 work event');
    await _tap(tester, 'Command execution');
    expect(socket.payload(_commandOutput),
        {'threadId': 'thread-1', 'itemId': 'command-1'});
    socket.chunk(_commandOutput, [
      {
        'kind': 'replace',
        'text': 'Live command output',
        'running': true,
        'truncated': false
      },
    ]);
    await _finishAnimations(tester);
    expect(
        find.text('Live command output', findRichText: true), findsOneWidget);
    await _tapFinder(
      tester,
      find.descendant(
        of: find.byType(T3TurnItemTile),
        matching: find.text('Review subagent'),
      ),
    );
    expect(socket.payload(_subscribeThread)['threadId'], 'thread-2');
  });

  _testApp('confirms a Markdown remote file and downloads from the project',
      (tester, server) async {
    final workerResult = Completer<SavedDownload>();
    server.downloadResult = workerResult.future;
    final calls = <MethodCall>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(PublicDownloadStorage.channel,
        (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(
        PublicDownloadStorage.channel, null));
    await server.mountWorkspace(tester);
    await _tapTooltip(tester, 'Downloads');
    expect(find.text('Save to: Downloads/RemoteT3'), findsOneWidget);
    await _tap(tester, 'Change');
    await tester.enterText(find.byType(TextFormField), 'RemoteT3/Docs');
    await _tap(tester, 'Save');
    expect(calls.single.method, 'setFolder');
    expect(calls.single.arguments, {'folder': 'RemoteT3/Docs'});
    expect(find.text('Save to: Downloads/RemoteT3/Docs'), findsOneWidget);
    expect(await server._store.readWorkspace(),
        containsPair('downloadFolder', 'RemoteT3/Docs'));
    final restored = T3AppController(store: server._store);
    try {
      await restored.initialize();
      expect(restored.downloadFolder, 'RemoteT3/Docs');
      expect(PublicDownloadStorage.currentLocation, 'Downloads/RemoteT3/Docs');
    } finally {
      restored.dispose();
    }
    await tester.binding.handlePopRoute();
    await _finishAnimations(tester);
    await _tapFinder(tester, find.byType(DropdownButtonFormField<String>));
    await _tap(tester, 'Other project');
    await _tapFinder(tester, _modeTab('Threads'));
    await server.openExistingThread(tester, items: [
      _assistant('report', 1, '[Remote report](reports/latest%20build.zip)'),
    ]);
    await _tapMarkdownLink(tester, 'Remote report');
    await _finishAnimations(tester);
    expect(find.text('Download remote file?'), findsOneWidget);
    expect(
        find.textContaining('Saves to Downloads/RemoteT3/Docs',
            findRichText: true),
        findsOneWidget);
    expect(server.controller.downloadQueue.entries, isEmpty);
    await _tap(tester, 'Cancel');
    expect(server.downloads, isEmpty);

    await _tapMarkdownLink(tester, 'Remote report');
    await _finishAnimations(tester);
    await _tap(tester, 'Download');
    final entry = server.controller.downloadQueue.entries.single;
    expect(server.downloads, [same(entry)]);
    expect(entry.path, '/workspace/project-1/reports/latest build.zip');
    expect(entry.hostId, 'host-1');
    expect(entry.state, DownloadState.transferring);
    await _tapTooltip(tester, 'Back to threads');
    final badge = tester.widget<Badge>(find.descendant(
      of: find.byTooltip('Downloads'),
      matching: find.byType(Badge),
    ));
    expect(badge.isLabelVisible, isTrue);
    expect((badge.label as Text).data, '1');
    workerResult.complete(
        (name: 'latest build.zip', uri: 'content://downloads/report'));
    await _finishAnimations(tester);
    await _tapTooltip(tester, 'Downloads');
    expect(find.text('latest build.zip'), findsOneWidget);
    await _tap(tester, 'Open');
    expect(server.openedDownloads, [same(entry)]);
  });

  _testApp('adds and connects an SSH host after fingerprint approval',
      (tester, server) async {
    server.requiresHostKey = true;
    await server.mount(tester, withHost: false);
    expect(find.text('Connect your first SSH host'), findsOneWidget);
    await _tap(tester, 'Add host');
    await tester.enterText(_field('Name'), 'Build machine');
    await tester.enterText(_field('Host name or IP'), 'builder.invalid');
    await tester.enterText(_field('User'), 'developer');
    final password = _field('Password');
    await tester.ensureVisible(password);
    await tester.enterText(password, 'test-password');
    await _tap(tester, 'Save');

    expect(find.text('developer@builder.invalid:22'), findsOneWidget);
    await tester.tap(find.text('Connect'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('Connecting to Build machine'), findsOneWidget);
    expect(find.text('Opening SSH connection'), findsOneWidget);
    expect(find.text('Trust this SSH host key?'), findsOneWidget);
    expect(
        find.text('ssh-ed25519\nSHA256:example-fingerprint'), findsOneWidget);
    expect(server.hostKeyAccepted, isFalse);
    expect(server.sshCommands, isEmpty);

    await _tap(tester, 'Trust and connect');
    expect(server.hostKeyAccepted, isTrue);
    expect(server.connectedHost?.hostName, 'builder.invalid');
    expect(server.connectedSecret?.password, 'test-password');
    expect(_shellAction('Open T3 Web UI'), findsOneWidget);
  });

  _testApp('offers an explicit remote start after discovery fails',
      (tester, server) async {
    server.remoteRunning = false;
    await server.mount(tester);
    await _tap(tester, 'Connect');
    expect(server.controller.lastError?.canAutoStartServer, isTrue);
    expect(find.textContaining('Connection failed'), findsOneWidget);
    expect(server.starts, 0);
    await _tap(tester, 'Start remote T3 server');
    expect(server.starts, 1);
    expect(server.controller.isConnected, isTrue);
    expect(_shellAction('Open T3 Web UI'), findsOneWidget);
  });

  _testApp('lists projects and provider badges and opens both Web UI paths',
      (tester, server) async {
    await server.mountWorkspace(tester);
    expect(find.text('Connected · Build environment'), findsOneWidget);
    expect(find.byTooltip('T3 0.1.13'), findsOneWidget);
    expect(find.widgetWithText(ListTile, 'App project'), findsOneWidget);
    expect(find.text('Codex thread'), findsOneWidget);
    expect(find.text('Antigravity thread'), findsOneWidget);
    expect(find.byType(T3ProviderBadge), findsNWidgets(2));
    expect(find.text('Codex'), findsOneWidget);
    expect(find.text('Antigravity'), findsOneWidget);
    expect(find.text('Approval'), findsOneWidget);
    expect(find.byIcon(Icons.gpp_maybe_outlined), findsOneWidget);
    expect(find.text('Working'), findsNothing);
    expect(find.byTooltip('1 pending request'), findsOneWidget);
    expect(find.byTooltip('Pinned'), findsOneWidget);
    await _tapFinder(
      tester,
      find.descendant(
        of: find.byType(T3WorkspaceView),
        matching: _iconButton('Open T3 Web UI'),
      ),
    );

    await server.openExistingThread(tester);
    expect(find.byType(T3ThreadView), findsOneWidget);
    expect(find.byTooltip('Open T3 Web UI'), findsOneWidget);
    await _tapThreadMenu(tester, 'Open in T3 Web UI');
    expect(server.openedUris, [
      Uri.parse('http://127.0.0.1:32000/'),
      Uri.parse('http://127.0.0.1:32000/threads/thread-1'),
    ]);

    await tester.binding.handlePopRoute();
    await _finishAnimations(tester);
    expect(find.byType(T3ThreadView), findsNothing);
    expect(find.widgetWithText(ListTile, 'App project'), findsOneWidget);
    await _tapFinder(tester, find.byType(DropdownButtonFormField<String>));
    await _tap(tester, 'Other project');
    expect(find.text('No threads in this project'), findsOneWidget);
    expect(find.text('Codex thread'), findsNothing);

    server.webUiOpens = false;
    await _tapFinder(tester, _shellAction('Open T3 Web UI'));
    expect(find.widgetWithText(SnackBar, 'Could not open T3 Web UI.'),
        findsOneWidget);
  });

  _testApp(
      'selects a new thread with the project model and supports split view',
      (tester, server) async {
    await server.mountWorkspace(tester);
    await _tapTooltip(tester, 'New thread');
    expect(find.byType(NewSessionDialog), findsOneWidget);
    expect(find.text('Agent · Codex'), findsOneWidget);
    expect(find.text('Model · gpt-6.2-sol'), findsOneWidget);
    expect(tester.testTextInput.isVisible, isFalse);
    expect(tester.getCenter(find.text('Agent · Codex')).dy,
        lessThan(tester.getCenter(_field('Title')).dy));
    await tester.enterText(_field('Title'), 'Build a widget');
    await _tap(tester, 'Model · gpt-6.2-sol');
    expect(find.byType(T3ModelPickerSheet), findsOneWidget);
    await _tap(tester, 'Apply');
    await _tap(tester, 'Create');
    final create = server.socket.commands.single;
    expect(create, containsPair('type', 'thread.create'));
    expect(create, containsPair('projectId', 'project-1'));
    expect(create, containsPair('title', 'Build a widget'));
    expect(create['modelSelection'], {..._codex, 'options': []});
    final id = create['threadId'] as String;
    expect(server.socket.payload(_subscribeThread)['threadId'], id);
    server.socket.chunk(
      _subscribeThread,
      [_threadSnapshot(id: id, title: 'Build a widget')],
    );
    await _finishAnimations(tester);

    expect(find.byType(T3ThreadView), findsOneWidget);
    expect(find.text('Build a widget'), findsOneWidget);
    expect(find.byTooltip('Back to threads'), findsOneWidget);
    expect(find.byTooltip('Open T3 Web UI'), findsOneWidget);
    await tester.enterText(_hint('Message T3'), 'Draft across resize');
    tester.view.physicalSize = const Size(800, 800);
    await _finishAnimations(tester);
    expect(find.text('Build a widget'), findsOneWidget);
    expect(find.widgetWithText(ListTile, 'App project'), findsOneWidget);
    expect(find.byTooltip('Open T3 Web UI'), findsNWidgets(2));
    expect(find.byTooltip('Back to threads'), findsNothing);
    expect(tester.widget<TextField>(_hint('Message T3')).controller!.text,
        'Draft across resize');
  });

  _testApp('requires an explicit choice if the project agent is missing',
      (tester, server) async {
    server.config = {
      ..._serverConfig(),
      'providers': [_provider('antigravity', 'Antigravity', 'gemini-pro')],
    };
    await server.mountWorkspace(tester);
    await _tapTooltip(tester, 'New thread');
    await tester.enterText(_field('Title'), 'No silent fallback');
    expect(find.text('Agent · codex'), findsOneWidget);
    await _tap(tester, 'Create');
    expect(server.socket.commands, isEmpty);
    expect(find.byType(NewSessionDialog), findsOneWidget);
    await _tap(tester, 'Agent · codex');
    await _tapFinder(
        tester, find.widgetWithText(DropdownButtonFormField<String>, 'Agent'));
    await _tapFinder(tester, find.text('Antigravity').last);
    await _tap(tester, 'Apply');
    await _tap(tester, 'Create');
    expect(server.socket.commands.single['modelSelection'],
        {..._antigravity, 'options': []});
  });

  _testApp('shows the selected agent and submits provider-specific options',
      (tester, server) async {
    server.config = _serverConfig(withProviderOptions: true);
    await server.mountWorkspace(tester);
    await _tapTooltip(tester, 'New thread');
    await tester.enterText(_field('Title'), 'Provider options');
    await _tap(tester, 'Agent · Codex');
    final agent = find.widgetWithText(DropdownButtonFormField<String>, 'Agent');
    await _tapFinder(tester, agent);
    await _tapFinder(tester, find.text('Antigravity').last);
    expect(find.text('Gemini Pro'), findsOneWidget);
    final option = find.widgetWithText(SwitchListTile, 'Use extended thinking');
    expect(option, findsOneWidget);
    await _tapFinder(tester, option);
    await _tap(tester, 'Apply');
    expect(find.text('Agent · Antigravity'), findsOneWidget);
    expect(find.text('Model · Gemini Pro'), findsOneWidget);
    expect(server.socket.commands, isEmpty);

    await _tap(tester, 'Create');
    final create = server.socket.commands.single;
    final selection = {
      ..._antigravity,
      'options': [
        {'id': 'extendedThinking', 'value': true},
      ],
    };
    expect(create['modelSelection'], selection);
    final threadId = create['threadId'] as String;
    server.socket.chunk(_subscribeThread, [
      _threadSnapshot(
          id: threadId, title: 'Provider options', model: selection),
    ]);
    await _finishAnimations(tester);
    await tester.enterText(_hint('Message T3'), 'Message for Antigravity');
    await _tapTooltip(tester, 'Send message');
    final send = server.socket.commands.last;
    expect(send['type'], 'message.dispatch');
    expect(send['threadId'], threadId);
    expect(send['modelSelection'], selection);
    expect(send['dispatchMode'], {'type': 'start_immediately'});
  });

  _testApp('retries a thread from its error view and keeps the connection',
      (tester, server) async {
    await server.mountWorkspace(tester);
    await server.openExistingThread(tester,
        snapshot: {..._threadSnapshot(), 'projection': null});
    expect(find.text('Could not load this thread'), findsOneWidget);
    expect(find.text('Loading thread…'), findsNothing);
    expect(server.controller.isConnected, isTrue);

    await _tap(tester, 'Retry');
    expect(find.text('Loading thread…'), findsOneWidget);
    server.socket.chunk(_subscribeThread, [
      _threadSnapshot(items: [_assistant('existing', 1, 'Existing reply')]),
      {'kind': 'synchronized'},
    ]);
    await _finishAnimations(tester);
    expect(find.text('Existing reply', findRichText: true), findsOneWidget);
    expect(find.text('Could not load this thread'), findsNothing);
    expect(server.controller.isConnected, isTrue);
  });

  _testApp('renders a streaming turn with math and loads earlier turns',
      (tester, server) async {
    final streaming = find.byWidgetPredicate(
      (widget) =>
          widget is LinearProgressIndicator &&
          widget.semanticsLabel == 'Streaming',
    );
    await server.mountWorkspace(tester);
    await server.openExistingThread(tester, hasHistory: true);
    expect(find.text('Load earlier turns'), findsOneWidget);
    server.socket.chunk(_subscribeThread, [
      _turnUpdate(
        _assistant('latest', 2, r'Energy is $E=mc^2$.', streaming: true),
        sequence: 12,
      ),
    ]);
    await tester.pump();
    await tester.pump();
    expect(find.byType(T3TurnItemTile), findsOneWidget);
    expect(find.byType(Math), findsOneWidget);
    expect(streaming, findsOneWidget);

    await tester.tap(find.text('Load earlier turns'));
    await tester.pump();
    expect(server.historyRequests, [('thread-1', 'earlier/1')]);
    expect(
      tester
          .widget<TextButton>(
            _button<TextButton>('Load earlier turns'),
          )
          .onPressed,
      isNull,
    );

    server.history.complete({
      'snapshotSequence': 12,
      'items': [_visible(_assistant('earlier', 1, 'An earlier reply'))],
      'nextCursor': null,
      'hasMoreHistory': false,
    });
    server.socket.chunk(_subscribeThread, [
      _turnUpdate(_assistant('latest', 2, r'Energy is $E=mc^2$.'),
          sequence: 13),
    ]);
    await _finishAnimations(tester);
    final earlier = find.byKey(const ValueKey('earlier'));
    final latest = find.byKey(const ValueKey('latest'));
    expect(find.byType(T3TurnItemTile), findsNWidgets(2));
    expect(
        tester.getTopLeft(earlier).dy, lessThan(tester.getTopLeft(latest).dy));
    expect(find.text('Load earlier turns'), findsNothing);
    expect(streaming, findsNothing);
  });

  _testApp('groups work with bounded details that update from the stream',
      (tester, server) async {
    final command = {
      ...turnItem('command_execution', id: 'command-1', ordinal: 2),
      'input': 'flutter test',
      'output': 'Starting tests',
      'status': 'running',
    };
    await server.mountWorkspace(tester);
    await server.openExistingThread(tester, items: [
      _reasoning('reason-1', 1),
      command,
    ]);

    final viewport = find.byKey(const Key('activity-viewport'));
    expect(find.text('Command execution'), findsNothing);
    expect(viewport, findsNothing);
    await _tap(tester, '2 work events');
    await _tap(tester, 'Command execution');
    expect(find.text('Starting tests'), findsOneWidget);

    final longOutput = List.generate(100, (index) => 'Line $index').join('\n');
    server.socket.chunk(_subscribeThread, [
      _turnUpdate({
        ...command,
        'output': longOutput,
        'exitCode': 0,
        'status': 'completed',
      }, sequence: 12),
      _turnUpdate(_reasoning('reason-2', 3), sequence: 13),
      _turnUpdate(_assistant('reply', 4, 'Tests completed'), sequence: 14),
    ]);
    await _finishAnimations(tester);
    final header = find.text('3 work events');
    expect(header, findsOneWidget);
    expect(find.text('Exit code 0'), findsOneWidget);
    expect(find.text(longOutput), findsOneWidget);
    expect(tester.getSize(viewport).height, lessThanOrEqualTo(320));
    expect(find.byTooltip('Copy message').hitTestable(), findsOneWidget);

    final headerPosition = tester.getTopLeft(header);
    final scrollbar = tester.widget<Scrollbar>(find.descendant(
      of: viewport,
      matching: find.byType(Scrollbar),
    ));
    await tester.drag(viewport, const Offset(0, -180));
    await _finishAnimations(tester);
    expect(scrollbar.controller!.offset, greaterThan(0));
    expect(tester.getTopLeft(header), headerPosition);
    scrollbar.controller!
        .jumpTo(scrollbar.controller!.position.maxScrollExtent);
    await _finishAnimations(tester);
    expect(
        find.byKey(const ValueKey('reason-2')).hitTestable(), findsOneWidget);
  });

  _testApp('collapses tool calls, notes and failed tool calls into one group',
      (tester, server) async {
    await server.mountWorkspace(tester);
    await server.openExistingThread(tester, items: [
      {
        ...turnItem('dynamic_tool', id: 'tool-1', ordinal: 1),
        'toolName': 'ssh-bridge.remote_run',
        'input': {'command': 'ls'},
        'output': {'content': 'ok'},
      },
      {
        ...turnItem('dynamic_tool', id: 'tool-2', ordinal: 2),
        'toolName': 'ssh-bridge.remote_read',
        'status': 'failed',
      },
      {
        ...turnItem('checkpoint', id: 'checkpoint-1', ordinal: 3),
        'files': <Object?>[],
      },
      {
        ...turnItem('notification', id: 'note-1', ordinal: 4),
        'summary': 'Command finished',
      },
      _assistant('reply', 5, 'Done'),
    ]);

    expect(find.byType(TimelineActivityPanel), findsOneWidget);
    expect(find.text('4 work events'), findsOneWidget);
    expect(find.text('Unsupported turn item'), findsNothing);
    expect(find.byType(T3TurnItemTile), findsOneWidget);
    await _tap(tester, '4 work events');
    expect(find.text('ssh-bridge.remote_read'), findsOneWidget);
  });

  _testApp('sent Markdown and rendered HTML split adjacent work panels',
      (tester, server) async {
    await server.mountWorkspace(tester);
    const message = '**Checks passed**';
    await server.openExistingThread(tester, items: [
      _reasoning('reason', 1),
      {
        ...turnItem('dynamic_tool', id: 'sent', ordinal: 2),
        'toolName': 'mcp__t3-code__send_to_user',
        'output': {
          'content': [
            {
              'type': 'text',
              'text': jsonEncode({'sentMessage': message})
            },
          ],
        },
      },
      {
        ...turnItem('command_execution', id: 'command', ordinal: 3),
        'input': 'flutter test',
      },
      {
        ...turnItem('dynamic_tool', id: 'html', ordinal: 4),
        'toolName': 'html_render',
        'output': {
          'htmlRender': {
            'attachmentId': 'html-1',
            'title': 'Test report',
            'height': 250
          },
        },
      },
      {
        ...turnItem('file_change', id: 'file', ordinal: 5),
        'fileName': 'test.dart',
      },
    ]);

    final panels = find.byType(TimelineActivityPanel);
    expect(panels, findsNWidgets(3));
    expect(find.text('1 work event'), findsNWidgets(3));
    final bubble = find.byType(TimelineMessageBubble);
    expect(tester.widget<TimelineMessageBubble>(bubble).copyableText, message);
    final markdown =
        find.descendant(of: bubble, matching: find.byType(MarkdownBody));
    expect(
        find
            .descendant(
                of: markdown,
                matching: find.text('Checks passed', findRichText: true))
            .hitTestable(),
        findsOneWidget);
    expect(find.text('Rendered HTML preview').hitTestable(), findsOneWidget);
    expect(find.text('Open in T3 Web UI'), findsOneWidget);
    final report = find.text('Test report');
    expect(find.ancestor(of: bubble, matching: panels), findsNothing);
    expect(find.ancestor(of: report, matching: panels), findsNothing);
    final rows = [
      find.byKey(const ValueKey(('activity', 'reason'))),
      bubble,
      find.byKey(const ValueKey(('activity', 'command'))),
      report,
      find.byKey(const ValueKey(('activity', 'file'))),
    ];
    for (var i = 1; i < rows.length; i++) {
      expect(tester.getBottomLeft(rows[i - 1]).dy,
          lessThanOrEqualTo(tester.getTopLeft(rows[i]).dy));
    }
  });

  _testApp(
      'queue and recorded answer stay visible once while cancelled rows disappear',
      (tester, server) async {
    await server.mountWorkspace(tester);
    final snapshot = _threadSnapshot(queuedRun: true, items: [
      {
        ..._assistant('blank', 1, ''),
        'status': 'cancelled',
      },
      {
        ...turnItem('run_interrupt_request', id: 'interrupt', ordinal: 3),
        'status': 'cancelled',
        'message': 'Stale interruption',
      },
      {
        ...turnItem('user_input_request', id: 'question', ordinal: 4),
        'requestId': 'ask-1',
        'responseMode': 'message',
        'questions': [
          {
            'id': 'target',
            'header': 'Target',
            'question': 'Which device?',
            'options': []
          },
        ],
        'questionAnswer': {
          'requestId': 'ask-1',
          'answers': {
            'target': ['Tablet']
          },
        },
      },
      {
        ...turnItem('user_message', id: 'echo', ordinal: 5),
        'messageId': 'async-answer:ask-1',
        'inputIntent': 'turn_start',
        'text': 'Synthetic answer',
        'attachments': [],
      },
    ]);
    final projection = snapshot['projection'] as Map<String, Object?>;
    final items = projection['turnItems'] as List<Map<String, Object?>>;
    items.last['status'] = 'pending';
    projection['visibleTurnItems'] = items.map(_visible).toList();
    await server.openExistingThread(tester, snapshot: snapshot);

    expect(
        find.descendant(
            of: find.byType(T3QueuePanel),
            matching: find.text('Queued prompt')),
        findsOneWidget);
    expect(
        find.descendant(
            of: find.byType(T3UserInputCard), matching: find.text('Tablet')),
        findsOneWidget);
    expect(find.byType(TimelineMessageBubble), findsNothing);
    expect(find.text('Run interruption'), findsNothing);
    expect(find.byType(T3TurnItemTile), findsOneWidget);
  });

  test('timeline retains meaningful cancellations, checkpoints and other runs',
      () {
    final answer = {
      ...turnItem('user_message'),
      'messageId': 'async-answer:q',
      'inputIntent': 'queued_turn',
      'text': 'Keep me',
      'attachments': [],
    };
    final cancelled = {..._assistant('reply', 1, ''), 'status': 'cancelled'};
    final retained = [
      {...answer, 'runId': 'different'},
      {...answer, 'runId': null, 'messageId': 'normal'},
      {...cancelled, 'text': 'Partial'},
      {...cancelled, 'textOmitted': true},
      {
        ...cancelled,
        'attachments': [
          {'id': 'image', 'type': 'image'}
        ]
      },
      turnItem('checkpoint'),
      {...turnItem('run_interrupt_result'), 'message': 'Stopped'},
      {
        ...turnItem('user_input_request'),
        'requestId': 'request',
        'questions': [],
        'questionAnswer': {'requestId': 'q', 'answers': <String, Object?>{}},
      },
    ].map(T3TurnItem.fromJson).toList();
    expect(
        T3ThreadView.filterTimelineItems([
          T3TurnItem.fromJson(answer),
          T3TurnItem.fromJson({
            ...turnItem('run_interrupt_result'),
            'message': '',
            'status': 'cancelled'
          }),
          ...retained,
        ]),
        retained);
  });

  _testApp('todo lists split work groups and show their steps immediately',
      (tester, server) async {
    await server.mountWorkspace(tester);
    await server.openExistingThread(tester, items: [
      _reasoning('reason-1', 1),
      {
        ...turnItem('command_execution', id: 'command-1', ordinal: 2),
        'input': 'flutter test',
      },
      {
        ...turnItem('todo_list', id: 'todo-1', ordinal: 3),
        'planId': 'plan-1',
        'steps': [
          {'id': 'step-1', 'text': 'Run tests', 'status': 'completed'},
          {'id': 'step-2', 'text': 'Review output', 'status': 'running'},
        ],
      },
      {
        ...turnItem('dynamic_tool', id: 'tool-1', ordinal: 4),
        'toolName': 'Read fixture',
      },
      {
        ...turnItem('file_change', id: 'file-1', ordinal: 5),
        'fileName': 'widget.dart',
      },
      _assistant('reply', 6, 'Done'),
    ]);

    final panels = find.byType(TimelineActivityPanel);
    expect(panels, findsNWidgets(2));
    expect(find.text('2 work events').hitTestable(), findsNWidgets(2));
    expect(find.byKey(const Key('activity-viewport')), findsNothing);

    final before = find.byKey(const ValueKey(('activity', 'reason-1')));
    final after = find.byKey(const ValueKey(('activity', 'tool-1')));
    final todo = find.byKey(const ValueKey(('thread-1', 'todo-1')));
    expect(tester.widget<TimelineActivityPanel>(before).labels,
        ['Reasoning', 'Command execution']);
    expect(tester.widget<TimelineActivityPanel>(after).labels,
        ['Read fixture', 'File change']);
    expect(find.ancestor(of: todo, matching: panels), findsNothing);
    expect(tester.getBottomLeft(before).dy,
        lessThanOrEqualTo(tester.getTopLeft(todo).dy));
    expect(tester.getBottomLeft(todo).dy,
        lessThanOrEqualTo(tester.getTopLeft(after).dy));
    for (final text in ['Todo list', '1/2', 'Run tests', 'Review output']) {
      expect(
        find.descendant(of: todo, matching: find.text(text)).hitTestable(),
        findsOneWidget,
      );
    }
  });

  _testApp('errors, interruptions and failed tools stay outside work groups',
      (tester, server) async {
    await server.mountWorkspace(tester);
    await server.openExistingThread(tester, items: [
      _reasoning('before-error', 1),
      {
        ...turnItem('error', id: 'error-1', ordinal: 2),
        'failure': {
          'class': 'provider_error',
          'message': 'Provider disconnected',
          'code': null,
          'retryable': true,
        },
      },
      _reasoning('after-error', 3),
      {
        ...turnItem('run_interrupt_result', id: 'interrupt-1', ordinal: 4),
        'message': 'Turn interrupted',
      },
      {
        ...turnItem('command_execution', id: 'failed-command', ordinal: 5),
        'input': 'flutter test',
        'exitCode': 1,
        'status': 'failed',
      },
    ]);

    expect(find.byType(TimelineActivityPanel), findsNWidgets(2));
    expect(find.byKey(const Key('activity-viewport')), findsNothing);
    expect(find.text('Provider disconnected').hitTestable(), findsOneWidget);
    expect(find.text('Turn interrupted').hitTestable(), findsOneWidget);
    expect(find.text('failed').hitTestable(), findsOneWidget);
  });

  _testApp('sends with the T3 0.1.13 contract and renders the live message',
      (tester, server) async {
    // Captured from T3 0.1.13 with the provider offline. IDs are normalized.
    final fixture = jsonDecode(
      File('test/t3/fixtures/message_dispatch_v0_1_13.json').readAsStringSync(),
    ) as Map<String, Object?>;
    final request = fixture['request'] as Map<String, Object?>;
    final text = request['text'] as String;
    await server.mountWorkspace(tester);
    await server.openExistingThread(tester,
        snapshot: fixture['initialSnapshot'] as Map<String, Object?>);
    final socket = server.socket..holdDispatch = true;
    final composer = _hint('Message T3');
    final send = _iconButton('Send message');
    final message = find.text(text, findRichText: true);
    String draft() => tester.widget<TextField>(composer).controller!.text;

    expect(tester.widget<IconButton>(send).onPressed, isNull);
    await tester.enterText(composer, text);
    await _tapTooltip(tester, 'Send message');
    expect(socket.commands.single['text'], text);
    expect(draft(), text);
    expect(tester.widget<IconButton>(send).onPressed, isNull);

    socket.dispatchExit(fixture['rejectedExit'] as Map<String, Object?>);
    await _finishAnimations(tester);
    expect(draft(), text);
    expect(socket.commands, hasLength(1));
    expect(
      find.descendant(
        of: find.byType(SnackBar),
        matching: find.textContaining('at ["dispatchMode"]'),
      ),
      findsOneWidget,
    );
    expect(server.controller.isConnected, isTrue);

    ScaffoldMessenger.of(tester.element(composer)).hideCurrentSnackBar();
    await _finishAnimations(tester);
    await _tapTooltip(tester, 'Send message');
    expect(socket.commands, hasLength(2));
    expect(socket.commands.last, request);
    socket.dispatchExit(fixture['acceptedExit'] as Map<String, Object?>);
    await _finishAnimations(tester);
    expect(draft(), isEmpty);
    expect(message, findsNothing);

    socket.chunk(_subscribeThread,
        (fixture['liveEvents'] as List).cast<Map<String, Object?>>());
    await _finishAnimations(tester);
    expect(message.hitTestable(), findsOneWidget);
    expect(find.textContaining('Failed to open codex provider session'),
        findsOneWidget);
    expect(server.controller.isConnected, isTrue);
  });

  _testApp('interrupts the active run and force-stops the thread',
      (tester, server) async {
    await server.mountWorkspace(tester);
    await server.openExistingThread(tester, activeRun: true);
    await _tapTooltip(tester, 'Interrupt turn');
    expect(
        server.socket.commands.single, containsPair('type', 'run.interrupt'));
    expect(server.socket.commands.single, containsPair('runId', 'run-1'));
    await _tapThreadMenu(tester, 'Force stop');
    expect(server.socket.payload(_forceStopThread), {'threadId': 'thread-1'});
  });

  _testApp('dispatches the response to a matching inline approval',
      (tester, server) async {
    await server.mountWorkspace(tester);
    await server.openExistingThread(
      tester,
      items: [
        _reasoning('before-approval', 0),
        {
          ...turnItem('approval_request', id: 'approval-item', ordinal: 1),
          'requestId': 'approval-1',
          'requestKind': 'command',
          'prompt': 'Run the widget checks?',
          'status': 'waiting',
        },
        _reasoning('after-approval', 2),
      ],
      requests: [
        _runtimeRequest('other-request', status: 'resolved'),
        _runtimeRequest('approval-1'),
      ],
    );

    expect(find.byType(TimelineActivityPanel), findsNWidgets(2));
    expect(find.text('Run the widget checks?'), findsOneWidget);
    await tester.enterText(_field('Feedback (optional)'), 'Run the tests');
    await _tap(tester, 'Accept');
    final response = server.socket.commands.single;
    expect(response, containsPair('type', 'runtime-request.respond'));
    expect(response, containsPair('requestId', 'approval-1'));
    expect(response, containsPair('decision', 'accept'));
    expect(response, containsPair('feedback', 'Run the tests'));
  });

  _testApp('submits and dismisses inline user input', (tester, server) async {
    await server.mountWorkspace(tester);
    await server.openExistingThread(
      tester,
      items: [
        _reasoning('before-input', 0),
        {
          ...turnItem('user_input_request', id: 'input-item', ordinal: 1),
          'requestId': 'input-1',
          'questions': [
            {
              'id': 'scope',
              'header': 'Scope',
              'question': 'Which checks should run?',
              'options': [],
            },
          ],
          'status': 'waiting',
        },
        _reasoning('after-input', 2),
      ],
      requests: [
        {
          ..._runtimeRequest('input-1', kind: 'user_input'),
          'responseCapability': {'type': 'message'},
        },
      ],
    );
    expect(find.byType(TimelineActivityPanel), findsNWidgets(2));
    await tester.enterText(_field('Answer'), 'Unit tests');
    await _tap(tester, 'Submit');
    expect(server.socket.commands.single, containsPair('requestId', 'input-1'));
    expect(server.socket.commands.single['answers'], {
      'scope': ['Unit tests'],
    });
    await _tap(tester, 'Dismiss');
    expect(
      server.socket.commands.last,
      containsPair('type', 'thread.user-input.dismiss'),
    );
    expect(server.socket.commands.last, containsPair('requestId', 'input-1'));
  });

  _testApp('dispatches the model and mode changes made in the picker',
      (tester, server) async {
    await server.mountWorkspace(tester);
    await server.openExistingThread(tester);
    await _tapThreadMenu(tester, 'Model & mode');
    await _tap(tester, 'Apply');
    expect(server.socket.commands, isEmpty);
    await _tap(tester, 'gpt-6.2-sol · approval-required · default');
    await tester.tap(find.byType(DropdownButtonFormField<String>).first);
    await _finishAnimations(tester);
    await _tap(tester, 'Antigravity');
    await tester.tap(find.byType(DropdownButtonFormField<T3RuntimeMode>));
    await _finishAnimations(tester);
    await _tap(tester, 'Auto-accept edits');
    await _tap(tester, 'Plan mode');
    await _tap(tester, 'Apply');
    final commands = server.socket.commands;
    expect(commands.map((command) => command['type']), [
      'thread.model-selection.set',
      'thread.runtime-mode.set',
      'thread.interaction-mode.set',
    ]);
    expect(commands[0]['modelSelection'], {..._antigravity, 'options': []});
    expect(commands[1], containsPair('runtimeMode', 'auto-accept-edits'));
    expect(commands[2], containsPair('interactionMode', 'plan'));
  });

  _testApp('uses the acknowledged composer agent before the stream refreshes',
      (tester, server) async {
    tester.view.physicalSize = const Size(320, 640);
    server.config = {
      ..._serverConfig(),
      'providers': [
        _provider('codex', 'Codex', 'gpt-6.2-sol'),
        {
          ..._provider('codex_work', 'Codex', 'work-model',
              modelName: 'Work model',
              optionDescriptors: [
                {
                  'id': 'fast',
                  'label': 'Fast reply',
                  'type': 'boolean',
                  'currentValue': false,
                },
              ]),
          'driver': 'codex',
        },
      ],
    };
    await server.mountWorkspace(tester);
    await server.openExistingThread(tester);
    final settings = find.byKey(const Key('t3-composer-settings'));
    final composer = _hint('Message T3');
    expect(find.descendant(of: settings, matching: find.text('Codex (codex)')),
        findsOneWidget);
    expect(tester.getBottomLeft(settings).dy,
        lessThan(tester.getTopLeft(composer).dy));
    await tester.enterText(composer, 'Keep this draft');

    Future<void> chooseWorkAgent() async {
      await _tapFinder(tester, settings);
      await _tapFinder(
          tester, find.byType(DropdownButtonFormField<String>).first);
      await _tap(tester, 'Codex (codex_work)');
      await _tap(tester, 'Fast reply');
    }

    await chooseWorkAgent();
    await _tap(tester, 'Cancel');
    expect(server.socket.commands, isEmpty);
    expect(
        tester.widget<TextField>(composer).controller!.text, 'Keep this draft');

    await chooseWorkAgent();
    server.socket.nextDispatchError = 'Agent switch rejected';
    await _tap(tester, 'Apply');
    expect(find.textContaining('Agent switch rejected'), findsOneWidget);
    expect(find.descendant(of: settings, matching: find.text('Codex (codex)')),
        findsOneWidget);
    expect(
        tester.widget<TextField>(composer).controller!.text, 'Keep this draft');

    ScaffoldMessenger.of(tester.element(settings)).hideCurrentSnackBar();
    await _finishAnimations(tester);
    await chooseWorkAgent();
    await _tap(tester, 'Apply');
    expect(
      find.descendant(of: settings, matching: find.text('Codex (codex_work)')),
      findsOneWidget,
    );
    expect(
        find.text('Work model · approval-required · default'), findsOneWidget);
    expect(
        server.controller.activeThreadState.projection?.thread.modelSelection
            .instanceId,
        'codex');
    await _tapTooltip(tester, 'Send message');

    final commands = server.socket.commands;
    expect(commands.map((command) => command['type']), [
      'thread.model-selection.set',
      'thread.model-selection.set',
      'message.dispatch',
    ]);
    expect(commands[1]['modelSelection'], {
      'instanceId': 'codex_work',
      'model': 'work-model',
      'options': [
        {'id': 'fast', 'value': true},
      ],
    });
    expect(commands.last['modelSelection'], commands[1]['modelSelection']);
    expect(commands.last['text'], 'Keep this draft');
    Future<void> publishSelection(int sequence, Object? selection) async {
      server.socket.chunk(_subscribeThread, [
        {
          'kind': 'event',
          'sequence': sequence,
          'event': {
            'id': 'event-$sequence',
            'threadId': 'thread-1',
            'type': 'thread.model-selection-updated',
            'occurredAt': timestamp,
            'payload': {
              ...appThread('thread-1', title: 'Codex thread'),
              'modelSelection': selection,
            },
          },
        },
      ]);
      await _finishAnimations(tester);
    }

    await publishSelection(13, commands[1]['modelSelection']);
    expect(
        find.text('Work model · approval-required · default'), findsOneWidget);
    await publishSelection(14, _codex);
    expect(find.descendant(of: settings, matching: find.text('Codex (codex)')),
        findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  _testApp('renames, pins, unpins, and archives threads from their menus',
      (tester, server) async {
    await server.mountWorkspace(tester);
    await _tapThreadMenu(tester, 'Rename');
    await tester.enterText(_field('Title'), 'Renamed thread');
    await _tap(tester, 'Save');
    await _tapThreadMenu(tester, 'Pin');
    await tester.tap(find.byTooltip('Thread actions').first);
    await _finishAnimations(tester);
    await _tap(tester, 'Unpin');
    await _tapThreadMenu(tester, 'Archive');
    final commands = server.socket.commands;
    expect(commands.map((command) => command['type']), [
      'thread.metadata.update',
      'thread.pin',
      'thread.unpin',
      'thread.archive',
    ]);
    expect(commands.first, containsPair('title', 'Renamed thread'));
    expect(commands[2], containsPair('threadId', 'thread-1'));
    expect(commands.last, containsPair('threadId', 'thread-2'));
  });

  _testApp(
      'retries stale projects and threads without leaving the active thread',
      (tester, server) async {
    await server.mountWorkspace(tester);
    await server.openExistingThread(tester);
    await tester.enterText(_hint('Message T3'), 'Unsent draft');
    final socket = server.socket;
    final originalThread = socket.requestId(_subscribeThread);
    final stale = find.text('Project and thread lists are out of date');

    socket.overflowShell();
    await tester.pump();
    expect(socket.payload(_subscribeShell)['afterSequence'], 8);
    expect(stale, findsNothing);

    socket.overflowShell();
    await _finishAnimations(tester);
    expect(stale, findsOneWidget);
    expect(find.byType(T3ThreadView), findsOneWidget);
    expect(tester.widget<IconButton>(_iconButton('Send message')).onPressed,
        isNotNull);

    await _tap(tester, 'Retry');
    expect(stale, findsOneWidget);
    expect(
        tester.widget<TextButton>(_button<TextButton>('Retrying…')).onPressed,
        isNull);
    expect(socket.payload(_subscribeShell), isNot(contains('afterSequence')));
    socket.chunk(_subscribeShell, [
      {
        'kind': 'snapshot',
        'snapshot': {
          'schemaVersion': 2,
          'snapshotSequence': 10,
          'projects': [_project('project-1', 'Fresh project', model: _codex)],
          'threads': [_shellThread('new-thread', 'Fresh thread', _codex)],
          'archivedThreads': [],
        },
      },
      {'kind': 'synchronized'},
    ]);
    await _finishAnimations(tester);

    expect(stale, findsNothing);
    expect(server.controller.isConnected, isTrue);
    expect(socket.requestId(_subscribeThread), originalThread);
    expect(tester.widget<TextField>(_hint('Message T3')).controller!.text,
        'Unsent draft');
    await _tapTooltip(tester, 'Back to threads');
    expect(find.widgetWithText(WorkspaceSectionHeader, 'Fresh project'),
        findsOneWidget);
    expect(find.text('Fresh thread'), findsOneWidget);
    expect(find.text('Codex thread'), findsNothing);
  });

  _testApp('can retry loading the initial project and thread lists',
      (tester, server) async {
    await server.mount(tester);
    await _tap(tester, 'Connect');
    expect(find.text('Loading projects…'), findsOneWidget);
    server.socket.overflowShell();
    await _finishAnimations(tester);

    expect(find.text('Could not load projects and threads'), findsOneWidget);
    expect(find.text('Loading projects…'), findsNothing);
    expect(server.controller.isConnected, isTrue);
    await _tap(tester, 'Retry');
    expect(server.socket.payload(_subscribeShell),
        isNot(contains('afterSequence')));
    server.socket.chunk(_subscribeShell, [_shellSnapshot]);
    await _finishAnimations(tester);

    expect(find.text('Could not load projects and threads'), findsNothing);
    expect(find.text('Codex thread'), findsOneWidget);
  });

  _testApp('keeps the active thread and composer available while reconnecting',
      (tester, server) async {
    await server.mountWorkspace(tester);
    await server.openExistingThread(tester);
    await tester.enterText(_hint('Message T3'), 'Unsent draft');
    unawaited(server.socket.drop());
    await tester.pump();
    expect(find.text('Reconnecting to T3…'), findsOneWidget);
    expect(find.byType(T3ThreadView), findsOneWidget);
    expect(tester.widget<TextField>(_hint('Message T3')).controller!.text,
        'Unsent draft');
    expect(
      tester.widget<IconButton>(_iconButton('Send message')).onPressed,
      isNull,
    );

    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('Reconnecting to T3…'), findsNothing);
    expect(find.byType(T3ThreadView), findsOneWidget);
    expect(server.socket.payload(_subscribeThread)['afterSequence'], 11);
    expect(tester.widget<TextField>(_hint('Message T3')).controller!.text,
        'Unsent draft');
  });
}

Finder _field(String label) => find.byWidgetPredicate(
      (widget) => widget is TextField && widget.decoration?.labelText == label,
      description: 'field labeled "$label"',
    );

Finder _button<T extends ButtonStyleButton>(String label) => find.ancestor(
      of: find.text(label),
      matching: find.byWidgetPredicate((widget) => widget is T),
    );

Finder _hint(String hint) => find.byWidgetPredicate(
      (widget) => widget is TextField && widget.decoration?.hintText == hint,
      description: 'field with hint "$hint"',
    );

Finder _shellAction(String tooltip) => find.descendant(
      of: find.byType(AppBar),
      matching: _iconButton(tooltip),
    );

Finder _iconButton(String tooltip) => find.byWidgetPredicate(
      (widget) => widget is IconButton && widget.tooltip == tooltip,
      description: 'icon button labeled "$tooltip"',
    );

Finder _modeTab(String label) => find.descendant(
      of: find.byWidgetPredicate((widget) => widget is SegmentedButton),
      matching: find.text(label),
    );

Future<void> _tap(WidgetTester tester, String label) =>
    _tapFinder(tester, find.text(label).last);

Future<void> _tapTooltip(WidgetTester tester, String tooltip) =>
    _tapFinder(tester, find.byTooltip(tooltip));

Future<void> _tapFinder(WidgetTester tester, Finder target) async {
  await tester.pump();
  await tester.ensureVisible(target);
  await tester.tap(target);
  await _finishAnimations(tester);
}

// Route animations finish while active thread indicators keep animating.
Future<void> _finishAnimations(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump();
}

Future<void> _tapMarkdownLink(WidgetTester tester, String label) {
  final paragraphs = find.descendant(
    of: find.byType(MarkdownBody),
    matching: find.byType(RichText),
  );
  final links = <(RenderParagraph, TextSelection)>[];
  for (final element in paragraphs.evaluate()) {
    final paragraph = element.renderObject! as RenderParagraph;
    var offset = 0;
    paragraph.text.visitChildren((span) {
      final length = span is TextSpan ? span.text!.length : 1;
      if (span is TextSpan && span.text == label && span.recognizer != null) {
        links.add((
          paragraph,
          TextSelection(baseOffset: offset, extentOffset: offset + length),
        ));
      }
      offset += length;
      return true;
    });
  }
  expect(links, hasLength(1),
      reason: 'Expected one Markdown link for "$label"');
  final (paragraph, selection) = links.single;
  final box = paragraph.getBoxesForSelection(selection).first;
  return tester.tapAt(paragraph.localToGlobal(box.toRect().center));
}

Future<void> _chooseAttachment(WidgetTester tester, String option) async {
  await _tapTooltip(tester, 'Attach');
  await tester.tap(find.text(option));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump();
}

List<T3DraftAttachment> _attachments(WidgetTester tester) => tester
    .widget<T3AttachmentStrip>(find.byType(T3AttachmentStrip))
    .attachments;

const _draftFile = LocalAttachment(
  name: 'report.txt',
  path: '/picked/report.txt',
  size: 4,
  isImage: false,
  mimeType: 'text/plain',
);

Future<void> _tapThreadMenu(WidgetTester tester, String action) async {
  await tester.tap(find.byTooltip('Thread actions').last);
  await _finishAnimations(tester);
  await _tap(tester, action);
}

void _testApp(
  String name,
  Future<void> Function(WidgetTester, _Server) test,
) {
  testWidgets(name, (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 800);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final server = _Server();
    final originalDownloadFolder = PublicDownloadStorage.folder;
    try {
      await test(tester, server);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      final disconnect = server.controller.disconnect();
      await tester.pump(const Duration(seconds: 3));
      await disconnect;
      server.controller.dispose();
      PublicDownloadStorage.configureFolder(originalDownloadFolder);
      await tester.pump();
    }
  });
}

final class _Server {
  final _store = MemoryProfileStore();
  final _now = DateTime.parse(timestamp);
  final _httpBase = Uri.parse('http://127.0.0.1:32000');
  final openedUris = <Uri>[];
  final sshCommands = <String>[];
  final historyRequests = <(String, String?)>[];
  final history = Completer<Map<String, Object?>>();
  Future<LocalAttachment?> Function({required bool image})? picker;
  Future<void>? uploadGate;
  final readPaths = <String>[];
  final uploadedBytes = <List<int>>[];
  final downloads = <DownloadEntry>[];
  final openedDownloads = <DownloadEntry>[];
  Future<SavedDownload>? downloadResult;
  late _Socket socket;
  Map<String, Object?> config = _serverConfig();
  HostProfile? connectedHost;
  HostSecret? connectedSecret;
  bool webUiOpens = true;
  bool requiresHostKey = false;
  bool hostKeyAccepted = false;
  bool remoteRunning = true;
  int starts = 0;
  int _ids = 0;

  late final controller = T3AppController(
    store: _store,
    keepAlive: _KeepAlive(),
    sshConnect: (profile, secret, {required prompt, setup}) async {
      connectedHost = profile;
      connectedSecret = secret;
      if (requiresHostKey && !hostKeyAccepted) {
        hostKeyAccepted = await prompt(const HostKeyChallenge(
          label: 'builder.invalid',
          algorithm: 'ssh-ed25519',
          fingerprint: 'SHA256:example-fingerprint',
        ));
        if (!hostKeyAccepted) throw StateError('Host key rejected');
      }
      return SshConnection(client: _Ssh(this));
    },
    tunnelOpener: ({required openForward, required remotePort}) async => (
      httpBaseUrl: _httpBase,
      wsBaseUrl: _httpBase.replace(scheme: 'ws'),
      close: () async {},
    ),
    httpRequests: (
      descriptor: (_) async => const T3EnvironmentDescriptor(
            environmentId: 'env-1',
            label: 'Build environment',
            serverVersion: '0.1.13',
            orchestrationProtocolVersion: 2,
            os: 'linux',
            arch: 'arm64',
          ),
      exchange: (_, {required credential}) async => T3AccessToken(
            accessToken: 'session-token',
            tokenType: 'Bearer',
            expiresInSeconds: 1800,
            scope: 'orchestration:write',
            issuedAt: _now,
          ),
      ticket: (_, {required accessToken}) async =>
          T3WebSocketTicket(ticket: 'ws-ticket', expiresAt: _now),
      history: (_, {required accessToken, required threadId, cursor}) {
        historyRequests.add((threadId, cursor));
        return history.future;
      },
    ),
    webSocketOpener: (_) => socket = _Socket(config),
    uploadAttachmentFn: ({
      required httpBaseUrl,
      required accessToken,
      required name,
      required mimeType,
      required bytes,
      required isImage,
      required createUploadUrl,
      deleteAttachment,
    }) async {
      uploadedBytes.add(bytes);
      await uploadGate;
      final type = isImage ? 'image' : 'file';
      final slot = await createUploadUrl({
        'type': type,
        'name': name,
        'mimeType': mimeType,
        'sizeBytes': bytes.length,
      });
      return T3UploadedAttachment(
        id: slot['attachmentId'] as String,
        type: type,
        name: name,
        mimeType: mimeType,
        sizeBytes: bytes.length,
      );
    },
    downloadWorker: (entry, _, __) {
      downloads.add(entry);
      return downloadResult!;
    },
    openDownloadFn: (entry) async => openedDownloads.add(entry),
    idGenerator: () => 'test-${++_ids}',
    clock: () => _now,
  );

  Future<void> mount(WidgetTester tester, {bool withHost = true}) async {
    if (withHost) {
      await _store.writeProfile(
        HostProfile(
          id: 'host-1',
          label: 'Build machine',
          hostName: 'builder.invalid',
          user: 'developer',
          port: 22,
        ),
        const HostSecret(password: 'test-password'),
      );
    }
    await tester.pumpWidget(T3App(
      controller: controller,
      pickAttachment: picker,
      readAttachmentBytes: (path) async {
        readPaths.add(path);
        return [1, 2, 3, 4];
      },
      openWebUi: (uri) async {
        openedUris.add(uri);
        return webUiOpens;
      },
    ));
    await _finishAnimations(tester);
  }

  Future<void> mountWorkspace(WidgetTester tester) async {
    await mount(tester);
    await connectWorkspace(tester);
  }

  Future<void> connectWorkspace(WidgetTester tester) async {
    await _tap(tester, 'Connect');
    socket.chunk(_subscribeShell, [
      _shellSnapshot,
      {'kind': 'synchronized'}
    ]);
    await _finishAnimations(tester);
  }

  Future<void> openExistingThread(
    WidgetTester tester, {
    Map<String, Object?>? snapshot,
    bool hasHistory = false,
    bool activeRun = false,
    bool queuedRun = false,
    List<Map<String, Object?>> items = const [],
    List<Map<String, Object?>> requests = const [],
  }) async {
    await _tap(tester, 'Codex thread');
    socket.chunk(_subscribeThread, [
      snapshot ??
          _threadSnapshot(
            hasHistory: hasHistory,
            activeRun: activeRun,
            queuedRun: queuedRun,
            items: items,
            requests: requests,
          ),
    ]);
    await _finishAnimations(tester);
  }
}

final class _KeepAlive extends ConnectionKeepAlive {
  @override
  Future<void> setEnabled(
    bool enabled, {
    bool verifyNative = false,
    bool downloadActive = false,
  }) async {}
}

final class _Ssh extends Fake implements SSHClient {
  _Ssh(this.server);

  final _Server server;
  final _done = Completer<void>();

  @override
  Future<void> get done => _done.future;

  @override
  void close() => _done.complete();

  @override
  Future<SSHRunResult> runWithResult(
    String command, {
    bool runInPty = false,
    bool stdout = true,
    bool stderr = true,
    Map<String, String>? environment,
  }) async {
    server.sshCommands.add(command);
    if (command.contains('command -v t3')) return _result('/usr/bin/t3\n');
    if (command.contains('nohup')) {
      server.starts++;
      server.remoteRunning = true;
      return _result('1234\n');
    }
    if (command.contains('kill -0')) {
      final kind = server.starts > 0 ? 'started' : 'external';
      return _result(
        '{"executable":"/usr/bin/t3","pid":1234,"remotePort":4388,'
        '"origin":"http://127.0.0.1:4388","serverKind":"$kind"}\n',
      );
    }
    if (command.contains('server-runtime.json') && command.contains('cat')) {
      return server.remoteRunning
          ? _result('{"pid":1234,"port":4388,"origin":"http://127.0.0.1:4388"}')
          : _result('', exitCode: 40);
    }
    if (command.contains('auth pairing create')) {
      return _result('{"credential":"test-credential"}');
    }
    throw StateError('Unexpected SSH command: $command');
  }

  SSHRunResult _result(String text, {int exitCode = 0}) {
    final bytes = Uint8List.fromList(utf8.encode(text));
    return SSHRunResult(
      output: bytes,
      stdout: bytes,
      stderr: Uint8List(0),
      exitCode: exitCode,
      exitSignal: null,
    );
  }
}

final class _ForwardListener extends Stream<Socket> implements ServerSocket {
  final _clients = StreamController<Socket>();

  @override
  InternetAddress get address => InternetAddress.loopbackIPv4;

  @override
  int get port => 43123;

  @override
  StreamSubscription<Socket> listen(
    void Function(Socket)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) =>
      _clients.stream.listen(onData,
          onError: onError, onDone: onDone, cancelOnError: cancelOnError);

  @override
  Future<ServerSocket> close() async {
    await _clients.close();
    return this;
  }
}

final class _Socket extends Fake implements WebSocketChannel {
  _Socket(this.config);

  final Map<String, Object?> config;
  final _incoming = StreamController<String>();
  final _sent = <Map<String, Object?>>[];
  bool holdDispatch = false;
  String? nextDispatchError;
  String? nextProbeError;
  int _attachmentIds = 0;
  final deletedAttachments = <String>[];
  List<Map<String, Object?>> archived = [];
  List<Map<String, Object?>> family = [];

  @override
  final Future<void> ready = Future.value();

  @override
  Stream<String> get stream => _incoming.stream;

  @override
  late final WebSocketSink sink = _Sink(this);

  Map<String, Object?> _request(String tag) =>
      _sent.lastWhere((frame) => frame['tag'] == tag);

  String requestId(String tag) => _request(tag)['id'] as String;

  Map<String, Object?> payload(String tag) =>
      _request(tag)['payload'] as Map<String, Object?>;

  List<Map<String, Object?>> get commands => [
        for (final frame in _sent)
          if (frame['tag'] == _dispatchCommand)
            frame['payload'] as Map<String, Object?>,
      ];

  void _receive(Map<String, Object?> frame) => _incoming.add(jsonEncode(frame));

  void chunk(String tag, List<Map<String, Object?>> items) => _receive({
        '_tag': 'Chunk',
        'requestId': _request(tag)['id'],
        'values': items,
      });

  void dispatchExit(Map<String, Object?> exit) => _receive({
        '_tag': 'Exit',
        'requestId': _request(_dispatchCommand)['id'],
        'exit': exit,
      });

  void overflowShell() => _receive({
        '_tag': 'Exit',
        'requestId': requestId(_subscribeShell),
        'exit': {
          '_tag': 'Failure',
          'cause': [
            {
              '_tag': 'Fail',
              'error': {
                '_tag': 'OrchestrationV2GetShellSnapshotError',
                'message': 'Failed while streaming the application shell',
                'cause': {'name': 'LiveStreamBufferError'},
              },
            },
          ],
        },
      });

  Future<void> drop() => _incoming.close();

  void write(String data) {
    final frame = jsonDecode(data) as Map<String, Object?>;
    _sent.add(frame);
    final tag = frame['tag'];
    if (tag == _dispatchCommand && holdDispatch) return;
    if (tag == _deleteAttachment || tag == _answerSecret) {
      if (tag == _deleteAttachment) {
        deletedAttachments
            .add(payload(_deleteAttachment)['attachmentId'] as String);
      }
      _receive({
        '_tag': 'Exit',
        'requestId': frame['id'],
        'exit': {'_tag': 'Success'},
      });
      return;
    }
    final result = switch (tag) {
      'server.getConfig' => config,
      'server.probe' => <String, Object?>{},
      _archivedSnapshot => {
          'projects': [_project('project-1', 'App project')],
          'threads': archived,
        },
      _threadFamily => {'threads': family},
      _fullThreadDiff => {
          'threadId': payload(_fullThreadDiff)['threadId'],
          'fromTurnCount': 0,
          'toTurnCount': payload(_fullThreadDiff)['toTurnCount'],
          'diff': '-old line\n+new line',
        },
      _createProject => {'projectId': 'fresh-project'},
      _mutateProject => {'sequence': 13},
      _dispatchCommand => {'sequence': 13},
      _forceStopThread => {'stopped': true},
      _mintAttachment => {'attachmentId': 'attachment-${++_attachmentIds}'},
      _ => null,
    };
    if (result == null) return;

    final error = switch (tag) {
      _dispatchCommand => nextDispatchError,
      'server.probe' => nextProbeError,
      _ => null,
    };
    if (tag == _dispatchCommand) nextDispatchError = null;
    if (tag == 'server.probe') nextProbeError = null;
    _receive({
      '_tag': 'Exit',
      'requestId': frame['id'],
      'exit': error == null
          ? {'_tag': 'Success', 'value': result}
          : {
              '_tag': 'Failure',
              'cause': [
                {
                  '_tag': 'Fail',
                  'error': {'_tag': 'DispatchError', 'message': error},
                },
              ],
            },
    });
  }
}

final class _Sink extends Fake implements WebSocketSink {
  _Sink(this.socket);

  final _Socket socket;

  @override
  void add(Object? data) => socket.write(data as String);

  @override
  Future<void> close([int? closeCode, String? closeReason]) async {
    if (!socket._incoming.isClosed) unawaited(socket.drop());
  }
}

Map<String, Object?> _provider(
  String id,
  String label,
  String model, {
  String? modelName,
  List<Map<String, Object?>> optionDescriptors = const [],
}) =>
    {
      'instanceId': id,
      'driver': id,
      'displayName': label,
      'enabled': true,
      'installed': true,
      'status': 'ready',
      'supportedRuntimeModes': ['approval-required', 'auto-accept-edits'],
      'showInteractionModeToggle': true,
      'models': [
        {
          'slug': model,
          'name': modelName ?? model,
          'capabilities': optionDescriptors.isEmpty
              ? null
              : {'optionDescriptors': optionDescriptors},
        },
      ],
    };

Map<String, Object?> _serverConfig({bool withProviderOptions = false}) => {
      'environment': {
        'environmentId': 'env-1',
        'label': 'Build environment',
        'serverVersion': '0.1.13',
      },
      'cwd': '/workspace',
      'providers': [
        _provider('codex', 'Codex', 'gpt-6.2-sol'),
        _provider(
          'antigravity',
          'Antigravity',
          'gemini-pro',
          modelName: 'Gemini Pro',
          optionDescriptors: [
            if (withProviderOptions)
              {
                'id': 'extendedThinking',
                'label': 'Use extended thinking',
                'type': 'boolean',
                'currentValue': false,
              },
          ],
        ),
      ],
    };

Map<String, Object?> _project(String id, String title,
        {Map<String, Object?>? model}) =>
    {
      'id': id,
      'title': title,
      'workspaceRoot': '/workspace/$id',
      'defaultModelSelection': model,
      'pinnedAt': null,
      'archivedAt': null,
    };

Map<String, Object?> _shellThread(
  String id,
  String title,
  Map<String, Object?> model, {
  bool active = false,
}) =>
    {
      ...appThread(id, title: title),
      'providerInstanceId': model['instanceId'],
      'modelSelection': model,
      'status': active ? 'running' : 'idle',
      'pinnedAt': active ? timestamp : null,
      'pendingRuntimeRequest': active
          ? {'id': 'approval-1', 'kind': 'approval', 'createdAt': timestamp}
          : null,
      'latestVisibleMessage': null,
    };

Map<String, Object?> _subagentThread(
  String id,
  String title, {
  bool running = false,
}) =>
    {
      ..._shellThread(id, title, _codex),
      if (running) 'activityRunStatus': 'running',
      'lineage': {
        'parentThreadId': 'thread-1',
        'rootThreadId': 'thread-1',
        'relationshipToParent': 'subagent',
      },
    };

final _shellSnapshot = <String, Object?>{
  'kind': 'snapshot',
  'snapshot': {
    'schemaVersion': 2,
    'snapshotSequence': 8,
    'projects': [
      _project('project-1', 'App project', model: _codex),
      _project('project-2', 'Other project'),
    ],
    'threads': [
      _shellThread('thread-1', 'Codex thread', _codex, active: true),
      {
        ..._shellThread('thread-2', 'Antigravity thread', _antigravity),
        'branch': 'feature/layout',
      },
    ],
    'archivedThreads': [],
  },
};

Map<String, Object?> _threadSnapshot({
  String id = 'thread-1',
  String title = 'Codex thread',
  Map<String, Object?> model = _codex,
  bool hasHistory = false,
  bool activeRun = false,
  bool queuedRun = false,
  List<Map<String, Object?>> items = const [],
  List<Map<String, Object?>> requests = const [],
  List<Map<String, Object?>> subagents = const [],
}) =>
    {
      'kind': 'snapshot',
      'snapshotSequence': 11,
      'hasMoreHistory': hasHistory,
      'historyCursor': hasHistory ? 'earlier/1' : null,
      'projection': {
        'thread': {
          ...appThread(id, title: title),
          'providerInstanceId': model['instanceId'],
          'modelSelection': model,
        },
        'runs': [
          if (activeRun)
            {
              'id': 'run-1',
              'threadId': id,
              'ordinal': 1,
              'providerInstanceId': 'codex',
              'modelSelection': _codex,
              'status': 'running',
              'requestedAt': timestamp,
              'startedAt': timestamp,
              'completedAt': null,
            },
          if (queuedRun)
            {
              'id': 'run-queued',
              'threadId': id,
              'ordinal': 2,
              'providerInstanceId': 'codex',
              'modelSelection': _codex,
              'status': 'queued',
              'requestedAt': timestamp,
              'startedAt': null,
              'completedAt': null,
              'queueHeld': true,
              'queuePosition': 1,
            },
        ],
        'runtimeRequests': requests,
        'turnItems': [
          ...items,
          if (queuedRun)
            {
              ...turnItem('user_message', id: 'queued-prompt', ordinal: 2),
              'runId': 'run-queued',
              'messageId': 'queued-message',
              'text': 'Queued prompt',
              'inputIntent': 'queued_turn',
              'attachments': [],
            },
        ],
        'visibleTurnItems': items.map(_visible).toList(),
        'messages': [],
        'plans': [],
        'subagents': subagents,
      },
    };

Map<String, Object?> _runtimeRequest(
  String id, {
  String kind = 'command',
  String status = 'pending',
}) =>
    {
      'id': id,
      'nodeId': 'node-1',
      'kind': kind,
      'status': status,
      'createdAt': timestamp,
      'resolvedAt': status == 'pending' ? null : timestamp,
    };

Map<String, Object?> _assistant(
  String id,
  int ordinal,
  String text, {
  bool streaming = false,
}) =>
    {
      ...turnItem('assistant_message', id: id, ordinal: ordinal),
      'messageId': 'message-$id',
      'text': text,
      'streaming': streaming,
    };

Map<String, Object?> _reasoning(String id, int ordinal) => {
      ...turnItem('reasoning', id: id, ordinal: ordinal),
      'text': 'Checking the fixture',
      'streaming': false,
    };

Map<String, Object?> _visible(Map<String, Object?> item) => {
      'position': item['ordinal'],
      'visibility': 'local',
      'sourceThreadId': item['threadId'],
      'sourceItemId': item['id'],
      'item': item,
    };

Map<String, Object?> _turnUpdate(
  Map<String, Object?> item, {
  required int sequence,
}) =>
    {
      'kind': 'event',
      'sequence': sequence,
      'event': {
        'id': 'event-$sequence',
        'threadId': item['threadId'],
        'type': 'turn-item.updated',
        'occurredAt': timestamp,
        'payload': item,
      },
    };
