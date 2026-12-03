import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../attachments.dart';
import '../../diagnostics.dart';
import '../../ui/widgets/conversation_composer.dart';
import '../../ui/widgets/model_settings_button.dart';
import '../../ui/widgets/timeline_item.dart' show TimelineActivityPanel;
import '../controller/t3_app_controller.dart';
import '../model/t3_queue_commands.dart';
import '../model/t3_server_config.dart';
import '../model/t3_shell_models.dart';
import '../model/t3_thread_models.dart';
import '../model/t3_turn_item.dart';
import '../transport/t3_attachment_uploader.dart';
import 'widgets/t3_attachment_strip.dart';
import 'widgets/t3_model_picker_sheet.dart';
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
  bool _updatingSettings = false;
  T3ServerConfig? _settingsConfig;
  _AcknowledgedSetting<T3ModelSelection>? _acknowledgedModel;
  _AcknowledgedSetting<T3RuntimeMode>? _acknowledgedRuntimeMode;
  _AcknowledgedSetting<T3InteractionMode>? _acknowledgedInteractionMode;
  int _nextAttachment = 0;

  T3AppController get _controller => widget.controller;
  bool get _canUseThreadState =>
      _controller.isConnected && _controller.activeThreadError == null;
  T3ThreadShell? get _reportedThread {
    final projected = _controller.activeThreadState.projection?.thread;
    return projected?.id == widget.threadId
        ? projected
        : _controller.shellState.threads[widget.threadId] ?? widget.thread;
  }

  List<T3UploadedAttachment> get _readyAttachments => [
        for (final pending in _attachments)
          if (pending.draft.uploaded case final uploaded?) uploaded,
      ];

  bool _canSend(String text) =>
      _canUseThreadState &&
      !_sending &&
      !_updatingSettings &&
      !_picking &&
      _attachments.every(
        (item) => item.draft.status == T3DraftAttachmentStatus.ready,
      ) &&
      (text.trim().isNotEmpty || _attachments.isNotEmpty);

  @override
  void didUpdateWidget(T3ThreadView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final thread = widget.thread;
    if (thread == null ||
        oldWidget.threadId != widget.threadId ||
        _controller.serverConfig != _settingsConfig) {
      _clearAcknowledgedSettings();
      return;
    }
    if (_acknowledgedModel?.resolve(thread.modelSelection) == null) {
      _acknowledgedModel = null;
    }
    if (_acknowledgedRuntimeMode?.resolve(thread.runtimeMode) == null) {
      _acknowledgedRuntimeMode = null;
    }
    if (_acknowledgedInteractionMode?.resolve(thread.interactionMode) == null) {
      _acknowledgedInteractionMode = null;
    }
  }

  void _clearAcknowledgedSettings() {
    _acknowledgedModel = null;
    _acknowledgedRuntimeMode = null;
    _acknowledgedInteractionMode = null;
  }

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

  T3ModelPickerResult _settingsFor(T3ThreadShell thread) {
    final sameConfig = _settingsConfig == _controller.serverConfig;
    return T3ModelPickerResult(
      modelSelection: (sameConfig
              ? _acknowledgedModel?.resolve(thread.modelSelection)
              : null) ??
          thread.modelSelection,
      runtimeMode: (sameConfig
              ? _acknowledgedRuntimeMode?.resolve(thread.runtimeMode)
              : null) ??
          thread.runtimeMode,
      interactionMode: (sameConfig
              ? _acknowledgedInteractionMode?.resolve(thread.interactionMode)
              : null) ??
          thread.interactionMode,
    );
  }

  Future<void> _changeModel(T3ThreadShell thread) =>
      _perform('update model and mode', () async {
        final controller = _controller;
        final config = controller.serverConfig;
        if (config == null ||
            !controller.isConnected ||
            _sending ||
            _updatingSettings) {
          return;
        }
        final current = _settingsFor(_reportedThread ?? thread);
        FocusScope.of(context).unfocus();
        final selected = await showModalBottomSheet<T3ModelPickerResult>(
          context: context,
          isScrollControlled: true,
          showDragHandle: true,
          builder: (_) => T3ModelPickerSheet(
            providers: config.providers,
            currentSelection: current.modelSelection,
            currentRuntimeMode: current.runtimeMode,
            currentInteractionMode: current.interactionMode,
          ),
        );
        if (!mounted || selected == null) return;

        final changeModel =
            !_sameModel(current.modelSelection, selected.modelSelection);
        final changeRuntime = current.runtimeMode != selected.runtimeMode;
        final changeInteraction =
            current.interactionMode != selected.interactionMode;
        if (!changeModel && !changeRuntime && !changeInteraction) return;

        void requireCurrentThread() {
          if (!mounted ||
              !identical(_controller, controller) ||
              controller.activeThreadId != thread.id ||
              !identical(controller.serverConfig, config) ||
              !controller.isConnected) {
            throw StateError('The thread is no longer ready to update.');
          }
        }

        requireCurrentThread();
        final latest = _settingsFor(_reportedThread ?? thread);
        if (!_sameModel(current.modelSelection, latest.modelSelection) ||
            current.runtimeMode != latest.runtimeMode ||
            current.interactionMode != latest.interactionMode) {
          throw StateError('Thread settings changed. Reopen the picker.');
        }

        setState(() => _updatingSettings = true);
        if (_settingsConfig != config) _clearAcknowledgedSettings();
        _settingsConfig = config;
        try {
          if (changeModel) {
            _acknowledgedModel = await _updateSetting(
              selected.modelSelection,
              (thread) => thread.modelSelection,
              (value) => controller.updateModelSelection(thread.id, value),
              equals: _sameModel,
            );
          }
          if (changeRuntime) {
            requireCurrentThread();
            _acknowledgedRuntimeMode = await _updateSetting(
              selected.runtimeMode,
              (thread) => thread.runtimeMode,
              (value) => controller.updateRuntimeMode(thread.id, value),
            );
          }
          if (changeInteraction) {
            requireCurrentThread();
            _acknowledgedInteractionMode = await _updateSetting(
              selected.interactionMode,
              (thread) => thread.interactionMode,
              (value) => controller.updateInteractionMode(thread.id, value),
            );
          }
        } finally {
          if (mounted) setState(() => _updatingSettings = false);
        }
      });

  Future<_AcknowledgedSetting<T>?> _updateSetting<T>(
    T selected,
    T Function(T3ThreadShell) read,
    Future<void> Function(T) update, {
    bool Function(T, T)? equals,
  }) async {
    final before = _reportedThread;
    await update(selected);
    if (!mounted || before == null) return null;
    final after = _reportedThread;
    if (after == null || after.id != before.id) return null;
    final reported = read(before);
    final same = equals ?? (first, second) => first == second;
    // Dispatch may finish before the thread stream publishes the change.
    return same(reported, read(after))
        ? _AcknowledgedSetting(reported, selected, same)
        : null;
  }

  static bool _sameModel(T3ModelSelection first, T3ModelSelection second) =>
      first.instanceId == second.instanceId &&
      first.model == second.model &&
      mapEquals(
        {for (final option in first.options) option.id: option.value},
        {for (final option in second.options) option.id: option.value},
      );

  Future<void> _send(T3ModelSelection selection) async {
    final draft = _draft.text;
    if (!_canSend(draft)) return;
    final attachments = _readyAttachments;
    setState(() => _sending = true);
    try {
      await _controller.sendMessage(
        threadId: widget.threadId,
        text: draft,
        modelSelection: selection,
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
    final connected = _canUseThreadState;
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
      if (_controller.activeThreadError != null) return const SizedBox.shrink();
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
    final rows = _timelineRows(items);
    final keys = [for (final row in rows) _timelineRowKey(row)];
    final indices = {
      for (var i = 0; i < keys.length; i++) keys[i]: keys.length - i - 1,
    };

    return ListView.builder(
      reverse: true,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      itemCount: rows.length + (canLoad ? 1 : 0),
      findChildIndexCallback: (key) => indices[key],
      itemBuilder: (context, index) {
        if (index < rows.length) {
          final rowIndex = rows.length - index - 1;
          final row = rows[rowIndex];
          if (T3TurnItemTile.groupedActivityLabel(row.first) == null) {
            return _tile(row.single, requests);
          }
          return TimelineActivityPanel(
            key: keys[rowIndex],
            labels: [
              for (final item in row)
                T3TurnItemTile.groupedActivityLabel(item)!,
            ],
            itemBuilder: (context, index) => T3TurnItemTile(
              key: ValueKey(row[index].id),
              item: row[index],
              inActivityGroup: true,
            ),
          );
        }
        return Center(
          child: TextButton.icon(
            onPressed: !_canUseThreadState || _controller.isLoadingOlderHistory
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

  List<List<T3TurnItem>> _timelineRows(List<T3TurnItem> items) {
    final rows = <List<T3TurnItem>>[];
    List<T3TurnItem>? activities;
    for (final item in items) {
      if (T3TurnItemTile.groupedActivityLabel(item) == null) {
        rows.add([item]);
        activities = null;
      } else {
        if (activities == null) {
          activities = [];
          rows.add(activities);
        }
        activities.add(item);
      }
    }
    return rows;
  }

  Key _timelineRowKey(List<T3TurnItem> row) {
    final first = row.first;
    return T3TurnItemTile.groupedActivityLabel(first) == null
        ? ValueKey(first.id)
        : ValueKey(('activity', first.id));
  }

  Widget _composer(T3ThreadShell? thread, VoidCallback? onChangeModel) {
    final attachments = [for (final pending in _attachments) pending.draft];
    final settings = thread == null ? null : _settingsFor(thread);
    final selection = settings?.modelSelection;
    final providers =
        _controller.serverConfig?.providers ?? const <T3Provider>[];
    final provider = providers
        .where((provider) => provider.instanceId == selection?.instanceId)
        .firstOrNull;
    final model = provider?.models
        .where((model) => model.slug == selection?.model)
        .firstOrNull;
    final agentLabel = provider == null
        ? selection?.instanceId ?? 'Model unavailable'
        : t3AgentLabel(provider, providers);
    final modelLabel = model?.name ?? selection?.model;

    return ConversationComposer(
      settings: ComposerSettingsBar(
        child: Tooltip(
          message: settings == null
              ? agentLabel
              : '$agentLabel · ${selection!.model} · '
                  '${settings.runtimeMode.wire} · ${settings.interactionMode.wire}',
          child: ModelSettingsButton(
            buttonKey: const Key('t3-composer-settings'),
            agentLabel: settings == null ? null : agentLabel,
            label: settings == null
                ? agentLabel
                : '$modelLabel · ${settings.runtimeMode.wire} · '
                    '${settings.interactionMode.wire}',
            onPressed: onChangeModel,
          ),
        ),
      ),
      aboveInput: [
        if (attachments.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: IgnorePointer(
              ignoring: _sending,
              child: T3AttachmentStrip(
                attachments: attachments,
                onRetry: _retryAttachment,
                onRemove: _removeAttachment,
              ),
            ),
          ),
        if (_updatingSettings) const LinearProgressIndicator(minHeight: 2),
      ],
      attach: PopupMenuButton<bool>(
        tooltip: 'Attach',
        icon: const Icon(Icons.attach_file),
        enabled: _controller.isConnected && !_sending && !_picking,
        onSelected: _pickAttachment,
        itemBuilder: (_) => const [
          PopupMenuItem(value: true, child: Text('Attach image')),
          PopupMenuItem(value: false, child: Text('Attach file')),
        ],
      ),
      input: ComposerTextField(controller: _draft, hint: 'Message T3'),
      send: ValueListenableBuilder(
        valueListenable: _draft,
        builder: (context, draft, _) => IconButton.filled(
          tooltip: 'Send message',
          onPressed: selection != null && _canSend(draft.text)
              ? () => _send(selection)
              : null,
          icon: const Icon(Icons.arrow_upward),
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
    final changeModel = thread != null &&
            connected &&
            _controller.serverConfig != null &&
            !_sending &&
            !_updatingSettings
        ? () => _changeModel(thread)
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _ThreadHeader(
          thread: thread,
          connected: connected,
          onBack: widget.onBack,
          onChangeModel: changeModel,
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
        if (_controller.activeThreadError != null)
          ListTile(
            title: Text(projection == null
                ? 'Could not load this thread'
                : 'Thread updates stopped'),
            trailing: TextButton(
              onPressed: connected
                  ? () => _perform(
                        'reload thread',
                        () => _controller.selectThread(threadId),
                      )
                  : null,
              child: const Text('Retry'),
            ),
          ),
        Expanded(child: _timeline(state)),
        T3QueuePanel(
          queuedRuns: projection == null
              ? const []
              : T3QueuedRunView.fromProjection(projection),
          activeRunningRunId:
              run?.status == T3RunStatus.queued ? null : run?.id,
          queueHeld: projection?.runs.any((run) => run.queueHeld) ?? false,
          enabled: _canUseThreadState,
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
        _composer(thread, changeModel),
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
            child: Text(
              thread?.title ?? 'Thread',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleMedium,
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
              if (thread != null)
                PopupMenuItem(
                  value: _ThreadAction.model,
                  enabled: onChangeModel != null,
                  child: const Text('Model & mode'),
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

final class _AcknowledgedSetting<T> {
  const _AcknowledgedSetting(this.reported, this.selected, this.equals);

  final T reported;
  final T selected;
  final bool Function(T, T) equals;

  T? resolve(T current) => equals(current, reported) ? selected : null;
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
