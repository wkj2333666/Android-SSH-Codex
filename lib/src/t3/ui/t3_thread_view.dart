import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../attachments.dart';
import '../../diagnostics.dart';
import '../controller/t3_app_controller.dart';
import '../model/t3_queue_commands.dart';
import '../model/t3_shell_models.dart';
import '../model/t3_thread_models.dart';
import '../model/t3_turn_item.dart';
import '../transport/t3_attachment_uploader.dart';
import 'widgets/t3_attachment_strip.dart';
import 'widgets/t3_model_picker_sheet.dart';
import 'widgets/t3_provider_badge.dart';
import 'widgets/t3_queue_panel.dart';
import 'widgets/t3_turn_item_tile.dart';

typedef T3AttachmentPicker = Future<LocalAttachment?> Function(
    {required bool image});
typedef T3AttachmentReader = Future<List<int>> Function(String path);

class T3ThreadView extends StatefulWidget {
  const T3ThreadView({
    required this.controller,
    required this.threadId,
    required this.thread,
    required this.onOpenWebUi,
    this.onBack,
    this.pickAttachment,
    this.readAttachmentBytes,
    super.key,
  });

  final T3AppController controller;
  final String threadId;
  final T3ThreadShell? thread;
  final VoidCallback? onBack;
  final Future<void> Function() onOpenWebUi;
  final T3AttachmentPicker? pickAttachment;
  final T3AttachmentReader? readAttachmentBytes;

  @override
  State<T3ThreadView> createState() => _T3ThreadViewState();
}

enum _ThreadAction { model, openWebUi, forceStop }

class _T3ThreadViewState extends State<T3ThreadView> {
  final _draft = TextEditingController();
  final _attachments = <_PendingAttachment>[];
  bool _picking = false;
  bool _sending = false;
  int _nextAttachment = 0;

  T3AppController get _controller => widget.controller;
  List<T3UploadedAttachment> get _readyAttachments => [
        for (final pending in _attachments)
          if (pending.draft.uploaded case final uploaded?) uploaded,
      ];

  bool _canSend(String text) =>
      _controller.isConnected &&
      !_sending &&
      !_picking &&
      _attachments.every(
        (item) => item.draft.status == T3DraftAttachmentStatus.ready,
      ) &&
      (text.trim().isNotEmpty || _attachments.isNotEmpty);

  @override
  void dispose() {
    // An in-flight send owns its attachments until the server replies.
    if (!_sending) {
      for (final attachment in _readyAttachments) {
        _discardInBackground(attachment.id);
      }
    }
    _draft.dispose();
    super.dispose();
  }

  Future<void> _perform(
    String action,
    Future<void> Function() operation,
  ) async {
    try {
      await operation();
    } catch (error) {
      _showError(action, error);
    }
  }

  void _showError(String action, Object error) {
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Could not $action. $error')));
    } else {
      Diagnostics.record('t3.threadActionFailed', {
        'action': action,
        ...Diagnostics.errorFields(error),
      });
    }
  }

  void _discardInBackground(String id) {
    final controller = _controller;
    if (!controller.isConnected) return;
    // Disposing a view can happen during a build. Defer RPC notifications.
    unawaited(
      Future<void>.microtask(() async {
        if (controller.isConnected) await controller.discardAttachment(id);
      }).catchError((Object error) {
        Diagnostics.record(
          't3.attachmentDiscardOnDisposeFailed',
          Diagnostics.errorFields(error),
        );
      }),
    );
  }

  Future<void> _pickAttachment(bool image) async {
    if (_sending || _picking || !_controller.isConnected) return;
    setState(() => _picking = true);
    final picker = widget.pickAttachment;
    LocalAttachment? picked;
    _PendingAttachment? pending;
    try {
      if (picker == null && !Attachments.supported) {
        throw UnsupportedError('Attachments are only supported on Android.');
      }
      picked = await (picker ?? Attachments.pick)(image: image);
      if (picked == null || !mounted) return;
      final maxBytes = image
          ? T3AttachmentUploader.maxImageBytes
          : T3AttachmentUploader.maxFileBytes;
      if (picked.size > maxBytes) {
        throw ArgumentError(
          'Attachment exceeds ${maxBytes ~/ (1024 * 1024)} MiB.',
        );
      }
      final read =
          widget.readAttachmentBytes ?? (path) => File(path).readAsBytes();
      final bytes = await read(picked.path);
      pending = _PendingAttachment(
        T3DraftAttachment(
          localId: 'attachment-${++_nextAttachment}',
          name: picked.name,
          mimeType: picked.mimeType ?? 'application/octet-stream',
          sizeBytes: bytes.length,
          isImage: image,
          status: T3DraftAttachmentStatus.uploading,
        ),
        bytes,
      );
    } catch (error) {
      _showError('attach file', error);
    } finally {
      if (picker == null && picked != null) await Attachments.release(picked);
      if (mounted) setState(() => _picking = false);
    }
    if (!mounted || pending == null) return;
    final attachment = pending;
    setState(() => _attachments.add(attachment));
    await _upload(attachment);
  }

  Future<void> _upload(_PendingAttachment pending) async {
    setState(() => pending.update(T3DraftAttachmentStatus.uploading));
    final draft = pending.draft;
    try {
      final uploaded = await _controller.uploadAttachment(
        name: draft.name,
        mimeType: draft.mimeType,
        bytes: pending.bytes!,
        isImage: draft.isImage,
      );
      if (!mounted) {
        _discardInBackground(uploaded.id);
      } else if (!_attachments.contains(pending)) {
        await _perform(
          'discard attachment',
          () => _controller.discardAttachment(uploaded.id),
        );
      } else {
        setState(() {
          pending.update(T3DraftAttachmentStatus.ready, uploaded: uploaded);
          pending.bytes = null;
        });
      }
    } catch (error) {
      if (mounted && _attachments.contains(pending)) {
        setState(
          () => pending.update(
            T3DraftAttachmentStatus.failed,
            error: error.toString(),
          ),
        );
      } else {
        Diagnostics.record(
          't3.attachmentUploadFailed',
          Diagnostics.errorFields(error),
        );
      }
    }
  }

  void _retryAttachment(String id) {
    final pending =
        _attachments.where((item) => item.draft.localId == id).firstOrNull;
    if (pending != null &&
        pending.draft.status == T3DraftAttachmentStatus.failed) {
      unawaited(_upload(pending));
    }
  }

  Future<void> _removeAttachment(String id) async {
    final pending =
        _attachments.where((item) => item.draft.localId == id).firstOrNull;
    if (_sending || pending == null) return;
    setState(() => _attachments.remove(pending));
    if (pending.draft.uploaded case final uploaded?) {
      await _perform(
        'discard attachment',
        () => _controller.discardAttachment(uploaded.id),
      );
    }
  }

  Future<void> _changeModel(T3ThreadShell thread) =>
      _perform('update model and mode', () async {
        final current = thread.modelSelection;
        final providers = _controller.serverConfig!.providers;
        FocusScope.of(context).unfocus();
        final selected = await showModalBottomSheet<T3ModelPickerResult>(
          context: context,
          isScrollControlled: true,
          builder: (_) => T3ModelPickerSheet(
            providers: providers,
            currentSelection: current,
            currentRuntimeMode: thread.runtimeMode,
            currentInteractionMode: thread.interactionMode,
          ),
        );
        if (!mounted || selected == null) return;

        final model = selected.modelSelection;
        if (model.instanceId != current.instanceId ||
            model.model != current.model ||
            !mapEquals(
              {for (final option in current.options) option.id: option.value},
              {for (final option in model.options) option.id: option.value},
            )) {
          await _controller.updateModelSelection(thread.id, model);
        }
        if (!mounted) return;
        if (selected.runtimeMode != thread.runtimeMode) {
          await _controller.updateRuntimeMode(thread.id, selected.runtimeMode);
        }
        if (!mounted) return;
        if (selected.interactionMode != thread.interactionMode) {
          await _controller.updateInteractionMode(
            thread.id,
            selected.interactionMode,
          );
        }
      });

  Future<void> _send(T3ThreadShell thread) async {
    final draft = _draft.text;
    if (!_canSend(draft)) return;
    final attachments = _readyAttachments;
    setState(() => _sending = true);
    try {
      await _controller.sendMessage(
        threadId: thread.id,
        text: draft,
        modelSelection: thread.modelSelection,
        attachments: attachments,
      );
      if (mounted && _draft.text == draft) _draft.clear();
      _attachments.clear();
    } catch (error) {
      _showError('send message', error);
      if (!mounted) {
        for (final attachment in attachments) {
          _discardInBackground(attachment.id);
        }
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Widget _tile(T3TurnItem item, Map<String, T3RuntimeRequest> requests) {
    final threadId = widget.threadId;
    final connected = _controller.isConnected;
    final requestId = switch (item) {
      T3ApprovalRequestItem(:final requestId) ||
      T3UserInputRequestItem(:final requestId) =>
        requestId,
      _ => null,
    };

    return T3TurnItemTile(
      key: ValueKey(item.id),
      item: item,
      runtimeRequest: requests[requestId],
      onRespondApproval: connected
          ? (id, decision, feedback) => _perform(
                'submit approval',
                () => _controller.respondToApproval(
                  threadId: threadId,
                  requestId: id,
                  decision: decision,
                  feedback: feedback,
                ),
              )
          : null,
      onRespondUserInput: connected
          ? (id, answers) => _perform(
                'submit answers',
                () => _controller.respondToUserInput(
                  threadId: threadId,
                  requestId: id,
                  answers: answers,
                ),
              )
          : null,
      onDismissUserInput: connected
          ? (id) => _perform(
                'dismiss input request',
                () => _controller.dismissUserInput(
                  threadId: threadId,
                  requestId: id,
                ),
              )
          : null,
    );
  }

  Widget _timeline(T3ThreadStreamState state) {
    final projection = state.projection;
    if (projection == null) {
      return const Center(child: Text('Loading thread…'));
    }
    final items = projection.visibleTurnItems;
    final canLoad = state.hasMoreHistory && state.historyCursor != null;
    if (items.isEmpty && !canLoad) {
      return const Center(child: Text('No messages yet'));
    }
    final requests = {
      for (final request in projection.runtimeRequests) request.id: request,
    };
    final indices = {
      for (var i = 0; i < items.length; i++)
        ValueKey(items[i].id): items.length - i - 1,
    };

    return ListView.builder(
      reverse: true,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      itemCount: items.length + (canLoad ? 1 : 0),
      findChildIndexCallback: (key) => indices[key],
      itemBuilder: (context, index) {
        if (index < items.length) {
          return _tile(items[items.length - index - 1], requests);
        }
        return Center(
          child: TextButton.icon(
            onPressed:
                !_controller.isConnected || _controller.isLoadingOlderHistory
                    ? null
                    : () => _perform(
                          'load earlier turns',
                          _controller.loadOlderHistory,
                        ),
            icon: const Icon(Icons.history),
            label: const Text('Load earlier turns'),
          ),
        );
      },
    );
  }

  Widget _composer(T3ThreadShell? thread) {
    final attachments = [for (final pending in _attachments) pending.draft];
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (attachments.isNotEmpty)
              IgnorePointer(
                ignoring: _sending,
                child: T3AttachmentStrip(
                  attachments: attachments,
                  onRetry: _retryAttachment,
                  onRemove: _removeAttachment,
                ),
              ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                PopupMenuButton<bool>(
                  tooltip: 'Attach',
                  icon: const Icon(Icons.attach_file),
                  enabled: _controller.isConnected && !_sending && !_picking,
                  onSelected: _pickAttachment,
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: true, child: Text('Attach image')),
                    PopupMenuItem(value: false, child: Text('Attach file')),
                  ],
                ),
                Expanded(
                  child: TextField(
                    controller: _draft,
                    keyboardType: TextInputType.multiline,
                    minLines: 1,
                    maxLines: 5,
                    textInputAction: TextInputAction.newline,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: const InputDecoration(
                      hintText: 'Message T3',
                      isDense: true,
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                ValueListenableBuilder(
                  valueListenable: _draft,
                  builder: (context, draft, _) => IconButton.filled(
                    tooltip: 'Send message',
                    onPressed: thread != null && _canSend(draft.text)
                        ? () => _send(thread)
                        : null,
                    icon: const Icon(Icons.arrow_upward),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final thread = widget.thread;
    final state = _controller.activeThreadState;
    final connected = _controller.isConnected;
    final projection = state.projection;
    final run = state.activeRun;
    final threadId = widget.threadId;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _ThreadHeader(
          thread: thread,
          connected: connected,
          onBack: widget.onBack,
          onChangeModel: thread == null ? null : () => _changeModel(thread),
          hasActiveRun: run != null,
          onInterrupt: () => _perform(
            'stop run',
            () => _controller.interruptActiveRun(threadId),
          ),
          onOpenWebUi: widget.onOpenWebUi,
          onForceStop: () => _perform(
            'force stop thread',
            () => _controller.forceStopThread(threadId),
          ),
        ),
        const Divider(height: 1),
        Expanded(child: _timeline(state)),
        T3QueuePanel(
          queuedRuns: projection == null
              ? const []
              : T3QueuedRunView.fromProjection(projection),
          activeRunningRunId:
              run?.status == T3RunStatus.queued ? null : run?.id,
          queueHeld: projection?.runs.any((run) => run.queueHeld) ?? false,
          enabled: connected,
          onPromoteToSteer: (queuedRunId, targetRunId) =>
              _controller.promoteQueuedRunToSteer(
            threadId: threadId,
            queuedRunId: queuedRunId,
            targetRunId: targetRunId,
          ),
          onEdit: (runId, text) => _controller.editQueuedRun(
            threadId: threadId,
            runId: runId,
            text: text,
          ),
          onCancel: (runId) =>
              _controller.cancelQueuedRun(threadId: threadId, runId: runId),
          onResumeQueue: () => _controller.resumeQueue(threadId),
        ),
        _composer(thread),
      ],
    );
  }
}

class _ThreadHeader extends StatelessWidget {
  const _ThreadHeader({
    required this.thread,
    required this.connected,
    required this.onBack,
    required this.onChangeModel,
    required this.hasActiveRun,
    required this.onInterrupt,
    required this.onOpenWebUi,
    required this.onForceStop,
  });

  final T3ThreadShell? thread;
  final bool connected;
  final VoidCallback? onBack;
  final VoidCallback? onChangeModel;
  final bool hasActiveRun;
  final VoidCallback onInterrupt;
  final VoidCallback onOpenWebUi;
  final VoidCallback onForceStop;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final current = thread;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 10, 12),
      child: Row(
        children: [
          if (onBack != null)
            IconButton(
              tooltip: 'Back to threads',
              onPressed: onBack,
              icon: const Icon(Icons.arrow_back),
            ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  current?.title ?? 'Thread',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium,
                ),
                if (current != null)
                  InkWell(
                    onTap: connected ? onChangeModel : null,
                    child: Row(
                      children: [
                        Flexible(
                          child: T3ProviderBadge(
                            providerInstanceId: current.providerInstanceId,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          flex: 2,
                          child: Text(
                            '${current.modelSelection.model} · '
                            '${current.runtimeMode.wire} · ${current.interactionMode.wire}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall,
                          ),
                        ),
                        const SizedBox(width: 4),
                        const Icon(Icons.tune, size: 14),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          if (hasActiveRun)
            IconButton(
              tooltip: 'Interrupt turn',
              onPressed: connected ? onInterrupt : null,
              icon: const Icon(Icons.stop_circle_outlined),
            ),
          PopupMenuButton<_ThreadAction>(
            tooltip: 'Thread actions',
            enabled: connected,
            onSelected: (action) => switch (action) {
              _ThreadAction.model => onChangeModel!(),
              _ThreadAction.openWebUi => onOpenWebUi(),
              _ThreadAction.forceStop => onForceStop(),
            },
            itemBuilder: (_) => [
              if (current != null)
                const PopupMenuItem(
                  value: _ThreadAction.model,
                  child: Text('Model & mode'),
                ),
              const PopupMenuItem(
                value: _ThreadAction.openWebUi,
                child: Text('Open in T3 Web UI'),
              ),
              const PopupMenuItem(
                value: _ThreadAction.forceStop,
                child: Text('Force stop'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

final class _PendingAttachment {
  _PendingAttachment(this.draft, this.bytes);

  T3DraftAttachment draft;
  List<int>? bytes;

  void update(
    T3DraftAttachmentStatus status, {
    T3UploadedAttachment? uploaded,
    String? error,
  }) {
    draft = T3DraftAttachment(
      localId: draft.localId,
      name: draft.name,
      mimeType: draft.mimeType,
      sizeBytes: draft.sizeBytes,
      isImage: draft.isImage,
      status: status,
      uploaded: uploaded,
      error: error,
    );
  }
}
