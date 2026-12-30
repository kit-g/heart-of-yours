import 'package:flutter_test/flutter_test.dart';
import 'package:heart_db/heart_db.dart';
import 'package:heart_models/heart_models.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'real_database.dart';

/// Body entries (#910), kept as ciphertext, with where the feed stands.
void main() {
  late Database db;
  late LocalDatabase local;

  const user = 'muffin';

  setUp(() async {
    db = await openTestDatabase();
    local = await LocalDatabase.init(other: db);
  });

  tearDown(() => db.close());

  SealedEntry entry(String id, {String content = 'n1.k.sealed', int minute = 0}) {
    return SealedEntry(id: id, content: content, updatedAt: DateTime.utc(2026, 12, 29, 9, minute));
  }

  test('entries come back with where each stands', () async {
    await local.storeSealedEntries(user, [
      (entry: entry('a'), pending: false, deleted: false),
      (entry: entry('b'), pending: true, deleted: true),
    ]);

    final stored = {for (final each in await local.getSealedEntries(user)) each.entry.id: each};
    expect(stored['a']!.pending, isFalse);
    expect((stored['b']!.pending, stored['b']!.deleted), (true, true));
    expect(await local.getSealedEntries('someone else'), isEmpty);
  });

  test('a page of the feed is taken with its cursor, and what waits here stays as it is', () async {
    await local.storeSealedEntries(user, [
      (entry: entry('mine', content: 'n1.k.here'), pending: true, deleted: false),
      (entry: entry('old'), pending: false, deleted: false),
      (entry: entry('kept', content: 'n1.k.touched'), pending: false, deleted: false),
    ]);

    await local.takeSealedEntries(
      user,
      entries: [
        entry('mine', content: 'n1.k.server'),
        entry('new'),
        entry('kept', content: 'n1.k.server'),
      ],
      removed: ['old'],
      cursor: 'c1',
      keep: {'kept'},
    );

    final stored = {for (final each in await local.getSealedEntries(user)) each.entry.id: each.entry.content};
    expect(stored, {'mine': 'n1.k.here', 'new': 'n1.k.sealed', 'kept': 'n1.k.touched'});
    expect(await local.getSealedEntriesCursor(user), 'c1');
  });

  test('starting over forgets the place and what the server placed, never what waits', () async {
    await local.storeSealedEntries(user, [
      (entry: entry('mine'), pending: true, deleted: false),
      (entry: entry('placed'), pending: false, deleted: false),
    ]);
    await local.takeSealedEntries(user, entries: const [], removed: const [], cursor: 'c1');

    await local.restartSealedEntries(user);

    expect([for (final each in await local.getSealedEntries(user)) each.entry.id], ['mine']);
    expect(await local.getSealedEntriesCursor(user), isNull);
  });

  test('erasing the account takes the entries and the place in the feed', () async {
    await local.storeSealedEntries(user, [(entry: entry('a'), pending: false, deleted: false)]);
    await local.takeSealedEntries(user, entries: const [], removed: const [], cursor: 'c1');

    await local.eraseUser(user);

    expect(await local.getSealedEntries(user), isEmpty);
    expect(await local.getSealedEntriesCursor(user), isNull);
  });
}
