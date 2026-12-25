import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:heart_db/heart_db.dart';
import 'package:heart_db/src/sql.dart' as sql;
import 'package:heart_models/heart_models.dart';
import 'package:mockito/mockito.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart' as ffi;

import 'mocks.mocks.dart';
import 'real_database.dart';
import 'utils.dart';

void main() {
  _activeWorkoutAgainstRealSqlite();

  late LocalDatabase local;
  final db = MockDatabase();
  final txn = MockTransaction();
  final batch = MockBatch();
  final ex = exercise();

  setUp(
    () async {
      reset(db);
      reset(batch);
      local = await LocalDatabase.init(other: db);

      when(
        db.transaction<void>(
          any,
          exclusive: anyNamed('exclusive'),
        ),
      ).thenAnswer(
        (invocation) async {
          final callback = invocation.positionalArguments.first as Future<void> Function(Transaction);
          await callback(txn);
        },
      );

      when(txn.batch()).thenReturn(batch);
    },
  );

  group(
    'Start workout',
    () {
      test(
        'startWorkout inserts workout, exercises, and sets correctly',
        () async {
          final testWorkout = workout(
            exercises: [
              wExercise(
                sets: [
                  ExerciseSet(
                    ex,
                    reps: 10,
                    weight: 20,
                  ),
                  ExerciseSet(
                    ex,
                    reps: 8,
                    weight: 25,
                    // isCompleted: false,
                  ),
                ],
              ),
            ],
          );

          when(
            db.transaction<void>(
              argThat(
                isA<Future<void> Function(Transaction)>(),
              ),
              exclusive: anyNamed('exclusive'),
            ),
          ).thenAnswer(
            (inv) async {
              final callback = inv.positionalArguments.first as Future<void> Function(Transaction);
              await callback(txn);
            },
          );

          when(
            batch.commit(
              noResult: anyNamed('noResult'),
            ),
          ).thenAnswer((_) async => []);

          await local.startWorkout(testWorkout, 'user-1');

          // an upsert, never REPLACE — see workout_detail_test.dart for why
          verify(
            batch.rawInsert(sql.upsertWorkout, argThat(contains(testWorkout.id))),
          ).called(1);

          verify(
            batch.insert(
              'workout_exercises',
              argThat(
                allOf(
                  containsPair('workout_id', testWorkout.id),
                ),
              ),
              conflictAlgorithm: anyNamed('conflictAlgorithm'),
            ),
          ).called(1);

          verify(
            batch.insert(
              'sets',
              argThat(
                allOf(
                  isA<Map<String, dynamic>>(),
                  containsPair('reps', 10),
                  containsPair('weight', 20),
                  containsPair('completed', 0),
                  predicate<Map<String, dynamic>>((map) => map['id'].toString().isNotEmpty),
                ),
              ),
              conflictAlgorithm: anyNamed('conflictAlgorithm'),
            ),
          ).called(1);

          verify(
            batch.commit(noResult: true),
          ).called(1);
        },
      );
    },
  );

  group(
    'Delete workout',
    () {
      test(
        'deleteWorkout removes workout by ID',
        () async {
          const workoutId = 'workout-123';

          when(
            txn.delete(
              'workouts',
              where: anyNamed('where'),
              whereArgs: anyNamed('whereArgs'),
            ),
          ).thenAnswer((_) async => 1); // simulate one row deleted

          await local.deleteWorkout(workoutId);

          verify(
            txn.delete(
              'workouts',
              where: 'id = ?',
              whereArgs: [workoutId],
            ),
          ).called(1);
          // and the program bumps it caused (#346)
          verify(
            txn.delete(
              'program_bases',
              where: 'workout_id = ?',
              whereArgs: [workoutId],
            ),
          ).called(1);
        },
      );

      test(
        'deleteWorkout completes even if no row is deleted',
        () async {
          const workoutId = 'nonexistent-id';

          when(
            txn.delete(
              any,
              where: anyNamed('where'),
              whereArgs: anyNamed('whereArgs'),
            ),
          ).thenAnswer((_) async => 0); // no rows affected

          await local.deleteWorkout(workoutId);

          verify(
            txn.delete(
              'workouts',
              where: 'id = ?',
              whereArgs: [workoutId],
            ),
          ).called(1);
        },
      );

      test(
        'deleteWorkout throws if database fails',
        () async {
          const workoutId = 'faulty-id';

          when(
            txn.delete(any, where: anyNamed('where'), whereArgs: anyNamed('whereArgs')),
          ).thenThrow(MockDatabaseException());

          expect(
            () => local.deleteWorkout(workoutId),
            throwsA(isA<DatabaseException>()),
          );
        },
      );
    },
  );

  group(
    'Finish workout',
    () {
      test(
        'finishWorkout completes successfully and calls expected queries',
        () async {
          final w = workout(finished: true); // a full workout with sets
          const userId = 'user-123';

          when(batch.commit(noResult: true)).thenAnswer((_) async => []);
          when(txn.rawDelete(sql.removeUnfinished, any)).thenAnswer((_) async => 1);

          await local.finishWorkout(w, userId);

          verify(batch.commit(noResult: true)).called(1);

          // the end rides on the row write itself
          verify(
            batch.rawInsert(sql.upsertWorkout, argThat(contains(w.end!.toIso8601String()))),
          ).called(1);

          verify(txn.rawDelete(sql.removeUnfinished, [w.id])).called(1);
        },
      );

      test(
        'an edit is written unsynced, and keeps the sets nobody ticked (#916)',
        () async {
          final w = workout(finished: true);
          const userId = 'user-123';
          when(batch.commit(noResult: true)).thenAnswer((_) async => []);

          await local.storeWorkoutEdit(w, userId);

          verify(batch.commit(noResult: true)).called(1);
          verify(batch.rawInsert(sql.upsertWorkout, any)).called(1);
          verifyNever(txn.rawDelete(sql.removeUnfinished, any));
        },
      );

      test(
        'finishWorkout throws if batch commit fails',
        () async {
          final w = workout(finished: true);
          const userId = 'user-123';

          when(batch.commit(noResult: true)).thenThrow(Exception('fail'));

          expect(
            () => local.finishWorkout(w, userId),
            throwsA(isA<Exception>()),
          );
        },
      );

      test(
        'finishWorkout throws if dropping the unfinished sets fails',
        () async {
          final w = workout(finished: true);
          const userId = 'user-123';

          when(batch.commit(noResult: true)).thenAnswer((_) async => []);
          when(txn.rawDelete(sql.removeUnfinished, any)).thenThrow(MockDatabaseException());

          expect(
            () => local.finishWorkout(w, userId),
            throwsA(isA<DatabaseException>()),
          );
        },
      );
    },
  );

  group(
    'Start exercise',
    () {
      test(
        'startExercise inserts workout_exercise and all sets',
        () async {
          const workoutId = 'w123';
          final we = wExercise(
            sets: [
              set(isCompleted: false),
              set(),
            ],
          );

          when(txn.insert(any, any)).thenAnswer((_) async => 1);
          when(batch.commit(noResult: true)).thenAnswer((_) async => []);
          when(txn.rawQuery(any, any)).thenAnswer(
            (_) async => [
              {'next': 3},
            ],
          );

          await local.startExercise(workoutId, we);

          verify(
            txn.insert(
              'workout_exercises',
              {
                'workout_id': workoutId,
                'exercise_id': we.exercise.id,
                'id': we.id,
                // lands at the end of the workout
                'exercise_order': 3,
              },
            ),
          ).called(1);

          final captured = verify(
            batch.insert('sets', captureAny, conflictAlgorithm: anyNamed('conflictAlgorithm')),
          ).captured;

          expect(
            captured,
            containsAll(
              [
                containsPair('completed', 0),
                containsPair('completed', 1),
              ],
            ),
          );
          verify(batch.commit(noResult: true)).called(1);
        },
      );

      test(
        'startExercise throws if workout_exercises insert fails',
        () async {
          const workoutId = 'w123';
          final we = wExercise();

          when(txn.insert(any, any)).thenThrow(MockDatabaseException());

          expect(
            () => local.startExercise(workoutId, we),
            throwsA(isA<DatabaseException>()),
          );
        },
      );

      test(
        'startExercise throws if batch commit fails',
        () async {
          const workoutId = 'w123';
          final we = wExercise();

          when(txn.insert(any, any)).thenAnswer((_) async => 1);
          when(batch.commit(noResult: true)).thenThrow(MockDatabaseException());

          expect(
            () => local.startExercise(workoutId, we),
            throwsA(isA<DatabaseException>()),
          );
        },
      );
    },
  );

  group(
    'addSet',
    () {
      group(
        'addSet',
        () {
          test(
            'inserts set correctly into sets table',
            () async {
              final ex = exercise(name: 'Push Up');
              final workoutExercise = wExercise(ex: ex);
              final testSet = set(reps: 10, weight: 20);

              when(
                db.insert(any, any),
              ).thenAnswer((_) async => 1);

              await local.addSet(workoutExercise, testSet);

              verify(
                db.insert(
                  'sets',
                  argThat(
                    allOf(
                      isA<Map<String, dynamic>>(),
                      containsPair('exercise_id', workoutExercise.id),
                      containsPair('reps', 10),
                      containsPair('weight', 20.0),
                      containsPair('completed', 1),
                    ),
                  ),
                ),
              ).called(1);
            },
          );

          test(
            'throws when db insert fails',
            () async {
              final workoutExercise = wExercise();
              final testSet = set();

              when(
                db.insert(any, any),
              ).thenThrow(MockDatabaseException());

              expect(
                () => local.addSet(workoutExercise, testSet),
                throwsA(isA<DatabaseException>()),
              );
            },
          );
        },
      );
    },
  );

  group(
    'Remove set',
    () {
      group(
        'removeSet',
        () {
          test(
            'removes set by ID',
            () async {
              final testSet = set();

              when(
                db.delete(any, where: anyNamed('where'), whereArgs: anyNamed('whereArgs')),
              ).thenAnswer((_) async => 1); // 1 row affected

              await local.removeSet(testSet);

              verify(
                db.delete(
                  'sets',
                  where: 'id = ?',
                  whereArgs: [testSet.id],
                ),
              ).called(1);
            },
          );

          test(
            'throws when db delete fails',
            () async {
              final testSet = set();

              when(
                db.delete(any, where: anyNamed('where'), whereArgs: anyNamed('whereArgs')),
              ).thenThrow(MockDatabaseException());

              expect(
                () => local.removeSet(testSet),
                throwsA(isA<DatabaseException>()),
              );
            },
          );
        },
      );
    },
  );

  group(
    'removeExercise',
    () {
      test(
        'removes workout exercise by ID',
        () async {
          final ex = wExercise();

          when(
            db.delete(any, where: anyNamed('where'), whereArgs: anyNamed('whereArgs')),
          ).thenAnswer((_) async => 1); // 1 row affected

          await local.removeExercise(ex);

          verify(
            db.delete(
              'workout_exercises',
              where: 'id = ?',
              whereArgs: [ex.id],
            ),
          ).called(1);
        },
      );

      test(
        'throws when db delete fails',
        () async {
          final ex = wExercise();

          when(
            db.delete(any, where: anyNamed('where'), whereArgs: anyNamed('whereArgs')),
          ).thenThrow(MockDatabaseException());

          expect(
            () => local.removeExercise(ex),
            throwsA(isA<DatabaseException>()),
          );
        },
      );
    },
  );

  group(
    'storeMeasurements',
    () {
      test(
        'updates set measurements in sets table',
        () async {
          final testSet = set(reps: 12, weight: 22.5, duration: 75, distance: 2.0);

          when(
            db.update(
              any,
              any,
              where: anyNamed('where'),
              whereArgs: anyNamed('whereArgs'),
            ),
          ).thenAnswer((_) async => 1); // 1 row updated

          await local.storeMeasurements(testSet);

          verify(
            db.update(
              'sets',
              // the type, RPE, tick time, target and sides ride along: a row
              // without them reads back as a plain, unrated set (#151), ticked
              // at no time (#134), aiming at nothing (#173), on both sides (#624)
              {
                ...testSet.toRow(),
                'set_type': null,
                'rpe': null,
                'completed_at': null,
                'target': null,
                'sides': null,
              },
              where: 'id = ?',
              whereArgs: [testSet.id],
            ),
          ).called(1);
        },
      );

      test(
        'throws when update fails',
        () async {
          final testSet = set();

          when(
            db.update(any, any, where: anyNamed('where'), whereArgs: anyNamed('whereArgs')),
          ).thenThrow(MockDatabaseException());

          expect(
            () => local.storeMeasurements(testSet),
            throwsA(isA<DatabaseException>()),
          );
        },
      );
    },
  );

  group(
    'markSetAsComplete',
    () {
      test(
        'updates set with completed = 1, and when',
        () async {
          final ticked = DateTime.utc(2026, 10, 3, 18, 42);
          final testSet = set(isCompleted: false)..completedAt = ticked; // initial state doesn't matter here

          when(
            db.update(
              any,
              any,
              where: anyNamed('where'),
              whereArgs: anyNamed('whereArgs'),
            ),
          ).thenAnswer((_) async => 1);

          await local.markSetAsComplete(testSet);

          verify(
            db.update(
              'sets',
              {'completed': 1, 'completed_at': ticked.toIso8601String()},
              where: 'id = ?',
              whereArgs: [testSet.id],
            ),
          ).called(1);
        },
      );

      test(
        'throws if update fails',
        () async {
          final testSet = set();

          when(
            db.update(any, any, where: anyNamed('where'), whereArgs: anyNamed('whereArgs')),
          ).thenThrow(MockDatabaseException());

          expect(
            () => local.markSetAsComplete(testSet),
            throwsA(isA<DatabaseException>()),
          );
        },
      );
    },
  );

  group(
    'markSetAsIncomplete',
    () {
      test(
        'updates set with completed = 0',
        () async {
          final testSet = set(isCompleted: true); // initially completed

          when(
            db.update(
              any,
              any,
              where: anyNamed('where'),
              whereArgs: anyNamed('whereArgs'),
            ),
          ).thenAnswer((_) async => 1);

          await local.markSetAsIncomplete(testSet);

          verify(
            db.update(
              'sets',
              {'completed': 0, 'completed_at': null},
              where: 'id = ?',
              whereArgs: [testSet.id],
            ),
          ).called(1);
        },
      );

      test(
        'throws if update fails',
        () async {
          final testSet = set();

          when(
            db.update(any, any, where: anyNamed('where'), whereArgs: anyNamed('whereArgs')),
          ).thenThrow(MockDatabaseException());

          expect(
            () => local.markSetAsIncomplete(testSet),
            throwsA(isA<DatabaseException>()),
          );
        },
      );
    },
  );

  group(
    'saveExerciseOrder',
    () {
      test(
        'writes each id its position, scoped to the workout',
        () async {
          when(batch.commit(noResult: true)).thenAnswer((_) async => []);

          await local.saveExerciseOrder(['b', 'c', 'a'], 'w123');

          for (final (index, id) in ['b', 'c', 'a'].indexed) {
            verify(
              batch.update(
                'workout_exercises',
                {'exercise_order': index},
                where: 'id = ? AND workout_id = ?',
                whereArgs: [id, 'w123'],
              ),
            ).called(1);
          }

          verify(batch.commit(noResult: true)).called(1);
        },
      );
    },
  );

  group(
    'getActiveWorkout',
    () {
      test(
        'orders exercises by the stored exercise_order, not by row order',
        () async {
          // json_group_array gives no ordering guarantee, so the row deliberately
          // lists the exercises in an order that contradicts exercise_order
          Map<String, dynamic> row(String id, String name, int? order) {
            return {
              'id': id,
              'order': order,
              'exercise': exercise(name: name).toMap(),
              'sets': [],
            };
          }

          final w = workout(finished: false);

          when(db.rawQuery(sql.activeWorkout, ['user-1'])).thenAnswer(
            (_) async => [
              {
                'id': w.id,
                'start': w.start.toIso8601String(),
                'end': null,
                'name': w.name,
                'exercises': jsonEncode([
                  row('third', 'Squat', 2),
                  row('first', 'Push Up', 0),
                  // predates the order column — sorts last, after every ordered row
                  row('legacy', 'Plank', null),
                  row('second', 'Deadlift', 1),
                ]),
              },
            ],
          );

          final result = await local.getActiveWorkout('user-1');

          expect(
            result?.map((each) => each.id).toList(),
            equals(['first', 'second', 'third', 'legacy']),
          );
        },
      );

      test(
        'returns null if no active workout is found',
        () async {
          when(db.rawQuery(any, any)).thenAnswer((_) async => []);

          final result = await local.getActiveWorkout('user-1');

          expect(result, isNull);
          verify(db.rawQuery(sql.activeWorkout, ['user-1'])).called(1);
        },
      );

      test(
        'parses and returns a Workout from a single-row response',
        skip: 'pending postgres migration: SQL still emits exercise as id string',
        () async {
          final sets = [
            set(weight: 20, reps: 10),
            set(weight: 25, reps: 8),
          ];
          final we = wExercise(sets: sets);
          final w = workout(exercises: [we], finished: false);

          // simulate optimized DB row — 1 row representing full workout via join
          final row = {
            'id': w.id,
            'start': w.start.toIso8601String(),
            'end': null,
            'name': w.name,
            'exercises': jsonEncode([
              {
                'id': we.id,
                'exercise': we.exercise.name,
                'order': 0,
                'sets': sets.map((s) => s.toMap()).toList(),
              },
            ]),
          };

          when(db.rawQuery(sql.activeWorkout, ['user-1'])).thenAnswer((_) async => [row]);

          final result = await local.getActiveWorkout('user-1');

          expect(result, isNotNull);
          expect(result?.name, equals(w.name));
          expect(result?.toList().length, equals(1));
          expect(result?.toList().first.sets.length, equals(2));
          expect(result?.toList().first.exercise.name, equals('Push Up'));
          expect(result?.toList().first.sets.first.weight, equals(20));
          expect(result?.toList().first.sets.first.reps, equals(10));

          verify(db.rawQuery(sql.activeWorkout, ['user-1'])).called(1);
        },
      );

      test(
        'returns null if no active workout is found',
        () async {
          when(db.rawQuery(any, any)).thenAnswer((_) async => []);

          final result = await local.getActiveWorkout('user-1');

          expect(result, isNull);
        },
      );
    },
  );

  group(
    'getWorkout',
    () {
      test(
        'getWorkout returns null when no rows are returned',
        () async {
          when(db.rawQuery(any, any)).thenAnswer((_) async => []);

          final result = await local.getWorkout('user-1', 'w123');

          expect(result, isNull);
        },
      );
    },
  );

  group(
    'storeWorkoutHistory',
    () {
      // the store already holds the exercise these workouts name; one it does
      // not hold is learned_exercises_test's, against a real database
      setUp(() {
        when(txn.rawQuery(argThat(startsWith('SELECT id FROM exercises')), any)).thenAnswer(
          (_) async => [
            {'id': 'id-push-up'},
          ],
        );
      });

      test(
        'stores full workout history with exercises and sets',
        () async {
          final history = [
            workout(
              exercises: [
                wExercise(
                  sets: [set(), set(weight: 40)],
                ),
              ],
            ),
            workout(
              name: 'Evening Pump',
              exercises: [
                wExercise(
                  sets: [set(reps: 8)],
                ),
              ],
            ),
          ];

          await local.storeWorkoutHistory(history, 'user-1');

          // an upsert, never REPLACE — see workout_detail_test.dart for why
          verify(
            batch.rawInsert(sql.upsertWorkout, argThat(contains('user-1'))),
          ).called(2);

          // both carry their sets, so both replace their children wholesale
          verify(
            batch.delete('workout_exercises', where: 'workout_id = ?', whereArgs: anyNamed('whereArgs')),
          ).called(2);

          // Verify workout_exercises inserted with correct exercise ids
          verify(
            batch.insert(
              'workout_exercises',
              argThat(
                containsPair('exercise_id', 'id-push-up'),
              ),
              conflictAlgorithm: ConflictAlgorithm.replace,
            ),
          ).called(2); // one for each workout

          // Verify at least 3 sets were inserted
          verify(
            batch.insert(
              'sets',
              argThat(
                allOf(
                  isA<Map<String, dynamic>>(),
                  contains('exercise_id'),
                  contains('id'),
                ),
              ),
              conflictAlgorithm: ConflictAlgorithm.replace,
            ),
          ).called(
            greaterThanOrEqualTo(3),
          );

          // Verify final commit
          verify(batch.commit()).called(1);
        },
      );

      test(
        'does not insert anything if history is empty',
        () async {
          await local.storeWorkoutHistory([], 'user-1');

          verifyNever(batch.insert(any, any));
          verify(batch.commit()).called(1);
        },
      );

      test(
        'throws when batch commit fails',
        () async {
          when(batch.commit()).thenThrow(Exception('Commit failed'));

          final workouts = [
            workout(exercises: [wExercise()]),
          ];

          expect(
            () => local.storeWorkoutHistory(workouts, 'user-1'),
            throwsA(isA<Exception>()),
          );
        },
      );
    },
  );

  group(
    'getWorkoutHistory',
    () {
      test(
        'getWorkoutHistory returns parsed workout list from serialized rows',
        skip: 'pending postgres migration: getWorkoutHistory currently returns []',
        () async {
          const userId = 'user-1';
          const exerciseName = 'Push Up';

          final workoutId1 = DateTime(2024).toIso8601String();
          final workoutId2 = DateTime(2025).toIso8601String();

          final sets1 = [
            set(weight: 20.0, reps: 10),
          ];
          final sets2 = [
            set(weight: 25.0, reps: 8),
          ];

          final rows = [
            {
              'id': workoutId1,
              'start': workoutId1,
              'end': workoutId1,
              'name': 'AM Session',
              'exercises': jsonEncode([
                {
                  'exercise': exerciseName,
                  'id': DateTime.now().toIso8601String(),
                  'order': 0,
                  'sets': sets1.map((s) => s.toMap()).toList(),
                },
              ]),
            },
            {
              'id': workoutId2,
              'start': workoutId1,
              'end': workoutId1,
              'name': 'PM Session',
              'exercises': jsonEncode([
                {
                  'exercise': exerciseName,
                  'id': DateTime.now().toIso8601String(),
                  'order': 0,
                  'sets': sets2.map((s) => s.toMap()).toList(),
                },
              ]),
            },
          ];

          when(db.rawQuery(sql.history, [userId])).thenAnswer((_) async => rows);

          final result = await local.getWorkoutHistory(userId);

          expect(result, isNotNull);
          expect(result, hasLength(2));

          final list = result!.toList();

          expect(list[0].id, equals(workoutId1));
          expect(list[0].name, equals('AM Session'));
          expect(list[0].toList(), hasLength(1));
          expect(list[0].toList().first.sets.first.weight, equals(20.0));

          expect(list[1].id, equals(workoutId2));
          expect(list[1].name, equals('PM Session'));
          expect(list[1].toList().first.sets.first.weight, equals(25.0));

          verify(db.rawQuery(sql.history, [userId])).called(1);
        },
      );
    },
  );
}

/// The one thing the mocked suite above cannot check: what `sql.activeWorkout`
/// actually selects. Against a real SQLite, because the bug it guards was in
/// the statement rather than in the code around it.
void _activeWorkoutAgainstRealSqlite() {
  ffi.sqfliteFfiInit();

  late Database db;
  late LocalDatabase local;

  const user = 'user-1';

  Future<void> open(String id, {required bool synced, String start = '2026-09-01T10:00:00.000Z'}) {
    return db.insert('workouts', {
      'id': id,
      'start': start,
      'user_id': user,
      'synced': switch (synced) {
        true => 1,
        false => 0,
      },
    });
  }

  setUp(() async {
    db = await openTestDatabase();
    local = await LocalDatabase.init(other: db);
  });

  tearDown(() => db.close());

  group('getActiveWorkout, against the real statement', () {
    test('restores the session this device left open', () async {
      await open('0198d1-mine', synced: false);

      expect((await local.getActiveWorkout(user))?.id, '0198d1-mine');
    });

    test('an abandoned session pulled from the server is not this device\'s', () async {
      // heart-of-yours#113: the history backfill brings the account's whole
      // past down, and an account can hold sessions that were never finished.
      // The app never posts an unfinished workout, so a synced one with no
      // `end` came from the server — resurrecting it as the open workout put a
      // 14,000-hour session on screen.
      await open('0190dc67-abandoned', synced: true, start: '2024-07-22T21:45:06.000Z');
      await open('019485f4-abandoned', synced: true, start: '2025-01-20T23:03:00.000Z');

      expect(await local.getActiveWorkout(user), isNull);
    });

    test('picks this device\'s own even when the server\'s is newer', () async {
      await open('0198d1-mine', synced: false, start: '2026-09-01T10:00:00.000Z');
      await open('0198d9-theirs', synced: true, start: '2026-09-06T10:00:00.000Z');

      expect((await local.getActiveWorkout(user))?.id, '0198d1-mine');
    });
  });
}

class MockDatabaseException extends Mock implements DatabaseException;
