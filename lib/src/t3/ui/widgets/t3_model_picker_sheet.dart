import 'package:flutter/material.dart';

import '../../model/t3_server_config.dart';

final class T3ModelPickerResult {
  const T3ModelPickerResult({
    required this.modelSelection,
    required this.runtimeMode,
    required this.interactionMode,
  });

  final T3ModelSelection modelSelection;
  final T3RuntimeMode runtimeMode;
  final T3InteractionMode interactionMode;
}

class T3ModelPickerSheet extends StatefulWidget {
  const T3ModelPickerSheet({
    required this.providers,
    required this.currentSelection,
    required this.currentRuntimeMode,
    required this.currentInteractionMode,
    super.key,
  });

  final List<T3Provider> providers;
  final T3ModelSelection currentSelection;
  final T3RuntimeMode currentRuntimeMode;
  final T3InteractionMode currentInteractionMode;

  @override
  State<T3ModelPickerSheet> createState() => _T3ModelPickerSheetState();
}

class _T3ModelPickerSheetState extends State<T3ModelPickerSheet> {
  T3Provider? _provider;
  T3ProviderModel? _model;
  Map<String, Object> _options = {};
  late T3RuntimeMode _runtimeMode;
  late T3InteractionMode _interactionMode;

  Iterable<T3Provider> get _availableProviders => widget.providers.where(
        (provider) =>
            provider.enabled &&
            provider.installed &&
            provider.models.isNotEmpty,
      );

  List<T3RuntimeMode> get _runtimeModes {
    final modes = _provider?.supportedRuntimeModes;
    if (modes == null || modes.isEmpty) return T3RuntimeMode.values;
    return modes;
  }

  @override
  void initState() {
    super.initState();
    _runtimeMode = widget.currentRuntimeMode;
    _interactionMode = widget.currentInteractionMode;
    _selectProvider(_findProvider(widget.currentSelection.instanceId));
  }

  @override
  void didUpdateWidget(T3ModelPickerSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.providers != widget.providers) {
      final previousProvider = _provider;
      final previousModel = _model;
      final previousOptions = _options;
      final provider = _findProvider(
        previousProvider?.instanceId ?? widget.currentSelection.instanceId,
      );
      _selectProvider(provider);
      if (provider?.instanceId == previousProvider?.instanceId &&
          previousModel != null) {
        final model = provider!.models
            .where((model) => model.slug == previousModel.slug)
            .firstOrNull;
        if (model != null) _selectModel(model, previousOptions);
      }
    }
  }

  T3Provider? _findProvider(String instanceId) =>
      _availableProviders
          .where((provider) => provider.instanceId == instanceId)
          .firstOrNull ??
      _availableProviders.firstOrNull;

  void _selectProvider(T3Provider? provider) {
    _provider = provider;
    final models = provider?.models ?? const [];
    final selection = widget.currentSelection;
    final model = (provider?.instanceId == selection.instanceId
            ? models.where((model) => model.slug == selection.model).firstOrNull
            : null) ??
        models.where((model) => model.isDefault).firstOrNull ??
        models.firstOrNull;
    _selectModel(model);

    final modes = _runtimeModes;
    if (!modes.contains(_runtimeMode)) {
      _runtimeMode = modes.first;
    }
    if (provider?.showInteractionModeToggle == false) {
      _interactionMode = T3InteractionMode.defaultMode;
    }
  }

  void _selectModel(T3ProviderModel? model, [Map<String, Object>? draft]) {
    _model = model;
    _options = {};
    if (model == null) return;

    final selection = widget.currentSelection;
    final saved = draft ??
        {
          if (_provider?.instanceId == selection.instanceId &&
              model.slug == selection.model)
            for (final option in selection.options) option.id: option.value,
        };

    for (final option in model.options) {
      final value = saved[option.id];
      final current = option.currentValue;
      if (option.type == 'boolean') {
        if (value is bool) {
          _options[option.id] = value;
        } else if (current is bool) {
          _options[option.id] = current;
        }
      } else if (option.options.any((choice) => choice.id == value)) {
        _options[option.id] = value!;
      } else if (option.options.any((choice) => choice.id == current)) {
        _options[option.id] = current!;
      } else if (option.options.where((choice) => choice.isDefault).firstOrNull
          case final defaultChoice?) {
        _options[option.id] = defaultChoice.id;
      }
    }
  }

  void _apply() {
    final provider = _provider;
    final model = _model;
    final selection = provider == null || model == null
        ? widget.currentSelection
        : T3ModelSelection(
            instanceId: provider.instanceId,
            model: model.slug,
            options: [
              for (final option in _options.entries)
                T3OptionSelection(id: option.key, value: option.value),
            ],
          );
    Navigator.pop(
      context,
      T3ModelPickerResult(
        modelSelection: selection,
        runtimeMode: _runtimeMode,
        interactionMode: _interactionMode,
      ),
    );
  }

  Widget _option(T3ProviderOptionDescriptor option) {
    final value = _options[option.id];
    final description = option.description;
    if (option.type == 'boolean') {
      return SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(option.label),
        subtitle: description == null ? null : Text(description),
        value: value == true,
        onChanged: (value) => setState(() => _options[option.id] = value),
      );
    }

    return DropdownButtonFormField<String>(
      initialValue: value as String?,
      isExpanded: true,
      decoration: InputDecoration(
        labelText: option.label,
        helperText: description,
        helperMaxLines: 3,
      ),
      items: [
        for (final choice in option.options)
          DropdownMenuItem(value: choice.id, child: Text(choice.label)),
      ],
      onChanged: option.options.isEmpty
          ? null
          : (value) {
              if (value != null) {
                setState(() => _options[option.id] = value);
              }
            },
    );
  }

  @override
  Widget build(BuildContext context) {
    final provider = _provider;
    final model = _model;
    final noProviders = widget.providers.isEmpty;

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            Text('Choose model', style: Theme.of(context).textTheme.titleLarge),
            if (provider != null) ...[
              DropdownButtonFormField<String>(
                key: ValueKey(('provider', provider.instanceId)),
                decoration: const InputDecoration(labelText: 'Provider'),
                initialValue: provider.instanceId,
                isExpanded: true,
                items: [
                  for (final candidate in _availableProviders)
                    DropdownMenuItem(
                      value: candidate.instanceId,
                      child:
                          Text(candidate.displayName ?? candidate.instanceId),
                    ),
                ],
                onChanged: (id) {
                  if (id == null || id == provider.instanceId) return;
                  setState(() {
                    _selectProvider(
                      _availableProviders.firstWhere(
                        (candidate) => candidate.instanceId == id,
                      ),
                    );
                  });
                },
              ),
              DropdownButtonFormField<String>(
                key: ValueKey(('model', provider.instanceId, model?.slug)),
                decoration: const InputDecoration(labelText: 'Model'),
                initialValue: model?.slug,
                isExpanded: true,
                items: [
                  for (final candidate in provider.models)
                    DropdownMenuItem(
                      value: candidate.slug,
                      child: Text(candidate.name),
                    ),
                ],
                onChanged: (slug) {
                  if (slug == null || slug == model?.slug) return;
                  setState(() {
                    _selectModel(
                      provider.models.firstWhere(
                        (candidate) => candidate.slug == slug,
                      ),
                    );
                  });
                },
              ),
              if (model != null)
                for (final option in model.options)
                  KeyedSubtree(
                    key: ValueKey((provider.instanceId, model.slug, option.id)),
                    child: _option(option),
                  ),
            ] else if (noProviders)
              Text(
                'Current model: ${widget.currentSelection.model}. '
                'No providers were reported.',
              )
            else
              const Text('No providers with selectable models.'),
            for (final candidate in widget.providers)
              if (_unavailableReason(candidate) case final reason?)
                Text(
                    '${candidate.displayName ?? candidate.instanceId}: $reason'),
            if (provider != null || noProviders)
              DropdownButtonFormField<T3RuntimeMode>(
                key: ValueKey(
                    ('runtimeMode', provider?.instanceId, _runtimeMode)),
                decoration: const InputDecoration(labelText: 'Runtime mode'),
                initialValue: _runtimeMode,
                isExpanded: true,
                items: [
                  for (final mode in _runtimeModes)
                    DropdownMenuItem(
                        value: mode, child: Text(_modeLabel(mode))),
                ],
                onChanged: (mode) {
                  if (mode != null) setState(() => _runtimeMode = mode);
                },
              ),
            if ((provider != null || noProviders) &&
                provider?.showInteractionModeToggle != false)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Plan mode'),
                value: _interactionMode == T3InteractionMode.plan,
                onChanged: (enabled) => setState(() {
                  _interactionMode = enabled
                      ? T3InteractionMode.plan
                      : T3InteractionMode.defaultMode;
                }),
              ),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: FilledButton(
                onPressed: model != null || noProviders ? _apply : null,
                child: const Text('Apply'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static String? _unavailableReason(T3Provider provider) {
    if (!provider.enabled) return 'Disabled';
    if (!provider.installed) return 'Not installed';
    if (provider.models.isEmpty) return 'No models reported';
    return null;
  }

  static String _modeLabel(T3RuntimeMode mode) => switch (mode) {
        T3RuntimeMode.approvalRequired => 'Approval required',
        T3RuntimeMode.autoAcceptEdits => 'Auto-accept edits',
        T3RuntimeMode.auto => 'Auto',
        T3RuntimeMode.fullAccess => 'Full access',
      };
}
