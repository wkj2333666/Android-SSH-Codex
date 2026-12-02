import 'package:flutter/material.dart';

class WorkspacePane extends StatelessWidget {
  const WorkspacePane({
    required this.connectionStatus,
    required this.newConversationLabel,
    required this.onNewConversation,
    required this.conversationsLabel,
    required this.showProjects,
    required this.onShowProjectsChanged,
    required this.search,
    required this.onSearchChanged,
    required this.body,
    this.actions = const [],
    this.projectPicker,
    this.projectActions = const [],
    this.notices = const [],
    this.modeKey,
    super.key,
  });

  final Widget connectionStatus;
  final String newConversationLabel;
  final VoidCallback? onNewConversation;
  final String conversationsLabel;
  final bool showProjects;
  final ValueChanged<bool> onShowProjectsChanged;
  final TextEditingController search;
  final ValueChanged<String> onSearchChanged;
  final Widget body;
  final List<Widget> actions;
  final Widget? projectPicker;
  final List<Widget> projectActions;
  final List<Widget> notices;
  final Key? modeKey;

  @override
  Widget build(BuildContext context) => Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 8, 10),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Workspace',
                          style: Theme.of(context).textTheme.titleLarge),
                      const SizedBox(height: 3),
                      connectionStatus,
                    ],
                  ),
                ),
                ...actions,
                IconButton.filled(
                  tooltip: newConversationLabel,
                  onPressed: onNewConversation,
                  icon: const Icon(Icons.add),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
            child: SizedBox(
              width: double.infinity,
              child: SegmentedButton<bool>(
                key: modeKey,
                segments: [
                  const ButtonSegment(
                    value: true,
                    icon: Icon(Icons.folder_outlined),
                    label: Text('Projects'),
                  ),
                  ButtonSegment(
                    value: false,
                    icon: const Icon(Icons.history),
                    label: Text(conversationsLabel),
                  ),
                ],
                selected: {showProjects},
                onSelectionChanged: (selection) =>
                    onShowProjectsChanged(selection.single),
              ),
            ),
          ),
          if (showProjects && projectPicker != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 8, 10),
              child: Row(
                children: [
                  Expanded(child: projectPicker!),
                  ...projectActions,
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
            child: TextField(
              controller: search,
              onChanged: onSearchChanged,
              decoration: InputDecoration(
                hintText: 'Search ${conversationsLabel.toLowerCase()}',
                prefixIcon: const Icon(Icons.search),
              ),
            ),
          ),
          const Divider(height: 1),
          ...notices,
          Expanded(child: body),
        ],
      );
}

class WorkspaceProjectPicker extends StatelessWidget {
  const WorkspaceProjectPicker({
    required this.selectedId,
    required this.projects,
    required this.onChanged,
    super.key,
  });

  final String? selectedId;
  final Iterable<({String id, String name})> projects;
  final ValueChanged<String?>? onChanged;

  @override
  Widget build(BuildContext context) => DropdownButtonFormField<String>(
        key: ValueKey(selectedId),
        isExpanded: true,
        initialValue: selectedId,
        decoration: const InputDecoration(
          labelText: 'Project',
          prefixIcon: Icon(Icons.folder_outlined),
        ),
        hint: const Text('No project selected',
            maxLines: 1, overflow: TextOverflow.ellipsis),
        items: [
          for (final project in projects)
            DropdownMenuItem(
              value: project.id,
              child: Text(project.name,
                  maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged: onChanged,
      );
}

class WorkspaceSectionHeader extends StatelessWidget {
  const WorkspaceSectionHeader({
    required this.title,
    required this.subtitle,
    super.key,
  });

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) => ListTile(
        title: Text(title, style: Theme.of(context).textTheme.titleMedium),
        subtitle: Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
      );
}

class WorkspaceEmptySection extends StatelessWidget {
  const WorkspaceEmptySection({required this.message, super.key});

  final String message;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.all(24),
        child: Center(child: Text(message)),
      );
}

class WorkspaceNoConversationSelected extends StatelessWidget {
  const WorkspaceNoConversationSelected({required this.label, super.key});

  final String label;

  @override
  Widget build(BuildContext context) => Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.forum_outlined, size: 40),
            const SizedBox(height: 12),
            Text(label),
          ],
        ),
      );
}

class WorkspaceConversationRow extends StatelessWidget {
  const WorkspaceConversationRow({
    required this.title,
    required this.selected,
    required this.leading,
    required this.subtitle,
    required this.onTap,
    this.trailing = const Icon(Icons.chevron_right),
    super.key,
  });

  final String title;
  final bool selected;
  final Widget leading;
  final Widget subtitle;
  final VoidCallback? onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => ListTile(
        selected: selected,
        leading: leading,
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: subtitle,
        trailing: trailing,
        onTap: onTap,
      );
}

class WorkspaceActivityIcon extends StatelessWidget {
  const WorkspaceActivityIcon({
    required this.running,
    required this.color,
    super.key,
  });

  final bool running;
  final Color color;

  @override
  Widget build(BuildContext context) => SizedBox.square(
        dimension: 24,
        child: running
            ? CircularProgressIndicator(strokeWidth: 2.5, color: color)
            : Icon(Icons.circle_outlined, color: color, size: 20),
      );
}
