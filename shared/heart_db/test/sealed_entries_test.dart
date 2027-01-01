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
    ]);

    await local.takeSealedEntries(
      user,
      entries: [
        entry('mine', content: 'n1.k.server', minute: 30),
        entry('new'),
      ],
      removed: [(id: 'old', deletedAt: DateTime.utc(2026, 12, 29, 10))],
      cursor: 'c1',
    );

    final stored = {for (final each in await local.getSealedEntries(user)) each.entry.id: each.entry.content};
    expect(stored, {'mine': 'n1.k.here', 'new': 'n1.k.sealed'});
    expect(await local.getSealedEntriesCursor(user), 'c1');
  });

  test("another device's later change is taken, and an older one never undoes what is here", () async {
    await local.storeSealedEntries(user, [
      (entry: entry('older-here', content: 'n1.k.here', minute: 1), pending: false, deleted: false),
      (entry: entry('newer-here', content: 'n1.k.here', minute: 9), pending: false, deleted: false),
      (entry: entry('kept'), pending: false, deleted: false),
    ]);

    await local.takeSealedEntries(
      user,
      entries: [
        entry('older-here', content: 'n1.k.there', minute: 5),
        entry('newer-here', content: 'n1.k.there', minute: 5),
      ],
      // removed before the entry was last changed here: it stands
      removed: [(id: 'kept', deletedAt: DateTime.utc(2026, 12, 29, 8))],
      cursor: 'c1',
    );

    final stored = {for (final each in await local.getSealedEntries(user)) each.entry.id: each.entry.content};
    expect(stored, {'older-here': 'n1.k.there', 'newer-here': 'n1.k.here', 'kept': 'n1.k.sealed'});
  });

  test('starting over forgets the place and keeps every row until the read from the beginning is whole', () async {
    await local.storeSealedEntries(user, [
      (entry: entry('mine'), pending: true, deleted: false),
      (entry: entry('placed'), pending: false, deleted: false),
      (entry: entry('gone'), pending: false, deleted: false),
    ]);
    await local.takeSealedEntries(user, entries: const [], removed: const [], cursor: 'c1');

    await local.forgetSealedEntriesCursor(user);
    expect(await local.getSealedEntriesCursor(user), isNull);
    expect(await local.getSealedEntries(user), hasLength(3));

    await local.keepListedSealedEntries(user, {'placed'});
    expect({for (final each in await local.getSealedEntries(user)) each.entry.id}, {'mine', 'placed'});
  });

  test('erasing the account takes the entries and the place in the feed', () async {
    await local.storeSealedEntries(user, [(entry: entry('a'), pending: false, deleted: false)]);
    await local.takeSealedEntries(user, entries: const [], removed: const [], cursor: 'c1');

    await local.eraseUser(user);

    expect(await local.getSealedEntries(user), isEmpty);
    expect(await local.getSealedEntriesCursor(user), isNull);
  });
}
