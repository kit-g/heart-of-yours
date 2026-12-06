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

  /// This device holds the key, and the backup that stands was written by a
  /// later version of the app: left as it is, and nothing goes into it from
  /// here until this one is updated.
  newer,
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

  /// Past this, a write this device sent and never heard of has landed or
  /// never will.
  static const _landsWithin = Duration(minutes: 2);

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
    await _settleMade(run);
    final record = await _BackupRecord.read(run);
    _unsaved(run, record?.unsaved ?? false);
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
    // what waits in the backup for someone's devices is read again only once
    // such a list was first read, never just because the app came forward
    final retry = run.backupRetry && record.pending;
    run.backupRetry = false;
    if (record.revision != null && digest == record.digest && !retry) {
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
        // nothing stands where this key's backup did: a device of the
        // account's turned it off, and its word is on the way. Nothing is
        // written in its place from here: only setting up makes a backup
        await _missed(run, record, digest);
        return true;
      case KeyBackup(:final revision, :final String content):
        try {
          base = _open(run, record.key, revision, content);
        } on KeyFailure catch (failure) {
          // another device replaced the key and its word hasn't come, or
          // this isn't the account's backup, or a later build wrote it, in
          // the library's format or in what is sealed inside: left alone,
          // and said once for each revision
          if (record.unopened != revision) _report(failure);
          // with the keys held now: looked at again when they change
          await record.copyWith(unopened: revision, digest: digest).save(run);
          _recovery(run, _unopenedAs(failure));
          return true;
        }
      case KeyBackup(:final revision):
        // the server names a backup and sends none of it: left alone
        if (record.unopened != revision) _report(const KeyFailure('backup_unreadable'));
        await record.copyWith(unopened: revision, digest: digest).save(run);
        return true;
    }
    // an earlier backup under its own name: nothing is lost to it here, and
    // the write below puts back what this device holds
    final rolledBack = base.generation < record.generation;
    if (rolledBack) _report(const KeyFailure('backup_rolled_back'));

    final pending = await _restore(run, base, held);
    final merged = _merge(run, base, held);
    final added = merged.count > base.count;
    if (!added && !rolledBack) {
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
          .saveKeyBackup(content: sealed, revision: revision, replaces: remote.revision)
          .timeout(DeviceKeys._answerTime);
    } on ServerRefusal catch (refusal) {
      switch (refusal.code) {
        // another device wrote between the read and this: read again
        case 'backup_changed':
          return false;
        // or turned it off: nothing is written in its place
        case 'no_backup':
          await _missed(run, record, digest);
          return true;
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

  /// The backup's content, opened as [revision] of this account's. Throws
  /// [KeyFailure]: the library's code for one that didn't open, and
  /// `backup_version` for one that opened and holds a format this build
  /// doesn't read, which a later one wrote. Such a backup is never written
  /// over from here.
  _BackupContent _open(_Run run, String key, String revision, String content) {
    final plain = _guard(
      () => Sealbox.openBackup(recoveryKey: key, context: _contextOf(run.userId, revision), sealed: content),
    );
    return switch (_BackupContent.decode(plain)) {
      final _BackupContent opened => opened,
      null => throw const KeyFailure('backup_version'),
    };
  }

  /// Where a backup stands that the held key didn't open, by why.
  static RecoveryStatus _unopenedAs(KeyFailure failure) => failure.code == 'backup_version' ? .newer : .elsewhere;

  /// The backup [record] holds the key of is gone from the server: said
  /// once, and left so until a device says it is off or a key is set up.
  Future<void> _missed(_Run run, _BackupRecord record, String digest) async {
    if (!record.missing) _report(const KeyFailure('backup_missing'));
    await record.copyWith(missing: true, digest: digest).save(run);
    _recovery(run, .off);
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
      madeAt: base.madeAt,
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

  void _unsaved(_Run run, bool unsaved) {
    if (run.recoveryUnsaved == unsaved) return;
    run.recoveryUnsaved = unsaved;
    _changed(run);
  }

  /// Where the recovery key stands, from what this device keeps and what the
  /// server just answered: the one reading of it, tried on the backup itself.
  Future<RecoveryStatus> _standing(_Run run, _BackupRecord? record, KeyBackup? remote) async {
    // a key whose backup is gone waits for the word that it is off
    if (remote == null) return .off;
    if (record == null) return .elsewhere;
    // named with none of it sent leaves nothing to try the key on
    if (remote.content case final String content) {
      try {
        _open(run, record.key, remote.revision, content);
      } on KeyFailure catch (failure) {
        return _unopenedAs(failure);
      }
    }
    return await run.backupExposed() ? .exposed : .on;
  }

  /// Hands the recovery key to each of the account's devices this one trusts
  /// that it hasn't reached yet, in its pairwise session.
  Future<void> _shareBackupKey(_Run run) async {
    final record = await _BackupRecord.read(run);
    final self = run.device?.id;
    final own = run.peers[run.userId];
    if (record == null || own == null || !(run.device?.published ?? false)) return;
    // one that doesn't open what stands, or whose backup is gone, is no key
    // to hand on
    if (record.unopened != null || record.missing) return;
    final missing = {
      for (final each in own.devices)
        if (each.trusted && each.id != self && !record.shared.contains(each.id)) each.id,
    };
    if (missing.isEmpty) return;
    final reached = await deliver(
      userId: run.userId,
      kind: DeviceKeys.backupKeyKind,
      payload: jsonEncode({'k': record.key, 'at': record.madeAt}),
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
    final (:ids, :at) = await run.backupOff();
    if (ids.isEmpty || !_remote.allowed || !(run.device?.published ?? false)) return;
    final reached = await deliver(
      userId: run.userId,
      kind: DeviceKeys.backupKeyKind,
      payload: jsonEncode({'off': true, 'at': at}),
      to: (each) => each.trusted && ids.contains(each.id),
    );
    final listed = {...?run.peers[run.userId]?.devices.map((each) => each.id)};
    // one gone from the account has nothing left to hear
    await run.saveBackupOff(ids.where((id) => !reached.contains(id) && listed.contains(id)).toSet(), at);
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
      {'off': true} && final map => (key: null, off: true, at: _millis(map['at'])),
      {'k': final String key} && final map => (key: _readKey(key), off: false, at: _millis(map['at'])),
      _ => (key: null, off: false, at: 0),
    };
    if (said.key == null && !said.off) {
      _report(const KeyFailure('unreadable_backup_key'));
      return;
    }
    await _fromTrusted(run, delivery);
    await _backupSerial(run, () async {
      final held = await _BackupRecord.read(run);
      switch (said.key) {
        // the backup was turned off
        case null:
          // a key made after that is another backup's, and stays
          if (held == null || held.madeAt > said.at) return;
          await run.forget(_BackupRecord.name);
          await run.backupGone();
          _unsaved(run, false);
          _recovery(run, .off);
          await _deleteWritten(run, held);
        case final String key when key == held?.key:
          if (held!.shared.contains(delivery.fromDeviceId)) return;
          await held.copyWith(shared: {...held.shared, delivery.fromDeviceId}).save(run);
        case final String key:
          if (held != null && !await _replaces(run, held, key, said.at)) {
            // the sender holds a key that opens nothing any more: it gets
            // this one, at the next sync
            await held.copyWith(shared: {...held.shared}..remove(delivery.fromDeviceId)).save(run);
            return;
          }
          // a device that went since this key was made took it along,
          // however late the key comes: the mark stands for it
          await run.backupKeyMade(said.at);
          await _BackupRecord(key: key, madeAt: said.at, shared: {delivery.fromDeviceId}, pending: true).save(run);
          _unsaved(run, false);
          _recovery(run, await run.backupExposed() ? .exposed : .on);
      }
    });
    _backupSoon(run);
  }

  static int _millis(Object? value) => value is int ? value : 0;

  /// Whether [key], made at [madeAt] and handed over by a device of the
  /// account's, takes the place of the one [held]: the one that opens the
  /// backup that stands is the account's key, whichever came last. Where
  /// that can't be told (no backup, no network), the one made later.
  Future<bool> _replaces(_Run run, _BackupRecord held, String key, int madeAt) async {
    bool opens(String candidate, String revision, String content) {
      try {
        _guard(
          () => Sealbox.openBackup(
            recoveryKey: candidate,
            context: _contextOf(run.userId, revision),
            sealed: content,
          ),
        );
        return true;
      } on KeyFailure catch (failure) {
        // a later build's, under this very key
        return failure.code == 'backup_version';
      }
    }

    if (_remote.allowed) {
      try {
        final remote = await run.service.getKeyBackup().timeout(DeviceKeys._answerTime);
        run.check();
        if (remote case KeyBackup(:final revision, :final String content)) {
          if (opens(held.key, revision, content)) return false;
          if (opens(key, revision, content)) return true;
        }
      } on _Stopped {
        rethrow;
      } catch (_) {
        // not known from the server: told by when each was made
      }
    }
    return madeAt > held.madeAt;
  }

  /// After word that the backup is off: one that stands under the revision
  /// this device last wrote or read was written after it was turned off, by
  /// this device or another that hadn't heard. It goes too.
  Future<void> _deleteWritten(_Run run, _BackupRecord held) async {
    final revision = held.revision;
    if (revision == null || !_remote.allowed) return;
    try {
      final remote = await run.service.getKeyBackup().timeout(DeviceKeys._answerTime);
      run.check();
      if (remote?.revision == revision) {
        await run.service.deleteKeyBackup(revision).timeout(DeviceKeys._answerTime);
      }
    } on _Stopped {
      rethrow;
    } on ServerRefusal catch (refusal) {
      // changed or gone on the way: not this device's to delete
      if (!const {'backup_changed', 'no_backup', 'not_found'}.contains(refusal.code)) _report(refusal);
    } catch (error, stacktrace) {
      _report(error, stacktrace);
    }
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
      await _settleMade(run);
      final record = await _BackupRecord.read(run);
      final remote = await run.service.getKeyBackup().timeout(DeviceKeys._answerTime);
      run.check();
      final status = await _standing(run, record, remote);
      _unsaved(run, record?.unsaved ?? false);
      _recovery(run, status);
      return status;
    });
  }

  /// A recovery key this device made and never saw written: its write may
  /// have landed after this device stopped waiting for it, or was cut short
  /// with the app. Where the backup that stands is that write, the key is
  /// the account's, and is kept and shown; where it isn't, and the write
  /// can't still be on its way, the key was never anyone's.
  Future<void> _settleMade(_Run run) async {
    final made = await _MadeKey.read(run);
    if (made == null || !_remote.allowed) return;
    final remote = await run.service.getKeyBackup().timeout(DeviceKeys._answerTime);
    run.check();
    if (remote case KeyBackup(:final revision, :final String content) when made.sent.contains(revision)) {
      if (_opened(run, made.key, revision, content) case final _BackupContent opened) {
        await _keepMade(run, made, revision: revision, generation: opened.generation);
        return;
      }
    }
    final waited = (_now().millisecondsSinceEpoch - made.sentAt).abs();
    if (waited > _landsWithin.inMilliseconds) await run.forget(_MadeKey.name);
  }

  /// [made] is the account's recovery key from here on: the backup stands
  /// under it as [revision]. Unsaved until the person says they kept it.
  Future<void> _keepMade(
    _Run run,
    _MadeKey made, {
    required String revision,
    required int generation,
    String? digest,
  }) async {
    // no device that went before it was made ever held this one
    await run.backupKeyMade(made.at);
    await run.saveBackupOff(const {}, 0);
    await _BackupRecord(
      key: made.key,
      madeAt: made.at,
      revision: revision,
      generation: generation,
      digest: digest,
      unsaved: true,
    ).save(run);
    await run.forget(_MadeKey.name);
    _unsaved(run, true);
    _recovery(run, await run.backupExposed() ? .exposed : .on);
  }

  Future<String?> _unsavedKey() async {
    final run = _run;
    if (run == null) return null;
    try {
      final record = await _backupSerial(run, () => _BackupRecord.read(run));
      return (record?.unsaved ?? false) ? record?.key : null;
    } on _Stopped {
      return null;
    }
  }

  Future<void> _keySaved() async {
    final run = _run;
    if (run == null) return;
    try {
      await _backupSerial(run, () async {
        final record = await _BackupRecord.read(run);
        if (record == null || !record.unsaved) return;
        await record.copyWith(unsaved: false).save(run);
      });
    } on _Stopped {
      return;
    }
    _unsaved(run, false);
  }

  /// A new recovery key, and the backup written under it. With [replace],
  /// in the place of whatever stands; without, only as the account's first.
  ///
  /// The key is kept on this device before anything is sent, with the
  /// revision it is sent as: a write that lands after this device stopped
  /// waiting, or whose answer the app didn't live to see, is found again
  /// ([_settleMade]) and never leaves the account's backup under a key
  /// nobody holds. A try after one cut short goes on with the same key.
  Future<String> _newRecoveryKey({required bool replace}) {
    return _recover((run) async {
      var made =
          await _MadeKey.read(run) ?? _MadeKey(key: _guard(Sealbox.newRecoveryKey), at: _now().millisecondsSinceEpoch);
      final before = await _BackupRecord.read(run);
      final held = await _heldKeys(run);
      for (final _ in Iterable<int>.generate(_tries)) {
        final remote = await run.service.getKeyBackup().timeout(DeviceKeys._answerTime);
        run.check();
        // a try before this one landed after all
        if (remote case KeyBackup(:final revision, :final String content) when made.sent.contains(revision)) {
          if (_opened(run, made.key, revision, content) case final _BackupContent opened) {
            await _keepMade(run, made, revision: revision, generation: opened.generation);
            _backupSoon(run);
            return made.key;
          }
        }
        if (remote != null && !replace) {
          await run.forget(_MadeKey.name);
          throw const RecoveryRefused(.exists);
        }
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
          ..generation = max(base?.generation ?? 0, before?.generation ?? 0) + 1
          ..madeAt = made.at;
        final revision = _newId();
        // kept first: from here the server may hold a backup under this key
        made = _MadeKey(
          key: made.key,
          at: made.at,
          sent: [...made.sent, revision],
          sentAt: _now().millisecondsSinceEpoch,
        );
        await made.save(run);
        try {
          await run.service
              .saveKeyBackup(
                content: _fitted(run, made.key, revision, merged),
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
        await _keepMade(run, made, revision: revision, generation: merged.generation, digest: _digest(held));
        _backupSoon(run);
        return made.key;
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
      final _BackupContent content;
      try {
        content = _open(run, key, revision, sealed);
      } on KeyFailure catch (failure) {
        throw RecoveryRefused(failure.code == 'backup_version' ? .newer : .wrongKey);
      }
      // a key made here and never written is nobody's now
      await run.forget(_MadeKey.name);
      await run.backupKeyMade(content.madeAt);
      // kept first: cut short, the next start goes on taking what is left
      await _BackupRecord(
        key: key,
        madeAt: content.madeAt,
        revision: revision,
        generation: content.generation,
        pending: true,
      ).save(run);
      _unsaved(run, false);
      await run.saveBackupOff(const {}, 0);
      // a note key out of a backup was held by devices this one never saw:
      // the next note seals under one made here
      await run.notesRekeyNext();
      await _restore(run, content, await _heldKeys(run));
      _recovery(run, await run.backupExposed() ? .exposed : .on);
      // what this device holds beyond the backup goes into it
      _backupSoon(run);
    });
  }

  Future<void> _turnOffRecovery() {
    return _recover((run) async {
      var gone = false;
      for (final _ in Iterable<int>.generate(_tries)) {
        final remote = await run.service.getKeyBackup().timeout(DeviceKeys._answerTime);
        run.check();
        if (remote == null) {
          gone = true;
          break;
        }
        try {
          await run.service.deleteKeyBackup(remote.revision).timeout(DeviceKeys._answerTime);
          gone = true;
        } on ServerRefusal catch (refusal) {
          switch (refusal.code) {
            // written again on the way: the one that stands now goes
            case 'backup_changed':
              continue;
            case 'not_found' || 'no_backup':
              gone = true;
            default:
              rethrow;
          }
        }
        break;
      }
      // it still stands: nothing is forgotten, and no device is told
      if (!gone) throw const RecoveryRefused(.unreachable);
      final record = await _BackupRecord.read(run);
      await run.forget(_BackupRecord.name);
      await run.forget(_MadeKey.name);
      await run.backupGone();
      // every device that may hold the key hears it is off
      final self = run.device?.id;
      await run.saveBackupOff({
        ...(await run.backupOff()).ids,
        ...?record?.shared,
        for (final each in run.peers[run.userId]?.devices ?? const <PeerDevice>[])
          if (each.trusted && each.id != self) each.id,
      }, _now().millisecondsSinceEpoch);
      _unsaved(run, false);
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
/// that goes up with each write; `a`, when its key was made; `m`, the makers, each `[user, device,
/// signing key]`; `t`, by thread, each key `[session, exported key, maker's
/// place in m, proof, day]`; `k`, the note keys by id, each `[key, day]`;
/// `x`, the sessions of thread keys left out for room, oldest first.
class _BackupContent {
  static const _version = 1;

  /// The most sessions remembered as left out: past it the oldest are
  /// forgotten, and a device that still holds one may put it back.
  static const _mostLeft = 4096;

  int generation;

  /// When the key this is sealed under was made, by its maker's clock.
  int madeAt;
  final Map<String, Map<String, _BackedKey>> threads;
  final Map<String, ({String key, int day})> notes;

  /// Thread keys that were in a backup and were left out of a later one for
  /// room: no device puts them back, though every one of them holds them.
  final List<String> left;

  new({
    required this.generation,
    required this.threads,
    required this.notes,
    this.madeAt = 0,
    List<String>? left,
  }) : left = left ?? [];

  new empty() : generation = 0, madeAt = 0, threads = {}, notes = {}, left = [];

  int get count => threads.values.fold(notes.length, (count, keys) => count + keys.length);

  String encode() {
    final makers = {
      for (final key in threads.values.expand((each) => each.values)) (key.userId, key.deviceId, key.signingKey),
    }.toList();
    final places = {for (final (index, maker) in makers.indexed) maker: index};
    return jsonEncode({
      'v': _version,
      'n': generation,
      'a': madeAt,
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
          madeAt: switch (map['a']) {
            final int madeAt => madeAt,
            _ => 0,
          },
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
    final byDay = [
      for (final keys in threads.values)
        for (final MapEntry(key: session, value: key) in keys.entries) (day: key.day, session: session),
    ]..sort((a, b) => a.day.compareTo(b.day));
    if (byDay.isEmpty) return false;
    final going = {for (final each in byDay.take(max(1, byDay.length ~/ 10))) each.session};
    for (final keys in threads.values) {
      keys.removeWhere((session, _) => going.contains(session));
    }
    left.addAll(going);
    if (left.length > _mostLeft) left.removeRange(0, left.length - _mostLeft);
    return true;
  }
}

/// A recovery key this device made and hasn't seen written yet: kept before
/// anything is sent, with every revision it was sent as, so a write whose
/// answer never came is known for this key's when it is found standing.
class _MadeKey {
  static const name = 'backup.made';

  final String key;

  /// When it was made, by this device's clock.
  final int at;
  final List<String> sent;

  /// When the last of [sent] went.
  final int sentAt;

  const new({required this.key, required this.at, this.sent = const [], this.sentAt = 0});

  static Future<_MadeKey?> read(_Run run) async {
    return switch (_Run._decode(await run.read(name))) {
      {'key': final String key, 'at': final int at, 'sent': final List sent, 'sentAt': final int sentAt} => _MadeKey(
        key: key,
        at: at,
        sent: [...sent.whereType<String>()],
        sentAt: sentAt,
      ),
      _ => null,
    };
  }

  Future<void> save(_Run run) => run.write(name, jsonEncode({'key': key, 'at': at, 'sent': sent, 'sentAt': sentAt}));
}

/// What this device keeps of the backup: the recovery key and when it was
/// made, the revision it last read or wrote and the count inside it, which
/// keys it held then, the devices the key reached, a revision the key didn't
/// open, whether the backup was found gone, whether some of the backup's keys
/// still wait to be taken, and whether the person has yet to say they saved a
/// key made here.
class _BackupRecord {
  static const name = 'backup';

  final String key;
  final int madeAt;
  final String? revision;
  final int generation;
  final String? digest;
  final Set<String> shared;
  final String? unopened;
  final bool missing;
  final bool pending;
  final bool unsaved;

  const new({
    required this.key,
    this.madeAt = 0,
    this.revision,
    this.generation = 0,
    this.digest,
    this.shared = const {},
    this.unopened,
    this.missing = false,
    this.pending = false,
    this.unsaved = false,
  });

  /// With what is named; [unopened] stands only for the revision it names,
  /// and [missing] until one is read or written, so a revision clears both.
  _BackupRecord copyWith({
    String? revision,
    int? generation,
    String? digest,
    Set<String>? shared,
    String? unopened,
    bool? missing,
    bool? pending,
    bool? unsaved,
  }) {
    return _BackupRecord(
      key: key,
      madeAt: madeAt,
      revision: revision ?? this.revision,
      generation: generation ?? this.generation,
      digest: digest ?? this.digest,
      shared: shared ?? this.shared,
      unopened: unopened ?? (revision == null && missing == null ? this.unopened : null),
      missing: missing ?? (revision == null && unopened == null ? this.missing : false),
      pending: pending ?? this.pending,
      unsaved: unsaved ?? this.unsaved,
    );
  }

  static Future<_BackupRecord?> read(_Run run) async {
    return switch (_Run._decode(await run.read(name))) {
      {'key': final String key} && final map => _BackupRecord(
        key: key,
        madeAt: switch (map['at']) {
          final int madeAt => madeAt,
          _ => 0,
        },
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
        missing: map['missing'] == true,
        pending: map['pending'] == true,
        unsaved: map['unsaved'] == true,
      ),
      _ => null,
    };
  }

  Future<void> save(_Run run) {
    return run.write(
      name,
      jsonEncode({
        'key': key,
        'at': madeAt,
        'revision': ?revision,
        'n': generation,
        'digest': ?digest,
        'shared': shared.toList(),
        'unopened': ?unopened,
        if (missing) 'missing': true,
        if (pending) 'pending': true,
        if (unsaved) 'unsaved': true,
      }),
    );
  }
}
