import 'dart:async';

import 'package:flutter/material.dart';

import '../../../transport/download_queue.dart';

class T3DownloadsSheet extends StatefulWidget {
  const T3DownloadsSheet({
    required this.queue,
    required this.onOpenDownload,
    super.key,
  });

  final DownloadQueue queue;
  final Future<void> Function(DownloadEntry) onOpenDownload;

  @override
  State<T3DownloadsSheet> createState() => _T3DownloadsSheetState();
}

class _T3DownloadsSheetState extends State<T3DownloadsSheet> {
  String? _error;

  Future<void> _run(String action, FutureOr<void> Function() run) async {
    setState(() => _error = null);
    try {
      await run();
    } catch (error) {
      if (mounted) setState(() => _error = '$action: $error');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final queue = widget.queue;
    return SafeArea(
      top: false,
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.8,
        child: ListenableBuilder(
          listenable: queue,
          builder: (context, _) {
            final entries = queue.entries;
            final finished = entries.where((entry) => !entry.active);
            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text('Downloads',
                            style: theme.textTheme.titleLarge),
                      ),
                      if (finished.isNotEmpty)
                        TextButton(
                          onPressed: () =>
                              _run('Could not clear downloads', () {
                            for (final entry in finished) {
                              queue.removeFromHistory(entry);
                            }
                          }),
                          child: const Text('Clear finished'),
                        ),
                    ],
                  ),
                  if (_error case final error?)
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 96),
                      child: SingleChildScrollView(
                        child: Semantics(
                          liveRegion: true,
                          child: Text(error,
                              style: TextStyle(color: theme.colorScheme.error)),
                        ),
                      ),
                    ),
                  Expanded(
                    child: entries.isEmpty
                        ? const Center(child: Text('No downloads yet'))
                        : ListView.builder(
                            padding: const EdgeInsets.only(bottom: 12),
                            itemCount: entries.length,
                            itemBuilder: (context, index) =>
                                _entry(entries[index]),
                          ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _entry(DownloadEntry entry) {
    final theme = Theme.of(context);
    final progress = entry.progress;
    final total = progress.total;
    final fraction = total == null || total <= 0
        ? null
        : (progress.received / total).clamp(0.0, 1.0);
    final status = switch (entry.state) {
      DownloadState.queued => 'Queued',
      DownloadState.transferring => 'Transferring',
      DownloadState.saving => 'Saving',
      DownloadState.completed => 'Completed',
      DownloadState.failed => 'Failed',
      DownloadState.cancelled => 'Cancelled',
    };
    return Card(
      key: ObjectKey(entry),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(entry.name, style: theme.textTheme.titleSmall),
            Text(entry.hostLabel),
            Chip(label: Text(status)),
            if (entry.active) LinearProgressIndicator(value: fraction),
            Text(total == null
                ? '${progress.received} B'
                : '${progress.received} B / $total B'),
            if (entry.state == DownloadState.failed)
              Text(entry.error ?? 'Download failed.',
                  style: TextStyle(color: theme.colorScheme.error)),
            if (entry.canCancel)
              TextButton(
                onPressed: () => _run('Could not cancel download',
                    () => widget.queue.cancel(entry)),
                child: const Text('Cancel'),
              ),
            if (entry.canRetry)
              TextButton(
                onPressed: () => _run('Could not retry download',
                    () => widget.queue.retry(entry)),
                child: const Text('Retry'),
              ),
            if (entry.state == DownloadState.completed)
              TextButton(
                onPressed: () => _run('Could not open download',
                    () => widget.onOpenDownload(entry)),
                child: const Text('Open'),
              ),
          ],
        ),
      ),
    );
  }
}
