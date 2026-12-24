/// The shape a task's answer must have: a small subset of JSON Schema, which
/// both platforms can hold a model to (Foundation Models' dynamic generation
/// schemas, Gemini Nano's structured output) and which [validate] checks again
/// on the way back. An answer that fails [validate] is never used.
sealed class Schema {
  final String? description;

  const Schema({this.description});

  const factory Schema.object(Map<String, Schema> properties, {String? description, Set<String>? required}) =
      ObjectSchema;

  const factory Schema.array(Schema items, {String? description, int? minItems, int? maxItems}) = ArraySchema;

  const factory Schema.string({String? description, List<String>? anyOf}) = StringSchema;

  const factory Schema.number({String? description, num? minimum, num? maximum, bool integer}) = NumberSchema;

  const factory Schema.boolean({String? description}) = BooleanSchema;

  /// [inner], or null.
  const factory Schema.nullable(Schema inner) = NullableSchema;

  /// The schema as JSON Schema, which is what crosses to the platform.
  Map<String, Object?> toJson();

  /// What is wrong with [value], at which path; empty when nothing is.
  List<String> validate(Object? value, [String path = r'$']);
}

final class ObjectSchema extends Schema {
  final Map<String, Schema> properties;

  /// The properties that must be there; when null, every one that isn't
  /// [Schema.nullable], which may be left out as well as null (Foundation
  /// Models leaves an optional property out rather than writing null).
  final Set<String>? required;

  const ObjectSchema(this.properties, {super.description, this.required});

  Set<String> get requiredNames {
    return required ??
        {
          for (final MapEntry(:key, :value) in properties.entries)
            if (value is! NullableSchema) key,
        };
  }

  @override
  Map<String, Object?> toJson() => {
    'type': 'object',
    'description': ?description,
    'properties': {for (final MapEntry(:key, :value) in properties.entries) key: value.toJson()},
    // the order a model writes them in, which a JSON object can't keep
    'propertyOrder': properties.keys.toList(),
    'required': requiredNames.toList(),
  };

  @override
  List<String> validate(Object? value, [String path = r'$']) {
    if (value is! Map) return ['$path: not an object'];
    return [
      for (final name in requiredNames)
        if (!value.containsKey(name)) '$path.$name: missing',
      for (final MapEntry(:key, value: schema) in properties.entries)
        if (value.containsKey(key)) ...schema.validate(value[key], '$path.$key'),
    ];
  }
}

final class ArraySchema extends Schema {
  final Schema items;
  final int? minItems;
  final int? maxItems;

  const ArraySchema(this.items, {super.description, this.minItems, this.maxItems});

  @override
  Map<String, Object?> toJson() => {
    'type': 'array',
    'description': ?description,
    'items': items.toJson(),
    'minItems': ?minItems,
    'maxItems': ?maxItems,
  };

  @override
  List<String> validate(Object? value, [String path = r'$']) {
    if (value is! List) return ['$path: not an array'];
    return [
      if (minItems case final int min when value.length < min) '$path: fewer than $min',
      if (maxItems case final int max when value.length > max) '$path: more than $max',
      for (final (index, each) in value.indexed) ...items.validate(each, '$path[$index]'),
    ];
  }
}

final class StringSchema extends Schema {
  final List<String>? anyOf;

  const StringSchema({super.description, this.anyOf});

  @override
  Map<String, Object?> toJson() => {'type': 'string', 'description': ?description, 'enum': ?anyOf};

  @override
  List<String> validate(Object? value, [String path = r'$']) {
    return switch (value) {
      String() when anyOf != null && !anyOf!.contains(value) => ['$path: "$value" is not one of $anyOf'],
      String() => const [],
      _ => ['$path: not a string'],
    };
  }
}

final class NumberSchema extends Schema {
  final num? minimum;
  final num? maximum;
  final bool integer;

  const NumberSchema({super.description, this.minimum, this.maximum, this.integer = false});

  @override
  Map<String, Object?> toJson() => {
    'type': integer ? 'integer' : 'number',
    'description': ?description,
    'minimum': ?minimum,
    'maximum': ?maximum,
  };

  @override
  List<String> validate(Object? value, [String path = r'$']) {
    if (value is! num) return ['$path: not a number'];
    return [
      if (integer && value != value.roundToDouble()) '$path: not a whole number',
      if (minimum case final num min when value < min) '$path: under $min',
      if (maximum case final num max when value > max) '$path: over $max',
    ];
  }
}

final class BooleanSchema extends Schema {
  const BooleanSchema({super.description});

  @override
  Map<String, Object?> toJson() => {'type': 'boolean', 'description': ?description};

  @override
  List<String> validate(Object? value, [String path = r'$']) {
    return value is bool ? const [] : ['$path: not a boolean'];
  }
}

final class NullableSchema extends Schema {
  final Schema inner;

  const NullableSchema(this.inner) : super(description: null);

  @override
  Map<String, Object?> toJson() => {...inner.toJson(), 'nullable': true};

  @override
  List<String> validate(Object? value, [String path = r'$']) {
    return value == null ? const [] : inner.validate(value, path);
  }
}
