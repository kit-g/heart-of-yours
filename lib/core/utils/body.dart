import 'package:heart_api/heart_api.dart';
import 'package:heart_db/heart_db.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';

/// Presents [Api] as the [RemoteEntryService] [Body] wants (#910).
class RemoteEntries implements RemoteEntryService {
  final Api _api;

  const new(this._api);

  @override
  Future<SealedEntryChanges> getSealedEntries({String? since, int? limit}) {
    return _api.getSealedEntries(since: since, limit: limit);
  }

  @override
  Future<SealedEntry> putSealedEntry(SealedEntry entry) => _api.putSealedEntry(entry);

  @override
  Future<SealedEntry?> deleteSealedEntry(String id, {required DateTime at}) => _api.deleteSealedEntry(id, at: at);
}

/// Presents [LocalDatabase] as the [LocalEntryService] [Body] wants (#910):
/// ciphertext only, as the server keeps it.
class LocalEntries implements LocalEntryService {
  final LocalDatabase _db;

  const new(this._db);

  @override
  Future<List<StoredEntry>> getSealedEntries(String userId) => _db.getSealedEntries(userId);

  @override
  Future<void> storeSealedEntries(String userId, Iterable<StoredEntry> entries) {
    return _db.storeSealedEntries(userId, entries);
  }

  @override
  Future<void> takeSealedEntries(
    String userId, {
    required Iterable<SealedEntry> entries,
    required Iterable<({String id, DateTime deletedAt})> removed,
    required String? cursor,
  }) {
    return _db.takeSealedEntries(userId, entries: entries, removed: removed, cursor: cursor);
  }

  @override
  Future<String?> getSealedEntriesCursor(String userId) => _db.getSealedEntriesCursor(userId);

  @override
  Future<void> forgetSealedEntriesCursor(String userId) => _db.forgetSealedEntriesCursor(userId);

  @override
  Future<void> keepListedSealedEntries(String userId, Set<String> listed) {
    return _db.keepListedSealedEntries(userId, listed);
  }

  @override
  Future<void> deleteSealedEntry(String userId, String id) => _db.deleteSealedEntry(userId, id);
}
