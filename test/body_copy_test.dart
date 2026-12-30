import 'package:flutter_test/flutter_test.dart';
import 'package:heart/presentation/routes/body/body.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';

/// How body numbers are written into a form and read back (#910).
void main() {
  late Preferences preferences;

  setUp(() async {
    SharedPreferences.setMockInitialValues({'weightUnit': 'metric', 'distanceUnit': 'metric'});
    preferences = Preferences();
    await preferences.init();
  });

  group('a form reads back what it starts with', () {
    test('a day of food never groups thousands, so 2150 kcal stays 2150', () {
      const calories = KnownField(.calories);
      for (final locale in ['en', 'fr', 'ru', 'es']) {
        final l = lookupL(Locale(locale));
        final text = calories.input(2150, preferences, l);
        expect(parseBodyNumber(text), 2150, reason: '$locale wrote "$text"');
      }
    });

    test('a decimal reads back in a locale with a comma for one', () {
      const weight = KnownField(.bodyWeight);
      final text = weight.input(63.2, preferences, lookupL(const Locale('fr')));
      expect(text, '63,2');
      expect(parseBodyNumber(text), 63.2);
    });

    test('two marks are not a number, and say so', () {
      expect(parseBodyNumber('2,150.5'), isNull);
      expect(bodyNumberInvalid('2,150.5'), isTrue);
      expect(bodyNumberInvalid(''), isFalse);
      expect(parseBodyNumber('10000'), 10000);
    });
  });

  group("a goal's way", () {
    BodyGoal goal(double target) =>
        BodyGoal(id: 'g', field: const KnownField(.bodyWeight), target: target, updatedAt: DateTime(2026));

    test('down from where it started: passing it is reaching it', () {
      expect(bodyGoalLeft(goal(60), 63, start: 65), closeTo(3, .001));
      expect(bodyGoalLeft(goal(60), 59.5, start: 65), isNull);
    });

    test('up from where it started', () {
      expect(bodyGoalLeft(goal(70), 65, start: 60), closeTo(5, .001));
      expect(bodyGoalLeft(goal(70), 71, start: 60), isNull);
    });
  });

  test('days between dates count dates, across a clock change too', () {
    // spring forward in most of Europe and North America happens in March
    expect(bodyDaysBetween(DateTime(2027, 3, 13), DateTime(2027, 3, 15, 0, 30)), 2);
    expect(bodyDaysBetween(DateTime(2027, 3, 28, 23), DateTime(2027, 3, 29, 1)), 1);
  });

  test('food and calories spent are totals for a day; weight and measurements hold', () {
    expect(
      [
        for (final each in BodyMetric.values)
          if (bodyDaily(each)) each,
      ],
      [
        BodyMetric.calories,
        BodyMetric.protein,
        BodyMetric.carbs,
        BodyMetric.fat,
        BodyMetric.activeEnergy,
      ],
    );
  });
}
