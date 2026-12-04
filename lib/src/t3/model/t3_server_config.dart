final class T3SchemaException implements Exception {
  const T3SchemaException(this.path, this.message);

  final String path;
  final String message;

  @override
  String toString() => 'T3SchemaException at $path: $message';
}

/// Field readers shared by the T3 models and reducers.
final class T3Wire {
  const T3Wire(this.json, this.path);

  final Map<String, Object?> json;
  final String path;

  Never invalid(String field, String expected) =>
      throw T3SchemaException('$path.$field', 'Expected $expected');

  T required<T extends Object>(String field) {
    final value = json[field];
    if (value is T) return value;
    invalid(field, '$T');
  }

  T? nullable<T extends Object>(String field, {bool optional = false}) {
    if (json[field] == null && (optional || json.containsKey(field))) {
      return null;
    }
    return required<T>(field);
  }

  T? optional<T extends Object>(String field) =>
      json.containsKey(field) ? required<T>(field) : null;

  String id(String field) {
    final value = required<String>(field);
    if (value.trim().isEmpty) invalid(field, 'a non-empty string');
    return value;
  }

  int integer(String field, {int minimum = 0}) {
    final value = required<int>(field);
    if (value < minimum) invalid(field, 'an integer >= $minimum');
    return value;
  }

  String literal(String field, Iterable<String> values) {
    final value = required<String>(field);
    if (!values.contains(value)) invalid(field, values.join(' or '));
    return value;
  }

  DateTime date(String field) => _date(field, required<String>(field));

  DateTime? nullableDate(String field, {bool optional = false}) {
    final value = nullable<String>(field, optional: optional);
    return value == null ? null : _date(field, value);
  }

  DateTime _date(String field, String value) {
    final parsed = DateTime.tryParse(value);
    if (parsed != null && parsed.isUtc) return parsed;
    invalid(field, 'an ISO-8601 timestamp with a time zone');
  }

  T3Wire object(String field) =>
      T3Wire(required<Map<String, Object?>>(field), '$path.$field');

  List<T> list<T>(String field, T Function(Object?, String) decode) {
    final values = required<List<Object?>>(field);
    return List.unmodifiable([
      for (var index = 0; index < values.length; index++)
        decode(values[index], '$path.$field[$index]'),
    ]);
  }

  List<T> objects<T>(String field, T Function(T3Wire) decode) =>
      list(field, (value, path) => decode(T3Wire(asObject(value, path), path)));

  static Map<String, Object?> asObject(Object? value, String path) {
    if (value is Map<String, Object?>) return value;
    throw T3SchemaException(path, 'Expected a JSON object');
  }

  static String asString(Object? value, String path) {
    if (value is String) return value;
    throw T3SchemaException(path, 'Expected String');
  }

  static Map<String, Object?> freezeObject(Map<String, Object?> json) =>
      Map.unmodifiable(json.map((key, value) => MapEntry(key, _freeze(value))));

  static Object? freezeValue(Object? value) => _freeze(value);

  static Object? _freeze(Object? value) => switch (value) {
        Map<String, Object?>() => freezeObject(value),
        List<Object?>() => List<Object?>.unmodifiable(value.map(_freeze)),
        _ => value,
      };
}

enum T3RuntimeMode {
  approvalRequired('approval-required'),
  autoAcceptEdits('auto-accept-edits'),
  auto('auto'),
  fullAccess('full-access');

  const T3RuntimeMode(this.wire);
  final String wire;

  static T3RuntimeMode fromWire(Object? value, String path) =>
      values.firstWhere(
        (mode) => mode.wire == value,
        orElse: () => throw T3SchemaException(path, 'Expected a runtime mode'),
      );
}

enum T3InteractionMode {
  defaultMode('default'),
  plan('plan');

  const T3InteractionMode(this.wire);
  final String wire;

  static T3InteractionMode fromWire(Object? value, String path) =>
      values.firstWhere(
        (mode) => mode.wire == value,
        orElse: () =>
            throw T3SchemaException(path, 'Expected an interaction mode'),
      );
}

final class T3ServerConfig {
  T3ServerConfig({
    required this.environmentId,
    required this.environmentLabel,
    required this.serverVersion,
    required this.cwd,
    required Iterable<T3Provider> providers,
  }) : providers = List.unmodifiable(providers);

  factory T3ServerConfig.fromJson(Map<String, Object?> json) {
    final wire = T3Wire(json, 'ServerConfig');
    final environment = wire.object('environment');
    return T3ServerConfig(
      environmentId: environment.id('environmentId'),
      environmentLabel: environment.id('label'),
      serverVersion: environment.id('serverVersion'),
      cwd: wire.id('cwd'),
      providers: wire.objects('providers', T3Provider._decode),
    );
  }

  final String environmentId;
  final String environmentLabel;
  final String serverVersion;
  final String cwd;
  final List<T3Provider> providers;
}

final class T3Provider {
  T3Provider({
    required this.instanceId,
    required this.driver,
    this.displayName,
    required this.enabled,
    required this.installed,
    required this.status,
    required Iterable<T3ProviderModel> models,
    Iterable<T3RuntimeMode> supportedRuntimeModes = const [],
    this.showInteractionModeToggle,
  })  : models = List.unmodifiable(models),
        supportedRuntimeModes = List.unmodifiable(supportedRuntimeModes);

  factory T3Provider.fromJson(Map<String, Object?> json) =>
      T3Provider._decode(T3Wire(json, 'ServerProvider'));

  factory T3Provider._decode(T3Wire wire) => T3Provider(
        instanceId: wire.id('instanceId'),
        driver: wire.id('driver'),
        displayName: wire.optional<String>('displayName'),
        enabled: wire.required<bool>('enabled'),
        installed: wire.required<bool>('installed'),
        status: wire
            .literal('status', const ['ready', 'warning', 'error', 'disabled']),
        models: wire.objects('models', T3ProviderModel._decode),
        supportedRuntimeModes: wire.json.containsKey('supportedRuntimeModes')
            ? wire.list('supportedRuntimeModes', T3RuntimeMode.fromWire)
            : const [],
        showInteractionModeToggle:
            wire.optional<bool>('showInteractionModeToggle'),
      );

  final String instanceId;
  final String driver;
  final String? displayName;
  final bool enabled;
  final bool installed;
  final String status;
  final List<T3ProviderModel> models;
  final List<T3RuntimeMode> supportedRuntimeModes;
  final bool? showInteractionModeToggle;
}

final class T3ProviderModel {
  T3ProviderModel({
    required this.slug,
    required this.name,
    this.shortName,
    this.isDefault = false,
    Iterable<T3ProviderOptionDescriptor> options = const [],
  }) : options = List.unmodifiable(options);

  factory T3ProviderModel.fromJson(Map<String, Object?> json) =>
      T3ProviderModel._decode(T3Wire(json, 'ServerProviderModel'));

  factory T3ProviderModel._decode(T3Wire wire) {
    final capabilities = wire.nullable<Map<String, Object?>>('capabilities');
    final descriptors = capabilities?.containsKey('optionDescriptors') ?? false;
    return T3ProviderModel(
      slug: wire.id('slug'),
      name: wire.id('name'),
      shortName: wire.optional<String>('shortName'),
      isDefault: wire.optional<bool>('isDefault') ?? false,
      options: descriptors
          ? wire.object('capabilities').objects(
                'optionDescriptors',
                T3ProviderOptionDescriptor._decode,
              )
          : const [],
    );
  }

  final String slug;
  final String name;
  final String? shortName;
  final bool isDefault;
  final List<T3ProviderOptionDescriptor> options;
}

final class T3ProviderOptionDescriptor {
  T3ProviderOptionDescriptor._({
    required this.id,
    required this.label,
    required this.type,
    required this.description,
    required this.role,
    required this.currentValue,
    required this.options,
    required this.promptInjectedValues,
  });

  factory T3ProviderOptionDescriptor.fromJson(Map<String, Object?> json) =>
      T3ProviderOptionDescriptor._decode(
          T3Wire(json, 'ProviderOptionDescriptor'));

  factory T3ProviderOptionDescriptor._decode(T3Wire wire) {
    final type = wire.literal('type', const ['select', 'boolean']);
    final isSelect = type == 'select';
    final role = wire.optional<String>('role');
    if (role != null && role != 'mode' && !(isSelect && role == 'reasoning')) {
      wire.invalid('role', 'a role supported by $type options');
    }
    return T3ProviderOptionDescriptor._(
      id: wire.id('id'),
      label: wire.id('label'),
      type: type,
      description: wire.optional<String>('description'),
      role: role,
      currentValue: isSelect
          ? wire.optional<String>('currentValue')
          : wire.optional<bool>('currentValue'),
      options: isSelect
          ? wire.objects('options', T3ProviderOptionChoice._decode)
          : const [],
      promptInjectedValues:
          isSelect && wire.json.containsKey('promptInjectedValues')
              ? wire.list('promptInjectedValues', T3Wire.asString)
              : const [],
    );
  }

  final String id;
  final String label;
  final String type;
  final String? description;
  final String? role;
  final Object? currentValue;
  final List<T3ProviderOptionChoice> options;
  final List<String> promptInjectedValues;
}

final class T3ProviderOptionChoice {
  const T3ProviderOptionChoice._(
      this.id, this.label, this.description, this.isDefault);

  factory T3ProviderOptionChoice._decode(T3Wire wire) =>
      T3ProviderOptionChoice._(
        wire.id('id'),
        wire.id('label'),
        wire.optional<String>('description'),
        wire.optional<bool>('isDefault') ?? false,
      );

  final String id;
  final String label;
  final String? description;
  final bool isDefault;
}

final class T3OptionSelection {
  T3OptionSelection({required String id, required Object value})
      : id = T3Wire({'id': id}, 'OptionSelection').id('id'),
        value = _optionValue(value, 'OptionSelection.value');

  const T3OptionSelection._(this.id, this.value);

  factory T3OptionSelection.fromJson(Map<String, Object?> json) =>
      T3OptionSelection._decode(T3Wire(json, 'OptionSelection'));

  factory T3OptionSelection._decode(T3Wire wire) => T3OptionSelection._(
        wire.id('id'),
        _optionValue(wire.json['value'], '${wire.path}.value'),
      );

  final String id;
  final Object value;

  Map<String, Object?> toJson() => {'id': id, 'value': value};

  static Object _optionValue(Object? value, String path) {
    if (value is bool) return value;
    if (value is String && value.trim().isNotEmpty) return value;
    throw T3SchemaException(path, 'Expected a non-empty string or boolean');
  }
}

final class T3ModelSelection {
  T3ModelSelection({
    required this.instanceId,
    required this.model,
    Iterable<T3OptionSelection> options = const [],
  }) : options = List.unmodifiable(options);

  factory T3ModelSelection.fromJson(Map<String, Object?> json) {
    final wire = T3Wire(json, 'ModelSelection');
    return T3ModelSelection(
      instanceId: wire.id('instanceId'),
      model: wire.id('model'),
      options: switch (wire.json['options']) {
        null => const [],
        final Map<String, Object?> legacy => _legacyOptions(legacy),
        _ => wire.objects('options', T3OptionSelection._decode),
      },
    );
  }

  final String instanceId;
  final String model;
  final List<T3OptionSelection> options;

  Map<String, Object?> toJson() => {
        'instanceId': instanceId,
        'model': model,
        'options': [for (final option in options) option.toJson()],
      };

  // The v0.1.13 legacy decoder trims strings and skips unsupported entries.
  static Iterable<T3OptionSelection> _legacyOptions(
      Map<String, Object?> raw) sync* {
    for (final entry in raw.entries) {
      final id = entry.key.trim();
      final rawValue = entry.value;
      if (id.isEmpty) continue;
      if (rawValue is bool) {
        yield T3OptionSelection._(id, rawValue);
      } else if (rawValue is String && rawValue.trim().isNotEmpty) {
        yield T3OptionSelection._(id, rawValue.trim());
      }
    }
  }
}
