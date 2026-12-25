import 'dart:convert';

/// Where the last copy of a list only the server holds is kept (#918): a
/// coach's connections, roster and library, the account's push settings. A
/// cold start shows it at once, and the read behind it only refreshes. The
/// app adapts its `LocalDatabase` onto it.
abstract interface class LocalSnapshotService {
  /// [userId]'s last copy of [kind], as stored; null when there is none.
  Future<String?> getSnapshot(String userId, String kind);

  /// Keeps [json] as [userId]'s copy of [kind].
  Future<void> storeSnapshot(String userId, String kind, String json);

  /// Forgets every copy [userId] kept: the account was deleted.
  Future<void> forgetSnapshots(String userId);
}

/// One notifier's last copy, kept as a JSON list of what this build's models
/// write of themselves ([Model.toMap]) and read back through their own
/// parsing. A field a later build adds arrives with the next server read.
final class Snapshot {
  final LocalSnapshotService? _store;
  final String kind;
  final void Function(dynamic error, {dynamic stacktrace})? onError;

  const new(this._store, this.kind, {this.onError});

  /// The rows kept for [userId], each through [parse]; null with none. A
  /// copy that can't be read, or a row this build can't parse, is no copy:
  /// it is reported, and the server's read replaces it.
  Future<List<T>?> read<T>(String userId, T Function(Map<String, dynamic> row) parse) async {
    final store = _store;
    if (store == null) return null;
    try {
      return switch (jsonDecode(await store.getSnapshot(userId, kind) ?? 'null')) {
        final List<dynamic> rows => [for (final row in rows.whereType<Map<String, dynamic>>()) parse(row)],
        _ => null,
      };
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
      return null;
    }
  }

  /// Forgets every copy [userId] kept, of every kind.
  Future<void> forgetAll(String userId) async {
    try {
      await _store?.forgetSnapshots(userId);
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
    }
  }

  /// Keeps [rows] for [userId]. A failure costs only the next cold start.
  Future<void> keep(String userId, Iterable<Map<String, dynamic>> rows) async {
    final store = _store;
    if (store == null) return;
    try {
      await store.storeSnapshot(userId, kind, jsonEncode([...rows]));
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
    }
  }
}
