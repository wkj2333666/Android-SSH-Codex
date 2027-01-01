import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../../ui/preview_browser.dart';
import '../../../ui/widgets/inline_attachment_image.dart';
import '../../../ui/widgets/markdown_content.dart';
import '../../../ui/widgets/t3_thread_link_scope.dart';
import '../../../ui/widgets/timeline_item.dart';
import '../../model/t3_thread_models.dart';
import '../../model/t3_turn_item.dart';
import 't3_approval_card.dart';
import 't3_provider_badge.dart';
import 't3_secret_request_card.dart';
import 't3_user_input_card.dart';

typedef _AttachmentImageLoader = Future<Uint8List> Function({
  required String attachmentId,
  String? fileName,
  String? mimeType,
});

typedef _FeedbackResponder = Future<void> Function(
  String turnItemId, {
  required bool send,
  bool? includeConversation,
});

typedef _CommandOutputSubscriber = Stream<T3CommandOutputFrame> Function(
    String threadId, String itemId);

class T3TurnItemTile extends StatelessWidget {
  const T3TurnItemTile({
    required this.item,
    this.inActivityGroup = false,
    this.runtimeRequest,
    this.onRespondApproval,
    this.onRespondUserInput,
    this.onDismissUserInput,
    this.loadAttachmentImage,
    this.onSaveSecretSingle,
    this.onSaveSecretFields,
    this.onDeclineSecret,
    this.onOpenExternalUrl,
    this.onRespondFeedback,
    this.onOpenWebUi,
    this.onOpenThread,
    this.subagentRecord,
    this.onImplementPlan,
    this.subscribeCommandOutput,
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
  final Future<Uint8List> Function({
    required String attachmentId,
    String? fileName,
    String? mimeType,
  })? loadAttachmentImage;
  final Future<void> Function(String turnItemId, String secret)?
      onSaveSecretSingle;
  final Future<void> Function(String turnItemId, Map<String, String> values)?
      onSaveSecretFields;
  final Future<void> Function(String turnItemId)? onDeclineSecret;
  final Future<void> Function(Uri uri)? onOpenExternalUrl;
  final Future<void> Function(
    String turnItemId, {
    required bool send,
    bool? includeConversation,
  })? onRespondFeedback;
  final VoidCallback? onOpenWebUi;
  final void Function(String threadId)? onOpenThread;
  final Map<String, Object?>? subagentRecord;
  final Future<void> Function(String threadId, String planId)? onImplementPlan;
  final Stream<T3CommandOutputFrame> Function(String threadId, String itemId)?
      subscribeCommandOutput;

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
        T3DynamicToolItem(isPromotedTimelineItem: true) => null,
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

  Widget _userMessage(BuildContext context, T3UserMessageItem item) {
    final sender = item.senderThreadId;
    final linked = item.linkedSender;
    final title = linked?['title'];
    final open = onOpenThread;
    String? label;
    if (sender != null || linked != null) {
      label = title is String && title.trim().isNotEmpty
          ? title
          : 'From another thread';
    } else if (item.scheduledTaskId != null) {
      label = 'Scheduled task';
    }
    return _message(
      context,
      item.text,
      item.attachments,
      user: true,
      textOmitted: item.textOmitted,
      senderLabel: label,
      onOpenSender: sender != null && linked == null && open != null
          ? () => open(sender)
          : null,
    );
  }

  Widget _message(
    BuildContext context,
    String text,
    List<Map<String, Object?>> attachments, {
    required bool user,
    bool streaming = false,
    bool textOmitted = false,
    String? senderLabel,
    VoidCallback? onOpenSender,
  }) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall
        ?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    final threadLinks = text.isEmpty
        ? const <T3MarkdownThreadLink>[]
        : extractT3ThreadLinks(text);
    final threadLinkScope =
        threadLinks.isEmpty ? null : T3ThreadLinkScope.maybeOf(context);
    return TimelineMessageBubble(
      user: user,
      copyableText: text,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 8,
        children: [
          if (senderLabel != null)
            if (onOpenSender != null)
              TextButton.icon(
                onPressed: onOpenSender,
                icon: const Icon(Icons.hub_outlined, size: 16),
                label: Text(senderLabel),
                style:
                    TextButton.styleFrom(textStyle: theme.textTheme.labelSmall),
              )
            else
              Text(senderLabel, style: muted),
          if (text.isNotEmpty)
            SelectionArea(
              child: MarkdownContent(text: text, selectable: false),
            )
          else if (textOmitted)
            Text('Message text omitted', style: muted),
          if (threadLinkScope != null)
            Wrap(
              key: const Key('t3-message-thread-links'),
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final link in threadLinks)
                  ActionChip(
                    avatar: const Icon(Icons.hub_outlined, size: 16),
                    label: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 260),
                      child: Text(
                        link.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    onPressed: () =>
                        unawaited(threadLinkScope.onOpen(context, link.target)),
                  ),
              ],
            ),
          for (final attachment in attachments)
            _MessageAttachment(
              key: ValueKey((item.threadId, item.id, attachment['id'])),
              attachment: attachment,
              loadImage: loadAttachmentImage,
            ),
          if (streaming)
            const LinearProgressIndicator(semanticsLabel: 'Streaming'),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final item = this.item;
    return switch (item) {
      T3UserMessageItem() => _userMessage(context, item),
      T3AssistantMessageItem() => _message(
          context,
          item.text,
          item.attachments,
          user: false,
          streaming: item.streaming,
          textOmitted: item.textOmitted,
        ),
      T3ProposedPlanItem() => _T3PlanCard(
          key: ValueKey((item.threadId, item.planId)),
          item: item,
          onImplement: onImplementPlan,
        ),
      T3ReasoningItem(:final text) => _details([
          if (text.isEmpty && item.textOmitted)
            const Text('Reasoning omitted')
          else
            SelectableText(text),
        ]),
      T3CommandExecutionItem() => _T3CommandDetails(
          key: ValueKey((item.threadId, item.id)),
          item: item,
          inActivityGroup: inActivityGroup,
          subscribe: subscribeCommandOutput,
        ),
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
            SelectableText(
              [
                result['fileName'],
                if (result['line'] case final int line) line,
                if (result['column'] case final int column) column,
              ].join(':'),
            ),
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
      T3TodoListItem() => _T3TodoListCard(
          key: ValueKey((item.threadId, item.id)),
          item: item,
        ),
      T3SubagentItem() => _T3SubagentCard(
          key: ValueKey((item.threadId, item.id)),
          item: item,
          record: subagentRecord,
          onOpenThread: onOpenThread,
        ),
      T3DynamicToolItem(sentMessage: final text?) =>
        _message(context, text, const [], user: false, senderLabel: 'T3 Code'),
      T3DynamicToolItem(htmlRender: final html?) => _T3PromotedCard(
          icon: Icons.web_outlined,
          title: html.title,
          subtitle: 'Rendered HTML preview',
          onOpenWebUi: onOpenWebUi,
        ),
      T3DynamicToolItem(homeWidgetId: != null) => _T3PromotedCard(
          icon: Icons.widgets_outlined,
          title: 'Home Screen widget',
          subtitle: "Home Screen widgets aren't supported on this platform.",
          onOpenWebUi: onOpenWebUi,
        ),
      T3DynamicToolItem(mcpApp: final app?) => _T3PromotedCard(
          icon: Icons.apps_outlined,
          title: item.title ?? '${app.server} · ${app.tool}',
          subtitle: 'Interactive MCP app',
          onOpenWebUi: onOpenWebUi,
        ),
      T3DynamicToolItem(:final input, :final output, :final outputOmitted) =>
        _details([
          if (_display(input) case final text?) _CodeText(text),
          if (item.viewedImagePath case final path?) SelectableText(path),
          if (_display(output) case final text?)
            _CodeText(text)
          else if (output == null && item.outputExpired)
            const Text('Output expired')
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
      T3SecretRequestItem() => T3SecretRequestCard(
          key: ValueKey((item.threadId, item.id)),
          label: item.label,
          reason: item.reason,
          secretStatus: item.secretStatus,
          delivery: item.delivery,
          url: item.url,
          placeholder: item.placeholder,
          fields: [
            for (final field in item.fields)
              T3SecretFieldInput(
                name: field.name,
                label: field.label,
                placeholder: field.placeholder,
                secret: field.secret,
                optional: field.optional,
              ),
          ],
          onSaveSingle: onSaveSecretSingle == null
              ? null
              : (secret) => onSaveSecretSingle!(item.id, secret),
          onSaveFields: onSaveSecretFields == null
              ? null
              : (values) => onSaveSecretFields!(item.id, values),
          onDecline:
              onDeclineSecret == null ? null : () => onDeclineSecret!(item.id),
          onOpenUrl: onOpenExternalUrl,
        ),
      T3FeedbackRequestItem() => _T3FeedbackRequestCard(
          key: ValueKey((item.threadId, item.id)),
          item: item,
          onRespond: onRespondFeedback,
        ),
      T3LinkRequestItem() => _T3WebRequestCard(
          title: item.title ?? item.label ?? 'Environment link request',
          status: item.linkStatus,
          statusLabel: item.linkStatus == 'linked' ? item.linkedLabel : null,
          failure: item.linkStatus == 'failed' ? item.failure : null,
          onOpenWebUi: onOpenWebUi,
          details: [
            Text(item.reason),
            if (item.url case final url?) SelectableText(url),
            if (item.hint case final hint?) Text(hint),
            if (item.requestedAccess case final access?)
              Text('Requested access: $access'),
          ],
        ),
      T3HandoffRequestItem() => _T3WebRequestCard(
          title: item.title ?? item.label ?? 'Thread handoff request',
          status: item.handoffStatus,
          statusLabel:
              item.handoffStatus == 'accepted' ? item.acceptedLabel : null,
          failure: item.failure,
          onOpenWebUi: onOpenWebUi,
          details: [
            if (item.continuationPrompt case final prompt?)
              SelectableText(prompt),
          ],
        ),
      T3ForkItem() => _ThreadLinkTile(
          title: item.title ?? 'Thread forked',
          icon: Icons.call_split,
          threadId: item.targetThreadId,
          onOpenThread: onOpenThread,
        ),
      T3ThreadCreatedItem() => _ThreadLinkTile(
          title: item.title ?? 'Thread created',
          icon: Icons.forum_outlined,
          threadId: item.targetThreadId,
          model: item.targetModel,
          onOpenThread: onOpenThread,
        ),
      T3UnknownTurnItem(:final rawType) => ListTile(
          leading: const Icon(Icons.extension_outlined),
          title: Text(item.title ?? 'Unsupported turn item'),
          subtitle: Text('$rawType · ${item.status}'),
        ),
    };
  }
}

class _MessageAttachment extends StatelessWidget {
  const _MessageAttachment({
    required this.attachment,
    required this.loadImage,
    super.key,
  });

  final Map<String, Object?> attachment;
  final _AttachmentImageLoader? loadImage;

  static String _formatSize(num bytes) {
    const kibibyte = 1024;
    const mebibyte = kibibyte * 1024;
    if (bytes < kibibyte) return '$bytes B';
    if (bytes < mebibyte) return '${(bytes / kibibyte).toStringAsFixed(1)} KiB';
    return '${(bytes / mebibyte).toStringAsFixed(1)} MiB';
  }

  @override
  Widget build(BuildContext context) {
    final id = attachment['id'] as String;
    final name = attachment['name'];
    final fileName = name is String ? name : null;
    final label = fileName ?? id;
    final isImage = attachment['type'] == 'image';
    final loader = loadImage;
    if (isImage && loader != null) {
      final mimeType = attachment['mimeType'];
      return _T3AttachmentImage(
        key: ValueKey((id, fileName, mimeType)),
        label: label,
        load: () => loader(
          attachmentId: id,
          fileName: fileName,
          mimeType: mimeType is String ? mimeType : null,
        ),
      );
    }

    final size = attachment['sizeBytes'];
    return Chip(
      avatar: Icon(
        isImage ? Icons.image_outlined : Icons.attach_file,
        size: 18,
      ),
      label: Text(
        !isImage && size is num ? '$label · ${_formatSize(size)}' : label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      visualDensity: VisualDensity.compact,
    );
  }
}

class _T3AttachmentImage extends StatefulWidget {
  const _T3AttachmentImage({
    required this.label,
    required this.load,
    super.key,
  });

  final String label;
  final Future<Uint8List> Function() load;

  @override
  State<_T3AttachmentImage> createState() => _T3AttachmentImageState();
}

class _T3AttachmentImageState extends State<_T3AttachmentImage> {
  late Future<Uint8List?> _preview = _load();
  bool _opening = false;
  String? _openError;

  Future<Uint8List?> _load() => loadPreviewImage(Future.sync(widget.load));

  Future<void> _open(Uint8List bytes) async {
    if (_opening) return;
    _opening = true;
    setState(() => _openError = null);
    try {
      await showImagePreview(context, bytes, label: widget.label);
    } catch (error) {
      if (mounted) {
        setState(() => _openError = 'Could not open image. $error');
      }
    } finally {
      _opening = false;
    }
  }

  Widget _retry() => TextButton.icon(
        onPressed: () {
          final preview = _load();
          setState(() {
            _preview = preview;
          });
        },
        icon: const Icon(Icons.refresh),
        label: const Text('Image unavailable · Retry'),
      );

  @override
  Widget build(BuildContext context) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(
              minWidth: 48,
              minHeight: 48,
              maxWidth: 320,
              maxHeight: 220,
            ),
            child: FutureBuilder<Uint8List?>(
              future: _preview,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return const SizedBox(
                    width: 160,
                    height: 80,
                    child: Center(
                      child: CircularProgressIndicator(
                        semanticsLabel: 'Loading image',
                      ),
                    ),
                  );
                }
                final bytes = snapshot.data;
                if (bytes == null) return _retry();
                return InkWell(
                  onTap: () => _open(bytes),
                  child: Image.memory(
                    bytes,
                    fit: BoxFit.contain,
                    semanticLabel: widget.label,
                    errorBuilder: (_, __, ___) => _retry(),
                  ),
                );
              },
            ),
          ),
          if (_openError case final error?) _InlineError(error),
        ],
      );
}

class _T3FeedbackRequestCard extends StatefulWidget {
  const _T3FeedbackRequestCard({
    required this.item,
    required this.onRespond,
    super.key,
  });

  final T3FeedbackRequestItem item;
  final _FeedbackResponder? onRespond;

  @override
  State<_T3FeedbackRequestCard> createState() => _T3FeedbackRequestCardState();
}

class _T3FeedbackRequestCardState extends State<_T3FeedbackRequestCard> {
  bool _includeConversation = false;
  bool _submitting = false;
  String? _error;

  Future<void> _respond(bool send) async {
    setState(() {
      _submitting = true;
      _error = null;
    });
    String? error;
    try {
      await widget.onRespond!(
        widget.item.id,
        send: send,
        includeConversation: send && widget.item.hasConversationTrace
            ? _includeConversation
            : null,
      );
    } catch (failure) {
      error = 'Could not ${send ? 'send' : 'decline'} feedback. $failure';
    }
    if (!mounted) return;
    setState(() {
      _submitting = false;
      _error = error;
    });
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final canRespond = widget.onRespond != null && !_submitting;
    return _DetailCard(
      title: item.title ?? 'Feedback request',
      children: [
        Text('Kind: ${(item.preview['kind'] as String).replaceAll('_', ' ')}'),
        for (final (key, label) in const [
          ('subject', 'Subject'),
          ('expected', 'Expected'),
          ('actual', 'Actual'),
          ('workaround', 'Workaround'),
        ])
          if ((item.preview[key] as String).isNotEmpty)
            SelectableText('$label: ${item.preview[key]}'),
        if (item.feedbackStatus == 'pending') ...[
          if (item.hasConversationTrace)
            CheckboxListTile(
              title: const Text('Include conversation'),
              value: _includeConversation,
              onChanged: canRespond
                  ? (value) => setState(() => _includeConversation = value!)
                  : null,
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              dense: true,
            ),
          Wrap(
            spacing: 8,
            children: [
              FilledButton(
                onPressed: canRespond ? () => _respond(true) : null,
                child: const Text('Send'),
              ),
              TextButton(
                onPressed: canRespond ? () => _respond(false) : null,
                child: const Text('Decline'),
              ),
            ],
          ),
          if (_error case final error?) _InlineError(error),
        ] else
          _StatusChip(item.feedbackStatus),
      ],
    );
  }
}

class _T3PromotedCard extends StatelessWidget {
  const _T3PromotedCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onOpenWebUi,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback? onOpenWebUi;

  @override
  Widget build(BuildContext context) => Card(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ListTile(
              leading: Icon(icon),
              title: Text(title),
              subtitle: Text(subtitle),
            ),
            if (onOpenWebUi != null)
              Padding(
                padding: const EdgeInsets.only(left: 8, bottom: 4),
                child: TextButton.icon(
                  onPressed: onOpenWebUi,
                  icon: const Icon(Icons.open_in_new),
                  label: const Text('Open in T3 Web UI'),
                ),
              ),
          ],
        ),
      );
}

class _T3WebRequestCard extends StatelessWidget {
  const _T3WebRequestCard({
    required this.title,
    required this.status,
    required this.details,
    this.statusLabel,
    this.failure,
    this.onOpenWebUi,
  });

  final String title;
  final String status;
  final List<Widget> details;
  final String? statusLabel;
  final String? failure;
  final VoidCallback? onOpenWebUi;

  @override
  Widget build(BuildContext context) => _DetailCard(
        title: title,
        children: [
          ...details,
          _StatusChip(status, label: statusLabel),
          if (failure case final message? when message.isNotEmpty)
            _InlineError(message),
          if (status == 'pending' && onOpenWebUi != null)
            TextButton.icon(
              onPressed: onOpenWebUi,
              icon: const Icon(Icons.open_in_new),
              label: const Text('Open in T3 Web UI'),
            ),
        ],
      );
}

class _ThreadLinkTile extends StatelessWidget {
  const _ThreadLinkTile({
    required this.title,
    required this.icon,
    required this.threadId,
    this.model,
    this.onOpenThread,
  });

  final String title;
  final IconData icon;
  final String threadId;
  final String? model;
  final ValueChanged<String>? onOpenThread;

  @override
  Widget build(BuildContext context) => Card(
        child: ListTile(
          dense: true,
          leading: Icon(icon),
          title: Text(title),
          subtitle: Text([threadId, if (model != null) model].join(' · ')),
          trailing: onOpenThread == null
              ? null
              : IconButton(
                  tooltip: 'Open thread',
                  onPressed: () => onOpenThread!(threadId),
                  icon: const Icon(Icons.open_in_new),
                ),
        ),
      );
}

class _T3SubagentCard extends StatefulWidget {
  const _T3SubagentCard({
    required this.item,
    required this.record,
    required this.onOpenThread,
    super.key,
  });

  final T3SubagentItem item;
  final Map<String, Object?>? record;
  final ValueChanged<String>? onOpenThread;

  @override
  State<_T3SubagentCard> createState() => _T3SubagentCardState();
}

class _T3SubagentCardState extends State<_T3SubagentCard> {
  bool _expanded = false;

  static String? _nonBlank(String? value) =>
      value != null && value.trim().isNotEmpty ? value : null;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final item = widget.item;
    final record = widget.record;
    final title = _nonBlank(item.title) ??
        _nonBlank(record?['title'] as String?) ??
        'Subagent';
    final childThreadId =
        item.childThreadId ?? (record?['childThreadId'] as String?);
    final prompt =
        _nonBlank(item.prompt) ?? (record?['prompt'] as String? ?? '');
    final result = _nonBlank(item.result) ?? (record?['result'] as String?);
    final progress = item.progress;
    final preview = _nonBlank(progress ?? result);
    final isActive = const {
      'pending',
      'running',
      'waiting',
    }.contains(item.status);
    final onOpenThread = widget.onOpenThread;
    final openThread = childThreadId != null && onOpenThread != null
        ? () => onOpenThread(childThreadId)
        : null;

    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            onTap: openThread,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 4,
                children: [
                  Row(
                    spacing: 8,
                    children: [
                      if (isActive)
                        const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      else
                        Icon(
                          switch (item.status) {
                            'completed' => Icons.check_circle_outline,
                            'failed' => Icons.error_outline,
                            'interrupted' ||
                            'cancelled' =>
                              Icons.stop_circle_outlined,
                            _ => Icons.hub_outlined,
                          },
                          size: 18,
                          color: item.status == 'failed'
                              ? theme.colorScheme.error
                              : null,
                        ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title,
                              style: theme.textTheme.titleSmall,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            Wrap(
                              spacing: 6,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                T3ProviderBadge(
                                  providerInstanceId: item.providerInstanceId,
                                ),
                                Text(
                                  item.status,
                                  style: theme.textTheme.bodySmall,
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      if (openThread != null)
                        const Tooltip(
                          message: 'Open child thread',
                          child: Icon(Icons.chevron_right),
                        ),
                    ],
                  ),
                  if (!_expanded && preview != null)
                    Text(
                      preview,
                      style: theme.textTheme.bodySmall,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Row(
              children: [
                TextButton(
                  onPressed: () => setState(() => _expanded = !_expanded),
                  child: Text(_expanded ? 'Hide details' : 'Show details'),
                ),
                if (openThread != null)
                  TextButton.icon(
                    onPressed: openThread,
                    icon: const Icon(Icons.open_in_new, size: 16),
                    label: const Text('Open'),
                  ),
              ],
            ),
          ),
          if (_expanded)
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 280),
              child: SingleChildScrollView(
                primary: false,
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 8,
                  children: [
                    if (childThreadId != null)
                      SelectableText('Thread $childThreadId'),
                    if (prompt.trim().isNotEmpty) SelectableText(prompt),
                    if (progress != null) SelectableText(progress),
                    if (result != null) SelectableText(result),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _T3TodoListCard extends StatefulWidget {
  const _T3TodoListCard({required this.item, super.key});

  final T3TodoListItem item;

  @override
  State<_T3TodoListCard> createState() => _T3TodoListCardState();
}

class _T3TodoListCardState extends State<_T3TodoListCard> {
  bool _expanded = true;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final mutedStyle =
        theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant);
    final item = widget.item;
    final title = item.title?.trim() ?? '';
    final explanation = item.explanation;
    final steps = item.steps;
    final completedCount =
        steps.where((step) => step['status'] == 'completed').length;
    final preview = _expanded
        ? null
        : steps.where((step) => step['status'] == 'running').firstOrNull ??
            steps.where((step) => step['status'] == 'pending').firstOrNull;

    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                spacing: 8,
                children: [
                  Icon(Icons.checklist, size: 18, color: colors.primary),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title.isEmpty ? 'Todo list' : title,
                          style: theme.textTheme.titleSmall,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (preview != null)
                          Text(
                            preview['text'] as String,
                            style: mutedStyle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                      ],
                    ),
                  ),
                  if (steps.isNotEmpty)
                    Text(
                      '$completedCount/${steps.length}',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: completedCount == steps.length
                            ? colors.primary
                            : colors.onSurfaceVariant,
                      ),
                    ),
                  Tooltip(
                    message:
                        _expanded ? 'Collapse todo list' : 'Expand todo list',
                    child: Icon(
                      _expanded ? Icons.expand_less : Icons.expand_more,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (steps.isNotEmpty)
            LinearProgressIndicator(
              value: completedCount / steps.length,
              minHeight: 2,
            ),
          if (_expanded)
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 280),
              child: SingleChildScrollView(
                primary: false,
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 8,
                  children: [
                    if (explanation != null && explanation.trim().isNotEmpty)
                      Text(explanation, style: mutedStyle)
                    else if (steps.isEmpty)
                      Text('No tasks', style: theme.textTheme.bodySmall),
                    for (final step in steps) _stepRow(step, theme),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _stepRow(Map<String, Object?> step, ThemeData theme) {
    final colors = theme.colorScheme;
    final bodyStyle = theme.textTheme.bodyMedium;
    final status = step['status'];
    final (icon, color, style) = switch (status) {
      'completed' => (
          Icons.check_circle_outline,
          colors.primary,
          bodyStyle?.copyWith(
            color: colors.onSurfaceVariant,
            decoration: TextDecoration.lineThrough,
          ),
        ),
      'running' => (
          Icons.pending_outlined,
          colors.tertiary,
          bodyStyle?.copyWith(fontWeight: FontWeight.w600),
        ),
      'pending' => (
          Icons.radio_button_unchecked,
          colors.onSurfaceVariant,
          bodyStyle
        ),
      _ => throw StateError('Unknown todo status $status'),
    };
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 8,
      children: [
        Icon(icon, size: 18, color: color, semanticLabel: status as String),
        Expanded(child: Text(step['text'] as String, style: style)),
      ],
    );
  }
}

class _T3PlanCard extends StatefulWidget {
  const _T3PlanCard({required this.item, required this.onImplement, super.key});

  final T3ProposedPlanItem item;
  final Future<void> Function(String threadId, String planId)? onImplement;

  @override
  State<_T3PlanCard> createState() => _T3PlanCardState();
}

class _T3PlanCardState extends State<_T3PlanCard> {
  bool _implementing = false;
  String? _error;

  Future<void> _implement() async {
    setState(() {
      _implementing = true;
      _error = null;
    });
    String? error;
    try {
      await widget.onImplement!(widget.item.threadId, widget.item.planId);
    } catch (failure) {
      error = 'Could not implement plan. $failure';
    }
    if (!mounted) return;
    setState(() {
      _implementing = false;
      _error = error;
    });
  }

  @override
  Widget build(BuildContext context) => _DetailCard(
        title: widget.item.title ?? 'Proposed plan',
        children: [
          SelectionArea(
            child:
                MarkdownContent(text: widget.item.markdown, selectable: false),
          ),
          if (widget.item.streaming)
            const LinearProgressIndicator(semanticsLabel: 'Streaming')
          else if (widget.onImplement != null) ...[
            FilledButton.tonalIcon(
              onPressed: _implementing ? null : _implement,
              icon: const Icon(Icons.play_arrow),
              label: const Text('Implement plan'),
            ),
            if (_error case final error?) _InlineError(error),
          ],
        ],
      );
}

class _DetailCard extends StatelessWidget {
  const _DetailCard({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            spacing: 8,
            children: [
              Text(title, style: Theme.of(context).textTheme.titleSmall),
              ...children,
            ],
          ),
        ),
      );
}

class _StatusChip extends StatelessWidget {
  const _StatusChip(this.status, {this.label});

  final String status;
  final String? label;

  @override
  Widget build(BuildContext context) => Chip(
        label:
            Text(label ?? '${status[0].toUpperCase()}${status.substring(1)}'),
        visualDensity: VisualDensity.compact,
      );
}

class _InlineError extends StatelessWidget {
  const _InlineError(this.message);

  final String message;

  @override
  Widget build(BuildContext context) => Semantics(
        liveRegion: true,
        child: Text(
          message,
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
      );
}

class _T3CommandDetails extends StatefulWidget {
  const _T3CommandDetails({
    required this.item,
    required this.inActivityGroup,
    required this.subscribe,
    super.key,
  });

  final T3CommandExecutionItem item;
  final bool inActivityGroup;
  final _CommandOutputSubscriber? subscribe;

  @override
  State<_T3CommandDetails> createState() => _T3CommandDetailsState();
}

class _T3CommandDetailsState extends State<_T3CommandDetails> {
  static const _maxOutputCodeUnits = 64 * 1024;

  final _expansion = ExpansibleController();
  StreamSubscription<T3CommandOutputFrame>? _subscription;
  String _output = '';
  bool _truncated = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    // ExpansionTile can restore its expanded state from PageStorage during build.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _expansion.addListener(_onExpansion);
      if (_expansion.isExpanded) _onExpansion();
    });
  }

  @override
  void didUpdateWidget(_T3CommandDetails oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.subscribe != oldWidget.subscribe) _stop();
    _syncSubscription();
  }

  void _onExpansion() => setState(_syncSubscription);

  void _syncSubscription() {
    final subscribe = widget.subscribe;
    if (!_expansion.isExpanded ||
        widget.item.status != 'running' ||
        subscribe == null) {
      _stop();
      return;
    }
    if (_subscription != null) return;
    _output = '';
    _truncated = false;
    _error = null;
    try {
      _subscription = subscribe(widget.item.threadId, widget.item.id).listen(
        (frame) => setState(() => _applyFrame(frame)),
        onError: (Object error) =>
            setState(() => _error = 'Command output stream failed. $error'),
      );
    } catch (error) {
      _error = 'Could not subscribe to command output. $error';
    }
  }

  void _applyFrame(T3CommandOutputFrame frame) {
    if (frame.kind == 'replace') {
      _output = frame.text;
      _truncated = frame.truncated;
    } else {
      _output += frame.text;
      _truncated = _truncated || frame.truncated;
    }
    if (_output.length <= _maxOutputCodeUnits) return;
    var start = _output.length - _maxOutputCodeUnits;
    final first = _output.codeUnitAt(start);
    if (first >= 0xDC00 && first <= 0xDFFF) start++;
    _output = _output.substring(start);
    _truncated = true;
  }

  void _stop() {
    final subscription = _subscription;
    _subscription = null;
    if (subscription != null) unawaited(_cancel(subscription));
  }

  Future<void> _cancel(StreamSubscription<T3CommandOutputFrame> sub) async {
    try {
      await Future<void>.sync(sub.cancel);
    } catch (error, stack) {
      if (mounted) {
        setState(() => _error = 'Could not stop command output. $error');
      } else {
        FlutterError.reportError(
          FlutterErrorDetails(
            exception: error,
            stack: stack,
            context: ErrorDescription('while stopping command output'),
          ),
        );
      }
    }
  }

  @override
  void dispose() {
    _stop();
    _expansion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final (label, icon) = T3TurnItemTile._activityPresentation(item)!;
    final output = _output.isNotEmpty ? _output : item.output;
    return _TurnDetails(
      item: item,
      label: label,
      icon: icon,
      inActivityGroup: widget.inActivityGroup,
      controller: _expansion,
      children: [
        _CodeText(item.input),
        if (item.exitCode case final code?) Text('Exit code $code'),
        if (_truncated) const Text('[earlier output truncated]'),
        if (output != null)
          _CodeText(output)
        else if (item.outputOmitted)
          const Text('Output omitted'),
        if (_error case final error?) _InlineError(error),
      ],
    );
  }
}

class _TurnDetails extends StatelessWidget {
  const _TurnDetails({
    required this.item,
    required this.label,
    required this.icon,
    required this.inActivityGroup,
    required this.children,
    this.controller,
  });

  final T3TurnItem item;
  final String label;
  final IconData icon;
  final bool inActivityGroup;
  final List<Widget> children;
  final ExpansibleController? controller;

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
      controller: controller,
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
        style: Theme.of(
          context,
        ).textTheme.bodySmall?.copyWith(fontFamily: 'monospace'),
      );
}
