import 'package:flutter/material.dart';

import '../../diagnostics.dart';
import '../controller/t3_app_controller.dart';
import '../model/t3_server_config.dart';
import '../model/t3_shell_models.dart';
import 't3_thread_view.dart';
import 'widgets/t3_model_picker_sheet.dart';
import 'widgets/t3_provider_badge.dart';

class T3WorkspaceView extends StatefulWidget {
  const T3WorkspaceView({
    required this.controller,
    required this.projects,
    required this.selectedProject,
    required this.onSelectedProjectChanged,
    required this.onOpenWebUi,
    this.pickAttachment,
    this.readAttachmentBytes,
    super.key,
  });

  final T3AppController controller;
  final List<T3ProjectShell> projects;
  final T3ProjectShell? selectedProject;
  final ValueChanged<String> onSelectedProjectChanged;
  final Future<void> Function(String? threadId) onOpenWebUi;
  final T3AttachmentPicker? pickAttachment;
  final T3AttachmentReader? readAttachmentBytes;

  @override
  State<T3WorkspaceView> createState() => _T3WorkspaceViewState();
}

enum _T3ListMode { projects, threads }

enum _ThreadAction { rename, pin, archive }

class _T3WorkspaceViewState extends State<T3WorkspaceView> {
  final _search = TextEditingController();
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

  Future<void> _threadAction(_ThreadAction action, T3ThreadShell thread) =>
      switch (action) {
        _ThreadAction.rename => _renameThread(thread),
        _ThreadAction.pin => _perform(
            thread.pinnedAt == null ? 'pin thread' : 'unpin thread',
            () => _controller.setThreadPinned(
              thread.id,
              pinned: thread.pinnedAt == null,
            ),
          ),
        _ThreadAction.archive => _perform(
            'archive thread',
            () => _controller.setThreadArchived(thread.id, archived: true),
          ),
      };

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 800;
    final threadId = _controller.activeThreadId;
    final thread = _controller.activeThreadState.projection?.thread ??
        _controller.shellState.threads[threadId];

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
                canPop: wide,
                onPopInvokedWithResult: (didPop, _) {
                  if (!didPop && !wide) _controller.clearActiveThread();
                },
                child: Column(
                  children: [
                    if (!wide) ..._notices(),
                    Expanded(
                      child: T3ThreadView(
                        controller: _controller,
                        threadId: threadId,
                        thread: thread,
                        onBack: wide ? null : _controller.clearActiveThread,
                        onOpenWebUi: () => widget.onOpenWebUi(threadId),
                        pickAttachment: widget.pickAttachment,
                        readAttachmentBytes: widget.readAttachmentBytes,
                      ),
                    ),
                  ],
                ),
              ),
            )
          else if (wide)
            const Expanded(child: Center(child: Text('Select a thread'))),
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
    ];
  }

  Widget _workspacePane() {
    final config = _controller.serverConfig;
    final project = widget.selectedProject;
    final providers = [
      for (final provider in config?.providers ?? const <T3Provider>[])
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
            final provider = config?.providers
                .where((p) => p.instanceId == thread.providerInstanceId)
                .firstOrNull;
            return [
              thread.title,
              thread.modelSelection.model,
              thread.providerInstanceId,
              provider?.displayName,
              provider?.driver,
              thread.branch,
              _controller.projectById(thread.projectId)?.title,
            ].whereType<String>().any(
                  (text) => text.toLowerCase().contains(query),
                );
          }).toList();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 8, 10),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Workspace',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 3),
                    _connectionStatus(config),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Open T3 Web UI',
                icon: const Icon(Icons.open_in_new),
                onPressed: connected ? () => widget.onOpenWebUi(null) : null,
              ),
              IconButton.filled(
                tooltip: 'New thread',
                icon: const Icon(Icons.add),
                onPressed: connected &&
                        !_creating &&
                        project != null &&
                        providers.isNotEmpty
                    ? () => _createThread(project, providers)
                    : null,
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
          child: SizedBox(
            width: double.infinity,
            child: SegmentedButton<_T3ListMode>(
              segments: const [
                ButtonSegment(
                  value: _T3ListMode.projects,
                  icon: Icon(Icons.folder_outlined),
                  label: Text('Projects'),
                ),
                ButtonSegment(
                  value: _T3ListMode.threads,
                  icon: Icon(Icons.history),
                  label: Text('Threads'),
                ),
              ],
              selected: {_mode},
              onSelectionChanged: (selection) =>
                  setState(() => _mode = selection.single),
            ),
          ),
        ),
        if (!showRecent)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
            child: _ProjectPicker(
              projects: widget.projects,
              project: project,
              onChanged: _creating ? null : widget.onSelectedProjectChanged,
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
          child: TextField(
            controller: _search,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              hintText: 'Search threads',
              prefixIcon: Icon(Icons.search),
            ),
          ),
        ),
        const Divider(height: 1),
        ..._notices(),
        Expanded(
          child: !connected &&
                  _controller.phase != T3ConnectionPhase.reconnecting &&
                  widget.projects.isEmpty &&
                  _controller.shellState.threads.isEmpty
              ? const Center(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Text('Connect an SSH host to load T3 threads.'),
                  ),
                )
              : _threadList(showRecent, project, matches, query.isNotEmpty),
        ),
      ],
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
          theme.colorScheme.secondary,
        ),
      T3ConnectionPhase.connecting => (
          'Connecting…',
          theme.colorScheme.secondary,
        ),
      T3ConnectionPhase.disconnected => (
          'Disconnected',
          theme.colorScheme.outline,
        ),
    };
    final status = Row(
      children: [
        Icon(Icons.circle, color: color, size: 8),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            label,
            style: theme.textTheme.bodySmall,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
    return config == null
        ? status
        : Tooltip(message: 'T3 ${config.serverVersion}', child: status);
  }

  Widget _threadList(
    bool showRecent,
    T3ProjectShell? project,
    List<T3ThreadShell> threads,
    bool searching,
  ) {
    if (!showRecent && project == null) {
      return ListView(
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
      itemCount: threads.isEmpty ? 2 : threads.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) {
          return ListTile(
            title: Text(
              showRecent ? 'Recent threads' : project!.title,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            subtitle: Text(
              showRecent ? 'Newest activity first' : project!.workspaceRoot,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          );
        }
        if (threads.isEmpty) {
          return Padding(
            padding: const EdgeInsets.all(24),
            child: Center(
              child: Text(
                searching
                    ? 'No matching threads'
                    : showRecent
                        ? 'No recent threads'
                        : 'No threads in this project',
              ),
            ),
          );
        }
        final thread = threads[index - 1];
        return _ThreadRow(
          key: ValueKey(thread.id),
          thread: thread,
          projectTitle: showRecent
              ? _controller.projectById(thread.projectId)?.title
              : null,
          selected: thread.id == _controller.activeThreadId,
          onTap: _controller.isConnected && !_creating
              ? () => _perform(
                    'open thread',
                    () => _controller.selectThread(thread.id),
                  )
              : null,
          onAction: _controller.isConnected
              ? (action) => _threadAction(action, thread)
              : null,
        );
      },
    );
  }
}

class _ProjectPicker extends StatelessWidget {
  const _ProjectPicker({
    required this.projects,
    required this.project,
    required this.onChanged,
  });

  final List<T3ProjectShell> projects;
  final T3ProjectShell? project;
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context) => DropdownButtonFormField<String>(
        key: ValueKey(project?.id),
        isExpanded: true,
        initialValue: project?.id,
        decoration: const InputDecoration(
          labelText: 'Project',
          prefixIcon: Icon(Icons.folder_outlined),
        ),
        hint: const Text(
          'No project selected',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        items: [
          for (final project in projects)
            DropdownMenuItem(
              value: project.id,
              child: Text(
                project.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
        onChanged: onChanged == null ? null : (id) => onChanged!(id!),
      );
}

class _ThreadRow extends StatelessWidget {
  const _ThreadRow({
    required this.thread,
    required this.projectTitle,
    required this.selected,
    required this.onTap,
    required this.onAction,
    super.key,
  });

  final T3ThreadShell thread;
  final String? projectTitle;
  final bool selected;
  final VoidCallback? onTap;
  final ValueChanged<_ThreadAction>? onAction;

  @override
  Widget build(BuildContext context) {
    final running = thread.activeRunStatus != null;
    final pinned = thread.pinnedAt != null;
    final pending = thread.pendingRequestCount;
    final colors = Theme.of(context).colorScheme;

    return ListTile(
      selected: selected,
      onTap: onTap,
      leading: SizedBox.square(
        dimension: 24,
        child: running
            ? const Tooltip(
                message: 'Active run',
                child: CircularProgressIndicator(strokeWidth: 2.5),
              )
            : Icon(Icons.circle_outlined, size: 20, color: colors.outline),
      ),
      title: Text(thread.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 6,
        runSpacing: 2,
        children: [
          T3ProviderBadge(providerInstanceId: thread.providerInstanceId),
          Text(
            thread.modelSelection.model,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          if (projectTitle case final title?)
            Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
          if (running)
            Text('Active run', style: TextStyle(color: colors.secondary)),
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
            value: _ThreadAction.rename,
            child: Text('Rename'),
          ),
          PopupMenuItem(
            value: _ThreadAction.pin,
            child: Text(pinned ? 'Unpin' : 'Pin'),
          ),
          const PopupMenuItem(
            value: _ThreadAction.archive,
            child: Text('Archive'),
          ),
        ],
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
      modelSelection: selection != null &&
              matchingProvider != null &&
              provider.models.any((m) => m.slug == selection.model)
          ? selection
          : T3ModelSelection(
              instanceId: provider.instanceId,
              model: provider.models.first.slug,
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
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('New thread'),
        scrollable: true,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          spacing: 12,
          children: [
            if (widget.projects.length > 1)
              _ProjectPicker(
                projects: widget.projects,
                project: _project,
                onChanged: (id) => setState(() {
                  _project = widget.projects.firstWhere((p) => p.id == id);
                  _model = _initialModel();
                }),
              ),
            TextField(
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Title'),
              onChanged: (title) => setState(() => _title = title.trim()),
            ),
            OutlinedButton.icon(
              onPressed: _pickModel,
              icon: const Icon(Icons.tune),
              label: Text('Model · ${_model.modelSelection.model}'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: _title.isEmpty
                ? null
                : () => Navigator.pop(context, (
                      title: _title,
                      model: _model,
                      project: _project,
                    )),
            child: const Text('Create'),
          ),
        ],
      );
}
