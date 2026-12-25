import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

final class T3RepoDiffViewData {
  const T3RepoDiffViewData({
    required this.name,
    required this.relativePath,
    required this.diff,
  });

  final String name;
  final String relativePath;
  final String diff;
}

final class T3DiffViewData {
  const T3DiffViewData({required this.diff, this.repositories = const []});

  final String diff;
  final List<T3RepoDiffViewData> repositories;
}

class T3DiffSheet extends StatefulWidget {
  const T3DiffSheet({
    required this.threadTitle,
    required this.loadDiff,
    super.key,
  });

  final String threadTitle;
  final Future<T3DiffViewData> Function({required bool ignoreWhitespace})
      loadDiff;

  @override
  State<T3DiffSheet> createState() => _T3DiffSheetState();
}

class _T3DiffSheetState extends State<T3DiffSheet> {
  bool _ignoreWhitespace = false;
  int _loadRevision = 0;
  T3DiffViewData? _data;
  String? _loadError;
  String? _copyError;
  String? _repositoryPath;
  String _visibleDiff = '';
  List<String> _lines = const [];

  @override
  void initState() {
    super.initState();
    unawaited(_load(ignoreWhitespace: false));
  }

  Future<void> _load({required bool ignoreWhitespace}) async {
    final revision = ++_loadRevision;
    setState(() {
      _ignoreWhitespace = ignoreWhitespace;
      _data = null;
      _loadError = null;
      _copyError = null;
      _visibleDiff = '';
      _lines = const [];
    });
    try {
      final data = await widget.loadDiff(ignoreWhitespace: ignoreWhitespace);
      if (!mounted || revision != _loadRevision) return;
      final repository = data.repositories
          .where((repo) => repo.relativePath == _repositoryPath)
          .firstOrNull;
      setState(() {
        _data = data;
        _selectDiff(
          repository ??
              (data.diff.isEmpty ? data.repositories.firstOrNull : null),
        );
      });
    } catch (failure) {
      if (!mounted || revision != _loadRevision) return;
      setState(() => _loadError = 'Could not load diff. $failure');
    }
  }

  void _selectDiff(T3RepoDiffViewData? repository) {
    _repositoryPath = repository?.relativePath;
    _visibleDiff = repository?.diff ?? _data!.diff;
    _lines = const LineSplitter().convert(_visibleDiff);
    _copyError = null;
  }

  Future<void> _copy() async {
    setState(() => _copyError = null);
    try {
      await Clipboard.setData(ClipboardData(text: _visibleDiff));
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('Diff copied')));
    } catch (failure) {
      if (mounted) setState(() => _copyError = 'Could not copy diff. $failure');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final data = _data;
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
                      'Diff · ${widget.threadTitle}',
                      style: theme.textTheme.titleLarge,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Copy',
                    onPressed: _visibleDiff.isEmpty ? null : _copy,
                    icon: const Icon(Icons.copy),
                  ),
                ],
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: FilterChip(
                  label: const Text('Ignore whitespace'),
                  selected: _ignoreWhitespace,
                  onSelected: (selected) => _load(ignoreWhitespace: selected),
                ),
              ),
              if (data != null && data.repositories.isNotEmpty)
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    spacing: 8,
                    children: [
                      if (data.diff.isNotEmpty)
                        ChoiceChip(
                          label: const Text('Thread'),
                          selected: _repositoryPath == null,
                          onSelected: (_) => setState(() => _selectDiff(null)),
                        ),
                      for (final repository in data.repositories)
                        Tooltip(
                          message: repository.relativePath,
                          child: ChoiceChip(
                            label: Text(repository.name),
                            selected:
                                _repositoryPath == repository.relativePath,
                            onSelected: (_) =>
                                setState(() => _selectDiff(repository)),
                          ),
                        ),
                    ],
                  ),
                ),
              if (_copyError case final error?)
                Semantics(
                  liveRegion: true,
                  child: Text(
                    error,
                    style: TextStyle(color: theme.colorScheme.error),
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
              TextButton(
                onPressed: () => _load(ignoreWhitespace: _ignoreWhitespace),
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    }
    if (_data == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_visibleDiff.isEmpty) return const Center(child: Text('No changes'));

    return ListView.builder(
      key: ValueKey((_loadRevision, _repositoryPath)),
      itemCount: _lines.length,
      itemBuilder: (context, index) {
        final line = _lines[index];
        final colors = theme.colorScheme;
        final color = switch (line) {
          _
              when line.startsWith('diff --git ') ||
                  line.startsWith('+++ ') ||
                  line.startsWith('--- ') =>
            colors.onSurfaceVariant,
          _ when line.startsWith('@@') => colors.primary,
          _ when line.startsWith('+') => theme.brightness == Brightness.dark
              ? Colors.green.shade300
              : Colors.green.shade800,
          _ when line.startsWith('-') => colors.error,
          _ => colors.onSurface,
        };
        return SelectableText(
          line,
          style: theme.textTheme.bodySmall?.copyWith(
            fontFamily: 'monospace',
            color: color,
          ),
        );
      },
    );
  }
}
