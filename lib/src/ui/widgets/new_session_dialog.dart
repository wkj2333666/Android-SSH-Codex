import 'package:flutter/material.dart';

class NewSessionDialog extends StatelessWidget {
  const NewSessionDialog({
    required this.title,
    required this.content,
    required this.submitLabel,
    required this.onSubmit,
    required this.onCancel,
    super.key,
  });

  final String title;
  final Widget content;
  final String submitLabel;
  final VoidCallback? onSubmit;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 480,
          child: SingleChildScrollView(child: content),
        ),
        actions: [
          TextButton(
            onPressed: onCancel,
            child: const Text('Cancel'),
          ),
          FilledButton.icon(
            onPressed: onSubmit,
            icon: const Icon(Icons.arrow_forward),
            label: Text(submitLabel),
          ),
        ],
      );
}

class SessionProjectSummary extends StatelessWidget {
  const SessionProjectSummary({
    required this.name,
    required this.path,
    super.key,
  });

  final String name;
  final String path;

  @override
  Widget build(BuildContext context) => ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.folder_outlined),
        title: Text(name),
        subtitle: Text(path),
      );
}
