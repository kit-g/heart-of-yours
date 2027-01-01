import 'dart:async';
import 'dart:convert';

import 'package:heart_models/heart_models.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'body.dart';
import 'coaching.dart' show CoachingStatus;
import 'device_keys.dart';
import 'remote.dart';
import 'sync_worker.dart';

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
    String? cursor,
    Set<String> keep,
  });

  Future<String?> getCheckInsCursor(String userId, String connectionId);

  Future<void> restartCheckIns(String userId, String connectionId);

  Future<void> deleteCheckIn(String userId, String id);

  /// The reminder choices made here and not yet on the server, by connection.
  Future<Map<String, ({bool on, DateTime at})>> getOwedReminders(String userId);

  Future<void> storeOwedReminders(String userId, Map<String, ({bool on, DateTime at})> owed);

  /// Whether this client wants reminders, by connection: the choice itself.
  Future<Map<String, ({bool on, DateTime at})>> getReminderChoices(String userId);

  Future<void> storeReminderChoices(String userId, Map<String, ({bool on, DateTime at})> choices);

  /// Check-ins filled in here and not yet sealed, as written.
  Future<List<Map<String, dynamic>>> getCheckInDrafts(String userId);

  Future<void> storeCheckInDrafts(String userId, List<Map<String, dynamic>> drafts);

  /// What each schedule asked for, as last opened here, by connection: the
  /// field names and the content they were read from, so a schedule opens
  /// again offline.
  Future<Map<String, Map<String, dynamic>>> getOpenedSchedules(String userId);

  Future<void> storeOpenedSchedules(String userId, Map<String, Map<String, dynamic>> opened);

  /// A coach's schedule changes made here and not yet on the server, by
  /// connection: a schedule to put, or a stop, each with the copy it
  /// replaced, as the server had it.
  Future<Map<String, Map<String, dynamic>>> getOwedSchedules(String userId);

  /// The day the schedules were last read from the server here, kept so an
  /// offline launch knows which dates fell in a pause.
  Future<DateTime?> getSchedulesReadOn(String userId);

  Future<void> storeSchedulesReadOn(String userId, DateTime on);

  Future<void> storeOwedSchedules(String userId, Map<String, Map<String, dynamic>> owed);

  /// Whether this device last let the server remind: Body and Your coach both
  /// on here. Null on a device where they never were.
  Future<bool?> getRemindersAllowed(String userId);

  Future<void> storeRemindersAllowed(String userId, bool allowed);
}

/// The two people of a connection and the thread their check-ins are sealed
/// in: what a check-in needs to be sealed or opened.
typedef CheckInPeers = ({String threadId, String coachId, String clientId, String? fingerprint});

/// Who is the coach and who the client on a connection, from what the device
/// holds: no thread, no network.
typedef CheckInSide = ({String coachId, String clientId, String? fingerprint});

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

  /// Whether this account set it: the coach's side. Null while the device
  /// doesn't know whose side it is on.
  final bool? asCoach;

  /// The dates a check-in held here answers, early ones among them: the
  /// schedule's own list has only the dates that came, and the server's copy
  /// knows nothing of one not yet sent.
  final Set<DateTime> answered;

  /// Whether the thread it is sealed in is out of this device's reach for
  /// now: never read here, and offline. Not a key that is missing.
  final bool unreached;

  /// Whether [fields] are an older copy, shown while a newer one, changed
  /// elsewhere, is still being opened: to read, never to change from, or the
  /// old fields would go back over the change.
  final bool stale;

  /// Whether the connection is paused now: nothing is due meanwhile.
  final bool paused;

  /// The day the server's list of [schedule]'s dates was last read: a date
  /// that came by then and is not on it fell in a pause.
  final DateTime? readOn;

  const new({
    required this.schedule,
    required this.fields,
    this.asCoach,
    this.answered = const {},
    this.unreached = false,
    this.stale = false,
    this.readOn,
    this.paused = false,
  });

  String get connectionId => schedule.connectionId;

  bool _answeredHere(DateTime due) => answered.contains(DateTime(due.year, due.month, due.day));

  /// The days answered: here, early ones among them, and as the server last
  /// said.
  Set<DateTime> get _answeredDays => {
    ...answered,
    for (final each in schedule.due)
      if (each.checkInId != null) DateTime(each.dueOn.year, each.dueOn.month, each.dueOn.day),
  };

  /// The latest due date that has come and has nothing sent for it, by the
  /// device's own calendar: late once its day is over. Only a date after the
  /// latest one answered is open: an older one missed is past, and nothing is
  /// filed against it. The dates come from the schedule itself, so one that
  /// came since the last read is open offline too; the server's list says
  /// only which were answered, and, by leaving it out, which fell in a pause.
  /// Null when nothing is open.
  DateTime? openDue(DateTime today) {
    if (paused) return null;
    final day = DateTime(today.year, today.month, today.day);
    final answeredDays = _answeredDays;
    final known = {for (final each in schedule.due) DateTime(each.dueOn.year, each.dueOn.month, each.dueOn.day)};
    // the span the server's list covers: a date in it that the list leaves
    // out fell in a pause
    final (oldest, newest) = (known.fold<DateTime?>(null, _earlier), known.fold<DateTime?>(null, _later));
    final from = switch (answeredDays.fold<DateTime?>(null, _later)) {
      final DateTime last => last.add(const Duration(days: 1)),
      null => schedule.startsOn,
    };
    final read = switch (readOn) {
      final DateTime on => DateTime(on.year, on.month, on.day),
      null => null,
    };
    // a date the list leaves out, inside its span or up to the day it was
    // read, fell in a pause: only one that came since is open
    bool inPause(DateTime due) {
      if (known.contains(due)) return false;
      final inSpan = switch ((oldest, newest)) {
        (final DateTime oldest, final DateTime newest) => !due.isBefore(oldest) && !due.isAfter(newest),
        _ => false,
      };
      return inSpan || (read != null && !due.isAfter(read));
    }

    return schedule
        .dueDates(from: from, to: day)
        .where((due) => !answeredDays.contains(due) && !inPause(due))
        .lastOrNull;
  }

  static DateTime? _earlier(DateTime? a, DateTime b) => a == null || b.isBefore(a) ? b : a;

  static DateTime? _later(DateTime? a, DateTime b) => a == null || b.isAfter(a) ? b : a;

  /// The next date one is due, today or after, that nothing answers yet.
  DateTime? nextDue(DateTime today) {
    if (paused) return null;
    final day = DateTime(today.year, today.month, today.day);
    // one already answered, early or today, is not next
    bool answered(DateTime due) =>
        _answeredHere(due) ||
        schedule.due.any(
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

  /// Refused by the server, or held back: it waits for a try again or a take
  /// back, and the coach hasn't got it.
  final bool refused;

  /// Taken back here, and not yet on the server: shown only once refused,
  /// since the coach still has it.
  final bool removing;

  const new({
    required this.checkIn,
    required this.opened,
    required this.pending,
    this.refused = false,
    this.removing = false,
  });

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

  /// The two people of a connection, as seen by the account [me], from what
  /// the device holds; null while it doesn't know the connection.
  final CheckInSide? Function(String connectionId, String me) _sideOf;

  /// The thread a connection's check-ins are sealed in: the device's own copy
  /// when it has one, the server's otherwise.
  final Future<String> Function(String connectionId) _threadOf;

  /// The thread as this device holds it, if it does: no network, ever. What
  /// showing reads.
  final String? Function(String connectionId)? _heldThreadOf;

  /// The connections whose check-ins are read: every live one, whether or not
  /// a schedule stands, since one sent before a schedule stopped is still
  /// there.
  final Iterable<String> Function() _connections;

  /// Whether a connection is paused now, as the device holds it: no date
  /// comes due meanwhile.
  final bool Function(String connectionId)? _pausedOf;
  final void Function(dynamic error, {dynamic stacktrace})? onError;
  final String Function() _newId;
  final DateTime Function() _now;

  /// The kinds sealed for two, so a check-in never opens as a schedule.
  static const _scheduleKind = 'check_in_schedule';
  static const _checkInKind = 'check_in';

  static const _page = 200;

  new({
    required this._service,
    required this._local,
    required this._cipher,
    required this._sideOf,
    required this._threadOf,
    this._heldThreadOf,
    required this._connections,
    this._pausedOf,
    RemoteAccess? remote,
    this.onError,
    String Function()? newId,
    DateTime Function()? now,
    this._sides,
    Listenable? keys,
    Duration? deadline,
    this._elapsed,
  }) : _remote = remote ?? RemoteAccess(),
       _keysRunning = keys,
       _deadline = deadline ?? SyncWorker.defaultDeadline,
       _newId = newId ?? uuidV7,
       _now = now ?? DateTime.now {
    // a key arriving opens what showed locked, and lets go what waited for it
    _keys = _cipher.threadKeys.listen((_) {
      _guarded(_show());
      _written();
    });
    _sides?.addListener(_sidesChanged);
    _ran = _cipher.keysRunning;
    _keysRunning?.addListener(_keysChanged);
  }

  /// What says whose side a connection is on: the connections, read after a
  /// launch has shown what is held. Once they come, a schedule whose side was
  /// unknown is the coach's or given.
  final Listenable? _sides;

  void _sidesChanged() {
    final userId = _userId;
    if (userId == null || _schedules.isEmpty) return;
    // a schedule whose side is now known may be one to owe reminders of
    _guarded(
      _show().then((_) async {
        if (_allowed == null) return;
        await _settleAllowed(userId);
        // queued, as owed, not fresh: news of the connections is no news of
        // the server, so nothing backed off goes before its time
        _oweJobs();
      }),
    );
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
    _session++;
    // nothing of the new session's stores is known yet: a write before
    // they are read reads each first, and writes over nothing it doesn't know
    if (value != null) _unread.addAll(_stores);
    // told whether the server may remind before the account was: settled now
    if (value != null && _allowed != null) _settleHeld(value);
  }

  /// The stores written whole: each read before this session writes it.
  static const _stores = ['schedules', 'owed', 'choices', 'drafts', 'allowed', 'owedSchedules'];

  /// Which session this is: a new one with every sign-in and sign-out, the
  /// same account's again among them.
  int get session => _session;
  var _session = 0;

  CoachingStatus _status = .idle;

  CoachingStatus get status => _status;

  /// The fields of a coach's own that their schedules ask for, by name: kept
  /// with the coaching, in each schedule, so every device of the coach's that
  /// opens one has them to ask for again.
  ///
  /// And those what a client sent carries: a field outlives the schedule that
  /// asked for it, and its history stays one.
  List<CustomField> get ownFields {
    final userId = _userId;
    final own = <String, CustomField>{
      for (final request in _requests.values)
        if ((request.asCoach, request.fields) case (true, OpenedTo(value: final fields)))
          for (final field in fields.whereType<CustomField>()) field.id: field,
      for (final MapEntry(key: connectionId, value: sent) in _sent.entries)
        if (_sideFor(connectionId)?.coachId == userId)
          for (final each in sent)
            if (each.opened case OpenedTo(value: (:final values, note: _)))
              for (final field in values.keys.whereType<CustomField>()) field.id: field,
    };
    return [...own.values]..sort((a, b) => a.name.compareTo(b.name));
  }

  /// A field of a coach's own, such as "steps a day": asked for once a
  /// schedule that has it is saved. A name the coach already has is that
  /// field again, so its history stays one.
  ///
  /// [among] are the fields an editor holds that no schedule has yet.
  CustomField newField(String name, {String? unit, Iterable<CustomField> among = const []}) {
    final named = name.trim().toLowerCase();
    return [...among, ...ownFields].where((each) => each.name.trim().toLowerCase() == named).firstOrNull ??
        CustomField(id: _newId(), name: name, unit: unit);
  }

  /// Whether a read of the server ever ended here this session: a read again
  /// shows what the last one said meanwhile, not a spinner.
  bool get hasRead => _hasRead;
  var _hasRead = false;

  /// What [field] was in the check-in sent on [connectionId] before
  /// [checkInId] that has it: how it moved, field by field.
  double? movedFrom(String connectionId, String checkInId, BodyField field) {
    final sent = sentOn(connectionId);
    final index = sent.indexWhere((each) => each.id == checkInId);
    if (index < 0) return null;
    return sent
        .skip(index + 1)
        .map((each) => each.opened)
        .whereType<OpenedTo<CheckInValues>>()
        .map((each) => each.value.values[field])
        .nonNulls
        .firstOrNull;
  }

  var _schedules = <String, CheckInSchedule>{};
  final _stored = <String, StoredCheckInItem>{};
  final _openedSchedules = <String, (String, Sealed<List<BodyField>>)>{};
  final _openedCheckIns = <String, (String, Sealed<CheckInValues>)>{};
  final _threads = <String, String>{};
  var _reminders = <String, ({bool on, DateTime at})>{};

  /// The client's own choice of reminders, by connection: kept here whatever
  /// the server was last told, so switching Body or Your coach off and on
  /// finds it as it was.
  var _choices = <String, ({bool on, DateTime at})>{};

  /// The stores this device failed to read this session: never written over
  /// with what this session doesn't know of them.
  final _unread = <String>{};

  /// What this session removed from each store, by key: a store read again
  /// after a failed read never brings one back.
  final _gone = <String, Set<String>>{};

  /// Removes [key] from [store]'s copy here, and remembers it went.
  void _forgetHere(String store, String key) {
    switch (store) {
      case 'owed':
        _reminders.remove(key);
      case 'drafts':
        _drafts.remove(key);
      case 'owedSchedules':
        _owedSchedules.remove(key);
      case 'schedules':
        _schedules.remove(key);
    }
    (_gone[store] ??= {}).add(key);
  }

  /// Check-ins filled in here that couldn't be sealed yet: no thread or no
  /// keys on this device so far. Sealed and sent once there are.
  var _drafts = <String, _Draft>{};

  /// A coach's schedule changes made here and not yet on the server, by
  /// connection: the schedule to put, or a stop, with the copy each
  /// replaced, as the server had it, for a refusal to put back.
  var _owedSchedules = <String, _OwedSchedule>{};

  /// The schedules whose change the server refused, by connection, as each
  /// refusal lands: what the app says to the coach then, once.
  Stream<String> get scheduleRefusals => _scheduleRefusals.stream;
  final _scheduleRefusals = StreamController<String>.broadcast();

  /// Whether [connectionId]'s schedule, as shown, waits to reach the server.
  bool scheduleOwed(String connectionId) => _owedSchedules.containsKey(connectionId);

  bool? _allowed;

  /// Whether a client's check-ins may be opened and sent here: Body on. Off,
  /// they stay as they are, sealed and owed, and a coach's side reads on.
  bool get valuesAllowed => _valuesAllowed;
  var _valuesAllowed = true;

  /// Whether a coach's side runs here: Coach people on. Off, no client's
  /// feed is read and no schedule sealed again; what is held stays.
  var coachesAllowed = true;

  set valuesAllowed(bool value) {
    if (value == _valuesAllowed) return;
    _valuesAllowed = value;
    // on again: what waited for it goes
    if (value) _written();
  }

  /// Whether the server may remind this client at all: Body and Your coach
  /// both on. Off, every reminder goes off on the server, owed until it
  /// lands; on again, each goes back to the client's choice. Null until the
  /// app says.
  set remindersAllowed(bool value) {
    if (value == _allowed) return;
    _allowed = value;
    final userId = _userId;
    if (userId == null) return;
    _settleHeld(userId);
  }

  /// What may be reminded of is known for [userId]: every schedule held
  /// here, whether or not anything read them this launch, settled against
  /// it, and every reminder owed starting over.
  void _settleHeld(String userId) {
    _guarded(
      _loadHeld(userId)
          .then((_) => _show())
          .then((_) => _settleAllowed(userId))
          .then((_) => _written(fresh: {for (final connectionId in _reminders.keys) 'remind:$connectionId'})),
    );
  }

  /// What this device last let the server do, as kept here.
  bool? _allowedHere;

  /// Owes the server what [remindersAllowed] says against what this device
  /// last said: a real switch here owes off too, stamped as the choice it stands
  /// against, never now; a device
  /// where Body never ran says nothing of the account's reminders, off least
  /// of all.
  Future<void> _settleAllowed(String userId) async {
    final allowed = _allowed;
    if (allowed == null) return;
    final switched = _allowedHere != null && _allowedHere != allowed;
    await _oweAll(userId, offToo: switched);
    // kept as said only once it was owed for every schedule held: one whose
    // side is still unknown waits for the next settling
    final all = _schedules.keys.every((each) => _sideFor(each) != null);
    if (all && _allowedHere != allowed && await _read(userId, 'allowed')) {
      _allowedHere = allowed;
      await _local.storeRemindersAllowed(userId, allowed);
    }
  }

  /// Runs [work] unawaited, its failure reported, never escaping.
  void _guarded(Future<void> work) {
    unawaited(work.catchError((Object error, StackTrace stacktrace) => onError?.call(error, stacktrace: stacktrace)));
  }

  /// Owes the server every given schedule's reminders as they should stand:
  /// kept only when that changed anything.
  Future<void> _oweAll(String userId, {bool offToo = false}) {
    return _inTurn(userId, () async {
      final before = {..._reminders};
      for (final request in given.toList()) {
        _owe(request.connectionId, offToo: offToo);
      }
      final same =
          before.length == _reminders.length && before.entries.every((each) => _reminders[each.key] == each.value);
      if (!same) await _saveOwed(userId);
    });
  }

  /// Writes a store only once this session has read it, again if the first
  /// read failed: never what this session doesn't know of it over what is on
  /// disk.
  Future<bool> _read(String userId, String store) async {
    if (!_unread.contains(store)) return true;
    try {
      switch (store) {
        case 'choices':
          _choices = {...await _local.getReminderChoices(userId), ..._choices};
        case 'owed':
          _reminders = {
            for (final MapEntry(:key, :value) in (await _local.getOwedReminders(userId)).entries)
              if (!(_gone['owed']?.contains(key) ?? false)) key: value,
            ..._reminders,
          };
        case 'schedules':
          _schedules = {
            for (final each in await _local.getCheckInSchedules(userId))
              if (!(_gone['schedules']?.contains(each.connectionId) ?? false)) each.connectionId: each,
            ..._schedules,
          };
        case 'allowed':
          _allowedHere ??= await _local.getRemindersAllowed(userId);
        case 'drafts':
          _drafts = {
            for (final each in (await _local.getCheckInDrafts(userId)).map(_Draft.parse).nonNulls)
              if (!(_gone['drafts']?.contains(each.id) ?? false)) each.id: each,
            ..._drafts,
          };
        case 'owedSchedules':
          _owedSchedules = {
            for (final MapEntry(:key, :value) in (await _local.getOwedSchedules(userId)).entries)
              if (_OwedSchedule.parse(value) case final _OwedSchedule owed
                  when !(_gone['owedSchedules']?.contains(key) ?? false))
                key: owed,
            ..._owedSchedules,
          };
      }
      _unread.remove(store);
      return true;
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
      return false;
    }
  }

  Future<void> _saveChoices(String userId) async {
    if (await _read(userId, 'choices')) await _local.storeReminderChoices(userId, _choices);
  }

  Future<void> _saveOwed(String userId) async {
    if (await _read(userId, 'owed')) await _local.storeOwedReminders(userId, _reminders);
  }

  Future<void> _saveSchedules(String userId) async {
    if (await _read(userId, 'schedules')) await _local.replaceCheckInSchedules(userId, _schedules.values);
  }

  Future<void> _saveOwedSchedules(String userId) async {
    if (await _read(userId, 'owedSchedules')) {
      await _local.storeOwedSchedules(userId, {
        for (final MapEntry(:key, :value) in _owedSchedules.entries) key: value.toFields(),
      });
    }
  }

  Future<void> _saveDrafts(String userId) async {
    if (await _read(userId, 'drafts')) {
      await _local.storeCheckInDrafts(userId, [for (final each in _drafts.values) each.toFields()]);
    }
  }

  /// Whether this client chose to be reminded of [connectionId]'s check-ins.
  bool remindsOf(String connectionId) => _choices[connectionId]?.on ?? _schedules[connectionId]?.reminders ?? false;

  /// Owes the server [connectionId]'s reminders as they should stand, unless
  /// it already has them so.
  ///
  /// It goes with when the choice was made, whatever made it owed now: the
  /// server keeps the newest choice, and Body or Your coach going off here
  /// is no choice to outweigh one another device made since.
  void _owe(String connectionId, {bool offToo = false}) {
    final allowed = _allowed;
    if (allowed == null) return;
    // off is owed only for a switch, or a choice, made here just now: never
    // because this device doesn't run what reminds
    if (!allowed && !offToo) return;
    final on = allowed && remindsOf(connectionId);
    if (_reminders[connectionId] == null && (_schedules[connectionId]?.reminders ?? false) == on) return;
    // stamped with when the choice was made, never now, off for Body or Your
    // coach included: what the server keeps is the newest choice, and a
    // device's switch going off never outweighs a choice another device made
    // since (a device with none stamps the oldest time there is)
    final at = _choices[connectionId]?.at ?? DateTime.utc(2000);
    _reminders[connectionId] = (on: on, at: at);
  }

  /// Whether a read of the server is on its way and hasn't opened all it
  /// brought yet: until it has, a schedule changed elsewhere shows as last
  /// opened, never as unopened.
  var _reading = false;

  var _requests = <String, CheckInRequest>{};
  var _sent = <String, List<SentCheckIn>>{};

  Future<void>? _loading;

  /// Every server call of check-ins, one at a time (#917): see
  /// docs/2026-12-29.body.md, "Check-ins on the wire".
  late final _worker = SyncWorker(
    deadline: _deadline,
    clock: _elapsed,
    onError: (error, {stacktrace}) => onError?.call(error, stacktrace: stacktrace),
  );

  /// How long a job of the worker may take ([SyncWorker.deadline]), and the
  /// worker's clock for its backoffs, when a test says.
  final Duration _deadline;
  final Duration Function()? _elapsed;

  /// The device's keys, which start after a cold launch: once they run, what
  /// showed locked is shown again, its key asked for, and what waited on them
  /// goes.
  final Listenable? _keysRunning;
  late bool _ran;

  void _keysChanged() {
    final runs = _cipher.keysRunning;
    final started = runs && !_ran;
    _ran = runs;
    if (!started || _userId == null) return;
    _guarded(_show());
    _written();
  }

  /// The device's own stores, one write after another: a job's answer and a
  /// write made here never interleave on disk. No server call runs in one.
  Future<void>? _turn;
  final _refused = <String>{};

  /// Whether the last read of the schedules failed.
  var _schedulesFailed = false;

  /// When the schedules were last read from the server, this session.
  DateTime? _readOn;

  /// Every schedule this account set or was given, by connection.
  Iterable<CheckInRequest> get requests => _requests.values;

  /// The schedules this account was given: the client's side. One whose side
  /// isn't known yet is neither.
  Iterable<CheckInRequest> get given => requests.where((each) => each.asCoach == false);

  CheckInRequest? requestOf(String connectionId) => _requests[connectionId];

  /// [connectionId]'s check-ins, newest first.
  List<SentCheckIn> sentOn(String connectionId) => _sent[connectionId] ?? const [];

  /// Reads what this device holds, then sends what waits and reads the
  /// server. [again] when there is news since a read already on its way may
  /// have passed it: another read follows that one.
  ///
  /// Never throws: what fails is reported, through [onError], as health data.
  Future<void> load({bool again = false}) {
    // a load on its way answers one asked for now; an again's reads queue
    // fresh on the worker, after the ones already out
    if (_loading case final Future<void> running when !again) return running;
    late final Future<void> loading;
    loading = _loadReported(again: again).whenComplete(() {
      if (identical(_loading, loading)) _loading = null;
    });
    return _loading = loading;
  }

  Future<void> _loadReported({bool again = false}) async {
    final session = _session;
    try {
      await _load(again: again);
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
    } finally {
      // however it ended
      if (session == _session) _reading = false;
    }
  }

  Future<void> resume() async {
    if (_status != .idle) await load(again: true);
  }

  /// Whether the last load read only this device, the server out of reach:
  /// what it says of the server is nothing yet.
  bool get offline => _offline;
  var _offline = false;

  Future<void> _load({bool again = false}) async {
    final userId = _userId;
    final session = _session;
    if (userId == null) return;
    await _loadHeld(userId);
    if (userId != _userId || !_remote.allowed) {
      if (userId == _userId) {
        _status = .loaded;
        _offline = true;
        _outOfReach();
        // shown as out of reach, not as a key missing
        _publish(userId);
      }
      return;
    }
    _offline = false;
    _status = .loading;
    _reading = true;
    notifyListeners();
    // what waits here goes first, then the reads, each a job in turn: a
    // read never lands under a write of its own rows
    _worker.wake();
    _oweJobs();
    await _job('schedules', _readSchedulesJob, fresh: again, read: true);
    if (session != _session) return;
    // and every connection something is held for: one that ended answers
    // 403, and what this device holds of it goes
    final connections = {
      ..._schedules.keys,
      ..._connections(),
      for (final each in _stored.values) each.checkIn.connectionId,
    };
    final reading = [
      for (final connectionId in connections)
        // a client's own numbers, with Body off: neither read nor opened
        if (!_ownWaiting(connectionId, userId)) (connectionId, _readFeedOf(connectionId, fresh: again)),
    ];
    await Future.wait([for (final (_, read) in reading) read]);
    if (session != _session) return;
    // each was said as it failed: failed, said no more
    final failed =
        _schedulesFailed || reading.any((each) => !_feedsRead.contains(each.$1) || _feedsFailed.contains(each.$1));
    _status = failed ? .failed : .loaded;
    // the threads to open with, from the server where the device has none:
    // here, never while showing; once the schedules were read, whichever
    // connection's feed failed
    if (!_schedulesFailed) {
      await Future.wait([
        for (final connectionId in {..._schedules.keys, for (final each in _stored.values) each.checkIn.connectionId})
          if (!_ownWaiting(connectionId, userId) &&
              _sideFor(connectionId) != null &&
              _heldPeersFor(connectionId) == null)
            _job('thread:$connectionId', (job) async {
              if (_remote.allowed && job.current) await _threadFor(connectionId);
              return .done;
            }, read: true),
      ]);
      if (session != _session) return;
    }
    await _show();
    // opened what it read: a changed schedule shows as itself from here on
    if (session == _session) _reading = false;
    // what Body and Your coach let the server remind of, now the schedules
    // are known
    if (_allowed != null && userId == _userId) {
      await _settleAllowed(userId);
      _written();
    }
    // each connection whose reads went through: one failing holds back no
    // other
    if (!_schedulesFailed && session == _session) {
      await Future.wait([
        for (final request in [..._requests.values.where((each) => (each.asCoach ?? false) && coachesAllowed)])
          if (!_feedsFailed.contains(request.connectionId))
            // the schedule's own row: never on the wire beside a change of it
            _job(
              'reseal:${request.connectionId}',
              (job) => _resealJob(job, request.connectionId),
              row: 'schedule:${request.connectionId}',
            ),
      ]);
    }
  }

  /// Queues [body] under [key], for [row]'s backoff (the key's own, unless
  /// said).
  Future<void> _job(
    String key,
    Future<JobOutcome> Function(SyncSession job) body, {
    String? row,
    bool fresh = false,
    bool read = false,
    bool background = false,
  }) {
    return _worker.enqueue(key, body, row: row ?? key, fresh: fresh, read: read, background: background);
  }

  /// Something was written here, or let go: a worker stopped offline goes
  /// again, and every write owed is queued (once a key, however many ask).
  /// Only the jobs of what was written, [fresh], start their backoff over:
  /// news of one row is no news of the server for another.
  void _written({Set<String> fresh = const {}}) {
    if (_userId == null) return;
    _worker.wake();
    _oweJobs(fresh: fresh);
  }

  /// Queues every write owed here: drafts to seal, check-ins to send or take
  /// back, a coach's schedule changes, and reminders.
  ///
  /// Each fresh: one whose job is out goes again after it, as what it sends
  /// may have changed since that job read it.
  void _oweJobs({Set<String> fresh = const {}}) {
    for (final id in _drafts.keys) {
      if (!_refused.contains(id)) {
        unawaited(_job('seal:$id', (job) => _sealJob(job, id), fresh: fresh.contains('seal:$id')));
      }
    }
    for (final each in _stored.values) {
      final id = each.checkIn.id;
      if (each.pending && !_refused.contains(id)) {
        unawaited(_job('send:$id', (job) => _sendJob(job, id), fresh: fresh.contains('send:$id')));
      }
    }
    for (final connectionId in _owedSchedules.keys) {
      final key = 'schedule:$connectionId';
      unawaited(_job(key, (job) => _scheduleJob(job, connectionId), fresh: fresh.contains(key)));
    }
    for (final connectionId in _reminders.keys) {
      final key = 'remind:$connectionId';
      unawaited(_job(key, (job) => _remindJob(job, connectionId), fresh: fresh.contains(key)));
    }
  }

  /// The items whose parking was said this session: once each, not with
  /// every time they are queued again.
  final _saidParked = <String>{};

  void _parkedSaid(String item, Object error, StackTrace stacktrace) {
    if (_saidParked.add(item)) onError?.call(error, stacktrace: stacktrace);
  }

  /// What a failure of a job's request comes to: out of reach stops the
  /// queue; a later answer backs the item off.
  JobOutcome? _passing(Object error) {
    return switch (_remote.failureOf(error)) {
      .unanswered => .offline,
      .transient => .later,
      .gone || .answered => null,
    };
  }

  Future<JobOutcome> _readSchedulesJob(SyncSession job) async {
    final userId = _userId;
    if (userId == null || !job.current) return .done;
    // the gate as the job runs: out of reach is no read, and no failure
    if (!_remote.allowed) {
      _schedulesFailed = true;
      _outOfReach();
      _publish(userId);
      return .done;
    }
    final CheckInSchedules read;
    try {
      read = await _heardOn(_service.getCheckInSchedules);
    } catch (error, stacktrace) {
      if (!job.current) return .done;
      _schedulesFailed = true;
      // the schedules themselves not read: what was read of them before
      // says nothing of now
      _hasRead = false;
      // the server out of reach: what has no thread here can't be opened yet
      switch (_remote.failureOf(error)) {
        // out of reach: no news, read again on the next load
        case .unanswered:
          _outOfReach();
          _publish(userId);
        // a later answer, never asked again by itself: said, and out of reach
        // till then
        case .transient:
          _outOfReach();
          _publish(userId);
          onError?.call(error, stacktrace: stacktrace);
        case .answered || .gone:
          onError?.call(error, stacktrace: stacktrace);
      }
      return .done;
    }
    if (!job.current) return .done;
    _schedulesFailed = false;
    // what the server's lists of dates say holds up to today, kept for an
    // offline launch
    final readOn = _readOn = _now();
    await _inTurn(userId, () async {
      try {
        await _local.storeSchedulesReadOn(userId, readOn);
      } catch (error, stacktrace) {
        onError?.call(error, stacktrace: stacktrace);
      }
      // a reminder choice made here and not yet sent stays the one shown; a
      // schedule set or stopped here and not yet on the server stands as it
      // is here
      final schedules = [
        for (final each in read.schedules)
          if (!_owedSchedules.containsKey(each.connectionId)) _withOwed(each),
        for (final MapEntry(key: connectionId, value: owed) in _owedSchedules.entries)
          if (owed.put != null) ?_schedules[connectionId],
      ];
      // a choice another of this client's devices made, while this one has none
      for (final each in schedules) {
        if (each.reminders case final bool on when !_choices.containsKey(each.connectionId) && on) {
          _choices[each.connectionId] = (on: on, at: DateTime.utc(2000));
        }
      }
      await _saveChoices(userId);
      await _local.replaceCheckInSchedules(userId, schedules);
      // the server's word on them: what failed to read is read now
      _unread.remove('schedules');
      if (!job.current) return;
      final now = {for (final each in schedules) each.connectionId: each};
      // what the read brought that this device didn't make: changed, set or
      // stopped elsewhere
      for (final connectionId in {..._schedules.keys, ...now.keys}) {
        final (held, read) = (_schedules[connectionId], now[connectionId]);
        switch ((held, read)) {
          // set or stopped elsewhere
          case (null, _?) || (_?, null):
            _changedElsewhere(connectionId);
          // how often, or from when
          case (final held?, final read?) when held.every != read.every || held.startsOn != read.startsOn:
            _changedElsewhere(connectionId);
          // sealed anew: a change only once it opens to other fields, never a
          // reseal of the same ones
          case (final held?, final read?) when held.content != read.content:
            if (_openedSchedules[connectionId] case (_, OpenedTo<List<BodyField>>(value: final fields))) {
              _fieldsBefore[connectionId] = fields;
            }
          case _:
            break;
        }
      }
      _schedules = now;
      // shown at once, then known read: never a moment when there is a read
      // and no schedule shown for one that is there
      _publish(userId);
      // what the server holds of the schedules is known: a feed failing
      // later says nothing of whether there is one to ask for
      _hasRead = true;
      notifyListeners();
    });
    return .done;
  }

  /// A client's device that joined after a schedule was sealed, and that
  /// nobody approved, never opens it: such a device gets the thread's keys
  /// from its joining on, none from before (#763). So the coach's device seals
  /// its schedule again under the key in use now, which such a device gets,
  /// and sends it only when that key is another one.
  Future<JobOutcome> _resealJob(SyncSession job, String connectionId) async {
    final userId = _userId;
    if (userId == null || !job.current) return .done;
    if (!_remote.allowed) return .offline;
    // one changed or stopped here, not yet on the server, goes as it is
    if (_owedSchedules.containsKey(connectionId)) return .done;
    final request = _requests[connectionId];
    if (request == null || !(request.asCoach ?? false)) return .done;
    final CheckInRequest(:schedule, fields: opened) = request;
    if (opened is! OpenedTo<List<BodyField>>) return .done;
    // only fields opened from this very schedule: an older copy, shown while
    // a newer one is opened, would go over the newer one
    if (request.stale || _openedSchedules[connectionId]?.$1 != schedule.content) return .done;
    try {
      final peers = await _peersFor(connectionId);
      if (peers == null || !job.current) return .done;
      // whether a seal now would go under another key: asked without
      // sealing, so a load moves no key on and shares nothing needlessly
      if (!await _heardOn(
        () => _cipher.sealsAnew(
          peers.threadId,
          schedule.content,
          userId: peers.clientId,
          fingerprint: peers.fingerprint,
          sealedAt: schedule.updatedAt,
        ),
      )) {
        return .done;
      }
      // changed or stopped since it was read: that change stands
      if (!identical(_schedules[connectionId], schedule) || !job.current) return .done;
      final content = await _sealSchedule(peers, connectionId, opened.value);
      if (_cipher.sameKey(content, schedule.content)) return .done;
      // the key, to the client's devices, once: then what is sealed under it
      await _heardOn(() => _cipher.share(peers.threadId, userId: peers.clientId, fingerprint: peers.fingerprint));
      if (!identical(_schedules[connectionId], schedule) || !job.current) return .done;
      // stamped just after the copy sealed again, never now: a change made
      // since, here or on another of the coach's devices, is later and wins
      final saved = await _heardOn(
        () => _service.putCheckInSchedule(
          CheckInSchedule(
            connectionId: connectionId,
            every: schedule.every,
            startsOn: schedule.startsOn,
            content: content,
            updatedAt: schedule.updatedAt.add(const Duration(milliseconds: 1)),
          ),
        ),
      );
      if (!job.current) return .done;
      // in its turn, read again: one changed meanwhile keeps that change
      await _inTurn(userId, () async {
        if (!identical(_schedules[connectionId], schedule)) return;
        _schedules[connectionId] = saved;
        // what went is what it asks for; another device's later one opens as
        // itself
        switch (saved.content == content) {
          case true:
            _openedSchedules[connectionId] = (saved.content, opened);
            await _keepOpened(userId, saved, opened.value);
          // the server answered with another device's later one
          case false:
            _changedElsewhere(connectionId);
        }
        await _saveSchedules(userId);
      });
      await _show();
      return .done;
    } catch (error, stacktrace) {
      if (!job.current) return .done;
      if (_remote.failureOf(error) case .unanswered || .transient) return .done;
      onError?.call(error, stacktrace: stacktrace);
      return .done;
    }
  }

  Future<String> _sealSchedule(CheckInPeers peers, String connectionId, List<BodyField> fields) {
    return _cipher.sealForTwo(
      peers.threadId,
      itemId: connectionId,
      connectionId: connectionId,
      kind: _scheduleKind,
      fields: {
        'f': [for (final field in fields) field.toFields()],
      },
      lengths: CheckInSchedule.lengths,
    );
  }

  /// Reads what this device holds, once a session: under what changed here
  /// meanwhile, which stands.
  Future<void> _loadHeld(String userId) {
    if (_heldFor == userId) return _holding ?? Future.value();
    _heldFor = userId;
    return _holding = _readHeld(userId);
  }

  String? _heldFor;
  Future<void>? _holding;

  Future<void> _readHeld(String userId) async {
    // each store on its own: one that fails to read leaves the others, and
    // is never written over this session with what it doesn't know
    final failed = <String>{};
    Future<T?> read<T>(String store, Future<T> Function() reading) async {
      try {
        return await reading();
      } catch (error, stacktrace) {
        failed.add(store);
        _unread.add(store);
        onError?.call(error, stacktrace: stacktrace);
        return null;
      }
    }

    // what this session removed stays removed, whatever the store still held
    bool gone(String store, String key) => _gone[store]?.contains(key) ?? false;

    final schedules = await read('schedules', () => _local.getCheckInSchedules(userId)) ?? const [];
    final checkIns = await read('checkIns', () => _local.getCheckIns(userId)) ?? const [];
    final reminders = await read('owed', () => _local.getOwedReminders(userId)) ?? const {};
    final choices = await read('choices', () => _local.getReminderChoices(userId)) ?? const {};
    final drafts = await read('drafts', () => _local.getCheckInDrafts(userId)) ?? const [];
    final opened = await read('opened', () => _local.getOpenedSchedules(userId)) ?? const {};
    final allowedHere = await read('allowed', () => _local.getRemindersAllowed(userId));
    final owedSchedules = await read('owedSchedules', () => _local.getOwedSchedules(userId)) ?? const {};
    final readOn = await read('readOn', () => _local.getSchedulesReadOn(userId));
    if (userId != _userId) return;
    // the last read's day, until this session reads again
    _readOn ??= readOn;
    _owedSchedules = {
      for (final MapEntry(:key, :value) in owedSchedules.entries)
        if (_OwedSchedule.parse(value) case final _OwedSchedule owed when !gone('owedSchedules', key)) key: owed,
      ..._owedSchedules,
    };
    _allowedHere ??= allowedHere;
    for (final MapEntry(key: connectionId, value: fields) in opened.entries) {
      if ((fields['content'], fields['f']) case (final String content, final List asked)) {
        _openedSchedules.putIfAbsent(connectionId, () => (content, OpenedTo(_fieldsOf(asked))));
      }
    }
    _reminders = {
      for (final MapEntry(:key, :value) in reminders.entries)
        if (!gone('owed', key)) key: value,
      ..._reminders,
    };
    _choices = {...choices, ..._choices};
    _drafts = {
      for (final each in drafts.map(_Draft.parse).nonNulls)
        if (!gone('drafts', each.id)) each.id: each,
      ..._drafts,
    };
    _schedules = {
      for (final each in schedules)
        if (!gone('schedules', each.connectionId)) each.connectionId: each,
      ..._schedules,
    };
    for (final each in checkIns) {
      _stored.putIfAbsent(each.checkIn.id, () => each);
    }
    // read, and so known: written from here on as memory holds them
    _unread.removeAll(_stores.where((each) => !failed.contains(each)));
    try {
      await _show();
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
    }
  }

  /// Whether [connectionId] is one where [userId] is the client, while Body,
  /// their own numbers, is off: what is there waits for it.
  bool _ownWaiting(String connectionId, String userId) => switch (_sideFor(connectionId)) {
    (:final clientId, coachId: _, fingerprint: _) when clientId == userId => !valuesAllowed,
    (:final coachId, clientId: _, fingerprint: _) when coachId == userId => !coachesAllowed,
    _ => false,
  };

  /// One page of [connectionId]'s check-ins from the server, applied before
  /// the next job runs; the next page, if any, a job of its own queued behind
  /// what is queued then (the walk, [_readFeedOf]). One that fails is
  /// reported, and the other connections still read.
  Future<JobOutcome> _readFeedJob(SyncSession job, String connectionId) async {
    final userId = _userId;
    if (userId == null || !job.current) return _walked(connectionId, all: true);
    _pagesBegun[connectionId] = (_pagesBegun[connectionId] ?? 0) + 1;
    // the gate as the job runs, not as it was queued
    if (!_remote.allowed) return _walked(connectionId);
    try {
      final cursor = await _local.getCheckInsCursor(userId, connectionId);
      if (!job.current) return _walked(connectionId);
      final CheckInChanges page;
      try {
        page = await _heardOn(() => _service.getCheckIns(connectionId, since: cursor, limit: _page));
      } on ServerRefusal catch (refusal) {
        if (!job.current) return _walked(connectionId);
        if (refusal.code == 'stale_cursor' && cursor != null) {
          await _inTurn(userId, () => _local.restartCheckIns(userId, connectionId));
          return _nextPage(job, connectionId);
        }
        // ended: a coach reads nothing any more, and drops their copies
        if (refusal.status == 403 || refusal.status == 404) {
          await _inTurn(userId, () async {
            await _local.restartCheckIns(userId, connectionId);
            if (job.current) {
              _stored.removeWhere((_, each) => each.checkIn.connectionId == connectionId && !each.pending);
            }
          });
          _feedRead(connectionId);
          return _walked(connectionId);
        }
        rethrow;
      }
      if (!job.current) return _walked(connectionId);
      await _inTurn(userId, () async {
        await _local.takeCheckIns(
          userId,
          connectionId,
          checkIns: page.checkIns,
          removed: [for (final gone in page.deleted) gone.id],
          cursor: page.cursor ?? cursor,
          // what waits here stays as it is here
          keep: {
            for (final each in _stored.values)
              if (each.pending) each.checkIn.id,
          },
        );
        final stored = await _local.getCheckIns(userId);
        if (!job.current) return;
        // what waits here, as memory holds it, over what the store read back
        final waiting = [
          for (final each in _stored.values)
            if (each.pending) each,
        ];
        _stored
          ..clear()
          ..addAll({for (final each in stored) each.checkIn.id: each})
          ..addAll({for (final each in waiting) each.checkIn.id: each});
      });
      if (!job.current) return _walked(connectionId);
      // what the page brought, shown as it lands
      await _show();
      if (!job.current) return _walked(connectionId, all: true);
      // the next page behind what a person waits on
      if (page.hasMore && page.cursor != null) return _nextPage(job, connectionId);
      _feedRead(connectionId);
      return _walked(connectionId);
    } catch (error, stacktrace) {
      if (!job.current) return _walked(connectionId);
      _feedsFailed.add(connectionId);
      // out of reach: no news, read again on the next load
      if (_remote.failureOf(error) != .unanswered) onError?.call(error, stacktrace: stacktrace);
      return _walked(connectionId);
    }
  }

  /// Who waits on each connection's feed: each with how many of its pages
  /// had begun when it asked, so only a page begun after it answers it.
  final _walks = <String, List<({int after, Completer<void> done})>>{};

  /// How many pages of each connection's feed began this session.
  final _pagesBegun = <String, int>{};

  /// Reads [connectionId]'s feed, one page a job, to its end. [fresh]: news
  /// since a read of it already out, which answers only once a page begun
  /// after the ask reaches the end; otherwise a read on its way answers.
  Future<void> _readFeedOf(String connectionId, {bool fresh = false}) {
    final waiting = _walks[connectionId] ??= [];
    if (!fresh && waiting.isNotEmpty) return waiting.last.done.future;
    final done = Completer<void>();
    waiting.add((after: _pagesBegun[connectionId] ?? 0, done: done));
    _queueFeedPage(connectionId, fresh: fresh);
    return done.future;
  }

  /// A page of [connectionId]'s feed queued: a read, behind what waits; out
  /// of time it gives up ([OnDeadline.gives]), and who waited on the walk
  /// falls back on what is held.
  void _queueFeedPage(String connectionId, {bool fresh = false}) {
    final session = _session;
    _feedPagesOut[connectionId] = (_feedPagesOut[connectionId] ?? 0) + 1;
    unawaited(
      _job(
        'feed:$connectionId',
        (job) => _readFeedJob(job, connectionId),
        fresh: fresh,
        read: true,
        background: true,
      ).whenComplete(() {
        if (session != _session) return;
        final left = (_feedPagesOut[connectionId] ?? 1) - 1;
        _feedPagesOut[connectionId] = left;
        // none of it left to run, as a drain or a deadline lets it go:
        // nothing will answer who waits
        if (left == 0) _walked(connectionId, all: true);
      }),
    );
  }

  /// Each connection's feed pages queued or out, this session.
  final _feedPagesOut = <String, int>{};

  JobOutcome _nextPage(SyncSession job, String connectionId) {
    if (job.current) _queueFeedPage(connectionId, fresh: true);
    return .done;
  }

  /// The walk reached its end, or gave up: who asked before its last page
  /// began has their answer; [all], everyone does.
  JobOutcome _walked(String connectionId, {bool all = false}) {
    final begun = _pagesBegun[connectionId] ?? 0;
    final waiting = _walks[connectionId] ?? [];
    for (final each in [...waiting]) {
      if (all || each.after < begun) {
        waiting.remove(each);
        if (!each.done.isCompleted) each.done.complete();
      }
    }
    if (waiting.isEmpty) _walks.remove(connectionId);
    return .done;
  }

  /// A read of a connection's feed that got through this long ago is news
  /// enough for a page opened on it.
  static const _justRead = Duration(seconds: 30);

  /// When each connection's feed last got through to its end.
  final _feedReadAt = <String, DateTime>{};

  void _feedRead(String connectionId) {
    _feedReadAt[connectionId] = _now();
    _feedsRead.add(connectionId);
    _feedsFailed.remove(connectionId);
    _feedReadsDone[connectionId] = (_feedReadsDone[connectionId] ?? 0) + 1;
  }

  /// How many reads of each connection's feed got to its end this session:
  /// what says a read of its own went through.
  final _feedReadsDone = <String, int>{};

  /// Reads [connectionId]'s check-ins again, and nothing else: news of one
  /// that came. Queued behind a read of it already out, which may be past
  /// it; joined by one asked for while this one waits.
  ///
  /// Never throws: what fails is said through onError. With the server out
  /// of reach it reads nothing, and says so as a load would.
  ///
  /// [joining]: a read of it already out answers this one too, as opening a
  /// page that shows it would, and so does one that got through moments ago;
  /// otherwise a page read after the ask does.
  Future<void> readFeed(String connectionId, {bool joining = false}) async {
    if (_userId == null) return;
    if (joining) {
      if (_feedReadAt[connectionId] case final DateTime at when _now().difference(at) < _justRead) return;
    }
    final session = _session;
    if (!_remote.allowed) {
      _offline = true;
      notifyListeners();
      return;
    }
    try {
      _worker.wake();
      final before = _feedReadsDone[connectionId] ?? 0;
      await _readFeedOf(connectionId, fresh: !joining);
      // this read through to the server: no longer out of reach, once the
      // schedules were read too; never read, they are read now
      final through = (_feedReadsDone[connectionId] ?? 0) > before;
      if (through && _offline && session == _session) {
        if (_hasRead) {
          _offline = false;
        } else {
          unawaited(load(again: true));
        }
      }
      await _show();
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
    }
  }

  /// [request], and whether the server answered it: an answer, a refusal
  /// and a server's own failure too, tells the worker the network is there
  /// ([SyncWorker.heard]); no answer at all, or a deadline run out, says
  /// nothing. Outside a job, as a screen's own ask, nothing either.
  Future<T> _heardOn<T>(Future<T> Function() request) async {
    try {
      final answer = await request();
      _worker.heard();
      return answer;
    } catch (error) {
      final answered = switch (_remote.failureOf(error)) {
        .answered || .gone => true,
        .transient => error is! TimeoutException,
        .unanswered => false,
      };
      if (answered) _worker.heard();
      rethrow;
    }
  }

  /// [connectionId]'s two people, with no thread asked for.
  CheckInSide? _sideFor(String connectionId) {
    final me = _userId;
    if (me == null) return null;
    return _sideOf(connectionId, me);
  }

  /// [connectionId]'s two people and its thread: the thread from this
  /// device's copy, or the server when there is none. Null while either is
  /// out of reach; a failure that is only the network's goes unreported.
  Future<CheckInPeers?> _peersFor(String connectionId) async {
    final side = _sideFor(connectionId);
    if (side == null) return null;
    final threadId = switch (_threads[connectionId]) {
      final String id => id,
      null => await _threadFor(connectionId),
    };
    if (threadId == null) return null;
    return (threadId: threadId, coachId: side.coachId, clientId: side.clientId, fingerprint: side.fingerprint);
  }

  /// How many times a read brought [connectionId]'s schedule changed from
  /// what this device held, this session: a change made elsewhere, never one
  /// of this device's own landing.
  int changesElsewhere(String connectionId) => _elsewhere[connectionId] ?? 0;
  final _elsewhere = <String, int>{};

  void _changedElsewhere(String connectionId) {
    _fieldsBefore.remove(connectionId);
    _elsewhere[connectionId] = (_elsewhere[connectionId] ?? 0) + 1;
  }

  /// Whether [connectionId]'s schedule was sealed anew elsewhere and hasn't
  /// opened here since: whether it changed is not known yet.
  bool changeUnknown(String connectionId) => _fieldsBefore.containsKey(connectionId);

  /// What a schedule sealed anew elsewhere asked for before: counted as a
  /// change once it opens to other fields.
  final _fieldsBefore = <String, List<BodyField>>{};

  /// Whether this device holds the thread [connectionId]'s check-ins are
  /// sealed in: one that can't open yet without it waits for it.
  bool threadHeld(String connectionId) => (_threads[connectionId] ?? _heldThreadOf?.call(connectionId)) != null;

  /// [connectionId]'s two people and its thread from what the device holds
  /// alone: what showing opens with, never waiting on the server.
  CheckInPeers? _heldPeersFor(String connectionId) {
    final side = _sideFor(connectionId);
    if (side == null) return null;
    final threadId = _threads[connectionId] ?? _heldThreadOf?.call(connectionId);
    if (threadId == null) return null;
    _threads[connectionId] = threadId;
    return (threadId: threadId, coachId: side.coachId, clientId: side.clientId, fingerprint: side.fingerprint);
  }

  /// The connections whose thread a read failed to reach: what is out of
  /// reach, not merely not opened yet.
  final _unreachable = <String>{};

  /// Marks every schedule with no thread held as out of reach: the server
  /// can't be asked for one now.
  void _outOfReach() {
    for (final connectionId in _schedules.keys) {
      if (_heldPeersFor(connectionId) == null) _unreachable.add(connectionId);
    }
  }

  Future<String?> _threadFor(String connectionId) async {
    try {
      final threadId = _threads[connectionId] = await _heardOn(() => _threadOf(connectionId));
      _unreachable.remove(connectionId);
      return threadId;
    } catch (error, stacktrace) {
      _unreachable.add(connectionId);
      if (_remote.failureOf(error) case .answered || .gone) onError?.call(error, stacktrace: stacktrace);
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
    final checkInId = id ?? _newId();
    final dated = dueOn ?? _stored[checkInId]?.checkIn.dueOn;
    // with the thread the device holds alone: none, it is kept as written at
    // once, and a flush finds the thread
    final sealed = await _sealed(userId, connectionId, checkInId, dueOn: dated, values: values, note: note, held: true);
    // nothing to seal it with yet: kept as written, and sealed once there is
    if (sealed == null) {
      final draft = _Draft(
        id: checkInId,
        connectionId: connectionId,
        dueOn: dated,
        values: values,
        note: note,
        at: _now().toUtc(),
      );
      await _inTurn(userId, () async {
        final before = _drafts[checkInId];
        _drafts[checkInId] = draft;
        try {
          await _saveDrafts(userId);
        } catch (_) {
          // not kept: not sent either, or a try again would send two
          if (identical(_drafts[checkInId], draft)) {
            switch (before) {
              case final _Draft before:
                _drafts[checkInId] = before;
              case null:
                _drafts.remove(checkInId);
            }
          }
          rethrow;
        }
      });
      await _show();
      _written(fresh: {'seal:$checkInId'});
      return checkInId;
    }
    await _keep(userId, sealed, values: values, note: note);
    await _show();
    _written(fresh: {'send:$checkInId'});
    return checkInId;
  }

  /// [values] and [note] sealed as the check-in [id], or null while this
  /// device can't: no thread known, or no keys running.
  Future<CheckIn?> _sealed(
    String userId,
    String connectionId,
    String id, {
    DateTime? dueOn,
    required Map<BodyField, double> values,
    String? note,
    DateTime? sentAt,
    bool held = false,
  }) async {
    final peers = held ? _heldPeersFor(connectionId) : await _peersFor(connectionId);
    if (peers == null) return null;
    final String content;
    try {
      content = await _cipher.sealForTwo(
        peers.threadId,
        itemId: id,
        connectionId: connectionId,
        kind: _checkInKind,
        fields: _checkInFields(values, note),
        lengths: SealedEntry.lengths,
      );
    } on StateError {
      // the keys aren't running
      return null;
    }
    final now = _now().toUtc();
    return CheckIn(
      id: id,
      connectionId: connectionId,
      clientId: userId,
      dueOn: dueOn,
      content: content,
      sentAt: sentAt ?? _stored[id]?.checkIn.sentAt ?? now,
      updatedAt: now,
    );
  }

  /// Keeps [checkIn] here, owed, as what was written.
  Future<void> _keep(String userId, CheckIn checkIn, {required Map<BodyField, double> values, String? note}) {
    return _inTurn(userId, () => _keepNow(userId, checkIn, values: values, note: note));
  }

  /// [_keep], inside a turn already taken.
  Future<void> _keepNow(String userId, CheckIn checkIn, {required Map<BodyField, double> values, String? note}) async {
    {
      final stored = (checkIn: checkIn, pending: true, deleted: false);
      await _local.storeCheckIns(userId, [stored]);
      if (userId != _userId) return;
      _stored[checkIn.id] = stored;
      _refused.remove(checkIn.id);
      _openedCheckIns[checkIn.id] = (checkIn.content, OpenedTo<CheckInValues>((values: values, note: note)));
      // answered here at once, and so after a relaunch too: the date is never
      // offered again for a second one. The check-in is kept and goes: a date
      // whose answering couldn't be kept is said, never a send that failed
      if (_schedules[checkIn.connectionId] case final CheckInSchedule schedule) {
        _schedules[checkIn.connectionId] = _answered(schedule, checkIn);
        try {
          await _saveSchedules(userId);
        } catch (error, stacktrace) {
          onError?.call(error, stacktrace: stacktrace);
        }
      }
    }
  }

  /// Seals the draft [id], written here before it could be: once it can, it
  /// is a check-in like any other, and goes.
  Future<JobOutcome> _sealJob(SyncSession job, String id) async {
    final userId = _userId;
    if (userId == null || !job.current) return .done;
    // nothing asks the server while it can't be reached: a draft is sealed
    // once it can, with the thread it gives
    if (!_remote.allowed) return .offline;
    // the client's own, with Body off: it waits as written
    if (!valuesAllowed) return .parked;
    final draft = _drafts[id];
    if (draft == null || _refused.contains(id)) return .done;
    final CheckIn? sealed;
    try {
      sealed = await _sealed(
        userId,
        draft.connectionId,
        draft.id,
        dueOn: draft.dueOn,
        values: draft.values,
        note: draft.note,
        sentAt: draft.at,
      );
    } catch (error, stacktrace) {
      if (!job.current) return .done;
      // one that won't seal stays as written, said once: the rest goes
      if (_refused.add(draft.id)) onError?.call(error, stacktrace: stacktrace);
      _publish(userId);
      return .done;
    }
    if (!job.current) return .done;
    // no thread, or no keys, yet: it waits for them
    if (sealed == null) return .parked;
    final checkIn = sealed;
    try {
      // in its turn, read again: one taken back meanwhile is gone, and goes
      // nowhere
      await _inTurn(userId, () async {
        if (!_drafts.containsKey(draft.id)) return;
        await _keepNow(userId, checkIn, values: draft.values, note: draft.note);
        _forgetHere('drafts', draft.id);
        await _saveDrafts(userId);
      });
    } catch (error, stacktrace) {
      // kept as written still: sealed again on the next pass
      if (_refused.add(draft.id)) onError?.call(error, stacktrace: stacktrace);
      return .done;
    }
    if (_stored[id]?.pending ?? false) unawaited(_job('send:$id', (job) => _sendJob(job, id)));
    return .done;
  }

  /// The most a check-in's note takes, as the bytes it is sealed as: with
  /// every number a schedule can ask for, it still lands on the longest
  /// length the server takes.
  static const noteMostBytes = 6000;

  /// Whether [note] fits [noteMostBytes].
  static bool noteFits(String note) => utf8.encode(jsonEncode(note.trim())).length <= noteMostBytes;

  static Map<String, dynamic> _checkInFields(Map<BodyField, double> values, String? note) {
    return {
      'v': [
        for (final MapEntry(key: field, :value) in values.entries) {...field.toFields(), 'v': value},
      ],
      if (note case final String note when note.trim().isNotEmpty) 'n': note.trim(),
    };
  }

  /// Whether [connectionId]'s check-ins were read from the server this
  /// session: only then does none held mean none sent.
  bool feedRead(String connectionId) => _feedsRead.contains(connectionId);
  final _feedsRead = <String>{};

  /// Whether the last read of [connectionId]'s check-ins failed.
  bool feedFailed(String connectionId) => _feedsFailed.contains(connectionId);
  final _feedsFailed = <String>{};

  /// Tries [id] again, one the server refused: owed as it was.
  Future<void> retry(String id) {
    _refused.remove(id);
    return flush();
  }

  /// Takes back the check-in [id]: gone here at once, and from the coach's
  /// side when the server hears of it.
  Future<void> takeBack(String id) async {
    final userId = _userId;
    if (userId == null) return;
    await _inTurn(userId, () async {
      // one never sealed: gone, with nothing to tell the server
      if (_drafts.containsKey(id)) {
        _forgetHere('drafts', id);
        await _saveDrafts(userId);
        return;
      }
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
      // a take-back is news of its own: what the server refused before
      // doesn't hold it back
      _refused.remove(id);
      // the date it answered is open again
      if (_schedules[stored.checkIn.connectionId] case final CheckInSchedule schedule) {
        _schedules[schedule.connectionId] = _unanswered(schedule, id);
        await _saveSchedules(userId);
      }
    });
    await _show();
    _written(fresh: {'send:$id'});
  }

  /// Sends what waits here, and completes once nothing more can go now:
  /// sent, out of reach, waiting on what it needs, or backed off. Never
  /// throws: what fails is said through onError, as health data.
  Future<void> flush() {
    if (_userId == null) return Future.value();
    _written();
    return _worker.settled;
  }

  /// Keeps here what the server already took, by [write]; and in memory by
  /// [shown] whether or not that write lands, so what landed is never sent
  /// again this session. A write that fails is said, never taken for the
  /// server being out of reach.
  ///
  /// [change] checks the item as it is now and changes memory in the same
  /// step, answering whether it did; only then is the store written, in the
  /// one queue of the device's writes.
  Future<void> _keepLanded(String userId, bool Function() change, Future<void> Function() write) {
    return _inTurn(userId, () async {
      if (userId != _userId || !change()) return;
      try {
        await write();
      } catch (error, stacktrace) {
        onError?.call(error, stacktrace: stacktrace);
      }
    });
  }

  /// Sends the check-in [id] as it is here when the job starts: itself, or
  /// its take-back; nothing, if it no longer waits.
  Future<JobOutcome> _sendJob(SyncSession job, String id) async {
    final userId = _userId;
    if (userId == null || !job.current) return .done;
    if (!_remote.allowed) return .offline;
    final held = _stored[id];
    if (held == null || !held.pending || _refused.contains(id)) return .done;
    final (:checkIn, pending: _, :deleted) = held;
    // a client's own wait while Body is off
    if (!valuesAllowed && _sideFor(checkIn.connectionId)?.coachId != userId) return .parked;
    try {
      switch (deleted) {
        case true:
          await _sendTakeBack(job, userId, checkIn);
        case false:
          // the coach's devices open it only with the key: until it can be
          // shared, it waits here
          final peers = await _peersFor(checkIn.connectionId);
          if (!job.current) return .done;
          if (peers == null) return .parked;
          try {
            await _heardOn(() => _cipher.share(peers.threadId, userId: peers.coachId, fingerprint: peers.fingerprint));
          } on Object catch (error, stacktrace) {
            // the keys can't go to that coach's devices (a changed device,
            // no device, keys off): it waits until a key or a load comes
            if (error is! KeyFailure && error is! KeyMismatch && error is! StateError) rethrow;
            _parkedSaid(id, error, stacktrace);
            return .parked;
          }
          if (!job.current) return .done;
          await _sendOne(job, userId, checkIn);
      }
      return .done;
    } catch (error, stacktrace) {
      if (!job.current) return .done;
      if (error is ServerRefusal && error.code == 'check_in_removed') {
        await _drop(userId, checkIn.id);
        return .done;
      }
      // out of reach, or a later answer: no news, the worker tries again
      if (_passing(error) case final JobOutcome passing) return passing;
      // refused: said, and it waits for a try again or a take-back
      onError?.call(error, stacktrace: stacktrace);
      _refused.add(checkIn.id);
      return .done;
    } finally {
      if (job.current) await _show();
    }
  }

  /// Sends [connectionId]'s reminder choice as it stands when the job runs.
  Future<JobOutcome> _remindJob(SyncSession job, String connectionId) async {
    final userId = _userId;
    if (userId == null || !job.current) return .done;
    if (!_remote.allowed) return .offline;
    final owed = _reminders[connectionId];
    if (owed == null) return .done;
    final (:on, :at) = owed;
    try {
      final saved = await _heardOn(() => _service.putCheckInReminders(connectionId, on: on, at: at));
      if (!job.current) return .done;
      await _inTurn(userId, () async {
        // chosen again while this one travelled: that goes next
        if (_reminders[connectionId] != (on: on, at: at)) return;
        _forgetHere('owed', connectionId);
        await _saveOwed(userId);
        // the server kept a newer choice, another device's: it is this
        // client's choice now
        if ((saved.reminders ?? false) != on && (_allowed ?? false)) {
          _choices[connectionId] = (on: saved.reminders ?? false, at: at);
          await _saveChoices(userId);
        }
        _schedules[connectionId] = saved;
        await _saveSchedules(userId);
      });
    } catch (error, stacktrace) {
      if (!job.current) return .done;
      if (_remote.isGone(error)) {
        // nothing scheduled any more: nothing to be reminded of
        await _inTurn(userId, () async {
          _forgetHere('owed', connectionId);
          await _saveOwed(userId);
        });
        return .done;
      }
      if (_passing(error) case final JobOutcome passing) return passing;
      // refused: said once, and dropped
      onError?.call(error, stacktrace: stacktrace);
      await _inTurn(userId, () async {
        // gone for good: a store read again later never brings it back
        if (_reminders[connectionId] == (on: on, at: at)) _forgetHere('owed', connectionId);
        await _saveOwed(userId);
      });
    }
    if (job.current) await _show();
    return .done;
  }

  Future<void> _sendOne(SyncSession job, String userId, CheckIn checkIn) async {
    final saved = await _heardOn(() => _service.putCheckIn(checkIn));
    if (!job.current) return;
    final sent = (checkIn: saved, pending: false, deleted: false);
    bool still() {
      final current = _stored[checkIn.id];
      return current != null && !current.deleted && current.checkIn.content == checkIn.content;
    }

    await _keepLanded(
      userId,
      () {
        if (!still()) return false;
        _stored[checkIn.id] = sent;
        // the due date it answered is answered
        if (_schedules[checkIn.connectionId] case final CheckInSchedule schedule) {
          _schedules[checkIn.connectionId] = _answered(schedule, saved);
        }
        return true;
      },
      () => _local.storeCheckIns(userId, [sent]),
    );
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

  static CheckInSchedule _unanswered(CheckInSchedule schedule, String checkInId) {
    return _copy(
      schedule,
      due: [
        for (final each in schedule.due)
          switch (each.checkInId) {
            final String id when id == checkInId => (dueOn: each.dueOn, checkInId: null, sentAt: null),
            _ => each,
          },
      ],
    );
  }

  static CheckInSchedule _withContent(CheckInSchedule schedule, String content) {
    return CheckInSchedule(
      connectionId: schedule.connectionId,
      every: schedule.every,
      startsOn: schedule.startsOn,
      content: content,
      updatedAt: schedule.updatedAt,
      reminders: schedule.reminders,
      due: schedule.due,
    );
  }

  static CheckInSchedule _copy(CheckInSchedule schedule, {List<DueCheckIn>? due, bool? reminders}) {
    return CheckInSchedule(
      connectionId: schedule.connectionId,
      every: schedule.every,
      startsOn: schedule.startsOn,
      content: schedule.content,
      updatedAt: schedule.updatedAt,
      reminders: reminders ?? schedule.reminders,
      due: due ?? schedule.due,
    );
  }

  CheckInSchedule _withOwed(CheckInSchedule schedule) {
    return switch (_reminders[schedule.connectionId]) {
      (:final on, at: _) => _copy(schedule, reminders: on),
      null => schedule,
    };
  }

  static bool _sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

  Future<void> _sendTakeBack(SyncSession job, String userId, CheckIn checkIn) async {
    final CheckIn? stands;
    try {
      stands = await _heardOn(() => _service.deleteCheckIn(checkIn.id, at: checkIn.updatedAt));
    } catch (error) {
      if (!_remote.isGone(error)) rethrow;
      if (job.current) await _drop(userId, checkIn.id);
      return;
    }
    if (!job.current) return;
    bool removing() => _stored[checkIn.id]?.deleted ?? false;
    switch (stands) {
      case final CheckIn later:
        final kept = (checkIn: later, pending: false, deleted: false);
        await _keepLanded(
          userId,
          () {
            if (!removing()) return false;
            _stored[checkIn.id] = kept;
            return true;
          },
          () => _local.storeCheckIns(userId, [kept]),
        );
      case null:
        await _keepLanded(
          userId,
          () => removing() && _stored.remove(checkIn.id) != null,
          () => _local.deleteCheckIn(userId, checkIn.id),
        );
    }
  }

  Future<void> _drop(String userId, String id) {
    return _keepLanded(userId, () {
      _stored.remove(id);
      return true;
    }, () => _local.deleteCheckIn(userId, id));
  }

  /// Sets [connectionId]'s schedule, as its coach: how often, from when, and
  /// which fields it asks for. Kept here at once, shown as owed, and on the
  /// server once its job lands (`docs/local-first.md`): sealed now where the
  /// device holds the thread and its keys run, otherwise kept as asked for and
  /// sealed by its job once they do. Throws only with no account, or where the
  /// seal itself fails.
  Future<void> setSchedule(
    String connectionId, {
    required CheckInCadence every,
    required DateTime startsOn,
    required List<BodyField> fields,
  }) async {
    final userId = _userId;
    if (userId == null) throw StateError('no account');
    // sealed now with the thread the device holds; with none held, or the
    // keys not running, kept as asked for, and sealed by its job once they are
    final content = switch (_heldPeersFor(connectionId)) {
      final CheckInPeers peers when _cipher.keysRunning => await _sealSchedule(peers, connectionId, fields),
      _ => '',
    };
    if (userId != _userId) return;
    final schedule = CheckInSchedule(
      connectionId: connectionId,
      every: every,
      startsOn: startsOn,
      content: content,
      updatedAt: _now().toUtc(),
      reminders: _schedules[connectionId]?.reminders,
      due: _schedules[connectionId]?.due ?? const [],
    );
    var asked = false;
    await _inTurn(userId, () async {
      asked = !_schedules.containsKey(connectionId);
      // what it replaced, as the server had it: an earlier owed change keeps
      // the copy from before it
      final previous = _owedSchedules[connectionId]?.previous ?? _schedules[connectionId];
      // a change made here: nothing of before is left to weigh
      _fieldsBefore.remove(connectionId);
      _owedSchedules[connectionId] = _OwedSchedule(
        put: schedule,
        fields: fields,
        previous: previous,
        at: schedule.updatedAt,
      );
      _schedules[connectionId] = schedule;
      _openedSchedules[connectionId] = (schedule.content, OpenedTo(fields));
      await _keepOpened(userId, schedule, fields);
      await _saveOwedSchedules(userId);
      await _saveSchedules(userId);
    });
    // asked for the first time, of a client whose check-ins weren't read:
    // with nothing held of them, nothing came, as none could come unasked;
    // with some held, from a schedule before, they're read again
    if (asked && !_feedsRead.contains(connectionId) && userId == _userId) {
      if (_stored.values.any((each) => each.checkIn.connectionId == connectionId)) {
        unawaited(load(again: true));
      } else {
        _feedsRead.add(connectionId);
      }
    }
    await _show();
    _written(fresh: {'schedule:$connectionId'});
  }

  /// Stops [connectionId]'s schedule, as its coach: gone here at once, its
  /// removal owed. What was sent stays.
  Future<void> stopSchedule(String connectionId) async {
    final userId = _userId;
    if (userId == null) return;
    await _inTurn(userId, () async {
      final previous = _owedSchedules[connectionId]?.previous ?? _schedules[connectionId];
      _fieldsBefore.remove(connectionId);
      _owedSchedules[connectionId] = _OwedSchedule(put: null, fields: null, previous: previous, at: _now().toUtc());
      _forgetHere('schedules', connectionId);
      await _saveOwedSchedules(userId);
      await _saveSchedules(userId);
    });
    await _show();
    _written(fresh: {'schedule:$connectionId'});
  }

  /// Sends [connectionId]'s owed schedule change as it stands when the job
  /// runs: the schedule, once its client's devices have the key, or its stop.
  /// A refusal is said once, and the server's copy goes back.
  Future<JobOutcome> _scheduleJob(SyncSession job, String connectionId) async {
    final userId = _userId;
    if (userId == null || !job.current) return .done;
    if (!_remote.allowed) return .offline;
    final owed = _owedSchedules[connectionId];
    if (owed == null) return .done;
    // what goes, as it went: an answer with other content is another
    // device's later schedule, which opens as itself
    CheckInSchedule? sent;
    try {
      final CheckInSchedule? stands;
      switch (owed.put) {
        case final CheckInSchedule asked:
          final peers = await _peersFor(connectionId);
          if (!job.current) return .done;
          if (peers == null) return .parked;
          // kept unsealed, no thread held when it was set: sealed now
          final String content;
          try {
            content = switch ((asked.content, owed.fields)) {
              ('', final List<BodyField> fields) => await _sealSchedule(peers, connectionId, fields),
              _ => asked.content,
            };
          } on StateError catch (error, stacktrace) {
            // the keys aren't running: no news of the network, and nothing
            // the coach can fix; it waits for them, said once
            if (job.current) _parkedSaid('schedule:$connectionId', error, stacktrace);
            return .parked;
          }
          final schedule = sent = _withContent(asked, content);
          if (!job.current) return .done;
          // the client's devices open it only with the key: until it can go
          // to them, it waits
          try {
            await _heardOn(
              () => _cipher.share(peers.threadId, userId: peers.clientId, fingerprint: peers.fingerprint),
            );
          } on Object catch (error, stacktrace) {
            if (error is! KeyFailure && error is! KeyMismatch && error is! StateError) rethrow;
            if (job.current) _parkedSaid('schedule:$connectionId', error, stacktrace);
            return .parked;
          }
          if (!job.current) return .done;
          stands = await _heardOn(() => _service.putCheckInSchedule(schedule));
        case null:
          stands = await _heardOn(() => _service.deleteCheckInSchedule(connectionId, at: owed.at)).catchError(
            // the server no longer has it: a stop that landed
            (Object _) => null,
            test: _remote.isGone,
          );
      }
      if (!job.current) return .done;
      await _inTurn(userId, () async {
        // changed again while this one travelled: that goes next
        if (!identical(_owedSchedules[connectionId], owed)) return;
        _forgetHere('owedSchedules', connectionId);
        await _saveOwedSchedules(userId);
        switch ((owed.put, stands)) {
          case (final CheckInSchedule put, final CheckInSchedule saved):
            _schedules[connectionId] = saved;
            // its fields are this one's only when it is what went
            final went = saved.content == sent?.content;
            // the server answered with another device's later one
            if (!went) _changedElsewhere(connectionId);
            if (_openedSchedules[connectionId] case (final String content, final OpenedTo<List<BodyField>> fields)
                when went && content == put.content) {
              _openedSchedules[connectionId] = (saved.content, fields);
              await _keepOpened(userId, saved, fields.value);
            }
            if (owed.fields case final List<BodyField> fields when went && put.content.isEmpty) {
              _openedSchedules[connectionId] = (saved.content, OpenedTo(fields));
              await _keepOpened(userId, saved, fields);
            }
          // a stop that a later change elsewhere outlived: that change stands
          case (null, final CheckInSchedule later):
            _schedules[connectionId] = later;
            _changedElsewhere(connectionId);
          case (_, null):
            _forgetHere('schedules', connectionId);
        }
        await _saveSchedules(userId);
      });
    } catch (error, stacktrace) {
      if (!job.current) return .done;
      // a seal that failed is no news of the network: it never goes
      final sealing = error is KeyFailure || error is KeyMismatch;
      if (sealing ? null : _passing(error) case final JobOutcome passing) return passing;
      // refused, or never sealed: said to the coach once, and the server's
      // copy back; none, where the server says it was removed
      onError?.call(error, stacktrace: stacktrace);
      final removed = error is ServerRefusal && error.code == 'schedule_removed';
      await _inTurn(userId, () async {
        if (!identical(_owedSchedules[connectionId], owed)) return;
        _forgetHere('owedSchedules', connectionId);
        await _saveOwedSchedules(userId);
        switch (owed.previous) {
          case final CheckInSchedule previous when !removed:
            _schedules[connectionId] = previous;
          case _:
            _forgetHere('schedules', connectionId);
        }
        await _saveSchedules(userId);
        if (!_scheduleRefusals.isClosed) _scheduleRefusals.add(connectionId);
      });
    }
    if (job.current) await _show();
    return .done;
  }

  /// Whether this client wants to be reminded when [connectionId]'s check-in
  /// is due: the choice is kept here at once, and the server is owed it, as
  /// far as Body and Your coach let it remind at all ([remindersAllowed]).
  Future<void> setReminders(String connectionId, {required bool on}) async {
    final userId = _userId;
    if (userId == null) return;
    await _inTurn(userId, () async {
      _choices[connectionId] = (on: on, at: _now().toUtc());
      await _saveChoices(userId);
      // owed only while the server may remind: before, settling owes it
      if (_allowed ?? false) _owe(connectionId, offToo: true);
      // a choice made now supersedes whatever was owed of an older one
      if (_reminders[connectionId] == null) _forgetHere('owed', connectionId);
      await _saveOwed(userId);
      if ((_schedules[connectionId], _reminders[connectionId]) case (
        final CheckInSchedule schedule,
        (:final on, at: _),
      )) {
        _schedules[connectionId] = _copy(schedule, reminders: on);
        await _saveSchedules(userId);
      }
    });
    await _show();
    _written(fresh: {'remind:$connectionId'});
  }

  Future<void> _show() async {
    final userId = _userId;
    if (userId == null) return;
    // what the device holds, shown at once: opening comes after
    _publish(userId);
    // copies: a schedule set or a check-in taken back meanwhile changes these
    // under the awaits
    for (final schedule in [..._schedules.values]) {
      if (_openedSchedules[schedule.connectionId]?.$1 == schedule.content) continue;
      final peers = _heldPeersFor(schedule.connectionId);
      if (peers == null) continue;
      try {
        final [opened] = await _cipher.openForTwo(peers.threadId, _scheduleKind, [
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
        if (read is StillLocked) _guarded(_ask(peers, schedule.connectionId, peers.coachId, schedule.content));
        // read and written in turn: two shows at once would each keep only
        // their own
        if (read case OpenedTo(value: final fields)) await _inTurn(userId, () => _keepOpened(userId, schedule, fields));
      } catch (error, stacktrace) {
        onError?.call(error, stacktrace: stacktrace);
      }
    }
    // the check-ins
    final kept = _stored.values.where((each) => !each.deleted).toList();
    for (final (:checkIn, pending: _, deleted: _) in kept) {
      if (_openedCheckIns[checkIn.id]?.$1 == checkIn.content) continue;
      final peers = _heldPeersFor(checkIn.connectionId);
      if (peers == null) continue;
      // a client's own numbers open only with Body on
      if (!valuesAllowed && peers.coachId != userId) continue;
      try {
        final [opened] = await _cipher.openForTwo(peers.threadId, _checkInKind, [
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
        if (read is StillLocked) _guarded(_ask(peers, checkIn.id, checkIn.clientId, checkIn.content));
      } catch (error, stacktrace) {
        onError?.call(error, stacktrace: stacktrace);
      }
    }
    if (userId != _userId) return;
    _publish(userId);
  }

  /// What is shown, from what is held and opened so far.
  void _publish(String userId) {
    final kept = _stored.values.where((each) => !each.deleted).toList();
    // a schedule sealed anew elsewhere, now opened: changed only if it asks
    // for other fields
    for (final connectionId in [..._fieldsBefore.keys]) {
      final before = _fieldsBefore[connectionId]!;
      final schedule = _schedules[connectionId];
      if (_openedSchedules[connectionId]
          case (
            final String content,
            OpenedTo<List<BodyField>>(value: final List<BodyField> fields),
          )
          when content == schedule?.content) {
        _fieldsBefore.remove(connectionId);
        final same = fields.length == before.length && fields.indexed.every((each) => each.$2 == before[each.$1]);
        if (!same) _elsewhere[connectionId] = (_elsewhere[connectionId] ?? 0) + 1;
      }
    }
    _requests = {
      for (final schedule in _schedules.values)
        schedule.connectionId: CheckInRequest(
          schedule: schedule,
          fields: switch (_openedSchedules[schedule.connectionId]) {
            (final String content, final Sealed<List<BodyField>> opened) when content == schedule.content => opened,
            // changed elsewhere, and the read that brought it still on its way
            // to opening it: shown as last opened, never as unopened, until then
            (_, final OpenedTo<List<BodyField>> opened) when _reading => opened,
            _ => const StillLocked(),
          },
          readOn: _readOn,
          paused: _pausedOf?.call(schedule.connectionId) ?? false,
          stale: switch (_openedSchedules[schedule.connectionId]) {
            (final String content, OpenedTo()) => content != schedule.content && _reading,
            _ => false,
          },
          asCoach: switch (_sideFor(schedule.connectionId)) {
            (:final coachId, clientId: _, fingerprint: _) => coachId == userId,
            null => null,
          },
          unreached: _unreachable.contains(schedule.connectionId) && _openedSchedules[schedule.connectionId] == null,
          answered: {
            // and one taken back whose removal the server refused: the coach
            // still has it, so its date is not open again
            for (final (:checkIn, pending: _, deleted: _) in [
              ...kept,
              ..._stored.values.where((each) => each.deleted && _refused.contains(each.checkIn.id)),
            ])
              if ((checkIn.connectionId, checkIn.dueOn) case (final id, final DateTime due)
                  when id == schedule.connectionId)
                DateTime(due.year, due.month, due.day),
            for (final draft in _drafts.values)
              if ((draft.connectionId, draft.dueOn) case (final id, final DateTime due)
                  when id == schedule.connectionId)
                DateTime(due.year, due.month, due.day),
          },
        ),
    };
    // and a take-back the server refused: the coach still has it, so it
    // stays, said, until a try again lands
    final unremoved = _stored.values.where(
      (each) => each.deleted && each.pending && _refused.contains(each.checkIn.id),
    );
    final all = [
      for (final (:checkIn, :pending, :deleted) in [...kept, ...unremoved])
        SentCheckIn(
          checkIn: checkIn,
          pending: pending,
          removing: deleted,
          refused: pending && _refused.contains(checkIn.id),
          opened: switch (_openedCheckIns[checkIn.id]) {
            (final String content, final opened) when content == checkIn.content => opened,
            _ => const StillLocked(),
          },
        ),
      // written here and not sealed yet: sent, as far as its writer is concerned
      for (final draft in _drafts.values)
        SentCheckIn(
          checkIn: CheckIn(
            id: draft.id,
            connectionId: draft.connectionId,
            clientId: userId,
            dueOn: draft.dueOn,
            content: '',
            sentAt: draft.at,
            updatedAt: draft.at,
          ),
          pending: true,
          // one that won't seal says so, rather than waiting for ever
          refused: _refused.contains(draft.id),
          opened: OpenedTo((values: draft.values, note: draft.note)),
        ),
    ]..sort((a, b) => b.checkIn.sentAt.compareTo(a.checkIn.sentAt));
    // by connection, newest first in each
    final sent = {
      for (final connectionId in {for (final each in all) each.checkIn.connectionId})
        connectionId: [
          for (final each in all)
            if (each.checkIn.connectionId == connectionId) each,
        ],
    };
    _sent = sent;
    notifyListeners();
  }

  final _askedFor = <String>{};

  /// Asks once a session for [id]'s key: the keys' own throttle keeps asking
  /// once in a while after. Not while the server is out of reach, so the ask
  /// comes once it is.
  Future<void> _ask(CheckInPeers peers, String id, String senderId, String content) async {
    // marked once the ask went: with the keys not running it goes nowhere,
    // and their start shows everything again, asking then
    if (!_remote.allowed || !_cipher.keysRunning || _askedFor.contains(id)) return;
    await _cipher.askForTwo(peers.threadId, [
      (id: id, connectionId: '', senderId: senderId, content: content),
    ], fingerprint: peers.fingerprint);
    _askedFor.add(id);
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

  /// Keeps what [schedule] asked for, as opened here.
  Future<void> _keepOpened(String userId, CheckInSchedule schedule, List<BodyField> fields) async {
    try {
      final opened = await _local.getOpenedSchedules(userId);
      opened[schedule.connectionId] = {
        'content': schedule.content,
        'f': [for (final field in fields) field.toFields()],
      };
      await _local.storeOpenedSchedules(userId, opened);
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
    }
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
    _threads.clear();
    _unreachable.clear();
    _reminders = {};
    _choices = {};
    _drafts = {};
    _owedSchedules = {};
    _worker.drain();
    _hasRead = false;
    _heldFor = null;
    _holding = null;
    _unread.clear();
    _gone.clear();
    _allowedHere = null;
    _requests = {};
    _sent = {};
    _refused.clear();
    _saidParked.clear();
    _feedsRead.clear();
    _feedsFailed.clear();
    for (final connectionId in [..._walks.keys]) {
      _walked(connectionId, all: true);
    }
    _pagesBegun.clear();
    _feedPagesOut.clear();
    _feedReadsDone.clear();
    _feedReadAt.clear();
    _readOn = null;
    _elsewhere.clear();
    _fieldsBefore.clear();
    _askedFor.clear();
    _loading = null;
    _status = .idle;
    _reading = false;
    _offline = false;
  }

  @override
  void onSignOut() {
    _forget();
    _userId = null;
    _session++;
    notifyListeners();
  }

  var _disposed = false;

  /// Owed work finishing after the app let go of this tells nobody.
  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _sides?.removeListener(_sidesChanged);
    _keysRunning?.removeListener(_keysChanged);
    _keys.cancel();
    _forget();
    // a job's answer on its way is for no one
    _session++;
    _worker.dispose();
    unawaited(_scheduleRefusals.close());
    super.dispose();
  }
}

/// A check-in written here before it could be sealed: what its writer wrote,
/// kept on this device only, as any health value kept here is.
/// A coach's schedule change made here, owed to the server: [put] the
/// schedule to put, or none for a stop; [previous] the copy it replaced, as
/// the server had it, to put back on a refusal.
final class _OwedSchedule {
  final CheckInSchedule? put;

  /// What [put] asks for: for one kept unsealed, no thread held when it was
  /// set, what its job seals. Field names, never values.
  final List<BodyField>? fields;
  final CheckInSchedule? previous;
  final DateTime at;

  const new({this.put, this.fields, this.previous, required this.at});

  static _OwedSchedule? parse(Map<String, dynamic> fields) {
    try {
      return _OwedSchedule(
        put: switch (fields['put']) {
          final Map put => CheckInSchedule.fromJson(put),
          _ => null,
        },
        fields: switch (fields['f']) {
          final List asked => CheckIns._fieldsOf(asked),
          _ => null,
        },
        previous: switch (fields['previous']) {
          final Map previous => CheckInSchedule.fromJson(previous),
          _ => null,
        },
        at: DateTime.parse(fields['at'] as String),
      );
    } on Object {
      return null;
    }
  }

  Map<String, dynamic> toFields() => {
    'put': ?put?.toMap(),
    if (fields case final List<BodyField> fields) 'f': [for (final field in fields) field.toFields()],
    'previous': ?previous?.toMap(),
    'at': at.toUtc().toIso8601String(),
  };
}

class _Draft {
  final String id;
  final String connectionId;
  final DateTime? dueOn;
  final Map<BodyField, double> values;
  final String? note;
  final DateTime at;

  const new({
    required this.id,
    required this.connectionId,
    this.dueOn,
    required this.values,
    this.note,
    required this.at,
  });

  Map<String, dynamic> toFields() {
    return {
      'id': id,
      'c': connectionId,
      if (dueOn case final DateTime due) 'd': due.toIso8601String(),
      'v': [
        for (final MapEntry(key: field, :value) in values.entries) {...field.toFields(), 'v': value},
      ],
      'n': ?note,
      'at': at.toIso8601String(),
    };
  }

  /// [fields] as a draft, or null for one that no longer reads.
  static _Draft? parse(Map<String, dynamic> fields) {
    return switch (fields) {
      {'id': final String id, 'c': final String connectionId, 'v': final List values, 'at': final String at}
          when DateTime.tryParse(at) != null =>
        _Draft(
          id: id,
          connectionId: connectionId,
          dueOn: switch (fields['d']) {
            final String day => DateTime.tryParse(day),
            _ => null,
          },
          values: {
            for (final each in values)
              if (each is Map)
                if ((BodyField.parse(each.cast<String, dynamic>()), each['v']) case (
                  final BodyField field,
                  final num value,
                ))
                  field: value.toDouble(),
          },
          note: fields['n'] as String?,
          at: DateTime.parse(at),
        ),
      _ => null,
    };
  }
}
