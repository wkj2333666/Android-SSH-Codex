import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../ui/preview_browser.dart';
import '../controller/t3_app_controller.dart';
import 't3_hosts_view.dart';
import 't3_thread_view.dart';
import 't3_workspace_view.dart';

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

class _T3AppState extends State<T3App> {
  final _messenger = GlobalKey<ScaffoldMessengerState>();
  late T3AppController _controller;

  @override
  void initState() {
    super.initState();
    _initialize();
  }

  @override
  void didUpdateWidget(T3App oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      if (oldWidget.controller == null) _controller.dispose();
      _initialize();
    }
  }

  Future<void> _initialize() async {
    final controller = _controller = widget.controller ?? T3AppController();
    try {
      await controller.initialize();
    } catch (error) {
      if (mounted && _controller == controller) {
        _showError('Could not load SSH hosts. $error');
      }
    }
  }

  Future<void> _openWebUi(String? threadId) async {
    final controller = _controller;
    try {
      final uri = await controller.buildAuthenticatedWebUiUri(
        threadId: threadId,
      );
      if (!mounted || _controller != controller) return;
      final opened = await (widget.openWebUi ?? _openForwardedPage)(uri);
      if (mounted && _controller == controller && !opened) {
        _showError('Could not open T3 Web UI.');
      }
    } catch (error) {
      if (mounted && _controller == controller) {
        _showError('Could not open T3 Web UI. $error');
      }
    }
  }

  Future<bool> _openForwardedPage(Uri uri) async {
    if (PreviewBrowser.supported && await PreviewBrowser.openPage(uri)) {
      return true;
    }
    if (!mounted) return false;
    return launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Future<void> _openUrl(Uri uri) async {
    if (!await (widget.openWebUi ?? _openForwardedPage)(uri)) {
      throw StateError('Could not open URL.');
    }
  }

  void _showError(String message) {
    _messenger.currentState?.showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Android SSH T3',
        scaffoldMessengerKey: _messenger,
        theme: ThemeData(
          useMaterial3: true,
          colorSchemeSeed: const Color(0xff3759aa),
        ),
        darkTheme: ThemeData(
          useMaterial3: true,
          colorSchemeSeed: const Color(0xff3759aa),
          brightness: Brightness.dark,
        ),
        home: ListenableBuilder(
          listenable: _controller,
          builder: (context, _) {
            final controller = _controller;
            if (controller.selectedHost != null &&
                (controller.isConnected ||
                    controller.phase == T3ConnectionPhase.reconnecting)) {
              return T3WorkspaceView(
                key: ObjectKey(controller),
                controller: controller,
                onOpenWebUi: _openWebUi,
                onOpenUrl: _openUrl,
                pickAttachment: widget.pickAttachment,
                readAttachmentBytes: widget.readAttachmentBytes,
              );
            }
            return T3HostsView(
              key: ObjectKey(controller),
              controller: controller,
            );
          },
        ),
      );
}
