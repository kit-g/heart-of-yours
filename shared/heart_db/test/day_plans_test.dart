import 'package:flutter_test/flutter_test.dart';
import 'package:heart_db/heart_db.dart';
import 'package:heart_models/heart_models.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'real_database.dart';

/// The days a user has planned (#871): kept by uid, whole, and a removal
/// remembered rather than forgotten.
void main() {
  late Database db;
  late LocalDatabase local;

  const userId = 'user-1';

  Template template({String id = 'template-1', String name = 'Push Day'}) {
    final exercise = Exercise.fromJson({
      'id': 'bench',
      'name': 'Bench Press',
      'category': 'Barbell',
      'target': 'Chest',
    });
    return Template.empty(id: id, order: 0)
      ..name = name
      ..add(exercise);
  }

  DayPlanRow plan(String id, DateTime day, {String? templateId = 'template-1'}) {
    return (
      id: id,
      day: day,
      template: template(),
      templateId: templateId,
      updatedAt: DateTime.utc(2026, 12, 6, 10),
    );
  }

  setUp(() async {
    db = await openTestDatabase();
    local = await LocalDatabase.init(other: db);
  });

  tearDown(() => db.close());

  test('a plan comes back as it was written, on the day it was for', () async {
    await local.storeDayPlans([plan('p1', DateTime(2026, 12, 10))], userId);

    final read = (await local.getDayPlans(userId)).single;
    expect(read.id, 'p1');
    expect(read.day, DateTime(2026, 12, 10));
    expect(read.templateId, 'template-1');
    expect(read.template.name, 'Push Day');
    expect(read.template.single.exercise.name, 'Bench Press');
    expect(read.updatedAt, DateTime.utc(2026, 12, 6, 10));
  });

  test('plans are read earliest day first, and only their owner\'s', () async {
    await local.storeDayPlans([plan('late', DateTime(2026, 12, 20)), plan('soon', DateTime(2026, 12, 8))], userId);
    await local.storeDayPlans([plan('theirs', DateTime(2026, 12, 9))], 'user-2');

    expect((await local.getDayPlans(userId)).map((each) => each.id), ['soon', 'late']);
  });

  test('a plan stored again under its id replaces the first', () async {
    await local.storeDayPlans([plan('p1', DateTime(2026, 12, 10))], userId);
    await local.storeDayPlans([plan('p1', DateTime(2026, 12, 12), templateId: null)], userId);

    final read = (await local.getDayPlans(userId)).single;
    expect(read.day, DateTime(2026, 12, 12));
    expect(read.templateId, isNull);
  });

  test('a removed plan is not read, and its row stays to say it was removed', () async {
    await local.storeDayPlans([plan('p1', DateTime(2026, 12, 10))], userId);

    await local.removeDayPlan('p1', at: DateTime.utc(2026, 12, 10, 18));

    expect(await local.getDayPlans(userId), isEmpty);
    final row = (await db.query('day_plans')).single;
    expect(row['removed_at'], '2026-12-10T18:00:00.000Z');
  });

  test('a session\'s plans follow it onto its account', () async {
    await local.storeDayPlans([plan('p1', DateTime(2026, 12, 10))], 'anonymous');

    await local.rekeyUser('anonymous', userId);

    expect((await local.getDayPlans(userId)).single.id, 'p1');
    expect(await local.getDayPlans('anonymous'), isEmpty);
  });

  test('a row this build cannot read is left out, not a failed read', () async {
    await local.storeDayPlans([plan('p1', DateTime(2026, 12, 10))], userId);
    await db.insert('day_plans', {
      'id': 'broken',
      'user_id': userId,
      'day': '2026-12-11',
      'template': 'not json',
      'updated_at': '2026-12-06T10:00:00.000Z',
    });

    expect((await local.getDayPlans(userId)).map((each) => each.id), ['p1']);
  });

  test('an exercise merged into the account\'s own is the one a plan names after (#871)', () async {
    await local.storeDayPlans([plan('p1', DateTime(2026, 12, 10))], userId);

    await local.mergeExercise(userId, from: 'bench', to: 'server-bench');

    final read = (await local.getDayPlans(userId)).single;
    expect(read.template.single.exercise.id, 'server-bench');
  });
}
