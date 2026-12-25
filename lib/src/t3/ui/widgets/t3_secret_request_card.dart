import 'package:flutter/material.dart';

final class T3SecretFieldInput {
  const T3SecretFieldInput({
    required this.name,
    required this.label,
    this.placeholder,
    this.secret = true,
    this.optional = false,
  });

  final String name;
  final String label;
  final String? placeholder;
  final bool secret;
  final bool optional;
}

class T3SecretRequestCard extends StatefulWidget {
  const T3SecretRequestCard({
    required this.label,
    required this.reason,
    required this.secretStatus,
    this.delivery,
    this.url,
    this.placeholder,
    this.fields = const [],
    this.onSaveSingle,
    this.onSaveFields,
    this.onDecline,
    this.onOpenUrl,
    super.key,
  });

  final String label;
  final String reason;
  final String secretStatus;
  final String? delivery;
  final String? url;
  final String? placeholder;
  final List<T3SecretFieldInput> fields;
  final Future<void> Function(String secret)? onSaveSingle;
  final Future<void> Function(Map<String, String> values)? onSaveFields;
  final Future<void> Function()? onDecline;
  final Future<void> Function(Uri uri)? onOpenUrl;

  @override
  State<T3SecretRequestCard> createState() => _T3SecretRequestCardState();
}

class _T3SecretRequestCardState extends State<T3SecretRequestCard> {
  // A null key is the single-secret input.
  final _controllers = <String?, TextEditingController>{};
  final _visible = <String?>{};
  bool _submitting = false;
  String? _error;

  bool get _pending => widget.secretStatus == 'pending';

  @override
  void initState() {
    super.initState();
    _syncControllers();
  }

  @override
  void didUpdateWidget(T3SecretRequestCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncControllers();
    if (oldWidget.secretStatus != widget.secretStatus) _error = null;
  }

  void _syncControllers() {
    final names = <String?>{
      if (_pending)
        if (widget.fields.isEmpty)
          null
        else
          for (final field in widget.fields) field.name,
    };
    for (final name in _controllers.keys.toList()) {
      if (!names.contains(name)) {
        _controllers.remove(name)!.dispose();
        _visible.remove(name);
      }
    }
    for (final name in names) {
      _controllers.putIfAbsent(name, TextEditingController.new);
    }
  }

  @override
  void dispose() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _run(String action, Future<void> Function() callback) async {
    if (_submitting) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    String? error;
    try {
      await callback();
    } catch (failure) {
      error = 'Could not $action. $failure';
    }
    if (!mounted) return;
    setState(() {
      _submitting = false;
      _error = error;
    });
  }

  VoidCallback? _saveAction() {
    if (_submitting) return null;
    if (widget.fields.isEmpty) {
      final value = _controllers[null]!.text.trim();
      final save = widget.onSaveSingle;
      if (value.isEmpty || save == null) return null;
      return () => _run('save secret', () => save(value));
    }

    final save = widget.onSaveFields;
    if (save == null) return null;
    final values = <String, String>{};
    for (final field in widget.fields) {
      final value = _controllers[field.name]!.text.trim();
      if (value.isNotEmpty) {
        values[field.name] = value;
      } else if (!field.optional) {
        return null;
      }
    }
    return () => _run('save secrets', () => save(values));
  }

  Widget _input({
    required String? name,
    required String label,
    required String? placeholder,
    required bool secret,
  }) {
    final visible = _visible.contains(name);
    return TextField(
      key: ValueKey(name),
      controller: _controllers[name],
      enabled: !_submitting,
      obscureText: secret && !visible,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: !secret,
      onChanged: (_) => setState(() {}),
      decoration: InputDecoration(
        labelText: label,
        hintText: placeholder,
        suffixIcon: secret
            ? IconButton(
                tooltip: visible ? 'Hide secret' : 'Show secret',
                icon: Icon(visible ? Icons.visibility_off : Icons.visibility),
                onPressed: _submitting
                    ? null
                    : () => setState(() {
                          if (visible) {
                            _visible.remove(name);
                          } else {
                            _visible.add(name);
                          }
                        }),
              )
            : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final uri = widget.url == null ? null : Uri.tryParse(widget.url!);
    final openUrl = widget.onOpenUrl;
    final decline = widget.onDecline;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [
            Text(widget.label, style: theme.textTheme.titleSmall),
            Text(widget.reason),
            if (_pending) ...[
              if (widget.delivery == 'file')
                Text(
                  'Saved to owner-only file for shell commands',
                  style: theme.textTheme.bodySmall,
                ),
              if (uri != null &&
                  (uri.scheme == 'http' || uri.scheme == 'https') &&
                  uri.host.isNotEmpty &&
                  openUrl != null)
                TextButton.icon(
                  onPressed: _submitting
                      ? null
                      : () => _run('open page', () => openUrl(uri)),
                  icon: const Icon(Icons.open_in_new),
                  label: const Text('Open page'),
                ),
              if (widget.fields.isEmpty)
                _input(
                  name: null,
                  label: 'Secret',
                  placeholder: widget.placeholder,
                  secret: true,
                )
              else
                for (final field in widget.fields)
                  _input(
                    name: field.name,
                    label: field.optional
                        ? '${field.label} (optional)'
                        : field.label,
                    placeholder: field.placeholder,
                    secret: field.secret,
                  ),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  FilledButton(
                    onPressed: _saveAction(),
                    child: const Text('Save'),
                  ),
                  TextButton(
                    onPressed: _submitting || decline == null
                        ? null
                        : () => _run('decline secret request', decline),
                    child: const Text('Decline'),
                  ),
                ],
              ),
              if (_submitting) const LinearProgressIndicator(),
              if (_error case final error?)
                Semantics(
                  liveRegion: true,
                  child: Text(
                    error,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ),
            ] else
              Chip(
                label: Text(switch (widget.secretStatus) {
                  'saved' => 'Saved',
                  'declined' => 'Declined',
                  'cancelled' => 'Cancelled',
                  final status => status,
                }),
                visualDensity: VisualDensity.compact,
              ),
          ],
        ),
      ),
    );
  }
}
