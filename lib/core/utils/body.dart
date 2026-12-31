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

/// Presents [Api] as the [RemoteCheckInService] [CheckIns] wants (#910).
class RemoteCheckIns implements RemoteCheckInService {
  final Api _api;

  const new(this._api);

  @override
  Future<CheckInSchedules> getCheckInSchedules() => _api.getCheckInSchedules();

  @override
  Future<CheckInSchedule> putCheckInSchedule(CheckInSchedule schedule) => _api.putCheckInSchedule(schedule);

  @override
  Future<CheckInSchedule?> deleteCheckInSchedule(String connectionId, {required DateTime at}) {
    return _api.deleteCheckInSchedule(connectionId, at: at);
  }

  @override
  Future<CheckInSchedule> putCheckInReminders(String connectionId, {required bool on, required DateTime at}) {
    return _api.putCheckInReminders(connectionId, on: on, at: at);
  }

  @override
  Future<CheckIn> putCheckIn(CheckIn checkIn) => _api.putCheckIn(checkIn);

  @override
  Future<CheckIn?> deleteCheckIn(String id, {required DateTime at}) => _api.deleteCheckIn(id, at: at);

  @override
  Future<CheckInChanges> getCheckIns(String connectionId, {String? since, int? limit}) {
    return _api.getCheckIns(connectionId, since: since, limit: limit);
  }
}

/// Presents [LocalDatabase] as the [LocalCheckInService] [CheckIns] wants
/// (#910): ciphertext only.
class LocalCheckIns implements LocalCheckInService {
  final LocalDatabase _db;

  const new(this._db);

  @override
  Future<List<CheckInSchedule>> getCheckInSchedules(String userId) => _db.getCheckInSchedules(userId);

  @override
  Future<void> replaceCheckInSchedules(String userId, Iterable<CheckInSchedule> schedules) {
    return _db.replaceCheckInSchedules(userId, schedules);
  }

  @override
  Future<List<StoredCheckInItem>> getCheckIns(String userId) => _db.getCheckIns(userId);

  @override
  Future<void> storeCheckIns(String userId, Iterable<StoredCheckInItem> checkIns) {
    return _db.storeCheckIns(userId, checkIns);
  }

  @override
  Future<void> takeCheckIns(
    String userId,
    String connectionId, {
    required Iterable<CheckIn> checkIns,
    required Iterable<String> removed,
    String? cursor,
    Set<String> keep = const {},
  }) {
    return _db.takeCheckIns(userId, connectionId, checkIns: checkIns, removed: removed, cursor: cursor, keep: keep);
  }

  @override
  Future<String?> getCheckInsCursor(String userId, String connectionId) => _db.getCheckInsCursor(userId, connectionId);

  @override
  Future<void> restartCheckIns(String userId, String connectionId) => _db.restartCheckIns(userId, connectionId);

  @override
  Future<void> deleteCheckIn(String userId, String id) => _db.deleteCheckIn(userId, id);

  @override
  Future<Map<String, ({bool on, DateTime at})>> getOwedReminders(String userId) => _db.getOwedReminders(userId);

  @override
  Future<void> storeOwedReminders(String userId, Map<String, ({bool on, DateTime at})> owed) {
    return _db.storeOwedReminders(userId, owed);
  }

  @override
  Future<Map<String, ({bool on, DateTime at})>> getReminderChoices(String userId) => _db.getReminderChoices(userId);

  @override
  Future<void> storeReminderChoices(String userId, Map<String, ({bool on, DateTime at})> choices) {
    return _db.storeReminderChoices(userId, choices);
  }

  @override
  Future<List<Map<String, dynamic>>> getCheckInDrafts(String userId) => _db.getCheckInDrafts(userId);

  @override
  Future<void> storeCheckInDrafts(String userId, List<Map<String, dynamic>> drafts) {
    return _db.storeCheckInDrafts(userId, drafts);
  }

  @override
  Future<bool?> getRemindersAllowed(String userId) => _db.getRemindersAllowed(userId);

  @override
  Future<void> storeRemindersAllowed(String userId, bool allowed) => _db.storeRemindersAllowed(userId, allowed);

  @override
  Future<Map<String, Map<String, dynamic>>> getOpenedSchedules(String userId) => _db.getOpenedSchedules(userId);

  @override
  Future<void> storeOpenedSchedules(String userId, Map<String, Map<String, dynamic>> opened) {
    return _db.storeOpenedSchedules(userId, opened);
  }

  @override
  Future<DateTime?> getSchedulesReadOn(String userId) => _db.getSchedulesReadOn(userId);

  @override
  Future<void> storeSchedulesReadOn(String userId, DateTime on) => _db.storeSchedulesReadOn(userId, on);

  @override
  Future<Map<String, Map<String, dynamic>>> getOwedSchedules(String userId) => _db.getOwedSchedules(userId);

  @override
  Future<void> storeOwedSchedules(String userId, Map<String, Map<String, dynamic>> owed) {
    return _db.storeOwedSchedules(userId, owed);
  }
}
