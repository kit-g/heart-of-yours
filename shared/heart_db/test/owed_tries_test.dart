import 'package:flutter_test/flutter_test.dart';
import 'package:heart_db/heart_db.dart';

import 'real_database.dart';

const _b = '1.20.0+1';

void main() {
  test("a count, and the rows counted, are the build's own: a new build starts again (#917)", () async {
    final db = await openTestDatabase();
    addTearDown(db.close);
    final local = await LocalDatabase.init(other: db);
    await local.countOwedTry('workout refused', 'w1', 'u1', build: _b);
    await local.countOwedTry('workout', 'w1', 'u1', build: _b);
    expect(await local.countOwedTry('workout', 'w1', 'u1', build: _b), 2);

    expect(await local.getOwedTryRows('workout refused', 'u1', build: '1.20.1+2'), isEmpty);
    expect(await local.countOwedTry('workout', 'w1', 'u1', build: '1.20.1+2'), 1);
    expect(await local.getOwedTryRows('workout refused', 'u1', build: _b), {'w1'});
  });

  test('a skipped row counts its launches across a reopen, per account, and forgets them (#917)', () async {
    final db = await openTestDatabase();
    addTearDown(db.close);
    final local = await LocalDatabase.init(other: db);

    expect(await local.countOwedTry('folder', 'f1', 'u1', build: _b), 1);
    expect(await local.countOwedTry('folder', 'f1', 'u1', build: _b), 2);
    expect(await local.countOwedTry('folder', 'f1', 'u2', build: _b), 1, reason: "another account's count is its own");
    expect(await local.countOwedTry('pin', 'f1', 'u1', build: _b), 1, reason: "another kind's too");

    final reopened = await LocalDatabase.init(other: db);
    expect(await reopened.countOwedTry('folder', 'f1', 'u1', build: _b), 3);

    await reopened.forgetOwedTries('folder', 'f1', 'u1');
    expect(await reopened.countOwedTry('folder', 'f1', 'u1', build: _b), 1);
  });

  test('erasing an account erases its counts (#917)', () async {
    final db = await openTestDatabase();
    addTearDown(db.close);
    final local = await LocalDatabase.init(other: db);
    await local.countOwedTry('folder', 'f1', 'u1', build: _b);

    await local.eraseUser('u1');

    expect(await local.countOwedTry('folder', 'f1', 'u1', build: _b), 1);
  });
}
