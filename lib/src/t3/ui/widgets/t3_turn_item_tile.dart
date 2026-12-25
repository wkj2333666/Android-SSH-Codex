import 'dart:convert';

import 'package:flutter/material.dart';

import '../../../ui/widgets/markdown_content.dart';
import '../../../ui/widgets/timeline_item.dart';
import '../../model/t3_thread_models.dart';
import '../../model/t3_turn_item.dart';
import 't3_approval_card.dart';
import 't3_provider_badge.dart';
import 't3_user_input_card.dart';

class T3TurnItemTile extends StatelessWidget {
  const T3TurnItemTile({
    required this.item,
    this.inActivityGroup = false,
    this.runtimeRequest,
    this.onRespondApproval,
    this.onRespondUserInput,
    this.onDismissUserInput,
    super.key,
  });

  final T3TurnItem item;
  final bool inActivityGroup;
  final T3RuntimeRequest? runtimeRequest;
  final Future<void> Function(
    String requestId,
    T3ApprovalDecision decision,
    String? feedback,
  )? onRespondApproval;
  final Future<void> Function(
    String requestId,
    Map<String, List<String>> answers,
  )? onRespondUserInput;
  final Future<void> Function(String requestId)? onDismissUserInput;

  static String? groupedActivityLabel(T3TurnItem item) {
    // Tool calls and bookkeeping fail routinely (a missing file, a retried
    // MCP call). Keep them collapsed; their status shows in the details.
    final routine = item is T3DynamicToolItem || item is T3WorkNoteItem;
    if (!routine &&
        const {'failed', 'cancelled', 'interrupted'}.contains(item.status)) {
      return null;
    }
    final presentation = _activityPresentation(item);
    return presentation == null ? null : item.title ?? presentation.$1;
  }

  static (String, IconData)? _activityPresentation(T3TurnItem item) =>
      switch (item) {
        T3DynamicToolItem(:final toolName) => (
            toolName ?? 'Tool call',
            Icons.build_outlined,
          ),
        T3WorkNoteItem(:final type) => switch (type) {
            'checkpoint' => ('Checkpoint', Icons.flag_outlined),
            'notification' => ('Notification', Icons.notifications_none),
            'compaction' => ('Context compaction', Icons.compress),
            _ => ('Provider handoff', Icons.swap_horiz),
          },
        T3ReasoningItem() => ('Reasoning', Icons.psychology_outlined),
        T3CommandExecutionItem() => ('Command execution', Icons.terminal),
        T3FileChangeItem() => ('File change', Icons.edit_document),
        T3FileSearchItem() => ('File search', Icons.find_in_page_outlined),
        T3WebSearchItem() => ('Web search', Icons.language),
        T3TodoListItem() => ('Todo list', Icons.checklist),
        T3SubagentItem() => ('Subagent', Icons.hub_outlined),
        _ => null,
      };

  static const _maxDisplayCharacters = 4000;

  /// Tool payloads can be megabytes of command output; show a bounded preview.
  static String? _display(Object? value) {
    if (value == null) return null;
    final text = value is String
        ? value
        : const JsonEncoder.withIndent('  ').convert(value);
    if (text.trim().isEmpty) return null;
    return text.length <= _maxDisplayCharacters
        ? text
        : '${text.substring(0, _maxDisplayCharacters)}\n…';
  }

  Widget _details(List<Widget> children) {
    final (label, icon) = _activityPresentation(item)!;
    return _TurnDetails(
      item: item,
      label: label,
      icon: icon,
      inActivityGroup: inActivityGroup,
      children: children,
    );
  }

  @override
  Widget build(BuildContext context) {
    final item = this.item;
    return switch (item) {
      T3UserMessageItem(:final text) => TimelineMessageBubble(
          user: true,
          copyableText: text,
          child: MarkdownContent(text: text),
        ),
      T3AssistantMessageItem(:final text, :final streaming) =>
        TimelineMessageBubble(
          user: false,
          copyableText: text,
          child: _MessageContent(text: text, streaming: streaming),
        ),
      T3ProposedPlanItem(:final markdown, :final streaming) => Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: _MessageContent(
              label: item.title ?? 'Proposed plan',
              text: markdown,
              streaming: streaming,
            ),
          ),
        ),
      T3ReasoningItem(:final text) => _details([SelectableText(text)]),
      T3CommandExecutionItem(:final input, :final output, :final exitCode) =>
        _details([
          _CodeText(input),
          if (exitCode != null) Text('Exit code $exitCode'),
          if (output != null) _CodeText(output),
        ]),
      final T3FileChangeItem change => _details([
          SelectableText(change.fileName),
          if (change.additions != null || change.deletions != null)
            Text('+ ${change.additions ?? 0}  − ${change.deletions ?? 0}'),
          for (final file in change.changes)
            SelectableText('${file['operation']} ${file['path']}'),
          if (change.diffStr case final diff?)
            _CodeText(diff)
          else ...[
            if (change.oldStr case final before?) ...[
              const Text('Before'),
              _CodeText(before),
            ],
            if (change.newStr case final after?) ...[
              const Text('After'),
              _CodeText(after),
            ],
          ],
        ]),
      T3FileSearchItem(:final pattern, :final results) => _details([
          if (pattern != null) SelectableText(pattern),
          if (results.isEmpty) const Text('No file results'),
          for (final result in results) ...[
            SelectableText([
              result['fileName'],
              if (result['line'] case final int line) line,
              if (result['column'] case final int column) column,
            ].join(':')),
            if (result['preview'] case final String preview) _CodeText(preview),
          ],
        ]),
      T3WebSearchItem(:final patterns, :final results) => _details([
          for (final pattern in patterns) SelectableText(pattern),
          if (results.isEmpty) const Text('No web results'),
          for (final result in results) ...[
            if (result['title'] case final String title) Text(title),
            if (result['url'] case final String url) SelectableText(url),
            if (result['snippet'] case final String snippet) Text(snippet),
          ],
        ]),
      T3TodoListItem(:final steps, :final explanation) => _details([
          if (explanation != null) Text(explanation),
          for (final step in steps)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 8,
              children: [
                Icon(
                  switch (step['status']) {
                    'completed' => Icons.check_circle_outline,
                    'running' => Icons.pending_outlined,
                    'pending' => Icons.radio_button_unchecked,
                    final status =>
                      throw StateError('Unknown todo status $status'),
                  },
                  size: 18,
                  semanticLabel: step['status'] as String,
                ),
                Expanded(child: Text(step['text'] as String)),
              ],
            ),
        ]),
      final T3SubagentItem subagent => _details([
          T3ProviderBadge(providerInstanceId: subagent.providerInstanceId),
          if (subagent.childThreadId case final threadId?)
            SelectableText('Thread $threadId'),
          SelectableText(subagent.prompt),
          if (subagent.progress case final progress?) SelectableText(progress),
          if (subagent.result case final result?) SelectableText(result),
        ]),
      T3DynamicToolItem(:final input, :final output, :final outputOmitted) =>
        _details([
          if (_display(input) case final text?) _CodeText(text),
          if (_display(output) case final text?)
            _CodeText(text)
          else if (outputOmitted)
            const Text('Output omitted'),
        ]),
      T3WorkNoteItem(:final summary) => _details([
          if (summary != null) SelectableText(summary),
        ]),
      T3ApprovalRequestItem() => T3ApprovalCard(
          item: item,
          runtimeRequest: runtimeRequest,
          onRespond: onRespondApproval,
        ),
      T3UserInputRequestItem() => T3UserInputCard(
          item: item,
          runtimeRequest: runtimeRequest,
          onRespond: onRespondUserInput,
          onDismiss: onDismissUserInput,
        ),
      T3ErrorItem(:final message) => ListTile(
          leading: Icon(
            Icons.error_outline,
            color: Theme.of(context).colorScheme.error,
          ),
          title: Text(item.title ?? 'Error'),
          subtitle: SelectableText(message),
        ),
      T3SystemNoticeItem(:final message) => ListTile(
          leading: const Icon(Icons.info_outline),
          title: Text(item.title ?? 'System notice'),
          subtitle: SelectableText(message),
        ),
      T3RunInterruptItem(:final message) => ListTile(
          leading: const Icon(Icons.stop_circle_outlined),
          title: Text(item.title ?? 'Run interruption'),
          subtitle: SelectableText(message),
        ),
      T3SecretRequestItem() ||
      T3LinkRequestItem() ||
      T3FeedbackRequestItem() ||
      T3HandoffRequestItem() ||
      T3ForkItem() ||
      T3ThreadCreatedItem() =>
        const SizedBox.shrink(),
      T3UnknownTurnItem(:final rawType) => ListTile(
          leading: const Icon(Icons.extension_outlined),
          title: Text(item.title ?? 'Unsupported turn item'),
          subtitle: Text('$rawType · ${item.status}'),
        ),
    };
  }
}

class _MessageContent extends StatelessWidget {
  const _MessageContent({
    required this.text,
    required this.streaming,
    this.label,
  });

  final String text;
  final bool streaming;
  final String? label;

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        spacing: 8,
        children: [
          if (label case final title?)
            Text(title, style: Theme.of(context).textTheme.titleSmall),
          MarkdownContent(text: text),
          if (streaming)
            const LinearProgressIndicator(semanticsLabel: 'Streaming'),
        ],
      );
}

class _TurnDetails extends StatelessWidget {
  const _TurnDetails({
    required this.item,
    required this.label,
    required this.icon,
    required this.inActivityGroup,
    required this.children,
  });

  final T3TurnItem item;
  final String label;
  final IconData icon;
  final bool inActivityGroup;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final details = Padding(
      key: PageStorageKey('t3-activity-detail-${item.id}'),
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      child: SizedBox(
        width: double.infinity,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: children,
        ),
      ),
    );
    final tile = ExpansionTile(
      key: PageStorageKey('t3-activity-${item.id}'),
      dense: true,
      visualDensity: inActivityGroup ? const VisualDensity(vertical: -4) : null,
      tilePadding:
          inActivityGroup ? const EdgeInsets.symmetric(horizontal: 8) : null,
      leading: Icon(icon, size: inActivityGroup ? 17 : null),
      title: Text(
        item.title ?? label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(item.status),
      children: [
        if (inActivityGroup)
          details
        else
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 280),
            child: SingleChildScrollView(
              key: PageStorageKey('t3-activity-scroll-${item.id}'),
              primary: false,
              child: details,
            ),
          ),
      ],
    );
    return inActivityGroup ? tile : Card(child: tile);
  }
}

class _CodeText extends StatelessWidget {
  const _CodeText(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => SelectableText(
        text,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
              fontFamily: 'monospace',
            ),
      );
}
