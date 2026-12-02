import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../controller/t3_app_controller.dart';
import '../model/t3_shell_models.dart';
import '../model/t3_thread_models.dart';
import '../model/t3_turn_item.dart';
import 'widgets/t3_model_picker_sheet.dart';
import 'widgets/t3_provider_badge.dart';
import 'widgets/t3_turn_item_tile.dart';

class T3ThreadView extends StatefulWidget {
  const T3ThreadView({
    required this.controller,
    required this.threadId,
    required this.thread,
    required this.onOpenWebUi,
    this.onBack,
    super.key,
  });

  final T3AppController controller;
  final String threadId;
  final T3ThreadShell? thread;
  final VoidCallback? onBack;
  final Future<void> Function() onOpenWebUi;

  @override
  State<T3ThreadView> createState() => _T3ThreadViewState();
}

enum _ThreadAction { openWebUi, forceStop }

class _T3ThreadViewState extends State<T3ThreadView> {
  final _draft = TextEditingController();
  bool _sending = false;

  T3AppController get _controller => widget.controller;

  @override
  void dispose() {
    _draft.dispose();
    super.dispose();
  }

  Future<void> _perform(
      String action, Future<void> Function() operation) async {
    try {
      await operation();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not $action. $error')),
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
    if (_sending || draft.trim().isEmpty) return;
    setState(() => _sending = true);
    await _perform('send message', () async {
      await _controller.sendMessage(
        threadId: thread.id,
        text: draft,
        modelSelection: thread.modelSelection,
      );
      if (mounted && _draft.text == draft) _draft.clear();
    });
    if (!mounted) return;
    setState(() => _sending = false);
  }

  Widget _tile(
    T3TurnItem item,
    Map<String, T3RuntimeRequest> requests,
  ) {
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

  Widget _composer(T3ThreadShell? thread, T3Run? activeRun) {
    final connected = _controller.isConnected;
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: [
            TextField(
              controller: _draft,
              keyboardType: TextInputType.multiline,
              minLines: 1,
              maxLines: 6,
              decoration: const InputDecoration(
                labelText: 'Message',
                border: OutlineInputBorder(),
              ),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: Wrap(
                spacing: 8,
                children: [
                  if (activeRun != null)
                    OutlinedButton.icon(
                      onPressed: connected
                          ? () => _perform(
                                'stop run',
                                () => _controller.interruptActiveRun(
                                  widget.threadId,
                                ),
                              )
                          : null,
                      icon: const Icon(Icons.stop),
                      label: const Text('Stop'),
                    ),
                  ValueListenableBuilder(
                    valueListenable: _draft,
                    builder: (context, draft, _) => FilledButton.icon(
                      onPressed: connected &&
                              thread != null &&
                              !_sending &&
                              draft.text.trim().isNotEmpty
                          ? () => _send(thread)
                          : null,
                      icon: const Icon(Icons.send_outlined),
                      label: const Text('Send'),
                    ),
                  ),
                ],
              ),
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

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppBar(
          primary: false,
          automaticallyImplyLeading: false,
          leading: widget.onBack == null
              ? null
              : BackButton(onPressed: widget.onBack),
          title:
              Text(thread?.title ?? 'Thread', overflow: TextOverflow.ellipsis),
          actions: [
            PopupMenuButton<_ThreadAction>(
              tooltip: 'Thread actions',
              enabled: connected,
              onSelected: (action) => switch (action) {
                _ThreadAction.openWebUi => widget.onOpenWebUi(),
                _ThreadAction.forceStop => _perform(
                    'force stop thread',
                    () => _controller.forceStopThread(widget.threadId),
                  ),
              },
              itemBuilder: (_) => const [
                PopupMenuItem(
                  value: _ThreadAction.openWebUi,
                  child: Text('Open in T3 Web UI'),
                ),
                PopupMenuItem(
                  value: _ThreadAction.forceStop,
                  child: Text('Force stop'),
                ),
              ],
            ),
          ],
        ),
        if (thread != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                T3ProviderBadge(providerInstanceId: thread.providerInstanceId),
                ActionChip(
                  avatar: const Icon(Icons.tune, size: 16),
                  label: Text(
                    '${thread.modelSelection.model} · '
                    '${thread.runtimeMode.wire} · ${thread.interactionMode.wire}',
                    overflow: TextOverflow.ellipsis,
                  ),
                  onPressed: connected ? () => _changeModel(thread) : null,
                ),
              ],
            ),
          ),
        const Divider(height: 1),
        Expanded(child: _timeline(state)),
        _composer(thread, state.activeRun),
      ],
    );
  }
}
