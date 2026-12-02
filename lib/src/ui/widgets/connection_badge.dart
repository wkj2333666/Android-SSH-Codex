import 'package:flutter/material.dart';

import '../../app_controller.dart';

class ConnectionBadge extends StatelessWidget {
  const ConnectionBadge({required this.phase, super.key});

  final RemoteConnectionPhase phase;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final (label, color) = switch (phase) {
      RemoteConnectionPhase.connected => ('Connected', colors.primary),
      RemoteConnectionPhase.connecting ||
      RemoteConnectionPhase.reconnecting =>
        ('Connecting', colors.tertiary),
      RemoteConnectionPhase.disconnected => ('Offline', colors.outline),
    };
    return WorkspaceConnectionStatus(label: label, color: color);
  }
}

class WorkspaceConnectionStatus extends StatelessWidget {
  const WorkspaceConnectionStatus({
    required this.label,
    required this.color,
    super.key,
  });

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 7),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelMedium,
            ),
          ),
        ],
      );
}
