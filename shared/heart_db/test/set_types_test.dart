import 'package:flutter_test/flutter_test.dart';
import 'package:heart_db/heart_db.dart';
import 'package:heart_models/heart_models.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'real_database.dart';

/// Set types, RPE and the workout note through the mirror (#151).
///
/// The wire model sends all three on every save, nulls included, and the
/// server takes a present key as the new value. Whatever the mirror drops is
/// what the next edit of that workout wipes on the server, so the round trip
/// is the contract. Warm-ups then stay out of records and charts, and sets
/// stored before types existed (a null column) still count.
void main() {
  sqfliteFfiInit();

  late Database db;
  late LocalDatabase local;

  const user = 'user-1';
  const bench = 'catalog-bench';

  setUp(() async {
    db = await openTestDatabase();
    local = await LocalDatabase.init(other: db);
    await db.execute('PRAGMA foreign_keys = ON');
    await db.insert('exercises', {
      'id': bench,
      'name': 'Bench Press (Barbell)',
      'category': 'Barbell',
      'target': 'Chest',
    });
  });

  tearDown(() => db.close());

  final benchPress = Exercise.fromJson({
    'id': bench,
    'name': 'Bench Press (Barbell)',
    'category': 'Barbell',
    'target': 'Chest',
  });

  Map<String, dynamic> set(String id, {required double weight, int reps = 5, String? type, double? rpe}) {
    return {
      'id': id,
      'completed': true,
      'started_at': '2026-09-26T08:00:00.000Z',
      'reps': reps,
      'weight': weight,
      'set_type': ?type,
      'rpe': rpe,
    };
  }

  Workout server(
    String id, {
    String start = '2026-09-26T08:00:00.000Z',
    required List<Map<String, dynamic>> sets,
    String? templateId,
  }) {
    return Workout.fromJson({
      'id': id,
      'name': 'Push',
      'templateId': ?templateId,
      'start': start,
      'end': start.replaceFirst('08:', '09:'),
      'note': 'Felt strong',
      'exercises': [
        {
          'order': 0,
          'id': '$id-ex',
          'exercise': {'id': bench, 'category': 'Barbell', 'name': 'Bench Press (Barbell)', 'target': 'Chest'},
          'start': start,
          'sets': sets,
        },
      ],
    });
  }

  Future<Workout> readBack(String id) async {
    final history = await local.getWorkoutHistory(user);
    return history!.singleWhere((each) => each.id == id);
  }

  test('a synced workout reads back with its set types, RPEs and note', () async {
    await local.storeWorkoutHistory([
      server(
        'w1',
        sets: [
          set('s1', weight: 60, type: 'warmup'),
          set('s2', weight: 100, rpe: 8.5),
        ],
      ),
    ], user);

    final stored = await readBack('w1');
    final [warmup, working] = stored.single.toList();

    expect(stored.note, 'Felt strong');
    expect((warmup.setType, warmup.rpe), (SetType.warmup, null));
    expect((working.setType, working.rpe), (SetType.normal, 8.5));
  });

  test('a plain set is stored as no type, as the server stores it', () async {
    await local.storeWorkoutHistory([
      server(
        'w1',
        sets: [
          set('s1', weight: 100, type: 'normal'),
          set('s2', weight: 60, type: 'warmup'),
        ],
      ),
    ], user);

    final rows = await db.query('sets', columns: ['id', 'set_type'], orderBy: 'id');
    expect(rows, [
      {'id': 's1', 'set_type': null},
      {'id': 's2', 'set_type': 'warmup'},
    ]);
  });

  test('an edit keeps what it does not touch, and the type it does', () async {
    await local.storeWorkoutHistory([
      server('w1', sets: [set('s1', weight: 60, type: 'warmup', rpe: 6)]),
    ], user);

    final stored = await readBack('w1');
    final only = stored.single.single..setMeasurements(weight: 65);
    await local.storeMeasurements(only);

    var again = (await readBack('w1')).single.single;
    expect((again.weight, again.setType, again.rpe), (65, SetType.warmup, 6));

    only.setType = .drop;
    await local.storeMeasurements(only);

    again = (await readBack('w1')).single.single;
    expect(again.setType, SetType.drop);
  });

  test('a template-started exercise keeps its warm-ups', () async {
    final workout = Workout(name: 'Push');
    await local.startWorkout(workout, user);

    final exercise = WorkoutExercise(starter: ExerciseSet(benchPress, setType: .warmup));
    await local.startExercise(workout.id, exercise);

    final active = await local.getActiveWorkout(user);
    expect(active!.single.single.setType, SetType.warmup);
  });

  test('last time carries each set\'s type, so Previous can match warm-ups to warm-ups (#236)', () async {
    await local.storeWorkoutHistory([
      server(
        'w1',
        sets: [
          set('s1', weight: 60, type: 'warmup'),
          set('s2', weight: 100),
          set('s3', weight: 80, type: 'drop'),
        ],
      ),
    ], user);

    final previous = await local.getPreviousSets(user);

    expect(
      previous[bench]?.map((each) => (each['set_id'], each['set_type'])),
      unorderedEquals([
        ('s1', 'warmup'),
        ('s2', null),
        ('s3', 'drop'),
      ]),
    );
  });

  test('last time is the newest session, and says when it was (#135)', () async {
    await local.storeWorkoutHistory([
      server('w1', start: '2026-09-20T08:00:00.000Z', sets: [set('old', weight: 90)]),
      server('w2', start: '2026-09-26T08:00:00.000Z', sets: [set('new', weight: 100)]),
      server('w0', start: '2026-09-10T08:00:00.000Z', sets: [set('older', weight: 80)]),
    ], user);

    final previous = await local.getPreviousSets(user);

    expect(previous[bench]?.map((each) => each['set_id']), ['new']);
    expect(previous[bench]?.single['workout_start'], '2026-09-26T08:00:00.000Z');
  });

  test(
    'sessions count finished workouts with a working set, not sets, warm-ups or the one in progress (#711)',
    () async {
      await local.storeWorkoutHistory([
        server('w1', start: '2026-09-20T08:00:00.000Z', sets: [set('a', weight: 90), set('b', weight: 90)]),
        server('w2', start: '2026-09-26T08:00:00.000Z', sets: [set('c', weight: 100), set('d', weight: 100)]),
        // warm-ups alone are no session of the exercise
        server(
          'w0',
          start: '2026-09-10T08:00:00.000Z',
          sets: [set('e', weight: 40, type: 'warmup')],
        ),
      ], user);
      final running = server('now', start: '2026-09-28T08:00:00.000Z', sets: [set('f', weight: 100)]);
      running.end = null;
      await local.startWorkout(running, user);
      await local.storeWorkoutHistory([running], user);

      expect(await local.getSessionCounts(user), {bench: 2});
      expect(await local.getSessionCounts('someone-else'), isEmpty);
    },
  );

  test('last time is never the workout in progress, which a restart mid-workout read back', () async {
    await local.storeWorkoutHistory([
      server('done', start: '2026-09-20T08:00:00.000Z', sets: [set('last', weight: 90)]),
    ], user);
    final running = server('now', start: '2026-09-26T08:00:00.000Z', sets: [set('today', weight: 100)]);
    running.end = null;
    await local.startWorkout(running, user);
    await local.storeWorkoutHistory([running], user);

    final previous = await local.getPreviousSets(user);

    expect(previous[bench]?.map((each) => each['set_id']), ['last']);
  });

  test('as of a past workout, last time is the session before it, not itself', () async {
    await local.storeWorkoutHistory([
      server('older', start: '2026-09-20T08:00:00.000Z', sets: [set('before', weight: 90)]),
      // a start stored without the milliseconds' padding and with an offset:
      // compared as a time, not as a string
      server('edited', start: '2026-09-26T08:00:00Z', sets: [set('itself', weight: 100)]),
    ], user);

    expect((await local.getPreviousSets(user))[bench]?.map((each) => each['set_id']), ['itself']);
    final before = await local.getPreviousSetsBefore(user, DateTime.utc(2026, 9, 26, 8));
    expect(before[bench]?.map((each) => each['set_id']), ['before']);
    // nothing earlier than the first session
    expect(await local.getPreviousSetsBefore(user, DateTime.utc(2026, 9, 20, 8)), isEmpty);
  });

  test('last time is the newest session as last edited, and the one before once it is deleted (#950)', () async {
    await local.storeWorkoutHistory([
      server('before', start: '2026-09-20T08:00:00.000Z', sets: [set('older', weight: 15, reps: 12)]),
      server('newest', start: '2026-09-26T08:00:00.000Z', sets: [set('logged', weight: 20, reps: 8)]),
    ], user);

    // History's editor writes the edit through the owed write (#916)
    final edited = server('newest', start: '2026-09-26T08:00:00.000Z', sets: [set('logged', weight: 20, reps: 10)]);
    await local.storeWorkoutEdit(edited, user);
    expect(
      (await local.getPreviousSets(user))[bench]?.map((each) => (each['weight'], each['reps'])),
      [(20, 10)],
    );

    await local.deleteWorkout('newest');
    expect(
      (await local.getPreviousSets(user))[bench]?.map((each) => (each['set_id'], each['weight'], each['reps'])),
      [('older', 15, 12)],
    );
  });

  /// A workout of bench sets whose ids, its own and its entries', were minted
  /// at [made], whatever its [start]: as a workout moved in History, or
  /// logged after the fact, keeps the ids it was made with.
  Workout made(DateTime made, {required DateTime start, required List<double> weights}) {
    final id = uuidV7(at: made);
    return Workout.fromJson({
      'id': id,
      'name': 'Push',
      'start': start.toIso8601String(),
      'end': start.add(const Duration(hours: 1)).toIso8601String(),
      'exercises': [
        {
          'order': 0,
          'id': uuidV7(at: made),
          'exercise': {'id': bench, 'category': 'Barbell', 'name': 'Bench Press (Barbell)', 'target': 'Chest'},
          'start': start.toIso8601String(),
          'sets': [for (final weight in weights) set(uuidV7(at: made), weight: weight)],
        },
      ],
    });
  }

  // a session's History card is dated by its workout's start (#966): the
  // ids' moment is when it was made, not when it was done
  test("an exercise's history is dated and ordered by each workout's start, not its ids (#966)", () async {
    // made first and moved a month on, then one made later and done between
    final moved = made(DateTime.utc(2026, 10, 1), start: DateTime.utc(2026, 11, 26, 8), weights: [100]);
    final between = made(DateTime.utc(2026, 10, 20), start: DateTime.utc(2026, 11, 10, 8), weights: [90]);
    // stored oldest first, the opposite of the order expected back
    await local.storeWorkoutHistory([between, moved], user);

    final acts = await local.getExerciseHistory(user, benchPress);

    expect(acts.map((act) => (act.workoutId, act.start)), [
      (moved.id, DateTime.utc(2026, 11, 26, 8)),
      (between.id, DateTime.utc(2026, 11, 10, 8)),
    ]);
  });

  // a program's seeding asks for the last ten sessions (#966): an old heavy
  // single outside them is not where this lifter is now
  test('a page of history is the latest sessions by start, however many there are', () async {
    final old = made(DateTime.utc(2026, 1, 1), start: DateTime.utc(2026, 1, 1, 8), weights: [200]);
    final recent = [
      for (final day in List.generate(12, (index) => index + 1))
        made(DateTime.utc(2026, 11, day), start: DateTime.utc(2026, 11, day, 8), weights: [100, 100]),
    ];
    await local.storeWorkoutHistory([...recent.reversed, old], user);

    final page = await local.getExerciseHistory(user, benchPress, pageSize: 10);

    expect(page.map((act) => act.workoutId), [for (final each in recent.reversed.take(10)) each.id]);
    expect(page.expand((act) => act).map((each) => each.weight), everyElement(100));
    expect(page.first, hasLength(2), reason: 'a page counts sessions, not sets');
    expect(await local.getExerciseHistory(user, benchPress), hasLength(13), reason: 'no page size, no page');
  });

  test("last time in a template is that template's last run, wherever bench was since (#172)", () async {
    await local.storeWorkoutHistory([
      server('heavy-1', start: '2026-09-10T08:00:00.000Z', sets: [set('heavy-old', weight: 100)], templateId: 'heavy'),
      server('heavy-2', start: '2026-09-20T08:00:00.000Z', sets: [set('heavy-last', weight: 105)], templateId: 'heavy'),
      server('light', start: '2026-09-24T08:00:00.000Z', sets: [set('light', weight: 70)], templateId: 'light'),
      server('free', start: '2026-09-26T08:00:00.000Z', sets: [set('free', weight: 80)]),
    ], user);

    final heavy = await local.getPreviousSetsInTemplate(user, 'heavy');
    expect(heavy[bench]?.map((each) => each['set_id']), ['heavy-last']);
    expect((await local.getPreviousSetsInTemplate(user, 'light'))[bench]?.map((each) => each['set_id']), ['light']);
    // anywhere, the newest session still wins
    expect((await local.getPreviousSets(user))[bench]?.map((each) => each['set_id']), ['free']);
    // as of a past run of the template: the run before it
    final before = await local.getPreviousSetsInTemplate(user, 'heavy', before: DateTime.utc(2026, 9, 20, 8));
    expect(before[bench]?.map((each) => each['set_id']), ['heavy-old']);
    expect(await local.getPreviousSetsInTemplate(user, 'never'), isEmpty);
  });

  test("a year's records count the workouts started since, and no earlier (#550)", () async {
    await local.storeWorkoutHistory([
      server('last-year', start: '2025-12-31T23:59:59.000Z', sets: [set('s1', weight: 140)]),
      server('new-year', start: '2026-01-01T00:00:00.000Z', sets: [set('s2', weight: 100)]),
      server('spring', start: '2026-04-02T08:00:00.000Z', sets: [set('s3', weight: 120)]),
    ], user);

    final allTime = (await local.getRecord(user, benchPress))!;
    expect((allTime['heaviest'] as Map)['workoutId'], 'last-year');

    final year = (await local.getRecordSince(user, benchPress, DateTime.utc(2026)))!;
    expect((year['heaviest'] as Map)['workoutId'], 'spring');
    expect(year['sessions'], 2);
    // a moment given in another zone is the same moment
    final shifted = await local.getRecordSince(user, benchPress, DateTime.utc(2026).toLocal());
    expect((shifted!['heaviest'] as Map)['workoutId'], 'spring');

    expect(await local.getRecordSince(user, benchPress, DateTime.utc(2027)), isNull);
  });

  group('warm-ups are no record', () {
    final exercise = benchPress;

    setUp(() async {
      await local.storeWorkoutHistory([
        // a heavy single tagged as a warm-up: the heaviest set on file, and not a record
        server(
          'w1',
          sets: [
            set('s1', weight: 140, reps: 1, type: 'warmup'),
            set('s2', weight: 100),
          ],
        ),
      ], user);
    });

    test('in the records fold', () async {
      final records = (await local.getRecord(user, exercise))!;
      expect((records['heaviest'] as Map)['weight'], 100);
    });

    test('in every record kind, not only the heaviest', () async {
      // a warm-up that would win each kind: more weight, more volume, a better
      // estimate, and a rep max at 8 nobody else holds
      await local.storeWorkoutHistory([
        server(
          'w2',
          start: '2026-09-27T08:00:00.000Z',
          sets: [set('s3', weight: 120, reps: 8, type: 'warmup')],
        ),
      ], user);

      final records = (await local.getRecord(user, exercise))!;
      for (final kind in ['heaviest', 'oneRepMax', 'bestVolume']) {
        expect((records[kind] as Map)['workoutId'], 'w1', reason: '$kind went to the warm-up');
      }
      expect(
        (records['repMaxes'] as List).cast<Map>().map((each) => each['workoutId']),
        everyElement('w1'),
        reason: 'no rep max at 8 from a warm-up',
      );
    });

    test('so a session of warm-ups alone sets none, and is no session of the exercise', () async {
      await local.storeWorkoutHistory([
        server(
          'w2',
          start: '2026-09-27T08:00:00.000Z',
          sets: [set('s3', weight: 200, reps: 10, type: 'warmup')],
        ),
      ], user);

      final records = (await local.getRecord(user, exercise))!;
      expect(records.values.whereType<Map>().map((each) => each['workoutId']), everyElement('w1'));
      expect(records['sessions'], 1);
    });

    test('in the charts', () async {
      final top = await local.getWeightHistory(user, exercise);
      expect(top.single.$1, 100);

      final volume = await local.getExerciseMetics(user, .totalVolume, bench);
      expect(volume!.single.$1, 500);
    });

    test('while a set stored before types existed still counts', () async {
      await db.update('sets', {'set_type': null});

      final records = (await local.getRecord(user, exercise))!;
      expect((records['heaviest'] as Map)['weight'], 140);
    });
  });

  // #614: a working set and the drops after it are one effort
  group('a drop set is one set', () {
    final from = DateTime.utc(2026, 9, 1);
    final to = DateTime.utc(2026, 10, 1);

    setUp(() async {
      await local.storeWorkoutHistory([
        server(
          'w1',
          sets: [
            // ids out of order on purpose: the order is the list's, not the ids'
            set('z-warmup', weight: 60, type: 'warmup'),
            // one effort: 100 × 8, then two drops; the second drop does the
            // most reps and the most volume of any set
            set('a-top', weight: 100, reps: 8),
            set('y-drop', weight: 80, reps: 6, type: 'drop'),
            set('b-drop', weight: 70, reps: 20, type: 'drop'),
            // and a plain set after it, the second effort
            set('x-plain', weight: 100, reps: 6),
          ],
        ),
      ], user);
    });

    test('in the muscle map and the lenses', () async {
      final muscles = await local.getMuscleSets(from, to, userId: user);
      expect(muscles.single.sets, 2);

      final lens = await local.getLensSets(from, to, userId: user);
      expect(lens.single.sets, 2);
    });

    test('in the dashboard totals, while every drop is volume', () async {
      final [totals] = await local.getTrainingTotals(from, to, userId: user);
      expect(totals.sets, 2);
      expect(totals.volume, 100 * 8 + 80 * 6 + 70 * 20 + 100 * 6);
    });

    test('in a recap\'s sets, which still carry every drop for the volume', () async {
      final sets = await local.getRecapSets(from, to, userId: user);
      // the read asks for no order within a workout
      expect(
        sets.map((each) => (each.drop, each.continuesEffort)),
        unorderedEquals([(false, false), (true, true), (true, true), (false, false)]),
      );
    });

    test('and no drop holds a record', () async {
      final records = (await local.getRecord(user, benchPress))!;
      // 70 × 20 is the most volume in one set, and a drop's
      expect((records['bestVolume'] as Map)['value'], 800);
      expect((records['heaviest'] as Map)['weight'], 100);
      // while a lifetime adds up every drop
      expect(records['totalVolume'], 100 * 8 + 80 * 6 + 70 * 20 + 100 * 6);
      expect(records['sessions'], 1);
    });

    test('nor a best of the year (#550)', () async {
      final year = (await local.getRecordSince(user, benchPress, DateTime.utc(2026)))!;
      expect((year['bestVolume'] as Map)['value'], 800);
      expect((year['heaviest'] as Map)['weight'], 100);
      expect(year['totalVolume'], 100 * 8 + 80 * 6 + 70 * 20 + 100 * 6);
    });

    test('and no drop is a best on the charts, while every drop is volume', () async {
      final top = await local.getWeightHistory(user, benchPress);
      expect(top.single.$1, 100);
      final reps = await local.getExerciseMetics(user, .maxConsecutiveReps, bench);
      expect(reps!.single.$1, 8);
      final volume = await local.getExerciseMetics(user, .totalVolume, bench);
      expect(volume!.single.$1, 100 * 8 + 80 * 6 + 70 * 20 + 100 * 6);
    });

    test('a set never ticked is passed over, as once finishing removes it', () async {
      await local.storeWorkoutHistory([
        server(
          'w2',
          start: '2026-09-27T08:00:00.000Z',
          sets: [
            set('p-top', weight: 100, reps: 8),
            {...set('q-drop', weight: 80, reps: 6, type: 'drop'), 'completed': false},
            set('r-drop', weight: 60, reps: 6, type: 'drop'),
          ],
        ),
      ], user);

      final lens = await local.getLensSets(from, to, userId: user);
      expect(lens.map((each) => each.sets), unorderedEquals([2, 1]));
    });

    test('a discarded set is passed over: its drops still count, and discarding a drop adds no set', () async {
      Anomaly discardedSet(String id) {
        return Anomaly.fromJson({
          'id': 'anomaly-$id',
          'workoutId': 'w1',
          'workoutStart': '2026-09-20T08:00:00.000Z',
          'setId': id,
          'exerciseId': benchPress.id,
          'exerciseName': 'Bench Press',
          'reason': 'outlier_weight',
          'observed': {'weight': 100, 'reps': 8},
          'typical': 100,
          'status': 'invalid',
          'detectedAt': '2026-09-21T03:00:00.000Z',
        });
      }

      local.leavesOutDiscarded = true;
      addTearDown(() => local.leavesOutDiscarded = false);

      // the first drop gone: the second still continues the top set
      await local.storeAnomaly(discardedSet('y-drop'), user);
      expect((await local.getLensSets(from, to, userId: user)).single.sets, 2);

      // the top set gone too: the drop left is the effort, and still a set
      await local.storeAnomaly(discardedSet('a-top'), user);
      expect((await local.getLensSets(from, to, userId: user)).single.sets, 2);
      final [totals] = await local.getTrainingTotals(from, to, userId: user);
      expect(totals.sets, 2);
    });

    test('a drop after a set never ticked starts an effort of its own, as it does once finished', () async {
      await local.storeWorkoutHistory([
        server(
          'w2',
          start: '2026-09-27T08:00:00.000Z',
          sets: [
            {...set('m-planned', weight: 100, reps: 8), 'completed': false},
            set('n-drop', weight: 80, reps: 6, type: 'drop'),
          ],
        ),
      ], user);

      final lens = await local.getLensSets(from, to, userId: user);
      expect(lens.map((each) => each.sets), unorderedEquals([2, 1]));
    });

    test('a drop with nothing but a warm-up before it starts an effort of its own', () async {
      await local.storeWorkoutHistory([
        server(
          'w2',
          start: '2026-09-27T08:00:00.000Z',
          sets: [
            set('f-warmup', weight: 60, type: 'warmup'),
            set('g-drop', weight: 80, reps: 6, type: 'drop'),
            set('h-drop', weight: 60, reps: 6, type: 'drop'),
          ],
        ),
      ], user);

      final lens = await local.getLensSets(from, to, userId: user);
      expect(lens.map((each) => each.sets), unorderedEquals([2, 1]));
    });
  });

  // #244: the before-and-after count an import's RPE offer turns on
  group('rated sets are counted', () {
    test("only those with an RPE, in the user's finished workouts", () async {
      expect(await local.getRatedSetCount(user), 0);

      await local.storeWorkoutHistory([
        server(
          'w1',
          sets: [
            set('s1', weight: 60, type: 'warmup'),
            set('s2', weight: 100, rpe: 8.5),
            set('s3', weight: 100, rpe: 9),
          ],
        ),
      ], user);
      await local.storeWorkoutHistory([
        server('w2', sets: [set('s4', weight: 100, rpe: 7)]),
      ], 'someone-else');

      expect(await local.getRatedSetCount(user), 2);
    });

    test("and an unfinished workout's ratings are not", () async {
      await local.storeWorkoutHistory([
        server('w1', sets: [set('s1', weight: 100, rpe: 8)]),
      ], user);
      await db.update('workouts', {'end': null});

      expect(await local.getRatedSetCount(user), 0);
    });
  });
}
