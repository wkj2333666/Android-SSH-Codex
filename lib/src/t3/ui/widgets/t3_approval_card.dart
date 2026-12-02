import 'package:flutter/material.dart';

import '../../model/t3_thread_models.dart';
import '../../model/t3_turn_item.dart';

class T3ApprovalCard extends StatefulWidget {
  const T3ApprovalCard({
    required this.item,
    this.runtimeRequest,
    this.onRespond,
    this.showFeedback = true,
    super.key,
  });

  final T3ApprovalRequestItem item;
  final T3RuntimeRequest? runtimeRequest;
  final Future<void> Function(
    String requestId,
    T3ApprovalDecision decision,
    String? feedback,
  )? onRespond;
  final bool showFeedback;

  @override
  State<T3ApprovalCard> createState() => _T3ApprovalCardState();
}

class _T3ApprovalCardState extends State<T3ApprovalCard> {
  Object? _submission;
  String? _error;
  String _feedback = '';

  @override
  void didUpdateWidget(T3ApprovalCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.requestId != widget.item.requestId) {
      _submission = null;
      _error = null;
      _feedback = '';
    }
  }

  Future<void> _respond(T3ApprovalDecision decision) async {
    if (_submission != null) return;
    final submission = Object();
    setState(() {
      _submission = submission;
      _error = null;
    });

    String? error;
    try {
      final feedback = _feedback.trim();
      await widget.onRespond!(
        widget.item.requestId,
        decision,
        widget.showFeedback && feedback.isNotEmpty ? feedback : null,
      );
    } catch (failure) {
      error = 'Could not submit approval. $failure';
    } finally {
      if (mounted && identical(_submission, submission)) {
        setState(() {
          _submission = null;
          _error = error;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final runtimeRequest = widget.runtimeRequest;
    final request =
        runtimeRequest?.id == item.requestId ? runtimeRequest : null;
    final status = request?.status;
    final pending = status == T3RuntimeRequestStatus.pending;
    final enabled = _submission == null && widget.onRespond != null;
    final options = item.options.isEmpty
        ? const {
            T3ApprovalDecision.accept: 'Accept',
            T3ApprovalDecision.acceptForSession: 'Session',
            T3ApprovalDecision.decline: 'Decline',
          }
        : {
            for (final option in item.options)
              T3ApprovalDecision.values.byName(option['decision'] as String):
                  option['label'] as String,
          };
    final decision = request?.decision;
    final approvalLabel = switch (decision) {
      T3ApprovalDecision.accept => 'Accepted',
      T3ApprovalDecision.acceptForSession => 'Accepted for session',
      T3ApprovalDecision.acceptAlways => 'Always accepted',
      T3ApprovalDecision.decline => 'Declined',
      T3ApprovalDecision.cancel => 'Cancelled',
      null => 'Resolved',
    };
    final theme = Theme.of(context);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [
            Text(
              item.title ?? 'Approval request',
              style: theme.textTheme.titleSmall,
            ),
            if (item.prompt case final prompt?) SelectableText(prompt),
            if (item.reason case final reason?) Text(reason),
            if (pending) ...[
              for (final option in item.options)
                if (option['warning'] case final String warning)
                  Text(warning,
                      style: TextStyle(color: theme.colorScheme.error)),
              if (widget.showFeedback)
                TextField(
                  key: ValueKey(item.requestId),
                  enabled: enabled,
                  onChanged: (text) => _feedback = text,
                  decoration: const InputDecoration(
                    labelText: 'Feedback (optional)',
                  ),
                ),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (final option in options.entries)
                    OutlinedButton(
                      onPressed: enabled ? () => _respond(option.key) : null,
                      child: Text(option.value),
                    ),
                ],
              ),
            ] else ...[
              Chip(
                label: Text(switch (status) {
                  T3RuntimeRequestStatus.expired => 'Expired',
                  T3RuntimeRequestStatus.cancelled => 'Cancelled',
                  _ => approvalLabel,
                }),
                visualDensity: VisualDensity.compact,
              ),
              if (request?.feedback case final feedback?) Text(feedback),
            ],
            if (_error case final error?)
              Semantics(
                liveRegion: true,
                child: Text(
                  error,
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
