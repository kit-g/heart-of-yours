import 'package:askbox/askbox.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const schema = Schema.object({
    'name': Schema.string(),
    'unit': Schema.string(anyOf: ['kg', 'lb']),
    'reps': Schema.nullable(Schema.number(integer: true, minimum: 0)),
    'sets': Schema.array(Schema.boolean(), maxItems: 2),
  });

  test('a fitting value has no problems', () {
    expect(
      schema.validate({
        'name': 'Squat',
        'unit': 'kg',
        'reps': null,
        'sets': [true],
      }),
      isEmpty,
    );
  });

  test('each problem is named with its path', () {
    final problems = schema.validate({
      'unit': 'stone',
      'reps': 2.5,
      'sets': [true, false, 1],
    });
    expect(
      problems,
      containsAll([
        r'$.name: missing',
        r'$.unit: "stone" is not one of [kg, lb]',
        r'$.reps: not a whole number',
        r'$.sets: more than 2',
        r'$.sets[2]: not a boolean',
      ]),
    );
  });

  test('the schema crosses as JSON Schema', () {
    final json = schema.toJson();
    expect(json['type'], 'object');
    expect((json['properties'] as Map)['reps'], {'type': 'integer', 'minimum': 0, 'nullable': true});
  });
}
