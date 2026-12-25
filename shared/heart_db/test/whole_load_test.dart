import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:heart_db/heart_db.dart';
import 'package:heart_models/heart_models.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'real_database.dart';

/// How a weight counts toward volume (#624, heart-api#445): the logged weight
/// is one dumbbell, or one side, and volume counts the whole load, implements
/// times sides done. The queries count it in SQL and heart_models counts it in
/// `ExerciseSet.volume`; the app shows both, so they have to agree, and the
/// weight a record or an estimated 1RM is made of stays the one logged.
void main() {
  sqfliteFfiInit();

  late Database db;
  late LocalDatabase local;

  const user = 'user-1';
  final from = DateTime.utc(2026, 12, 1);
  final to = DateTime.utc(2027, 1, 1);

  Map<String, dynamic> exercise(String id, {String category = 'Dumbbell', int implements = 1, bool oneSided = false}) {
    return {
      'id': id,
      'name': 'Muffin $id',
      'category': category,
      'target': 'Chest',
      'implements': implements,
      'oneSided': oneSided,
    };
  }

  final barbell = exercise('bench', category: 'Barbell');
  final press = exercise('press', implements: 2);
  final row = exercise('row', oneSided: true);
  final splitSquat = exercise('split-squat', implements: 2, oneSided: true);

  setUp(() async {
    db = await openTestDatabase();
    local = await LocalDatabase.init(other: db);
    await db.execute('PRAGMA foreign_keys = ON');
    await local.storeExercises([
      for (final each in [barbell, press, row, splitSquat]) Exercise.fromJson(each),
    ]);
  });

  tearDown(() => db.close());

  Map<String, dynamic> set(String id, {double weight = 20, int reps = 10, Object? sides = 'both', String? type}) {
    return {
      'id': id,
      'completed': true,
      'started_at': '2026-12-05T08:00:00.000Z',
      'reps': reps,
      'weight': weight,
      'set_type': ?type,
      'rpe': null,
      // absent is a server from before sides: `false` here leaves the key out
      if (sides != false) 'sides': sides,
    };
  }

  Workout workout(
    String id,
    Map<String, List<Map<String, dynamic>>> sets, {
    String start = '2026-12-05T08:00:00.000Z',
  }) {
    final exercises = {
      for (final each in [barbell, press, row, splitSquat]) each['id'] as String: each,
    };
    return Workout.fromJson({
      'id': id,
      'name': 'Muffin day',
      'start': start,
      'end': start.replaceFirst('08:', '09:'),
      'exercises': [
        for (final (index, MapEntry(key: exerciseId, value: each)) in sets.entries.indexed)
          {
            'order': index,
            'id': '$id-$exerciseId',
            'exercise': exercises[exerciseId],
            'start': start,
            'sets': each,
          },
      ],
    });
  }

  Future<Workout> readBack(String id) async {
    final history = await local.getWorkoutHistory(user);
    return history!.singleWhere((each) => each.id == id);
  }

  Future<double> totals() async {
    final rows = await local.getTrainingTotals(from, to, userId: user);
    return rows.fold<double>(0, (sum, each) => sum + each.volume);
  }

  Future<num?> chart(String exerciseId) async {
    final rows = await local.getExerciseMetics(user, .totalVolume, exerciseId);
    return rows?.fold<num>(0, (sum, each) => sum + each.$1);
  }

  group('the ticket\'s four cases', () {
    test('a barbell counts as it always did', () async {
      await local.storeWorkoutHistory([
        workout('w1', {
          'bench': [set('s1', weight: 100, reps: 5)],
        }),
      ], user);

      expect(await totals(), 500);
      expect(await chart('bench'), 500);
      final records = await local.getRecord(user, Exercise.fromJson(barbell));
      expect(records?['totalVolume'], 500);
      expect(records?['bestVolume'], isNot(contains('multiplier')));
    });

    test('a press with a dumbbell in each hand counts both, and the weight stays the one logged', () async {
      await local.storeWorkoutHistory([
        workout('w1', {
          'press': [set('s1', weight: 30, reps: 8)],
        }),
      ], user);

      expect(await totals(), 480);
      expect(await chart('press'), 480);
      final records = await local.getRecord(user, Exercise.fromJson(press));
      expect(records?['totalVolume'], 480);
      expect(records?['bestVolume'], containsPair('value', 480));
      expect(records?['bestVolume'], containsPair('multiplier', 2));
      // one dumbbell, as logged: what Previous, the plates and the 1RM read
      expect(records?['heaviest'], containsPair('weight', 30));
      expect(records?['bestVolume'], containsPair('weight', 30));
      final [(top, _)] = (await local.getExerciseMetics(user, .topSetWeight, 'press'))!;
      expect(top, 30);
      final [(average, _)] = (await local.getExerciseMetics(user, .averageWorkingWeight, 'press'))!;
      expect(average, 30);
    });

    test('a single-arm row counts both sides', () async {
      await local.storeWorkoutHistory([
        workout('w1', {
          'row': [set('s1', weight: 20, reps: 10)],
        }),
      ], user);

      expect(await totals(), 400);
      expect(await chart('row'), 400);
      expect((await local.getRecord(user, Exercise.fromJson(row)))?['totalVolume'], 400);
    });

    test('a single-arm row done on one side counts that side once', () async {
      await local.storeWorkoutHistory([
        workout('w1', {
          'row': [set('s1', weight: 20, reps: 10, sides: 'left'), set('s2', weight: 20, reps: 10, sides: 'right')],
        }),
      ], user);

      expect(await totals(), 400);
      expect(await chart('row'), 400);
      final records = await local.getRecord(user, Exercise.fromJson(row));
      expect(records?['totalVolume'], 400);
      expect(records?['bestVolume'], containsPair('value', 200));
    });
  });

  test('two dumbbells on a split squat is four: the two counts multiply', () async {
    await local.storeWorkoutHistory([
      workout('w1', {
        'split-squat': [set('s1', weight: 10, reps: 10), set('s2', weight: 10, reps: 10, sides: 'left')],
      }),
    ], user);

    expect(await totals(), 400 + 200);
  });

  test('a side on an exercise that is not one-sided is kept and counts for nothing', () async {
    await local.storeWorkoutHistory([
      workout('w1', {
        'bench': [set('s1', weight: 100, reps: 5, sides: 'left')],
      }),
    ], user);

    expect(await totals(), 500);
    expect((await readBack('w1')).single.single.sides, SetSides.left);
  });

  group('a set\'s sides through the mirror', () {
    test('both is stored as no word, and a side as its word', () async {
      await local.storeWorkoutHistory([
        workout('w1', {
          'row': [set('s1'), set('s2', sides: 'left'), set('s3', sides: null), set('s4', sides: false)],
        }),
      ], user);

      final rows = await db.query('sets', columns: ['id', 'sides'], orderBy: 'id');
      expect(rows.map((each) => each['sides']), [null, 'left', null, null]);

      final stored = (await readBack('w1')).single.toList();
      expect(stored.map((each) => each.sides), [SetSides.both, SetSides.left, SetSides.both, SetSides.both]);
      // read from a store that keeps them, every set says its sides again
      expect(stored.map((each) => each.toMap()['sides']), ['both', 'left', 'both', 'both']);
    });

    test('a word a newer build wrote is kept as it came, and counts as both', () async {
      await local.storeWorkoutHistory([
        workout('w1', {
          'row': [set('s1', sides: 'alternating')],
        }),
      ], user);

      expect((await db.query('sets')).single['sides'], 'alternating');
      final stored = (await readBack('w1')).single.single;
      expect((stored.sides, stored.sidesValue), (SetSides.both, 'alternating'));
      expect(await totals(), 400);

      // an edit of something else leaves the word alone
      await local.storeMeasurements(stored..setMeasurements(weight: 25));
      expect((await db.query('sets')).single['sides'], 'alternating');
    });

    test('marking a side is an edit the store keeps, and taking it back clears it', () async {
      await local.storeWorkoutHistory([
        workout('w1', {
          'row': [set('s1')],
        }),
      ], user);

      final stored = (await readBack('w1')).single.single..sides = .right;
      await local.storeMeasurements(stored);
      expect((await readBack('w1')).single.single.sides, SetSides.right);
      expect(await totals(), 200);

      await local.storeMeasurements(stored..sides = .both);
      expect((await db.query('sets')).single['sides'], isNull);
      expect(await totals(), 400);
    });

    test('a template keeps the side a set is planned for', () async {
      final planned = workout('t1', {
        'row': [set('s1', sides: 'left'), set('s2')],
      });
      final template = Template.fromJson({
        'id': 't1',
        'name': 'Rows',
        'order': 0,
        'exercises': [
          for (final each in planned)
            {
              'id': each.id,
              'exercise': each.exercise.toMap(),
              'sets': [for (final set in each) set.toMap()],
            },
        ],
      });
      await local.storeTemplates([template], userId: user);

      final [read] = (await local.getTemplates(user)).toList();
      expect(read.single.map((each) => each.sides), [SetSides.left, SetSides.both]);
      expect(read.single.exercise.oneSided, isTrue);
    });
  });

  test('an exercise reads back with how its weight counts, in the catalog and inside a workout', () async {
    final catalog = {for (final each in (await local.getExercises(userId: user)).$2) each.id: each};
    expect((catalog['press']!.implementCount, catalog['press']!.oneSided), (2, false));
    expect((catalog['row']!.implementCount, catalog['row']!.oneSided), (1, true));
    expect((catalog['bench']!.implementCount, catalog['bench']!.oneSided), (1, false));

    await local.storeWorkoutHistory([
      workout('w1', {
        'split-squat': [set('s1')],
      }),
    ], user);
    final inside = (await readBack('w1')).single.exercise;
    expect((inside.implementCount, inside.oneSided), (2, true));
  });

  test('over workouts nobody picked, the queries and heart_models count the same volume', () async {
    final random = Random(624);
    const ids = ['bench', 'press', 'row', 'split-squat'];
    const sides = ['both', 'left', 'right', null, false, 'alternating'];
    const types = [null, null, null, 'warmup', 'drop', 'failure'];

    final history = [
      for (final w in Iterable<int>.generate(40))
        workout(
          'w$w',
          {
            for (final id in ids.where((_) => random.nextBool()))
              id: [
                for (final s in Iterable<int>.generate(1 + random.nextInt(5)))
                  set(
                    'w$w-$id-$s',
                    weight: (random.nextInt(160) + 1) * 2.5,
                    reps: 1 + random.nextInt(15),
                    sides: sides[random.nextInt(sides.length)],
                    type: types[random.nextInt(types.length)],
                  ),
              ],
          },
          start: '2026-12-${(1 + w % 28).toString().padLeft(2, '0')}T08:${(w % 60).toString().padLeft(2, '0')}:00.000Z',
        ),
    ];
    await local.storeWorkoutHistory(history, user);

    // as the charts and the totals count: every completed set but a warm-up
    Iterable<ExerciseSet> counted(String? exerciseId) {
      return history
          .expand((each) => each)
          .where((each) => exerciseId == null || each.exercise.id == exerciseId)
          .expand((each) => each)
          .where((set) => set.setType != .warmup);
    }

    double modelled(String? exerciseId) => counted(exerciseId).fold(0, (sum, set) => sum + (set.volume ?? 0));

    expect(await totals(), closeTo(modelled(null), 1e-6));
    for (final id in ids) {
      final rows = await local.getExerciseMetics(user, .totalVolume, id, limit: 100);
      final charted = rows?.fold<num>(0, (sum, each) => sum + each.$1) ?? 0;
      expect(charted, closeTo(modelled(id), 1e-6), reason: id);

      final records = await local.getRecord(user, Exercise.fromJson(exercise(id)));
      expect(records?['totalVolume'] ?? 0, closeTo(modelled(id), 1e-6), reason: '$id records');
    }

    // and the recap's rows carry the count each set was given
    final recap = await local.getRecapSets(from, to, userId: user);
    final recapped = recap.fold<double>(0, (sum, set) => sum + (set.weight ?? 0) * (set.reps ?? 0) * set.multiplier);
    expect(recapped, closeTo(modelled(null), 1e-6));
  });

  test("last time carries each set's side, for Previous to match a side to its own (#549)", () async {
    await local.storeWorkoutHistory([
      workout('w1', {
        'row': [set('left', sides: 'left'), set('right', sides: 'right'), set('both')],
      }),
    ], user);

    final previous = await local.getPreviousSets(user);
    expect(previous['row']?.map((each) => (each['set_id'], each['sides'])), [
      ('left', 'left'),
      ('right', 'right'),
      // both sides is stored as no side, as every set before sides was
      ('both', null),
    ]);
  });
  test("an exercise's history reads each set's side and type, so a page can pair the sides (#549)", () async {
    await local.storeWorkoutHistory([
      workout('w1', {
        'row': [
          set('warm', type: 'warmup'),
          set('left', sides: 'left'),
          set('right', reps: 9, sides: 'right'),
        ],
      }),
    ], user);

    final acts = await local.getExerciseHistory(user, Exercise.fromJson(row));
    expect(acts.single.map((each) => (each.setType, each.sides, each.reps)), [
      (SetType.warmup, SetSides.both, 10),
      (SetType.normal, SetSides.left, 10),
      (SetType.normal, SetSides.right, 9),
    ]);
  });
}
