import 'package:flutter/material.dart';

import '../../../ui/widgets/markdown_content.dart';
import '../../model/t3_thread_models.dart';
import '../../model/t3_turn_item.dart';
import 't3_approval_card.dart';
import 't3_provider_badge.dart';
import 't3_user_input_card.dart';

class T3TurnItemTile extends StatelessWidget {
  const T3TurnItemTile({
    required this.item,
    this.runtimeRequest,
    this.onRespondApproval,
    this.onRespondUserInput,
    this.onDismissUserInput,
    super.key,
  });

  final T3TurnItem item;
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

  @override
  Widget build(BuildContext context) {
    final item = this.item;
    return switch (item) {
      T3UserMessageItem(:final text) => _MessageCard(
          label: 'You',
          text: text,
        ),
      T3AssistantMessageItem(:final text, :final streaming) => _MessageCard(
          label: 'Assistant',
          text: text,
          streaming: streaming,
        ),
      T3ProposedPlanItem(:final markdown, :final streaming) => _MessageCard(
          label: item.title ?? 'Proposed plan',
          text: markdown,
          streaming: streaming,
        ),
      T3ReasoningItem(:final text) => _TurnDetails(
          item: item,
          label: 'Reasoning',
          icon: Icons.psychology_outlined,
          children: [SelectableText(text)],
        ),
      T3CommandExecutionItem(:final input, :final output, :final exitCode) =>
        _TurnDetails(
          item: item,
          label: 'Command execution',
          icon: Icons.terminal,
          children: [
            _CodeText(input),
            if (exitCode != null) Text('Exit code $exitCode'),
            if (output != null) _CodeText(output),
          ],
        ),
      final T3FileChangeItem change => _TurnDetails(
          item: item,
          label: 'File change',
          icon: Icons.edit_document,
          children: [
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
          ],
        ),
      T3FileSearchItem(:final pattern, :final results) => _TurnDetails(
          item: item,
          label: 'File search',
          icon: Icons.find_in_page_outlined,
          children: [
            if (pattern != null) SelectableText(pattern),
            if (results.isEmpty) const Text('No file results'),
            for (final result in results) ...[
              SelectableText([
                result['fileName'],
                if (result['line'] case final int line) line,
                if (result['column'] case final int column) column,
              ].join(':')),
              if (result['preview'] case final String preview)
                _CodeText(preview),
            ],
          ],
        ),
      T3WebSearchItem(:final patterns, :final results) => _TurnDetails(
          item: item,
          label: 'Web search',
          icon: Icons.language,
          children: [
            for (final pattern in patterns) SelectableText(pattern),
            if (results.isEmpty) const Text('No web results'),
            for (final result in results) ...[
              if (result['title'] case final String title) Text(title),
              if (result['url'] case final String url) SelectableText(url),
              if (result['snippet'] case final String snippet) Text(snippet),
            ],
          ],
        ),
      T3TodoListItem(:final steps, :final explanation) => _TurnDetails(
          item: item,
          label: 'Todo list',
          icon: Icons.checklist,
          children: [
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
          ],
        ),
      final T3SubagentItem subagent => _TurnDetails(
          item: item,
          label: 'Subagent',
          icon: Icons.hub_outlined,
          children: [
            T3ProviderBadge(providerInstanceId: subagent.providerInstanceId),
            if (subagent.childThreadId case final threadId?)
              SelectableText('Thread $threadId'),
            SelectableText(subagent.prompt),
            if (subagent.progress case final progress?)
              SelectableText(progress),
            if (subagent.result case final result?) SelectableText(result),
          ],
        ),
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
      T3UnknownTurnItem(:final rawType) => ListTile(
          leading: const Icon(Icons.extension_outlined),
          title: Text(item.title ?? 'Unsupported turn item'),
          subtitle: Text('$rawType · ${item.status}'),
        ),
    };
  }
}

class _MessageCard extends StatelessWidget {
  const _MessageCard({
    required this.label,
    required this.text,
    this.streaming = false,
  });

  final String label;
  final String text;
  final bool streaming;

  @override
  Widget build(BuildContext context) => Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              Text(label, style: Theme.of(context).textTheme.titleSmall),
              MarkdownContent(text: text),
              if (streaming)
                const LinearProgressIndicator(semanticsLabel: 'Streaming'),
            ],
          ),
        ),
      );
}

class _TurnDetails extends StatelessWidget {
  const _TurnDetails({
    required this.item,
    required this.label,
    required this.icon,
    required this.children,
  });

  final T3TurnItem item;
  final String label;
  final IconData icon;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Card(
        child: ExpansionTile(
          key: ValueKey(item.id),
          dense: true,
          leading: Icon(icon),
          title: Text(
            item.title ?? label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text(item.status),
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 280),
              child: SingleChildScrollView(
                primary: false,
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                child: SizedBox(
                  width: double.infinity,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 8,
                    children: children,
                  ),
                ),
              ),
            ),
          ],
        ),
      );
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
