import 'package:flutter/material.dart';

import '../../diagnostics.dart';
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
      _showError('save SSH host', error);
    }
  }

  Future<void> _delete(HostProfile profile) async {
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Remove host?'),
          content: Text('Remove ${profile.label} and its stored credentials?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Remove'),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
      await widget.controller.deleteProfile(profile.id);
    } catch (error) {
      _showError('remove SSH host', error);
    }
  }

  Future<void> _connect(
    HostProfile profile, {
    bool allowAutoStart = false,
  }) async {
    // Automatic reconnects can prompt after the host screen has been removed.
    final navigator = Navigator.of(context);
    try {
      await widget.controller.connectHost(
        profile,
        onHostKey: (challenge) => _confirmHostKey(navigator, challenge),
        allowAutoStart: allowAutoStart,
      );
    } catch (error) {
      _showError('connect to SSH host', error);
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

  void _showError(String action, Object error) {
    if (!mounted) {
      Diagnostics.record('t3.hostActionFailed', {
        'action': action,
        ...Diagnostics.errorFields(error),
      });
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Could not $action. $error')),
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
    final reconnecting = controller.phase == T3ConnectionPhase.reconnecting;
    final error = controller.lastError;
    final host = controller.selectedHost;
    final profiles = controller.profiles;
    final theme = Theme.of(context);

    final notices = [
      if (connecting)
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text('Connecting to ${host!.label}'),
              subtitle: Text(_stageLabel(controller.stage)),
            ),
            const LinearProgressIndicator(
              semanticsLabel: 'Connecting to SSH host',
            ),
          ],
        ),
      if (error != null)
        Card(
          color: theme.colorScheme.errorContainer,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: DefaultTextStyle.merge(
              style: TextStyle(color: theme.colorScheme.onErrorContainer),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 8,
                children: [
                  Text('Connection failed · ${_stageLabel(error.stage)}'),
                  SelectableText(error.message),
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
        ),
    ];

    return SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 920),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'SSH hosts',
                        style: theme.textTheme.headlineSmall,
                      ),
                    ),
                    FilledButton.icon(
                      onPressed: connecting ? null : () => _edit(),
                      icon: const Icon(Icons.add),
                      label: const Text('Add host'),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                Expanded(
                  child: profiles.isEmpty && notices.isEmpty
                      ? Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.lan_outlined,
                                size: 46,
                                color: theme.colorScheme.primary,
                              ),
                              const SizedBox(height: 16),
                              Text(
                                'Connect your first SSH host',
                                style: theme.textTheme.titleMedium,
                                textAlign: TextAlign.center,
                              ),
                            ],
                          ),
                        )
                      : ListView.separated(
                          itemCount: notices.length + profiles.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(height: 8),
                          itemBuilder: (context, index) {
                            if (index < notices.length) return notices[index];
                            final profile = profiles[index - notices.length];
                            final selected = host?.id == profile.id;
                            return _HostRow(
                              key: ValueKey(profile.id),
                              profile: profile,
                              selected: selected,
                              connected: selected && controller.isConnected,
                              onConnect:
                                  connecting || (selected && reconnecting)
                                      ? null
                                      : () => _connect(profile),
                              onEdit: connecting ? null : () => _edit(profile),
                              onRemove:
                                  connecting ? null : () => _delete(profile),
                            );
                          },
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

class _HostRow extends StatelessWidget {
  const _HostRow({
    required this.profile,
    required this.selected,
    required this.connected,
    required this.onConnect,
    required this.onEdit,
    required this.onRemove,
    super.key,
  });

  final HostProfile profile;
  final bool selected;
  final bool connected;
  final VoidCallback? onConnect;
  final VoidCallback? onEdit;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final avatar = CircleAvatar(
      child: Text(profile.label.characters.first.toUpperCase()),
    );
    final jump = profile.proxyJump;
    final identity = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(profile.label, maxLines: 1, overflow: TextOverflow.ellipsis),
        const SizedBox(height: 2),
        Text(
          '${profile.user}@${profile.hostName}:${profile.port}'
          '${jump == null ? '' : ' via ${jump.hostName}'}',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.bodyMedium,
        ),
      ],
    );
    final actions = [
      IconButton(
        tooltip: 'Edit host',
        onPressed: onEdit,
        icon: const Icon(Icons.edit_outlined),
      ),
      PopupMenuButton<String>(
        tooltip: 'Host actions',
        enabled: onRemove != null,
        onSelected: (_) => onRemove!(),
        itemBuilder: (_) => const [
          PopupMenuItem(value: 'remove', child: Text('Remove')),
        ],
      ),
      const SizedBox(width: 4),
      FilledButton.icon(
        onPressed: connected ? null : onConnect,
        icon: Icon(connected ? Icons.check : Icons.login, size: 18),
        label: Text(connected ? 'Connected' : 'Connect'),
      ),
    ];

    return Card(
      color: selected
          ? Theme.of(
              context,
            ).colorScheme.secondaryContainer.withValues(alpha: 0.45)
          : null,
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth >= 600) {
            return ListTile(
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 8,
              ),
              leading: avatar,
              title: identity,
              trailing: Wrap(spacing: 2, children: actions),
            );
          }
          return Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 12, 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    avatar,
                    const SizedBox(width: 12),
                    Expanded(child: identity),
                  ],
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerRight,
                  child: Wrap(
                    alignment: WrapAlignment.end,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: actions,
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
