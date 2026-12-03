import 'dart:async';

import 'package:flutter/material.dart';

import '../app_controller.dart';
import '../projects/remote_project.dart';
import '../tasks/task_reducer.dart';
import 'task_view.dart';
import 'task_manager.dart';
import 'turn_settings_picker.dart';
import 'widgets/connection_badge.dart';
import 'widgets/new_session_dialog.dart';
import 'widgets/workspace_navigation.dart';
import 'widgets/workspace_pane.dart';
import 'permission_picker.dart';
import '../tasks/permission_mode.dart';

class TasksWorkspace extends StatefulWidget {
  const TasksWorkspace({required this.controller, super.key});

  final AppController controller;

  @override
  State<TasksWorkspace> createState() => _TasksWorkspaceState();
}

class _TasksWorkspaceState extends State<TasksWorkspace> {
  TaskListMode _mode = TaskListMode.projects;

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final wide = isWideWorkspace(context);
    final selected = controller.selectedTask;
    if (!wide && selected != null) {
      return SafeArea(
        child: TaskView(
          key: ValueKey(selected.id),
          controller: controller,
          task: selected,
        ),
      );
    }
    final list = _TaskList(
      controller: controller,
      initialMode: _mode,
      onModeChanged: (mode) => setState(() => _mode = mode),
    );
    if (!wide) return SafeArea(child: list);
    return SafeArea(
      child: Row(
        children: [
          SizedBox(width: 360, child: list),
          const VerticalDivider(width: 1),
          Expanded(
            child: selected == null
                ? const WorkspaceNoConversationSelected(label: 'Select a task')
                : TaskView(
                    key: ValueKey(selected.id),
                    controller: controller,
                    task: selected,
                  ),
          ),
        ],
      ),
    );
  }
}

class _TaskList extends StatelessWidget {
  const _TaskList({
    required this.controller,
    required this.initialMode,
    required this.onModeChanged,
  });

  final AppController controller;
  final TaskListMode initialMode;
  final ValueChanged<TaskListMode> onModeChanged;

  @override
  Widget build(BuildContext context) {
    return TaskListPane(
      model: TaskListPaneModel(
        projects: controller.projects,
        selectedProjectId: controller.selectedProjectId,
        selectedTaskId: controller.selectedTaskId,
        projectTasks: controller.projectTasks,
        recentTasks: controller.recentTasks,
        unassignedTasks: controller.unassignedTasks,
        connected: controller.isConnected,
        initialMode: initialMode,
        connectionPhase: controller.connectionPhase,
        refreshing: controller.isTaskListRefreshing,
        refreshError: controller.taskListRefreshError,
        unassignedExpanded: controller.unassignedExpanded,
        hasMoreProjectTasks: controller.hasMoreProjectTasks,
        hasMoreRecentTasks: controller.hasMoreRecentTasks,
        hasMoreUnassignedTasks: controller.hasMoreUnassignedTasks,
        loadingProjectPage: controller.isLoadingProjectPage,
        loadingRecentTasks: controller.isLoadingRecentTasks,
        loadingUnassignedPage: controller.isLoadingUnassignedPage,
      ),
      onRefresh: controller.refreshTasks,
      onManageTasks: () => showDialog<void>(
          context: context,
          builder: (_) => TaskManager(controller: controller)),
      onAddProject: () => _editProject(context),
      onEditProject: () => _editProject(context, controller.selectedProject),
      onDeleteProject: () => _deleteProject(context),
      onProjectSelected: controller.selectProject,
      onModeChanged: onModeChanged,
      onNewTask: (mode) => _newTask(context, mode),
      onTaskSelected: controller.selectTask,
      onToggleUnassigned: controller.toggleUnassigned,
      onLoadMoreProjectTasks: controller.loadMoreProjectTasks,
      onLoadMoreRecentTasks: controller.loadMoreRecentTasks,
      onLoadMoreUnassignedTasks: controller.loadMoreUnassignedTasks,
    );
  }

  Future<void> _newTask(BuildContext context, TaskListMode mode) async {
    final project =
        mode == TaskListMode.projects ? controller.selectedProject : null;
    var cwd = project?.cwd ?? '';
    var prompt = '';
    final form = GlobalKey<FormState>();
    var permissionMode = PermissionMode.inherit;
    var turnSettings =
        resolveTurnSettings(controller.models, const TurnSettings());
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => NewSessionDialog(
        title: 'New task',
        content: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 12,
            children: [
              if (project == null)
                TextFormField(
                  initialValue: cwd,
                  onChanged: (value) => cwd = value,
                  key: const Key('new-task-cwd'),
                  decoration: const InputDecoration(
                    labelText: 'Remote working directory (optional)',
                    helperText:
                        'Leave blank for a private session directory on the SSH host.',
                    helperMaxLines: 2,
                    prefixIcon: Icon(Icons.folder_outlined),
                  ),
                )
              else
                SessionProjectSummary(name: project.name, path: project.cwd),
              TextFormField(
                initialValue: prompt,
                onChanged: (value) => prompt = value,
                key: const Key('new-task-prompt'),
                validator: (value) => value == null || value.trim().isEmpty
                    ? 'Enter a task message.'
                    : null,
                minLines: 3,
                maxLines: 6,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Task',
                  alignLabelWithHint: true,
                ),
              ),
              StatefulBuilder(
                builder: (context, setDialogState) => Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TurnSettingsPicker(
                      accountUsage: controller.accountUsage,
                      models: controller.models,
                      value: turnSettings,
                      onChanged: (value) =>
                          setDialogState(() => turnSettings = value),
                    ),
                    PermissionPicker(
                      value: permissionMode,
                      onChanged: (value) =>
                          setDialogState(() => permissionMode = value),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        submitLabel: 'Start',
        onCancel: () => Navigator.pop(context, false),
        onSubmit: () {
          if (form.currentState?.validate() == true) {
            Navigator.pop(context, true);
          }
        },
      ),
    );
    if (accepted == true && prompt.trim().isNotEmpty) {
      try {
        await controller.startNewTask(
          cwd: cwd.trim(),
          prompt: prompt.trim(),
          projectId: project?.id,
          model: turnSettings.model,
          effort: turnSettings.effort,
          serviceTier: turnSettings.serviceTier,
          permissionMode: permissionMode,
        );
      } catch (error) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Could not start task: $error')),
          );
        }
      }
    }
  }

  Future<void> _editProject(
    BuildContext context, [
    RemoteProject? project,
  ]) async {
    if (project?.isDirectoryGroup == true) return;
    final name = TextEditingController(text: project?.name);
    final cwd = TextEditingController(text: project?.cwd);
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(project == null ? 'Add project' : 'Edit project'),
        content: SizedBox(
          width: 460,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: name,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Project name',
                  prefixIcon: Icon(Icons.folder_copy_outlined),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: cwd,
                decoration: const InputDecoration(
                  labelText: 'Remote working directory',
                  prefixIcon: Icon(Icons.folder_outlined),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (accepted == true &&
        name.text.trim().isNotEmpty &&
        cwd.text.trim().isNotEmpty) {
      try {
        await controller.saveProject(
          projectId: project?.id,
          name: name.text,
          cwd: cwd.text,
        );
      } catch (error) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Could not sync project: $error')),
          );
        }
      }
    }
    name.dispose();
    cwd.dispose();
  }

  Future<void> _deleteProject(BuildContext context) async {
    final project = controller.selectedProject;
    if (project == null || project.isDirectoryGroup) return;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete project?'),
        content: Text(
          project.remoteId == null
              ? 'Remove ${project.name} from this app? Files and tasks are kept.'
              : 'Delete shared project ${project.name} on all connected clients? '
                  'Files and tasks are kept; tasks become unassigned.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (accepted == true) {
      try {
        await controller.deleteProject(project.id);
      } catch (error) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Could not delete project: $error')),
          );
        }
      }
    }
  }
}

enum TaskListMode { projects, tasks }

final class TaskListPaneModel {
  const TaskListPaneModel({
    required this.projects,
    required this.selectedProjectId,
    required this.projectTasks,
    required this.unassignedTasks,
    required this.connected,
    this.recentTasks = const [],
    this.initialMode = TaskListMode.projects,
    this.selectedTaskId,
    this.connectionPhase = RemoteConnectionPhase.disconnected,
    this.refreshing = false,
    this.refreshError,
    this.unassignedExpanded = false,
    this.hasMoreProjectTasks = false,
    this.hasMoreRecentTasks = false,
    this.hasMoreUnassignedTasks = false,
    this.loadingProjectPage = false,
    this.loadingRecentTasks = false,
    this.loadingUnassignedPage = false,
  });

  final List<RemoteProject> projects;
  final String? selectedProjectId;
  final String? selectedTaskId;
  final List<TaskRecord> projectTasks;
  final List<TaskRecord> recentTasks;
  final List<TaskRecord> unassignedTasks;
  final bool connected;
  final TaskListMode initialMode;
  final RemoteConnectionPhase connectionPhase;
  final bool refreshing;
  final String? refreshError;
  final bool unassignedExpanded;
  final bool hasMoreProjectTasks;
  final bool hasMoreRecentTasks;
  final bool hasMoreUnassignedTasks;
  final bool loadingProjectPage;
  final bool loadingRecentTasks;
  final bool loadingUnassignedPage;

  RemoteProject? get selectedProject {
    for (final project in projects) {
      if (project.id == selectedProjectId) return project;
    }
    return null;
  }
}

class TaskListPane extends StatefulWidget {
  const TaskListPane({
    required this.model,
    this.onRefresh,
    this.onManageTasks,
    this.onAddProject,
    this.onEditProject,
    this.onDeleteProject,
    this.onModeChanged,
    this.onProjectSelected,
    this.onNewTask,
    this.onTaskSelected,
    this.onToggleUnassigned,
    this.onLoadMoreProjectTasks,
    this.onLoadMoreRecentTasks,
    this.onLoadMoreUnassignedTasks,
    super.key,
  });

  final TaskListPaneModel model;
  final VoidCallback? onManageTasks;
  final RefreshCallback? onRefresh;
  final VoidCallback? onAddProject;
  final VoidCallback? onEditProject;
  final VoidCallback? onDeleteProject;
  final ValueChanged<TaskListMode>? onModeChanged;
  final ValueChanged<String?>? onProjectSelected;
  final ValueChanged<TaskListMode>? onNewTask;
  final ValueChanged<String>? onTaskSelected;
  final VoidCallback? onToggleUnassigned;
  final VoidCallback? onLoadMoreProjectTasks;
  final VoidCallback? onLoadMoreRecentTasks;
  final VoidCallback? onLoadMoreUnassignedTasks;

  @override
  State<TaskListPane> createState() => _TaskListPaneState();
}

class _TaskListPaneState extends State<TaskListPane> {
  final _search = TextEditingController();
  late TaskListMode _mode;
  Timer? _refreshProgressTimer;
  bool _showRefreshProgress = false;

  @override
  void initState() {
    super.initState();
    _mode = widget.model.initialMode;
    _updateRefreshProgress();
  }

  @override
  void didUpdateWidget(covariant TaskListPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.model.refreshing != widget.model.refreshing ||
        oldWidget.model.connected != widget.model.connected) {
      _updateRefreshProgress();
    }
  }

  void _updateRefreshProgress() {
    _refreshProgressTimer?.cancel();
    _showRefreshProgress = false;
    if (widget.model.connected && widget.model.refreshing) {
      _refreshProgressTimer = Timer(const Duration(milliseconds: 300), () {
        setState(() => _showRefreshProgress = true);
      });
    }
  }

  @override
  void dispose() {
    _refreshProgressTimer?.cancel();
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final model = widget.model;
    final project = model.selectedProject;
    final projectTasks = _filtered(model.projectTasks);
    final recentTasks = _filtered(model.recentTasks);
    final unassignedTasks = _filtered(model.unassignedTasks);
    final refreshError = model.refreshError;
    final showEmpty = !model.refreshing && refreshError == null;
    final canShowTasks = model.connected ||
        model.connectionPhase == RemoteConnectionPhase.reconnecting ||
        model.refreshing ||
        refreshError != null ||
        model.projects.isNotEmpty ||
        model.projectTasks.isNotEmpty ||
        model.recentTasks.isNotEmpty ||
        model.unassignedTasks.isNotEmpty;
    final refresh = widget.onRefresh;
    final list = ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        if (_mode == TaskListMode.tasks) ...[
          const WorkspaceSectionHeader(
            title: 'Recent tasks',
            subtitle: 'Newest activity first',
          ),
          if (recentTasks.isNotEmpty)
            for (final task in recentTasks)
              _TaskRow(
                task: task,
                selected: model.selectedTaskId == task.id,
                onTap: () => widget.onTaskSelected?.call(task.id),
              )
          else if (model.recentTasks.isNotEmpty)
            const WorkspaceEmptySection(message: 'No matching tasks')
          else if (model.refreshing || model.loadingRecentTasks)
            const WorkspaceEmptySection(message: 'Loading recent tasks…')
          else if (showEmpty)
            const WorkspaceEmptySection(message: 'No recent tasks'),
          if (model.hasMoreRecentTasks || model.loadingRecentTasks)
            _LoadMoreButton(
              key: const Key('load-more-recent'),
              loading: model.loadingRecentTasks,
              onPressed: model.connected ? widget.onLoadMoreRecentTasks : null,
            ),
        ] else ...[
          if (project == null) ...[
            if (model.projects.isEmpty && model.refreshing)
              const WorkspaceEmptySection(message: 'Loading projects…')
            else if (model.projects.isNotEmpty || showEmpty)
              const _NoProjectSelected(),
          ] else ...[
            WorkspaceSectionHeader(
              title: project.name,
              subtitle: project.cwd,
            ),
            if (projectTasks.isNotEmpty)
              for (final task in projectTasks)
                _TaskRow(
                  task: task,
                  selected: model.selectedTaskId == task.id,
                  onTap: () => widget.onTaskSelected?.call(task.id),
                )
            else if (model.projectTasks.isNotEmpty)
              const WorkspaceEmptySection(message: 'No matching tasks')
            else if (model.refreshing)
              const WorkspaceEmptySection(message: 'Loading project tasks…')
            else if (model.loadingProjectPage)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Center(
                  child: CircularProgressIndicator(
                    key: Key('project-head-progress'),
                  ),
                ),
              )
            else if (showEmpty)
              WorkspaceEmptySection(
                message: model.hasMoreProjectTasks
                    ? 'No tasks loaded'
                    : 'No tasks in this project',
              ),
            if (model.hasMoreProjectTasks ||
                (model.projectTasks.isNotEmpty && model.loadingProjectPage))
              _LoadMoreButton(
                key: const Key('load-more-project'),
                loading: model.loadingProjectPage,
                onPressed:
                    model.connected ? widget.onLoadMoreProjectTasks : null,
              ),
          ],
          const Divider(height: 1),
          ExpansionTile(
            key: ValueKey(model.unassignedExpanded),
            initiallyExpanded: model.unassignedExpanded,
            leading: const Icon(Icons.inbox_outlined),
            title: const Text('Unassigned'),
            subtitle: model.unassignedTasks.isNotEmpty || showEmpty
                ? Text('${model.unassignedTasks.length} recent tasks')
                : null,
            onExpansionChanged: (_) => widget.onToggleUnassigned?.call(),
            children: [
              if (unassignedTasks.isNotEmpty)
                for (final task in unassignedTasks)
                  _TaskRow(
                    task: task,
                    selected: model.selectedTaskId == task.id,
                    onTap: () => widget.onTaskSelected?.call(task.id),
                  )
              else if (model.unassignedTasks.isNotEmpty)
                const WorkspaceEmptySection(message: 'No matching tasks')
              else if (model.refreshing || model.loadingUnassignedPage)
                const WorkspaceEmptySection(
                    message: 'Loading unassigned tasks…')
              else if (showEmpty)
                const WorkspaceEmptySection(
                  message: 'No unassigned tasks in recent history',
                ),
              if (model.hasMoreUnassignedTasks || model.loadingUnassignedPage)
                _LoadMoreButton(
                  key: const Key('load-more-unassigned'),
                  loading: model.loadingUnassignedPage,
                  onPressed:
                      model.connected ? widget.onLoadMoreUnassignedTasks : null,
                ),
            ],
          ),
        ],
      ],
    );
    return WorkspacePane(
      connectionStatus: ConnectionBadge(phase: model.connectionPhase),
      newConversationLabel: 'New task',
      onNewConversation: model.connected && widget.onNewTask != null
          ? () => widget.onNewTask!(_mode)
          : null,
      conversationsLabel: 'Tasks',
      modeKey: const Key('task-list-mode'),
      showProjects: _mode == TaskListMode.projects,
      onShowProjectsChanged: (showProjects) {
        final mode = showProjects ? TaskListMode.projects : TaskListMode.tasks;
        setState(() => _mode = mode);
        widget.onModeChanged?.call(mode);
      },
      actions: [
        if (widget.onRefresh != null)
          IconButton(
            tooltip: 'Refresh tasks',
            onPressed: model.connected ? refresh : null,
            icon: const Icon(Icons.refresh),
          ),
        if (widget.onManageTasks != null)
          IconButton(
            tooltip: 'Manage tasks',
            onPressed: model.connected ? widget.onManageTasks : null,
            icon: const Icon(Icons.manage_search),
          ),
        if (widget.onAddProject != null)
          IconButton(
            tooltip: 'Add project',
            onPressed: model.connected && _mode == TaskListMode.projects
                ? widget.onAddProject
                : null,
            icon: const Icon(Icons.create_new_folder_outlined),
          ),
      ],
      projectPicker: WorkspaceProjectPicker(
        selectedId: project?.id,
        projects: model.projects.map((item) => (id: item.id, name: item.name)),
        onChanged: widget.onProjectSelected,
      ),
      projectActions: [
        if (widget.onEditProject != null && project?.isDirectoryGroup != true)
          IconButton(
            tooltip: 'Edit project',
            onPressed: model.connected && project != null
                ? widget.onEditProject
                : null,
            icon: const Icon(Icons.edit_outlined),
          ),
        if (widget.onDeleteProject != null && project?.isDirectoryGroup != true)
          IconButton(
            tooltip: 'Delete project',
            onPressed: model.connected && project != null
                ? widget.onDeleteProject
                : null,
            icon: const Icon(Icons.delete_outline),
          ),
      ],
      search: _search,
      onSearchChanged: (_) => setState(() {}),
      notices: [
        SizedBox(
          height: 2,
          child: _showRefreshProgress
              ? const LinearProgressIndicator(
                  key: Key('task-list-refresh-progress'),
                  semanticsLabel: 'Refreshing tasks',
                )
              : null,
        ),
        if (refreshError != null)
          Material(
            key: const Key('task-list-refresh-error'),
            color: Theme.of(context).colorScheme.errorContainer,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Could not refresh tasks. $refreshError',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  TextButton(
                    onPressed:
                        model.connected && !model.refreshing ? refresh : null,
                    child: const Text('Retry'),
                  ),
                ],
              ),
            ),
          ),
      ],
      body: !canShowTasks
          ? model.connectionPhase == RemoteConnectionPhase.connecting
              ? const SizedBox.shrink()
              : const _ConnectPrompt()
          : refresh == null
              ? list
              : RefreshIndicator(
                  onRefresh: refresh,
                  notificationPredicate: (notification) =>
                      model.connected &&
                      defaultScrollNotificationPredicate(notification),
                  child: list,
                ),
    );
  }

  List<TaskRecord> _filtered(List<TaskRecord> tasks) {
    final query = _search.text.trim().toLowerCase();
    if (query.isEmpty) return tasks;
    return tasks
        .where((task) =>
            task.title.toLowerCase().contains(query) ||
            task.cwd.toLowerCase().contains(query))
        .toList(growable: false);
  }
}

class _LoadMoreButton extends StatelessWidget {
  const _LoadMoreButton({
    required this.loading,
    required this.onPressed,
    super.key,
  });

  final bool loading;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: OutlinedButton(
          onPressed: loading ? null : onPressed,
          child: loading
              ? const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Load more'),
        ),
      );
}

class _NoProjectSelected extends StatelessWidget {
  const _NoProjectSelected();

  @override
  Widget build(BuildContext context) => const Padding(
        padding: EdgeInsets.all(24),
        child: Column(
          children: [
            Icon(Icons.create_new_folder_outlined, size: 36),
            SizedBox(height: 10),
            Text('Add or select a project to organize its tasks.'),
          ],
        ),
      );
}

class _TaskRow extends StatelessWidget {
  const _TaskRow({
    required this.task,
    required this.selected,
    required this.onTap,
  });

  final TaskRecord task;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => WorkspaceConversationRow(
        selected: selected,
        leading: _StatusIcon(status: task.status),
        title: task.title,
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (task.cwd.isNotEmpty)
              Text(task.cwd, maxLines: 1, overflow: TextOverflow.ellipsis),
            if (task.status == TaskStatus.running ||
                task.status == TaskStatus.queued)
              Text(
                'Active turn',
                style:
                    TextStyle(color: Theme.of(context).colorScheme.secondary),
              ),
          ],
        ),
        onTap: onTap,
      );
}

class _StatusIcon extends StatelessWidget {
  const _StatusIcon({required this.status});

  final TaskStatus status;

  @override
  Widget build(BuildContext context) {
    final color = switch (status) {
      TaskStatus.running => Theme.of(context).colorScheme.primary,
      TaskStatus.failed => Theme.of(context).colorScheme.error,
      TaskStatus.interrupted => Theme.of(context).colorScheme.secondary,
      _ => Theme.of(context).colorScheme.outline,
    };
    return WorkspaceActivityIcon(
      running: status == TaskStatus.running,
      color: color,
    );
  }
}

class _ConnectPrompt extends StatelessWidget {
  const _ConnectPrompt();

  @override
  Widget build(BuildContext context) => const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text('Connect an SSH host to load its Codex tasks.'),
        ),
      );
}
