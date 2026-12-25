import 'dart:async';

import 'package:flutter/material.dart';

import '../../model/t3_shell_models.dart';

final class T3ArchivedThreadsData {
  const T3ArchivedThreadsData({required this.projects, required this.threads});

  final List<T3ProjectShell> projects;
  final List<T3ThreadShell> threads;
}

class T3ArchivedThreadsSheet extends StatefulWidget {
  const T3ArchivedThreadsSheet({
    required this.loadArchived,
    required this.onUnarchive,
    required this.onDelete,
    super.key,
  });

  final Future<T3ArchivedThreadsData> Function() loadArchived;
  final Future<void> Function(String threadId) onUnarchive;
  final Future<void> Function(String threadId) onDelete;

  @override
  State<T3ArchivedThreadsSheet> createState() => _T3ArchivedThreadsSheetState();
}

class _T3ArchivedThreadsSheetState extends State<T3ArchivedThreadsSheet> {
  final _busyThreads = <String>{};
  List<T3ThreadShell> _threads = [];
  Map<String, String> _projectTitles = {};
  bool _loading = false;
  String? _loadError;
  String? _actionError;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    if (_loading || _busyThreads.isNotEmpty) return;
    setState(() {
      _loading = true;
      _loadError = null;
      _actionError = null;
    });
    try {
      final data = await widget.loadArchived();
      if (!mounted) return;
      setState(() {
        _threads = [...data.threads]
          ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
        _projectTitles = {
          for (final project in data.projects) project.id: project.title,
        };
      });
    } catch (failure) {
      if (mounted) {
        setState(
          () => _loadError = 'Could not load archived threads. $failure',
        );
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _act(
    String threadId,
    String action,
    Future<void> Function(String threadId) callback,
  ) async {
    if (_loading || !_busyThreads.add(threadId)) return;
    setState(() => _actionError = null);
    try {
      await callback(threadId);
      if (mounted) {
        setState(() => _threads.removeWhere((t) => t.id == threadId));
      }
    } catch (failure) {
      if (mounted) {
        setState(() => _actionError = 'Could not $action thread. $failure');
      }
    } finally {
      if (mounted) setState(() => _busyThreads.remove(threadId));
    }
  }

  Future<void> _confirmDelete(T3ThreadShell thread) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete thread permanently?'),
        content: Text(thread.title),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (mounted && confirmed == true) {
      await _act(thread.id, 'delete', widget.onDelete);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      top: false,
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.8,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 8,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Archived threads',
                      style: theme.textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Refresh',
                    onPressed:
                        _loading || _busyThreads.isNotEmpty ? null : _load,
                    icon: const Icon(Icons.refresh),
                  ),
                ],
              ),
              if (_actionError case final error?)
                Material(
                  color: theme.colorScheme.errorContainer,
                  borderRadius: BorderRadius.circular(8),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 96),
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(12),
                      child: Semantics(
                        liveRegion: true,
                        child: Text(
                          error,
                          style: TextStyle(
                            color: theme.colorScheme.onErrorContainer,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              Expanded(child: _body(theme)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _body(ThemeData theme) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_loadError case final error?) {
      return Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Semantics(
                liveRegion: true,
                child: Text(
                  error,
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              ),
              TextButton(onPressed: _load, child: const Text('Retry')),
            ],
          ),
        ),
      );
    }
    if (_threads.isEmpty) {
      return const Center(child: Text('No archived threads'));
    }

    return ListView.builder(
      itemCount: _threads.length,
      itemBuilder: (context, index) => _threadCard(theme, _threads[index]),
    );
  }

  Widget _threadCard(ThemeData theme, T3ThreadShell thread) {
    final busy = _busyThreads.contains(thread.id);
    return Card(
      key: ValueKey(thread.id),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 4,
          children: [
            Text(thread.title, style: theme.textTheme.titleSmall),
            if (_projectTitles[thread.projectId] case final project?)
              Text(project),
            Text(thread.modelSelection.model),
            Wrap(
              spacing: 8,
              children: [
                OutlinedButton(
                  onPressed: busy
                      ? null
                      : () => _act(thread.id, 'unarchive', widget.onUnarchive),
                  child: const Text('Unarchive'),
                ),
                TextButton(
                  onPressed: busy ? null : () => _confirmDelete(thread),
                  child: const Text('Delete'),
                ),
              ],
            ),
            if (busy) const LinearProgressIndicator(),
          ],
        ),
      ),
    );
  }
}
