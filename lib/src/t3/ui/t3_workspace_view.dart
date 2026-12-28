import 'dart:async';

import 'package:flutter/material.dart';

import '../../diagnostics.dart';
import '../../ui/widgets/connection_badge.dart';
import '../../ui/widgets/model_settings_button.dart';
import '../../ui/widgets/new_session_dialog.dart';
import '../../ui/widgets/workspace_navigation.dart';
import '../../ui/widgets/workspace_pane.dart';
import '../controller/t3_app_controller.dart';
import '../model/t3_server_config.dart';
import '../model/t3_shell_models.dart';
import 't3_thread_view.dart';
import 'widgets/t3_archived_threads_sheet.dart';
import 'widgets/t3_model_picker_sheet.dart';
import 'widgets/t3_project_editor_dialog.dart';
import 'widgets/t3_provider_badge.dart';
import 'widgets/t3_subagents_sheet.dart';

class T3WorkspaceView extends StatefulWidget {
  const T3WorkspaceView({
    required this.controller,
    required this.projects,
    required this.selectedProject,
    required this.onSelectedProjectChanged,
    required this.onOpenWebUi,
    this.onOpenExternalUrl,
    this.pickAttachment,
    this.readAttachmentBytes,
    super.key,
  });

  final T3AppController controller;
  final List<T3ProjectShell> projects;
  final T3ProjectShell? selectedProject;
  final ValueChanged<String> onSelectedProjectChanged;
  final Future<void> Function(String? threadId) onOpenWebUi;
  final Future<void> Function(Uri uri)? onOpenExternalUrl;
  final T3AttachmentPicker? pickAttachment;
  final T3AttachmentReader? readAttachmentBytes;

  @override
  State<T3WorkspaceView> createState() => _T3WorkspaceViewState();
}

enum _T3ListMode { projects, threads }

enum _ThreadAction {
  subagents,
  rename,
  pin,
  settle,
  markRead,
  fork,
  archive,
  delete,
}

enum _ProjectAction { create, rename, pin, archive, delete }

class _T3WorkspaceViewState extends State<T3WorkspaceView> {
  final _search = TextEditingController();
  final _expandedSubagents = <String>{};
  _T3ListMode _mode = _T3ListMode.projects;
  bool _creating = false;

  T3AppController get _controller => widget.controller;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _perform(
    String action,
    Future<void> Function() operation,
  ) async {
    try {
      await operation();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Could not $action. $error')));
      } else {
        Diagnostics.record('t3.workspaceActionFailed', {
          'action': action,
          ...Diagnostics.errorFields(error),
        });
      }
    }
  }

  Future<void> _createThread(
    T3ProjectShell project,
    List<T3Provider> providers,
  ) =>
      _perform('create thread', () async {
        final draft = await showDialog<_NewThreadDraft>(
          context: context,
          builder: (_) => _NewThreadDialog(
            providers: providers,
            initialProject: project,
            projects:
                _mode == _T3ListMode.threads ? widget.projects : [project],
          ),
        );
        if (!mounted || draft == null) return;
        widget.onSelectedProjectChanged(draft.project.id);
        setState(() => _creating = true);
        try {
          await _controller.createThread(
            projectId: draft.project.id,
            title: draft.title,
            modelSelection: draft.model.modelSelection,
            runtimeMode: draft.model.runtimeMode,
            interactionMode: draft.model.interactionMode,
          );
        } finally {
          if (mounted) setState(() => _creating = false);
        }
      });

  Future<void> _showArchivedThreads() {
    final controller = _controller;
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => T3ArchivedThreadsSheet(
        loadArchived: () async {
          // The sheet starts loading during build. The RPC notifies listeners.
          final data = await Future.microtask(controller.loadArchivedThreads);
          return T3ArchivedThreadsData(
            projects: data.projects,
            threads: data.threads,
          );
        },
        onUnarchive: (id) => controller.setThreadArchived(id, archived: false),
        onDelete: controller.deleteThread,
      ),
    );
  }

  Future<void> _createProject() => _perform('create project', () async {
        final draft = await T3ProjectEditorDialog.showCreate(context);
        if (!mounted || draft == null) return;
        final id = switch (draft.mode) {
          T3ProjectCreateMode.newFolder => await _controller.createNewProject(
              draft.title,
            ),
          T3ProjectCreateMode.existingPath => await _controller.createProject(
              title: draft.title,
              workspaceRoot: draft.workspaceRoot!,
              createWorkspaceRootIfMissing: draft.createWorkspaceRootIfMissing,
            ),
        };
        if (mounted) {
          widget.onSelectedProjectChanged(id);
          setState(() => _mode = _T3ListMode.projects);
        }
      });

  Future<void> _deleteProject(T3ProjectShell project) async {
    final shell = _controller.shellState;
    final hasThreads =
        shell.threads.values.any((thread) => thread.projectId == project.id) ||
            shell.archivedThreads.values.any(
              (thread) => thread.projectId == project.id,
            );
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete project permanently?'),
        content: Text(
          hasThreads
              ? 'Delete "${project.title}" and its threads?'
              : 'Delete "${project.title}"? This project has no threads.',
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
    if (!mounted || confirmed != true) return;
    await _controller.deleteProject(project.id, force: hasThreads);
  }

  Future<void> _projectAction(_ProjectAction action, T3ProjectShell? project) =>
      switch (action) {
        _ProjectAction.create => _createProject(),
        _ProjectAction.rename => _perform('rename project', () async {
            final title = await T3ProjectEditorDialog.showRename(
              context,
              initialTitle: project!.title,
            );
            if (!mounted || title == null || title == project.title) return;
            await _controller.updateProject(project.id, title: title);
          }),
        _ProjectAction.pin => _perform(
            project!.pinnedAt == null ? 'pin project' : 'unpin project',
            () => _controller.updateProject(
              project.id,
              pinned: project.pinnedAt == null,
            ),
          ),
        _ProjectAction.archive => _perform(
            'archive project',
            () => _controller.updateProject(project!.id, archived: true),
          ),
        _ProjectAction.delete =>
          _perform('delete project', () => _deleteProject(project!)),
      };

  Future<void> _renameThread(T3ThreadShell thread) =>
      _perform('rename thread', () async {
        final form = GlobalKey<FormState>();
        var title = thread.title;
        final newTitle = await showDialog<String>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Rename thread'),
            content: Form(
              key: form,
              child: TextFormField(
                autofocus: true,
                initialValue: title,
                decoration: const InputDecoration(labelText: 'Title'),
                onChanged: (value) => title = value,
                validator: (value) =>
                    value!.trim().isEmpty ? 'Enter a title' : null,
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () {
                  if (form.currentState!.validate()) {
                    Navigator.pop(context, title.trim());
                  }
                },
                child: const Text('Save'),
              ),
            ],
          ),
        );
        if (!mounted || newTitle == null || newTitle == thread.title) return;
        await _controller.renameThread(thread.id, newTitle);
      });

  Future<void> _threadAction(_ThreadAction action, T3ThreadShell thread) {
    final hasUnread = thread.unread || thread.hasUnreadFailure;
    return switch (action) {
      _ThreadAction.subagents => showModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          builder: (_) => T3SubagentsSheet(
            initialSubagents: [
              for (final child
                  in _controller.activeSubagentsForParent(thread.id))
                T3SubagentSummary(
                  threadId: child.id,
                  title: child.title,
                  status: child.activeRunStatus?.wire ?? 'idle',
                  isActive: child.activeRunStatus != null,
                  providerInstanceId: child.providerInstanceId,
                  model: child.modelSelection.model,
                  updatedAt: child.updatedAt,
                ),
            ],
            activeThreadId: _controller.activeThreadId,
            loadSubagents: () => _controller.loadSubagentsForThread(thread.id),
            onSelectThread: _controller.selectThread,
          ),
        ),
      _ThreadAction.rename => _renameThread(thread),
      _ThreadAction.pin => _perform(
          thread.pinnedAt == null ? 'pin thread' : 'unpin thread',
          () => _controller.setThreadPinned(
            thread.id,
            pinned: thread.pinnedAt == null,
          ),
        ),
      _ThreadAction.settle => _perform(
          thread.settledAt == null ? 'settle thread' : 'unsettle thread',
          () => _controller.setThreadSettled(
            thread.id,
            settled: thread.settledAt == null,
          ),
        ),
      _ThreadAction.markRead => _perform(
          hasUnread ? 'mark thread read' : 'mark thread unread',
          () => hasUnread
              ? _controller.markThreadVisited(thread.id)
              : _controller.markThreadUnread(thread.id),
        ),
      _ThreadAction.fork => _perform('fork thread', () async {
          await _controller.forkThread(thread.id);
        }),
      _ThreadAction.delete => _perform('delete thread', () async {
          final confirmed =
              await confirmT3ThreadDeletion(context, thread.title);
          if (mounted && confirmed) await _controller.deleteThread(thread.id);
        }),
      _ThreadAction.archive => _perform(
          'archive thread',
          () => _controller.setThreadArchived(thread.id, archived: true),
        ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final wide = isWideWorkspace(context);
    final threadId = _controller.activeThreadId;
    final thread = threadId == null ? null : _controller.threadById(threadId);
    void navigateBack() => unawaited(
          _perform(
              'return to parent thread', _controller.navigateBackFromThread),
        );

    return SafeArea(
      child: Row(
        children: [
          if (wide)
            SizedBox(width: 360, child: _workspacePane())
          else if (threadId == null)
            Expanded(child: _workspacePane()),
          if (wide) const VerticalDivider(width: 1),
          if (threadId != null)
            Expanded(
              key: ValueKey(threadId),
              child: PopScope(
                canPop: wide && !_controller.canNavigateToParent,
                onPopInvokedWithResult: (didPop, _) {
                  if (!didPop) navigateBack();
                },
                child: Column(
                  children: [
                    if (!wide) ..._notices(),
                    Expanded(
                      child: T3ThreadView(
                        controller: _controller,
                        threadId: threadId,
                        thread: thread,
                        onBack: wide ? null : navigateBack,
                        onOpenWebUi: () => widget.onOpenWebUi(threadId),
                        onOpenExternalUrl: widget.onOpenExternalUrl,
                        pickAttachment: widget.pickAttachment,
                        readAttachmentBytes: widget.readAttachmentBytes,
                      ),
                    ),
                  ],
                ),
              ),
            )
          else if (wide)
            const Expanded(
              child: WorkspaceNoConversationSelected(label: 'Select a thread'),
            ),
        ],
      ),
    );
  }

  List<Widget> _notices() {
    final theme = Theme.of(context);
    final error = _controller.lastError;

    return [
      if (_controller.workspaceSaveError case final saveError?)
        ListTile(
          tileColor: theme.colorScheme.errorContainer,
          title: Text('Could not save workspace preferences. $saveError'),
        ),
      if (_controller.phase == T3ConnectionPhase.reconnecting)
        ListTile(
          tileColor: theme.colorScheme.secondaryContainer,
          leading: const SizedBox.square(
            dimension: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          title: const Text('Reconnecting to T3…'),
          subtitle: Text(
            error?.message ?? _controller.selectedHost!.label,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        )
      else if (error != null)
        ListTile(
          tileColor: theme.colorScheme.errorContainer,
          title: const Text('Connection failed'),
          subtitle: Text(
            error.message,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      if (_controller.isConnected && _controller.isShellStale)
        ListTile(
          tileColor: theme.colorScheme.secondaryContainer,
          title: Text(
            _controller.shellState.snapshotSequence < 0
                ? 'Could not load projects and threads'
                : 'Project and thread lists are out of date',
          ),
          trailing: TextButton(
            onPressed:
                _controller.isRefreshingShell ? null : _controller.retryShell,
            child: Text(_controller.isRefreshingShell ? 'Retrying…' : 'Retry'),
          ),
        ),
    ];
  }

  Widget _workspacePane() {
    final config = _controller.serverConfig;
    final project = widget.selectedProject;
    final providersById = {
      for (final provider in config?.providers ?? const <T3Provider>[])
        provider.instanceId: provider,
    };
    final providers = [
      for (final provider in providersById.values)
        if (provider.enabled &&
            provider.installed &&
            provider.models.isNotEmpty)
          provider,
    ];
    final connected = _controller.isConnected;
    final showRecent = _mode == _T3ListMode.threads;
    final threads = showRecent
        ? _controller.recentThreads
        : project == null
            ? const <T3ThreadShell>[]
            : _controller.threadsForProject(project.id);
    final query = _search.text.trim().toLowerCase();
    final matches = query.isEmpty
        ? threads
        : threads.where((thread) {
            final provider = providersById[thread.providerInstanceId];
            final model = provider?.models
                .where((model) => model.slug == thread.modelSelection.model)
                .firstOrNull;
            return [
              thread.title,
              thread.modelSelection.model,
              model?.name,
              thread.providerInstanceId,
              provider?.displayName,
              provider?.driver,
              thread.branch,
              _controller.projectById(thread.projectId)?.title,
            ].whereType<String>().any(
                  (text) => text.toLowerCase().contains(query),
                );
          }).toList();

    final threadList = _threadList(
      showRecent,
      project,
      matches,
      query.isNotEmpty,
      providersById,
    );
    return WorkspacePane(
      connectionStatus: _connectionStatus(config),
      newConversationLabel: 'New thread',
      onNewConversation:
          connected && !_creating && project != null && providers.isNotEmpty
              ? () => _createThread(project, providers)
              : null,
      conversationsLabel: 'Threads',
      showProjects: !showRecent,
      onShowProjectsChanged: (showProjects) => setState(() {
        _mode = showProjects ? _T3ListMode.projects : _T3ListMode.threads;
      }),
      actions: [
        if (connected) ...[
          IconButton(
            tooltip: 'Archived threads',
            icon: const Icon(Icons.archive_outlined),
            onPressed: _showArchivedThreads,
          ),
          PopupMenuButton<_ProjectAction>(
            tooltip: 'Project actions',
            icon: const Icon(Icons.create_new_folder_outlined),
            onSelected: (action) => _projectAction(action, project),
            itemBuilder: (_) => [
              const PopupMenuItem(
                value: _ProjectAction.create,
                child: Text('New project'),
              ),
              if (project != null) ...[
                const PopupMenuItem(
                  value: _ProjectAction.rename,
                  child: Text('Rename project'),
                ),
                PopupMenuItem(
                  value: _ProjectAction.pin,
                  child: Text(
                    project.pinnedAt == null ? 'Pin project' : 'Unpin project',
                  ),
                ),
                const PopupMenuItem(
                  value: _ProjectAction.archive,
                  child: Text('Archive project'),
                ),
                const PopupMenuItem(
                  value: _ProjectAction.delete,
                  child: Text('Delete project'),
                ),
              ],
            ],
          ),
        ],
        IconButton(
          tooltip: 'Open T3 Web UI',
          icon: const Icon(Icons.open_in_new),
          onPressed: connected ? () => widget.onOpenWebUi(null) : null,
        ),
      ],
      projectPicker: WorkspaceProjectPicker(
        selectedId: project?.id,
        projects: _projectChoices(widget.projects),
        onChanged: _creating
            ? null
            : (id) {
                if (id != null) widget.onSelectedProjectChanged(id);
              },
      ),
      search: _search,
      onSearchChanged: (_) => setState(() {}),
      notices: _notices(),
      body: !connected &&
              _controller.phase != T3ConnectionPhase.reconnecting &&
              widget.projects.isEmpty &&
              _controller.shellState.threads.isEmpty
          ? const WorkspaceEmptySection(
              message: 'Connect an SSH host to load T3 threads.',
            )
          : connected
              ? RefreshIndicator(
                  onRefresh: () =>
                      _perform('refresh threads', _controller.refreshShell),
                  child: threadList,
                )
              : threadList,
    );
  }

  Widget _connectionStatus(T3ServerConfig? config) {
    final theme = Theme.of(context);
    final (label, color) = switch (_controller.phase) {
      T3ConnectionPhase.connected => (
          'Connected · ${config!.environmentLabel}',
          theme.colorScheme.primary,
        ),
      T3ConnectionPhase.reconnecting => (
          'Reconnecting…',
          theme.colorScheme.tertiary,
        ),
      T3ConnectionPhase.connecting => (
          'Connecting…',
          theme.colorScheme.tertiary,
        ),
      T3ConnectionPhase.disconnected => (
          'Disconnected',
          theme.colorScheme.outline,
        ),
    };
    final status = WorkspaceConnectionStatus(label: label, color: color);
    return config == null
        ? status
        : Tooltip(message: 'T3 ${config.serverVersion}', child: status);
  }

  Widget _threadList(
    bool showRecent,
    T3ProjectShell? project,
    List<T3ThreadShell> threads,
    bool searching,
    Map<String, T3Provider> providers,
  ) {
    if (_controller.isShellStale &&
        _controller.shellState.snapshotSequence < 0) {
      return ListView(physics: const AlwaysScrollableScrollPhysics());
    }
    if (!showRecent && project == null) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          ListTile(
            title: Text(
              _controller.shellState.isSynchronized
                  ? 'No projects'
                  : 'Loading projects…',
            ),
          ),
        ],
      );
    }

    return ListView.builder(
      physics: const AlwaysScrollableScrollPhysics(),
      itemCount: threads.isEmpty ? 2 : threads.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) {
          return WorkspaceSectionHeader(
            title: showRecent ? 'Recent threads' : project!.title,
            subtitle:
                showRecent ? 'Newest activity first' : project!.workspaceRoot,
          );
        }
        if (threads.isEmpty) {
          return WorkspaceEmptySection(
            message: searching
                ? 'No matching threads'
                : showRecent
                    ? 'No recent threads'
                    : 'No threads in this project',
          );
        }
        final thread = threads[index - 1];
        final provider = providers[thread.providerInstanceId];
        final canOpen = _controller.isConnected && !_creating;
        final subagents = _controller.activeSubagentsForParent(thread.id);
        final expanded = _expandedSubagents.contains(thread.id);
        return Column(
          key: ValueKey(thread.id),
          children: [
            _ThreadRow(
              thread: thread,
              providerLabel: provider == null
                  ? null
                  : t3AgentLabel(provider, providers.values),
              projectTitle: showRecent
                  ? _controller.projectById(thread.projectId)?.title
                  : null,
              selected: thread.id == _controller.activeThreadId,
              onTap: canOpen
                  ? () => _perform(
                        'open thread',
                        () => _controller.selectThread(thread.id),
                      )
                  : null,
              onAction: _controller.isConnected
                  ? (action) => _threadAction(action, thread)
                  : null,
            ),
            if (subagents.isNotEmpty)
              _SubagentGroupToggle(
                key: ValueKey(('t3-subagent-toggle', thread.id)),
                subagents: subagents,
                expanded: expanded,
                onTap: () => setState(() {
                  if (!_expandedSubagents.remove(thread.id)) {
                    _expandedSubagents.add(thread.id);
                  }
                }),
              ),
            if (expanded && subagents.isNotEmpty)
              _SubagentChildViewport(
                key: ValueKey(('t3-subagent-viewport', thread.id)),
                subagents: subagents,
                activeThreadId: _controller.activeThreadId,
                onTapChild: canOpen
                    ? (child) => _perform(
                          'open subagent',
                          () => _controller.selectThread(child.id),
                        )
                    : null,
              ),
          ],
        );
      },
    );
  }
}

Iterable<({String id, String name})> _projectChoices(
  List<T3ProjectShell> projects,
) =>
    projects.map((project) => (id: project.id, name: project.title));

({Widget icon, String? label, Color color}) _threadStatusPresentation(
  T3ThreadDisplayStatus status,
  ColorScheme colors,
) {
  final brightness = colors.brightness;
  final successColor = brightness == Brightness.dark
      ? const Color(0xFF4ADE80)
      : const Color(0xFF16A34A);
  final warningColor = brightness == Brightness.dark
      ? const Color(0xFFFBBF24)
      : const Color(0xFFD97706);
  final (icon, label, color) = switch (status) {
    T3ThreadDisplayStatus.approval => (
        Icons.gpp_maybe_outlined,
        'Approval',
        warningColor
      ),
    T3ThreadDisplayStatus.input => (
        Icons.help_outline,
        'Input',
        colors.tertiary
      ),
    T3ThreadDisplayStatus.waiting => (
        Icons.hourglass_empty,
        'Waiting',
        colors.outline
      ),
    T3ThreadDisplayStatus.preparing => (null, 'Setting up', colors.primary),
    T3ThreadDisplayStatus.working => (null, 'Working', colors.primary),
    T3ThreadDisplayStatus.limited => (
        Icons.warning_amber_outlined,
        'Limited',
        warningColor
      ),
    T3ThreadDisplayStatus.failed => (
        Icons.error_outline,
        'Failed',
        colors.error
      ),
    T3ThreadDisplayStatus.done => (Icons.check_circle, 'Done', successColor),
    T3ThreadDisplayStatus.idle => (null, null, colors.outline),
  };
  return (
    icon: icon == null
        ? WorkspaceActivityIcon(
            running: status != T3ThreadDisplayStatus.idle,
            color: color,
          )
        : SizedBox.square(
            dimension: 24,
            child: Icon(icon, size: 18, color: color),
          ),
    label: label,
    color: color,
  );
}

class _ThreadRow extends StatelessWidget {
  const _ThreadRow({
    required this.thread,
    required this.providerLabel,
    required this.projectTitle,
    required this.selected,
    required this.onTap,
    required this.onAction,
  });

  final T3ThreadShell thread;
  final String? providerLabel;
  final String? projectTitle;
  final bool selected;
  final VoidCallback? onTap;
  final ValueChanged<_ThreadAction>? onAction;

  @override
  Widget build(BuildContext context) {
    final hasUnread = thread.unread || thread.hasUnreadFailure;
    final pinned = thread.pinnedAt != null;
    final pending = thread.pendingRequestCount;
    final colors = Theme.of(context).colorScheme;
    final displayStatus = thread.displayStatus;
    final status = _threadStatusPresentation(displayStatus, colors);
    final done = displayStatus == T3ThreadDisplayStatus.done;
    final label = status.label;
    final statusLabel = label == null
        ? null
        : Text(
            label,
            style: TextStyle(
              color: status.color,
              fontWeight: done ? FontWeight.w600 : null,
            ),
          );
    return WorkspaceConversationRow(
      selected: selected,
      onTap: onTap,
      leading: status.icon,
      title: thread.title,
      subtitle: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 6,
        runSpacing: 2,
        children: [
          if (thread.settledAt != null)
            const Tooltip(
              message: 'Settled',
              child: Icon(Icons.check_circle_outline, size: 16),
            ),
          T3ProviderBadge(
            providerInstanceId: thread.providerInstanceId,
            label: providerLabel,
          ),
          Text(
            thread.modelSelection.model,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          if (projectTitle case final title?)
            Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
          if (statusLabel != null)
            done ? Tooltip(message: 'Unread', child: statusLabel) : statusLabel,
          if (pending > 0)
            Tooltip(
              message: '$pending pending request${pending == 1 ? '' : 's'}',
              child: Badge(label: Text('$pending')),
            ),
          if (pinned)
            const Tooltip(
              message: 'Pinned',
              child: Icon(Icons.push_pin, size: 16),
            ),
        ],
      ),
      trailing: PopupMenuButton<_ThreadAction>(
        tooltip: 'Thread actions',
        enabled: onAction != null,
        onSelected: onAction,
        itemBuilder: (_) => [
          const PopupMenuItem(
            value: _ThreadAction.subagents,
            child: Text('Subagents'),
          ),
          const PopupMenuItem(
            value: _ThreadAction.rename,
            child: Text('Rename'),
          ),
          PopupMenuItem(
            value: _ThreadAction.pin,
            child: Text(pinned ? 'Unpin' : 'Pin'),
          ),
          PopupMenuItem(
            value: _ThreadAction.settle,
            child: Text(thread.settledAt == null ? 'Settle' : 'Unsettle'),
          ),
          PopupMenuItem(
            value: _ThreadAction.markRead,
            child: Text(hasUnread ? 'Mark read' : 'Mark unread'),
          ),
          const PopupMenuItem(value: _ThreadAction.fork, child: Text('Fork')),
          const PopupMenuItem(
            value: _ThreadAction.archive,
            child: Text('Archive'),
          ),
          const PopupMenuItem(
            value: _ThreadAction.delete,
            child: Text('Delete'),
          ),
        ],
      ),
    );
  }
}

class _SubagentGroupToggle extends StatelessWidget {
  const _SubagentGroupToggle({
    required this.subagents,
    required this.expanded,
    required this.onTap,
    super.key,
  });

  final List<T3ThreadShell> subagents;
  final bool expanded;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final count = subagents.length;
    final running = subagents.where((s) => s.activeRunStatus != null).length;
    final Widget statusIcon;
    if (subagents
        .any((s) => s.displayStatus == T3ThreadDisplayStatus.approval)) {
      statusIcon =
          _threadStatusPresentation(T3ThreadDisplayStatus.approval, colors)
              .icon;
    } else if (subagents.any(
      (s) => s.displayStatus == T3ThreadDisplayStatus.input,
    )) {
      statusIcon =
          _threadStatusPresentation(T3ThreadDisplayStatus.input, colors).icon;
    } else if (running > 0) {
      statusIcon = WorkspaceActivityIcon(running: true, color: colors.primary);
    } else {
      statusIcon = Icon(Icons.hub_outlined, size: 16, color: colors.outline);
    }
    final label = '$count ${count == 1 ? 'subagent' : 'subagents'}';
    return Padding(
      padding: const EdgeInsets.only(left: 28),
      child: ListTile(
        dense: true,
        visualDensity: VisualDensity.compact,
        onTap: onTap,
        leading: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 6,
          children: [
            Icon(
              expanded ? Icons.expand_less : Icons.expand_more,
              size: 18,
              color: colors.outline,
            ),
            statusIcon,
          ],
        ),
        title: Text(running > 0 ? '$label · $running running' : label),
      ),
    );
  }
}

class _SubagentChildViewport extends StatefulWidget {
  const _SubagentChildViewport({
    required this.subagents,
    required this.activeThreadId,
    required this.onTapChild,
    super.key,
  });

  final List<T3ThreadShell> subagents;
  final String? activeThreadId;
  final ValueChanged<T3ThreadShell>? onTapChild;

  @override
  State<_SubagentChildViewport> createState() => _SubagentChildViewportState();
}

class _SubagentChildViewportState extends State<_SubagentChildViewport> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final available =
        media.size.height - media.viewInsets.bottom - media.padding.vertical;
    final maxHeight = (available * 0.35).clamp(120.0, 260.0).toDouble();
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: NotificationListener<ScrollNotification>(
        onNotification: (_) => true,
        child: Scrollbar(
          controller: _scroll,
          thumbVisibility: widget.subagents.length > 4,
          child: ListView.builder(
            controller: _scroll,
            primary: false,
            shrinkWrap: true,
            padding: const EdgeInsets.only(right: 8),
            itemCount: widget.subagents.length,
            itemBuilder: (context, index) {
              final child = widget.subagents[index];
              return _SubagentChildRow(
                key: ValueKey(child.id),
                child: child,
                selected: child.id == widget.activeThreadId,
                onTap: widget.onTapChild == null
                    ? null
                    : () => widget.onTapChild!(child),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _SubagentChildRow extends StatelessWidget {
  const _SubagentChildRow({
    required this.child,
    required this.selected,
    required this.onTap,
    super.key,
  });

  final T3ThreadShell child;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final status = _threadStatusPresentation(child.displayStatus, colors);
    return Padding(
      padding: const EdgeInsets.only(left: 28),
      child: ListTile(
        dense: true,
        selected: selected,
        selectedTileColor: colors.secondaryContainer,
        onTap: onTap,
        leading: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 6,
          children: [
            Icon(
              Icons.subdirectory_arrow_right,
              size: 16,
              color: colors.outline,
            ),
            status.icon,
          ],
        ),
        title: Text(child.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing: T3ProviderBadge(providerInstanceId: child.providerInstanceId),
      ),
    );
  }
}

typedef _NewThreadDraft = ({
  String title,
  T3ModelPickerResult model,
  T3ProjectShell project,
});

class _NewThreadDialog extends StatefulWidget {
  const _NewThreadDialog({
    required this.providers,
    required this.initialProject,
    required this.projects,
  });

  final List<T3Provider> providers;
  final T3ProjectShell initialProject;
  final List<T3ProjectShell> projects;

  @override
  State<_NewThreadDialog> createState() => _NewThreadDialogState();
}

class _NewThreadDialogState extends State<_NewThreadDialog> {
  String _title = '';
  late T3ProjectShell _project = widget.initialProject;
  late T3ModelPickerResult _model = _initialModel();

  T3ModelPickerResult _initialModel() {
    final selection = _project.defaultModelSelection;
    final matchingProvider = widget.providers
        .where((p) => p.instanceId == selection?.instanceId)
        .firstOrNull;
    final provider = matchingProvider ?? widget.providers.first;
    return T3ModelPickerResult(
      modelSelection: selection ??
          T3ModelSelection(
            instanceId: provider.instanceId,
            model: (provider.models.where((m) => m.isDefault).firstOrNull ??
                    provider.models.first)
                .slug,
          ),
      runtimeMode: provider.supportedRuntimeModes.firstOrNull ??
          T3RuntimeMode.approvalRequired,
      interactionMode: T3InteractionMode.defaultMode,
    );
  }

  Future<void> _pickModel() async {
    FocusScope.of(context).unfocus();
    final model = await showModalBottomSheet<T3ModelPickerResult>(
      context: context,
      isScrollControlled: true,
      builder: (_) => T3ModelPickerSheet(
        providers: widget.providers,
        currentSelection: _model.modelSelection,
        currentRuntimeMode: _model.runtimeMode,
        currentInteractionMode: _model.interactionMode,
      ),
    );
    if (!mounted || model == null) return;
    setState(() => _model = model);
  }

  @override
  Widget build(BuildContext context) {
    final selection = _model.modelSelection;
    final provider = widget.providers
        .where((candidate) => candidate.instanceId == selection.instanceId)
        .firstOrNull;
    final model = provider?.models
        .where((candidate) => candidate.slug == selection.model)
        .firstOrNull;
    final agentName = provider == null
        ? selection.instanceId
        : t3AgentLabel(provider, widget.providers);

    return NewSessionDialog(
      title: 'New thread',
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        spacing: 12,
        children: [
          if (widget.projects.length > 1)
            WorkspaceProjectPicker(
              selectedId: _project.id,
              projects: _projectChoices(widget.projects),
              onChanged: (id) => setState(() {
                _project = widget.projects.firstWhere((p) => p.id == id);
                _model = _initialModel();
              }),
            )
          else
            SessionProjectSummary(
              name: _project.title,
              path: _project.workspaceRoot,
            ),
          ModelSettingsButton(
            agentLabel: 'Agent · $agentName',
            label: 'Model · ${model?.name ?? selection.model}',
            onPressed: _pickModel,
          ),
          if (model == null)
            const Text('Selection unavailable. Choose an agent and model.'),
          TextField(
            decoration: const InputDecoration(labelText: 'Title'),
            onChanged: (title) => setState(() => _title = title.trim()),
          ),
        ],
      ),
      submitLabel: 'Create',
      onCancel: () => Navigator.pop(context),
      onSubmit: _title.isEmpty || model == null
          ? null
          : () => Navigator.pop(context, (
                title: _title,
                model: _model,
                project: _project,
              )),
    );
  }
}
