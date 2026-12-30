part of '../api.dart';

/// Body entries and check-ins (heart-of-yours#910, heart-api#564): text only
/// the two people's devices open. The server keeps it, knows when it changed,
/// and never what it says.
mixin _BodyRoutes on Requests {
  /// The account's entries changed since [since], and those removed. Without
  /// [since], from the beginning. A cursor from before a database move is the
  /// [ServerRefusal] `stale_cursor`.
  Future<SealedEntryChanges> getSealedEntries({String? since, int? limit}) async {
    final (json, _) = await get(
      Router.sealedEntries,
      query: switch ({'since': ?since, 'limit': ?limit?.toString()}) {
        final Map<String, String> query when query.isNotEmpty => query,
        _ => null,
      },
    );
    return SealedEntryChanges.fromJson(json);
  }

  /// Writes [entry], a new one or what replaces it: the entry that stands.
  Future<SealedEntry> putSealedEntry(SealedEntry entry) async {
    final (json, _) = await put(
      Router.sealedEntry(entry.id),
      body: {'content': entry.content, 'updatedAt': entry.updatedAt.toUtc().toIso8601String()},
    );
    return SealedEntry.fromJson(json);
  }

  /// Removes the entry [id] as of [at]. Null once it is gone; the entry when a
  /// later change means it stands.
  Future<SealedEntry?> deleteSealedEntry(String id, {required DateTime at}) async {
    final (json, status) = await delete(Router.sealedEntry(id), query: {'at': at.toUtc().toIso8601String()});
    return switch ((status, json)) {
      (200, {'id': String()}) => SealedEntry.fromJson(json),
      _ => null,
    };
  }

  /// Every schedule the caller set or was given that stands.
  Future<CheckInSchedules> getCheckInSchedules() async {
    final (json, _) = await get(Router.checkInSchedules);
    return CheckInSchedules.fromJson(json);
  }

  /// Sets or changes the schedule of [schedule]'s connection, as its coach:
  /// the schedule that stands.
  Future<CheckInSchedule> putCheckInSchedule(CheckInSchedule schedule) async {
    final (json, _) = await put(
      Router.checkInSchedule(schedule.connectionId),
      body: {
        'every': schedule.every.value,
        'startsOn': schedule.toMap()['startsOn'],
        'content': schedule.content,
        'updatedAt': schedule.updatedAt.toUtc().toIso8601String(),
      },
    );
    return CheckInSchedule.fromJson(json);
  }

  /// Stops [connectionId]'s schedule as of [at]. Null once it is stopped; the
  /// schedule when a later change means it stands.
  Future<CheckInSchedule?> deleteCheckInSchedule(String connectionId, {required DateTime at}) async {
    final (json, status) = await delete(
      Router.checkInSchedule(connectionId),
      query: {'at': at.toUtc().toIso8601String()},
    );
    return switch ((status, json)) {
      (200, {'connectionId': String()}) => CheckInSchedule.fromJson(json),
      _ => null,
    };
  }

  /// Whether the client of [connectionId] is reminded when a check-in is due,
  /// as chosen at [at]: the schedule that stands. `404` while nothing is
  /// scheduled.
  Future<CheckInSchedule> putCheckInReminders(String connectionId, {required bool on, required DateTime at}) async {
    final (json, _) = await put(
      Router.checkInReminders(connectionId),
      body: {'on': on, 'at': at.toUtc().toIso8601String()},
    );
    return CheckInSchedule.fromJson(json);
  }

  /// Sends [checkIn], or corrects it, as the client: the one that stands.
  Future<CheckIn> putCheckIn(CheckIn checkIn) async {
    final (json, _) = await put(
      Router.checkIn(checkIn.id),
      body: {
        'connectionId': checkIn.connectionId,
        if (checkIn.toMap()['dueOn'] case final String dueOn) 'dueOn': dueOn,
        'content': checkIn.content,
        'updatedAt': checkIn.updatedAt.toUtc().toIso8601String(),
      },
    );
    return CheckIn.fromJson(json);
  }

  /// Takes back the check-in [id] as of [at]. Null once it is gone; the
  /// check-in when a later change means it stands.
  Future<CheckIn?> deleteCheckIn(String id, {required DateTime at}) async {
    final (json, status) = await delete(Router.checkIn(id), query: {'at': at.toUtc().toIso8601String()});
    return switch ((status, json)) {
      (200, {'id': String()}) => CheckIn.fromJson(json),
      _ => null,
    };
  }

  /// [connectionId]'s check-ins changed since [since], and those taken back.
  Future<CheckInChanges> getCheckIns(String connectionId, {String? since, int? limit}) async {
    final (json, _) = await get(
      Router.connectionCheckIns(connectionId),
      query: switch ({'since': ?since, 'limit': ?limit?.toString()}) {
        final Map<String, String> query when query.isNotEmpty => query,
        _ => null,
      },
    );
    return CheckInChanges.fromJson(json);
  }
}
