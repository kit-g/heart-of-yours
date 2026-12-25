import 'package:flutter_test/flutter_test.dart';
import 'package:heart_db/heart_db.dart';
import 'package:heart_models/heart_models.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'real_database.dart';

/// The mirror's own side of the count `GET /accounts/summary` answers for the
/// account, and the mark that says this device holds the whole history
/// (heart-of-yours#113).
///
/// What is pinned is the scope of each count. Every row the server would never
/// have seen — a workout still running, a draft with no name, a library
/// exercise, another account's rows — has to stay out, because a mirror that
/// counts too high reads as whole and the backfill never runs.
void main() {
  sqfliteFfiInit();

  late Database db;
  late LocalDatabase local;

  const user = 'user-1';
  const other = 'user-2';

  setUp(() async {
    db = await openTestDatabase();
    local = await LocalDatabase.init(other: db);
    await db.execute('PRAGMA foreign_keys = ON');
    // the CDN's, nobody's own
    await db.insert('exercises', {
      'id': 'catalog-push-up',
      'name': 'Push Up',
      'category': 'Weighted Body Weight',
      'target': 'Chest',
    });
  });

  tearDown(() => db.close());

  Future<void> workout(String id, {String uid = user, bool synced = true, bool finished = true}) {
    return db.insert('workouts', {
      'id': id,
      'start': '2026-09-01T10:00:00.000Z',
      'end': ?switch (finished) {
        true => '2026-09-01T11:00:00.000Z',
        false => null,
      },
      'user_id': uid,
      'synced': switch (synced) {
        true => 1,
        false => 0,
      },
    });
  }

  Future<void> custom(String id, {String uid = user}) {
    return db.insert('exercises', {
      'id': id,
      'name': 'Custom $id',
      'category': 'Weighted Body Weight',
      'target': 'Chest',
      'user_id': uid,
      'own': 1,
    });
  }

  Future<void> template(String id, {String uid = user, String? name = 'Push day'}) {
    return db.insert('templates', {'id': id, 'name': name, 'user_id': uid, 'order_in_parent': 0});
  }

  Future<void> folder(String id, {String uid = user}) {
    return db.insert('template_folders', {'id': id, 'user_id': uid, 'name': 'Push', 'order_index': 0});
  }

  Future<void> goal(String id, {String uid = user, bool archived = false}) {
    return db.insert('goals', {
      'id': id,
      'user_id': uid,
      'metric': 'topSetWeight',
      'stages': '[]',
      'archived': switch (archived) {
        true => 1,
        false => 0,
      },
    });
  }

  group('mirrorSummary', () {
    test('an empty store is zero everywhere, with no heads', () async {
      final summary = await local.mirrorSummary(user);

      expect(summary.total, 0);
      for (final collection in summary.collections.keys) {
        expect(summary[collection].count, 0, reason: '${collection.name} count');
        expect(summary[collection].latestId, isNull, reason: '${collection.name} head');
      }
    });

    test('reports only the collections a mirror can answer for', () async {
      final summary = await local.mirrorSummary(user);

      expect(
        summary.collections.keys,
        // no exercisePreferences: the app spreads those over two tables and
        // keeps no row ids for them. No comments, connections or shares: the
        // device holds none of it, and zero would read as "the server has
        // rows I am missing".
        containsAll(<ExportableCollection>[.customExercises, .templateFolders, .templates, .workouts, .goals]),
      );
      expect(summary.collections.keys, hasLength(5));
      expect(summary.collections.containsKey(ExportableCollection.exercisePreferences), isFalse);
      expect(summary.collections.containsKey(ExportableCollection.workoutImages), isFalse);
    });

    test('counts each collection and names its newest row', () async {
      await custom('0198a1-custom');
      await custom('0198a2-custom');
      await folder('0198b1-folder');
      await template('0198c1-template');
      await workout('0198d1-workout');
      await workout('0198d2-workout');
      await workout('0198d3-workout');
      await goal('0198e1-goal');

      final summary = await local.mirrorSummary(user);

      expect(summary[.customExercises].count, 2);
      expect(summary[.customExercises].latestId, '0198a2-custom');
      expect(summary[.templateFolders].count, 1);
      expect(summary[.templateFolders].latestId, '0198b1-folder');
      expect(summary[.templates].count, 1);
      expect(summary[.workouts].count, 3);
      // uuid v7 renders in an order text sorts the same way, which is the whole
      // reason a head id works as a high-water mark
      expect(summary[.workouts].latestId, '0198d3-workout');
      expect(summary[.goals].count, 1);
      expect(summary.total, 8);
    });

    test('a workout the server has never seen is not counted', () async {
      await workout('0198d1-workout');
      // in progress, or finished and not yet pushed: either way the account
      // does not have it, so counting it would hide a shortfall of one
      await workout('0198d9-local', synced: false);

      final summary = await local.mirrorSummary(user);

      expect(summary[.workouts].count, 1);
      expect(summary[.workouts].latestId, '0198d1-workout');
    });

    test('an abandoned session counts — the account holds those too', () async {
      await workout('0198d1-workout');
      // no `end`, but synced: the server has it and counts it, so a mirror
      // that did not would be permanently short of a target it cannot reach
      await workout('0198d2-abandoned', finished: false);

      final summary = await local.mirrorSummary(user);

      expect(summary[.workouts].count, 2);
      expect(summary[.workouts].latestId, '0198d2-abandoned');
    });

    test('a draft with no name is not counted', () async {
      await template('0198c1-template');
      await template('0198c9-draft', name: null);

      final summary = await local.mirrorSummary(user);

      expect(summary[.templates].count, 1);
      expect(summary[.templates].latestId, '0198c1-template');
    });

    test('a library exercise is not one of the account\'s own', () async {
      await custom('0198a1-custom');

      final summary = await local.mirrorSummary(user);

      // `catalog-push-up` is seeded for every test and belongs to nobody
      expect(summary[.customExercises].count, 1);
      expect(summary[.customExercises].latestId, '0198a1-custom');
    });

    test('another account on the same device is not counted', () async {
      await custom('0198a1-custom');
      await custom('0198a9-theirs', uid: other);
      await workout('0198d9-theirs', uid: other);
      await goal('0198e9-theirs', uid: other);

      final summary = await local.mirrorSummary(user);

      expect(summary[.customExercises].count, 1);
      expect(summary[.workouts].count, 0);
      expect(summary[.goals].count, 0);
    });

    test('an archived goal counts — the account still holds it', () async {
      await goal('0198e1-live');
      await goal('0198e2-archived', archived: true);

      final summary = await local.mirrorSummary(user);

      expect(summary[.goals].count, 2);
      expect(summary[.goals].latestId, '0198e2-archived');
    });
  });

  group('the history backfill mark', () {
    test('is absent until it is written, and per uid', () async {
      expect(await local.isHistoryBackfilled(user), isFalse);

      await local.markHistoryBackfilled(user);

      expect(await local.isHistoryBackfilled(user), isTrue);
      // a second account on the same device does not inherit the claim
      expect(await local.isHistoryBackfilled(other), isFalse);
    });

    test('the account growing behind the app takes it back', () async {
      await local.markHistoryBackfilled(user);

      await local.clearHistoryBackfilled(user);

      expect(await local.isHistoryBackfilled(user), isFalse);
    });

    test('an erase takes it with the rows', () async {
      await workout('0198d1-workout');
      await local.markHistoryBackfilled(user);

      await local.eraseUser(user);

      // the device holds none of the history now, so the claim that it holds
      // all of it has to go with it
      expect(await local.isHistoryBackfilled(user), isFalse);
    });
  });

  group('what the device still owes the server about its workouts (#801)', () {
    test('a finished workout the server has not confirmed is unsent; the session in progress is not', () async {
      await workout('0198d1-sent');
      await workout('0198d2-edited', synced: false);
      await workout('0198d3-active', synced: false, finished: false);
      await workout('0198d4-theirs', uid: other, synced: false);

      expect(await local.unsentWorkouts(user), {'0198d2-edited'});
    });

    test('an owed delete is kept per uid until it is settled', () async {
      await local.oweWorkoutDelete('0198d1-gone', user);
      await local.oweWorkoutDelete('0198d2-gone', user);
      await local.oweWorkoutDelete('0198d1-gone', user);
      await local.oweWorkoutDelete('0198d9-theirs', other);
      // the mark shares the table, and is not one of them
      await local.markHistoryBackfilled(user);

      expect(await local.owedWorkoutDeletes(user), {'0198d1-gone', '0198d2-gone'});

      await local.settleWorkoutDelete('0198d1-gone', user);

      expect(await local.owedWorkoutDeletes(user), {'0198d2-gone'});
      expect(await local.owedWorkoutDeletes(other), {'0198d9-theirs'});
      expect(await local.isHistoryBackfilled(user), isTrue);
    });

    test('an erase takes the owed deletes of that uid only', () async {
      await local.oweWorkoutDelete('0198d1-gone', user);
      await local.oweWorkoutDelete('0198d9-theirs', other);

      await local.eraseUser(user);

      expect(await local.owedWorkoutDeletes(user), isEmpty);
      expect(await local.owedWorkoutDeletes(other), {'0198d9-theirs'});
    });
  });

  group('the last copy of what only the server holds (#918)', () {
    test('is kept per uid and kind, replaced, and erased with its uid alone', () async {
      expect(await local.getSnapshot(user, 'roster'), isNull);

      await local.storeSnapshot(user, 'roster', '[1]');
      await local.storeSnapshot(user, 'roster', '[2]');
      await local.storeSnapshot(user, 'connections', '[3]');
      await local.storeSnapshot(other, 'roster', '[4]');

      expect(await local.getSnapshot(user, 'roster'), '[2]');
      expect(await local.getSnapshot(user, 'connections'), '[3]');

      // a uid differing only in case is another account's
      final shouting = user.toUpperCase();
      await local.storeSnapshot(shouting, 'roster', '[5]');

      await local.eraseUser(user);

      expect(await local.getSnapshot(shouting, 'roster'), '[5]');
      expect(await local.getSnapshot(user, 'roster'), isNull);
      expect(await local.getSnapshot(user, 'connections'), isNull);
      expect(await local.getSnapshot(other, 'roster'), '[4]');
    });

    test("an account's deletion forgets its copies alone", () async {
      await local.storeSnapshot(user, 'roster', '[1]');
      await local.storeSnapshot(other, 'roster', '[2]');

      await local.forgetSnapshots(user);

      expect(await local.getSnapshot(user, 'roster'), isNull);
      expect(await local.getSnapshot(other, 'roster'), '[2]');
    });
  });

  group('the place in the workout change feed, and the copies it found out of date (#885)', () {
    test('the cursor is kept per uid, replaced, and forgotten on null', () async {
      expect(await local.getWorkoutFeedCursor(user), isNull, reason: 'a first read starts from the beginning');

      await local.storeWorkoutFeedCursor(user, 'c1');
      await local.storeWorkoutFeedCursor(user, 'c2');
      await local.storeWorkoutFeedCursor(other, 'theirs');

      expect(await local.getWorkoutFeedCursor(user), 'c2');
      expect(await local.getWorkoutFeedCursor(other), 'theirs');

      await local.storeWorkoutFeedCursor(user, null);

      expect(await local.getWorkoutFeedCursor(user), isNull);
      expect(await local.getWorkoutFeedCursor(other), 'theirs');
    });

    test('an out-of-date copy is kept per uid until it is settled', () async {
      await local.markWorkoutsOutdated(['0198d1-newer', '0198d2-newer'], user);
      await local.markWorkoutsOutdated(['0198d1-newer'], user);
      await local.markWorkoutsOutdated(['0198d9-theirs'], other);
      // the table is shared, and these are not among them
      await local.oweWorkoutDelete('0198d3-gone', user);
      await local.storeWorkoutFeedCursor(user, 'c1');

      expect(await local.outdatedWorkouts(user), {'0198d1-newer', '0198d2-newer'});

      await local.settleOutdatedWorkouts(['0198d1-newer', '0198d7-never-marked'], user);

      expect(await local.outdatedWorkouts(user), {'0198d2-newer'});
      expect(await local.outdatedWorkouts(other), {'0198d9-theirs'});
      expect(await local.owedWorkoutDeletes(user), {'0198d3-gone'});
      expect(await local.getWorkoutFeedCursor(user), 'c1');
    });

    test("a copy a build couldn't read is due again only for another build", () async {
      await local.markWorkoutsOutdated(['0198d1-newer'], user, build: '1.20.0+300');
      // the store refused it: due at the next pass, whatever the build
      await local.markWorkoutsOutdated(['0198d2-refused'], user);

      expect(await local.outdatedWorkouts(user, build: '1.20.0+300'), {'0198d2-refused'});
      expect(await local.outdatedWorkouts(user, build: '1.21.0+310'), {'0198d1-newer', '0198d2-refused'});
      expect(await local.outdatedWorkouts(user), {'0198d1-newer', '0198d2-refused'});

      // asked again and still unreadable: marked by this build now
      await local.markWorkoutsOutdated(['0198d2-refused'], user, build: '1.20.0+300');
      expect(await local.outdatedWorkouts(user, build: '1.20.0+300'), isEmpty);
    });

    test('which ids the store holds, of that uid only', () async {
      await workout('0198d1-held');
      await workout('0198d2-unfinished', finished: false);
      await workout('0198d9-theirs', uid: other);

      expect(
        await local.heldWorkouts(['0198d1-held', '0198d2-unfinished', '0198d9-theirs', '0198d7-never'], user),
        {'0198d1-held', '0198d2-unfinished'},
      );
      expect(await local.heldWorkouts([], user), isEmpty);
    });

    test('an erase takes the place and the marks of that uid only', () async {
      await local.storeWorkoutFeedCursor(user, 'c1');
      await local.storeWorkoutFeedCursor(other, 'theirs');
      await local.markWorkoutsOutdated(['0198d1-newer'], user);
      await local.markWorkoutsOutdated(['0198d9-theirs'], other);

      await local.eraseUser(user);

      expect(await local.getWorkoutFeedCursor(user), isNull);
      expect(await local.outdatedWorkouts(user), isEmpty);
      expect(await local.getWorkoutFeedCursor(other), 'theirs');
      expect(await local.outdatedWorkouts(other), {'0198d9-theirs'});
    });
  });
}
