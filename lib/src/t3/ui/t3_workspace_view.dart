import 'package:flutter/material.dart';

import '../../ports/port_forward.dart';
import '../../ui/widgets/remote_file_actions.dart';
import '../../ui/widgets/remote_port_link_scope.dart';
import '../controller/t3_app_controller.dart';
import '../model/t3_server_config.dart';
import '../model/t3_shell_models.dart';
import 't3_thread_view.dart';
import 'widgets/t3_downloads_sheet.dart';
import 'widgets/t3_model_picker_sheet.dart';
import 'widgets/t3_port_forwards_sheet.dart';
import 'widgets/t3_provider_badge.dart';

class T3WorkspaceView extends StatefulWidget {
  const T3WorkspaceView({
    required this.controller,
    required this.onOpenWebUi,
    required this.onOpenUrl,
    this.pickAttachment,
    this.readAttachmentBytes,
    super.key,
  });

  final T3AppController controller;
  final Future<void> Function(String? threadId) onOpenWebUi;
  final Future<void> Function(Uri) onOpenUrl;
  final T3AttachmentPicker? pickAttachment;
  final T3AttachmentReader? readAttachmentBytes;

  @override
  State<T3WorkspaceView> createState() => _T3WorkspaceViewState();
}

enum _ThreadAction { rename, pin, archive }

class _T3WorkspaceViewState extends State<T3WorkspaceView> {
  late T3ServerConfig? _config = widget.controller.serverConfig;
  String? _projectId;
  bool _showThreadOnPhone = false;
  bool _creating = false;

  T3AppController get _controller => widget.controller;

  @override
  void didUpdateWidget(T3WorkspaceView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_controller.isConnected) _config = _controller.serverConfig;
  }

  Future<void> _perform(
    String action,
    Future<void> Function() operation,
  ) async {
    try {
      await operation();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Could not $action. $error')));
    }
  }

  Future<void> _openThread(String threadId) =>
      _perform('open thread', () async {
        await _controller.selectThread(threadId);
        if (!mounted || _controller.activeThreadId != threadId) return;
        setState(() => _showThreadOnPhone = true);
      });

  Future<void> _openRemotePortLink(
    BuildContext linkContext,
    Uri source,
    Future<bool> Function(Uri) _,
  ) =>
      _perform('open remote port', () async {
        mapForwardedUri(source, 1024);
        final host = _controller.selectedHost;
        if (host == null || !_controller.isConnected) {
          throw StateError('Reconnect SSH to open the remote localhost link.');
        }
        final manager = _controller.portForwards;
        final rule = manager.loopbackRule(host.id, source.port, source.host);
        final localPort =
            rule?.enabled == true ? manager.stateFor(rule!.id).localPort : null;
        if (localPort != null) {
          await widget.onOpenUrl(mapForwardedUri(source, localPort));
          return;
        }
        final confirmed = await showDialog<bool>(
          context: linkContext,
          builder: (context) => AlertDialog(
            title: const Text('Forward remote port?'),
            content: Text(
              'Open ${source.host}:${source.port} on '
              '${host.label} through SSH? The local listener binds to 127.0.0.1.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Forward and open'),
              ),
            ],
          ),
        );
        if (confirmed != true || !mounted) return;
        final uri = await _controller.forwardLoopbackUrl(host.id, source);
        if (mounted) await widget.onOpenUrl(uri);
      });

  Future<void> _showPortForwards() {
    final host = _controller.selectedHost!;
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => ListenableBuilder(
        listenable: _controller,
        builder: (_, __) => T3PortForwardsSheet(
          manager: _controller.portForwards,
          hostId: host.id,
          hostLabel: host.label,
          connected:
              _controller.isConnected && _controller.selectedHostId == host.id,
          onDiscoverPorts: _controller.discoverPorts,
          onOpenUrl: widget.onOpenUrl,
        ),
      ),
    );
  }

  Future<void> _showDownloads() => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (_) => T3DownloadsSheet(
          queue: _controller.downloadQueue,
          onOpenDownload: _controller.openDownload,
        ),
      );

  Future<void> _createThread(
    T3ProjectShell project,
    List<T3Provider> providers,
  ) =>
      _perform('create thread', () async {
        final draft = await showDialog<_NewThreadDraft>(
          context: context,
          builder: (_) => _NewThreadDialog(
            providers: providers,
            defaultSelection: project.defaultModelSelection,
          ),
        );
        if (!mounted || draft == null) return;
        setState(() {
          _projectId = project.id;
          _creating = true;
        });
        try {
          final threadId = await _controller.createThread(
            projectId: project.id,
            title: draft.title,
            modelSelection: draft.model.modelSelection,
            runtimeMode: draft.model.runtimeMode,
            interactionMode: draft.model.interactionMode,
          );
          if (!mounted || _controller.activeThreadId != threadId) return;
          setState(() => _showThreadOnPhone = true);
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

  Widget _threadRow(T3ThreadShell thread) {
    final runStatus = thread.activeRunStatus;
    final pending = thread.pendingRequestCount;
    final pinned = thread.pinnedAt != null;
    return Card(
      child: ListTile(
        title: Text(thread.title, maxLines: 2, overflow: TextOverflow.ellipsis),
        selected: thread.id == _controller.activeThreadId,
        onTap: _controller.isConnected && !_creating
            ? () => _openThread(thread.id)
            : null,
        subtitle: Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 6,
          runSpacing: 2,
          children: [
            T3ProviderBadge(providerInstanceId: thread.providerInstanceId),
            Text(thread.modelSelection.model),
            if (runStatus != null)
              const Tooltip(
                message: 'Active run',
                child: Icon(Icons.pending_outlined, size: 18),
              ),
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
          enabled: _controller.isConnected,
          onSelected: (action) => _threadAction(action, thread),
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
      ),
    );
  }

  Widget _workspacePane(
    List<T3ProjectShell> projects,
    T3ProjectShell? project,
  ) {
    final config = _config;
    final providers = [
      for (final provider in config?.providers ?? const <T3Provider>[])
        if (provider.enabled &&
            provider.installed &&
            provider.models.isNotEmpty)
          provider,
    ];
    final canCreate =
        _controller.isConnected && !_creating && providers.isNotEmpty;
    final threads = project == null
        ? const <T3ThreadShell>[]
        : _controller.threadsForProject(project.id);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppBar(
          primary: false,
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                config?.environmentLabel ?? _controller.selectedHost!.label,
                overflow: TextOverflow.ellipsis,
              ),
              if (config != null)
                Text(
                  config.serverVersion,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
            ],
          ),
          actions: [
            ListenableBuilder(
              listenable: _controller.portForwards,
              builder: (_, icon) {
                final manager = _controller.portForwards;
                final active = manager
                    .forHost(_controller.selectedHost!.id)
                    .where((rule) => manager.stateFor(rule.id).listening)
                    .length;
                return IconButton(
                  tooltip: 'Port forwards',
                  icon: Badge(
                    isLabelVisible: active > 0,
                    label: Text('$active'),
                    child: icon,
                  ),
                  onPressed: _showPortForwards,
                );
              },
              child: const Icon(Icons.lan_outlined),
            ),
            ListenableBuilder(
              listenable: _controller.downloadQueue,
              builder: (_, icon) {
                final active = _controller.downloadQueue.activeCount;
                return IconButton(
                  tooltip: 'Downloads',
                  icon: Badge(
                    isLabelVisible: active > 0,
                    label: Text('$active'),
                    child: icon,
                  ),
                  onPressed: _showDownloads,
                );
              },
              child: const Icon(Icons.download_outlined),
            ),
            IconButton(
              tooltip: 'Disconnect',
              icon: const Icon(Icons.link_off),
              onPressed: () => _perform('disconnect', _controller.disconnect),
            ),
          ],
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              OutlinedButton.icon(
                onPressed: _controller.isConnected
                    ? () => widget.onOpenWebUi(null)
                    : null,
                icon: const Icon(Icons.open_in_new),
                label: const Text('Open T3 Web UI'),
              ),
              const SizedBox(height: 16),
              if (project == null)
                ListTile(
                  title: Text(
                    _controller.shellState.isSynchronized
                        ? 'No projects'
                        : 'Loading projects…',
                  ),
                )
              else ...[
                InputDecorator(
                  decoration: const InputDecoration(
                    labelText: 'Project',
                    border: OutlineInputBorder(),
                    contentPadding: EdgeInsets.symmetric(horizontal: 12),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      value: project.id,
                      isExpanded: true,
                      items: [
                        for (final project in projects)
                          DropdownMenuItem(
                            value: project.id,
                            child: Text(
                              project.title,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: _creating
                          ? null
                          : (id) => setState(() {
                                _projectId = id;
                                _showThreadOnPhone = false;
                              }),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.tonalIcon(
                    onPressed: canCreate
                        ? () => _createThread(project, providers)
                        : null,
                    icon: const Icon(Icons.add),
                    label: const Text('New thread'),
                  ),
                ),
                const SizedBox(height: 8),
                if (threads.isEmpty)
                  const ListTile(title: Text('No threads in this project')),
                for (final thread in threads)
                  KeyedSubtree(
                    key: ValueKey(thread.id),
                    child: _threadRow(thread),
                  ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  void _backToThreads() => setState(() => _showThreadOnPhone = false);

  @override
  Widget build(BuildContext context) {
    final projects = _controller.projects;
    final project = projects.where((p) => p.id == _projectId).firstOrNull ??
        projects.firstOrNull;
    final threadId = _controller.activeThreadId;
    final thread = _controller.activeThreadState.projection?.thread ??
        _controller.shellState.threads[threadId];
    final reconnecting = _controller.phase == T3ConnectionPhase.reconnecting;

    final scaffold = Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            if (_controller.workspaceSaveError case final error?)
              ListTile(
                title: Text('Could not save workspace preferences. $error'),
              ),
            if (reconnecting)
              Material(
                color: Theme.of(context).colorScheme.secondaryContainer,
                child: ListTile(
                  leading: const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  title: const Text('Reconnecting to T3…'),
                  subtitle: Text(
                    _controller.lastError?.message ??
                        _controller.selectedHost!.label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final wide = constraints.maxWidth >= 840;
                  final showThread = threadId != null &&
                      (thread == null || thread.projectId == project?.id) &&
                      (wide || _showThreadOnPhone);
                  return PopScope(
                    canPop: wide || !showThread,
                    onPopInvokedWithResult: (didPop, _) {
                      if (!didPop && !wide && showThread) _backToThreads();
                    },
                    child: Row(
                      children: [
                        if (wide || !showThread)
                          SizedBox(
                            width: wide ? 344 : constraints.maxWidth,
                            child: _workspacePane(projects, project),
                          ),
                        if (wide) const VerticalDivider(width: 1),
                        if (showThread)
                          Expanded(
                            key: ValueKey(threadId),
                            child: T3ThreadView(
                              controller: _controller,
                              threadId: threadId,
                              thread: thread,
                              onBack: wide ? null : _backToThreads,
                              onOpenWebUi: () => widget.onOpenWebUi(threadId),
                              pickAttachment: widget.pickAttachment,
                              readAttachmentBytes: widget.readAttachmentBytes,
                            ),
                          )
                        else if (wide)
                          const Expanded(
                            child: Center(child: Text('Select a thread')),
                          ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
    return RemotePortLinkScope(
      onOpen: _openRemotePortLink,
      child: RemoteFileActions(
        download: (href) => _controller.enqueueRemoteFileDownload(
          href,
          cwd: project?.workspaceRoot,
        ),
        child: scaffold,
      ),
    );
  }
}

typedef _NewThreadDraft = ({String title, T3ModelPickerResult model});

class _NewThreadDialog extends StatefulWidget {
  const _NewThreadDialog({
    required this.providers,
    required this.defaultSelection,
  });

  final List<T3Provider> providers;
  final T3ModelSelection? defaultSelection;

  @override
  State<_NewThreadDialog> createState() => _NewThreadDialogState();
}

class _NewThreadDialogState extends State<_NewThreadDialog> {
  String _title = '';
  late T3ModelPickerResult _model = _initialModel();

  T3ModelPickerResult _initialModel() {
    final selection = widget.defaultSelection;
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
                : () => Navigator.pop(context, (title: _title, model: _model)),
            child: const Text('Create'),
          ),
        ],
      );
}
