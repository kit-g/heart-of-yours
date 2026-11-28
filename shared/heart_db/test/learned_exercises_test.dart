import 'package:flutter_test/flutter_test.dart';
import 'package:heart_db/heart_db.dart';
import 'package:heart_models/heart_models.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'real_database.dart';

/// History and templates that name an exercise this store holds no row for
/// (#776, HEART-OF-YOURS-38).
///
/// The account's own exercises are read when the app starts; history and
/// programs are read again on every return to it. An own exercise made on
/// another device in between, or copied in from a coach's with a program or a
/// logged session, is named by a workout before its own read brings it. The
/// row that points at it was refused, and the whole page went with it.
void main() {
  late Database db;
  late LocalDatabase local;

  const user = 'muffin';

  setUp(() async {
    db = await openTestDatabase();
    local = await LocalDatabase.init(other: db);
  });

  tearDown(() => db.close());

  final bench = Exercise.fromJson({'id': 'ex-bench', 'name': 'Bench Press', 'category': 'Barbell', 'target': 'Chest'});
  final own = Exercise.fromJson({
    'id': 'ex-own',
    'name': 'Muffin pull-up',
    'category': 'Reps Only',
    'target': 'Other',
    'own': 1,
  });

  /// [exercise] under another name.
  Exercise named(Exercise exercise, String name) => Exercise.fromJson({...exercise.toMap(), 'name': name});

  Map<String, dynamic> entry(String id, Exercise exercise) {
    return {
      'id': id,
      'order': 0,
      'exercise': exercise.toMap(),
      'sets': [
        {'id': '$id-s0', 'weight': 60, 'reps': 8, 'completed': 1},
      ],
    };
  }

  Workout workout(String id, List<Exercise> exercises) {
    return Workout.fromJson({
      'id': id,
      'start': '2026-11-22T20:00:00.000Z',
      'end': '2026-11-22T21:00:00.000Z',
      'exercises': [
        for (final (index, each) in exercises.indexed) entry('$id-$index', each),
      ],
    });
  }

  Future<Map<String, Object?>?> row(String exerciseId) async {
    final rows = await db.query('exercises', where: 'id = ?', whereArgs: [exerciseId]);
    return rows.firstOrNull;
  }

  test('a page with a workout that names an unknown exercise is stored whole', () async {
    await local.storeExercises([bench]);

    await local.storeWorkoutHistory([
      workout('w1', [bench]),
      workout('w2', [bench, own]),
    ], user);

    final stored = (await local.getWorkoutHistory(user))!.toList();
    expect(stored.map((each) => each.id), unorderedEquals(['w1', 'w2']));
    final w2 = stored.firstWhere((each) => each.id == 'w2');
    expect(w2.map((each) => each.exercise.name), ['Bench Press', 'Muffin pull-up']);
  });

  test('the exercise is kept as the payload gave it: the account\'s own', () async {
    await local.storeWorkoutHistory([
      workout('w1', [own]),
    ], user);

    expect(await row('ex-own'), allOf(containsPair('own', 1), containsPair('user_id', user)));
  });

  test('one the store already holds is left exactly as it is', () async {
    // the catalog's read is the authority: here, a name in the user's language
    await local.storeExercises([named(bench, 'Жим лёжа')]);

    await local.storeWorkoutHistory([
      workout('w1', [bench]),
    ], user);

    expect(await row('ex-bench'), containsPair('name', 'Жим лёжа'));
  });

  test("the catalog's next read takes the learned row over", () async {
    await local.storeWorkoutHistory([
      workout('w1', [own]),
    ], user);

    await local.storeExercises([named(own, 'Muffin chin-up')], userId: user);

    expect(await row('ex-own'), containsPair('name', 'Muffin chin-up'));
    final [stored] = (await local.getWorkoutHistory(user))!.toList();
    expect(stored.single.exercise.name, 'Muffin chin-up', reason: 'the workout was not dropped by the update');
  });

  test('a template that names an unknown exercise is stored', () async {
    final session = Template.fromJson({
      'id': 't1',
      'name': 'Day A',
      'order': 0,
      'exercises': [entry('t1-0', own)],
    });

    await local.storeTemplates([session], userId: user);

    expect(await row('ex-own'), isNotNull);
    final rows = await db.query('template_exercises', where: 'template_id = ?', whereArgs: ['t1']);
    expect(rows.single['exercise_id'], 'ex-own');
  });
}
