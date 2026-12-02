import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../diagnostics.dart';
import '../../ports/port_forward.dart';
import '../../ui/preview_browser.dart';
import '../../ui/widgets/remote_file_actions.dart';
import '../../ui/widgets/remote_port_link_scope.dart';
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
  late T3AppController _controller;
  late T3ConnectionPhase _phase;
  late _T3Section _section;
  String? _projectId;

  @override
  void initState() {
    super.initState();
    _initialize();
  }

  @override
  void didUpdateWidget(T3App oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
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
    controller.addListener(_connectionChanged);
    try {
      await controller.initialize();
    } catch (error) {
      _reportError('load SSH hosts', error, controller);
    }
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
    _controller.removeListener(_connectionChanged);
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Android SSH T3',
        debugShowCheckedModeBanner: false,
        scaffoldMessengerKey: _messenger,
        theme: _theme(Brightness.light),
        darkTheme: _theme(Brightness.dark),
        themeMode: ThemeMode.system,
        home: ListenableBuilder(listenable: _controller, builder: _buildShell),
      );

  Widget _buildShell(BuildContext context, Widget? child) {
    final controller = _controller;
    final wide = MediaQuery.sizeOf(context).width >= 800;
    final projects = controller.projects;
    final project = projects.where((p) => p.id == _projectId).firstOrNull ??
        projects.firstOrNull;
    final thread = controller.activeThreadState.projection?.thread ??
        controller.shellState.threads[controller.activeThreadId];
    final activeProject =
        thread == null ? project : controller.projectById(thread.projectId);
    final actions = _actions(context, controller);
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
          pickAttachment: widget.pickAttachment,
          readAttachmentBytes: widget.readAttachmentBytes,
        ),
    };

    return RemotePortLinkScope(
      onOpen: _openRemotePortLink,
      child: RemoteFileActions(
        download: (href) => controller.enqueueRemoteFileDownload(
          href,
          cwd: activeProject?.workspaceRoot,
        ),
        child: Scaffold(
          appBar: wide
              ? null
              : AppBar(title: const Text('Remote T3'), actions: actions),
          body: Row(
            children: [
              if (wide) ...[
                _desktopNavigation(actions),
                const VerticalDivider(width: 1),
              ],
              Expanded(key: ValueKey(_section), child: section),
            ],
          ),
          bottomNavigationBar: wide ||
                  (_section == _T3Section.threads &&
                      controller.activeThreadId != null)
              ? null
              : NavigationBar(
                  height: 56,
                  selectedIndex: _section.index,
                  onDestinationSelected: (index) =>
                      _selectSection(_T3Section.values[index]),
                  destinations: const [
                    NavigationDestination(
                      icon: Icon(Icons.dns_outlined),
                      selectedIcon: Icon(Icons.dns),
                      label: 'Hosts',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.forum_outlined),
                      selectedIcon: Icon(Icons.forum),
                      label: 'Threads',
                    ),
                  ],
                ),
        ),
      ),
    );
  }

  Widget _desktopNavigation(List<Widget> actions) => SizedBox(
        key: const Key('compact-navigation'),
        width: 72,
        child: SafeArea(
          child: SingleChildScrollView(
            child: Column(
              children: [
                const SizedBox(height: 12),
                const Tooltip(
                  message: 'Remote T3',
                  child: Padding(
                    padding: EdgeInsets.all(12),
                    child: Icon(Icons.terminal, size: 22),
                  ),
                ),
                IconButton(
                  tooltip: 'Hosts',
                  icon: const Icon(Icons.dns_outlined),
                  selectedIcon: const Icon(Icons.dns),
                  isSelected: _section == _T3Section.hosts,
                  onPressed: () => _selectSection(_T3Section.hosts),
                ),
                IconButton(
                  tooltip: 'Threads',
                  icon: const Icon(Icons.forum_outlined),
                  selectedIcon: const Icon(Icons.forum),
                  isSelected: _section == _T3Section.threads,
                  onPressed: () => _selectSection(_T3Section.threads),
                ),
                const Divider(indent: 12, endIndent: 12),
                ...actions,
                const SizedBox(height: 12),
              ],
            ),
          ),
        ),
      );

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
            builder: (_) => T3DownloadsSheet(
              queue: queue,
              onOpenDownload: controller.openDownload,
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
          T3ConnectionPhase.disconnected =>
            const Icon(Icons.cloud_off_outlined),
        },
        onPressed: canDisconnect ? _disconnect : null,
      ),
    ];
  }
}

ThemeData _theme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final scheme = ColorScheme.fromSeed(
    seedColor: const Color(0xFF3759AA),
    brightness: brightness,
    primary: dark ? const Color(0xFFB5C5FF) : const Color(0xFF3759AA),
    secondary: dark ? const Color(0xFF66D4C9) : const Color(0xFF096B64),
    surface: dark ? const Color(0xFF171A1C) : const Color(0xFFF8FAF9),
  );
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: scheme.surface,
    dividerColor: scheme.outlineVariant.withValues(alpha: 0.7),
    cardTheme: CardThemeData(
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: scheme.outlineVariant),
      ),
    ),
    inputDecorationTheme: const InputDecorationTheme(
      border: OutlineInputBorder(),
      isDense: true,
    ),
  );
}
