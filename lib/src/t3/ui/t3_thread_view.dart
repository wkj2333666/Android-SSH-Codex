import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../attachments.dart';
import '../../diagnostics.dart';
import '../../ui/widgets/composer_keyboard_shortcuts.dart';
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
import 'widgets/t3_diff_sheet.dart';
import 'widgets/t3_model_picker_sheet.dart';
import 'widgets/t3_queue_panel.dart';
import 'widgets/t3_subagents_sheet.dart';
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
    this.onOpenExternalUrl,
    this.pickAttachment,
    this.readAttachmentBytes,
    super.key,
  });

  final T3AppController controller;
  final String threadId;
  final T3ThreadShell? thread;
  final VoidCallback? onBack;
  final Future<void> Function() onOpenWebUi;
  final Future<void> Function(Uri uri)? onOpenExternalUrl;
  final T3AttachmentPicker? pickAttachment;
  final T3AttachmentReader? readAttachmentBytes;

  static List<T3TurnItem> filterTimelineItems(List<T3TurnItem> items) {
    final asyncAnswerRunByMessageId = <String, String?>{
      for (final item in items.whereType<T3UserInputRequestItem>())
        if (item.questionAnswer?['requestId'] case final String id
            when id.isNotEmpty)
          'async-answer:$id': item.runId,
    };

    return items.where((item) {
      if (item is T3UserMessageItem) {
        if (item.inputIntent == 'queued_turn' && item.status == 'pending') {
          return false;
        }
        return !asyncAnswerRunByMessageId.containsKey(item.messageId) ||
            asyncAnswerRunByMessageId[item.messageId] != item.runId;
      }
      if (item.status != 'cancelled') return true;
      if (item is T3AssistantMessageItem) {
        return item.text.isNotEmpty ||
            item.attachments.isNotEmpty ||
            item.textOmitted;
      }
      return item is! T3RunInterruptItem;
    }).toList();
  }

  @override
  State<T3ThreadView> createState() => _T3ThreadViewState();
}

enum _ThreadAction { model, openWebUi, forceStop, fork, delete }

class _T3ThreadViewState extends State<T3ThreadView> {
  final _draft = TextEditingController();
  final _attachments = <_PendingAttachment>[];
  bool _picking = false;
  bool _sending = false;
  bool _updatingSettings = false;
  T3SendMode _sendMode = T3SendMode.auto;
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
  void initState() {
    super.initState();
    _restoreDraft();
    _draft.addListener(_persistDraft);
  }

  void _restoreDraft() {
    final text = _controller.draftTextForThread(widget.threadId);
    _draft.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  void _persistDraft() =>
      _controller.setDraftTextForThread(widget.threadId, _draft.text);

  @override
  void didUpdateWidget(T3ThreadView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final threadChanged = oldWidget.threadId != widget.threadId ||
        oldWidget.controller != widget.controller;
    if (threadChanged ||
        _draft.text != _controller.draftTextForThread(widget.threadId)) {
      _draft.removeListener(_persistDraft);
      _restoreDraft();
      _draft.addListener(_persistDraft);
    }
    if (threadChanged || _controller.activeThreadState.activeRun == null) {
      _sendMode = T3SendMode.auto;
    }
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

        final changeModel = !_sameModel(
          current.modelSelection,
          selected.modelSelection,
        );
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

  Future<void> _send(T3ModelSelection selection, T3SendMode sendMode) async {
    final draft = _draft.text;
    if (!_canSend(draft)) return;
    final controller = _controller;
    final threadId = widget.threadId;
    final attachments = _readyAttachments;
    setState(() => _sending = true);
    try {
      await controller.sendMessage(
        threadId: threadId,
        text: draft,
        modelSelection: selection,
        attachments: attachments,
        sendMode: sendMode,
      );
      if (controller.draftTextForThread(threadId) == draft) {
        controller.setDraftTextForThread(threadId, '');
        if (mounted &&
            _controller == controller &&
            widget.threadId == threadId) {
          _draft.clear();
        }
      }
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

  Stream<T3CommandOutputFrame> _subscribeCommandOutput(
    String threadId,
    String itemId,
  ) =>
      _controller.subscribeCommandOutput(threadId: threadId, itemId: itemId);

  Widget _tile(
    T3TurnItem item,
    Map<String, T3RuntimeRequest> requests,
    T3ThreadShell? thread, {
    Map<String, Object?>? subagentRecord,
    bool inActivityGroup = false,
  }) {
    final threadId = widget.threadId;
    final connected = _canUseThreadState;
    final selection =
        thread == null ? null : _settingsFor(thread).modelSelection;
    final requestId = switch (item) {
      T3ApprovalRequestItem(:final requestId) ||
      T3UserInputRequestItem(:final requestId) =>
        requestId,
      _ => null,
    };

    return T3TurnItemTile(
      key: ValueKey(item.id),
      item: item,
      subagentRecord: subagentRecord,
      inActivityGroup: inActivityGroup,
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
      loadAttachmentImage:
          connected ? _controller.loadAttachmentImageBytes : null,
      onSaveSecretSingle: connected
          ? (id, secret) => _controller.answerSecretRequestSingle(
                threadId: threadId,
                turnItemId: id,
                secret: secret,
              )
          : null,
      onSaveSecretFields: connected
          ? (id, values) => _controller.answerSecretRequestFields(
                threadId: threadId,
                turnItemId: id,
                values: values,
              )
          : null,
      onDeclineSecret: connected
          ? (id) => _controller.declineSecretRequest(
                threadId: threadId,
                turnItemId: id,
              )
          : null,
      onOpenExternalUrl: widget.onOpenExternalUrl,
      onRespondFeedback: connected
          ? (id, {required send, includeConversation}) =>
              _controller.answerFeedbackRequest(
                threadId: threadId,
                turnItemId: id,
                send: send,
                includeConversation: includeConversation,
              )
          : null,
      onOpenWebUi: connected ? () => unawaited(widget.onOpenWebUi()) : null,
      onOpenThread: connected
          ? (targetId) => unawaited(
                _perform(
                  'open thread',
                  () => _controller.openChildThread(targetId),
                ),
              )
          : null,
      onImplementPlan: connected && selection != null
          ? (planThreadId, planId) async {
              final controller = _controller;
              final currentThread = _reportedThread ?? thread;
              if (currentThread != null &&
                  _settingsFor(currentThread).interactionMode ==
                      T3InteractionMode.plan) {
                await controller.updateInteractionMode(
                  threadId,
                  T3InteractionMode.defaultMode,
                );
              }
              await controller.sendMessage(
                threadId: threadId,
                text: 'Implement the plan.',
                modelSelection: selection,
                sourcePlanThreadId: planThreadId,
                sourcePlanId: planId,
              );
            }
          : null,
      subscribeCommandOutput: connected ? _subscribeCommandOutput : null,
    );
  }

  Widget _timeline(T3ThreadStreamState state, T3ThreadShell? thread) {
    final projection = state.projection;
    if (projection == null) {
      if (_controller.activeThreadError != null) return const SizedBox.shrink();
      return const Center(child: Text('Loading thread…'));
    }
    final items = T3ThreadView.filterTimelineItems(projection.visibleTurnItems);
    final canLoad = state.hasMoreHistory && state.historyCursor != null;
    if (items.isEmpty && !canLoad) {
      return const Center(child: Text('No messages yet'));
    }
    final requests = {
      for (final request in projection.runtimeRequests) request.id: request,
    };
    final subagentsById = {
      for (final record in projection.subagents) record['id'] as String: record,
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
            final item = row.single;
            return _tile(
              item,
              requests,
              thread,
              subagentRecord: item is T3SubagentItem
                  ? subagentsById[item.subagentId]
                  : null,
            );
          }
          return TimelineActivityPanel(
            key: keys[rowIndex],
            labels: [
              for (final item in row)
                T3TurnItemTile.groupedActivityLabel(item)!,
            ],
            itemBuilder: (context, index) =>
                _tile(row[index], requests, thread, inActivityGroup: true),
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

  bool _acceptSuggestion() {
    final text = _controller.promptSuggestion?.text;
    if (!_canUseThreadState ||
        text == null ||
        text.trim().isEmpty ||
        _draft.text.isNotEmpty) {
      return false;
    }
    _draft.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    _controller.clearPromptSuggestion();
    return true;
  }

  Widget _composer(
    T3ThreadShell? thread,
    VoidCallback? onChangeModel,
    T3Run? run,
    T3Run? activeRunningRun,
  ) {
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

    final suggestion = _controller.promptSuggestion;
    final effectiveSendMode = run == null ||
            (_sendMode == T3SendMode.steer && activeRunningRun == null)
        ? T3SendMode.auto
        : _sendMode;
    final (sendTooltip, sendIcon) = switch (effectiveSendMode) {
      T3SendMode.auto => ('Send message', Icons.arrow_upward),
      T3SendMode.steer => ('Steer current run', Icons.redo),
      T3SendMode.queue => ('Queue message', Icons.schedule),
    };
    final send =
        selection == null ? null : () => _send(selection, effectiveSendMode);

    return ConversationComposer(
      settings: ComposerSettingsBar(
        trailing: run == null
            ? null
            : PopupMenuButton<T3SendMode>(
                key: const Key('t3-send-mode-picker'),
                tooltip: 'Send mode',
                icon: Icon(sendIcon),
                enabled: _canUseThreadState && !_sending,
                initialValue: effectiveSendMode,
                onSelected: (mode) => setState(() => _sendMode = mode),
                itemBuilder: (_) => [
                  const PopupMenuItem(
                    value: T3SendMode.auto,
                    child: Text('Auto — start or steer'),
                  ),
                  PopupMenuItem(
                    value: T3SendMode.steer,
                    enabled: activeRunningRun != null,
                    child: const Text('Steer — redirect active run'),
                  ),
                  const PopupMenuItem(
                    value: T3SendMode.queue,
                    child: Text('Queue — send after active run'),
                  ),
                ],
              ),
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
        if (suggestion != null &&
            suggestion.text.trim().isNotEmpty &&
            _canUseThreadState)
          ValueListenableBuilder(
            valueListenable: _draft,
            builder: (context, draft, _) => draft.text.isEmpty
                ? Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: ActionChip(
                        key: const Key('t3-prompt-suggestion'),
                        avatar: const Icon(
                          Icons.auto_awesome_outlined,
                          size: 16,
                        ),
                        label: Text(
                          suggestion.text,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onPressed: _acceptSuggestion,
                      ),
                    ),
                  )
                : const SizedBox.shrink(),
          ),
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
      input: ComposerKeyboardShortcuts(
        controller: _draft,
        onSend: send,
        onAcceptPrediction: _acceptSuggestion,
        child: ComposerTextField(controller: _draft, hint: 'Message T3'),
      ),
      send: ValueListenableBuilder(
        valueListenable: _draft,
        builder: (context, draft, _) => IconButton.filled(
          tooltip: sendTooltip,
          onPressed: _canSend(draft.text) ? send : null,
          icon: Icon(sendIcon),
        ),
      ),
    );
  }

  Future<void> _showDiff(String threadId, String title) {
    final controller = _controller;
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => T3DiffSheet(
        threadTitle: title,
        loadDiff: ({required ignoreWhitespace}) async {
          // The sheet starts loading during build. The RPC notifies listeners.
          final diff = await Future.microtask(() => controller.loadThreadDiff(
                threadId,
                ignoreWhitespace: ignoreWhitespace,
              ));
          return T3DiffViewData(
            diff: diff.diff,
            repositories: [
              for (final repo in diff.repositories)
                T3RepoDiffViewData(
                  name: repo.name,
                  relativePath: repo.relativePath,
                  diff: repo.diff,
                ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _showSubagents(
    String threadId,
    List<T3SubagentSummary> subagents,
  ) {
    final controller = _controller;
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => T3SubagentsSheet(
        initialSubagents: subagents,
        activeThreadId: threadId,
        loadSubagents: () => controller.loadSubagentsForThread(threadId),
        onSelectThread: controller.openChildThread,
      ),
    );
  }

  Widget _parentBar() {
    final colors = Theme.of(context).colorScheme;
    final parentTitle =
        _controller.parentThreadTitleForActive ?? 'parent thread';
    return Material(
      key: const Key('t3-subagent-parent-bar'),
      color: colors.surfaceContainerHigh,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          spacing: 8,
          children: [
            const Icon(Icons.subdirectory_arrow_left, size: 16),
            const Text('Subagent'),
            Flexible(
              child: TextButton(
                onPressed: () => _perform(
                  'return to parent thread',
                  _controller.navigateBackFromThread,
                ),
                child: Text(
                  'Back to $parentTitle',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _subagentsStrip(String threadId, List<T3SubagentSummary> subagents) {
    return SingleChildScrollView(
      key: const Key('t3-active-subagents-strip'),
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        spacing: 8,
        children: [
          ActionChip(
            avatar: const Icon(Icons.hub_outlined, size: 16),
            label: Text('Subagents (${subagents.length})'),
            onPressed: _controller.isConnected
                ? () => _showSubagents(threadId, subagents)
                : null,
          ),
          for (final subagent in subagents.take(8))
            ActionChip(
              avatar: subagent.isActive
                  ? const SizedBox.square(
                      dimension: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : switch (subagent.status) {
                      'completed' =>
                        const Icon(Icons.check_circle_outline, size: 16),
                      'failed' => Icon(Icons.error_outline,
                          size: 16, color: Theme.of(context).colorScheme.error),
                      'interrupted' ||
                      'cancelled' =>
                        const Icon(Icons.stop_circle_outlined, size: 16),
                      _ => const Icon(Icons.hub_outlined, size: 16),
                    },
              label: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 220),
                child: Text(
                  subagent.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              onPressed: _controller.isConnected
                  ? () => _perform(
                        'open subagent',
                        () => _controller.openChildThread(subagent.threadId),
                      )
                  : null,
            ),
        ],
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
    final activeRunningRun = run?.status == T3RunStatus.queued ? null : run;
    final threadId = widget.threadId;
    final hasParent = _controller.canNavigateToParent;
    final subagents = _controller.activeThreadSubagents;
    final activeSubagents = [
      for (final s in subagents)
        if (s.isActive) s,
    ];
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
        if (hasParent) _parentBar(),
        _ThreadHeader(
          thread: thread,
          connected: connected,
          onBack: widget.onBack,
          backTooltip:
              hasParent ? 'Return to parent thread' : 'Back to threads',
          subagentCount: subagents.length,
          activeSubagentCount: activeSubagents.length,
          onShowSubagents: () => _showSubagents(threadId, subagents),
          onChangeModel: changeModel,
          hasActiveRun: run != null,
          onInterrupt: () => _perform(
            'stop run',
            () => _controller.interruptActiveRun(threadId),
          ),
          onOpenWebUi: widget.onOpenWebUi,
          onViewDiff: () => _showDiff(threadId, thread?.title ?? 'Thread'),
          onFork: () => _perform('fork thread', () async {
            await _controller.forkThread(threadId);
          }),
          onDelete: () => _perform('delete thread', () async {
            final confirmed = await confirmT3ThreadDeletion(
              context,
              thread?.title ?? 'Thread',
            );
            if (mounted && confirmed) await _controller.deleteThread(threadId);
          }),
          onForceStop: () => _perform(
            'force stop thread',
            () => _controller.forceStopThread(threadId),
          ),
        ),
        const Divider(height: 1),
        if (subagents.isNotEmpty) _subagentsStrip(threadId, subagents),
        if (_controller.activeThreadError != null)
          ListTile(
            title: Text(
              projection == null
                  ? 'Could not load this thread'
                  : 'Thread updates stopped',
            ),
            trailing: TextButton(
              onPressed: connected
                  ? () => _perform(
                        'reload thread',
                        () => _controller.openChildThread(threadId),
                      )
                  : null,
              child: const Text('Retry'),
            ),
          ),
        Expanded(child: _timeline(state, thread)),
        T3QueuePanel(
          queuedRuns: projection == null
              ? const []
              : T3QueuedRunView.fromProjection(projection),
          activeRunningRunId: activeRunningRun?.id,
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
        _composer(thread, changeModel, run, activeRunningRun),
      ],
    );
  }
}

class _ThreadHeader extends StatelessWidget {
  const _ThreadHeader({
    required this.thread,
    required this.connected,
    required this.onBack,
    required this.backTooltip,
    required this.subagentCount,
    required this.activeSubagentCount,
    required this.onShowSubagents,
    required this.onChangeModel,
    required this.hasActiveRun,
    required this.onInterrupt,
    required this.onOpenWebUi,
    required this.onForceStop,
    required this.onViewDiff,
    required this.onFork,
    required this.onDelete,
  });

  final T3ThreadShell? thread;
  final bool connected;
  final VoidCallback? onBack;
  final String backTooltip;
  final int subagentCount;
  final int activeSubagentCount;
  final VoidCallback onShowSubagents;
  final VoidCallback? onChangeModel;
  final bool hasActiveRun;
  final VoidCallback onInterrupt;
  final VoidCallback onOpenWebUi;
  final VoidCallback onForceStop;
  final VoidCallback onViewDiff;
  final VoidCallback onFork;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 10, 12),
      child: Row(
        children: [
          if (onBack != null)
            IconButton(
              tooltip: backTooltip,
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
          IconButton(
            tooltip: 'View diff',
            icon: const Icon(Icons.difference_outlined),
            onPressed: connected ? onViewDiff : null,
          ),
          IconButton(
            tooltip: 'Subagents',
            icon: Badge(
              isLabelVisible: subagentCount > 0,
              label: Text(
                  '${activeSubagentCount > 0 ? activeSubagentCount : subagentCount}'),
              child: const Icon(Icons.hub_outlined),
            ),
            onPressed: connected ? onShowSubagents : null,
          ),
          PopupMenuButton<_ThreadAction>(
            tooltip: 'Thread actions',
            enabled: connected,
            onSelected: (action) => switch (action) {
              _ThreadAction.model => onChangeModel!(),
              _ThreadAction.openWebUi => onOpenWebUi(),
              _ThreadAction.forceStop => onForceStop(),
              _ThreadAction.fork => onFork(),
              _ThreadAction.delete => onDelete(),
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
              const PopupMenuItem(
                value: _ThreadAction.fork,
                child: Text('Fork thread'),
              ),
              const PopupMenuItem(
                value: _ThreadAction.delete,
                child: Text('Delete thread'),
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

Future<bool> confirmT3ThreadDeletion(
  BuildContext context,
  String title,
) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete thread permanently?'),
        content: Text(title),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    ) ??
    false;
