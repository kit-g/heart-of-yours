import 'package:flutter_test/flutter_test.dart';
import 'package:heart_db/heart_db.dart';

import 'real_database.dart';

void main() {
  test('a skipped row counts its launches across a reopen, per account, and forgets them (#917)', () async {
    final db = await openTestDatabase();
    addTearDown(db.close);
    final local = await LocalDatabase.init(other: db);

    expect(await local.countOwedTry('folder', 'f1', 'u1'), 1);
    expect(await local.countOwedTry('folder', 'f1', 'u1'), 2);
    expect(await local.countOwedTry('folder', 'f1', 'u2'), 1, reason: "another account's count is its own");
    expect(await local.countOwedTry('pin', 'f1', 'u1'), 1, reason: "another kind's too");

    final reopened = await LocalDatabase.init(other: db);
    expect(await reopened.countOwedTry('folder', 'f1', 'u1'), 3);

    await reopened.forgetOwedTries('folder', 'f1', 'u1');
    expect(await reopened.countOwedTry('folder', 'f1', 'u1'), 1);
  });

  test('erasing an account erases its counts (#917)', () async {
    final db = await openTestDatabase();
    addTearDown(db.close);
    final local = await LocalDatabase.init(other: db);
    await local.countOwedTry('folder', 'f1', 'u1');

    await local.eraseUser('u1');

    expect(await local.countOwedTry('folder', 'f1', 'u1'), 1);
  });
}
