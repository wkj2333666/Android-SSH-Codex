import 'package:flutter/material.dart';

class T3ProviderBadge extends StatelessWidget {
  const T3ProviderBadge({
    required this.providerInstanceId,
    this.label,
    super.key,
  });

  final String providerInstanceId;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final driver = providerInstanceId.split('_').first;
    final (name, icon) = switch (driver) {
      'codex' => ('Codex', Icons.terminal),
      'antigravity' => ('Antigravity', Icons.auto_awesome),
      'claudeAgent' => ('Claude Agent', Icons.hub_outlined),
      _ => (providerInstanceId, Icons.extension_outlined),
    };

    return Chip(
      avatar: Icon(icon, size: 16),
      label: Text(
        label ?? (driver == providerInstanceId ? name : providerInstanceId),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      visualDensity: VisualDensity.compact,
    );
  }
}
