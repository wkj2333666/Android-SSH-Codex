import 'dart:async';
import 'dart:convert';

import 'package:android_ssh_codex/src/app.dart';
import 'package:android_ssh_codex/src/app_controller.dart';
import 'package:android_ssh_codex/src/projects/remote_project.dart';
import 'package:android_ssh_codex/src/protocol/json_rpc_client.dart';
import 'package:android_ssh_codex/src/protocol/rpc_transport.dart';
import 'package:android_ssh_codex/src/tasks/task_reducer.dart';
import 'package:android_ssh_codex/src/ui/task_view.dart';
import 'package:android_ssh_codex/src/ui/tasks_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TaskRecord task(String id, String title, String cwd) => TaskRecord(
        id: id,
        title: title,
        status: TaskStatus.completed,
        cwd: cwd,
        updatedAt: DateTime.utc(2026, 8, 1),
        items: const [],
        ownership: TaskOwnership.available,
        revision: 0,
      );

  const project = RemoteProject(
    id: 'mobile',
    hostId: 'pi',
    name: 'Mobile',
    cwd: '/srv/mobile',
  );

  testWidgets('projects lead the list and unassigned tasks start collapsed',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TaskListPane(
          model: TaskListPaneModel(
            projects: const [project],
            selectedProjectId: project.id,
            projectTasks: [task('project', 'Project task', project.cwd)],
            unassignedTasks: [task('loose', 'Loose task', '/tmp/scratch')],
            connected: true,
          ),
        ),
      ),
    ));

    expect(find.text('Projects'), findsOneWidget);
    expect(find.text('Mobile'), findsWidgets);
    expect(find.text('Project task'), findsOneWidget);
    expect(find.text('Unassigned'), findsOneWidget);
    expect(find.text('Loose task'), findsNothing);

    await tester.tap(find.text('Unassigned'));
    await tester.pumpAndSettle();

    expect(find.text('Loose task'), findsOneWidget);
  });

  testWidgets('project paging invokes the explicit load-more callback',
      (tester) async {
    var invoked = false;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TaskListPane(
          model: TaskListPaneModel(
            projects: const [project],
            selectedProjectId: project.id,
            projectTasks: [task('project', 'Project task', project.cwd)],
            unassignedTasks: const [],
            connected: true,
            hasMoreProjectTasks: true,
          ),
          onLoadMoreProjectTasks: () => invoked = true,
        ),
      ),
    ));

    await tester.tap(find.byKey(const Key('load-more-project')));

    expect(invoked, isTrue);
  });

  testWidgets('directory group can page past an empty head and has no edits',
      (tester) async {
    const group = RemoteProject(
      id: 'cwd:pi:%2Fsrv%2Fhistory',
      hostId: 'pi',
      name: 'history',
      cwd: '/srv/history',
      isDirectoryGroup: true,
    );
    var invoked = false;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TaskListPane(
          model: TaskListPaneModel(
            projects: const [group],
            selectedProjectId: group.id,
            projectTasks: const [],
            unassignedTasks: const [],
            connected: true,
            hasMoreProjectTasks: true,
          ),
          onEditProject: () => fail('directory group cannot be edited'),
          onDeleteProject: () => fail('directory group cannot be deleted'),
          onLoadMoreProjectTasks: () => invoked = true,
        ),
      ),
    ));
    expect(find.byTooltip('Edit project'), findsNothing);
    expect(find.byTooltip('Delete project'), findsNothing);
    await tester.tap(find.byKey(const Key('load-more-project')));
    expect(invoked, isTrue);
  });

  testWidgets('project loading is not presented as an empty project',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TaskListPane(
          model: TaskListPaneModel(
            projects: const [project],
            selectedProjectId: project.id,
            projectTasks: [],
            unassignedTasks: [],
            connected: true,
            loadingProjectPage: true,
          ),
        ),
      ),
    ));

    expect(find.text('No tasks in this project'), findsNothing);
    expect(find.byKey(const Key('project-head-progress')), findsOneWidget);
  });

  testWidgets('an empty workspace distinguishes loading, failure, and empty',
      (tester) async {
    Future<void> pumpList({
      bool refreshing = false,
      String? refreshError,
      RemoteProject? selectedProject,
    }) =>
        tester.pumpWidget(MaterialApp(
          home: Scaffold(
            body: TaskListPane(
              model: TaskListPaneModel(
                projects: [if (selectedProject != null) selectedProject],
                selectedProjectId: selectedProject?.id,
                projectTasks: const [],
                unassignedTasks: const [],
                connected: true,
                connectionPhase: RemoteConnectionPhase.connected,
                refreshing: refreshing,
                refreshError: refreshError,
              ),
            ),
          ),
        ));

    await pumpList(refreshing: true);
    expect(find.text('Loading projects…'), findsOneWidget);
    expect(find.text('Add or select a project to organize its tasks.'),
        findsNothing);

    await pumpList(refreshing: true, selectedProject: project);
    expect(find.text('Loading project tasks…'), findsOneWidget);
    expect(find.text('No tasks in this project'), findsNothing);

    await tester.tap(find.text('Tasks'));
    await tester.pump();
    expect(find.text('Loading recent tasks…'), findsOneWidget);
    expect(find.text('No recent tasks'), findsNothing);

    await pumpList(refreshError: 'List unavailable');
    expect(find.byKey(const Key('task-list-refresh-error')), findsOneWidget);
    expect(find.text('Loading recent tasks…'), findsNothing);
    expect(find.text('No recent tasks'), findsNothing);

    await pumpList();
    expect(find.text('No recent tasks'), findsOneWidget);
    expect(find.byKey(const Key('task-list-refresh-error')), findsNothing);
  });

  testWidgets('cached project tasks stay selectable during reconnect',
      (tester) async {
    String? selected;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TaskListPane(
          model: TaskListPaneModel(
            projects: const [project],
            selectedProjectId: project.id,
            projectTasks: [task('cached', 'Cached project task', project.cwd)],
            unassignedTasks: const [],
            connected: false,
            connectionPhase: RemoteConnectionPhase.reconnecting,
            refreshing: true,
          ),
          onTaskSelected: (id) => selected = id,
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('Connecting'), findsOneWidget);
    expect(find.byKey(const Key('task-list-refresh-progress')), findsNothing);
    await tester.tap(find.text('Cached project task'));
    expect(selected, 'cached');
  });

  testWidgets('list refresh preserves ready workspace and composer on retry',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final transport = _TaskListTransport();
    final rpc = JsonRpcClient(transport)..start();
    final controller = AppController.connectedForTesting(
      rpc: rpc,
      cachedTasks: [
        TaskSnapshot(
          id: 'cached',
          title: 'Cached task',
          status: TaskStatus.completed,
          cwd: '',
          updatedAt: DateTime.utc(2026, 8, 1),
          items: const [],
        ),
      ],
    )..selectSection(AppSection.tasks);
    addTearDown(controller.dispose);
    await tester.pumpWidget(AndroidSshCodexApp(controller: controller));
    await tester.tap(find.text('Tasks'));
    await tester.pumpAndSettle();

    final progress = find.byKey(const Key('task-list-refresh-progress'));
    final refresh = find.byTooltip('Refresh tasks');
    final cachedRow = find.text('Cached task');
    final rowPosition = tester.getTopLeft(cachedRow);

    transport.holdNextTaskList = true;
    await tester.tap(refresh);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(progress, findsNothing);
    transport.completeTaskList();
    await tester.pumpAndSettle();
    expect(progress, findsNothing);

    transport.holdNextTaskList = true;
    await tester.tap(refresh);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(progress, findsOneWidget);
    expect(find.text('Connected'), findsOneWidget);
    expect(tester.getTopLeft(cachedRow), rowPosition);

    await tester.tap(cachedRow);
    await tester.pump();
    expect(controller.selectedTaskId, 'cached');
    final composer = find.descendant(
      of: find.byType(TaskView),
      matching: find.byType(TextField),
    );
    await tester.enterText(composer, 'Draft while refreshing');
    transport.completeTaskList(error: 'List unavailable');
    await tester.pumpAndSettle();

    final listError = find.byKey(const Key('task-list-refresh-error'));
    final notice = find.descendant(
      of: listError,
      matching: find.textContaining('List unavailable'),
    );
    expect(notice, findsOneWidget);
    expect(find.text('Connected'), findsOneWidget);
    expect(controller.error, isNull);
    expect(progress, findsNothing);

    transport.holdNextTaskList = true;
    await tester.tap(find.text('Retry'));
    await tester.pump();
    transport.completeTaskList();
    await tester.pumpAndSettle();

    expect(listError, findsNothing);
    expect(controller.selectedTaskId, 'cached');
    expect(tester.widget<TextField>(composer).controller!.text,
        'Draft while refreshing');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('tasks mode shows all recent tasks without project chrome',
      (tester) async {
    TaskListMode? selectedMode;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TaskListPane(
          model: TaskListPaneModel(
            projects: const [project],
            selectedProjectId: project.id,
            projectTasks: [task('project', 'Project task', project.cwd)],
            recentTasks: [task('recent', 'Recent task', '/srv/other')],
            unassignedTasks: const [],
            connected: true,
            initialMode: TaskListMode.tasks,
          ),
          onModeChanged: (mode) => selectedMode = mode,
        ),
      ),
    ));

    expect(find.text('Recent tasks'), findsOneWidget);
    expect(find.text('Recent task'), findsOneWidget);
    expect(find.text('Project task'), findsNothing);
    expect(find.text('Unassigned'), findsNothing);
    expect(find.byType(DropdownButtonFormField<String>), findsNothing);

    await tester.tap(find.text('Projects'));
    await tester.pump();

    expect(selectedMode, TaskListMode.projects);
  });

  testWidgets('task timeline distinguishes loading, failure, and empty history',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: TaskTimeline(items: [], loading: true),
      ),
    ));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('No task events yet'), findsNothing);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TaskTimeline(
          items: const [],
          error: 'Could not read task',
          onRetry: () {},
        ),
      ),
    ));
    expect(find.text('Could not read task'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);

    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: TaskTimeline(items: []),
      ),
    ));
    expect(find.text('No task events yet'), findsOneWidget);
  });

  testWidgets('task timeline follows latest content and exposes jump control',
      (tester) async {
    tester.view.physicalSize = const Size(360, 520);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final items = List.generate(
      40,
      (index) => TaskItem(
        id: 'message-$index',
        kind: TaskItemKind.agent,
        text: 'Model response $index\n\nSecond line for scrolling.',
      ),
    );

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: TaskTimeline(items: items)),
    ));
    await tester.pumpAndSettle();

    expect(find.textContaining('Model response 39'), findsOneWidget);
    expect(find.textContaining('Model response 0'), findsNothing);

    await tester.drag(find.byType(ListView), const Offset(0, 900));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('jump-to-latest')), findsOneWidget);

    await tester.tap(find.byKey(const Key('jump-to-latest')));
    await tester.pumpAndSettle();

    expect(find.textContaining('Model response 39'), findsOneWidget);
    expect(find.byKey(const Key('jump-to-latest')), findsNothing);
  });

  testWidgets('streaming cannot pull a short upward drag back to latest',
      (tester) async {
    tester.view.physicalSize = const Size(360, 520);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var items = List.generate(
      40,
      (index) => TaskItem(
        id: 'stream-$index',
        kind: TaskItemKind.agent,
        text: 'Response $index',
      ),
    );
    late StateSetter update;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) {
            update = setState;
            return TaskTimeline(items: items);
          },
        ),
      ),
    ));
    await tester.pumpAndSettle();
    final list = find.byType(ListView);
    final controller = tester.widget<ListView>(list).controller!;
    final gesture = await tester.startGesture(tester.getCenter(list));
    await gesture.moveBy(const Offset(0, 40));
    await tester.pump();
    await gesture.moveBy(const Offset(0, 20));
    await tester.pump();
    final offset = controller.offset;
    expect(offset, greaterThan(0));
    expect(offset, lessThan(96));
    for (var tick = 0; tick < 4; tick++) {
      update(() {
        items = [
          ...items.take(items.length - 1),
          TaskItem(
            id: 'stream-39',
            kind: TaskItemKind.agent,
            text: 'Response 39 streaming $tick',
          ),
        ];
      });
      await tester.pump(const Duration(milliseconds: 80));
      expect(controller.offset, greaterThanOrEqualTo(offset - 1));
    }
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('jump-to-latest')), findsOneWidget);
    await tester.tap(find.byKey(const Key('jump-to-latest')));
    await tester.pumpAndSettle();
    expect(controller.offset, closeTo(0, 1));
  });

  testWidgets('loaded long timeline opens at the latest item', (tester) async {
    tester.view.physicalSize = const Size(360, 520);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    late StateSetter updateHost;
    var loading = true;
    var items = const <TaskItem>[];

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) {
            updateHost = setState;
            return TaskTimeline(items: items, loading: loading);
          },
        ),
      ),
    ));

    updateHost(() {
      loading = false;
      items = longTimelineItems();
    });
    await tester.pumpAndSettle();

    expect(
      find.textContaining('Long response 999').hitTestable(),
      findsOneWidget,
    );
  });

  testWidgets('one jump action reaches the end of a long timeline',
      (tester) async {
    tester.view.physicalSize = const Size(360, 520);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: TaskTimeline(items: longTimelineItems())),
    ));
    await tester.pumpAndSettle();

    await tester.drag(find.byType(ListView), const Offset(0, 1800));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('jump-to-latest')), findsOneWidget);

    await tester.tap(find.byKey(const Key('jump-to-latest')));
    await tester.pumpAndSettle();

    expect(
      find.textContaining('Long response 999').hitTestable(),
      findsOneWidget,
    );
    expect(find.byKey(const Key('jump-to-latest')), findsNothing);
  });

  for (final initiallyEmpty in [false, true]) {
    testWidgets('short history fills viewport (empty=$initiallyEmpty)',
        (tester) async {
      tester.view.physicalSize = const Size(360, 520);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var items = <TaskItem>[
        if (!initiallyEmpty)
          const TaskItem(
              id: 'latest', kind: TaskItemKind.agent, text: 'Latest'),
      ];
      var requests = 0;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, update) => TaskTimeline(
              items: items,
              hasOlder: true,
              onLoadOlder: () async {
                requests++;
                update(() {
                  items = [
                    TaskItem(
                      id: 'page-$requests',
                      kind: TaskItemKind.agent,
                      text: 'Earlier page $requests',
                    ),
                    ...items,
                  ];
                });
              },
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(requests, greaterThan(1));
      expect(requests, lessThan(30));
      final controller =
          tester.widget<ListView>(find.byType(ListView)).controller!;
      expect(controller.position.maxScrollExtent, greaterThan(200));
      expect(controller.offset, closeTo(0, 1));
      final loaded = requests;
      await tester.pump(const Duration(seconds: 1));
      expect(requests, loaded);
    });
  }

  testWidgets('empty history pages are bounded and can continue manually',
      (tester) async {
    var items = <TaskItem>[];
    var requests = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, update) => TaskTimeline(
            items: items,
            hasOlder: true,
            onLoadOlder: () async {
              requests++;
              update(() => items = <TaskItem>[]);
            },
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(requests, 10);
    await tester.tap(find.byKey(const Key('load-older-context')));
    await tester.pumpAndSettle();
    expect(requests, 20);
  });

  testWidgets('scrolling to the top requests one older context page',
      (tester) async {
    tester.view.physicalSize = const Size(360, 520);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final pending = Completer<void>();
    var requests = 0;
    final items = List.generate(
      30,
      (index) => TaskItem(
        id: 'message-$index',
        kind: TaskItemKind.agent,
        text: 'Current message $index\n\nScrollable detail.',
      ),
    );

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TaskTimeline(
          items: items,
          hasOlder: true,
          onLoadOlder: () async {
            requests++;
            await pending.future;
          },
        ),
      ),
    ));
    await tester.pumpAndSettle();

    await tester.drag(find.byType(ListView), const Offset(0, 4000));
    await tester.pump();
    await tester.drag(find.byType(ListView), const Offset(0, 1000));
    await tester.pump();

    expect(requests, 1);
    expect(find.byKey(const Key('older-context-progress')), findsOneWidget);

    await tester.drag(find.byType(ListView), const Offset(0, 500));
    await tester.pump();
    expect(requests, 1);
    pending.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('prepending older context preserves the visible anchor',
      (tester) async {
    tester.view.physicalSize = const Size(360, 520);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final pending = Completer<void>();
    late StateSetter updateHost;
    var items = List.generate(
      30,
      (index) => TaskItem(
        id: 'message-$index',
        kind: TaskItemKind.agent,
        text: 'Anchor message $index\n\nScrollable detail.',
      ),
    );

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) {
            updateHost = setState;
            return TaskTimeline(
              items: items,
              hasOlder: true,
              onLoadOlder: () => pending.future,
            );
          },
        ),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView), const Offset(0, 4000));
    await tester.pump();

    final anchor = find.textContaining('Anchor message 0');
    expect(anchor, findsOneWidget);
    final before = tester.getTopLeft(anchor).dy;

    updateHost(() {
      items = [
        for (var index = 10; index > 0; index--)
          TaskItem(
            id: 'older-$index',
            kind: TaskItemKind.user,
            text: 'Older message $index\n\nScrollable detail.',
          ),
        ...items,
      ];
    });
    pending.complete();
    await tester.pumpAndSettle();

    expect(tester.getTopLeft(anchor).dy, closeTo(before, 1));
  });

  testWidgets('viewport shrink keeps a followed timeline at the latest item',
      (tester) async {
    tester.view.physicalSize = const Size(360, 520);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final items = List.generate(
      40,
      (index) => TaskItem(
        id: 'metric-message-$index',
        kind: TaskItemKind.agent,
        text: 'Viewport response $index\n\nSecond line for scrolling.',
      ),
    );

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: TaskTimeline(items: items)),
    ));
    await tester.pumpAndSettle();
    final latest = find.textContaining('Viewport response 39');
    expect(latest.hitTestable(), findsOneWidget);

    tester.view.physicalSize = const Size(360, 360);
    await tester.pumpAndSettle();

    expect(latest.hitTestable(), findsOneWidget);
    expect(find.byKey(const Key('jump-to-latest')), findsNothing);
  });

  testWidgets('task command menu exposes stable commands only', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TaskCommandMenu(
          enabled: true,
          onSelected: (_) {},
        ),
      ),
    ));

    await tester.tap(find.byTooltip('Task commands'));
    await tester.pumpAndSettle();

    expect(find.text('Skills'), findsOneWidget);
    expect(find.text('Goal'), findsOneWidget);
    expect(find.text('Compact context'), findsOneWidget);
    expect(find.textContaining('Experimental'), findsNothing);
  });

  testWidgets('switching tasks isolates drafts and restores them after leaving',
      (tester) async {
    final controller = AppController.memory();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TaskView(
          controller: controller,
          task: task('first', 'First task', '/srv/mobile'),
        ),
      ),
    ));
    tester.widget<TextField>(find.byType(TextField)).controller!.text =
        'draft for first task';

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TaskView(
          controller: controller,
          task: task('second', 'Second task', '/srv/mobile'),
        ),
      ),
    ));

    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );

    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: TaskView(
      controller: controller,
      task: task('first', 'First task', '/srv/mobile'),
    ))));
    expect(tester.widget<TextField>(find.byType(TextField)).enabled, isTrue);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'draft for first task');
    await tester.enterText(find.byType(TextField), 'editable while offline');
    expect(controller.draftForTask('first').composer.text,
        'editable while offline');
    final sendButton = tester.widget<IconButton>(find.byWidgetPredicate(
        (widget) => widget is IconButton && widget.tooltip == 'Send message'));
    // Offline submissions now enter the durable queue.
    expect(sendButton.onPressed, isNotNull);
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
  });

  testWidgets('system back leaves a mobile task before exiting the app',
      (tester) async {
    tester.view.physicalSize = const Size(360, 520);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = AppController.memory();
    addTearDown(controller.dispose);
    var controllerNotified = false;
    controller.addListener(() => controllerNotified = true);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TaskView(
          controller: controller,
          task: task('mobile', 'Mobile task', '/srv/mobile'),
        ),
      ),
    ));

    final handled = await tester.binding.handlePopRoute();
    await tester.pump();

    expect(handled, isTrue);
    expect(controllerNotified, isTrue);
    expect(find.byType(TaskView), findsOneWidget);
  });

  test('an external running task still accepts composer input', () {
    final external = TaskRecord(
      id: 'external',
      title: 'External task',
      status: TaskStatus.running,
      cwd: '/srv/mobile',
      updatedAt: DateTime.utc(2026, 8, 2),
      items: const [],
      ownership: TaskOwnership.external,
      revision: 1,
    );

    expect(
      isTaskComposerEnabled(
        task: external,
        connected: true,
        sending: false,
      ),
      isTrue,
    );
  });

  test('sending locks submission without locking composer input', () {
    final available = task('available', 'Available task', '/srv/mobile');

    expect(
      isTaskComposerInputEnabled(task: available, connected: true),
      isTrue,
    );
    expect(
      isTaskComposerSendEnabled(
        task: available,
        connected: true,
        sending: true,
      ),
      isFalse,
    );
    expect(
      isTaskComposerSendEnabled(
        task: available,
        connected: true,
        sending: false,
        attachmentsReady: false,
      ),
      isFalse,
    );
    expect(
      isTaskComposerInputEnabled(task: available, connected: true),
      isTrue,
    );
  });

  test('only the latest unanswered async question remains interactive', () {
    const question = TaskItem(
      id: 'question',
      kind: TaskItemKind.agent,
      text: 'Choose',
      questions: [TaskQuestion(title: 'Environment')],
    );
    expect(latestOpenTaskQuestionItemId([question], const {}), 'question');
    expect(
      latestOpenTaskQuestionItemId(
        const [
          question,
          TaskItem(id: 'answer', kind: TaskItemKind.user, text: 'Staging'),
        ],
        const {},
      ),
      isNull,
    );
    expect(
      latestOpenTaskQuestionItemId(const [question], const {'question'}),
      isNull,
    );
  });

  test('a failed send restores its draft only when no new draft was typed', () {
    expect(
      restoreComposerDraft(
        currentText: '',
        submittedText: 'original message',
      ),
      'original message',
    );
    expect(
      restoreComposerDraft(
        currentText: 'next message',
        submittedText: 'original message',
      ),
      'next message',
    );
  });

  testWidgets('queued messages remain visible with steer and remove actions',
      (tester) async {
    String? steeredId;
    String? removedId;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: QueuedMessagePanel(
          messages: const [
            QueuedTaskMessage(
              id: 'queued-1',
              text: 'Use the latest logs before continuing',
              model: 'gpt-5',
              effort: 'high',
            ),
          ],
          enabled: true,
          onSteer: (id) async => steeredId = id,
          onRemove: (id) async => removedId = id,
        ),
      ),
    ));

    expect(find.text('Queued messages (1)'), findsOneWidget);
    expect(find.text('Use the latest logs before continuing'), findsOneWidget);

    await tester.tap(find.byTooltip('Steer queued message'));
    await tester.pump();
    expect(steeredId, 'queued-1');

    await tester.tap(find.byTooltip('Remove queued message'));
    await tester.pump();
    expect(removedId, 'queued-1');
  });

  test('queue panel hides an in-flight message after its local ID is replaced',
      () {
    const messages = [
      QueuedTaskMessage(id: 'queued-1', text: 'Continue'),
      QueuedTaskMessage(id: 'queued-2', text: 'Then verify'),
    ];

    expect(
      visibleQueuedMessages(messages, const {'queued-1'})
          .map((message) => message.id),
      ['queued-2'],
    );
  });

  test('queue panel restores a message after its optimistic bubble fails', () {
    const messages = [QueuedTaskMessage(id: 'queued-1', text: 'Continue')];
    expect(visibleQueuedMessages(messages, const {}), messages);
  });
}

class _TaskListTransport implements RpcTransport {
  final _incoming = StreamController<String>();
  bool holdNextTaskList = false;
  int? _pendingTaskListId;

  @override
  Stream<String> get messages => _incoming.stream;

  @override
  void send(String message) {
    final request = jsonDecode(message) as Map<String, dynamic>;
    final id = request['id'] as int?;
    if (id == null) return;
    switch (request['method']) {
      case 'thread/list' when holdNextTaskList:
        holdNextTaskList = false;
        _pendingTaskListId = id;
      case 'thread/read':
        _reply(id, {
          'thread': {
            'status': {'type': 'notLoaded'},
          },
        });
      default:
        _reply(id, {'data': []});
    }
  }

  void completeTaskList({String? error}) {
    final id = _pendingTaskListId!;
    _pendingTaskListId = null;
    if (error == null) {
      _reply(id, {'data': []});
    } else {
      _incoming.add(jsonEncode({
        'id': id,
        'error': {'code': -32000, 'message': error},
      }));
    }
  }

  void _reply(int id, Map<String, dynamic> result) {
    _incoming.add(jsonEncode({'id': id, 'result': result}));
  }

  @override
  Future<void> close() => _incoming.close();
}

List<TaskItem> longTimelineItems() {
  return List.generate(
    1000,
    (index) => TaskItem(
      id: 'long-message-$index',
      kind: TaskItemKind.agent,
      text: index < 900 || index == 999
          ? 'Long response $index'
          : 'Long response $index\n\n${List.filled(20, 'detail').join('\n\n')}',
    ),
  );
}
