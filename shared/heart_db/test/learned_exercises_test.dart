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

  /// An own exercise as a workout carries it: the server embeds the name, the
  /// category and the target, and not whose it is.
  final named = Exercise.fromJson({
    'id': 'ex-own',
    'name': 'Muffin pull-up',
    'category': 'Reps Only',
    'target': 'Other',
  });

  /// The same exercise as the account's own list gives it.
  final own = Exercise.fromJson({...named.toMap(), 'own': 1, 'instructions': 'Chin over the bar.'});

  /// [exercise] under another name.
  Exercise renamed(Exercise exercise, String name) => Exercise.fromJson({...exercise.toMap(), 'name': name});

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
      workout('w2', [bench, named]),
    ], user);

    final stored = (await local.getWorkoutHistory(user))!.toList();
    expect(stored.map((each) => each.id), unorderedEquals(['w1', 'w2']));
    final w2 = stored.firstWhere((each) => each.id == 'w2');
    expect(w2.map((each) => each.exercise.name), ['Bench Press', 'Muffin pull-up']);
  });

  test("the exercise is learned, nobody's, and no part of the catalog", () async {
    await local.storeExercises([bench]);

    await local.storeWorkoutHistory([
      workout('w1', [named]),
    ], user);

    expect(
      await row('ex-own'),
      allOf(containsPair('learned', 1), containsPair('own', 0), containsPair('user_id', null)),
    );
    // not this account's library, nor the next one's on this device
    for (final account in [user, 'whiskers', null]) {
      final (_, catalog) = await local.getExercises(userId: account);
      expect(catalog.map((each) => each.id), ['ex-bench']);
    }
  });

  test('one the store already holds is left exactly as it is', () async {
    // the catalog's read is the authority: here, a name in the user's language
    await local.storeExercises([renamed(bench, 'Жим лёжа')]);

    await local.storeWorkoutHistory([
      workout('w1', [bench]),
    ], user);

    expect(await row('ex-bench'), allOf(containsPair('name', 'Жим лёжа'), containsPair('learned', 0)));
  });

  test("the account's own read makes it an exercise, and the workout keeps it", () async {
    await local.storeWorkoutHistory([
      workout('w1', [named]),
    ], user);

    await local.storeExercises([renamed(own, 'Muffin chin-up')], userId: user);

    expect(
      await row('ex-own'),
      allOf(
        containsPair('learned', 0),
        containsPair('own', 1),
        containsPair('user_id', user),
        containsPair('name', 'Muffin chin-up'),
        containsPair('instructions', 'Chin over the bar.'),
      ),
    );
    final (_, catalog) = await local.getExercises(userId: user);
    expect(catalog.map((each) => each.id), ['ex-own']);
    final [stored] = (await local.getWorkoutHistory(user))!.toList();
    expect(stored.single.exercise.name, 'Muffin chin-up', reason: 'the workout was not dropped by the update');
  });

  test('a template that names an unknown exercise is stored, and a write that fails says so', () async {
    Template session(String id, Exercise exercise) {
      return Template.fromJson({
        'id': id,
        'name': 'Day A',
        'order': 0,
        'exercises': [entry('$id-0', exercise)],
      });
    }

    await local.storeTemplates([session('t1', named)], userId: user);

    expect(await row('ex-own'), containsPair('learned', 1));
    final rows = await db.query('template_exercises', where: 'template_id = ?', whereArgs: ['t1']);
    expect(rows.single['exercise_id'], 'ex-own');

    // the commit is awaited: a refused row reaches the caller
    await db.execute('DROP TABLE template_exercises');
    await expectLater(local.storeTemplates([session('t2', named)], userId: user), throwsA(anything));
  });

  test('one the account no longer has is let go as learned, and what names it keeps it (#948)', () async {
    await local.storeExercises([own], userId: user);
    await local.setExerciseEditPending('ex-own', user, .edited);
    await local.setExerciseNumberedFrom('ex-own', user, 'Muffin pull-up');
    await local.setExerciseUnit(exerciseName: 'ex-own', userId: user, unit: .imperial);
    await local.storeWorkoutHistory([
      workout('w1', [own]),
    ], user);

    await local.letGoOfOwnExercises(['ex-own'], user);

    expect(
      await row('ex-own'),
      allOf(
        containsPair('learned', 1),
        containsPair('own', 0),
        containsPair('user_id', null),
        containsPair('pending_edit', 0),
        containsPair('numbered_from', null),
      ),
    );
    final (_, catalog) = await local.getExercises(userId: user);
    expect(catalog, isEmpty, reason: 'out of the library and every picker');
    expect(await local.getPendingExerciseEdits(user), isEmpty);
    expect(await local.getNumberedExercises(user), isEmpty);
    expect(await local.getExerciseUnits(user), isEmpty);
    final [stored] = (await local.getWorkoutHistory(user))!.toList();
    expect(stored.single.exercise.name, 'Muffin pull-up', reason: 'the sets it named are not taken with it');
  });

  test("letting go touches no other account's exercise, nor the library's (#948)", () async {
    await local.storeExercises([bench]);
    await local.storeExercises([own], userId: 'someone else');

    await local.letGoOfOwnExercises(['ex-own', 'ex-bench'], user);

    expect(await row('ex-own'), allOf(containsPair('own', 1), containsPair('user_id', 'someone else')));
    expect(await row('ex-bench'), containsPair('learned', 0));
  });

  test('what the account was seen to have is read back, and let go of with the row (#948)', () async {
    await local.storeExercises([own], userId: user);
    await local.storeExercises([
      renamed(Exercise.fromJson({...own.toMap(), 'id': 'own-2'}), 'Skipped'),
    ], userId: user);
    expect(await local.getLandedExercises(user), isEmpty, reason: 'none seen to start');

    await local.setExercisesLanded(['ex-own'], user);
    expect(await local.getLandedExercises(user), {'ex-own'});
    expect(await local.getLandedExercises('someone else'), isEmpty);

    await local.letGoOfOwnExercises(['ex-own'], user);
    expect(await local.getLandedExercises(user), isEmpty);
    expect(await row('ex-own'), containsPair('landed', 0));
  });

  test('a store of the row leaves what was seen as it is (#948)', () async {
    await local.storeExercises([own], userId: user);
    await local.setExercisesLanded(['ex-own'], user);

    await local.storeExercises([renamed(own, 'Muffin chin-up')], userId: user);

    expect(await local.getLandedExercises(user), {'ex-own'});
  });
}
