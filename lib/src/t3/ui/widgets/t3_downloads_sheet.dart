import 'dart:async';

import 'package:flutter/material.dart';

import '../../../transport/download_queue.dart';

class T3DownloadsSheet extends StatefulWidget {
  const T3DownloadsSheet({
    required this.queue,
    required this.onOpenDownload,
    this.location,
    this.downloadFolder,
    this.onOpenFolder,
    this.onChangeFolder = PublicDownloadStorage.syncFolder,
    super.key,
  });

  final DownloadQueue queue;
  final Future<void> Function(DownloadEntry) onOpenDownload;
  final String? location;
  final String? downloadFolder;
  final Future<void> Function()? onOpenFolder;
  final Future<void> Function(String folder)? onChangeFolder;

  @override
  State<T3DownloadsSheet> createState() => _T3DownloadsSheetState();
}

class _T3DownloadsSheetState extends State<T3DownloadsSheet> {
  String? _error;
  String? _updatedFolder;

  @override
  void didUpdateWidget(T3DownloadsSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.location != oldWidget.location ||
        widget.downloadFolder != oldWidget.downloadFolder) {
      _updatedFolder = null;
    }
  }

  Future<void> _openFolder() => _run(
        'Could not open downloads folder',
        widget.onOpenFolder ?? PublicDownloadStorage.showFolder,
      );

  Future<void> _changeFolder(Future<void> Function(String) change) async {
    final folder = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _DownloadFolderDialog(
        folder: _updatedFolder ??
            widget.downloadFolder ??
            PublicDownloadStorage.folder,
        onSave: change,
      ),
    );
    if (mounted && folder != null) {
      setState(() {
        _updatedFolder = folder;
        _error = null;
      });
    }
  }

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
    final location = switch (_updatedFolder) {
      final folder? => PublicDownloadStorage.locationFor(folder),
      null => widget.location ?? PublicDownloadStorage.currentLocation,
    };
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
                      IconButton(
                        tooltip: 'Open downloads folder',
                        icon: const Icon(Icons.folder_open_outlined),
                        onPressed: _openFolder,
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
                  Row(
                    children: [
                      Expanded(child: Text('Save to: $location')),
                      if (widget.onChangeFolder case final change?)
                        TextButton(
                          onPressed: () => _changeFolder(change),
                          child: const Text('Change'),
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
                onPressed: () => _run(
                  'Could not cancel download',
                  () => widget.queue.cancel(entry),
                ),
                child: const Text('Cancel'),
              ),
            if (entry.canRetry)
              TextButton(
                onPressed: () => _run(
                  'Could not retry download',
                  () => widget.queue.retry(entry),
                ),
                child: const Text('Retry'),
              ),
            if (entry.state == DownloadState.completed)
              Wrap(
                spacing: 8,
                children: [
                  TextButton(
                    onPressed: () => _run(
                      'Could not open download',
                      () => widget.onOpenDownload(entry),
                    ),
                    child: const Text('Open'),
                  ),
                  TextButton(
                    onPressed: _openFolder,
                    child: const Text('Show folder'),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class _DownloadFolderDialog extends StatefulWidget {
  const _DownloadFolderDialog({required this.folder, required this.onSave});

  final String folder;
  final Future<void> Function(String) onSave;

  @override
  State<_DownloadFolderDialog> createState() => _DownloadFolderDialogState();
}

class _DownloadFolderDialogState extends State<_DownloadFolderDialog> {
  late String _input = widget.folder;
  bool _saving = false;
  String? _saveError;

  Future<void> _save(String folder) async {
    setState(() {
      _saving = true;
      _saveError = null;
    });
    try {
      await widget.onSave(folder);
      if (mounted) Navigator.of(context).pop(folder);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _saveError = 'Could not change download folder: $error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    String? folder;
    try {
      folder = PublicDownloadStorage.normalizeFolder(_input);
    } on ArgumentError {
      // The field shows the validation error and Save stays disabled.
    }
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        title: const Text('Change download folder'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextFormField(
              initialValue: widget.folder,
              enabled: !_saving,
              decoration: InputDecoration(
                labelText: 'Subfolder',
                errorText: folder == null ? 'Invalid download folder' : null,
              ),
              onChanged: (value) => setState(() {
                _input = value;
                _saveError = null;
              }),
            ),
            if (folder != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(PublicDownloadStorage.locationFor(folder)),
              ),
            if (_saveError case final error?)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    error,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: _saving || folder == null ? null : () => _save(folder!),
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }
}
