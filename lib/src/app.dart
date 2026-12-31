import 'dart:async';

import 'package:flutter/material.dart';

import 'app_controller.dart';
import 'attachments.dart';
import 'connection_lifecycle.dart';
import 'diagnostics.dart';
import 'ui/app_theme.dart';
import 'ui/downloads_view.dart';
import 'ui/hosts_view.dart';
import 'ui/tasks_view.dart';
import 'ui/port_forwards_view.dart';
import 'ui/widgets/remote_port_link_scope.dart';
import 'ui/widgets/workspace_navigation.dart';

class AndroidSshCodexApp extends StatefulWidget {
  const AndroidSshCodexApp({required this.controller, super.key});

  final AppController controller;

  @override
  State<AndroidSshCodexApp> createState() => _AndroidSshCodexAppState();
}

class _AndroidSshCodexAppState extends State<AndroidSshCodexApp> {
  late final ConnectionLifecycle _lifecycle;

  @override
  void initState() {
    super.initState();
    widget.controller.observeNetwork();
    _attachNotificationHandler();
    _lifecycle = ConnectionLifecycle(
      onBackground: () => widget.controller.enterBackground(),
      onForeground: () => widget.controller.restoreForegroundConnection(),
    );
    WidgetsBinding.instance.addObserver(_lifecycle);
  }

  @override
  void didUpdateWidget(AndroidSshCodexApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.notifications.detachOpenHandler();
      _attachNotificationHandler();
    }
  }

  void _attachNotificationHandler() {
    final controller = widget.controller;
    final attach = controller.notifications.attachOpenHandler(
      (threadId) => _openFromNotification(controller, threadId),
    );
    unawaited(
      attach.catchError((Object error) {
        Diagnostics.record(
          'codex.notificationAttachFailed',
          Diagnostics.errorFields(error),
        );
      }),
    );
  }

  void _openFromNotification(AppController controller, String threadId) {
    if (!mounted || widget.controller != controller) return;
    unawaited(
      controller.openTaskFromNotification(threadId).catchError((Object error) {
        Diagnostics.record(
          'codex.notificationOpenFailed',
          Diagnostics.errorFields(error),
        );
      }),
    );
  }

  @override
  void dispose() {
    widget.controller.notifications.detachOpenHandler();
    WidgetsBinding.instance.removeObserver(_lifecycle);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Android SSH Codex',
        debugShowCheckedModeBanner: false,
        theme: buildAppTheme(Brightness.light),
        darkTheme: buildAppTheme(Brightness.dark),
        themeMode: ThemeMode.system,
        home: _Workspace(controller: widget.controller),
      );
}

class _Workspace extends StatelessWidget {
  const _Workspace({required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: controller,
        builder: (context, _) {
          final wide = isWideWorkspace(context);
          final actions = [
            if (Attachments.supported) DownloadsAction(controller: controller),
            _PortsAction(controller: controller),
            if (Diagnostics.supported) const _DiagnosticExport(),
            _ConnectionAction(controller: controller),
          ];
          WorkspaceNavigation navigation({List<Widget>? desktopActions}) =>
              WorkspaceNavigation(
                appLabel: 'Remote Codex',
                conversationsLabel: 'Tasks',
                selectedIndex: controller.section.index,
                onSelected: (index) =>
                    controller.selectSection(AppSection.values[index]),
                desktopActions: desktopActions,
              );
          return RemotePortLinkScope(
              onOpen: (context, uri, opener) =>
                  openRemotePortLink(context, controller, uri, opener),
              child: Stack(
                children: [
                  Scaffold(
                    appBar: wide
                        ? null
                        : AppBar(
                            title: const Text('Remote Codex'),
                            actions: actions,
                          ),
                    body: wide
                        ? Row(
                            children: [
                              navigation(desktopActions: actions),
                              const VerticalDivider(width: 1),
                              Expanded(child: _section(controller)),
                            ],
                          )
                        : _section(controller),
                    bottomNavigationBar: wide ||
                            (controller.section == AppSection.tasks &&
                                controller.selectedTask != null)
                        ? null
                        : navigation(),
                  ),
                  if (controller.error != null)
                    _ErrorBanner(
                        controller: controller, message: controller.error!),
                  if (controller.hostKeyChallenge != null)
                    _HostKeyPrompt(controller: controller),
                ],
              ));
        },
      );

  Widget _section(AppController controller) => switch (controller.section) {
        AppSection.hosts => HostsView(controller: controller),
        AppSection.tasks => TasksWorkspace(controller: controller),
      };
}

class _PortsAction extends StatelessWidget {
  const _PortsAction({required this.controller});
  final AppController controller;
  @override
  Widget build(BuildContext context) => IconButton(
        key: const Key('open-ports'),
        tooltip: 'SSH ports',
        onPressed: controller.selectedHostId == null
            ? null
            : () => showPortForwards(context, controller),
        icon: const Icon(Icons.settings_ethernet),
      );
}

class _DiagnosticExport extends StatefulWidget {
  const _DiagnosticExport();

  @override
  State<_DiagnosticExport> createState() => _DiagnosticExportState();
}

class _DiagnosticExportState extends State<_DiagnosticExport> {
  bool _busy = false;

  Future<void> _clear() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Clear connection logs?'),
        content: const Text('Delete diagnostic logs stored in this app. '
            'Chats, queued messages, hosts and exported files are not affected. '
            'New events will continue to be recorded.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Clear logs')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await Diagnostics.clear();
      if (mounted) {
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Connection logs cleared')));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Could not clear logs. Try again.')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _export() async {
    setState(() => _busy = true);
    try {
      final saved = await Diagnostics.export();
      if (mounted && saved) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Connection diagnostics saved')),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text('Could not export diagnostics. Try again.')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopupMenuButton<String>(
        tooltip: 'Connection diagnostics',
        enabled: !_busy,
        onSelected: (action) => action == 'clear' ? _clear() : _export(),
        icon: const Icon(Icons.bug_report_outlined),
        itemBuilder: (_) => const [
          PopupMenuItem(
              value: 'export', child: Text('Export connection diagnostics')),
          PopupMenuItem(value: 'clear', child: Text('Clear connection logs')),
        ],
      );
}

class _ConnectionAction extends StatelessWidget {
  const _ConnectionAction({required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final connected = controller.isConnected;
    final busy =
        controller.connectionPhase == RemoteConnectionPhase.connecting ||
            controller.connectionPhase == RemoteConnectionPhase.reconnecting;
    final label = busy
        ? 'Connecting'
        : connected
            ? controller.selectedHost?.label ?? 'Connected'
            : controller.selectedHost == null
                ? 'Disconnected'
                : 'Reconnect ${controller.selectedHost!.label}';
    final icon = busy
        ? const SizedBox.square(
            dimension: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : Icon(
            connected ? Icons.cloud_done_outlined : Icons.cloud_off_outlined,
            size: 20,
          );
    final action = busy
        ? null
        : connected
            ? controller.disconnect
            : controller.selectedHost == null
                ? null
                : () => controller.connectHost(controller.selectedHost!);
    return Tooltip(
      message: connected ? 'Disconnect from $label' : label,
      child: IconButton(
        onPressed: action,
        icon: icon,
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.controller, required this.message});

  final AppController controller;
  final String message;

  @override
  Widget build(BuildContext context) => Positioned(
        left: 12,
        right: 12,
        top: MediaQuery.paddingOf(context).top + 12,
        child: Material(
          elevation: 8,
          borderRadius: BorderRadius.circular(6),
          color: Theme.of(context).colorScheme.errorContainer,
          child: ListTile(
            leading: const Icon(Icons.error_outline),
            title: Text(message, maxLines: 3, overflow: TextOverflow.ellipsis),
            trailing: IconButton(
              tooltip: 'Dismiss',
              onPressed: controller.clearError,
              icon: const Icon(Icons.close),
            ),
          ),
        ),
      );
}

class _HostKeyPrompt extends StatelessWidget {
  const _HostKeyPrompt({required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final challenge = controller.hostKeyChallenge!;
    return ColoredBox(
      color: Colors.black54,
      child: Center(
        child: AlertDialog(
          title: const Text('Trust this host?'),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(challenge.label),
                const SizedBox(height: 12),
                Text(challenge.algorithm),
                const SizedBox(height: 4),
                SelectableText(
                  challenge.fingerprint,
                  style: const TextStyle(fontFamily: 'monospace'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => controller.answerHostKey(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => controller.answerHostKey(true),
              child: const Text('Trust'),
            ),
          ],
        ),
      ),
    );
  }
}
