import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:heart_db/heart_db.dart';
import 'package:heart_models/heart_models.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Migration tests run against a real on-disk SQLite database, opened through
/// [LocalDatabase.init] so the exact production plumbing (onCreate/onUpgrade,
/// the migration transaction, `PRAGMA foreign_keys`) is exercised.
///
/// [LocalDatabase.init] resolves its path via the active [databaseFactory], so
/// each test points the ffi factory at a fresh temp directory. The raw handle
/// used for seeding and assertions is the same single-instance connection that
/// `init` opened — closing it lets the next `init` re-open the file and run
/// the upgrade path.
void main() {
  late Directory dir;
  late String path;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('heart_db_migrations_');
    await databaseFactory.setDatabasesPath(dir.path);
    path = p.join(dir.path, 'heart.db');
  });

  tearDown(() async {
    await databaseFactory.deleteDatabase(path);
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  });

  /// Same single-instance connection as the one [LocalDatabase.init] opened.
  Future<Database> raw() => databaseFactory.openDatabase(path);

  Future<int> userVersion(Database db) async {
    final rows = await db.rawQuery('PRAGMA user_version');
    return rows.first.values.first as int;
  }

  Future<Set<String>> tables(Database db) async {
    final rows = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'",
    );
    return rows.map((row) => row['name'] as String).toSet();
  }

  /// column name -> declared type, from `PRAGMA table_info`.
  Future<Map<String, String>> columns(Database db, String table) async {
    final rows = await db.rawQuery('PRAGMA table_info($table)');
    return {
      for (final row in rows) row['name'] as String: row['type'] as String,
    };
  }

  Future<Set<String>> indexesOn(Database db, String table) async {
    final rows = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = ? AND name NOT LIKE 'sqlite_%'",
      [table],
    );
    return rows.map((row) => row['name'] as String).toSet();
  }

  /// Representative data valid under the v1 schema, including the shapes the
  /// destructive v3/v4 steps have to carry across: template exercises (table
  /// rebuild), pre-`synced` workouts (backfill), and duplicate chart
  /// preferences (dedupe).
  Future<void> seedV1(Database db) async {
    await db.insert('exercises', {
      'name': 'Bench Press',
      'category': 'Barbell',
      'target': 'Chest',
    });
    await db.insert('workouts', {
      'id': 'w1',
      'start': '2025-01-01T10:00:00+00:00',
      'user_id': 'u1',
      'name': 'Push',
    });
    await db.insert('workout_exercises', {
      'workout_id': 'w1',
      'exercise_id': 'Bench Press',
      'id': 'we1',
      'exercise_order': 0,
    });
    await db.insert('sets', {
      'exercise_id': 'we1',
      'id': 's1',
      'completed': 1,
      'weight': 60.0,
      'reps': 8,
    });
    await db.insert('templates', {
      'id': 'tpl-1',
      'name': 'Push day',
      'user_id': 'u1',
      'order_in_parent': 0,
    });
    await db.insert('template_exercises', {
      'id': 'te1',
      'template_id': 'tpl-1',
      'exercise_id': 'Bench Press',
      'description': 'Bench Press: 3x8',
    });
    await db.insert('exercise_details', {
      'exercise_name': 'Bench Press',
      'user_id': 'u1',
      'rest_timer': 90,
    });

    // charts ids autoincrement 1..7:
    // 1,2,3 - duplicates of (u1, exercise, Bench Press)
    // 4     - (u1, exercise, Squat)
    // 5     - (u2, exercise, Bench Press), same chart but another user
    // 6,7   - duplicates of (u1, summary, NULL data)
    for (var i = 0; i < 3; i++) {
      await db.insert('charts', {'user_id': 'u1', 'type': 'exercise', 'data': 'Bench Press'});
    }
    await db.insert('charts', {'user_id': 'u1', 'type': 'exercise', 'data': 'Squat'});
    await db.insert('charts', {'user_id': 'u2', 'type': 'exercise', 'data': 'Bench Press'});
    for (var i = 0; i < 2; i++) {
      await db.insert('charts', {'user_id': 'u1', 'type': 'summary'});
    }
  }

  group(
    'fresh install',
    () {
      test(
        'default init lands on the latest schema version with all tables',
        () async {
          await LocalDatabase.init();
          final db = await raw();

          expect(await userVersion(db), 45);
          expect(
            await tables(db),
            {
              'exercises',
              'syncs',
              'workouts',
              'workout_exercises',
              'sets',
              'templates',
              'template_exercises',
              'template_folders',
              'exercise_details',
              'charts',
              'goals',
              'health_samples',
              'upsync',
              'programs',
              'program_actions',
              'program_bases',
              'programs_owed',
              'skips',
              'skip_snapshots',
              'day_plans',
              'content',
              'go_easy',
              'anomalies',
              'workout_plans',
              'threads',
              'thread_items',
              'coach_notes',
              'owed_tries',
              'sealed_entries',
              'check_in_schedules',
              'check_ins',
            },
          );

          await db.close();
        },
      );

      test(
        'fresh schema carries every migrated column and index',
        () async {
          await LocalDatabase.init();
          final db = await raw();

          // v2
          expect(await columns(db, 'exercise_details'), containsPair('unit_system', 'TEXT'));
          expect(await columns(db, 'exercises'), containsPair('id', 'TEXT'));
          // v3: the rebuild fixed the affinity of the FK column
          expect(await columns(db, 'template_exercises'), containsPair('template_id', 'TEXT'));
          expect(await columns(db, 'workouts'), containsPair('synced', 'INTEGER'));
          // v4
          expect(await columns(db, 'charts'), containsPair('sort_order', 'INTEGER'));
          expect(await indexesOn(db, 'charts'), containsAll({'user_idx', 'charts_unique_idx'}));
          // v5
          expect(await columns(db, 'exercises'), contains('movement'));
          // v10
          expect(await columns(db, 'exercises'), contains('health'));
          // v11: identity moved to the uuid id; details re-keyed with it
          expect(await columns(db, 'exercises'), containsPair('key', 'TEXT'));
          expect(await columns(db, 'exercises'), containsPair('validated', 'INT'));
          expect(await columns(db, 'syncs'), containsPair('locale', 'TEXT'));
          expect(await columns(db, 'exercise_details'), contains('exercise_id'));
          expect(await columns(db, 'exercise_details'), isNot(contains('exercise_name')));
          // v12: the catalog stamp beside the cached rows
          expect(await columns(db, 'syncs'), containsPair('version', 'TEXT'));
          expect(await columns(db, 'syncs'), containsPair('etag', 'TEXT'));
          // v14: session notes and pinned exercise notes
          expect(await columns(db, 'workout_exercises'), containsPair('note', 'TEXT'));
          expect(await columns(db, 'exercise_details'), containsPair('note', 'TEXT'));
          // v15: set types, RPE and the workout note
          expect(await columns(db, 'sets'), containsPair('set_type', 'TEXT'));
          expect(await columns(db, 'sets'), containsPair('rpe', 'REAL'));
          expect(await columns(db, 'workouts'), containsPair('note', 'TEXT'));
          // v17: pauses, the open one, and when a set was ticked
          expect(await columns(db, 'workouts'), containsPair('pauses', 'TEXT'));
          expect(await columns(db, 'workouts'), containsPair('paused_at', 'TEXT'));
          expect(await columns(db, 'sets'), containsPair('completed_at', 'TEXT'));

          expect(await indexesOn(db, 'template_exercises'), {'template_idx'});
          // `exercise_idx` is claimed three times in 0001.dart (workout_exercises,
          // sets, template_exercises); index names are database-global, so only
          // the first CREATE wins and the other two are skipped by IF NOT EXISTS.
          // v3 recovered template_exercises; v6 gives sets its own index.
          expect(await indexesOn(db, 'workout_exercises'), {'exercise_idx', 'workout_idx'});
          expect(await indexesOn(db, 'sets'), {'sets_exercise_idx'});

          await db.close();
        },
      );
    },
  );

  group(
    'upgrade from v1',
    () {
      test(
        'v2 adds unit_system and exercises.id, existing rows unaffected',
        () async {
          await LocalDatabase.init(version: 1);
          var db = await raw();
          await seedV1(db);
          await db.close();

          await LocalDatabase.init(version: 2);
          db = await raw();

          expect(await userVersion(db), 2);

          final [details] = await db.query('exercise_details');
          expect(details['unit_system'], isNull);
          expect(details['rest_timer'], 90);

          final [bench] = await db.query('exercises');
          expect(bench['id'], isNull);
          expect(bench['name'], 'Bench Press');

          // the new column's CHECK constraint is live
          expect(
            () => db.insert('exercise_details', {
              'exercise_name': 'Bench Press',
              'user_id': 'u2',
              'unit_system': 'bananas',
            }),
            throwsA(isA<DatabaseException>()),
          );

          await db.close();
        },
      );

      test(
        'v3 rebuild keeps template exercises intact and backfills synced',
        () async {
          await LocalDatabase.init(version: 1);
          var db = await raw();
          await seedV1(db);
          await db.close();

          await LocalDatabase.init(version: 3);
          db = await raw();

          // the rebuilt table has the corrected affinity and the same data
          expect(await columns(db, 'template_exercises'), containsPair('template_id', 'TEXT'));
          expect(await indexesOn(db, 'template_exercises'), {'template_idx'});
          expect(
            await db.query('template_exercises'),
            [
              {
                'id': 'te1',
                'template_id': 'tpl-1',
                'exercise_id': 'Bench Press',
                'description': 'Bench Press: 3x8',
              },
            ],
          );

          // pre-existing workouts are assumed on the server; new ones are not
          final [w1] = await db.query('workouts', where: "id = 'w1'");
          expect(w1['synced'], 1);
          await db.insert('workouts', {
            'id': 'w2',
            'start': '2025-01-02T10:00:00+00:00',
            'user_id': 'u1',
          });
          final [w2] = await db.query('workouts', where: "id = 'w2'");
          expect(w2['synced'], 0);

          // the rebuilt table still cascades from templates
          await db.delete('templates', where: "id = 'tpl-1'");
          expect(await db.query('template_exercises'), isEmpty);

          await db.close();
        },
      );

      test(
        'v4 dedupes chart preferences, keeps distinct rows and seeds sort_order',
        () async {
          await LocalDatabase.init(version: 1);
          var db = await raw();
          await seedV1(db);
          await db.close();

          await LocalDatabase.init(version: 4);
          db = await raw();

          // earliest row of each (user_id, type, data) group survives;
          // NULL data groups together, so the summary duplicates collapse too
          final charts = await db.query('charts', orderBy: 'id');
          expect(
            charts,
            [
              {'id': 1, 'user_id': 'u1', 'type': 'exercise', 'data': 'Bench Press', 'sort_order': 1},
              {'id': 4, 'user_id': 'u1', 'type': 'exercise', 'data': 'Squat', 'sort_order': 4},
              {'id': 5, 'user_id': 'u2', 'type': 'exercise', 'data': 'Bench Press', 'sort_order': 5},
              {'id': 6, 'user_id': 'u1', 'type': 'summary', 'data': null, 'sort_order': 6},
            ],
          );

          // the unique index now rejects a straight re-insert
          expect(
            () => db.insert('charts', {'user_id': 'u2', 'type': 'exercise', 'data': 'Bench Press'}),
            throwsA(isA<DatabaseException>()),
          );

          await db.close();
        },
      );

      test(
        'v1 to v5 in one jump carries all seeded data to the final schema',
        () async {
          await LocalDatabase.init(version: 1);
          var db = await raw();
          await seedV1(db);
          await db.close();

          await LocalDatabase.init(version: 5);
          db = await raw();

          expect(await userVersion(db), 5);

          final [bench] = await db.query('exercises');
          expect(bench['name'], 'Bench Press');
          expect(bench['movement'], isNull);

          final [s1] = await db.query('sets');
          expect(s1['weight'], 60.0);
          expect(s1['reps'], 8);

          final [te] = await db.query('template_exercises');
          expect(te['template_id'], 'tpl-1');

          final [w1] = await db.query('workouts');
          expect(w1['synced'], 1);

          expect(await db.query('charts'), hasLength(4));

          await db.close();
        },
      );

      test(
        'v39 gives an exercise how its weight counts and a set its sides, and drops the catalog stamp (#624)',
        () async {
          await LocalDatabase.init(version: 38);
          var db = await raw();
          await db.insert('exercises', {'id': 'ex-1', 'name': 'Push Up', 'category': 'Reps Only', 'target': 'Chest'});
          await db.insert('syncs', {'table_name': 'exercises', 'locale': 'en', 'version': 'run-1', 'etag': 'W/"a"'});
          await db.close();

          final local = await LocalDatabase.init(version: 39);

          // the library's marks arrive with its next read, not its next edit
          expect(await local.getCatalogStamp(), isNull);
          db = await raw();
          final row = (await db.query('exercises')).single;
          // what every exercise before this means: one implement, both sides at once
          expect((row['name'], row['implements'], row['one_sided']), ('Push Up', 1, 0));
          expect(await columns(db, 'sets'), containsPair('sides', 'TEXT'));
          await db.close();
        },
      );

      test(
        'v18 drops the catalog stamp so the next launch fetches the aliases, and keeps the rows',
        () async {
          await LocalDatabase.init(version: 16);
          var db = await raw();
          await db.insert('exercises', {'id': 'ex-1', 'name': 'Push Up', 'category': 'Reps Only', 'target': 'Chest'});
          await db.insert('syncs', {'table_name': 'exercises', 'locale': 'en', 'version': 'run-1', 'etag': 'W/"a"'});
          await db.close();

          final local = await LocalDatabase.init(version: 18);

          expect(await local.getCatalogStamp(), isNull);
          // read as rows: the catalog's own read is today's, over a later schema
          db = await raw();
          expect((await db.query('exercises')).single['name'], 'Push Up');
          await db.close();
        },
      );

      test(
        'upgrading one version at a time reaches the same final state',
        () async {
          await LocalDatabase.init(version: 1);
          var db = await raw();
          await seedV1(db);
          await db.close();

          for (final version in [2, 3, 4, 5]) {
            await LocalDatabase.init(version: version);
            db = await raw();

            expect(await userVersion(db), version);

            switch (version) {
              case 2:
                expect(await columns(db, 'exercise_details'), contains('unit_system'));
              case 3:
                final [te] = await db.query('template_exercises');
                expect(te['id'], 'te1');
                final [w1] = await db.query('workouts');
                expect(w1['synced'], 1);
              case 4:
                expect(await db.query('charts'), hasLength(4));
              case 5:
                expect(await columns(db, 'exercises'), contains('movement'));
            }

            await db.close();
          }
        },
      );

      test(
        'v11 re-keys the catalog and every reference by exercise id',
        () async {
          await LocalDatabase.init(version: 1);
          var db = await raw();
          await seedV1(db);
          await db.insert('syncs', {'table_name': 'exercises'});
          // a chart preference in the shape the model actually writes — the
          // bare-string rows seedV1 plants exist only for the v4 dedupe test
          await db.insert('charts', {
            'user_id': 'u1',
            'type': 'exercise',
            'data': '{"exerciseName":"Bench Press"}',
          });
          await db.close();

          await LocalDatabase.init(version: 11);
          db = await raw();

          expect(await userVersion(db), 11);

          // the row predates server ids, so the copy minted a v7-shaped one —
          // the same shape the platform validates everywhere (heart_models)
          final [bench] = await db.query('exercises');
          final benchId = bench['id'] as String;
          expect(isUuidV7(benchId), isTrue, reason: benchId);
          expect(bench['name'], 'Bench Press');
          // no provenance stance until the server states one
          expect(bench['validated'], isNull);

          // every reference followed the re-key
          final [we] = await db.query('workout_exercises');
          expect(we['exercise_id'], benchId);
          final [te] = await db.query('template_exercises');
          expect(te['exercise_id'], benchId);
          final [details] = await db.query('exercise_details');
          expect(details['exercise_id'], benchId);
          expect(details['rest_timer'], 90);

          // sets reference workout_exercises.id, which is stable — carried as-is
          final [s1] = await db.query('sets');
          expect(s1['exercise_id'], 'we1');
          expect(s1['weight'], 60.0);

          // the JSON-shaped chart preference re-keys to the exercise id; the
          // bare-string rows are not valid JSON and survive untouched
          final charts = await db.query('charts', orderBy: 'id');
          expect(
            charts.map((c) => c['data']),
            ['Bench Press', 'Squat', 'Bench Press', null, '{"exerciseName":"$benchId"}'],
          );

          final [sync] = await db.query('syncs');
          expect(sync['locale'], isNull);

          // the cascade chain still runs behind the new key
          await db.delete('exercises', where: 'id = ?', whereArgs: [benchId]);
          expect(await db.query('workout_exercises'), isEmpty);
          expect(await db.query('sets'), isEmpty);
          expect(await db.query('template_exercises'), isEmpty);
          expect(await db.query('exercise_details'), isEmpty);

          // identity is enforced: a row without an id has nowhere to land
          expect(
            () => db.insert('exercises', {'name': 'Deadlift', 'category': 'Barbell', 'target': 'Back'}),
            throwsA(isA<DatabaseException>()),
          );

          // and the provenance flag's CHECK is live
          expect(
            () => db.insert('exercises', {
              'id': 'id-deadlift',
              'name': 'Deadlift',
              'category': 'Barbell',
              'target': 'Back',
              'validated': 2,
            }),
            throwsA(isA<DatabaseException>()),
          );

          await db.close();
        },
      );

      test(
        'v12 adds the catalog stamp and keeps the sync row',
        () async {
          await LocalDatabase.init(version: 11);
          var db = await raw();
          await db.insert('syncs', {'table_name': 'exercises', 'locale': 'ru'});
          await db.close();

          await LocalDatabase.init();
          db = await raw();

          expect(await userVersion(db), 45);
          // the v11 cache is kept, and says nothing the CDN could be shown —
          // the first launch on v12 downloads the library once
          final [sync] = await db.query('syncs');
          expect(sync['locale'], 'ru');
          expect(sync['version'], isNull);
          expect(sync['etag'], isNull);

          await db.close();
        },
      );

      test(
        'v13 adds the upsync ledger and touches nothing else',
        () async {
          await LocalDatabase.init(version: 12);
          var db = await raw();
          await db.insert('syncs', {'table_name': 'exercises', 'locale': 'ru', 'version': '3', 'etag': '"e"'});
          await db.close();

          // to v13 only: v18 drops the stamp on purpose
          await LocalDatabase.init(version: 13);
          db = await raw();

          expect(await userVersion(db), 13);
          expect(await tables(db), contains('upsync'));
          expect(
            await columns(db, 'upsync'),
            {'user_id': 'TEXT', 'resource': 'TEXT', 'id': 'TEXT', 'outcome': 'TEXT'},
          );
          final [sync] = await db.query('syncs');
          expect(sync['version'], '3');
          expect(sync['etag'], '"e"');

          await db.close();
        },
      );
    },
  );

  test('v20 adds the set target, empty on rows from before (#173)', () async {
    await LocalDatabase.init(version: 19);
    var db = await raw();
    // a bare set row: its parents are beside the point here
    await db.execute('PRAGMA foreign_keys = OFF');
    await db.insert('sets', {'id': 's1', 'exercise_id': 'we1', 'completed': 0});
    expect(await columns(db, 'sets'), isNot(contains('target')));
    await db.close();

    await LocalDatabase.init(version: 20);
    db = await raw();
    expect(await userVersion(db), 20);
    expect(await columns(db, 'sets'), containsPair('target', 'TEXT'));
    final [row] = await db.query('sets');
    expect(row['target'], isNull);
    await db.close();
  });

  test('v19 adds the columns that keep what this build could not read (#277)', () async {
    await LocalDatabase.init(version: 18);
    var db = await raw();
    await db.insert('workouts', {'id': 'w1', 'start': '2026-09-26T08:00:00.000Z', 'user_id': 'u1'});
    expect(await columns(db, 'workouts'), isNot(contains('unread')));
    await db.close();

    await LocalDatabase.init(version: 19);
    db = await raw();
    expect(await userVersion(db), 19);
    expect(await columns(db, 'workouts'), containsPair('unread', 'TEXT'));
    expect(await columns(db, 'workout_exercises'), containsPair('unread', 'TEXT'));
    expect(await columns(db, 'templates'), containsPair('unread', 'TEXT'));
    // rows from before have nothing set aside
    final [row] = await db.query('workouts');
    expect(row['unread'], isNull);
    await db.close();
  });

  test('v21 adds programs, and the links templates and workouts make to them (#346)', () async {
    await LocalDatabase.init(version: 19);
    var db = await raw();
    await db.insert('workouts', {'id': 'w1', 'start': '2026-10-14T08:00:00.000Z', 'user_id': 'u1'});
    await db.insert('templates', {'id': 't1', 'name': 'Push', 'user_id': 'u1'});
    await db.close();

    // straight past 20, which is #173's
    await LocalDatabase.init(version: 21);
    db = await raw();
    expect(await userVersion(db), 21);
    expect(await tables(db), containsAll(['programs', 'program_actions', 'program_bases', 'programs_owed']));
    expect(await columns(db, 'templates'), allOf(containsPair('program_id', 'TEXT'), containsPair('note', 'TEXT')));
    expect(
      await columns(db, 'workouts'),
      allOf(containsPair('template_id', 'TEXT'), containsPair('program_id', 'TEXT')),
    );
    // rows from before name nothing
    final [workout] = await db.query('workouts');
    expect((workout['template_id'], workout['program_id']), (null, null));
    final [template] = await db.query('templates');
    expect(template['program_id'], isNull);
    await db.close();
  });

  group("v21 sees to the column #173's v20 adds, whichever lands first", () {
    test('missing: added', () async {
      await LocalDatabase.init(version: 19);
      await (await raw()).close();

      await LocalDatabase.init();
      final db = await raw();
      expect(await columns(db, 'sets'), containsPair('target', 'TEXT'));
      await db.close();
    });

    test('already there: left alone', () async {
      await LocalDatabase.init(version: 19);
      var db = await raw();
      // what v20 does
      await db.execute('ALTER TABLE sets ADD COLUMN target TEXT');
      await db.setVersion(20);
      await db.close();

      await LocalDatabase.init(version: 21);
      db = await raw();
      expect(await userVersion(db), 21);
      expect(await columns(db, 'sets'), containsPair('target', 'TEXT'));
      await db.close();
    });
  });

  test("v22 keeps the second round's program fields, and rows from before carry none (#346)", () async {
    await LocalDatabase.init(version: 21);
    var db = await raw();
    await db.insert('programs', {'id': 'p1', 'user_id': 'u1', 'name': 'Waves'});
    await db.insert('templates', {'id': 't1', 'name': 'Push', 'user_id': 'u1', 'program_id': 'p1'});
    await db.close();

    await LocalDatabase.init(version: 22);
    db = await raw();
    expect(await userVersion(db), 22);
    expect(
      await columns(db, 'programs'),
      allOf(containsPair('deload', 'TEXT'), containsPair('phases', 'TEXT'), containsPair('tests', 'TEXT')),
    );
    expect(await columns(db, 'templates'), containsPair('joined', 'TEXT'));
    expect(
      await columns(db, 'program_actions'),
      allOf(
        containsPair('from_exercise', 'TEXT'),
        containsPair('to_exercise', 'TEXT'),
        containsPair('workout_id', 'TEXT'),
      ),
    );
    expect(await columns(db, 'program_bases'), containsPair('slot', 'TEXT'));
    expect(await columns(db, 'template_exercises'), containsPair('plan', 'TEXT'));
    expect(await columns(db, 'workout_exercises'), containsPair('plan', 'TEXT'));
    final [program] = await db.query('programs');
    expect((program['deload'], program['phases'], program['tests']), (null, null, null));
    final [template] = await db.query('templates');
    expect(template['joined'], isNull);
    await db.close();
  });

  test('v23 keeps "Not today", a table of its own (#312)', () async {
    await LocalDatabase.init(version: 22);
    var db = await raw();
    expect(await tables(db), isNot(contains('skips')));
    await db.close();

    await LocalDatabase.init(version: 23);
    db = await raw();
    expect(await userVersion(db), 23);
    expect(
      await columns(db, 'skips'),
      {
        'id': 'TEXT',
        'user_id': 'TEXT',
        'at': 'TEXT',
        'reason': 'TEXT',
        'weather': 'TEXT',
        'template_id': 'TEXT',
        'program_id': 'TEXT',
      },
    );
    await db.close();
  });

  test('v26 lets a goal be about a pattern or a muscle, and goals from before name neither (#344)', () async {
    await LocalDatabase.init(version: 25);
    var db = await raw();
    await db.insert('goals', {
      'id': 'g1',
      'user_id': 'u1',
      'metric': 'workouts',
      'stages': '[{"target":3}]',
      'archived': 0,
      'created_at': '2026-10-14T08:00:00.000Z',
      'synced': 1,
    });
    await db.close();

    await LocalDatabase.init(version: 26);
    db = await raw();
    expect(await userVersion(db), 26);
    expect(await columns(db, 'goals'), allOf(containsPair('pattern', 'TEXT'), containsPair('muscle', 'TEXT')));
    final [goal] = await db.query('goals');
    expect((goal['pattern'], goal['muscle']), (null, null));
    await db.close();
  });

  test(
    'v27 lets a program action name the stage a stages rule moved to, and actions from before name none (#350)',
    () async {
      await LocalDatabase.init(version: 26);
      var db = await raw();
      // a bare action: its program is beside the point here
      await db.execute('PRAGMA foreign_keys = OFF');
      await db.insert('program_actions', {
        'id': 'a1',
        'program_id': 'p1',
        'kind': 'pause',
        'at': '2026-10-14T08:00:00.000Z',
      });
      await db.close();

      await LocalDatabase.init();
      db = await raw();
      expect(await userVersion(db), 45);
      expect(
        await columns(db, 'program_actions'),
        allOf(containsPair('exercise_id', 'TEXT'), containsPair('slot', 'TEXT'), containsPair('stage', 'INTEGER')),
      );
      final [action] = await db.query('program_actions');
      expect((action['exercise_id'], action['slot'], action['stage']), (null, null, null));
      await db.close();
    },
  );

  test('v28 keeps the anomalies the server found, and a store from before holds none (#428)', () async {
    await LocalDatabase.init(version: 27);
    var db = await raw();
    expect(await tables(db), isNot(contains('anomalies')));
    await db.close();

    await LocalDatabase.init();
    db = await raw();
    expect(await userVersion(db), 45);
    expect(
      await columns(db, 'anomalies'),
      allOf(containsPair('set_id', 'TEXT'), containsPair('status', 'TEXT'), containsPair('synced', 'INTEGER')),
    );
    expect(await indexesOn(db, 'anomalies'), containsAll({'anomalies_set_idx', 'anomalies_workout_idx'}));
    expect(await db.query('anomalies'), isEmpty);
    await db.close();
  });

  test('v32 keeps threads and their items, and a store from before holds none (#556)', () async {
    await LocalDatabase.init(version: 31);
    var db = await raw();
    expect(await tables(db), isNot(contains('threads')));
    expect(await tables(db), isNot(contains('thread_items')));
    await db.close();

    await LocalDatabase.init();
    db = await raw();
    expect(await userVersion(db), 45);
    expect(
      await columns(db, 'thread_items'),
      allOf(containsPair('content', 'TEXT'), containsPair('position', 'INTEGER'), containsPair('pending', 'INTEGER')),
    );
    expect(await columns(db, 'threads'), allOf(containsPair('unread', 'INTEGER'), containsPair('cleared_at', 'TEXT')));
    expect(await indexesOn(db, 'thread_items'), contains('thread_items_thread'));
    expect(await db.query('thread_items'), isEmpty);
    await db.close();
  });

  test('v33 adds a coach\'s notes, empty (#556)', () async {
    await LocalDatabase.init(version: 32);
    var db = await raw();
    expect(await tables(db), isNot(contains('coach_notes')));
    await db.close();

    await LocalDatabase.init();
    db = await raw();
    expect(await userVersion(db), 45);
    expect(
      await columns(db, 'coach_notes'),
      allOf(containsPair('content', 'TEXT'), containsPair('pending', 'INTEGER'), containsPair('deleted', 'INTEGER')),
    );
    expect(await db.query('coach_notes'), isEmpty);
    await db.close();
  });

  test('v34 says who logged a workout, empty for those before (#560)', () async {
    await LocalDatabase.init(version: 33);
    var db = await raw();
    expect(await columns(db, 'workouts'), isNot(contains('logged_by')));
    await db.close();

    await LocalDatabase.init();
    db = await raw();
    expect(await userVersion(db), 45);
    expect(
      await columns(db, 'workouts'),
      allOf(containsPair('logged_by', 'TEXT'), containsPair('logged_by_name', 'TEXT')),
    );
    await db.close();
  });

  test('v36 marks an exercise learned from what named it, and none from before is (#776)', () async {
    await LocalDatabase.init(version: 35);
    var db = await raw();
    expect(await columns(db, 'exercises'), isNot(contains('learned')));
    await db.insert('exercises', {'id': 'ex-bench', 'name': 'Bench Press', 'category': 'Barbell', 'target': 'Chest'});
    await db.close();

    await LocalDatabase.init();
    db = await raw();
    expect(await userVersion(db), 45);
    expect(await columns(db, 'exercises'), containsPair('learned', 'INT'));
    expect((await db.query('exercises')).single['learned'], 0);
    await db.close();
  });

  test('v38 keeps what a template owes the server and who assigned it, empty for those before (#448)', () async {
    await LocalDatabase.init(version: 37);
    var db = await raw();
    expect(await columns(db, 'templates'), isNot(contains('pending_base')));
    await db.insert('templates', {'id': 't1', 'user_id': 'u1', 'name': 'Push'});
    await db.close();

    await LocalDatabase.init();
    db = await raw();
    expect(await userVersion(db), 45);
    expect(
      await columns(db, 'templates'),
      allOf(
        containsPair('pending_base', 'TEXT'),
        containsPair('assigned_by', 'TEXT'),
        containsPair('source_template_id', 'TEXT'),
        containsPair('sync_enabled', 'INTEGER'),
      ),
    );
    final [row] = await db.query('templates');
    expect(row['pending_base'], isNull);
    expect(row['assigned_by'], isNull);
    await db.close();
  });

  test('v13 upgrades through production init without losing replay confirmations', () async {
    await LocalDatabase.init(version: 13);
    var db = await raw();
    final confirmation = {'user_id': 'u1', 'resource': 'exercise', 'id': 'e1', 'outcome': 'confirmed'};
    await db.insert('upsync', confirmation);
    expect(await columns(db, 'workout_exercises'), isNot(contains('note')));
    await db.close();

    await LocalDatabase.init();
    db = await raw();
    expect(await userVersion(db), 45);
    expect(await columns(db, 'workout_exercises'), containsPair('note', 'TEXT'));
    expect(await columns(db, 'exercise_details'), containsPair('note', 'TEXT'));
    expect(await db.query('upsync'), [confirmation]);
    await db.close();
  });

  test('v15 upgrades fold the word "normal" into no type, and keep the rest (#151)', () async {
    await LocalDatabase.init(version: 15);
    var db = await raw();
    await db.insert('exercises', {'id': 'e1', 'name': 'Squat', 'category': 'Barbell', 'target': 'Legs'});
    await db.insert('workouts', {'id': 'w1', 'start': '2026-10-02T08:00:00Z', 'user_id': 'u1'});
    await db.insert('workout_exercises', {'id': 'we1', 'workout_id': 'w1', 'exercise_id': 'e1'});
    for (final (id, type) in [('s1', 'normal'), ('s2', 'warmup'), ('s3', null)]) {
      await db.insert('sets', {'id': id, 'exercise_id': 'we1', 'set_type': ?type});
    }
    await db.close();

    await LocalDatabase.init();
    db = await raw();
    final rows = await db.query('sets', columns: ['id', 'set_type'], orderBy: 'id');
    expect(rows, [
      {'id': 's1', 'set_type': null},
      {'id': 's2', 'set_type': 'warmup'},
      {'id': 's3', 'set_type': null},
    ]);
    await db.close();
  });

  group(
    'idempotence',
    () {
      test(
        'reopening at the same version runs no migrations and keeps data',
        () async {
          await LocalDatabase.init();
          var db = await raw();
          await db.insert('exercises', {
            'id': 'id-squat',
            'name': 'Squat',
            'category': 'Barbell',
            'target': 'Legs',
          });
          await db.insert('charts', {
            'user_id': 'u1',
            'type': 'exercise',
            'data': 'Squat',
            'sort_order': 0,
          });
          await db.close();

          await LocalDatabase.init();
          db = await raw();

          expect(await userVersion(db), 45);
          expect(await db.query('exercises'), hasLength(1));
          // a second dedupe/backfill pass would have rewritten sort_order to id
          final [chart] = await db.query('charts');
          expect(chart['sort_order'], 0);

          await db.close();
        },
      );
    },
  );

  test('v35 marks an own exercise whose edit is pending, and keeps the rows (#616)', () async {
    await LocalDatabase.init(version: 34);
    var db = await raw();
    expect(await columns(db, 'exercises'), isNot(contains('pending_edit')));
    await db.insert('exercises', {
      'id': 'own-1',
      'name': 'Landmine press',
      'category': 'Barbell',
      'target': 'Shoulders',
      'own': 1,
      'user_id': 'u1',
    });
    await db.close();

    final local = await LocalDatabase.init();
    db = await raw();

    expect(await userVersion(db), 45);
    expect(await columns(db, 'exercises'), contains('pending_edit'));
    final [row] = await db.query('exercises');
    expect(row['name'], 'Landmine press');
    expect(row['pending_edit'], 0);
    expect(await local.getPendingExerciseEdits('u1'), isEmpty);
    await db.close();
  });

  test('v24 keeps static content between launches (#352)', () async {
    await LocalDatabase.init(version: 23);
    var db = await raw();
    expect(await tables(db), isNot(contains('content')));
    await db.close();

    await LocalDatabase.init(version: 24);
    db = await raw();
    expect(await userVersion(db), 24);
    expect(
      await columns(db, 'content'),
      {'key': 'TEXT', 'etag': 'TEXT', 'body': 'TEXT', 'stored_at': 'TEXT'},
    );
    await db.close();
  });

  test('v25 keeps what a user goes easy on, by uid (#396)', () async {
    await LocalDatabase.init(version: 24);
    var db = await raw();
    expect(await tables(db), isNot(contains('go_easy')));
    await db.close();

    await LocalDatabase.init(version: 25);
    db = await raw();
    expect(await userVersion(db), 25);
    expect(await columns(db, 'go_easy'), {'user_id': 'TEXT', 'key': 'TEXT'});
    await db.close();
  });
  test('v37 keeps what a day looked like when it was set aside, on the device (#445)', () async {
    await LocalDatabase.init(version: 36);
    var db = await raw();
    expect(await tables(db), isNot(contains('skip_snapshots')));
    await db.close();

    await LocalDatabase.init(version: 37);
    db = await raw();
    expect(await userVersion(db), 37);
    expect(
      await columns(db, 'skip_snapshots'),
      {'skip_id': 'TEXT', 'user_id': 'TEXT', 'taken_at': 'TEXT', 'training': 'TEXT', 'body': 'TEXT'},
    );
    await db.close();
  });
  test('v40 gives a planned day its row, on the device (#871)', () async {
    await LocalDatabase.init(version: 39);
    var db = await raw();
    expect(await tables(db), isNot(contains('day_plans')));
    await db.close();

    await LocalDatabase.init(version: 40);
    db = await raw();
    expect(await userVersion(db), 40);
    expect(
      await columns(db, 'day_plans'),
      {
        'id': 'TEXT',
        'user_id': 'TEXT',
        'day': 'TEXT',
        'template_id': 'TEXT',
        'template': 'TEXT',
        'updated_at': 'TEXT',
        'removed_at': 'TEXT',
      },
    );
    await db.close();
  });
  test('v41 drops what threads held from the server, so each is read again with its reactions (#880)', () async {
    await LocalDatabase.init(version: 40);
    var db = await raw();
    Map<String, Object?> item(String id, {required int? position, required int pending}) => {
      'user_id': 'muffin',
      'id': id,
      'thread_id': 't1',
      'kind': 'message',
      'content': 'sealed',
      'commitment': 'c',
      'at': '2026-12-10T09:00:00.000Z',
      'position': position,
      'pending': pending,
    };
    await db.insert('thread_items', item('placed', position: 0, pending: 0));
    await db.insert('thread_items', item('unsent', position: null, pending: 1));
    await db.insert('threads', {'user_id': 'muffin', 'id': 't1', 'other_id': 'whiskers'});
    // their account is gone: the server would read these back with no sender
    await db.insert('threads', {'user_id': 'muffin', 'id': 't-gone'});
    await db.insert('thread_items', {...item('theirs', position: 0, pending: 0), 'thread_id': 't-gone'});
    await db.close();

    await LocalDatabase.init(version: 41);
    db = await raw();
    expect(await userVersion(db), 41);
    expect(
      {for (final row in await db.query('thread_items')) row['id']},
      {'unsent', 'theirs'},
      reason: 'what waits to be sent stays, and so does all that says who wrote a gone person\'s messages',
    );
    await db.close();
  });

  test('a store at v41 upgrades through #917\'s v42 and #910\'s v43 to the latest', () async {
    await LocalDatabase.init(version: 41);
    var db = await raw();
    expect(await userVersion(db), 41);
    await db.close();

    await LocalDatabase.init();
    db = await raw();
    expect(await userVersion(db), 45);
    expect(await tables(db), containsAll(['owed_tries', 'sealed_entries']));
    await db.close();
  });

  test('v43 adds body entries, and a store from before holds none (#910)', () async {
    await LocalDatabase.init(version: 42);
    var db = await raw();
    expect(await tables(db), isNot(contains('sealed_entries')));
    await db.close();

    await LocalDatabase.init(version: 43);
    db = await raw();
    expect(await userVersion(db), 43);
    expect(
      await columns(db, 'sealed_entries'),
      allOf(containsPair('content', 'TEXT'), containsPair('pending', 'INTEGER')),
    );
    await db.close();
  });

  test('v44 adds check-ins and their schedules (#910)', () async {
    await LocalDatabase.init(version: 43);
    var db = await raw();
    expect(await tables(db), isNot(contains('check_ins')));
    await db.close();

    await LocalDatabase.init();
    db = await raw();
    expect(await userVersion(db), 45);
    expect(await tables(db), containsAll(['check_ins', 'check_in_schedules']));
    await db.close();
  });

  test('v45 marks no own exercise seen on the account to start (#948)', () async {
    await LocalDatabase.init(version: 44);
    var db = await raw();
    expect(await columns(db, 'exercises'), isNot(contains('landed')));
    await db.insert('exercises', {
      'id': 'own-1',
      'name': 'Muffin pull-up',
      'category': 'Reps Only',
      'target': 'Other',
      'own': 1,
      'user_id': 'muffin',
    });
    await db.close();

    await LocalDatabase.init(version: 45);
    db = await raw();
    expect(await userVersion(db), 45);
    final [row] = await db.query('exercises', columns: ['landed'], where: 'id = ?', whereArgs: ['own-1']);
    expect(row['landed'], 0, reason: 'kept until a list names it');
    await db.close();
  });
}
