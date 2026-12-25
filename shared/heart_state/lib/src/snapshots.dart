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
}

/// One notifier's last copy, read and kept as JSON lists of maps: what the
/// server sent, so a field a later build reads is kept too.
final class Snapshot {
  final LocalSnapshotService? _store;
  final String kind;
  final void Function(dynamic error, {dynamic stacktrace})? onError;

  const new(this._store, this.kind, {this.onError});

  /// The rows kept for [userId], or null with none, or none readable: a
  /// copy that can't be read is no copy, and the server's read replaces it.
  Future<List<Map<String, dynamic>>?> read(String userId) async {
    final store = _store;
    if (store == null) return null;
    try {
      return switch (jsonDecode(await store.getSnapshot(userId, kind) ?? 'null')) {
        final List<dynamic> rows => [for (final row in rows.whereType<Map<String, dynamic>>()) row],
        _ => null,
      };
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
      return null;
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
