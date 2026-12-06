part of '../device_keys.dart';

/// Which end of a comparison this device is.
enum ComparisonRole {
  /// It asked: a device already trusted, letting another in.
  initiator,

  /// It was asked.
  responder,
}

/// Why a comparison failed.
enum ComparisonFailure {
  /// The other device's key isn't the one it committed to first: something
  /// between the two changed it.
  commitment,

  /// The other device's proof doesn't match its keys as the server lists
  /// them: the server handed out keys that aren't that device's.
  keys,

  /// The other device couldn't be reached.
  unreachable,

  /// Nothing came back in time.
  timeout,

  /// This device let the other one in, and the other never said it let this
  /// one in: it ended, or went quiet, after this side was done.
  unconfirmed,

  /// Both let each other in, and the vouch didn't reach the server: the
  /// account's other devices hear of it once it does, tried again on its own.
  vouch,
}

/// Where a comparison stands.
sealed class ComparisonPhase {
  const new();
}

/// Waiting for the other device: its answer, or its key.
final class ComparisonWaiting extends ComparisonPhase {
  const new();
}

/// The code both screens show: three numbers, and the same as emoji indices.
final class ComparisonCode extends ComparisonPhase {
  final List<int> decimals;
  final List<int> emoji;

  const new({required this.decimals, required this.emoji});
}

/// Both sides said the codes match, each proved its keys to the other, and
/// each said it let the other in.
final class ComparisonDone extends ComparisonPhase {
  const new();
}

/// It ended without letting both in, for [reason].
final class ComparisonFailed extends ComparisonPhase {
  final ComparisonFailure reason;

  const new(this.reason);
}

/// Either side said no, or the other one was busy.
final class ComparisonCancelled extends ComparisonPhase {
  const new();
}

/// One comparison as a screen shows it.
class CodeComparison {
  /// The comparison's own id: what a screen opened for it is bound to.
  final String id;

  /// The other device.
  final String deviceId;

  /// Whose the other device is: the account itself, for one of its own, or
  /// the other person of a conversation, checked in person (#763).
  final String? userId;
  final ComparisonRole role;
  final ComparisonPhase phase;

  /// Whether the person said here that the codes match, while the other side
  /// hasn't yet.
  final bool confirmed;

  /// The comparison this one took the place of: both devices asked each
  /// other, and this is the one they both keep. A screen opened for that one
  /// goes on with this one.
  final String? replaced;

  /// Whether the other device is someone else's: nothing is let in, the
  /// device is checked.
  final bool inPerson;

  const new({
    required this.id,
    required this.deviceId,
    required this.role,
    required this.phase,
    this.userId,
    this.inPerson = false,
    this.confirmed = false,
    this.replaced,
  });

  /// Whether it is still on its way.
  bool get running => switch (phase) {
    ComparisonWaiting() || ComparisonCode() => true,
    ComparisonDone() || ComparisonFailed() || ComparisonCancelled() => false,
  };
}

/// Letting a second device of the account's in by comparing a code (#555).
///
/// A device already trusted [start]s with another of the account's devices;
/// both show the same code, and once the person says on each that it
/// matches ([confirm]), each proves its keys to the other under the shared
/// secret. What checks out is remembered on both, and vouched for on the
/// server, so the account's own keys reach the new device from then on. Each
/// side says when it let the other in, and shows it done only once the other
/// said the same.
///
/// Everything travels through the queue, sealed, one device to one device.
/// While one runs, and for a while after it is done, each side reads its
/// queue every two seconds, whether or not a push says to (#734). So does one
/// that may be asked ([expectAsk]).
/// The device that will see the other's key first commits to its own before
/// it sees it, so whoever moves the keys can't grind a key until the codes
/// match ([Comparison]).
///
/// The same comparison checks a device of the other person's in a
/// conversation, when the two meet (#763): nothing is let in and nothing is
/// vouched for on the server, each device remembers the other's keys as
/// checked. Its code and proofs are bound to both people as well as both
/// devices, under a context of its own, so neither kind passes for the other.
///
/// Memory only: a restart abandons it. One at a time, and gone after five
/// minutes. A device said no to twice in ten minutes is said no to for the
/// next ten without asking: asking again is not a reason to be asked again.
class DeviceApproval with ChangeNotifier implements ValueListenable<CodeComparison?> {
  final DeviceKeys _keys;

  new _(this._keys);

  static const _startKind = 'compare_start';
  static const _keyKind = 'compare_key';
  static const _macKind = 'compare_mac';
  static const _doneKind = 'compare_done';
  static const _cancelKind = 'compare_cancel';
  static const _kinds = [_startKind, _keyKind, _macKind, _doneKind, _cancelKind];

  /// Names a comparison's code and proofs, bound to both devices.
  static const _context = 'heart-of.me/compare/v1';

  /// The same between two people's devices, bound to both people too (#763).
  static const _personContext = 'heart-of.me/compare-person/v1';

  static const _life = Duration(minutes: 5);

  /// How often the queue is read without a push: one may be late or never
  /// come, and then both sides would wait for the other.
  static const _every = Duration(seconds: 2);

  /// How many more reads once this side is done: what the other side holds,
  /// its thread and note keys, is sent after it says it is done.
  static const _after = 15;

  /// How long two refusals of the same device keep it from asking again.
  static const _quiet = Duration(minutes: 10);

  /// Reading the account's devices again, when it fails on the way to a
  /// proof: then the comparison fails.
  static const _retries = [Duration(seconds: 1), Duration(seconds: 2), Duration(seconds: 4)];

  _Comparing? _current;
  CodeComparison? _value;

  /// When this device last said no to each device that asked, the last two.
  final _declines = <String, List<DateTime>>{};

  /// The comparison running, or the last one, until [dismiss].
  @override
  CodeComparison? get value => _value;

  /// Starts comparing a code with [deviceId], one of the account's other
  /// devices, or one of [userId]'s, the other person of a conversation, to
  /// check it in person (#763): [value] is the new comparison as soon as
  /// this returns, and the future completes once the other device was asked.
  ///
  /// Throws [StateError] at once, before anything begins, while another
  /// comparison runs, while keys are off, or for this device itself.
  Future<void> start(String deviceId, {String? userId}) {
    final run = _keys._run;
    final device = run?.device;
    if (run == null || device == null) throw StateError('device keys are off');
    if (_current case _Comparing(ended: false)) throw StateError('a comparison is already running');
    if (deviceId == device.id) throw StateError('a device does not compare with itself');
    final comparing = _begin(
      run,
      id: _keys._newId(),
      userId: userId ?? run.userId,
      deviceId: deviceId,
      role: .initiator,
      comparison: _guard(Comparison.start),
    );
    return _send(comparing, _startKind, {'commitment': comparing.comparison.commitment});
  }

  /// The person says the codes match: this device proves its keys to the
  /// other, and lets it in once the other's proof checks out. [id] names the
  /// comparison meant, as for [deny]: a screen left open on one never says
  /// yes to the next.
  Future<void> confirm({String? id}) async {
    final comparing = _current;
    if (comparing == null || comparing.ended || comparing.info == null || comparing.confirmed) return;
    if (id != null && comparing.id != id) return;
    comparing.confirmed = true;
    _show(comparing, _value!.phase);
    final run = comparing.run;
    final keys = run.sealbox.accountKeys(run.device!.account);
    final mac = _guard(
      () => comparing.comparison.mac(_keyPair(keys.identityKey, keys.signingKey), comparing.info!),
    );
    if (!await _send(comparing, _macKind, {'mac': mac}) || !_live(comparing)) return;
    if (comparing.verified != null) await _complete(comparing);
  }

  /// The person says the codes don't match, or doesn't want to compare: ended
  /// on both. [id] names the comparison meant, so a screen left open on one
  /// never ends the next; without it, the one running.
  ///
  /// Once both proofs checked out and this device is letting the other in,
  /// it is too late to say no: that finishes.
  Future<void> deny({String? id}) async {
    final comparing = _current;
    if (comparing == null || comparing.ended || comparing.completing) return;
    if (id != null && comparing.id != id) return;
    // one it asked for itself, and went on with as the other's, is not refused
    if (comparing.role == .responder && comparing.replaced == null) _declined(comparing.deviceId);
    _finish(comparing, const ComparisonCancelled());
    await _cancel(comparing.run, comparing.userId, comparing.deviceId, comparing.id);
  }

  /// Forgets one that ended: [id]'s, or whichever it was.
  void dismiss({String? id}) {
    if (_current case _Comparing(ended: false)) return;
    if (id != null && _value?.id != id) return;
    _current = null;
    _value = null;
    notifyListeners();
  }

  /// Gone with the keys: whatever was on its way ends here, and nothing more
  /// is sent.
  @override
  void dispose() {
    if (_disposed) return;
    if (_current case final _Comparing comparing when !comparing.ended) _end(comparing);
    _current = null;
    _value = null;
    _disposed = true;
    _pace();
    super.dispose();
  }

  /// The run ended: whatever was on its way is dropped.
  void _abandon() {
    final comparing = _current;
    if (comparing != null && !comparing.ended) _end(comparing);
    _remaining = 0;
    _pace();
    if (comparing == null) return;
    _current = null;
    _value = null;
    notifyListeners();
  }

  _Comparing _begin(
    _Run run, {
    required String id,
    required String userId,
    required String deviceId,
    required ComparisonRole role,
    required Comparison comparison,
    String? theirCommitment,
    String? replaced,
  }) {
    final comparing = _Comparing(
      run: run,
      id: id,
      userId: userId,
      deviceId: deviceId,
      role: role,
      comparison: comparison,
      theirCommitment: theirCommitment,
      replaced: replaced,
    );
    comparing.timer = Timer(_life, () => _expire(comparing));
    _current = comparing;
    _remaining = 0;
    _pace();
    _show(comparing, const ComparisonWaiting());
    return comparing;
  }

  /// Reading the queue every so often, while there is something to wait for.
  Timer? _poll;
  bool _polling = false;

  /// Reads left after a comparison ended here.
  int _remaining = 0;

  /// Screens another device may be about to ask.
  int _expecting = 0;

  /// What went wrong since the reading began, each told once: an outage would
  /// be told every two seconds.
  final _told = <Object>{};

  /// Whether the read on its way told of something.
  bool _failed = false;

  bool _disposed = false;

  /// Whether the app is in front. Behind, nothing is read: coming back reads
  /// what arrived.
  bool inFront = true;

  /// Reads the queue until the returned callback is called: a screen where
  /// another device asking is what the person is there for.
  void Function() expectAsk() {
    _expecting++;
    _pace();
    var over = false;
    return () {
      if (over) return;
      over = true;
      _expecting--;
      _pace();
    };
  }

  /// Starts the reads, or stops them, as something waits for them or nothing
  /// does.
  void _pace() {
    final running = switch (_current) {
      _Comparing(ended: false) => true,
      _ => false,
    };
    switch ((!_disposed && (running || _expecting > 0 || _remaining > 0), _poll)) {
      case (true, null):
        _told.clear();
        _poll = Timer.periodic(_every, (_) => unawaited(_read()));
      case (false, final Timer poll):
        poll.cancel();
        _poll = null;
      case _:
        break;
    }
  }

  /// Reads what waits for this device, one read at a time.
  Future<void> _read() async {
    if (_polling || !inFront) return;
    if (_remaining > 0) _remaining--;
    final run = _keys._run;
    if (run == null) return _pace();
    _polling = true;
    _failed = false;
    try {
      await _keys._receive(run, polled: true, report: _reportOnce);
      // the rest of the keys may follow
      if (run.received && _remaining > 0) _remaining = _after;
      // through again: what goes wrong next is told again
      if (!_failed) _told.clear();
    } on _Stopped {
      // stopped on the way: nothing is left to read for
    } catch (error, stacktrace) {
      // the next one reads again, and the timeout ends what never gets through
      _reportOnce(error, stacktrace);
    } finally {
      _polling = false;
      _pace();
    }
  }

  void _reportOnce(Object error, [StackTrace? stacktrace]) {
    final kind = switch (error) {
      ServerRefusal(:final code) => code,
      KeyFailure(:final code) => code,
      _ => error.runtimeType,
    };
    _failed = true;
    if (_told.add(kind)) _keys._report(error, stacktrace);
  }

  /// Whether [comparing] is still the one running here: every step that
  /// waited on something checks before it goes on.
  bool _live(_Comparing comparing) => !comparing.ended && identical(comparing, _current);

  void _show(_Comparing comparing, ComparisonPhase phase) {
    if (!identical(comparing, _current)) return;
    _value = CodeComparison(
      id: comparing.id,
      deviceId: comparing.deviceId,
      userId: comparing.userId,
      inPerson: comparing.inPerson,
      role: comparing.role,
      phase: phase,
      confirmed: comparing.confirmed,
      replaced: comparing.replaced,
    );
    notifyListeners();
  }

  void _end(_Comparing comparing) {
    comparing
      ..ended = true
      ..timer?.cancel()
      ..retry?.cancel();
    if (comparing.completed) _remaining = _after;
    _pace();
    try {
      comparing.comparison.end();
    } on SealboxException {
      // already gone in the library: nothing to end
    }
  }

  void _finish(_Comparing comparing, ComparisonPhase phase) {
    if (comparing.ended) return;
    _end(comparing);
    _show(comparing, phase);
  }

  Future<void> _fail(_Comparing comparing, ComparisonFailure reason) async {
    if (comparing.ended || comparing.completing) return;
    _finish(comparing, ComparisonFailed(reason));
    await _cancel(comparing.run, comparing.userId, comparing.deviceId, comparing.id);
  }

  void _expire(_Comparing comparing) {
    if (comparing.ended) return;
    if (!comparing.completing) return unawaited(_fail(comparing, .timeout));
    // letting the other in finishes; whether the other said it let this one
    // in is settled once it has
    comparing.expired = true;
    _settle(comparing);
  }

  /// Once this side let the other in: done when the other said the same,
  /// failed when it ended or went quiet, and still waiting otherwise.
  void _settle(_Comparing comparing) {
    if (comparing.ended || !comparing.completed) return;
    if (comparing.theyCancelled || (comparing.expired && !comparing.theyDone)) {
      // no cancel goes back: this side said it was done
      return _finish(comparing, const ComparisonFailed(.unconfirmed));
    }
    if (!comparing.theyDone) return;
    _finish(comparing, switch (comparing.vouchFailed) {
      true => const ComparisonFailed(.vouch),
      false => const ComparisonDone(),
    });
  }

  /// Sends [kind] to the other device. A send that reaches nothing fails the
  /// comparison; answers whether it went.
  Future<bool> _send(_Comparing comparing, String kind, Map<String, String> payload) async {
    try {
      final reached = await _deliver(comparing.run, comparing.userId, comparing.deviceId, kind, {
        'c': comparing.id,
        ...payload,
      });
      if (reached) return true;
    } catch (error, stacktrace) {
      _keys._report(error, stacktrace);
    }
    if (!comparing.ended) _finish(comparing, const ComparisonFailed(.unreachable));
    return false;
  }

  Future<bool> _deliver(_Run run, String userId, String deviceId, String kind, Map<String, String> payload) async {
    final reached = await _keys.deliver(
      userId: userId,
      kind: kind,
      payload: jsonEncode(payload),
      to: (device) => device.id == deviceId,
      // a public key, a proof and an id: nothing a device that matched no
      // fingerprint mustn't see, and comparing is how it comes to be checked
      unchecked: userId != run.userId,
    );
    return reached.contains(deviceId);
  }

  /// Tells the other device it ended, as far as it can be told.
  Future<void> _cancel(_Run run, String userId, String deviceId, String id) {
    return _tell(run, userId, deviceId, _cancelKind, id);
  }

  /// Sends [kind] with nothing but the comparison's id, as far as it goes:
  /// what doesn't arrive, the other side's timeout ends.
  Future<void> _tell(_Run run, String userId, String deviceId, String kind, String id) async {
    try {
      await _deliver(run, userId, deviceId, kind, {'c': id});
    } on _Stopped {
      // stopped on the way: the other side times out
    } catch (error, stacktrace) {
      _keys._report(error, stacktrace);
    }
  }

  /// The person said no to [deviceId] asking.
  void _declined(String deviceId) {
    final times = [...?_declines[deviceId], _keys._now()];
    _declines[deviceId] = times.skip(max(0, times.length - 2)).toList();
  }

  /// Whether [deviceId] was said no to twice within [_quiet], the last time
  /// less than [_quiet] ago.
  bool _throttled(String deviceId) {
    return switch (_declines[deviceId]) {
      [final first, final last] => last.difference(first) <= _quiet && _keys._now().difference(last) < _quiet,
      _ => false,
    };
  }

  /// Takes what the other device sent.
  Future<void> _take(KeyDelivery delivery) async {
    final run = _keys._run;
    if (run == null) throw StateError('device keys are off');
    final payload = _decodeMap(delivery.payload);
    final id = switch (payload) {
      {'c': final String id} => id,
      _ => null,
    };
    if (id == null) {
      _keys._report(const KeyFailure('unreadable_comparison'));
      return;
    }
    if (delivery.kind == _startKind) return _asked(run, delivery, id, payload!);
    // only what belongs to the one running here: anything else is from one
    // that ended, here or on the other side, or never was, and says nothing
    final comparing = _current;
    if (comparing == null ||
        comparing.ended ||
        comparing.id != id ||
        comparing.deviceId != delivery.fromDeviceId ||
        comparing.userId != delivery.fromUserId) {
      // an answer to one this device no longer runs, as after a restart: the
      // other side would wait for the rest until it timed out
      // Only among the account's own: to someone else's device that names a
      // comparison this one doesn't run, nothing is read, kept or said (#763)
      final own = delivery.fromUserId == run.userId;
      if (own && delivery.kind == _keyKind && !_disposed) {
        await _cancel(run, delivery.fromUserId, delivery.fromDeviceId, id);
      }
      return;
    }
    switch ((delivery.kind, payload)) {
      case (_keyKind, {'key': final String key}):
        await _keyed(comparing, key);
      case (_macKind, {'mac': final String mac}):
        await _proved(comparing, mac);
      case (_cancelKind, _) when comparing.completing:
        comparing.theyCancelled = true;
        _settle(comparing);
      case (_cancelKind, _):
        _finish(comparing, const ComparisonCancelled());
      case (_doneKind, _):
        comparing.theyDone = true;
        _settle(comparing);
        // the other side's vouch is on the server now: read it. Between two
        // people nothing was vouched for
        if (!comparing.inPerson) await _keys.devicesOf(run.userId);
      case _:
        _keys._report(const KeyFailure('unreadable_comparison'));
    }
  }

  /// Another device asked to compare: this one answers with its key.
  Future<void> _asked(_Run run, KeyDelivery delivery, String id, Map payload) async {
    final commitment = switch (payload) {
      {'commitment': final String commitment} => commitment,
      _ => null,
    };
    // one asked before a restart, or long enough ago that the other side
    // gave up: dropped
    final at = _timeOf(id);
    if (commitment == null || at == null || _keys._now().difference(at).abs() > _life) return;
    // someone else's device (#763): only one the server lists as theirs to
    // this account, which it does for the other person of a conversation and
    // for nobody else. Anything else is dropped without a word
    final foreign = delivery.fromUserId != run.userId;
    if (foreign) {
      switch (await _lists(run, delivery.fromUserId, delivery.fromDeviceId)) {
        case true:
          break;
        case false:
          _keys._report(const KeyFailure('foreign_comparison'));
          return;
        // their list couldn't be read: nothing is wrong with the ask, and
        // the other side hears it ended where it would wait out its time
        case null:
          await _cancel(run, delivery.fromUserId, delivery.fromDeviceId, id);
          return;
      }
    }
    // both asked each other: both keep the same one, the one with the smaller
    // id, and the other is dropped without a word
    final crossed = switch (_current) {
      final _Comparing mine
          when !mine.ended && mine.role == .initiator && mine.info == null && mine.deviceId == delivery.fromDeviceId =>
        mine,
      _ => null,
    };
    if (crossed != null) {
      if (crossed.id.compareTo(id) <= 0 || await _cancelled(run, id) || !_live(crossed)) return;
      _end(crossed);
      // the other side runs [id], unless it ended it: then it may have taken
      // this device's
      await _cancel(run, crossed.userId, crossed.deviceId, crossed.id);
    }
    // said no to twice just now: no again, without asking the person, or
    // busy with another, which goes on
    final busy = switch (_current) {
      _Comparing(ended: false) => true,
      _ => false,
    };
    if (busy || (crossed == null && _throttled(delivery.fromDeviceId))) {
      await _cancel(run, delivery.fromUserId, delivery.fromDeviceId, id);
      return;
    }
    final comparing = _begin(
      run,
      id: id,
      userId: delivery.fromUserId,
      deviceId: delivery.fromDeviceId,
      role: .responder,
      comparison: _guard(Comparison.start),
      theirCommitment: commitment,
      replaced: crossed?.id,
    );
    await _send(comparing, _keyKind, {'key': comparing.comparison.publicKey});
  }

  /// Whether the server lists [deviceId] among [userId]'s devices, as it
  /// lists them to this account: by the list the queue was just read
  /// against, which is the one that let the ask through, and read again only
  /// when none is kept or it is older than a comparison lasts. Null when it
  /// can't be read.
  Future<bool?> _lists(_Run run, String userId, String deviceId) async {
    if (run.listed[userId] case (:final at, :final devices) when _keys._now().difference(at).abs() <= _life) {
      return devices.any((each) => each.id == deviceId);
    }
    try {
      final devices = await _keys._serial(run, () => _keys._listed(run, userId));
      return devices.any((each) => each.id == deviceId);
    } on _Stopped {
      rethrow;
    } on Exception {
      return null;
    }
  }

  /// Whether the other side's end of [id] already waits to be handed over.
  Future<bool> _cancelled(_Run run, String id) async {
    final waiting = await _keys._serial(run, run.inbox);
    return waiting.any((each) => each.kind == _cancelKind && _decodeMap(each.payload)?['c'] == id);
  }

  /// The other device's key: the code is ready.
  Future<void> _keyed(_Comparing comparing, String key) async {
    if (comparing.info != null) return;
    try {
      _guard(() => comparing.comparison.establish(key, theirCommitment: comparing.theirCommitment));
    } on KeyFailure catch (failure) {
      _keys._report(failure);
      return _fail(comparing, switch (failure.code) {
        'commitment_mismatch' => .commitment,
        _ => .keys,
      });
    }
    // the side that asked sends its own key only now, after the other's
    if (comparing.role == .initiator) {
      if (!await _send(comparing, _keyKind, {'key': comparing.comparison.publicKey}) || !_live(comparing)) return;
    }
    final own = comparing.run.device!.id;
    final (mine, theirs) = (comparing.run.userId, comparing.userId);
    final info = comparing.info = switch ((comparing.inPerson, comparing.role)) {
      (false, .initiator) => [_context, own, comparing.deviceId],
      (false, .responder) => [_context, comparing.deviceId, own],
      // between two people: both of them, and both devices, asker first
      (true, .initiator) => [_personContext, mine, own, theirs, comparing.deviceId],
      (true, .responder) => [_personContext, theirs, comparing.deviceId, mine, own],
    }.join('\n');
    final code = _guard(() => comparing.comparison.code(info));
    _show(comparing, ComparisonCode(decimals: code.decimals, emoji: code.emoji));
  }

  /// The other device's proof of its keys, checked against its keys as the
  /// account's device list has them. A list that can't be read is read again
  /// a few times, a little later each, before the comparison fails.
  Future<void> _proved(_Comparing comparing, String mac, {int attempt = 0}) async {
    final info = comparing.info;
    if (info == null) return _fail(comparing, .keys);
    final List<CryptoDevice> listed;
    try {
      listed = switch (comparing.inPerson) {
        false => [for (final each in (await _keys.devicesOf(comparing.run.userId)).devices) each.device],
        // the other person's, as the server lists them now: the proof is
        // what says the keys are that device's, the list only which keys
        true => await _keys._serial(comparing.run, () => _keys._listed(comparing.run, comparing.userId)),
      };
    } on _Stopped {
      rethrow;
    } catch (error, stacktrace) {
      if (!_live(comparing)) return;
      if (attempt >= _retries.length) {
        _keys._report(error, stacktrace);
        return _fail(comparing, .unreachable);
      }
      comparing.retry = Timer(_retries[attempt], () {
        unawaited(
          _proved(comparing, mac, attempt: attempt + 1).catchError((Object error, StackTrace stacktrace) {
            // stopped on the way, or worse: it ends here
            if (error is! _Stopped) _keys._report(error, stacktrace);
          }),
        );
      });
      return;
    }
    if (!_live(comparing)) return;
    final device = listed.where((each) => each.id == comparing.deviceId).firstOrNull;
    final valid = switch (device) {
      final CryptoDevice device => _verify(comparing, device, mac, info),
      null => false,
    };
    if (!valid) return _fail(comparing, .keys);
    comparing.verified = device;
    if (comparing.confirmed) await _complete(comparing);
  }

  bool _verify(_Comparing comparing, CryptoDevice device, String mac, String info) {
    try {
      return comparing.comparison.verifyMac(_keysOf(device), info, mac);
    } on SealboxException {
      return false;
    }
  }

  /// Both sides said the codes match, and the other's proof checked out: the
  /// other device is in. From here a no or the timeout no longer ends it.
  Future<void> _complete(_Comparing comparing) async {
    final device = comparing.verified;
    if (device == null || !_live(comparing) || comparing.completing) return;
    comparing.completing = true;
    final run = comparing.run;
    try {
      await _keys._serial(run, () async {
        return switch (comparing.inPerson) {
          false => run.saveCompared(device.id, _keysOf(device)),
          true => run.saveComparedWith(comparing.userId, device.id, _keysOf(device)),
        };
      });
      // every share reads the devices again, and reaches this one
      run.sharedAt.clear();
      // and a request for keys may reach it now
      run.unreachedAt.clear();
      // vouched for on the server too, for the account's other devices and
      // for the people it shares keys with: by whichever side finds it not
      // vouched for yet. Never someone else's device: only its owner's
      // devices sign for it, and what this one checked stays on this one
      if (!comparing.inPerson && device.vouchedBy == null) {
        try {
          await _keys.vouchFor(device);
        } on _Stopped {
          rethrow;
        } catch (error, stacktrace) {
          // trusted here all the same, and owed: tried again until it lands
          _keys._report(error, stacktrace);
          comparing.vouchFailed = true;
          await _keys._serial(run, () async => run.saveOwed({...await run.owed(), device.id: _keysOf(device)}));
        }
      }
      if (comparing.ended) return;
      await _tell(run, comparing.userId, comparing.deviceId, _doneKind, comparing.id);
      comparing.completed = true;
      _settle(comparing);
      unawaited(switch (comparing.inPerson) {
        false => _shareAfter(run),
        true => _checkedAfter(run, comparing.userId),
      });
    } on _Stopped {
      // stopped on the way: what was saved stands
    } catch (error, stacktrace) {
      _keys._report(error, stacktrace);
      // the other side hears it ended, unless it already heard this one done
      if (!comparing.completed && !comparing.ended) {
        _finish(comparing, const ComparisonCancelled());
        await _cancel(run, comparing.userId, comparing.deviceId, comparing.id);
      }
    }
  }

  /// [userId]'s devices are read again, so the one just checked shows as
  /// checked wherever they are shown, and it gets the keys from before it
  /// was added at once: what was said before it opens there without waiting
  /// for the next message.
  Future<void> _checkedAfter(_Run run, String userId) async {
    try {
      final peer = await _keys.devicesOf(userId);
      await _keys._shareThreadsWithPerson(run, peer);
    } on _Stopped {
      // stopped on the way: what was saved stands
    } catch (error, stacktrace) {
      _keys._report(error, stacktrace);
    }
  }

  /// What this device holds reaches the one it just let in, without waiting
  /// for the next message or note. Nothing waits for it: it may be many
  /// requests, and what the other side says meanwhile is taken.
  Future<void> _shareAfter(_Run run) async {
    try {
      await _keys.devicesOf(run.userId);
      await _keys._shareThreadsWithOwn(run);
      if (_keys.sharesNoteKeys?.call() ?? true) await _keys._shareNoteKeys();
    } on _Stopped {
      // stopped on the way: what was saved stands
    } catch (error, stacktrace) {
      _keys._report(error, stacktrace);
    }
  }
}

/// Paying the vouches this device owes.
extension _Owed on DeviceKeys {
  /// Vouches again for each device this one compared a code with and whose
  /// vouch didn't land. One gone, holding other keys than those compared, or
  /// vouched for by another meanwhile, is owed nothing more.
  Future<void> _payOwed(_Run run) async {
    final owed = await _serial(run, run.owed);
    if (owed.isEmpty) return;
    final listed = {for (final each in (await devicesOf(run.userId)).devices) each.id: each};
    final paid = <String>{};
    for (final MapEntry(key: id, value: keys) in owed.entries) {
      final device = listed[id];
      if (device == null || _keysOf(device.device) != keys || device.vouched) {
        paid.add(id);
        continue;
      }
      try {
        await vouchFor(device.device);
        paid.add(id);
      } on _Stopped {
        rethrow;
      } on ServerRefusal catch (refusal, stacktrace) {
        switch (refusal.code) {
          // vouched for by another between the list and this: nothing owed
          case 'already_vouched':
            paid.add(id);
          default:
            _report(refusal, stacktrace);
        }
      } catch (error, stacktrace) {
        // still owed: the next start, resume or word of the devices tries again
        _report(error, stacktrace);
      }
    }
    if (paid.isEmpty) return;
    await _serial(run, () async {
      final latest = await run.owed();
      await run.saveOwed({
        for (final MapEntry(:key, :value) in latest.entries)
          if (!paid.contains(key)) key: value,
      });
    });
    _changed(run);
  }
}

/// One comparison on its way.
class _Comparing {
  final _Run run;

  /// The initiator's id for it, a UUIDv7.
  final String id;

  /// Whose the other device is.
  final String userId;
  final String deviceId;
  final ComparisonRole role;
  final Comparison comparison;

  /// What the initiator committed to, for the responder to check its key
  /// against.
  final String? theirCommitment;

  /// The one this device asked for, when the two asked each other and this
  /// one was kept.
  final String? replaced;

  /// What the code and proofs are bound to, once both keys are in.
  String? info;

  bool confirmed = false;

  /// The other device, once its proof checked out.
  CryptoDevice? verified;

  /// Letting the other in has begun: a no or the timeout no longer end it.
  bool completing = false;

  /// This side let the other in, and said so.
  bool completed = false;

  /// What the other side said, or didn't, once this one is letting it in.
  bool theyDone = false;
  bool theyCancelled = false;
  bool expired = false;

  bool vouchFailed = false;
  bool ended = false;
  Timer? timer;

  /// Reading the account's devices again, for a proof.
  Timer? retry;

  new({
    required this.run,
    required this.id,
    required this.userId,
    required this.deviceId,
    required this.role,
    required this.comparison,
    this.theirCommitment,
    this.replaced,
  });

  /// Between two people's devices (#763), where nothing is let in.
  bool get inPerson => userId != run.userId;
}

/// When a UUIDv7 was made, from its first 48 bits.
DateTime? _timeOf(String id) {
  final hex = id.replaceAll('-', '');
  if (hex.length != 32) return null;
  return switch (int.tryParse(hex.substring(0, 12), radix: 16)) {
    final int ms => DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true),
    null => null,
  };
}
