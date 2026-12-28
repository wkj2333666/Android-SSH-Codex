import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../connection_lifecycle.dart';
import '../../diagnostics.dart';
import '../../ports/port_forward.dart';
import '../../transport/download_queue.dart';
import '../../ui/app_theme.dart';
import '../../ui/document_preview.dart';
import '../../ui/preview_browser.dart';
import '../../ui/widgets/remote_file_actions.dart';
import '../../ui/widgets/remote_port_link_scope.dart';
import '../../ui/widgets/t3_thread_link_scope.dart';
import '../../ui/widgets/workspace_navigation.dart';
import '../controller/t3_app_controller.dart';
import 't3_hosts_view.dart';
import 't3_thread_view.dart';
import 't3_workspace_view.dart';
import 'widgets/t3_downloads_sheet.dart';
import 'widgets/t3_port_forwards_sheet.dart';

class T3App extends StatefulWidget {
  const T3App({
    this.controller,
    this.openWebUi,
    this.pickAttachment,
    this.readAttachmentBytes,
    super.key,
  });

  final T3AppController? controller;
  final Future<bool> Function(Uri)? openWebUi;
  final T3AttachmentPicker? pickAttachment;
  final T3AttachmentReader? readAttachmentBytes;

  @override
  State<T3App> createState() => _T3AppState();
}

enum _T3Section { hosts, threads }

class _T3AppState extends State<T3App> {
  final _messenger = GlobalKey<ScaffoldMessengerState>();
  late final ConnectionLifecycle _lifecycle = ConnectionLifecycle(
    onBackground: () => _controller.enterBackground(),
    onForeground: () =>
        _controller.restoreForegroundConnection(throwOnProbeError: false),
  );
  late T3AppController _controller;
  late T3ConnectionPhase _phase;
  late _T3Section _section;
  String? _projectId;

  @override
  void initState() {
    super.initState();
    _initialize();
    WidgetsBinding.instance.addObserver(_lifecycle);
  }

  @override
  void didUpdateWidget(T3App oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _controller.notifications.detachOpenHandler();
      _controller.removeListener(_connectionChanged);
      if (oldWidget.controller == null) _controller.dispose();
      _initialize();
    }
  }

  Future<void> _initialize() async {
    final controller = _controller = widget.controller ?? T3AppController();
    _phase = controller.phase;
    _section =
        controller.isConnected || _phase == T3ConnectionPhase.reconnecting
            ? _T3Section.threads
            : _T3Section.hosts;
    _projectId = null;
    final attach = controller.notifications.attachOpenHandler(
      (threadId) => _openFromNotification(controller, threadId),
    );
    unawaited(
      attach.catchError((Object error) {
        Diagnostics.record(
          't3.notificationAttachFailed',
          Diagnostics.errorFields(error),
        );
      }),
    );
    controller.addListener(_connectionChanged);
    controller.observeNetwork();
    try {
      await controller.initialize();
    } catch (error) {
      _reportError('load SSH hosts', error, controller);
    }
  }

  void _openFromNotification(T3AppController controller, String threadId) {
    if (!mounted || _controller != controller) return;
    _selectSection(_T3Section.threads);
    unawaited(
      controller.openThreadFromNotification(threadId).catchError(
            (Object error) => _reportError(
              'open thread from notification',
              error,
              controller,
            ),
          ),
    );
  }

  void _connectionChanged() {
    final previous = _phase;
    _phase = _controller.phase;
    if (_phase == T3ConnectionPhase.connected &&
        (previous == T3ConnectionPhase.disconnected ||
            previous == T3ConnectionPhase.connecting)) {
      _selectSection(_T3Section.threads);
    }
  }

  void _selectSection(_T3Section section) {
    if (_section != section) setState(() => _section = section);
  }

  Future<void> _openWebUi(String? threadId) async {
    final controller = _controller;
    try {
      final uri = await controller.buildAuthenticatedWebUiUri(
        threadId: threadId,
      );
      if (!mounted || _controller != controller) return;
      if (!await (widget.openWebUi ?? _openForwardedPage)(uri)) {
        _reportError('open T3 Web UI', null, controller);
      }
    } catch (error) {
      _reportError('open T3 Web UI', error, controller);
    }
  }

  Future<bool> _openForwardedPage(Uri uri) async {
    if (PreviewBrowser.supported) {
      if (await PreviewBrowser.openPage(uri)) return true;
      Diagnostics.record('t3.previewBrowserUnavailable');
    }
    if (!mounted) return false;
    return launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Future<void> _openUrl(Uri uri) async {
    if (!await (widget.openWebUi ?? _openForwardedPage)(uri)) {
      throw StateError('Could not open URL.');
    }
  }

  Future<void> _openRemotePortLink(
    BuildContext context,
    Uri source,
    Future<bool> Function(Uri) _,
  ) async {
    final controller = _controller;
    try {
      mapForwardedUri(source, 1024);
      final host = controller.selectedHost;
      if (host == null || !controller.isConnected) {
        throw StateError('Reconnect SSH to open the remote localhost link.');
      }
      final manager = controller.portForwards;
      final rule = manager.loopbackRule(host.id, source.port, source.host);
      if (rule != null && rule.enabled) {
        final localPort = manager.stateFor(rule.id).localPort;
        if (localPort != null) {
          await _openUrl(mapForwardedUri(source, localPort));
          return;
        }
      }
      final confirmed = await showDialog<bool>(
        context: context,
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
      if (confirmed != true || !mounted || _controller != controller) return;
      final uri = await controller.forwardLoopbackUrl(host.id, source);
      if (mounted && _controller == controller) await _openUrl(uri);
    } catch (error) {
      _reportError('open remote port', error, controller);
    }
  }

  Future<void> _disconnect() async {
    final controller = _controller;
    try {
      await controller.disconnect();
    } catch (error) {
      _reportError('disconnect', error, controller);
    }
  }

  void _reportError(String action, Object? error, T3AppController controller) {
    final messenger =
        mounted && _controller == controller ? _messenger.currentState : null;
    if (messenger != null) {
      messenger.showSnackBar(
        SnackBar(
          content: Text('Could not $action.${error == null ? '' : ' $error'}'),
        ),
      );
    } else {
      Diagnostics.record('t3.appActionFailed', {
        'action': action,
        if (error != null) ...Diagnostics.errorFields(error),
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(_lifecycle);
    _controller.notifications.detachOpenHandler();
    _controller.removeListener(_connectionChanged);
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Android SSH T3',
        debugShowCheckedModeBanner: false,
        scaffoldMessengerKey: _messenger,
        theme: buildAppTheme(Brightness.light),
        darkTheme: buildAppTheme(Brightness.dark),
        themeMode: ThemeMode.system,
        home: ListenableBuilder(listenable: _controller, builder: _buildShell),
      );

  Widget _buildShell(BuildContext context, Widget? child) {
    final controller = _controller;
    final wide = isWideWorkspace(context);
    final projects = controller.projects;
    final project = projects.where((p) => p.id == _projectId).firstOrNull ??
        projects.firstOrNull;
    final thread = controller.activeThreadState.projection?.thread ??
        controller.shellState.threads[controller.activeThreadId];
    final activeProject =
        thread == null ? project : controller.projectById(thread.projectId);
    final activeCwd = thread?.worktreePath ?? activeProject?.workspaceRoot;
    final actions = _actions(context, controller);
    WorkspaceNavigation navigation({List<Widget>? desktopActions}) =>
        WorkspaceNavigation(
          appLabel: 'Remote T3',
          conversationsLabel: 'Threads',
          selectedIndex: _section.index,
          onSelected: (index) => _selectSection(_T3Section.values[index]),
          desktopActions: desktopActions,
        );
    final section = switch (_section) {
      _T3Section.hosts => T3HostsView(
          key: ObjectKey(controller),
          controller: controller,
        ),
      _T3Section.threads => T3WorkspaceView(
          key: ObjectKey(controller),
          controller: controller,
          projects: projects,
          selectedProject: project,
          onSelectedProjectChanged: (id) => setState(() => _projectId = id),
          onOpenWebUi: _openWebUi,
          onOpenExternalUrl: _openUrl,
          pickAttachment: widget.pickAttachment,
          readAttachmentBytes: widget.readAttachmentBytes,
        ),
    };

    return RemotePortLinkScope(
      onOpen: _openRemotePortLink,
      child: RemoteFileActions(
        download: (href) =>
            controller.enqueueRemoteFileDownload(href, cwd: activeCwd),
        documentWorkingDirectory: activeCwd,
        cancelDownload: controller.cancelPreview,
        previewVideo: (link, {onProgress, onReady}) => controller.previewVideo(
          link,
          cwd: activeCwd,
          onProgress: onProgress,
          onReady: onReady,
        ),
        previewVisualization: (path, {onProgress, onReady}) =>
            controller.previewVisualization(
          path,
          cwd: activeCwd,
          onProgress: onProgress,
          onReady: onReady,
        ),
        previewDocument: (link, {onProgress, onReady}) =>
            controller.previewDocument(
          link,
          cwd: activeCwd,
          onProgress: onProgress,
          open: (file, name, kind) async {
            if (!context.mounted) return false;
            onReady?.call();
            await Navigator.of(context, rootNavigator: true).push<void>(
              MaterialPageRoute(
                builder: (_) =>
                    DocumentPreview(file: file, name: name, kind: kind),
              ),
            );
            return true;
          },
        ),
        child: T3ThreadLinkScope(
          onOpen: (context, target) async {
            try {
              await controller.openThreadLink(target);
            } catch (error) {
              _reportError('open thread link', error, controller);
            }
          },
          child: Scaffold(
            appBar: wide
                ? null
                : AppBar(title: const Text('Remote T3'), actions: actions),
            body: Row(
              children: [
                if (wide) ...[
                  navigation(desktopActions: actions),
                  const VerticalDivider(width: 1),
                ],
                Expanded(key: ValueKey(_section), child: section),
              ],
            ),
            bottomNavigationBar: wide ||
                    (_section == _T3Section.threads &&
                        controller.activeThreadId != null)
                ? null
                : navigation(),
          ),
        ),
      ),
    );
  }

  List<Widget> _actions(BuildContext context, T3AppController controller) {
    final host = controller.selectedHost;
    final manager = controller.portForwards;
    final queue = controller.downloadQueue;
    final canDisconnect = controller.isConnected ||
        controller.phase == T3ConnectionPhase.reconnecting;
    return [
      ListenableBuilder(
        listenable: queue,
        builder: (_, icon) => IconButton(
          tooltip: 'Downloads',
          icon: Badge(
            isLabelVisible: queue.activeCount > 0,
            label: Text('${queue.activeCount}'),
            child: icon,
          ),
          onPressed: () => showModalBottomSheet<void>(
            context: context,
            isScrollControlled: true,
            builder: (_) => ListenableBuilder(
              listenable: controller,
              builder: (_, __) => T3DownloadsSheet(
                queue: queue,
                location: controller.downloadLocation,
                downloadFolder: controller.downloadFolder,
                onOpenDownload: controller.openDownload,
                onOpenFolder: () => PublicDownloadStorage.showFolder(
                  folder: controller.downloadFolder,
                ),
                onChangeFolder: controller.setDownloadFolder,
              ),
            ),
          ),
        ),
        child: const Icon(Icons.download_outlined),
      ),
      ListenableBuilder(
        listenable: manager,
        builder: (_, icon) {
          final active = host == null
              ? 0
              : manager
                  .forHost(host.id)
                  .where((rule) => manager.stateFor(rule.id).listening)
                  .length;
          return IconButton(
            tooltip: 'Port forwards',
            icon: Badge(
              isLabelVisible: active > 0,
              label: Text('$active'),
              child: icon,
            ),
            onPressed: host == null
                ? null
                : () => showModalBottomSheet<void>(
                      context: context,
                      isScrollControlled: true,
                      builder: (_) => ListenableBuilder(
                        listenable: controller,
                        builder: (_, __) => T3PortForwardsSheet(
                          manager: manager,
                          hostId: host.id,
                          hostLabel: host.label,
                          connected: controller.isConnected &&
                              controller.selectedHostId == host.id,
                          onDiscoverPorts: controller.discoverPorts,
                          onOpenUrl: _openUrl,
                        ),
                      ),
                    ),
          );
        },
        child: const Icon(Icons.lan_outlined),
      ),
      if (Diagnostics.supported) const _DiagnosticExport(),
      IconButton(
        tooltip: 'Open T3 Web UI',
        icon: const Icon(Icons.open_in_new),
        onPressed: controller.isConnected ? () => _openWebUi(null) : null,
      ),
      IconButton(
        tooltip: canDisconnect
            ? 'Disconnect'
            : controller.phase == T3ConnectionPhase.connecting
                ? 'Connecting'
                : 'Disconnected',
        icon: switch (controller.phase) {
          T3ConnectionPhase.connected ||
          T3ConnectionPhase.reconnecting =>
            const Icon(Icons.link_off),
          T3ConnectionPhase.connecting => const SizedBox.square(
              dimension: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          T3ConnectionPhase.disconnected => const Icon(
              Icons.cloud_off_outlined,
            ),
        },
        onPressed: canDisconnect ? _disconnect : null,
      ),
    ];
  }
}

enum _DiagnosticAction { export, clear }

class _DiagnosticExport extends StatefulWidget {
  const _DiagnosticExport();

  @override
  State<_DiagnosticExport> createState() => _DiagnosticExportState();
}

class _DiagnosticExportState extends State<_DiagnosticExport> {
  bool _busy = false;

  Future<void> _run(_DiagnosticAction action) async {
    final clear = action == _DiagnosticAction.clear;
    if (clear) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Clear connection logs?'),
          content: const Text(
            'Delete diagnostic logs stored in this app. '
            'New events will continue to be recorded.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Clear logs'),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
    }

    setState(() => _busy = true);
    try {
      if (clear) {
        await Diagnostics.clear();
        _showResult('Connection logs cleared');
      } else if (await Diagnostics.export()) {
        _showResult('Connection diagnostics saved');
      }
    } catch (error) {
      Diagnostics.record('t3.diagnosticsActionFailed', {
        'action': action.name,
        ...Diagnostics.errorFields(error),
      });
      _showResult(
        clear
            ? 'Could not clear logs. Try again.'
            : 'Could not export diagnostics. Try again.',
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showResult(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) => PopupMenuButton<_DiagnosticAction>(
        tooltip: 'Connection diagnostics',
        enabled: !_busy,
        onSelected: _run,
        icon: const Icon(Icons.bug_report_outlined),
        itemBuilder: (_) => const [
          PopupMenuItem(
            value: _DiagnosticAction.export,
            child: Text('Export connection diagnostics'),
          ),
          PopupMenuItem(
            value: _DiagnosticAction.clear,
            child: Text('Clear connection logs'),
          ),
        ],
      );
}
