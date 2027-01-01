import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';
import 'test_utils.dart';

class _FakePreviousService implements PreviousExerciseService {
  final requested = <String>[];
  Map<ExerciseId, List<Map<String, dynamic>>> response;
  Object? error;

  new({this.response = const {}});

  @override
  Future<Map<ExerciseId, List<Map<String, dynamic>>>> getPreviousSets(String userId) async {
    requested.add(userId);
    if (error case Object e) throw e;
    return response;
  }
}

void main() {
  group('PreviousExercises init', () {
    test('without a userId does not touch the service and does not notify', () async {
      final service = _FakePreviousService();
      final sut = PreviousExercises(service: service);
      final probe = ListenerProbe()..attach(sut);

      await sut.init();

      expect(service.requested, isEmpty);
      expect(probe.notifications, 0);
    });

    test('with a userId loads previous sets for that user and notifies once', () async {
      final service = _FakePreviousService(
        response: {
          'squat': [
            {'weight': 100, 'reps': 5},
            {'weight': 105, 'reps': 3},
          ],
        },
      );
      final sut = PreviousExercises(service: service)..userId = 'user-1';
      final probe = ListenerProbe()..attach(sut);

      await sut.init();

      expect(service.requested, ['user-1']);
      expect(probe.notifications, 1);
      expect(sut.at('squat', 0), {'weight': 100, 'reps': 5});
      expect(sut.last('squat'), {'weight': 105, 'reps': 3});
    });

    test('replaces previously loaded data instead of merging', () async {
      final service = _FakePreviousService(
        response: {
          'squat': [
            {'weight': 100},
          ],
        },
      );
      final sut = PreviousExercises(service: service)..userId = 'user-1';
      await sut.init();

      service.response = {
        'bench': [
          {'weight': 60},
        ],
      };
      await sut.init();

      expect(sut.last('squat'), isNull, reason: 'stale exercises are dropped on reload');
      expect(sut.last('bench'), {'weight': 60});
    });

    test('propagates service errors and keeps listeners quiet', () async {
      final service = _FakePreviousService()..error = StateError('offline');
      final sut = PreviousExercises(service: service)..userId = 'user-1';
      final probe = ListenerProbe()..attach(sut);

      await expectLater(sut.init(), throwsStateError);
      expect(probe.notifications, 0);
    });
  });

  group('PreviousExercises lookups', () {
    late PreviousExercises sut;

    setUp(() async {
      sut = PreviousExercises(
        service: _FakePreviousService(
          response: {
            'squat': [
              {'weight': 100, 'reps': 5},
              {'weight': 105, 'reps': 3},
            ],
            'plank': [],
          },
        ),
      )..userId = 'user-1';
      await sut.init();
    });

    test('at returns the set at the index', () {
      expect(sut.at('squat', 1), {'weight': 105, 'reps': 3});
    });

    test('at returns null for an unknown exercise', () {
      expect(sut.at('deadlift', 0), isNull);
    });

    test('at returns null when the index is out of range', () {
      expect(sut.at('squat', 2), isNull);
    });

    test('at returns null for a negative index', () {
      expect(sut.at('squat', -1), isNull);
    });

    group('matching', () {
      final squat = Exercise.fromJson({'id': 'squat', 'name': 'Squat', 'category': 'Barbell', 'target': 'Legs'});

      WorkoutExercise sets(List<SetType> types) {
        final exercise = WorkoutExercise(starter: ExerciseSet(squat, setType: types.first));
        for (final type in types.skip(1)) {
          exercise.add(ExerciseSet(squat, setType: type));
        }
        return exercise;
      }

      setUp(() async {
        sut = PreviousExercises(
          service: _FakePreviousService(
            response: {
              'squat': [
                {'weight': 40, 'reps': 10, 'set_type': 'warmup'},
                {'weight': 100, 'reps': 5},
                {'weight': 105, 'reps': 3, 'set_type': 'failure'},
              ],
            },
          ),
        )..userId = 'user-1';
        await sut.init();
      });

      test('lines warm-ups up with warm-ups and working sets with working sets', () {
        final today = sets([.warmup, .warmup, .normal, .drop]);

        expect(sut.matching(today, 0), {'weight': 40, 'reps': 10, 'set_type': 'warmup'});
        expect(sut.matching(today, 1), isNull);
        expect(sut.matching(today, 2), {'weight': 100, 'reps': 5});
        // a drop is matched with drops only (#614), and last time had none
        expect(sut.matching(today, 3), isNull);
      });

      test('a drop added mid-list moves no other row along (#614)', () async {
        sut = PreviousExercises(
          service: _FakePreviousService(
            response: {
              'squat': [
                {'weight': 100, 'reps': 8},
                {'weight': 90, 'reps': 8},
                {'weight': 80, 'reps': 8},
              ],
            },
          ),
        )..userId = 'user-1';
        await sut.init();
        final today = sets([.normal, .drop, .normal, .normal]);

        expect(sut.matching(today, 0)?['weight'], 100);
        expect(sut.matching(today, 1), isNull);
        expect(sut.matching(today, 2)?['weight'], 90);
        expect(sut.matching(today, 3)?['weight'], 80);
      });

      group('a side against its own side (#549)', () {
        final curl = Exercise.fromJson({'id': 'curl', 'name': 'Curl', 'category': 'Dumbbell', 'target': 'Arms'})
            .copyWith(oneSided: true);

        WorkoutExercise sided(List<SetSides> sides) {
          final exercise = WorkoutExercise(starter: ExerciseSet(curl)..sides = sides.first);
          for (final side in sides.skip(1)) {
            exercise.add(ExerciseSet(curl)..sides = side);
          }
          return exercise;
        }

        Future<PreviousExercises> last(List<Map<String, dynamic>> rows) async {
          final previous = PreviousExercises(service: _FakePreviousService(response: {'curl': rows}))
            ..userId = 'user-1';
          await previous.init();
          return previous;
        }

        test('each side reads its own last time, whichever order they were logged in', () async {
          final previous = await last([
            {'weight': 12, 'reps': 10, 'sides': 'left'},
            {'weight': 12, 'reps': 8, 'sides': 'right'},
            {'weight': 12, 'reps': 9, 'sides': 'left'},
          ]);
          final today = sided([.right, .left, .left]);

          expect(previous.matching(today, 0)?['reps'], 8);
          expect(previous.matching(today, 1)?['reps'], 10);
          expect(previous.matching(today, 2)?['reps'], 9);
        });

        test('a side last time never had is matched as a working set', () async {
          final previous = await last([
            {'weight': 12, 'reps': 10, 'sides': 'both'},
            {'weight': 12, 'reps': 9, 'sides': 'both'},
          ]);
          final today = sided([.left, .right]);

          expect(previous.matching(today, 0)?['reps'], 10);
          expect(previous.matching(today, 1)?['reps'], 9);
        });

        test("a side last time never had takes no row another side of today's already shows", () async {
          // last time was left only: today's right sets have nothing of their own
          final previous = await last([
            {'weight': 12, 'reps': 10, 'sides': 'left'},
            {'weight': 12, 'reps': 9, 'sides': 'left'},
          ]);
          final today = sided([.left, .right, .left, .right]);

          expect(previous.matching(today, 0)?['reps'], 10);
          expect(previous.matching(today, 1), isNull);
          expect(previous.matching(today, 2)?['reps'], 9);
          expect(previous.matching(today, 3), isNull);
        });

        test("a side last time never had reads nothing of the other side's", () async {
          final previous = await last([
            {'weight': 12, 'reps': 10, 'sides': 'left'},
            {'weight': 12, 'reps': 9, 'sides': 'left'},
          ]);
          final today = sided([.right, .right]);

          expect(previous.matching(today, 0), isNull);
          expect(previous.matching(today, 1), isNull);
        });

        test("a set on both sides never reads one side's row, and a later mark moves no earlier row", () async {
          final previous = await last([
            {'weight': 12, 'reps': 10, 'sides': 'left'},
            {'weight': 12, 'reps': 8, 'sides': 'right'},
          ]);
          final today = sided([.both, .both]);
          expect(previous.matching(today, 0), isNull);

          today.elementAt(1).sides = .left;
          expect(previous.matching(today, 0), isNull);
          expect(previous.matching(today, 1)?['reps'], 10);
        });

        test('on an exercise done on both sides at once a stored side is no kind', () async {
          final previous = await last([
            {'weight': 12, 'reps': 10, 'sides': 'right'},
            {'weight': 12, 'reps': 9},
          ]);
          final both = Exercise.fromJson({'id': 'curl', 'name': 'Curl', 'category': 'Dumbbell', 'target': 'Arms'});
          final today = WorkoutExercise(starter: ExerciseSet(both)..sides = .left)..add(ExerciseSet(both));

          expect(previous.matching(today, 0)?['reps'], 10);
          expect(previous.matching(today, 1)?['reps'], 9);
        });
      });

      test('a session without warm-ups still lines its sets up with last working ones', () {
        final today = sets([.normal, .normal]);

        expect(sut.matching(today, 0)?['weight'], 100);
        expect(sut.matching(today, 1)?['weight'], 105);
      });
    });

    test('last returns the final set', () {
      expect(sut.last('squat'), {'weight': 105, 'reps': 3});
    });

    test('last returns null for an unknown exercise and for an empty history', () {
      expect(sut.last('deadlift'), isNull);
      expect(sut.last('plank'), isNull);
    });
  });

  group('PreviousExercises onSignOut', () {
    test('clears loaded sets and says so', () async {
      final sut = PreviousExercises(
        service: _FakePreviousService(
          response: {
            'squat': [
              {'weight': 100},
            ],
          },
        ),
      )..userId = 'user-1';
      await sut.init();
      final probe = ListenerProbe()..attach(sut);

      sut.onSignOut();

      expect(sut.at('squat', 0), isNull);
      expect(sut.last('squat'), isNull);
      expect(probe.notifications, 1);
    });
  });

  group('PreviousExercises with Provider', () {
    testWidgets('of(context) returns the provided instance', (tester) async {
      final provided = PreviousExercises(service: _FakePreviousService());
      late PreviousExercises fromOf;

      await tester.pumpWidget(
        ChangeNotifierProvider<PreviousExercises>.value(
          value: provided,
          child: Builder(
            builder: (context) {
              fromOf = PreviousExercises.of(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      expect(identical(fromOf, provided), isTrue);
    });

    testWidgets('watch(context) rebuilds when init notifies', (tester) async {
      final provided = PreviousExercises(
        service: _FakePreviousService(
          response: {
            'squat': [
              {'weight': 100},
            ],
          },
        ),
      )..userId = 'user-1';
      var builds = 0;

      await tester.pumpWidget(
        ChangeNotifierProvider<PreviousExercises>.value(
          value: provided,
          child: Builder(
            builder: (context) {
              PreviousExercises.watch(context);
              builds++;
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(builds, 1);

      await provided.init();
      await tester.pump();
      expect(builds, 2);
    });
  });

  test('lastDone is the start of the newest session that has the exercise, and null for none (#135)', () async {
    final sut = PreviousExercises(
      service: _FakePreviousService(
        response: {
          'squat': [
            {'weight': 100, 'reps': 5, 'workout_start': '2026-10-03T08:00:00.000Z'},
          ],
          // a row from before the column carried its start
          'plank': [
            {'duration': 60},
          ],
        },
      ),
    )..userId = 'user-1';
    await sut.init();

    expect(sut.lastDone('squat'), DateTime.utc(2026, 10, 3, 8));
    expect(sut.lastDone('plank'), isNull);
    expect(sut.lastDone('deadlift'), isNull);
  });

  group('before a moment (a past workout\'s editor)', () {
    test('reads last time as of the workout\'s start, under the same user, leaving the app\'s own alone', () async {
      final service = _FakePreviousService(
        response: {
          'squat': [
            {'set_id': 'itself'},
          ],
        },
      );
      final asked = <(String, DateTime)>[];
      final app = PreviousExercises(
        service: service,
        readBefore: (userId, before) async {
          asked.add((userId, before));
          return {
            'squat': [
              {'set_id': 'before'},
            ],
          };
        },
      )..userId = 'user-1';
      await app.init();

      final start = DateTime.utc(2026, 10, 3, 8);
      final scoped = app.before(start);
      await scoped.init();

      expect(asked, [('user-1', start)]);
      expect(scoped.last('squat'), {'set_id': 'before'});
      expect(app.last('squat'), {'set_id': 'itself'});
      expect(service.requested, ['user-1'], reason: 'the scoped copy never reads the undated table');
    });

    test('without a dated reader it knows no last time rather than the workout itself', () async {
      final service = _FakePreviousService(
        response: {
          'squat': [
            {'set_id': 'itself'},
          ],
        },
      );
      final scoped = (PreviousExercises(service: service)..userId = 'user-1').before(DateTime.utc(2026));
      await scoped.init();

      expect(scoped.last('squat'), isNull);
      expect(service.requested, isEmpty);
    });

    test('a copy disposed before its read lands does not notify', () async {
      final scoped = PreviousExercises(
        service: _FakePreviousService(),
        readBefore: (_, _) async => {},
      )..userId = 'user-1';
      final copy = scoped.before(DateTime.utc(2026));
      final reading = copy.init();
      copy.dispose();

      await expectLater(reading, completes);
    });
  });

  group('PreviousExercises in a template (#172)', () {
    final anywhere = {
      'bench': [
        {'set_id': 'free', 'weight': 80},
      ],
      'row': [
        {'set_id': 'row', 'weight': 60},
      ],
    };
    final heavy = {
      'bench': [
        {'set_id': 'heavy', 'weight': 105},
      ],
    };

    test("reads the template's last run first, and last time anywhere for what it never had", () async {
      final reads = <(String, String, DateTime?)>[];
      final sut = PreviousExercises(
        service: _FakePreviousService(response: anywhere),
        readInTemplate: (user, template, {before}) async {
          reads.add((user, template, before));
          return heavy;
        },
      )..userId = 'user-1';

      final scoped = sut.inTemplate('heavy');
      await scoped.init();

      expect(reads, [('user-1', 'heavy', null)]);
      expect(scoped.at('bench', 0)?['set_id'], 'heavy');
      expect(scoped.last('row')?['set_id'], 'row');
      // the app's own copy is untouched
      expect(sut.at('bench', 0), isNull);
    });

    test('as of a past workout, both reads stop at it', () async {
      final start = DateTime.utc(2026, 9, 26, 8);
      DateTime? templateBefore;
      DateTime? anywhereBefore;
      final sut = PreviousExercises(
        service: _FakePreviousService(),
        readBefore: (user, before) async {
          anywhereBefore = before;
          return anywhere;
        },
        readInTemplate: (user, template, {before}) async {
          templateBefore = before;
          return heavy;
        },
      )..userId = 'user-1';

      final scoped = sut.before(start).inTemplate('heavy');
      await scoped.init();

      expect((anywhereBefore, templateBefore), (start, start));
      expect(scoped.at('bench', 0)?['set_id'], 'heavy');
    });
  });

  // Found on a device: log bench at 20 × 8, edit it to 20 × 10, delete the
  // workout, and a new one's Previous and the picker's Recent still said 20 × 8.
  // Only a finish or a log read the mirror again; History's edit and delete
  // never did
  group('PreviousExercises follows what History writes (#950)', () {
    final bench = Exercise.fromJson({'id': 'bench', 'name': 'Bench', 'category': 'Barbell', 'target': 'Chest'});
    final local = MockWorkoutService();
    final remote = MockRemoteWorkoutService();
    late _FakePreviousService mirror;
    late Workouts workouts;
    late PreviousExercises sut;

    Workout logged({required int reps}) {
      final workout = Workout(name: 'Push')
        ..start = DateTime.utc(2026, 12, 8, 18)
        ..end = DateTime.utc(2026, 12, 8, 19);
      workout.add(bench).first
        ..setMeasurements(weight: 20, reps: reps)
        ..isCompleted = true;
      return workout;
    }

    setUp(() async {
      reset(local);
      reset(remote);
      mirror = _FakePreviousService(
        response: {
          'bench': [
            {'weight': 20.0, 'reps': 8},
          ],
        },
      );
      workouts = Workouts(service: local, remoteService: remote)..userId = 'user-1';
      sut = PreviousExercises(service: mirror, workouts: workouts)..userId = 'user-1';
      await sut.init();
    });

    tearDown(() {
      sut.dispose();
      workouts.dispose();
    });

    test('an edit is read back as last edited', () async {
      // what the mirror answers once the edit is in it, and not before
      when(local.finishWorkout(any, any)).thenAnswer((_) async {
        mirror.response = {
          'bench': [
            {'weight': 20.0, 'reps': 10},
          ],
        };
      });

      await workouts.editWorkout(logged(reps: 10));
      await pumpEventQueue();

      expect(sut.at('bench', 0), {'weight': 20.0, 'reps': 10});
    });

    test('a delete falls back to the workout before', () async {
      when(local.deleteWorkout(any)).thenAnswer((_) async {
        mirror.response = {
          'bench': [
            {'weight': 15.0, 'reps': 12},
          ],
        };
      });

      await workouts.deleteWorkout(logged(reps: 8).id);
      await pumpEventQueue();

      expect(sut.at('bench', 0), {'weight': 15.0, 'reps': 12});
    });

    test('the last one deleted leaves no last time', () async {
      when(local.deleteWorkout(any)).thenAnswer((_) async => mirror.response = {});

      await workouts.deleteWorkout(logged(reps: 8).id);
      await pumpEventQueue();

      expect(sut.at('bench', 0), isNull);
      expect(sut.lastDone('bench'), isNull);
    });

    test('a read begun before a write never lands over the one after it', () async {
      final slow = Completer<Map<ExerciseId, List<Map<String, dynamic>>>>();
      final stale = _GatedPreviousService(slow.future);
      final reader = PreviousExercises(service: stale, workouts: workouts)..userId = 'user-1';
      addTearDown(reader.dispose);

      // the launch's read, still out when the delete lands
      final launch = reader.init();
      stale.next = {
        'bench': [
          {'weight': 15.0, 'reps': 12},
        ],
      };
      when(local.deleteWorkout(any)).thenAnswer((_) async {});
      await workouts.deleteWorkout(logged(reps: 8).id);
      await pumpEventQueue();
      slow.complete({
        'bench': [
          {'weight': 20.0, 'reps': 8},
        ],
      });
      await launch;

      expect(reader.at('bench', 0), {'weight': 15.0, 'reps': 12});
    });

    // the active workout's "Last time in this template", and the watch's:
    // a copy scoped to a template, or to a past workout's moment, read once
    // for its screen, kept 20 × 8 after an edit in History mid-session
    test('a copy scoped to a template or a moment follows History too, until it goes', () async {
      var inTemplate = <ExerciseId, List<Map<String, dynamic>>>{
        'bench': [
          {'weight': 20.0, 'reps': 8},
        ],
      };
      var reads = 0;
      final app = PreviousExercises(
        service: mirror,
        readInTemplate: (userId, templateId, {before}) async {
          reads++;
          return inTemplate;
        },
        readBefore: (userId, before) async => mirror.response,
        workouts: workouts,
      )..userId = 'user-1';
      addTearDown(app.dispose);
      final scoped = app.inTemplate('push');
      final dated = app.before(DateTime.utc(2026, 12, 9));
      await (scoped.init(), dated.init()).wait;
      when(local.finishWorkout(any, any)).thenAnswer((_) async {
        inTemplate = {
          'bench': [
            {'weight': 20.0, 'reps': 10},
          ],
        };
        mirror.response = inTemplate;
      });

      await workouts.editWorkout(logged(reps: 10));
      await pumpEventQueue();

      expect(scoped.at('bench', 0), {'weight': 20.0, 'reps': 10});
      expect(dated.at('bench', 0), {'weight': 20.0, 'reps': 10});

      // gone with its screen, it hears no more
      scoped.dispose();
      dated.dispose();
      final before = reads;
      await workouts.editWorkout(logged(reps: 12));
      await pumpEventQueue();
      expect(reads, before);
    });

    test('a burst of writes costs a read in flight and one after it, not one each', () async {
      final gate = Completer<void>();
      final counted = _CountingPreviousService(gate.future);
      final reader = PreviousExercises(service: counted, workouts: workouts)..userId = 'user-1';
      addTearDown(reader.dispose);
      when(local.deleteWorkout(any)).thenAnswer((_) async {});

      // the first read out, and ten deletes land while it is
      final first = reader.init();
      for (final each in List.generate(10, (index) => 'w$index')) {
        await workouts.deleteWorkout(each);
      }
      await pumpEventQueue();
      gate.complete();
      await first;
      await pumpEventQueue();

      expect(counted.reads, 2);
    });

    test("a newer read that fails never throws away an older one's answer", () async {
      final gate = Completer<Map<ExerciseId, List<Map<String, dynamic>>>>();
      final service = _ScriptedPreviousService([
        () => gate.future,
        () => Future.error(StateError('the mirror is busy')),
      ]);
      final reader = PreviousExercises(service: service)..userId = 'user-1';
      addTearDown(reader.dispose);

      final older = reader.init();
      final newer = reader.init();
      gate.complete({
        'bench': [
          {'weight': 20.0, 'reps': 10},
        ],
      });
      await (
        expectLater(older, throwsStateError, reason: 'its caller waits on the read that replaced it'),
        expectLater(newer, throwsStateError),
      ).wait;

      expect(reader.at('bench', 0), {'weight': 20.0, 'reps': 10});
    });

    test('an init outdated while it reads is done once the read after it is', () async {
      final first = Completer<Map<ExerciseId, List<Map<String, dynamic>>>>();
      final second = Completer<Map<ExerciseId, List<Map<String, dynamic>>>>();
      final service = _ScriptedPreviousService([() => first.future, () => second.future]);
      final reader = PreviousExercises(service: service)..userId = 'user-1';
      addTearDown(reader.dispose);

      var done = false;
      final outdated = reader.init().whenComplete(() => done = true);
      // the mirror written meanwhile, and asked again
      final asked = reader.init();
      first.complete({
        'bench': [
          {'weight': 20.0, 'reps': 8},
        ],
      });
      await pumpEventQueue();
      expect(done, isFalse, reason: 'what it read is older than the write');

      second.complete({
        'bench': [
          {'weight': 15.0, 'reps': 12},
        ],
      });
      await (outdated, asked).wait;

      expect(reader.at('bench', 0), {'weight': 15.0, 'reps': 12});
    });
  });
}

/// Counts its reads; the first waits on [gate].
class _CountingPreviousService implements PreviousExerciseService {
  final Future<void> gate;
  var reads = 0;

  new(this.gate);

  @override
  Future<Map<ExerciseId, List<Map<String, dynamic>>>> getPreviousSets(String userId) async {
    if (reads++ == 0) await gate;
    return const {};
  }
}

/// Answers each read with the next of [answers].
class _ScriptedPreviousService implements PreviousExerciseService {
  final List<Future<Map<ExerciseId, List<Map<String, dynamic>>>> Function()> answers;
  var _reads = 0;

  new(this.answers);

  @override
  Future<Map<ExerciseId, List<Map<String, dynamic>>>> getPreviousSets(String userId) => answers[_reads++]();
}

/// Answers its first read with [first], whenever that lands, and every later
/// one with [next] at once.
class _GatedPreviousService implements PreviousExerciseService {
  final Future<Map<ExerciseId, List<Map<String, dynamic>>>> first;
  Map<ExerciseId, List<Map<String, dynamic>>> next = const {};
  var _reads = 0;

  new(this.first);

  @override
  Future<Map<ExerciseId, List<Map<String, dynamic>>>> getPreviousSets(String userId) {
    return switch (_reads++) {
      0 => first,
      _ => Future.value(next),
    };
  }
}
