part of '../device_keys.dart';

/// One account's keys from a start until a stop or a sign-out: its slice of
/// the vault, what was read from it, and where it stands.
///
/// A stop ends the run. Whatever was queued in it and comes up later finds
/// [service] and [vault] closed, and stops there: nothing more is read,
/// written or sent for an account that is no longer the one running.
class _Run {
  final String userId;
  final RemoteKeyService _service;
  final KeyVault _vault;

  new(this.userId, this._service, this._vault);

  bool _over = false;

  /// This device's keys, once read or made.
  _Device? device;

  Sealbox? box;

  /// Reading or making the keys, while it is on its way: whoever asks in the
  /// meantime waits for the same one, so a device is made once.
  Future<void>? loading;

  DeviceKeysStatus status = .off;

  /// Something was kept in the inbox since it was last handed over.
  bool arrived = false;

  /// The last read of the queue brought something.
  bool received = false;

  final peers = <String, Peer>{};

  /// The account's own list as last read: what waits for a place, what was
  /// removed lately, and this device's own row.
  CryptoDevices? ownListing;

  /// When each thread last shared its keys with every device it knew of.
  final sharedAt = <String, DateTime>{};

  /// When a request for keys last reached none of someone's devices, by
  /// whose they are.
  final unreachedAt = <String, DateTime>{};

  /// Someone's devices as a list last named them, unchecked, and when: read
  /// with the queue, or for a thread key's proof.
  final listed = <String, ({DateTime at, List<CryptoDevice> devices})>{};

  /// The fingerprint each person's devices were last checked against, by
  /// whose they are: a check that comes without one, as when word of their
  /// devices arrives or after a code compared in person (#763), goes by it,
  /// where it would otherwise take every device listed for theirs.
  final fingerprints = <String, String>{};

  /// When a list last read named no such device, by whose it would be and
  /// its id: a maker of thread keys that is gone.
  final makerless = <(String, String), DateTime>{};

  /// When someone's list last couldn't be read for a proof, by whose it is.
  final unlistedAt = <String, DateTime>{};

  /// When a device of the account's own last came to be trusted: what was
  /// asked of them before that is asked again.
  DateTime? ownTrustedAt;

  /// When the queue last refused a note key for a device, by device.
  final refusedAt = <String, DateTime>{};

  /// Each thread's shares, one after another, and the note keys' under
  /// their own name.
  final sharing = <String, Future<void>>{};

  /// The note keys' turn: their record is read and written one step at a
  /// time, apart from the steps that wait on the network.
  Future<void> notesTail = Future.value();

  /// Where the recovery key stands, once read (#764).
  RecoveryStatus? recovery;

  /// This device made the recovery key it holds, and the person hasn't said
  /// they saved it: it is shown until they do.
  bool recoveryUnsaved = false;

  /// What a backup holds that waited for someone's devices may be judged
  /// now: the next sync reads it again.
  bool backupRetry = false;

  /// The backup's turn, apart from every other step.
  Future<void> backupTail = Future.value();

  /// A sync of the backup waits its turn.
  bool backupQueued = false;

  /// The server no longer has this device (#750): what it held is forgotten,
  /// and nothing more is read, written or sent until it starts over as a new
  /// one.
  bool removed = false;

  /// Publishes this run saw through: a read of the account's devices that
  /// began before the latest can't tell whether this device is among them.
  int publishes = 0;

  void end() => _over = true;

  /// Throws [_Stopped] once the run is over, and [_Removed] once the device
  /// was removed.
  void check() {
    if (_over) throw _Stopped();
    if (removed) throw _Removed();
  }

  /// What marks this device removed, kept until it starts over.
  static const _removedMark = 'removed';

  /// Whether a removal was marked here, finished or cut short.
  Future<bool> marked() async {
    if (_over) throw _Stopped();
    return await _vault.read(_key(_removedMark)) != null;
  }

  /// Forgets everything the account keeps on this device: its own keys, its
  /// sessions, every thread's and note's keys, what waits in the inbox. The
  /// mark goes first, so a relaunch partway through finds it, forgets the
  /// rest, and seals and answers nothing with what was left.
  Future<void> forgetAll() async {
    if (_over) throw _Stopped();
    final mark = _key(_removedMark);
    await _vault.write(mark, '1');
    for (final name in await _vault.names()) {
      if (name.startsWith(_key('')) && name != mark) await _vault.delete(name);
    }
    removed = true;
    device = null;
    box = null;
    peers.clear();
    ownListing = null;
    sharedAt.clear();
    unreachedAt.clear();
    listed.clear();
    unlistedAt.clear();
    makerless.clear();
    fingerprints.clear();
    ownTrustedAt = null;
    refusedAt.clear();
    owing.clear();
    arrived = false;
    received = false;
    recovery = null;
    recoveryUnsaved = false;
    backupRetry = false;
    _readers = null;
    status = .removed;
  }

  /// Ends the removal: what starts over is a new device, already kept.
  Future<void> unmark() async {
    if (_over) throw _Stopped();
    await _vault.delete(_key(_removedMark));
  }

  /// Whether the server ever took [deviceId] from this install, in a place
  /// or waiting for one: what tells a device the account removed from an id
  /// the server refuses that it never held from here.
  Future<bool> known(String deviceId) async => await read('known') == deviceId;

  Future<void> saveKnown(String deviceId) => write('known', deviceId);

  /// One of the account's own devices went: a note key that came from
  /// another device may be held by more than this one knows of, so the next
  /// note seals under one made here.
  ///
  /// It took the recovery key with it too, if this device holds one: nothing
  /// more goes into the backup until that key is replaced (#764). [at] is
  /// when this device came to know, which a key made later is told from.
  Future<void> ownDeviceWent(DateTime at) async {
    await write('notes.rekey', '1');
    await write('backup.exposed', '${at.millisecondsSinceEpoch}');
  }

  /// The next note seals under a key made here, whoever went or didn't.
  Future<void> notesRekeyNext() => write('notes.rekey', '1');

  /// Whether a device of the account's went since the recovery key was made.
  Future<bool> backupExposed() async => await read('backup.exposed') != null;

  /// A recovery key made at [madeAt] is the one held now: the mark a device
  /// left by going stands unless the key was made after this device knew.
  /// One made before it may be the very key that device took, however late
  /// it comes.
  Future<void> backupKeyMade(int madeAt) async {
    final wentAt = switch (await read('backup.exposed')) {
      final String at => int.tryParse(at) ?? 0,
      null => null,
    };
    if (wentAt != null && madeAt >= wentAt) await forget('backup.exposed');
  }

  /// No recovery key is held any more: nothing is left for a device to have
  /// taken.
  Future<void> backupGone() => forget('backup.exposed');

  /// The devices still to hear that the backup was turned off, and when it
  /// was: a key made later is another backup's.
  Future<({Set<String> ids, int at})> backupOff() async {
    return switch (_decode(await read('backup.off'))) {
      {'ids': final List ids} && final map => (
        ids: {for (final each in ids) '$each'},
        at: switch (map['at']) {
          final int at => at,
          _ => 0,
        },
      ),
      _ => (ids: <String>{}, at: 0),
    };
  }

  Future<void> saveBackupOff(Set<String> ids, int at) async {
    if (ids.isEmpty) return forget('backup.off');
    await write('backup.off', jsonEncode({'ids': ids.toList(), 'at': at}));
  }

  Set<String>? _readers;

  /// The threads this device holds a key to read: what a backup goes
  /// through. Kept as a list of its own, since asking the vault for every
  /// name reads everything in it; an install from before the list was kept
  /// does that once.
  Future<Set<String>> readers() async {
    if (_readers case final Set<String> known) return known;
    final kept = switch (_decode(await read('readers'))) {
      {'ids': final List ids} => {for (final each in ids) '$each'},
      _ => null,
    };
    if (kept != null) return _readers = kept;
    final prefix = _key('thread.');
    const suffix = '.in';
    final found = {
      for (final name in await vault.names())
        if (name.startsWith(prefix) && name.endsWith(suffix))
          name.substring(prefix.length, name.length - suffix.length),
    };
    await write('readers', jsonEncode({'ids': found.toList()}));
    return _readers = found;
  }

  Future<void> addReader(String threadId) async {
    final known = await readers();
    if (!known.add(threadId)) return;
    await write('readers', jsonEncode({'ids': known.toList()}));
  }

  Future<bool> notesRekey() async => await read('notes.rekey') != null;

  Future<void> notesRekeyed() => forget('notes.rekey');

  RemoteKeyService get service {
    check();
    return _service;
  }

  KeyVault get vault {
    check();
    return _vault;
  }

  Sealbox get sealbox => box!;

  String _key(String name) => 'keys.$userId.$name';

  Future<String?> read(String name) => vault.read(_key(name));

  Future<void> write(String name, String value) => vault.write(_key(name), value);

  Future<void> forget(String name) => vault.delete(_key(name));

  Future<_Device?> storedDevice() async => _Device.of(_decode(await read('device')));

  Future<void> saveDevice(_Device device) async {
    await vault.write(_key('device'), jsonEncode(device.toMap()));
    this.device = device;
  }

  Future<_Session?> session(String deviceId) => _sessionAt('session.$deviceId');

  Future<void> saveSession(String deviceId, _Session session) => _saveSessionAt('session.$deviceId', session);

  /// The session this device held with [deviceId] when the other side started
  /// one of its own: each may have started one before hearing of the other's,
  /// and the other side may go on with either (#734).
  Future<_Session?> spareSession(String deviceId) => _sessionAt('spare.$deviceId');

  Future<void> saveSpareSession(String deviceId, _Session session) => _saveSessionAt('spare.$deviceId', session);

  Future<void> forgetSessions(String deviceId) async {
    await forget('session.$deviceId');
    await forget('spare.$deviceId');
  }

  Future<_Session?> _sessionAt(String name) async {
    return switch (_decode(await read(name))) {
      {'session': final String session, 'sessionId': final String sessionId, 'identityKey': final String identityKey} =>
        (session: session, sessionId: sessionId, identityKey: identityKey),
      _ => null,
    };
  }

  Future<void> _saveSessionAt(String name, _Session session) {
    return vault.write(
      _key(name),
      jsonEncode({'session': session.session, 'sessionId': session.sessionId, 'identityKey': session.identityKey}),
    );
  }

  Future<List<KeyDelivery>> inbox() async {
    return switch (_decode(await read('inbox'))) {
      {'items': final List items} => [...items.map(KeyDelivery.of).nonNulls],
      _ => [],
    };
  }

  Future<void> saveInbox(List<KeyDelivery> inbox) {
    return vault.write(
      _key('inbox'),
      jsonEncode({
        'items': [for (final each in inbox) each.toMap()],
      }),
    );
  }

  /// When this device first saw each of [userId]'s devices.
  Future<Map<String, DateTime?>> seen(String userId) async {
    return switch (_decode(await read('seen.$userId'))) {
      final Map seen => {
        for (final MapEntry(:key, :value) in seen.entries)
          '$key': switch (value) {
            final String at => DateTime.tryParse(at),
            _ => null,
          },
      },
      _ => {},
    };
  }

  Future<void> saveSeen(String userId, Map<String, DateTime?> seen) {
    return vault.write(
      _key('seen.$userId'),
      jsonEncode({for (final MapEntry(:key, :value) in seen.entries) key: value?.toUtc().toIso8601String()}),
    );
  }

  /// Whether one of [holders], devices each with whose it is, is no longer
  /// among that person's devices as last read: a key one of them holds is
  /// replaced before anything more is sealed under it. Read from the vault,
  /// so a relaunch sees a removal before the next read of the devices does.
  Future<bool> heldByGone(Map<String, String> holders) async {
    for (final owner in holders.values.toSet()) {
      final listed = switch (_decode(await read('seen.$owner'))) {
        final Map seen => seen.keys.toSet(),
        // never read: nothing to tell a removed device from
        null => null,
      };
      if (listed == null) continue;
      final gone = holders.entries.where(
        (each) => each.value == owner && each.key != device?.id && !listed.contains(each.key),
      );
      if (gone.isNotEmpty) return true;
    }
    return false;
  }

  /// The account's devices this one compared a code with, each by the keys
  /// it had then: what this device trusts of its own besides itself.
  Future<Map<String, String>> compared() async {
    return switch (_decode(await read('compared'))) {
      final Map compared => {
        for (final MapEntry(:key, :value) in compared.entries)
          if (value case final String keys) '$key': keys,
      },
      _ => {},
    };
  }

  Future<void> saveCompared(String deviceId, String keys) async {
    await write('compared', jsonEncode({...await compared(), deviceId: keys}));
  }

  /// [userId]'s devices this one compared a code with in person (#763), each
  /// by the keys compared: someone else's, where [compared] holds the
  /// account's own.
  Future<Map<String, String>> comparedWith(String userId) async {
    return switch (_decode(await read('compared.$userId'))) {
      final Map compared => {
        for (final MapEntry(:key, :value) in compared.entries)
          if (value case final String keys) '$key': keys,
      },
      _ => {},
    };
  }

  Future<void> saveComparedWith(String userId, String deviceId, String keys) async {
    await write('compared.$userId', jsonEncode({...await comparedWith(userId), deviceId: keys}));
  }

  /// The fingerprint [userId]'s invitation link carried, as last given to a
  /// check of their devices (#763). It decides only which devices are taken
  /// for theirs without a mark, never whether anything is sent: that goes by
  /// the fingerprint a check is given.
  Future<String?> linked(String userId) => read('linked.$userId');

  Future<void> saveLinked(String userId, String fingerprint) async {
    if (await linked(userId) != fingerprint) await write('linked.$userId', fingerprint);
  }

  /// [userId]'s devices this one ever had reason to take for theirs (#763),
  /// each by the keys it had then: approved by one of their own, checked in
  /// person, or there from the start. Kept when a device goes, so what it
  /// wrote isn't marked after.
  Future<Map<String, String>> settled(String userId) async {
    return switch (_decode(await read('settled.$userId'))) {
      final Map settled => {
        for (final MapEntry(:key, :value) in settled.entries)
          if (value case final String keys) '$key': keys,
      },
      _ => {},
    };
  }

  Future<void> saveSettled(String userId, Map<String, String> settled) {
    return write('settled.$userId', jsonEncode(settled));
  }

  /// Whether [userId]'s devices were ever looked at here and what was taken
  /// for theirs kept, even if that was none: only before that is a look the
  /// first, and what it finds there from the start.
  Future<bool> everSettled(String userId) async => await read('settled.$userId') != null;

  /// [userId]'s devices that were announced as not approved (#763), each
  /// with when this device first saw it and, once their list stopped naming
  /// it, when that was noticed: what the conversation goes on saying after
  /// such a device is removed.
  Future<Map<String, ({DateTime at, DateTime? left})>> announced(String userId) async {
    return switch (_decode(await read('announced.$userId'))) {
      final Map announced => {
        for (final MapEntry(:key, :value) in announced.entries)
          if (value case {'at': final String at})
            if (DateTime.tryParse(at) case final DateTime at)
              '$key': (
                at: at,
                left: switch (value['left']) {
                  final String left => DateTime.tryParse(left),
                  _ => null,
                },
              ),
      },
      _ => {},
    };
  }

  Future<void> saveAnnounced(String userId, Map<String, ({DateTime at, DateTime? left})> announced) {
    return write(
      'announced.$userId',
      jsonEncode({
        for (final MapEntry(:key, :value) in announced.entries)
          key: {'at': value.at.toUtc().toIso8601String(), 'left': ?value.left?.toUtc().toIso8601String()},
      }),
    );
  }

  /// The devices this one compared a code with whose vouch didn't reach the
  /// server, each by the keys compared: tried again until it does, or until
  /// the server lists it vouched for by another.
  Future<Map<String, String>> owed() async {
    final owed = switch (_decode(await read('owed'))) {
      final Map owed => {
        for (final MapEntry(:key, :value) in owed.entries)
          if (value case final String keys) '$key': keys,
      },
      _ => <String, String>{},
    };
    owing
      ..clear()
      ..addAll(owed.keys);
    return owed;
  }

  Future<void> saveOwed(Map<String, String> owed) async {
    await write('owed', jsonEncode(owed));
    owing
      ..clear()
      ..addAll(owed.keys);
  }

  /// [owed]'s devices, as last read or written: what a screen asks without
  /// waiting on the vault.
  final owing = <String>{};

  /// The threads this device made a key for: what it shares again when one of
  /// the account's devices comes to be trusted.
  Future<Set<String>> threads() async {
    return switch (_decode(await read('threads'))) {
      {'ids': final List ids} => {for (final each in ids) '$each'},
      _ => {},
    };
  }

  Future<void> addThread(String threadId) async {
    final known = await threads();
    if (known.contains(threadId)) return;
    await write(
      'threads',
      jsonEncode({
        'ids': [...known, threadId],
      }),
    );
  }

  static Map? _decode(String? json) {
    if (json == null) return null;
    try {
      return switch (jsonDecode(json)) {
        final Map map => map,
        _ => null,
      };
    } on FormatException {
      return null;
    }
  }
}

/// What a step of a run that is over throws, to stop where it stands.
class _Stopped extends StateError {
  new([super.message = 'device keys are off']);
}

/// What a step throws once the server removed this device (#750): stopped
/// the same way, quietly, until it starts over.
class _Removed extends _Stopped implements KeysNotPublished {
  new() : super('this device was removed');

  @override
  DeviceKeysStatus get status => .removed;
}

/// A pairwise session with one device, and that device's identity key.
typedef _Session = ({String session, String sessionId, String identityKey});
