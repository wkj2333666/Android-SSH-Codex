import 'package:flutter/material.dart';

enum T3ProjectCreateMode { newFolder, existingPath }

final class T3ProjectCreateDraft {
  const T3ProjectCreateDraft({
    required this.mode,
    required this.title,
    this.workspaceRoot,
    this.createWorkspaceRootIfMissing = false,
  });

  final T3ProjectCreateMode mode;
  final String title;
  final String? workspaceRoot;
  final bool createWorkspaceRootIfMissing;
}

class T3ProjectEditorDialog extends StatefulWidget {
  const T3ProjectEditorDialog._({this.initialTitle});

  final String? initialTitle;

  static Future<T3ProjectCreateDraft?> showCreate(BuildContext context) =>
      showDialog<T3ProjectCreateDraft>(
        context: context,
        builder: (context) => const T3ProjectEditorDialog._(),
      );

  static Future<String?> showRename(
    BuildContext context, {
    required String initialTitle,
  }) =>
      showDialog<String>(
        context: context,
        builder: (context) =>
            T3ProjectEditorDialog._(initialTitle: initialTitle),
      );

  @override
  State<T3ProjectEditorDialog> createState() => _T3ProjectEditorDialogState();
}

class _T3ProjectEditorDialogState extends State<T3ProjectEditorDialog> {
  late final _title = TextEditingController(text: widget.initialTitle);
  final _path = TextEditingController();
  T3ProjectCreateMode _mode = T3ProjectCreateMode.newFolder;
  bool _createFolder = false;

  // The path is interpreted by the remote host, which may use Windows paths.
  static final _windowsRoot = RegExp(r'^(?:[A-Za-z]:[/\\]|\\\\[^\\]+\\[^\\]+)');

  bool get _renaming => widget.initialTitle != null;

  @override
  void dispose() {
    _title.dispose();
    _path.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final existing = !_renaming && _mode == T3ProjectCreateMode.existingPath;
    final title = _title.text.trim();
    final path = _path.text.trim();
    final absolutePath = path.startsWith('/') || _windowsRoot.hasMatch(path);
    final canSubmit = title.isNotEmpty && (!existing || absolutePath);
    return AlertDialog(
      scrollable: true,
      title: Text(_renaming ? 'Rename project' : 'Create project'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          if (!_renaming)
            SegmentedButton<T3ProjectCreateMode>(
              segments: const [
                ButtonSegment(
                  value: T3ProjectCreateMode.newFolder,
                  label: Text('New folder'),
                ),
                ButtonSegment(
                  value: T3ProjectCreateMode.existingPath,
                  label: Text('Existing folder'),
                ),
              ],
              showSelectedIcon: false,
              selected: {_mode},
              onSelectionChanged: (modes) =>
                  setState(() => _mode = modes.single),
            ),
          TextField(
            controller: _title,
            autofocus: _renaming,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: _renaming || existing ? 'Title' : 'Project name',
            ),
          ),
          if (existing) ...[
            TextField(
              controller: _path,
              autocorrect: false,
              enableSuggestions: false,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: 'Remote folder path',
                errorText: path.isNotEmpty && !absolutePath
                    ? 'Enter an absolute path.'
                    : null,
              ),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: const Text('Create folder if missing'),
              value: _createFolder,
              onChanged: (value) => setState(() => _createFolder = value!),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: canSubmit
              ? () {
                  if (_renaming) {
                    Navigator.pop(context, title);
                  } else {
                    Navigator.pop(
                      context,
                      T3ProjectCreateDraft(
                        mode: _mode,
                        title: title,
                        workspaceRoot: existing ? path : null,
                        createWorkspaceRootIfMissing: existing && _createFolder,
                      ),
                    );
                  }
                }
              : null,
          child: Text(_renaming ? 'Save' : 'Create'),
        ),
      ],
    );
  }
}
