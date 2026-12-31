import 'package:flutter_test/flutter_test.dart';
import 'package:heart_db/heart_db.dart';
import 'package:heart_models/heart_models.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'real_database.dart';

/// Check-in schedules and check-ins (#910), kept as ciphertext.
void main() {
  late Database db;
  late LocalDatabase local;

  const user = 'muffin';

  setUp(() async {
    db = await openTestDatabase();
    local = await LocalDatabase.init(other: db);
  });

  tearDown(() => db.close());

  CheckIn checkIn(String id, {String content = 'sealed'}) {
    return CheckIn(
      id: id,
      connectionId: 'c1',
      clientId: user,
      dueOn: DateTime(2027, 1, 4),
      content: content,
      sentAt: DateTime.utc(2027, 1, 4, 18),
      updatedAt: DateTime.utc(2027, 1, 4, 18),
    );
  }

  test('schedules are replaced whole, and come back as they were', () async {
    final schedule = CheckInSchedule(
      connectionId: 'c1',
      every: .twoWeeks,
      startsOn: DateTime(2027, 1, 4),
      content: 'sealed',
      updatedAt: DateTime.utc(2026, 12, 29),
      due: [(dueOn: DateTime(2027, 1, 4), checkInId: 'k1', sentAt: DateTime.utc(2027, 1, 4, 18))],
      reminders: true,
    );
    await local.replaceCheckInSchedules(user, [schedule]);
    final [read] = await local.getCheckInSchedules(user);
    expect((read.every, read.reminders, read.due.single.checkInId), (CheckInCadence.twoWeeks, true, 'k1'));

    await local.replaceCheckInSchedules(user, []);
    expect(await local.getCheckInSchedules(user), isEmpty);
  });

  test("a page of a connection's feed lands with its cursor, and what waits here stays", () async {
    await local.storeCheckIns(user, [
      (checkIn: checkIn('mine', content: 'here'), pending: true, deleted: false),
      (checkIn: checkIn('old'), pending: false, deleted: false),
    ]);

    await local.takeCheckIns(
      user,
      'c1',
      checkIns: [
        checkIn('mine', content: 'server'),
        checkIn('new'),
      ],
      removed: ['old'],
      cursor: 'x',
    );

    final stored = {for (final each in await local.getCheckIns(user)) each.checkIn.id: each.checkIn.content};
    expect(stored, {'mine': 'here', 'new': 'sealed'});
    expect(await local.getCheckInsCursor(user, 'c1'), 'x');
    expect(await local.getCheckInsCursor(user, 'c2'), isNull);

    await local.restartCheckIns(user, 'c1');
    expect([for (final each in await local.getCheckIns(user)) each.checkIn.id], ['mine']);
    expect(await local.getCheckInsCursor(user, 'c1'), isNull);
  });

  test('reminder choices made here are kept, the latest one, until sent', () async {
    await local.storeOwedReminders(user, {'c1': (on: true, at: DateTime.utc(2026, 12, 29))});
    expect((await local.getOwedReminders(user))['c1']?.on, isTrue);
    await local.storeOwedReminders(user, {});
    expect(await local.getOwedReminders(user), isEmpty);
  });

  test("#939r2-9 erasing an account leaves another's place in its feeds, whatever the ids hold", () async {
    for (final user in ['mu_fin', 'muXfin']) {
      await local.takeCheckIns(user, 'c1', checkIns: const [], removed: const [], cursor: 'k-$user');
    }
    await local.eraseUser('mu_fin');
    expect(await local.getCheckInsCursor('muXfin', 'c1'), 'k-muXfin');
    expect(await local.getCheckInsCursor('mu_fin', 'c1'), isNull);
  });

  test('#939w1-8 erasing an account takes every store of its check-ins, the owed schedules too', () async {
    final at = DateTime.utc(2027);
    await local.storeOwedReminders(user, {'c1': (on: true, at: at)});
    await local.storeReminderChoices(user, {'c1': (on: true, at: at)});
    await local.storeCheckInDrafts(user, [
      {'id': 'd1'},
    ]);
    await local.storeOpenedSchedules(user, {
      'c1': {'content': 'x', 'f': []},
    });
    await local.storeRemindersAllowed(user, true);
    await local.storeOwedSchedules(user, {
      'c1': {'at': '2027-01-01T00:00:00Z'},
    });
    await local.eraseUser(user);
    expect(await local.getOwedReminders(user), isEmpty);
    expect(await local.getReminderChoices(user), isEmpty);
    expect(await local.getCheckInDrafts(user), isEmpty);
    expect(await local.getOpenedSchedules(user), isEmpty);
    expect(await local.getRemindersAllowed(user), isNull);
    expect(await local.getOwedSchedules(user), isEmpty);
  });

  test('#939r2-5 a check-in not yet sealed is kept here, and a reminder choice beside it', () async {
    await local.storeCheckInDrafts(user, [
      {'id': 'd1', 'v': 63},
    ]);
    await local.storeReminderChoices(user, {'c1': (on: true, at: DateTime.utc(2027))});
    expect(await local.getCheckInDrafts(user), [
      {'id': 'd1', 'v': 63},
    ]);
    expect((await local.getReminderChoices(user))['c1']?.on, isTrue);
    await local.storeCheckInDrafts(user, []);
    expect(await local.getCheckInDrafts(user), isEmpty);
  });
}
