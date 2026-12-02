import 'package:flutter/material.dart';

bool isWideWorkspace(BuildContext context) =>
    MediaQuery.sizeOf(context).width >= 800;

class WorkspaceNavigation extends StatelessWidget {
  const WorkspaceNavigation({
    required this.appLabel,
    required this.conversationsLabel,
    required this.selectedIndex,
    required this.onSelected,
    this.desktopActions,
    super.key,
  });

  final String appLabel;
  final String conversationsLabel;
  final int selectedIndex;
  final ValueChanged<int> onSelected;
  final List<Widget>? desktopActions;

  @override
  Widget build(BuildContext context) {
    final destinations = [
      const NavigationDestination(
        icon: Icon(Icons.dns_outlined),
        selectedIcon: Icon(Icons.dns),
        label: 'Hosts',
      ),
      NavigationDestination(
        icon: const Icon(Icons.forum_outlined),
        selectedIcon: const Icon(Icons.forum),
        label: conversationsLabel,
      ),
    ];
    final actions = desktopActions;
    if (actions == null) {
      return NavigationBar(
        height: 56,
        selectedIndex: selectedIndex,
        onDestinationSelected: onSelected,
        destinations: destinations,
      );
    }
    return SizedBox(
      key: const Key('compact-navigation'),
      width: 72,
      child: SafeArea(
        child: SingleChildScrollView(
          child: Column(
            children: [
              const SizedBox(height: 12),
              Tooltip(
                message: appLabel,
                child: const Padding(
                  padding: EdgeInsets.all(12),
                  child: Icon(Icons.terminal, size: 22),
                ),
              ),
              for (final (index, destination) in destinations.indexed)
                IconButton(
                  tooltip: destination.label,
                  icon: destination.icon,
                  selectedIcon: destination.selectedIcon,
                  isSelected: index == selectedIndex,
                  onPressed: () => onSelected(index),
                ),
              const Divider(indent: 12, endIndent: 12),
              ...actions,
              const SizedBox(height: 12),
            ],
          ),
        ),
      ),
    );
  }
}
