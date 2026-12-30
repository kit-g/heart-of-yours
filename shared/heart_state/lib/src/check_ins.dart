import 'dart:async';

import 'package:heart_models/heart_models.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'body.dart';
import 'coaching.dart' show CoachingStatus;
import 'device_keys.dart';
import 'refusals.dart';
import 'remote.dart';

/// What the server does with check-ins (heart-of-yours#910, heart-api#564):
/// the app's view of its routes, which the app adapts `Api` onto.
abstract interface class RemoteCheckInService {
  Future<CheckInSchedules> getCheckInSchedules();

  Future<CheckInSchedule> putCheckInSchedule(CheckInSchedule schedule);

  Future<CheckInSchedule?> deleteCheckInSchedule(String connectionId, {required DateTime at});

  Future<CheckInSchedule> putCheckInReminders(String connectionId, {required bool on, required DateTime at});

  Future<CheckIn> putCheckIn(CheckIn checkIn);

  Future<CheckIn?> deleteCheckIn(String id, {required DateTime at});

  Future<CheckInChanges> getCheckIns(String connectionId, {String? since, int? limit});
}

/// One stored check-in: [pending] for one sent or taken back here that the
/// server hasn't taken, [deleted] for one taken back here.
typedef StoredCheckInItem = ({CheckIn checkIn, bool pending, bool deleted});

/// Where a device keeps schedules and check-ins: ciphertext only.
abstract interface class LocalCheckInService {
  Future<List<CheckInSchedule>> getCheckInSchedules(String userId);

  Future<void> replaceCheckInSchedules(String userId, Iterable<CheckInSchedule> schedules);

  Future<List<StoredCheckInItem>> getCheckIns(String userId);

  Future<void> storeCheckIns(String userId, Iterable<StoredCheckInItem> checkIns);

  Future<void> takeCheckIns(
    String userId,
    String connectionId, {
    required Iterable<CheckIn> checkIns,
    required Iterable<String> removed,
    required String? cursor,
    Set<String> keep,
  });

  Future<String?> getCheckInsCursor(String userId, String connectionId);

  Future<void> restartCheckIns(String userId, String connectionId);

  Future<void> deleteCheckIn(String userId, String id);
}

/// The two people of a connection and the thread their check-ins are sealed
/// in: what a check-in needs to be sealed or opened.
typedef CheckInPeers = ({String threadId, String coachId, String clientId, String? fingerprint});

/// What became of opening a sealed thing: its fields, or why not.
sealed class Sealed<T> {
  const new();
}

final class OpenedTo<T> extends Sealed<T> {
  final T value;

  const new(this.value);
}

/// Waiting for a key that may still come.
final class StillLocked<T> extends Sealed<T> {
  const new();
}

/// Never opens here.
final class NeverOpens<T> extends Sealed<T> {
  const new();
}

/// A schedule as the app shows it: what the coach asks for, once opened.
class CheckInRequest {
  final CheckInSchedule schedule;
  final Sealed<List<BodyField>> fields;

  /// Whether this account set it: the coach's side.
  final bool asCoach;

  const new({required this.schedule, required this.fields, required this.asCoach});

  String get connectionId => schedule.connectionId;

  /// The latest due date that has come and has nothing sent for it, by the
  /// device's own calendar: late once its day is over. Null when every date
  /// that came is answered.
  DateTime? openDue(DateTime today) {
    final day = DateTime(today.year, today.month, today.day);
    return schedule.due
        .where(
          (each) => each.checkInId == null && !DateTime(each.dueOn.year, each.dueOn.month, each.dueOn.day).isAfter(day),
        )
        .map((each) => each.dueOn)
        .firstOrNull;
  }

  /// The next date one is due, today or after, that nothing answers yet.
  DateTime? nextDue(DateTime today) {
    final day = DateTime(today.year, today.month, today.day);
    // one already answered, early or today, is not next
    bool answered(DateTime due) => schedule.due.any(
      (each) =>
          each.checkInId != null &&
          each.dueOn.year == due.year &&
          each.dueOn.month == due.month &&
          each.dueOn.day == due.day,
    );
    return schedule
        .dueDates(from: day, to: day.add(const Duration(days: 62)))
        .where((due) => !answered(due))
        .firstOrNull;
  }
}

/// What a check-in says: the values, and a note.
typedef CheckInValues = ({Map<BodyField, double> values, String? note});

/// A check-in as the app shows it.
class SentCheckIn {
  final CheckIn checkIn;

  /// The values and the note, once opened.
  final Sealed<CheckInValues> opened;

  /// Sent here, and not yet on the server.
  final bool pending;

  const new({required this.checkIn, required this.opened, required this.pending});

  String get id => checkIn.id;
}

/// Check-ins (heart-of-yours#910): a coach asks a client for their body
/// numbers on a schedule, and the client sends them. Both are sealed for the
/// two people's devices under their conversation's thread keys, so the server
/// stores text it can't open and knows only when one was due and when it came.
///
/// A client's check-in is written here first and owed, so one filled in
/// offline goes when the server can be reached; a coach's schedule is set on
/// the server, since it is the two of them agreeing on something.
///
/// Health data under `docs/2026-09-05.health-data.md`: [onError] is the
/// health reporter, and nothing here reaches analytics.
class CheckIns with ChangeNotifier implements SignOutStateSentry {
  final RemoteCheckInService _service;
  final LocalCheckInService _local;
  final CheckInCipher _cipher;
  final RemoteAccess _remote;

  /// The two people of a connection, as seen by the account [me].
  final Future<CheckInPeers?> Function(String connectionId, String me) _peersOf;

  /// The connections whose check-ins are read: every live one, whether or not
  /// a schedule stands, since one sent before a schedule stopped is still
  /// there.
  final Iterable<String> Function() _connections;
  final void Function(dynamic error, {dynamic stacktrace})? onError;
  final String Function() _newId;
  final DateTime Function() _now;

  /// The kinds sealed for two, so a check-in never opens as a schedule.
  static const scheduleKind = 'check_in_schedule';
  static const checkInKind = 'check_in';

  static const _page = 200;

  new({
    required this._service,
    required this._local,
    required this._cipher,
    required this._peersOf,
    required this._connections,
    RemoteAccess? remote,
    this.onError,
    String Function()? newId,
    DateTime Function()? now,
  }) : _remote = remote ?? RemoteAccess(),
       _newId = newId ?? uuidV7,
       _now = now ?? DateTime.now {
    _keys = _cipher.threadKeys.listen((_) => unawaited(_show()));
  }

  static CheckIns of(BuildContext context) => Provider.of<CheckIns>(context, listen: false);

  static CheckIns watch(BuildContext context) => Provider.of<CheckIns>(context, listen: true);

  late final StreamSubscription<String> _keys;

  String? _userId;

  String? get userId => _userId;

  set userId(String? value) {
    if (value == _userId) return;
    _forget();
    _userId = value;
  }

  CoachingStatus _status = .idle;

  CoachingStatus get status => _status;

  var _schedules = <String, CheckInSchedule>{};
  final _stored = <String, StoredCheckInItem>{};
  final _openedSchedules = <String, (String, Sealed<List<BodyField>>)>{};
  final _openedCheckIns = <String, (String, Sealed<CheckInValues>)>{};
  final _peers = <String, CheckInPeers>{};
  var _requests = <String, CheckInRequest>{};
  var _sent = <String, List<SentCheckIn>>{};

  Future<void>? _loading;
  Future<void>? _flushing;
  var _again = false;
  Future<void>? _turn;
  final _refused = <String>{};
  Set<String>? _touched;

  /// Every schedule this account set or was given, by connection.
  Iterable<CheckInRequest> get requests => _requests.values;

  /// The schedules this account was given: the client's side.
  Iterable<CheckInRequest> get given => requests.where((each) => !each.asCoach);

  CheckInRequest? requestOf(String connectionId) => _requests[connectionId];

  /// [connectionId]'s check-ins, newest first.
  List<SentCheckIn> sentOn(String connectionId) => _sent[connectionId] ?? const [];

  /// Reads what this device holds, then sends what waits and reads the server.
  Future<void> load() {
    if (_loading case final Future<void> running) return running;
    late final Future<void> loading;
    loading = _load().whenComplete(() {
      if (identical(_loading, loading)) _loading = null;
    });
    return _loading = loading;
  }

  Future<void> resume() async {
    if (_status != .idle) await load();
  }

  Future<void> _load() async {
    final userId = _userId;
    if (userId == null) return;
    await _loadHeld(userId);
    if (userId != _userId || !_remote.allowed) {
      if (userId == _userId) {
        _status = .loaded;
        notifyListeners();
      }
      return;
    }
    _status = .loading;
    final touched = _touched = {};
    notifyListeners();
    try {
      await flush();
      final read = await _service.getCheckInSchedules();
      await _inTurn(userId, () async {
        await _local.replaceCheckInSchedules(userId, read.schedules);
        if (userId == _userId) _schedules = {for (final each in read.schedules) each.connectionId: each};
      });
      final connections = {..._schedules.keys, ..._connections()};
      for (final connectionId in connections) {
        await _readFeed(userId, connectionId, touched);
        if (userId != _userId) return;
      }
      _status = .loaded;
    } catch (error, stacktrace) {
      if (userId != _userId) return;
      _status = .failed;
      onError?.call(error, stacktrace: stacktrace);
    } finally {
      if (identical(_touched, touched)) _touched = null;
    }
    await _show();
  }

  Future<void> _loadHeld(String userId) async {
    if (_stored.isNotEmpty || _schedules.isNotEmpty) return;
    try {
      final schedules = await _local.getCheckInSchedules(userId);
      final checkIns = await _local.getCheckIns(userId);
      if (userId != _userId) return;
      _schedules = {for (final each in schedules) each.connectionId: each};
      _stored
        ..clear()
        ..addAll({for (final each in checkIns) each.checkIn.id: each});
      await _show();
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
    }
  }

  Future<void> _readFeed(String userId, String connectionId, Set<String> touched) async {
    var cursor = await _local.getCheckInsCursor(userId, connectionId);
    while (true) {
      final CheckInChanges page;
      try {
        page = await _service.getCheckIns(connectionId, since: cursor, limit: _page);
      } on ServerRefusal catch (refusal) {
        if (refusal.code == 'stale_cursor' && cursor != null) {
          await _inTurn(userId, () => _local.restartCheckIns(userId, connectionId));
          cursor = null;
          continue;
        }
        // ended: a coach reads nothing any more, and drops their copies
        if (refusal.status == 403 || refusal.status == 404) {
          await _inTurn(userId, () async {
            await _local.restartCheckIns(userId, connectionId);
            if (userId != _userId) return;
            _stored.removeWhere((_, each) => each.checkIn.connectionId == connectionId && !each.pending);
          });
          return;
        }
        rethrow;
      }
      await _inTurn(userId, () async {
        await _local.takeCheckIns(
          userId,
          connectionId,
          checkIns: page.checkIns,
          removed: [for (final gone in page.deleted) gone.id],
          cursor: page.cursor ?? cursor,
          keep: touched,
        );
        final stored = await _local.getCheckIns(userId);
        if (userId != _userId) return;
        _stored
          ..clear()
          ..addAll({for (final each in stored) each.checkIn.id: each});
      });
      if (userId != _userId || !page.hasMore || page.cursor == null) return;
      cursor = page.cursor;
    }
  }

  Future<CheckInPeers?> _peersFor(String connectionId) async {
    if (_peers[connectionId] case final CheckInPeers peers) return peers;
    final me = _userId;
    if (me == null) return null;
    try {
      final peers = await _peersOf(connectionId, me);
      if (peers != null) _peers[connectionId] = peers;
      return peers;
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
      return null;
    }
  }

  /// Sends [values] and [note] to [connectionId]'s coach, for [dueOn] or for
  /// no date asked for. Kept here at once, sealed, and sent when it can be.
  /// Answers the check-in's id.
  Future<String> send(
    String connectionId, {
    DateTime? dueOn,
    required Map<BodyField, double> values,
    String? note,
    String? id,
  }) async {
    final userId = _userId;
    if (userId == null) throw StateError('no account');
    final peers = await _peersFor(connectionId) ?? (throw StateError('no thread'));
    final checkInId = id ?? _newId();
    final fields = _checkInFields(values, note);
    final content = await _cipher.sealForTwo(
      peers.threadId,
      itemId: checkInId,
      connectionId: connectionId,
      kind: checkInKind,
      fields: fields,
      lengths: SealedEntry.lengths,
    );
    final now = _now().toUtc();
    final checkIn = CheckIn(
      id: checkInId,
      connectionId: connectionId,
      clientId: userId,
      dueOn: dueOn ?? _stored[checkInId]?.checkIn.dueOn,
      content: content,
      sentAt: _stored[checkInId]?.checkIn.sentAt ?? now,
      updatedAt: now,
    );
    await _inTurn(userId, () async {
      final stored = (checkIn: checkIn, pending: true, deleted: false);
      await _local.storeCheckIns(userId, [stored]);
      if (userId != _userId) return;
      _stored[checkInId] = stored;
      _touched?.add(checkInId);
      _refused.remove(checkInId);
      _openedCheckIns[checkInId] = (content, OpenedTo<CheckInValues>((values: values, note: note)));
    });
    await _show();
    unawaited(flush());
    return checkInId;
  }

  static Map<String, dynamic> _checkInFields(Map<BodyField, double> values, String? note) {
    return {
      'v': [
        for (final MapEntry(key: field, :value) in values.entries) {...field.toFields(), 'v': value},
      ],
      if (note case final String note when note.trim().isNotEmpty) 'n': note.trim(),
    };
  }

  /// Takes back the check-in [id]: gone here at once, and from the coach's
  /// side when the server hears of it.
  Future<void> takeBack(String id) async {
    final userId = _userId;
    if (userId == null) return;
    await _inTurn(userId, () async {
      final stored = _stored[id];
      if (stored == null) return;
      final removing = (
        checkIn: CheckIn(
          id: id,
          connectionId: stored.checkIn.connectionId,
          clientId: stored.checkIn.clientId,
          dueOn: stored.checkIn.dueOn,
          content: stored.checkIn.content,
          sentAt: stored.checkIn.sentAt,
          updatedAt: _now().toUtc(),
        ),
        pending: true,
        deleted: true,
      );
      await _local.storeCheckIns(userId, [removing]);
      if (userId != _userId) return;
      _stored[id] = removing;
      _touched?.add(id);
    });
    await _show();
    unawaited(flush());
  }

  Future<void> flush() {
    if (_flushing case final Future<void> running) {
      _again = true;
      return running;
    }
    return _flushing = _flushAll().whenComplete(() => _flushing = null);
  }

  Future<void> _flushAll() async {
    do {
      _again = false;
      await _flushOnce();
    } while (_again);
  }

  Future<void> _flushOnce() async {
    final userId = _userId;
    if (userId == null || !_remote.allowed) return;
    final waiting = _stored.values.where((each) => each.pending && !_refused.contains(each.checkIn.id)).toList();
    for (final (:checkIn, pending: _, :deleted) in waiting) {
      try {
        switch (deleted) {
          case true:
            await _sendTakeBack(userId, checkIn);
          case false:
            // the coach's devices open it only with the key
            if (await _peersFor(checkIn.connectionId) case final CheckInPeers peers) {
              await _cipher.share(peers.threadId, userId: peers.coachId, fingerprint: peers.fingerprint);
            }
            await _sendOne(userId, checkIn);
        }
      } catch (error, stacktrace) {
        if (error is ServerRefusal && error.code == 'check_in_removed') {
          await _drop(userId, checkIn.id);
          continue;
        }
        final failure = _remote.failureOf(error);
        if (error is! ServerRefusal || !error.isThrottle) onError?.call(error, stacktrace: stacktrace);
        if (failure case .unanswered || .transient) break;
        _refused.add(checkIn.id);
      }
      if (userId != _userId) return;
    }
    await _show();
  }

  Future<void> _sendOne(String userId, CheckIn checkIn) async {
    final saved = await _service.putCheckIn(checkIn);
    await _inTurn(userId, () async {
      final current = _stored[checkIn.id];
      if (current == null || current.deleted || current.checkIn.content != checkIn.content) return;
      final sent = (checkIn: saved, pending: false, deleted: false);
      await _local.storeCheckIns(userId, [sent]);
      if (userId != _userId) return;
      _stored[checkIn.id] = sent;
      // the due date it answered is answered
      if (_schedules[checkIn.connectionId] case final CheckInSchedule schedule) {
        _schedules[checkIn.connectionId] = _answered(schedule, saved);
      }
    });
  }

  static CheckInSchedule _answered(CheckInSchedule schedule, CheckIn checkIn) {
    return CheckInSchedule(
      connectionId: schedule.connectionId,
      every: schedule.every,
      startsOn: schedule.startsOn,
      content: schedule.content,
      updatedAt: schedule.updatedAt,
      reminders: schedule.reminders,
      due: [
        for (final each in schedule.due)
          switch (checkIn.dueOn) {
            final DateTime day when each.checkInId == null && _sameDay(day, each.dueOn) => (
              dueOn: each.dueOn,
              checkInId: checkIn.id,
              sentAt: checkIn.sentAt,
            ),
            _ => each,
          },
      ],
    );
  }

  static bool _sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

  Future<void> _sendTakeBack(String userId, CheckIn checkIn) async {
    final CheckIn? stands;
    try {
      stands = await _service.deleteCheckIn(checkIn.id, at: checkIn.updatedAt);
    } catch (error) {
      if (!_remote.isGone(error)) rethrow;
      await _drop(userId, checkIn.id);
      return;
    }
    await _inTurn(userId, () async {
      if (_stored[checkIn.id] case (pending: _, deleted: true, checkIn: _)) {
        switch (stands) {
          case final CheckIn later:
            final kept = (checkIn: later, pending: false, deleted: false);
            await _local.storeCheckIns(userId, [kept]);
            if (userId == _userId) _stored[checkIn.id] = kept;
          case null:
            await _local.deleteCheckIn(userId, checkIn.id);
            if (userId == _userId) _stored.remove(checkIn.id);
        }
      }
    });
  }

  Future<void> _drop(String userId, String id) {
    return _inTurn(userId, () async {
      await _local.deleteCheckIn(userId, id);
      if (userId == _userId) _stored.remove(id);
    });
  }

  /// Sets [connectionId]'s schedule, as its coach: how often, from when, and
  /// which fields it asks for. On the server before it is shown.
  Future<void> setSchedule(
    String connectionId, {
    required CheckInCadence every,
    required DateTime startsOn,
    required List<BodyField> fields,
  }) async {
    final userId = _userId;
    if (userId == null) throw StateError('no account');
    final peers = await _peersFor(connectionId) ?? (throw StateError('no thread'));
    final content = await _cipher.sealForTwo(
      peers.threadId,
      itemId: connectionId,
      connectionId: connectionId,
      kind: scheduleKind,
      fields: {
        'f': [for (final field in fields) field.toFields()],
      },
      lengths: CheckInSchedule.lengths,
    );
    // the client's devices open it only with the key
    await _cipher.share(peers.threadId, userId: peers.clientId, fingerprint: peers.fingerprint);
    final saved = await _service.putCheckInSchedule(
      CheckInSchedule(
        connectionId: connectionId,
        every: every,
        startsOn: startsOn,
        content: content,
        updatedAt: _now().toUtc(),
      ),
    );
    if (userId != _userId) return;
    _schedules[connectionId] = saved;
    _openedSchedules[connectionId] = (saved.content, OpenedTo(fields));
    await _inTurn(userId, () => _local.replaceCheckInSchedules(userId, _schedules.values));
    await _show();
  }

  /// Stops [connectionId]'s schedule, as its coach. What was sent stays.
  Future<void> stopSchedule(String connectionId) async {
    final userId = _userId;
    if (userId == null) return;
    final stands = await _service.deleteCheckInSchedule(connectionId, at: _now().toUtc());
    if (userId != _userId) return;
    switch (stands) {
      case final CheckInSchedule later:
        _schedules[connectionId] = later;
      case null:
        _schedules.remove(connectionId);
    }
    await _inTurn(userId, () => _local.replaceCheckInSchedules(userId, _schedules.values));
    await _show();
  }

  /// Whether this client is reminded when [connectionId]'s check-in is due.
  Future<void> setReminders(String connectionId, {required bool on}) async {
    final userId = _userId;
    if (userId == null) return;
    final saved = await _service.putCheckInReminders(connectionId, on: on, at: _now().toUtc());
    if (userId != _userId) return;
    _schedules[connectionId] = saved;
    await _inTurn(userId, () => _local.replaceCheckInSchedules(userId, _schedules.values));
    await _show();
  }

  /// Turns reminders off for every schedule given: Body went off, and a
  /// reminder of something the app no longer shows would be a nag.
  Future<void> remindersOff() async {
    for (final request in given.where((each) => each.schedule.reminders ?? false).toList()) {
      try {
        await setReminders(request.connectionId, on: false);
      } catch (error, stacktrace) {
        onError?.call(error, stacktrace: stacktrace);
      }
    }
  }

  Future<void> _show() async {
    final userId = _userId;
    if (userId == null) return;
    // the schedules
    for (final schedule in _schedules.values) {
      if (_openedSchedules[schedule.connectionId]?.$1 == schedule.content) continue;
      final peers = await _peersFor(schedule.connectionId);
      if (peers == null) continue;
      try {
        final [opened] = await _cipher.openForTwo(peers.threadId, scheduleKind, [
          (
            id: schedule.connectionId,
            connectionId: schedule.connectionId,
            senderId: peers.coachId,
            content: schedule.content,
          ),
        ]);
        if (userId != _userId) return;
        final read = switch (opened) {
          ReadEntry(:final fields) => OpenedTo<List<BodyField>>(_fieldsOf(fields['f'])),
          LockedEntry() => const StillLocked<List<BodyField>>(),
          RefusedEntry() => const NeverOpens<List<BodyField>>(),
        };
        if (read is! StillLocked) _openedSchedules[schedule.connectionId] = (schedule.content, read);
        if (read is StillLocked) await _ask(peers, schedule.connectionId, peers.coachId, schedule.content);
      } catch (error, stacktrace) {
        onError?.call(error, stacktrace: stacktrace);
      }
    }
    // the check-ins
    final kept = _stored.values.where((each) => !each.deleted).toList();
    for (final (:checkIn, pending: _, deleted: _) in kept) {
      if (_openedCheckIns[checkIn.id]?.$1 == checkIn.content) continue;
      final peers = await _peersFor(checkIn.connectionId);
      if (peers == null) continue;
      try {
        final [opened] = await _cipher.openForTwo(peers.threadId, checkInKind, [
          (id: checkIn.id, connectionId: checkIn.connectionId, senderId: checkIn.clientId, content: checkIn.content),
        ]);
        if (userId != _userId) return;
        final read = switch (opened) {
          ReadEntry(:final fields) => OpenedTo<CheckInValues>((
            values: {
              for (final each in _listOf(fields['v']))
                if ((BodyField.parse(each), each['v']) case (final BodyField field, final num value))
                  field: value.toDouble(),
            },
            note: fields['n'] as String?,
          )),
          LockedEntry() => const StillLocked<CheckInValues>(),
          RefusedEntry() => const NeverOpens<CheckInValues>(),
        };
        if (read is! StillLocked) _openedCheckIns[checkIn.id] = (checkIn.content, read);
        if (read is StillLocked) await _ask(peers, checkIn.id, checkIn.clientId, checkIn.content);
      } catch (error, stacktrace) {
        onError?.call(error, stacktrace: stacktrace);
      }
    }
    if (userId != _userId) return;
    _requests = {
      for (final schedule in _schedules.values)
        schedule.connectionId: CheckInRequest(
          schedule: schedule,
          fields: switch (_openedSchedules[schedule.connectionId]) {
            (final String content, final Sealed<List<BodyField>> opened) when content == schedule.content => opened,
            _ => const StillLocked(),
          },
          asCoach: _peers[schedule.connectionId]?.coachId == userId,
        ),
    };
    final sent = <String, List<SentCheckIn>>{};
    for (final (:checkIn, :pending, deleted: _) in kept) {
      (sent[checkIn.connectionId] ??= []).add(
        SentCheckIn(
          checkIn: checkIn,
          pending: pending,
          opened: switch (_openedCheckIns[checkIn.id]) {
            (final String content, final opened) when content == checkIn.content => opened,
            _ => const StillLocked(),
          },
        ),
      );
    }
    for (final list in sent.values) {
      list.sort((a, b) => b.checkIn.sentAt.compareTo(a.checkIn.sentAt));
    }
    _sent = sent;
    notifyListeners();
  }

  final _askedFor = <String>{};

  Future<void> _ask(CheckInPeers peers, String id, String senderId, String content) async {
    if (!_askedFor.add(id) || !_remote.allowed) return;
    await _cipher.askForTwo(peers.threadId, [
      (id: id, connectionId: '', senderId: senderId, content: content),
    ], fingerprint: peers.fingerprint);
  }

  static List<Map<String, dynamic>> _listOf(Object? list) {
    return switch (list) {
      final List list => [
        for (final each in list)
          if (each is Map) each.cast<String, dynamic>(),
      ],
      _ => const [],
    };
  }

  static List<BodyField> _fieldsOf(Object? list) => [..._listOf(list).map(BodyField.parse).nonNulls];

  Future<void> _inTurn(String userId, Future<void> Function() step) {
    final turn = (_turn ?? Future<void>.value()).then((_) async {
      if (userId == _userId) await step();
    });
    _turn = turn.then((_) {}, onError: (_) {});
    return turn;
  }

  void _forget() {
    _schedules = {};
    _stored.clear();
    _openedSchedules.clear();
    _openedCheckIns.clear();
    _peers.clear();
    _requests = {};
    _sent = {};
    _refused.clear();
    _askedFor.clear();
    _loading = null;
    _touched = null;
    _status = .idle;
  }

  @override
  void onSignOut() {
    _forget();
    _userId = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _keys.cancel();
    _forget();
    super.dispose();
  }
}
