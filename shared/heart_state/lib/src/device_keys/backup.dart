part of '../device_keys.dart';

/// Where the account's recovery key stands on this device (#764).
enum RecoveryStatus {
  /// Not read yet, or keys aren't running.
  unknown,

  /// The account keeps no backup.
  off,

  /// This device holds the recovery key and keeps the backup current.
  on,

  /// This device holds the key, and so did a device the account has since
  /// lost or removed: the backup stands as it was, and nothing new goes into
  /// it until the key is replaced.
  exposed,

  /// The account keeps a backup this device can't open: it never had the
  /// key, or another device replaced it and hasn't passed the new one on.
  elsewhere,
}

/// Why something asked of the recovery key didn't happen.
enum RecoveryFailure {
  /// What was typed is not a recovery key: a character is off, or missing.
  mistyped,

  /// The account keeps no backup to open.
  noBackup,

  /// A recovery key, and not the one the backup was sealed under; or the
  /// backup isn't this account's, or was altered.
  wrongKey,

  /// The backup was written by a later version of the app.
  newer,

  /// The account already keeps a backup, under a key this device doesn't
  /// hold: it is opened with that key, or replaced on purpose.
  exists,

  /// The server couldn't be reached, or the backup kept changing under it.
  unreachable,
}

/// What the recovery key's steps throw: [reason], and never the key.
class RecoveryRefused implements Exception {
  final RecoveryFailure reason;

  const new(this.reason);

  @override
  String toString() => 'RecoveryRefused(${reason.name})';
}

/// A recovery key (#764): losing every device doesn't lose what was said.
///
/// The key is made here, shown to the person once, and never sent to the
/// server. Under it this device seals every thread key it could pass on (one
/// whose maker's proof it checked, #756) and every note key, and stores the
/// result with the server, which can't open it. A new device given the key
/// reads the backup with no other device present, and takes each key the way
/// it takes one passed on by a device of the account's: the maker's proof is
/// checked again, against the devices the lists name.
///
/// The backup opens only as this account's and as the revision the server
/// says it is: both are part of what it was sealed for, so another account's
/// backup, or an older one under a newer name, doesn't open. Inside, a count
/// goes up with every write; a device that has seen a later one knows an
/// earlier one for what it is. Nothing is ever taken out of the vault because
/// a backup lacks it.
///
/// Every device of the account's that this one trusts gets the key through
/// its pairwise session, so any of them keeps the backup current. A device
/// that goes took the key with it: the backup then stands still until the
/// key is replaced ([RecoveryStatus.exposed]).
extension _Recovery on DeviceKeys {
  static const _context = 'heart-of.me/key-backup/v1';

  /// How often a write that found another backup standing reads and merges
  /// again before it gives up until the next sync.
  static const _tries = 3;

  static String _contextOf(String userId, String revision) => [_context, userId, revision].join('\n');

  /// One step at a time on the backup and its record, apart from everything
  /// else: sealing a message never waits behind it.
  Future<T> _backupSerial<T>(_Run run, Future<T> Function() step) {
    final done = run.backupTail.then((_) {
      run.check();
      return step();
    });
    run.backupTail = done.then<void>((_) {}, onError: (_) {});
    return done;
  }

  /// Brings the backup up to date, without waiting for it: at most one waits
  /// behind the one running, however many keys were made meanwhile.
  void _backupSoon(_Run run) {
    if (run.backupQueued) return;
    run.backupQueued = true;
    unawaited(_backupNow(run));
  }

  Future<void> _backupNow(_Run run) async {
    try {
      await _backupSerial(run, () {
        run.backupQueued = false;
        return _syncBackup(run);
      });
    } on _Stopped {
      // stopped on the way: brought up to date at the next start
      run.backupQueued = false;
    } catch (error, stacktrace) {
      run.backupQueued = false;
      // left as it was: tried again when the next key is made, or at the
      // next start
      _report(error, stacktrace);
    }
  }

  int get _today => _now().toUtc().millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;

  /// What this device holds that a backup carries: each thread's keys whose
  /// maker's proof was checked, by session, and the note keys.
  Future<_HeldKeys> _heldKeys(_Run run) async {
    final threads = await _serial(run, () async {
      final ids = await run.readers();
      final read = [for (final id in ids) await _InboundKeys.read(run, id)];
      return {
        for (final inbound in read)
          inbound.threadId: {
            for (final MapEntry(key: session, value: key) in inbound.keys.entries)
              if (key.maker case _Maker(:final deviceId, :final String signingKey, :final proof))
                session: (
                  inbound: key.inbound,
                  userId: key.from,
                  deviceId: deviceId,
                  signingKey: signingKey,
                  proof: proof,
                ),
          },
      };
    });
    final notes = await _notesSerial(run, () => _NoteKeys.read(run));
    return (threads: threads, notes: {...notes.keys});
  }

  /// Reads the backup when this device holds its key, takes what it lacks
  /// from it, and writes it again with what it holds beyond it.
  Future<void> _syncBackup(_Run run) async {
    final record = await _BackupRecord.read(run);
    if (record == null) {
      await _sayOff(run);
      return;
    }
    if (!_remote.allowed) return;
    await _local(run);
    if (await run.backupExposed()) {
      _recovery(run, .exposed);
      return;
    }
    final held = await _heldKeys(run);
    final digest = _digest(held);
    if (record.revision != null && digest == record.digest && !record.pending) {
      await _shareBackupKey(run);
      return;
    }
    for (final _ in Iterable<int>.generate(_tries)) {
      if (await _syncOnce(run, held, digest)) break;
    }
    await _shareBackupKey(run);
  }

  /// One read, merge and write. Answers false when another device wrote
  /// between the read and the write: read again.
  Future<bool> _syncOnce(_Run run, _HeldKeys held, String digest) async {
    final record = await _BackupRecord.read(run);
    if (record == null) return true;
    final remote = await run.service.getKeyBackup().timeout(DeviceKeys._answerTime);
    run.check();
    final _BackupContent base;
    switch (remote) {
      case null:
        // nothing stands where this device wrote one: only a device of the
        // account's says the backup is off, never the server's silence
        if (record.revision != null) _report(const KeyFailure('backup_missing'));
        base = _BackupContent.empty();
      case KeyBackup(:final revision, :final String content):
        final _BackupContent? opened;
        try {
          opened = _open(run, record.key, revision, content);
        } on KeyFailure catch (failure) {
          // another device replaced the key and its word hasn't come, or
          // this isn't the account's backup, or a later build wrote it: left
          // alone, and said once for each revision
          if (record.unopened != revision) {
            _report(failure);
            await record.copyWith(unopened: revision).save(run);
          }
          _recovery(run, switch (failure.code) {
            'backup_version' => .on,
            _ => .elsewhere,
          });
          return true;
        }
        if (opened == null) {
          _report(const KeyFailure('backup_unreadable'));
          base = _BackupContent.empty();
        } else {
          base = opened;
        }
      case KeyBackup():
        _report(const KeyFailure('backup_unreadable'));
        base = _BackupContent.empty();
    }
    // an earlier backup under its own name: nothing is lost to it here, and
    // the write below puts back what this device holds
    final rolledBack = remote != null && base.generation < record.generation;
    if (rolledBack) _report(const KeyFailure('backup_rolled_back'));

    final pending = await _restore(run, base, held);
    final merged = _merge(run, base, held);
    final added = merged.count > base.count;
    if (!added && !rolledBack && remote != null) {
      await record
          .copyWith(revision: remote.revision, generation: base.generation, digest: digest, pending: pending)
          .save(run);
      _recovery(run, .on);
      return true;
    }
    merged.generation = max(base.generation, record.generation) + 1;
    final revision = _newId();
    final sealed = _fitted(run, record.key, revision, merged);
    try {
      await run.service
          .saveKeyBackup(content: sealed, revision: revision, replaces: remote?.revision)
          .timeout(DeviceKeys._answerTime);
    } on ServerRefusal catch (refusal) {
      switch (refusal.code) {
        // another device wrote, or turned it off, between the read and this
        case 'backup_changed' || 'no_backup':
          return false;
        default:
          rethrow;
      }
    }
    run.check();
    await record
        .copyWith(revision: revision, generation: merged.generation, digest: digest, pending: pending)
        .save(run);
    _recovery(run, .on);
    return true;
  }

  /// The backup's content, opened as [revision] of this account's. Null for
  /// one that opened and isn't a backup. Throws [KeyFailure] with the
  /// library's code for one that didn't open.
  _BackupContent? _open(_Run run, String key, String revision, String content) {
    final plain = _guard(
      () => Sealbox.openBackup(recoveryKey: key, context: _contextOf(run.userId, revision), sealed: content),
    );
    return _BackupContent.decode(plain);
  }

  /// [content] sealed as [revision], within what the server stores: past it,
  /// the keys backed up longest ago are left out, a tenth at a time, and said.
  String _fitted(_Run run, String key, String revision, _BackupContent content) {
    String seal() => _guard(
      () => Sealbox.sealBackup(
        recoveryKey: key,
        context: _contextOf(run.userId, revision),
        plaintext: content.encode(),
      ),
    );

    var sealed = seal();
    var full = false;
    while (sealed.runes.length > _mostBackup && content.dropOldest()) {
      full = true;
      sealed = seal();
    }
    if (full) _report(const KeyFailure('backup_full'));
    return sealed;
  }

  /// [base] with every key this device holds beyond it, each as far back as
  /// it reaches here. A key the backup already carries stays as it is there.
  _BackupContent _merge(_Run run, _BackupContent base, _HeldKeys held) {
    final today = _today;
    final left = {...base.left};
    return _BackupContent(
      generation: base.generation,
      left: base.left,
      threads: {
        for (final threadId in {...base.threads.keys, ...held.threads.keys})
          threadId: {
            ...?base.threads[threadId],
            for (final MapEntry(key: session, value: key) in (held.threads[threadId] ?? const {}).entries)
              if (!(base.threads[threadId]?.containsKey(session) ?? false) && !left.contains(session))
                session: (
                  exported: _guard(() => run.sealbox.exportThread(key.inbound)),
                  userId: key.userId,
                  deviceId: key.deviceId,
                  signingKey: key.signingKey,
                  proof: key.proof,
                  day: today,
                ),
          },
      },
      notes: {
        ...base.notes,
        for (final MapEntry(key: id, value: key) in held.notes.entries)
          if (!base.notes.containsKey(id)) id: (key: key, day: today),
      },
    );
  }

  /// Takes from [content] every key this device lacks, each the way one
  /// passed on by a device of the account's is taken (#756): the maker's
  /// proof checked against the devices the lists name, and the other
  /// person's maker believed only where a list still holds it. Whether some
  /// wait for a list that couldn't be read yet.
  Future<bool> _restore(_Run run, _BackupContent content, _HeldKeys held) async {
    final device = await _local(run);
    KeyDelivery from(String kind, Map<String, String> payload) {
      return KeyDelivery(
        id: 'backup',
        kind: kind,
        payload: jsonEncode(payload),
        fromUserId: run.userId,
        fromDeviceId: device.id,
      );
    }

    final lacking = [
      for (final MapEntry(key: threadId, value: keys) in content.threads.entries)
        for (final MapEntry(key: session, value: key) in keys.entries)
          if (!(held.threads[threadId]?.containsKey(session) ?? false))
            from(DeviceKeys.threadKeyForwardKind, {
              't': threadId,
              'x': key.exported,
              'u': key.userId,
              'd': key.deviceId,
              's': key.signingKey,
              'p': key.proof,
            }),
      for (final MapEntry(key: id, value: (:key, day: _)) in content.notes.entries)
        if (!held.notes.containsKey(id)) from(DeviceKeys.noteKeyKind, {'i': id, 'k': key}),
    ];
    var pending = false;
    for (final delivery in lacking) {
      run.check();
      try {
        await _handlers[delivery.kind]!(delivery);
      } on _Held {
        pending = true;
      } on _Stopped {
        rethrow;
      } catch (error, stacktrace) {
        // this key stays where it is, in the backup: the others are taken
        _report(error, stacktrace);
      }
    }
    return pending;
  }

  static String _digest(_HeldKeys held) {
    final ids = [
      for (final MapEntry(key: threadId, value: keys) in held.threads.entries)
        for (final session in keys.keys) '$threadId/$session',
      ...held.notes.keys,
    ]..sort();
    // FNV-1a, 32 bits at a time: only to tell "the same keys as last time"
    final hash = utf8
        .encode(ids.join('\n'))
        .fold(0x811c9dc5, (hash, byte) => ((hash ^ byte) * 0x01000193) & 0xffffffff);
    return '${ids.length}.${hash.toRadixString(16)}';
  }

  void _recovery(_Run run, RecoveryStatus status) {
    if (run.recovery == status) return;
    run.recovery = status;
    _changed(run);
  }

  /// Hands the recovery key to each of the account's devices this one trusts
  /// that it hasn't reached yet, in its pairwise session.
  Future<void> _shareBackupKey(_Run run) async {
    final record = await _BackupRecord.read(run);
    final self = run.device?.id;
    final own = run.peers[run.userId];
    if (record == null || own == null || !(run.device?.published ?? false)) return;
    final missing = {
      for (final each in own.devices)
        if (each.trusted && each.id != self && !record.shared.contains(each.id)) each.id,
    };
    if (missing.isEmpty) return;
    final reached = await deliver(
      userId: run.userId,
      kind: DeviceKeys.backupKeyKind,
      payload: jsonEncode({'k': record.key}),
      to: (each) => each.trusted && missing.contains(each.id),
    );
    if (reached.isEmpty) return;
    final latest = await _BackupRecord.read(run);
    // replaced on the way: the new one is shared by the next sync
    if (latest == null || latest.key != record.key) return;
    await latest.copyWith(shared: {...latest.shared, ...reached}).save(run);
  }

  /// Tells the account's other devices the backup is off, those that haven't
  /// heard: each forgets the key.
  Future<void> _sayOff(_Run run) async {
    final unheard = await run.backupOffFor();
    if (unheard.isEmpty || !_remote.allowed || !(run.device?.published ?? false)) return;
    final reached = await deliver(
      userId: run.userId,
      kind: DeviceKeys.backupKeyKind,
      payload: jsonEncode({'off': true}),
      to: (each) => each.trusted && unheard.contains(each.id),
    );
    final listed = {...?run.peers[run.userId]?.devices.map((each) => each.id)};
    // one gone from the account has nothing left to hear
    await run.saveBackupOffFor(unheard.where((id) => !reached.contains(id) && listed.contains(id)).toSet());
  }

  /// Takes the recovery key, or word that the backup is off, from another of
  /// the account's devices: only one this device trusts.
  Future<void> _takeBackupKey(KeyDelivery delivery) async {
    final run = _run;
    if (run == null) throw StateError('device keys are off');
    if (delivery.fromUserId != run.userId) {
      _report(const KeyFailure('foreign_backup_key'));
      return;
    }
    final said = switch (_decodeMap(delivery.payload)) {
      {'off': true} => (key: null, off: true),
      {'k': final String key} => (key: _readKey(key), off: false),
      _ => (key: null, off: false),
    };
    if (said.key == null && !said.off) {
      _report(const KeyFailure('unreadable_backup_key'));
      return;
    }
    await _fromTrusted(run, delivery);
    await _backupSerial(run, () async {
      final held = await _BackupRecord.read(run);
      switch (said.key) {
        case null:
          if (held == null) return;
          await run.forget(_BackupRecord.name);
          _recovery(run, .off);
        case final String key when key == held?.key:
          if (held!.shared.contains(delivery.fromDeviceId)) return;
          await held.copyWith(shared: {...held.shared, delivery.fromDeviceId}).save(run);
        case final String key:
          // a key made after whatever this device saw go
          await run.backupReplaced();
          await _BackupRecord(key: key, shared: {delivery.fromDeviceId}, pending: true).save(run);
          _recovery(run, .on);
      }
    });
    _backupSoon(run);
  }

  static String? _readKey(String typed) {
    try {
      return Sealbox.readRecoveryKey(typed);
    } on SealboxException {
      return null;
    }
  }

  /// Runs [step] on the backup, in its turn. What the server or the network
  /// says no to is [RecoveryFailure.unreachable]; nothing thrown names a key.
  Future<T> _recover<T>(Future<T> Function(_Run run) step) async {
    final run = _run;
    if (run == null || !_remote.allowed) throw const RecoveryRefused(.unreachable);
    try {
      return await _backupSerial(run, () async {
        await _local(run);
        return step(run);
      });
    } on RecoveryRefused {
      rethrow;
    } on _Stopped {
      throw const RecoveryRefused(.unreachable);
    } catch (error, stacktrace) {
      _report(error, stacktrace);
      throw const RecoveryRefused(.unreachable);
    }
  }

  Future<RecoveryStatus> _readRecovery() {
    return _recover((run) async {
      final record = await _BackupRecord.read(run);
      final remote = await run.service.getKeyBackup().timeout(DeviceKeys._answerTime);
      run.check();
      final status = switch ((record, remote)) {
        (null, null) => RecoveryStatus.off,
        (null, KeyBackup()) => RecoveryStatus.elsewhere,
        (final _BackupRecord held, KeyBackup(:final revision)) when held.unopened == revision =>
          RecoveryStatus.elsewhere,
        (_BackupRecord(), _) => switch (await run.backupExposed()) {
          true => RecoveryStatus.exposed,
          false => RecoveryStatus.on,
        },
      };
      _recovery(run, status);
      return status;
    });
  }

  /// A new recovery key, and the backup written under it. With [replace],
  /// in the place of whatever stands; without, only as the account's first.
  Future<String> _newRecoveryKey({required bool replace}) {
    return _recover((run) async {
      final key = _guard(Sealbox.newRecoveryKey);
      final before = await _BackupRecord.read(run);
      final held = await _heldKeys(run);
      for (final _ in Iterable<int>.generate(_tries)) {
        final remote = await run.service.getKeyBackup().timeout(DeviceKeys._answerTime);
        run.check();
        if (remote != null && !replace) throw const RecoveryRefused(.exists);
        // what the old key opens goes over to the new one; what it doesn't
        // open is replaced with what this device holds
        final base = switch ((before, remote)) {
          (final _BackupRecord record, KeyBackup(:final revision, :final String content)) => _opened(
            run,
            record.key,
            revision,
            content,
          ),
          _ => null,
        };
        final merged = _merge(run, base ?? _BackupContent.empty(), held)
          ..generation = max(base?.generation ?? 0, before?.generation ?? 0) + 1;
        final revision = _newId();
        try {
          await run.service
              .saveKeyBackup(
                content: _fitted(run, key, revision, merged),
                revision: revision,
                replaces: remote?.revision,
              )
              .timeout(DeviceKeys._answerTime);
        } on ServerRefusal catch (refusal) {
          switch (refusal.code) {
            case 'backup_changed' || 'no_backup':
              continue;
            default:
              rethrow;
          }
        }
        run.check();
        // no device that went ever held this one
        await run.backupReplaced();
        await run.saveBackupOffFor(const {});
        await _BackupRecord(
          key: key,
          revision: revision,
          generation: merged.generation,
          digest: _digest(held),
        ).save(run);
        _recovery(run, .on);
        _backupSoon(run);
        return key;
      }
      throw const RecoveryRefused(.unreachable);
    });
  }

  _BackupContent? _opened(_Run run, String key, String revision, String content) {
    try {
      return _open(run, key, revision, content);
    } on KeyFailure {
      return null;
    }
  }

  Future<void> _restoreWith(String typed) async {
    final key = _readKey(typed);
    if (key == null) throw const RecoveryRefused(.mistyped);
    return _recover((run) async {
      final remote = await run.service.getKeyBackup().timeout(DeviceKeys._answerTime);
      run.check();
      final (revision, sealed) = switch (remote) {
        KeyBackup(:final revision, :final String content) => (revision, content),
        _ => throw const RecoveryRefused(.noBackup),
      };
      final _BackupContent? content;
      try {
        content = _open(run, key, revision, sealed);
      } on KeyFailure catch (failure) {
        throw RecoveryRefused(switch (failure.code) {
          'backup_version' => .newer,
          _ => .wrongKey,
        });
      }
      if (content == null) throw const RecoveryRefused(.wrongKey);
      // kept first: cut short, the next start goes on taking what is left
      await _BackupRecord(key: key, revision: revision, generation: content.generation, pending: true).save(run);
      await run.saveBackupOffFor(const {});
      // a note key out of a backup was held by devices this one never saw:
      // the next note seals under one made here
      await run.notesRekeyNext();
      await _restore(run, content, await _heldKeys(run));
      _recovery(run, switch (await run.backupExposed()) {
        true => .exposed,
        false => .on,
      });
      // what this device holds beyond the backup goes into it
      _backupSoon(run);
    });
  }

  Future<void> _turnOffRecovery() {
    return _recover((run) async {
      for (final _ in Iterable<int>.generate(_tries)) {
        final remote = await run.service.getKeyBackup().timeout(DeviceKeys._answerTime);
        run.check();
        if (remote == null) break;
        try {
          await run.service.deleteKeyBackup(remote.revision).timeout(DeviceKeys._answerTime);
          break;
        } on ServerRefusal catch (refusal) {
          switch (refusal.code) {
            // written again on the way: the one that stands now goes
            case 'backup_changed':
              continue;
            case 'not_found' || 'no_backup':
              break;
            default:
              rethrow;
          }
          break;
        }
      }
      final record = await _BackupRecord.read(run);
      await run.forget(_BackupRecord.name);
      await run.backupReplaced();
      // every device that may hold the key hears it is off
      final self = run.device?.id;
      await run.saveBackupOffFor({
        ...await run.backupOffFor(),
        ...?record?.shared,
        for (final each in run.peers[run.userId]?.devices ?? const <PeerDevice>[])
          if (each.trusted && each.id != self) each.id,
      });
      _recovery(run, .off);
      _backupSoon(run);
    });
  }
}

/// A thread key as this device holds it, with what a backup says of it.
typedef _HeldKey = ({String inbound, String userId, String deviceId, String signingKey, String proof});

typedef _HeldKeys = ({Map<String, Map<String, _HeldKey>> threads, Map<String, String> notes});

/// A thread key as a backup carries it: the key from as far back as its
/// device read, whose it is, the device that made it, that device's signing
/// key and its proof, and the day it went in.
typedef _BackedKey = ({String exported, String userId, String deviceId, String signingKey, String proof, int day});

/// What a backup holds, once opened. As JSON: `v`, the format; `n`, a count
/// that goes up with each write; `m`, the makers, each `[user, device,
/// signing key]`; `t`, by thread, each key `[session, exported key, maker's
/// place in m, proof, day]`; `k`, the note keys by id, each `[key, day]`;
/// `x`, the sessions of thread keys left out for room, oldest first.
class _BackupContent {
  static const _version = 1;

  /// The most sessions remembered as left out: past it the oldest are
  /// forgotten, and a device that still holds one may put it back.
  static const _mostLeft = 4096;

  int generation;
  final Map<String, Map<String, _BackedKey>> threads;
  final Map<String, ({String key, int day})> notes;

  /// Thread keys that were in a backup and were left out of a later one for
  /// room: no device puts them back, though every one of them holds them.
  final List<String> left;

  new({required this.generation, required this.threads, required this.notes, List<String>? left}) : left = left ?? [];

  new empty() : generation = 0, threads = {}, notes = {}, left = [];

  int get count => threads.values.fold(notes.length, (count, keys) => count + keys.length);

  String encode() {
    final makers = {
      for (final key in threads.values.expand((each) => each.values)) (key.userId, key.deviceId, key.signingKey),
    }.toList();
    final places = {for (final (index, maker) in makers.indexed) maker: index};
    return jsonEncode({
      'v': _version,
      'n': generation,
      'm': [
        for (final (userId, deviceId, signingKey) in makers) [userId, deviceId, signingKey],
      ],
      't': {
        for (final MapEntry(key: threadId, value: keys) in threads.entries)
          if (keys.isNotEmpty)
            threadId: [
              for (final MapEntry(key: session, value: key) in keys.entries)
                [session, key.exported, places[(key.userId, key.deviceId, key.signingKey)], key.proof, key.day],
            ],
      },
      'k': {
        for (final MapEntry(key: id, value: (:key, :day)) in notes.entries) id: [key, day],
      },
      if (left.isNotEmpty) 'x': left,
    });
  }

  /// Null for what isn't a backup this build reads. An entry it can't read
  /// is left out, and costs the others nothing.
  static _BackupContent? decode(String plain) {
    return switch (_decodeMap(plain)) {
      {
            'v': _version,
            'n': final int generation,
            'm': final List makers,
            't': final Map threads,
            'k': final Map notes,
          } &&
          final map =>
        _BackupContent(
          generation: generation,
          left: switch (map['x']) {
            final List left => [...left.whereType<String>()],
            _ => null,
          },
          threads: {
            for (final MapEntry(key: threadId, value: keys) in threads.entries)
              if (keys case final List keys)
                '$threadId': {
                  for (final key in keys)
                    if (key case [
                      final String session,
                      final String exported,
                      final int maker,
                      final String proof,
                      final int day,
                    ])
                      if (makers.elementAtOrNull(maker) case [
                        final String userId,
                        final String deviceId,
                        final String signingKey,
                      ])
                        session: (
                          exported: exported,
                          userId: userId,
                          deviceId: deviceId,
                          signingKey: signingKey,
                          proof: proof,
                          day: day,
                        ),
                },
          },
          notes: {
            for (final MapEntry(key: id, :value) in notes.entries)
              if (value case [final String key, final int day]) '$id': (key: key, day: day),
          },
        ),
      _ => null,
    };
  }

  /// Leaves out the tenth of the thread keys that went in longest ago, at
  /// least one. False once there is none left to leave out.
  bool dropOldest() {
    final days = [for (final keys in threads.values) ...keys.values.map((each) => each.day)]..sort();
    if (days.isEmpty) return false;
    final limit = days[days.length ~/ 10];
    final going = [
      for (final keys in threads.values)
        for (final MapEntry(key: session, value: key) in keys.entries)
          if (key.day <= limit) session,
    ].take(max(1, days.length ~/ 10)).toSet();
    for (final keys in threads.values) {
      keys.removeWhere((session, _) => going.contains(session));
    }
    left.addAll(going);
    if (left.length > _mostLeft) left.removeRange(0, left.length - _mostLeft);
    return true;
  }
}

/// What this device keeps of the backup: the recovery key, the revision it
/// last read or wrote and the count inside it, which keys it held then, the
/// devices the key reached, a revision the key didn't open, and whether some
/// of the backup's keys still wait to be taken.
class _BackupRecord {
  static const name = 'backup';

  final String key;
  final String? revision;
  final int generation;
  final String? digest;
  final Set<String> shared;
  final String? unopened;
  final bool pending;

  const new({
    required this.key,
    this.revision,
    this.generation = 0,
    this.digest,
    this.shared = const {},
    this.unopened,
    this.pending = false,
  });

  /// With what is named; [unopened] stands only for the revision it names,
  /// so anything else read or written clears it.
  _BackupRecord copyWith({
    String? revision,
    int? generation,
    String? digest,
    Set<String>? shared,
    String? unopened,
    bool? pending,
  }) {
    return _BackupRecord(
      key: key,
      revision: revision ?? this.revision,
      generation: generation ?? this.generation,
      digest: digest ?? this.digest,
      shared: shared ?? this.shared,
      unopened: unopened ?? (revision == null ? this.unopened : null),
      pending: pending ?? this.pending,
    );
  }

  static Future<_BackupRecord?> read(_Run run) async {
    return switch (_Run._decode(await run.read(name))) {
      {'key': final String key} && final map => _BackupRecord(
        key: key,
        revision: switch (map['revision']) {
          final String revision => revision,
          _ => null,
        },
        generation: switch (map['n']) {
          final int generation => generation,
          _ => 0,
        },
        digest: switch (map['digest']) {
          final String digest => digest,
          _ => null,
        },
        shared: switch (map['shared']) {
          final List shared => {for (final each in shared) '$each'},
          _ => const {},
        },
        unopened: switch (map['unopened']) {
          final String unopened => unopened,
          _ => null,
        },
        pending: map['pending'] == true,
      ),
      _ => null,
    };
  }

  Future<void> save(_Run run) {
    return run.write(
      name,
      jsonEncode({
        'key': key,
        'revision': ?revision,
        'n': generation,
        'digest': ?digest,
        'shared': shared.toList(),
        'unopened': ?unopened,
        if (pending) 'pending': true,
      }),
    );
  }
}
