import 'dart:async';

import 'package:flutter/material.dart';

import 't3_provider_badge.dart';

final class T3SubagentSummary {
  const T3SubagentSummary({
    required this.threadId,
    required this.title,
    required this.status,
    required this.isActive,
    required this.providerInstanceId,
    this.model,
    this.updatedAt,
    this.resultPreview,
  });

  final String threadId;
  final String title;
  final String status;
  final bool isActive;
  final String providerInstanceId;
  final String? model;
  final DateTime? updatedAt;
  final String? resultPreview;
}

class T3SubagentsSheet extends StatefulWidget {
  const T3SubagentsSheet({
    required this.loadSubagents,
    required this.onSelectThread,
    this.initialSubagents = const [],
    this.activeThreadId,
    super.key,
  });

  final Future<List<T3SubagentSummary>> Function() loadSubagents;
  final Future<void> Function(String threadId) onSelectThread;
  final List<T3SubagentSummary> initialSubagents;
  final String? activeThreadId;

  @override
  State<T3SubagentsSheet> createState() => _T3SubagentsSheetState();
}

class _T3SubagentsSheetState extends State<T3SubagentsSheet> {
  final _search = TextEditingController();
  late List<T3SubagentSummary> _subagents;
  bool _loading = false;
  String? _openingThreadId;
  String? _loadError;
  String? _openError;

  bool get _opening => _openingThreadId != null;

  @override
  void initState() {
    super.initState();
    _subagents = _sorted(widget.initialSubagents);
    unawaited(_load());
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  List<T3SubagentSummary> _sorted(List<T3SubagentSummary> subagents) {
    return [...subagents]..sort((a, b) {
        if (a.isActive != b.isActive) return a.isActive ? -1 : 1;

        final byUpdate = switch ((a.updatedAt, b.updatedAt)) {
          (final DateTime aDate, final DateTime bDate) =>
            bDate.compareTo(aDate),
          (null, null) => 0,
          (null, _) => 1,
          (_, null) => -1,
        };
        if (byUpdate != 0) return byUpdate;

        final byTitle = a.title.compareTo(b.title);
        return byTitle == 0 ? a.threadId.compareTo(b.threadId) : byTitle;
      });
  }

  Future<void> _load() async {
    if (_loading || _opening) return;
    setState(() {
      _loading = true;
      _loadError = null;
      _openError = null;
    });
    try {
      final subagents = await Future.microtask(widget.loadSubagents);
      if (mounted) setState(() => _subagents = _sorted(subagents));
    } catch (failure) {
      if (mounted) {
        setState(() => _loadError = 'Could not load subagents. $failure');
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _openThread(String threadId) async {
    if (_opening) return;
    setState(() {
      _openingThreadId = threadId;
      _openError = null;
    });
    try {
      await widget.onSelectThread(threadId);
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop();
      }
    } catch (failure) {
      if (mounted) {
        setState(() => _openError = 'Could not open subagent thread. $failure');
      }
    } finally {
      if (mounted) setState(() => _openingThreadId = null);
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
                spacing: 8,
                children: [
                  Text('Subagents', style: theme.textTheme.titleLarge),
                  if (_subagents.isNotEmpty)
                    Badge(label: Text('${_subagents.length}')),
                  const Spacer(),
                  IconButton(
                    tooltip: 'Refresh',
                    onPressed: _loading || _opening ? null : _load,
                    icon: const Icon(Icons.refresh),
                  ),
                ],
              ),
              if (_subagents.isNotEmpty)
                TextField(
                  key: const Key('t3-subagents-search'),
                  controller: _search,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    isDense: true,
                    prefixIcon: const Icon(Icons.search),
                    hintText: 'Filter subagents',
                    suffixIcon: _search.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Clear filter',
                            icon: const Icon(Icons.clear),
                            onPressed: () => setState(_search.clear),
                          ),
                  ),
                ),
              if (_loading && _subagents.isNotEmpty)
                const LinearProgressIndicator(minHeight: 2),
              if (_openError != null ||
                  (_loadError != null && _subagents.isNotEmpty))
                _inlineErrors(theme.colorScheme),
              Expanded(child: _body(theme.colorScheme)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _inlineErrors(ColorScheme colors) {
    return Material(
      color: colors.errorContainer,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          spacing: 8,
          children: [
            Expanded(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 72),
                child: SingleChildScrollView(
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      [_loadError, _openError].nonNulls.join('\n'),
                      style: TextStyle(color: colors.onErrorContainer),
                    ),
                  ),
                ),
              ),
            ),
            if (_loadError != null)
              TextButton(
                onPressed: _loading || _opening ? null : _load,
                child: const Text('Retry'),
              ),
          ],
        ),
      ),
    );
  }

  Widget _body(ColorScheme colors) {
    if (_subagents.isNotEmpty) {
      final query = _search.text.trim().toLowerCase();
      final filtered = query.isEmpty
          ? _subagents
          : _subagents.where((summary) {
              return [
                summary.title,
                summary.model,
                summary.providerInstanceId,
                summary.status,
                summary.threadId,
              ].nonNulls.any((value) => value.toLowerCase().contains(query));
            }).toList();
      if (filtered.isEmpty) {
        return const Center(child: Text('No matching subagents'));
      }
      return ListView.builder(
        itemCount: filtered.length,
        itemBuilder: (context, index) => _subagentCard(colors, filtered[index]),
      );
    }
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_loadError case final error?) {
      return Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Semantics(
                liveRegion: true,
                child: Text(error, style: TextStyle(color: colors.error)),
              ),
              TextButton(
                onPressed: _loading || _opening ? null : _load,
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    }
    return const Center(child: Text('No subagents in this thread'));
  }

  Widget _subagentCard(ColorScheme colors, T3SubagentSummary summary) {
    const spinner = SizedBox.square(
      dimension: 18,
      child: CircularProgressIndicator(strokeWidth: 2),
    );

    return Card(
      key: ValueKey(summary.threadId),
      child: ListTile(
        selected: summary.threadId == widget.activeThreadId,
        onTap: _opening ? null : () => _openThread(summary.threadId),
        leading: summary.isActive
            ? spinner
            : switch (summary.status) {
                'completed' => const Icon(Icons.check_circle_outline),
                'failed' => Icon(Icons.error_outline, color: colors.error),
                'interrupted' ||
                'cancelled' =>
                  const Icon(Icons.stop_circle_outlined),
                _ => const Icon(Icons.hub_outlined),
              },
        title: Text(
          summary.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 4,
          children: [
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 6,
              runSpacing: 2,
              children: [
                T3ProviderBadge(providerInstanceId: summary.providerInstanceId),
                if (summary.model case final model?
                    when model.trim().isNotEmpty)
                  Text(model, maxLines: 1, overflow: TextOverflow.ellipsis),
                Text(summary.status),
              ],
            ),
            if (summary.resultPreview case final preview?
                when preview.trim().isNotEmpty)
              Text(preview, maxLines: 2, overflow: TextOverflow.ellipsis),
          ],
        ),
        trailing: _openingThreadId == summary.threadId
            ? spinner
            : const Icon(Icons.chevron_right),
      ),
    );
  }
}
