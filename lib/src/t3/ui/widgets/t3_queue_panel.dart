import 'package:flutter/material.dart';

import '../../model/t3_queue_commands.dart';

class T3QueuePanel extends StatefulWidget {
  const T3QueuePanel({
    required this.queuedRuns,
    required this.activeRunningRunId,
    required this.queueHeld,
    required this.enabled,
    required this.onPromoteToSteer,
    required this.onEdit,
    required this.onCancel,
    required this.onResumeQueue,
    super.key,
  });

  final List<T3QueuedRunView> queuedRuns;
  final String? activeRunningRunId;
  final bool queueHeld;
  final bool enabled;
  final Future<void> Function(String queuedRunId, String targetRunId)
      onPromoteToSteer;
  final Future<void> Function(String queuedRunId, String newText) onEdit;
  final Future<void> Function(String queuedRunId) onCancel;
  final Future<void> Function() onResumeQueue;

  @override
  State<T3QueuePanel> createState() => _T3QueuePanelState();
}

class _T3QueuePanelState extends State<T3QueuePanel> {
  bool _busy = false;
  String? _error;

  bool get _canAct => widget.enabled && !_busy;

  Future<void> _perform(String action, Future<void> Function() callback) async {
    if (!_canAct) return;
    setState(() {
      _busy = true;
      _error = null;
    });

    String? error;
    try {
      await callback();
    } catch (failure) {
      error = 'Could not $action. $failure';
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = error;
        });
      }
    }
  }

  Future<void> _edit(T3QueuedRunView queuedRun) async {
    if (!_canAct) return;
    var draft = queuedRun.prompt;
    final text = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Edit queued message'),
        scrollable: true,
        content: TextFormField(
          initialValue: draft,
          autofocus: true,
          minLines: 2,
          maxLines: 6,
          keyboardType: TextInputType.multiline,
          decoration: const InputDecoration(labelText: 'Prompt'),
          onChanged: (value) => draft = value,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, draft),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (!mounted || text == null) return;
    await _perform(
        'edit queued run', () => widget.onEdit(queuedRun.run.id, text));
  }

  @override
  Widget build(BuildContext context) {
    final queuedRuns = widget.queuedRuns;
    if (queuedRuns.isEmpty && !widget.queueHeld) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final targetRunId = widget.activeRunningRunId;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              children: [
                Text('${queuedRuns.length} queued',
                    style: theme.textTheme.titleSmall),
                if (widget.queueHeld)
                  TextButton(
                    onPressed: _canAct
                        ? () => _perform('resume queue', widget.onResumeQueue)
                        : null,
                    child: const Text('Resume queue'),
                  ),
              ],
            ),
            if (_error case final error?)
              Semantics(
                liveRegion: true,
                child: Text(error,
                    style: TextStyle(color: theme.colorScheme.error)),
              ),
            if (queuedRuns.isNotEmpty)
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 180),
                child: ListView.separated(
                  primary: false,
                  shrinkWrap: true,
                  itemCount: queuedRuns.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final queuedRun = queuedRuns[index];
                    final runId = queuedRun.run.id;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(queuedRun.prompt,
                            maxLines: 2, overflow: TextOverflow.ellipsis),
                        Wrap(
                          spacing: 8,
                          children: [
                            TextButton(
                              onPressed: _canAct && targetRunId != null
                                  ? () => _perform(
                                      'steer queued run',
                                      () => widget.onPromoteToSteer(
                                          runId, targetRunId))
                                  : null,
                              child: const Text('Steer now'),
                            ),
                            TextButton(
                              onPressed:
                                  _canAct ? () => _edit(queuedRun) : null,
                              child: const Text('Edit'),
                            ),
                            TextButton(
                              onPressed: _canAct
                                  ? () => _perform('cancel queued run',
                                      () => widget.onCancel(runId))
                                  : null,
                              child: const Text('Cancel'),
                            ),
                          ],
                        ),
                      ],
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}
