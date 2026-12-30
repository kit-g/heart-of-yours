import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';

import 'test_utils.dart';

/// Body numbers (#910): sealed here, kept here, sent when the server can be
/// reached, and read back from its feed.
void main() {
  late _Server server;
  late _Store store;
  late _Cipher cipher;
  late RemoteAccess access;
  late List<Object> errors;
  late Body body;
  var ids = 0;
  var minute = 0;

  const me = 'whiskers';
  const weight = KnownField(.bodyWeight);
  const waist = KnownField(.waist);
  final monday = DateTime(2026, 12, 28);
  final tuesday = DateTime(2026, 12, 29);

  Body build({String userId = me}) {
    return Body(
      service: server,
      local: store,
      cipher: cipher,
      remote: access,
      onError: (error, {stacktrace}) => errors.add(error),
      newId: () => 'e${ids++}',
      now: () => DateTime.utc(2026, 12, 29, 9, minute++),
    )..userId = userId;
  }

  setUp(() {
    ids = 0;
    minute = 0;
    server = _Server();
    store = _Store();
    cipher = _Cipher();
    access = RemoteAccess(hasToken: () => true, failures: testFailures)..account = true;
    errors = [];
    body = build();
  });

  tearDown(() async {
    await body.flush();
    await pumpEventQueue();
    body.dispose();
    cipher.dispose();
  });

  test('a value is kept here sealed, shown at once, and sent', () async {
    await body.log(weight, monday, 63.8);

    expect(body.latest(weight)?.value, 63.8);
    final stored = store.entries[me]!.values.single;
    expect(stored.pending, isTrue);
    expect(stored.entry.content, isNot(contains('63.8')));
    await body.flush();

    expect(server.entries.values.single.content, stored.entry.content);
    expect(store.entries[me]!.values.single.pending, isFalse);
    expect(cipher.shares, greaterThan(0), reason: "the account's other devices get the key before it goes");
  });

  test('offline, it waits here and goes on the next read', () async {
    access.account = false;
    await body.log(weight, monday, 63.8);
    await body.flush();
    expect(server.entries, isEmpty);
    expect(body.latest(weight)?.pending, isTrue);

    access.account = true;
    await body.load();
    expect(server.entries, hasLength(1));
    expect(body.latest(weight)?.pending, isFalse);
  });

  test('a day logged again is the same entry, and the history keeps each day once', () async {
    await body.log(weight, monday, 64);
    await body.log(weight, tuesday, 63.5);
    await body.log(weight, tuesday, 63.2);

    expect([for (final each in body.valuesOf(weight)) each.value], [64, 63.2]);
    expect(body.previous(weight)?.value, 64);
    expect(store.entries[me], hasLength(2));
  });

  test('goals are entries too, one a field', () async {
    await body.setGoal(waist, 70, by: DateTime(2027, 3, 1));
    await body.setGoal(waist, 68);

    expect(body.goalOf(waist)?.target, 68);
    expect(body.goalOf(waist)?.by, isNull);
    expect(store.entries[me], hasLength(1));
    expect(body.valuesOf(waist), isEmpty);

    await body.removeGoal(waist);
    expect(body.goalOf(waist), isNull);
  });

  test('a removal hides it at once, and goes when it can', () async {
    await body.log(weight, monday, 64);
    await body.flush();
    access.account = false;

    await body.remove(body.latest(weight)!.id);
    expect(body.valuesOf(weight), isEmpty);
    expect(server.entries, hasLength(1));

    access.account = true;
    await body.flush();
    expect(server.entries, isEmpty);
    expect(store.entries[me], isEmpty);
  });

  test('a removal the server says a later change outlived keeps that change', () async {
    await body.log(weight, monday, 64);
    await body.flush();
    final id = body.latest(weight)!.id;
    server.stands = true;

    await body.remove(id);
    await body.flush();

    expect(store.entries[me]![id]!.deleted, isFalse);
    expect(body.latest(weight)?.value, 64);
  });

  test('another device\'s entries arrive by the feed, its removals too, page by page', () async {
    server.pageSize = 1;
    server.entries['x1'] = _Cipher.entry('x1', {'k': 'value', 'f': 'waist', 'd': '2026-12-28', 'v': 72});
    server.entries['x2'] = _Cipher.entry('x2', {'k': 'value', 'f': 'waist', 'd': '2026-12-29', 'v': 71.5});

    await body.load();
    expect([for (final each in body.valuesOf(waist)) each.value], [72, 71.5]);
    expect(store.cursors[me], isNotNull);

    server.removed['x1'] = DateTime.utc(2026, 12, 29, 10);
    server.entries.remove('x1');
    await body.load();
    expect([for (final each in body.valuesOf(waist)) each.value], [71.5]);
  });

  test('a stale cursor reads the feed again from the beginning', () async {
    server.entries['x1'] = _Cipher.entry('x1', {'k': 'value', 'f': 'waist', 'd': '2026-12-28', 'v': 72});
    store.cursors[me] = 'from-before-a-move';

    await body.load();

    expect(server.calls, ['get from-before-a-move', 'get ']);
    expect(body.latest(waist)?.value, 72);
    expect(errors, isEmpty);
  });

  test('a change the server says was removed elsewhere is dropped', () async {
    await body.log(weight, monday, 64);
    server.refuse[body.latest(weight)!.id] = refusedAs({'code': 'entry_removed'}, status: 409);

    await body.flush();

    expect(body.valuesOf(weight), isEmpty);
    expect(store.entries[me], isEmpty);
  });

  test('a kind this build doesn\'t know is kept and never shown', () async {
    server.entries['x1'] = _Cipher.entry('x1', {'k': 'photo', 'f': 'waist'});
    server.entries['x2'] = _Cipher.entry('x2', {'k': 'value', 'f': 'somethingNew', 'd': '2026-12-28', 'v': 1});

    await body.load();

    expect(body.isEmpty, isTrue);
    expect(store.entries[me], hasLength(2));
  });

  test("a coach's own field is charted by its id, under the name it came with", () async {
    const steps = CustomField(id: 'f1', name: 'Steps a day', unit: 'steps');
    await body.log(steps, monday, 8000);

    expect(body.fields, [steps]);
    expect(body.latest(const CustomField(id: 'f1', name: 'renamed'))?.value, 8000);
  });

  test('locked entries are counted, asked for, and shown once the key comes', () async {
    server.entries['x1'] = SealedEntry(id: 'x1', content: 'locked', updatedAt: DateTime.utc(2026, 12, 29));

    await body.load();
    expect(body.locked, 1);
    expect(cipher.receives, 1);

    cipher.unlocked = true;
    cipher.arrive();
    await pumpEventQueue();
    expect(body.locked, 0);
    expect(body.latest(weight)?.value, 60);
  });

  test('signing out forgets what was shown', () async {
    await body.log(weight, monday, 64);
    body.onSignOut();
    expect(body.isEmpty, isTrue);
    expect(body.userId, isNull);
  });
}

class _Server implements RemoteEntryService {
  final entries = <String, SealedEntry>{};
  final removed = <String, DateTime>{};
  final calls = <String>[];
  final refuse = <String, Object>{};
  var pageSize = 100;

  /// A removal answers that a later change stands.
  var stands = false;

  @override
  Future<SealedEntryChanges> getSealedEntries({String? since, int? limit}) async {
    calls.add('get ${since ?? ''}');
    if (since == 'from-before-a-move') throw refusedAs({'code': 'stale_cursor'}, status: 400);
    final start = int.tryParse(since ?? '') ?? 0;
    final all = entries.values.toList();
    final end = (start + pageSize).clamp(0, all.length);
    return SealedEntryChanges(
      entries: all.sublist(start.clamp(0, all.length), end),
      deleted: [for (final MapEntry(key: id, value: at) in removed.entries) (id: id, deletedAt: at)],
      cursor: '$end',
      hasMore: end < all.length,
    );
  }

  @override
  Future<SealedEntry> putSealedEntry(SealedEntry entry) async {
    calls.add('put ${entry.id}');
    if (refuse[entry.id] case final Object refusal) throw refusal;
    return entries[entry.id] = entry;
  }

  @override
  Future<SealedEntry?> deleteSealedEntry(String id, {required DateTime at}) async {
    calls.add('delete $id');
    if (stands) return entries[id];
    if (entries.remove(id) == null) throw refusedAs({'code': 'not_found'}, status: 404);
    return null;
  }
}

class _Store implements LocalEntryService {
  final entries = <String, Map<String, StoredEntry>>{};
  final cursors = <String, String>{};

  @override
  Future<List<StoredEntry>> getSealedEntries(String userId) async => [...?entries[userId]?.values];

  @override
  Future<void> storeSealedEntries(String userId, Iterable<StoredEntry> stored) async {
    final mine = entries[userId] ??= {};
    for (final each in stored) {
      mine[each.entry.id] = each;
    }
  }

  @override
  Future<void> takeSealedEntries(
    String userId, {
    required Iterable<SealedEntry> entries,
    required Iterable<String> removed,
    required String? cursor,
    Set<String> keep = const {},
  }) async {
    final mine = this.entries[userId] ??= {};
    bool waits(String id) => keep.contains(id) || (mine[id]?.pending ?? false);
    for (final id in removed.where((id) => !waits(id))) {
      mine.remove(id);
    }
    for (final entry in entries.where((each) => !waits(each.id))) {
      mine[entry.id] = (entry: entry, pending: false, deleted: false);
    }
    switch (cursor) {
      case final String cursor:
        cursors[userId] = cursor;
      case null:
        cursors.remove(userId);
    }
  }

  @override
  Future<String?> getSealedEntriesCursor(String userId) async => cursors[userId];

  @override
  Future<void> restartSealedEntries(String userId) async {
    entries[userId]?.removeWhere((_, each) => !each.pending);
    cursors.remove(userId);
  }

  @override
  Future<void> deleteSealedEntry(String userId, String id) async => entries[userId]?.remove(id);
}

/// Seals in the clear, marked and reversed, so a test reads what went where
/// and no value shows: the real sealing is DeviceKeys', tested with the
/// library itself.
class _Cipher implements EntryCipher {
  final _arrivals = StreamController<void>.broadcast();
  var shares = 0;
  var receives = 0;
  var unlocked = false;

  void arrive() => _arrivals.add(null);

  void dispose() => _arrivals.close();

  static String sealed(String id, Map<String, dynamic> fields) {
    return 'sealed:$id:${base64.encode(utf8.encode(jsonEncode(fields)).reversed.toList())}';
  }

  static SealedEntry entry(String id, Map<String, dynamic> fields) {
    return SealedEntry(id: id, content: sealed(id, fields), updatedAt: DateTime.utc(2026, 12, 29));
  }

  @override
  Stream<void> get noteKeys => _arrivals.stream;

  @override
  Future<String> sealEntry(String entryId, Map<String, dynamic> fields) async => sealed(entryId, fields);

  @override
  Future<List<OpenedEntry>> openEntries(List<SealedEntry> entries) async {
    return [
      for (final entry in entries)
        switch (entry.content.split(':')) {
          ['sealed', final String id, final String body] when id == entry.id => ReadEntry(
            jsonDecode(utf8.decode(base64.decode(body).reversed.toList())) as Map<String, dynamic>,
          ),
          ['locked'] when unlocked => const ReadEntry({'k': 'value', 'f': 'bodyWeight', 'd': '2026-12-29', 'v': 60}),
          ['locked'] => const LockedEntry(),
          _ => const RefusedEntry(),
        },
    ];
  }

  @override
  Future<void> shareNoteKeys() async => shares++;

  @override
  Future<void> receive() async => receives++;
}
