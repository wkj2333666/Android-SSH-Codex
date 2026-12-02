import 'package:flutter/material.dart';

import '../../profiles/host_profile.dart';
import '../../transport/ssh_connector.dart';
import '../../ui/profile_editor.dart';
import '../controller/t3_app_controller.dart';

class T3HostsView extends StatefulWidget {
  const T3HostsView({required this.controller, super.key});

  final T3AppController controller;

  @override
  State<T3HostsView> createState() => _T3HostsViewState();
}

class _T3HostsViewState extends State<T3HostsView> {
  Future<void> _edit([HostProfile? profile]) async {
    try {
      final secret = profile == null
          ? const HostSecret()
          : await widget.controller.readSecret(profile.id);
      if (!mounted) return;
      final draft = await showDialog<ProfileDraft>(
        context: context,
        builder: (_) => ProfileEditor(profile: profile, secret: secret),
      );
      if (!mounted || draft == null) return;
      await widget.controller.saveProfile(draft.profile, draft.secret);
    } catch (error) {
      _showError('Could not save SSH host. $error');
    }
  }

  Future<void> _delete(HostProfile profile) async {
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Delete SSH host?'),
          content: Text('Delete ${profile.label} and its stored credentials?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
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
      await widget.controller.deleteProfile(profile.id);
    } catch (error) {
      _showError('Could not delete SSH host. $error');
    }
  }

  Future<void> _connect(HostProfile profile,
      {bool allowAutoStart = false}) async {
    // Automatic reconnects can prompt after the host screen has been removed.
    final navigator = Navigator.of(context);
    try {
      await widget.controller.connectHost(
        profile,
        onHostKey: (challenge) => _confirmHostKey(navigator, challenge),
        allowAutoStart: allowAutoStart,
      );
    } catch (error) {
      _showError('Could not connect to ${profile.label}. $error');
    }
  }

  static Future<bool> _confirmHostKey(
    NavigatorState navigator,
    HostKeyChallenge challenge,
  ) async {
    if (!navigator.mounted) return false;
    final trusted = await showDialog<bool>(
      context: navigator.context,
      builder: (context) => AlertDialog(
        title: const Text('Trust this SSH host key?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 12,
          children: [
            Text(
              'Verify the fingerprint for ${challenge.label} before connecting.',
            ),
            SelectableText('${challenge.algorithm}\n${challenge.fingerprint}'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Trust and connect'),
          ),
        ],
      ),
    );
    return navigator.mounted && trusted == true;
  }

  void _showError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  static String _stageLabel(T3ConnectionStage? stage) => switch (stage) {
        null => 'Preparing connection',
        T3ConnectionStage.ssh => 'Opening SSH connection',
        T3ConnectionStage.discovery => 'Finding the remote T3 server',
        T3ConnectionStage.tunnel => 'Opening the SSH tunnel',
        T3ConnectionStage.descriptor => 'Reading the environment',
        T3ConnectionStage.auth => 'Authenticating with T3',
        T3ConnectionStage.websocket => 'Opening the T3 WebSocket',
        T3ConnectionStage.config => 'Loading server configuration',
        T3ConnectionStage.shell => 'Subscribing to projects and threads',
      };

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final connecting = controller.phase == T3ConnectionPhase.connecting;
    final error = controller.lastError;
    final host = controller.selectedHost;
    final colors = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(title: const Text('Android SSH T3')),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'SSH hosts',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                    ),
                    FilledButton.icon(
                      onPressed: connecting ? null : () => _edit(),
                      icon: const Icon(Icons.add),
                      label: const Text('Add host'),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                if (connecting) ...[
                  ListTile(
                    title: Text('Connecting to ${host!.label}'),
                    subtitle: Text(_stageLabel(controller.stage)),
                  ),
                  const LinearProgressIndicator(
                    semanticsLabel: 'Connecting to SSH host',
                  ),
                  const SizedBox(height: 12),
                ],
                if (error != null)
                  Card(
                    color: colors.errorContainer,
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 8,
                        children: [
                          Text(
                            'Connection failed · ${_stageLabel(error.stage)}',
                            style: TextStyle(color: colors.onErrorContainer),
                          ),
                          SelectableText(
                            error.message,
                            style: TextStyle(color: colors.onErrorContainer),
                          ),
                          if (error.canAutoStartServer && host != null)
                            FilledButton.tonalIcon(
                              onPressed: connecting
                                  ? null
                                  : () => _connect(host, allowAutoStart: true),
                              icon: const Icon(Icons.play_arrow),
                              label: const Text('Start remote T3 server'),
                            ),
                        ],
                      ),
                    ),
                  ),
                if (controller.profiles.isEmpty)
                  const ListTile(title: Text('No saved SSH hosts')),
                for (final profile in controller.profiles)
                  Card(
                    key: ValueKey(profile.id),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            profile.label,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          Text(
                              '${profile.user}@${profile.hostName}:${profile.port}'),
                          Align(
                            alignment: Alignment.centerRight,
                            child: Wrap(
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                IconButton(
                                  tooltip: 'Edit host',
                                  onPressed:
                                      connecting ? null : () => _edit(profile),
                                  icon: const Icon(Icons.edit_outlined),
                                ),
                                IconButton(
                                  tooltip: 'Delete host',
                                  onPressed: connecting
                                      ? null
                                      : () => _delete(profile),
                                  icon: const Icon(Icons.delete_outline),
                                ),
                                TextButton(
                                  onPressed: connecting
                                      ? null
                                      : () => _connect(profile),
                                  child: const Text('Connect'),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
