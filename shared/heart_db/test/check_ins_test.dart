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
}
