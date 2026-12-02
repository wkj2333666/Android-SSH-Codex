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

String t3AgentLabel(T3Provider provider, Iterable<T3Provider> providers) {
  final name = provider.displayName?.trim();
  if (name == null || name.isEmpty || name == provider.instanceId) {
    return provider.instanceId;
  }
  final needsId = providers.any((other) =>
      other.instanceId != provider.instanceId &&
      (other.driver == provider.driver ||
          (other.displayName?.trim() ?? other.instanceId) == name));
  return needsId ? '$name (${provider.instanceId})' : name;
}

class _T3ModelPickerSheetState extends State<T3ModelPickerSheet> {
  late String _instanceId = widget.currentSelection.instanceId;
  late String _modelSlug = widget.currentSelection.model;
  late Map<String, Object> _options = _savedOptions;
  late T3RuntimeMode _runtimeMode = widget.currentRuntimeMode;
  late T3InteractionMode _interactionMode = widget.currentInteractionMode;

  Iterable<T3Provider> get _availableProviders => widget.providers.where(
        (provider) => _unavailableReason(provider) == null,
      );

  T3Provider? get _provider => widget.providers
      .where((provider) => provider.instanceId == _instanceId)
      .firstOrNull;

  List<T3RuntimeMode> get _supportedRuntimeModes {
    final modes = _provider?.supportedRuntimeModes;
    return modes == null || modes.isEmpty ? T3RuntimeMode.values : modes;
  }

  bool get _isCurrentModel =>
      _instanceId == widget.currentSelection.instanceId &&
      _modelSlug == widget.currentSelection.model;

  Map<String, Object> get _savedOptions => {
        for (final option in widget.currentSelection.options)
          option.id: option.value,
      };

  void _selectProvider(T3Provider provider) {
    _instanceId = provider.instanceId;
    final previousModel = _instanceId == widget.currentSelection.instanceId
        ? provider.models
            .where((model) => model.slug == widget.currentSelection.model)
            .firstOrNull
        : null;
    _selectModel(previousModel ??
        provider.models.where((model) => model.isDefault).firstOrNull ??
        provider.models.first);

    final modes = _supportedRuntimeModes;
    if (!modes.contains(_runtimeMode)) _runtimeMode = modes.first;
    if (provider.showInteractionModeToggle == false) {
      _interactionMode = T3InteractionMode.defaultMode;
    }
  }

  void _selectModel(T3ProviderModel model) {
    _modelSlug = model.slug;
    _options = _isCurrentModel
        ? _savedOptions
        : {
            for (final option in model.options)
              if (_defaultOptionValue(option) case final value?)
                option.id: value,
          };
  }

  Object? _defaultOptionValue(T3ProviderOptionDescriptor option) {
    final current = option.currentValue;
    if (option.type == 'boolean') return current;
    if (option.options.any((choice) => choice.id == current)) return current;
    return option.options.where((choice) => choice.isDefault).firstOrNull?.id;
  }

  void _apply() {
    Navigator.pop(
      context,
      T3ModelPickerResult(
        modelSelection: T3ModelSelection(
          instanceId: _instanceId,
          model: _modelSlug,
          options: [
            for (final option in _options.entries)
              T3OptionSelection(id: option.key, value: option.value),
          ],
        ),
        runtimeMode: _runtimeMode,
        interactionMode: _interactionMode,
      ),
    );
  }

  Widget _option(T3ProviderOptionDescriptor option) {
    final value = _options[option.id];
    final fallback = _defaultOptionValue(option);
    final description = option.description;
    if (option.type == 'boolean') {
      return SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(option.label),
        subtitle: description == null ? null : Text(description),
        value: (value is bool ? value : fallback) == true,
        onChanged: (value) => setState(() => _options[option.id] = value),
      );
    }

    return DropdownButtonFormField<String>(
      initialValue: option.options.any((choice) => choice.id == value)
          ? value as String
          : fallback as String?,
      isExpanded: true,
      decoration: InputDecoration(
        labelText: option.label,
        helperText: description,
        helperMaxLines: 3,
      ),
      items: [
        for (final choice in option.options)
          DropdownMenuItem(value: choice.id, child: _menuLabel(choice.label)),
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
    final providers = _availableProviders.toList();
    final available = providers.contains(provider);
    final models = available ? provider!.models : const <T3ProviderModel>[];
    final model = models.where((model) => model.slug == _modelSlug).firstOrNull;
    final agentLabel = provider == null
        ? _instanceId
        : t3AgentLabel(provider, widget.providers);
    final unavailableReason =
        provider == null ? null : _unavailableReason(provider);
    final reason = widget.providers.isEmpty
        ? 'No providers were reported.'
        : provider == null
            ? 'Agent unavailable.'
            : unavailableReason == null
                ? null
                : '$agentLabel: $unavailableReason';
    final runtimeModes = _supportedRuntimeModes;
    final canApply = providers.isNotEmpty || widget.providers.isEmpty;

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            Text('Choose model', style: Theme.of(context).textTheme.titleLarge),
            DropdownButtonFormField<String>(
              key: ValueKey(('provider', _instanceId, available)),
              decoration: const InputDecoration(labelText: 'Agent'),
              initialValue: available ? _instanceId : null,
              hint: _menuLabel(agentLabel),
              disabledHint: _menuLabel(agentLabel),
              isExpanded: true,
              items: [
                for (final candidate in providers)
                  DropdownMenuItem(
                    value: candidate.instanceId,
                    child:
                        _menuLabel(t3AgentLabel(candidate, widget.providers)),
                  ),
              ],
              onChanged:
                  providers.isEmpty || (available && providers.length == 1)
                      ? null
                      : (id) {
                          if (id == null || id == _instanceId) return;
                          setState(() => _selectProvider(providers.firstWhere(
                                (candidate) => candidate.instanceId == id,
                              )));
                        },
            ),
            if (reason != null) Text(reason),
            DropdownButtonFormField<String>(
              key: ValueKey(('model', _instanceId, model?.slug)),
              decoration: const InputDecoration(labelText: 'Model'),
              initialValue: model?.slug,
              hint: _menuLabel(_modelSlug),
              disabledHint: _menuLabel(_modelSlug),
              isExpanded: true,
              items: [
                for (final candidate in models)
                  DropdownMenuItem(
                    value: candidate.slug,
                    child: _menuLabel(candidate.name),
                  ),
              ],
              onChanged: models.isEmpty
                  ? null
                  : (slug) {
                      if (slug == null || slug == _modelSlug) return;
                      setState(() => _selectModel(models.firstWhere(
                            (candidate) => candidate.slug == slug,
                          )));
                    },
            ),
            if (model != null)
              for (final option in model.options)
                KeyedSubtree(
                  key: ValueKey((_instanceId, model.slug, option.id)),
                  child: _option(option),
                ),
            for (final candidate in widget.providers)
              if (candidate.instanceId != _instanceId &&
                  _unavailableReason(candidate) != null)
                Text('${t3AgentLabel(candidate, widget.providers)}: '
                    '${_unavailableReason(candidate)}'),
            if (canApply)
              DropdownButtonFormField<T3RuntimeMode>(
                key: ValueKey(('runtimeMode', _instanceId, _runtimeMode)),
                decoration: const InputDecoration(labelText: 'Runtime mode'),
                initialValue: _runtimeMode,
                isExpanded: true,
                items: [
                  if (!runtimeModes.contains(_runtimeMode))
                    DropdownMenuItem(
                      value: _runtimeMode,
                      child: _menuLabel(_modeLabel(_runtimeMode)),
                    ),
                  for (final mode in runtimeModes)
                    DropdownMenuItem(
                      value: mode,
                      child: _menuLabel(_modeLabel(mode)),
                    ),
                ],
                onChanged: (mode) {
                  if (mode != null) setState(() => _runtimeMode = mode);
                },
              ),
            if (canApply && provider?.showInteractionModeToggle != false)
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
            OverflowBar(
              alignment: MainAxisAlignment.end,
              spacing: 8,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: canApply && (model != null || _isCurrentModel)
                      ? _apply
                      : null,
                  child: const Text('Apply'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  static Widget _menuLabel(String label) =>
      Text(label, maxLines: 1, overflow: TextOverflow.ellipsis);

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
