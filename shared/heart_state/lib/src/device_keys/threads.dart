part of '../device_keys.dart';

/// A message sealed for a thread: the [content] that goes on the wire, and
/// the franking [commitment] that travels beside it.
typedef SealedMessage = ({String content, String commitment});

/// One stored thread item, as opening it needs it: [senderId] is who the
/// server says sent it, which has to be whoever shared the key it was sealed
/// under. None for someone who has since deleted their account (#899): the
/// key says who it was.
typedef ThreadCiphertext = ({String id, String? senderId, String content, String commitment});

/// A device asked this one for keys of [threadId]'s: [deviceId] is the device
/// that asked and [userId] whose it is, already known to be one whom this
/// device's keys for the thread reached; [sessions] the keys it lacks, of
/// those this device made and, for one of the account's own, of those it
/// holds with proof of the device that made them (#756).
typedef KeyRequest = ({String threadId, String userId, String deviceId, Set<String> sessions});

/// Answers whether [KeyRequest] was dealt with, answered or turned down for
/// good; false keeps it on the device to be handed over again later.
typedef KeyRequestHandler = Future<bool> Function(KeyRequest request);

/// What became of opening one thread item.
sealed class OpenedMessage {
  const new();
}

/// Opened: the words, and what a report needs to show they were said.
final class Opened extends OpenedMessage {
  final String text;

  /// Who sealed it: whoever shared the key it opened under, which the
  /// server's word for the sender, when it has one, matches.
  final String senderId;

  /// The key that proves [text] against the item's commitment.
  final String frankingKey;

  /// The device that sealed it, where the key it was sealed under came with
  /// one: what a message from a device nobody approved is marked by (#763).
  /// Null for a key from before devices were kept.
  final String? deviceId;

  const new({required this.text, required this.senderId, required this.frankingKey, this.deviceId});
}

/// Sealed under a key that hasn't reached this device yet: it opens once it
/// arrives.
final class Locked extends OpenedMessage {
  /// Whether its key may still come. False once the device that made it is
  /// one no list holds any more, so nobody of the account's can pass it on
  /// with a proof to check (#756): only that device itself could hand it over.
  final bool awaited;

  const new({this.awaited = true});
}

/// Never opens here: not a sealed message, sealed under a key its sender
/// didn't share, words that don't match their commitment, or a second message
/// at a position another already took.
final class Refused extends OpenedMessage {
  const new();
}

/// What messages want of encryption (#556): sealing to a thread, sharing its
/// key with whoever reads it, and opening what is stored there.
abstract interface class ThreadCipher {
  /// Seals [text] for [threadId] under this device's current key for it,
  /// which it makes the first time. Needs no network.
  Future<SealedMessage> seal(String threadId, String text);

  /// Hands every key this device made for [threadId] to each device of
  /// [userId]'s, and of the account's own that this device trusts, that
  /// doesn't hold it yet.
  ///
  /// Refuses with [KeyMismatch] when [userId]'s devices don't match
  /// [fingerprint].
  Future<void> share(String threadId, {required String userId, String? fingerprint});

  /// Opens [items], in the server's order: the first item at a position wins
  /// it, and a later one there is [Refused].
  Future<List<OpenedMessage>> open(String threadId, List<ThreadCiphertext> items);

  /// Reads what waits for this device, thread keys among it: what a thread
  /// shown [Locked] asks for when no push said a key was there.
  Future<void> receive();

  /// The thread whose key just arrived, so what was [Locked] can open.
  Stream<String> get threadKeys;

  /// Asks whoever sealed [items] for the keys this device lacks to open them,
  /// and the account's own devices, which may hold them too (#756), once in a
  /// while per key, however often it is called. The other person's devices
  /// are checked against [fingerprint]. Never throws: what fails is reported,
  /// and asked again later.
  Future<void> ask(String threadId, List<ThreadCiphertext> items, {String? fingerprint});

  /// Who decides whether a request for keys is answered: what reads the
  /// threads. Until there is one, requests wait on the device.
  set onKeyRequest(KeyRequestHandler? handler);

  /// Hands the keys [request] names to the device that asked, when it is one
  /// this device shares with: the other person's checked against
  /// [fingerprint], the account's own once trusted. Keys this device holds
  /// and didn't make go only to one of the account's own it trusts, each with
  /// its maker's proof (#756). Refuses with [KeyMismatch] as [share] does.
  Future<void> answer(KeyRequest request, {String? fingerprint});
}

/// Stored threads (Megolm) for messages (#556), in the vault beside the
/// device's own keys.
///
/// Each device seals with a key of its own per thread, and shares it, inside
/// pairwise sessions, with every device of the other person's, and with the
/// account's own devices this one trusts: pinned, which a compared code
/// makes them, or vouched for from one that is. A key is shared from
/// its first message, so a device that comes later reads the whole session.
///
/// The other person's new device is never held back (#763): it gets the keys
/// made from the moment it was added, whoever approved it. The keys from
/// before go only to one its owner approved or that was checked in person,
/// so someone holding only a password reads nothing already said; the key
/// in use is replaced when such a device appears, and the next message is
/// sealed under one it gets.
/// A key is replaced after [_messagesPerKey] messages, after [_keyLife], when
/// one of the devices it reached is no longer listed (checked as it seals,
/// against the devices last read, so a removal heard before a relaunch counts
/// after it), and when its saved state turns out older than its counter: a
/// state restored from somewhere would seal at positions already used.
extension _Threads on DeviceKeys {
  static const _messagesPerKey = 100;
  static const _keyLife = Duration(days: 7);

  /// How long a share that reached everyone holds before devices are read
  /// again, unless one of them changed meanwhile.
  static const _shareLife = Duration(minutes: 10);

  /// How long before a key asked for and still missing is asked for again.
  static const _askAgain = Duration(minutes: 15);

  /// How long before a request that reached no device is tried again.
  static const _reachAgain = Duration(minutes: 1);

  /// The most keys one request names: it travels in a single queue item.
  static const _keysPerAsk = 4;

  Future<SealedMessage> _seal(String threadId, String text) async {
    final run = _run;
    if (run == null) throw StateError('device keys are off');
    await _local(run);
    return _serial(run, () async {
      final franked = Sealbox.frank(text);
      final record = await _ThreadRecord.read(run, threadId);
      // a device that held the current key and is gone: sealed under a new
      // one it never gets
      if (record.held(record.current) case final Map<String, String> held when await run.heldByGone(held)) {
        record.current = null;
      }
      // a device of the other person's added since the key was made, that
      // nobody approved: it gets no key from before it, so what is sealed
      // now goes under a new one, which it does get (#763)
      if (record.current case final _Outbound out when await _joinedSince(run, record, out)) {
        record.current = null;
      }
      // a second try under a new key, when the first finds its state stale
      final sealed =
          await _sealOnce(run, threadId, record, franked.inner) ??
          await _sealOnce(run, threadId, record, franked.inner) ??
          (throw const KeyFailure('stale_thread_key'));
      return (content: sealed, commitment: franked.commitment);
    });
  }

  /// Seals [inner] under [record]'s current key, made or replaced when due,
  /// and answers the content to send. Null when the key's state is older than
  /// its counter: it would seal at a position already used, so the key is
  /// dropped for the next try to replace.
  Future<String?> _sealOnce(_Run run, String threadId, _ThreadRecord record, String inner) async {
    final current = switch (record.current) {
      final _Outbound out when !out.due(_now(), _messagesPerKey, _keyLife) => out,
      _ => await _newKey(run, threadId, record),
    };
    final sealed = _guard(() => run.sealbox.sealToThread(current.outbound, inner));
    final counter = await run.read('thread.$threadId.next.${sealed.sessionId}');
    if (sealed.messageIndex < (int.tryParse(counter ?? '') ?? 0)) {
      record.current = null;
      return null;
    }
    // saved before it travels: an older state would reuse the position
    record.current = current.copyWith(outbound: sealed.outbound, count: sealed.messageIndex + 1);
    await record.save(run);
    await run.write('thread.$threadId.next.${sealed.sessionId}', '${sealed.messageIndex + 1}');
    return _ThreadEnvelope(sessionId: sealed.sessionId, ciphertext: sealed.ciphertext).encode();
  }

  /// Whether a device nobody approved was added, since [out] was made, to
  /// the devices of someone it reached, and doesn't hold it: read from the
  /// vault, as [_Run.heldByGone] is, so it needs no network.
  Future<bool> _joinedSince(_Run run, _ThreadRecord record, _Outbound out) async {
    final held = record.held(out) ?? const <String, String>{};
    for (final owner in held.values.toSet()) {
      if (owner == run.userId) continue;
      final (seen, settled) = (await run.seen(owner), await run.settled(owner));
      final joined = seen.entries.any(
        (each) => switch (each.value) {
          final DateTime added =>
            added.isAfter(out.createdAt) && !settled.containsKey(each.key) && !held.containsKey(each.key),
          null => false,
        },
      );
      if (joined) return true;
    }
    return false;
  }

  /// A new key for [threadId], joined at once so this device reads its own.
  Future<_Outbound> _newKey(_Run run, String threadId, _ThreadRecord record) async {
    final device = await _local(run);
    final made = _guard(run.sealbox.newThread);
    final joined = _guard(() => run.sealbox.joinThread(made.sessionKey));
    final proof = _prove(run, device, threadId, made.sessionId);
    final inbound = await _InboundKeys.read(run, threadId);
    inbound.keys[joined.sessionId] = (
      inbound: joined.inbound,
      from: run.userId,
      maker: _Maker(deviceId: device.id, signingKey: _signingKey(run, device), proof: proof),
      via: .maker,
    );
    await inbound.save(run);
    await run.addThread(threadId);
    final out = _Outbound(outbound: made.outbound, sessionId: made.sessionId, createdAt: _now(), count: 0);
    record
      ..current = out
      ..own.add(
        _OwnKey(
          sessionId: made.sessionId,
          sessionKey: made.sessionKey,
          shared: {},
          proof: proof,
          madeAt: out.createdAt,
        ),
      );
    await record.save(run);
    _backupSoon(run);
    return out;
  }

  /// This device's word that it made [sessionId] for [threadId]: what lets a
  /// device that holds the key pass it on without being able to say it was
  /// anyone else's (#756).
  String _prove(_Run run, _Device device, String threadId, String sessionId) {
    final message = DeviceKeys.threadKeyMessage(
      threadId: threadId,
      sessionId: sessionId,
      userId: run.userId,
      deviceId: device.id,
    );
    return _guard(() => run.sealbox.sign(device.account, message));
  }

  String _signingKey(_Run run, _Device device) => _guard(() => run.sealbox.accountKeys(device.account).signingKey);

  Future<void> _share(String threadId, {required String userId, String? fingerprint}) async {
    final run = _run;
    if (run == null) throw StateError('device keys are off');
    final readers = {userId, run.userId};
    final fresh = switch (run.sharedAt[threadId]) {
      final DateTime at => _now().difference(at) < _shareLife,
      null => false,
    };
    final record = await _serial(run, () => _ThreadRecord.read(run, threadId));
    if (fresh && record.own.every((key) => readers.every((reader) => _covers(run, key, reader)))) return;

    await _sharing(run, threadId, () async {
      final peers = [
        for (final reader in readers) await _reader(reader, other: userId, fingerprint: fingerprint),
      ];
      await _shareWith(run, threadId, peers, other: userId);
    });
    run.sharedAt[threadId] = _now();
  }

  /// [reader]'s devices, read and checked for a share with [other]: only the
  /// other person's answer to the link's [fingerprint]. Throws [KeyMismatch]
  /// when they don't, and [KeyFailure] `no_devices` for the other person
  /// with no device to read on: nothing is sent yet.
  Future<Peer> _reader(String reader, {required String other, String? fingerprint}) async {
    final peer = await devicesOf(reader, fingerprint: reader == other ? fingerprint : null);
    if (peer.check == .mismatch) throw KeyMismatch(reader);
    if (reader == other && peer.devices.isEmpty) throw const KeyFailure('no_devices');
    return peer;
  }

  /// Runs [step], one of [threadId]'s shares, after any other under way: each
  /// reads whom the keys reached, and two at once would both send them.
  Future<void> _sharing(_Run run, String threadId, Future<void> Function() step) {
    final done = (run.sharing[threadId] ?? Future<void>.value()).then((_) {
      run.check();
      return step();
    });
    run.sharing[threadId] = done.then<void>((_) {}, onError: (_) {});
    return done;
  }

  /// Hands every key this device made for [threadId] to the devices of
  /// [peers] that get them and don't hold them yet, all in one request.
  /// Each of [peers] is someone's devices as just read and checked: they are
  /// not read again here, and one removed since is the server's to refuse.
  /// A key that reached none of the [other] person's devices throws: what it
  /// seals would wait.
  ///
  /// [resend] names keys a device asked for, which it gets again even when
  /// they reached it before: they never opened there.
  ///
  /// In one turn, so a key sealed meanwhile waits for it. What the server
  /// took is kept as shared even when it refused another item, whose
  /// [ServerRefusal] is thrown then, as sending that item alone would have.
  Future<void> _shareWith(
    _Run run,
    String threadId,
    List<Peer> peers, {
    String? other,
    ({String deviceId, Set<String> sessions})? resend,
  }) async {
    final (:answers, :unreached) = await _serial(run, () async {
      final device = await _local(run);
      final record = await _ThreadRecord.read(run, threadId);
      final items = <OutgoingItem>[];
      // whose device each item is for, and the key it carries
      final carried = <({String reader, _OwnKey key})>[];
      // the keys some device of the other person's still lacks
      final owed = <_OwnKey>{};
      var replaced = false;
      for (final peer in peers) {
        final reader = peer.userId;
        for (final key in record.own) {
          final receiving = {
            for (final each in peer.devices)
              if (_gets(run, peer, each, key)) each.id,
          };
          // the key in use, and a device that gets none from before it was
          // added: the next message is sealed under a new one (#763)
          if (key.sessionId == record.current?.sessionId &&
              peer.devices.any((each) => _receives(run, peer, each) && !receiving.contains(each.id))) {
            record.current = null;
            replaced = true;
          }
          final again = switch (resend) {
            (:final deviceId, :final sessions) when sessions.contains(key.sessionId) => deviceId,
            _ => null,
          };
          // a key from before proofs goes once more to every device, the ones
          // that hold it too: without its proof none of them can pass it on
          final unproved = key.proof == null;
          final missing = receiving
              .where((id) => id != device.id && (unproved || !key.shared.containsKey(id) || id == again))
              .toSet();
          if (missing.isEmpty) continue;
          _checkSends(run, device);
          if (reader == other) owed.add(key);
          final proof = key.proof ??= _prove(run, device, threadId, key.sessionId);
          final sealed = await _sealTo(
            run,
            device,
            peer,
            kind: DeviceKeys.threadKeyKind,
            payload: jsonEncode({'t': threadId, 'k': key.sessionKey, 'd': device.id, 'p': proof}),
            to: (each) => missing.contains(each.id),
          );
          items.addAll(sealed);
          carried.addAll(sealed.map((_) => (reader: reader, key: key)));
        }
      }
      final answers = await _enqueue(run, device, items);
      final reached = [
        for (final (index, answer) in answers.indexed)
          if (answer.queued) (to: items[index].recipientDeviceId, of: carried[index]),
      ];
      for (final (:to, of: (:reader, :key)) in reached) {
        key.shared[to] = reader;
      }
      if (reached.isNotEmpty || replaced) await record.save(run);
      return (
        answers: answers,
        // a key none of the other person's devices holds: what it seals
        // waits; one of the account's own can catch up later
        unreached: owed.any((key) => !key.shared.containsValue(other)),
      );
    });
    _changed(run);
    if (DeviceKeys._refusalIn(answers) case final ServerRefusal refusal) throw refusal;
    if (unreached) throw const KeyFailure('key_unreached');
  }

  /// Hands the keys of every thread this device made one for to the
  /// account's devices it trusts and that don't hold them yet: a device just
  /// let in reads what was said before it, without waiting for the next
  /// message.
  Future<void> _shareThreadsWithOwn(_Run run) async {
    final threads = await _serial(run, run.threads);
    if (threads.isEmpty) return;
    final own = run.peers[run.userId] ?? await devicesOf(run.userId);
    for (final threadId in threads) {
      await _sharing(run, threadId, () => _shareWith(run, threadId, [own]));
    }
  }

  /// Hands the keys of every thread this device shared with [peer], someone
  /// else's devices as just read, to the ones that get them and don't hold
  /// them yet: a device just checked in person reads what was said before
  /// it (#763). Under a fingerprint none of theirs matches, nothing is sent.
  Future<void> _shareThreadsWithPerson(_Run run, Peer peer) async {
    if (peer.check == .mismatch || peer.userId == run.userId) return;
    for (final threadId in await _serial(run, run.threads)) {
      final record = await _serial(run, () => _ThreadRecord.read(run, threadId));
      if (!record.own.any((key) => key.shared.containsValue(peer.userId))) continue;
      await _sharing(run, threadId, () => _shareWith(run, threadId, [peer]));
    }
  }

  /// Whether [key] reached every device of [reader]'s this device last read
  /// and shares with, proof and all: one from before proofs has yet to.
  bool _covers(_Run run, _OwnKey key, String reader) {
    final peer = run.peers[reader];
    if (peer == null || key.proof == null) return false;
    return peer.devices.every(
      (each) => each.id == run.device?.id || !_gets(run, peer, each, key) || key.shared.containsKey(each.id),
    );
  }

  /// Whether [device], one of [peer]'s, gets this device's thread keys at
  /// all. The account's own only once trusted: one the server merely lists
  /// could be anyone's, and gets its keys once a code is compared with it or
  /// a trusted one vouches. The other person's always (#763): a new device
  /// of theirs is announced, not held back. Under a fingerprint none of
  /// their devices matches nothing is sent at all, which [_sealTo] sees to.
  bool _receives(_Run run, Peer peer, PeerDevice device) {
    return switch (peer.userId == run.userId) {
      true => device.trusted,
      false => true,
    };
  }

  /// Whether [device], one of [peer]'s, gets [key]. The other person's
  /// device that its owner didn't approve and nobody checked in person gets
  /// the keys made since it was added, and none from before: it reads what
  /// is said from then on, never anything older (#763). Approved or checked
  /// later, it gets the rest.
  bool _gets(_Run run, Peer peer, PeerDevice device, _OwnKey key) {
    if (!_receives(run, peer, device)) return false;
    if (peer.userId == run.userId || device.approved) return true;
    return switch ((device.addedAt, key.madeAt)) {
      // a key from before this was kept: from before the device was known
      // for what it is, and held back as it was then
      (_, null) => false,
      // every device not approved has a moment it was first told of, so
      // this is one nothing is known of: it waits
      (null, DateTime _) => false,
      (final DateTime added, final DateTime made) => !made.isBefore(added),
    };
  }

  /// The device that handed each of [threadId]'s keys over as the one it
  /// made, by session: whose messages they are, for the mark a device nobody
  /// approved carries (#763). The pairwise session says which device sent a
  /// key, so this needs no proof; a key from before it was kept has none.
  Future<Map<String, String>> _sealers(_Run run, String threadId) async {
    return switch (_Run._decode(await run.read('thread.$threadId.sealers'))) {
      final Map map => {
        for (final MapEntry(:key, :value) in map.entries)
          if (value case final String deviceId) '$key': deviceId,
      },
      null => {},
    };
  }

  Future<List<OpenedMessage>> _openThread(String threadId, List<ThreadCiphertext> items) async {
    final run = _run;
    if (run == null) return [for (final _ in items) const Locked()];
    final _InboundKeys inbound;
    final Set<String> unpassable;
    final Map<String, String> sealers;
    try {
      await _local(run);
      (inbound, unpassable, sealers) = await _serial(run, () async {
        return (
          await _InboundKeys.read(run, threadId),
          await _unpassable(run, threadId),
          await _sealers(run, threadId),
        );
      });
    } on _Stopped {
      // removed, or stopped on the way: nothing opens with keys it no longer has
      return [for (final _ in items) const Locked()];
    }
    // (session, position) → the item that took it
    final taken = <(String, int), String>{};
    return [
      for (final item in items) _openOne(run, inbound, unpassable, sealers, item, taken),
    ];
  }

  OpenedMessage _openOne(
    _Run run,
    _InboundKeys inbound,
    Set<String> unpassable,
    Map<String, String> sealers,
    ThreadCiphertext item,
    Map<(String, int), String> taken,
  ) {
    final envelope = _ThreadEnvelope.decode(item.content);
    if (envelope == null) return const Refused();
    final key = inbound.keys[envelope.sessionId];
    // a key of someone who has since left comes from nobody: no device of
    // theirs is listed to vouch for one passed on (#899)
    if (key == null) return Locked(awaited: item.senderId != null && !unpassable.contains(envelope.sessionId));
    // sealed under a key someone else shared: not what its sender said. With
    // no sender, as for someone who deleted their account, the key alone
    // says who wrote it (#899)
    if (item.senderId case final String sender when sender != key.from) return const Refused();
    try {
      final opened = run.sealbox.openFromThread(key.inbound, envelope.ciphertext);
      final position = (opened.sessionId, opened.messageIndex);
      if (taken[position] case final String other when other != item.id) return const Refused();
      taken[position] = item.id;
      final franked = Sealbox.openFranked(inner: opened.plaintext, commitment: item.commitment);
      return Opened(
        text: franked.plaintext,
        senderId: key.from,
        frankingKey: franked.frankingKey,
        // the device that handed the key over as its own, or the one a
        // passed-on key's proof names
        deviceId: sealers[opened.sessionId] ?? key.maker?.deviceId,
      );
    } on SealboxException catch (error) {
      return switch (error.code) {
        // a key that starts past this message: an earlier one may still come
        'not_known' => const Locked(),
        _ => const Refused(),
      };
    }
  }

  /// Asks the senders of [items] for the keys this device lacks, one request
  /// to each sender's devices, and one to the account's own for what the
  /// other person sealed: a device of the account's that holds a key passes
  /// it on (#756). Each key is asked for once in [_askAgain] of each of the
  /// two, kept across launches: what the other person's devices were asked
  /// says nothing of the account's own, which may only come to be trusted
  /// later, and are asked then at once.
  Future<void> _ask(String threadId, List<ThreadCiphertext> items, String? fingerprint) async {
    final run = _run;
    if (run == null || !_remote.allowed || !(run.device?.published ?? false)) return;
    final now = _now();
    // someone whose devices could take no request a moment ago is not asked
    // again with every read of a thread, each of which reads their devices:
    // soon, and at once when a device comes to be trusted
    bool reachable(String who) => switch (run.unreachedAt[who]) {
      final DateTime at => now.isBefore(at) || now.difference(at) >= _reachAgain,
      null => true,
    };
    final (inbound, makers, own, unpassable) = await _serial(run, () async {
      return (
        await _InboundKeys.read(run, threadId),
        await _Asked.read(run, threadId, own: false),
        await _Asked.read(run, threadId, own: true),
        await _unpassable(run, threadId),
      );
    });
    // asked lately, unless a device of the account's came to be trusted since
    bool due(DateTime? at, {DateTime? since}) => switch (at) {
      final DateTime at => now.difference(at) >= _askAgain || (since != null && at.isBefore(since)),
      null => true,
    };

    // sender → the keys of theirs this device lacks; none asked for someone
    // who deleted their account (#899), whose keys nobody can vouch for now
    final lacking = <String, Set<String>>{
      for (final sender in items.map((item) => item.senderId).nonNulls.toSet())
        sender: {
          for (final item in items)
            if (_ThreadEnvelope.decode(item.content) case _ThreadEnvelope(:final sessionId)
                when item.senderId == sender && !inbound.keys.containsKey(sessionId))
              sessionId,
        },
    };
    for (final MapEntry(key: sender, value: sessions) in lacking.entries) {
      // the devices that made them, for what the other person sealed
      if (sender != run.userId && reachable(sender)) {
        final wanted = sessions.where((session) => due(makers.at[session]));
        await _askEach(run, threadId, sender, wanted, fingerprint, own: false, now: now);
      }
      // and the account's own, which made its keys and may hold the other
      // person's: not for one whose maker no list holds, which they can't
      // pass on with a proof this device would take
      if (reachable(run.userId)) {
        final wanted = sessions.where(
          (session) => !unpassable.contains(session) && due(own.at[session], since: run.ownTrustedAt),
        );
        await _askEach(run, threadId, run.userId, wanted, null, own: true, now: now);
      }
    }
  }

  /// Asks [askee]'s devices for [sessions], a few to a request. One that
  /// reached no device, as when none of the account's own is trusted yet,
  /// stops there, unrecorded, to be asked again soon, when one could answer:
  /// the rest of the keys would reach no one either.
  Future<void> _askEach(
    _Run run,
    String threadId,
    String askee,
    Iterable<String> sessions,
    String? fingerprint, {
    required bool own,
    required DateTime now,
  }) async {
    for (final batch in _batches(sessions.toList(), _keysPerAsk)) {
      if (!await _askOnce(run, askee, threadId, batch, fingerprint, own: own)) {
        run.unreachedAt[askee] = now;
        return;
      }
      await _serial(run, () async {
        final latest = await _Asked.read(run, threadId, own: own);
        latest.at.removeWhere((_, at) => now.difference(at) >= _askAgain);
        latest.at.addAll({for (final session in batch) session: now});
        await latest.save(run);
      });
    }
  }

  /// The keys of [threadId] nobody of the account's can pass on: each made by
  /// a device of the other person's that no list holds any more.
  Future<Set<String>> _unpassable(_Run run, String threadId) async {
    return switch (_Run._decode(await run.read('thread.$threadId.unpassable'))) {
      {'sessions': final List sessions} => sessions.whereType<String>().toSet(),
      _ => {},
    };
  }

  /// Sends one request for [sessions] to [sender]'s devices: answers whether it
  /// counts as asked, which is when it reached a device or failed. A failure is
  /// reported, unless [sender] can no longer be reached at all.
  Future<bool> _askOnce(
    _Run run,
    String sender,
    String threadId,
    List<String> sessions,
    String? fingerprint, {
    required bool own,
  }) async {
    try {
      final reached = await deliver(
        userId: sender,
        kind: DeviceKeys.threadKeyRequestKind,
        payload: jsonEncode({'t': threadId, 's': sessions}),
        fingerprint: fingerprint,
        // only a device whose keys this one would take could have made them:
        // the account's own once trusted, and any of the other person's,
        // whose new devices are taken at their word and marked (#763)
        to: (device) => device.trusted || !own,
      );
      return reached.isNotEmpty;
    } on ServerRefusal catch (refusal, stacktrace) {
      switch (refusal.code) {
        // someone this account can no longer reach, as under a block or after
        // their account went: nothing to report
        case 'forbidden' || 'not_found' || 'bad_request':
          break;
        default:
          _report(refusal, stacktrace);
      }
      return true;
    } on _Stopped {
      rethrow;
    } catch (error, stacktrace) {
      _report(error, stacktrace);
      return true;
    }
  }

  /// Takes a request for keys: handed to [DeviceKeys.onKeyRequest] when this
  /// device made one of them and whoever asked is one its keys for the thread
  /// reached, or the account itself; dropped otherwise. Kept on the device
  /// until it is dealt with.
  Future<void> _takeKeyRequest(KeyDelivery delivery) async {
    final run = _run;
    if (run == null) throw StateError('device keys are off');
    final (threadId, sessions) = switch (_decodeMap(delivery.payload)) {
      {'t': final String threadId, 's': final List sessions} => (threadId, sessions.whereType<String>().toSet()),
      _ => (null, const <String>{}),
    };
    if (threadId == null) {
      _report(const KeyFailure('unreadable_key_request'));
      return;
    }
    final (record, inbound) = await _serial(run, () async {
      return (await _ThreadRecord.read(run, threadId), await _InboundKeys.read(run, threadId));
    });
    final own = {for (final key in record.own) key.sessionId};
    final made = own.intersection(sessions);
    // keys this device holds and didn't make, for the account's own only:
    // the other person's devices ask the ones that made theirs
    final held = switch (delivery.fromUserId == run.userId) {
      true => {
        for (final session in sessions.difference(own))
          if (inbound.keys[session]?.maker != null) session,
      },
      false => const <String>{},
    };
    if (made.isEmpty && held.isEmpty) return;
    final readers = {run.userId, for (final key in record.own) ...key.shared.values};
    if (!readers.contains(delivery.fromUserId)) return;
    final handler = _onKeyRequest;
    if (handler == null) throw const _Held();
    final request = (
      threadId: threadId,
      userId: delivery.fromUserId,
      deviceId: delivery.fromDeviceId,
      sessions: {...made, ...held},
    );
    if (!await handler(request)) throw const _Held();
  }

  Future<void> _answer(KeyRequest request, String? fingerprint) async {
    final run = _run;
    if (run == null) throw StateError('device keys are off');
    final own = request.userId == run.userId;
    final checked = switch (own) {
      true => null,
      false => fingerprint,
    };
    await _sharing(run, request.threadId, () async {
      final peer = await devicesOf(request.userId, fingerprint: checked);
      if (peer.check == .mismatch) throw KeyMismatch(request.userId);
      await _shareWith(
        run,
        request.threadId,
        [peer],
        resend: (deviceId: request.deviceId, sessions: request.sessions),
      );
      if (own) await _forward(run, request, peer);
    });
  }

  /// Passes on the keys [request] names that this device holds and didn't
  /// make, to the device that asked: one of the account's [own] that this
  /// device trusts, and no other. Each travels as this device reads it, from
  /// as far back as it reaches here, with the device that made it and that
  /// device's proof, checked; a key held without one stays where it is.
  Future<void> _forward(_Run run, KeyRequest request, Peer own) async {
    // a proof kept unchecked is checked now that it is to travel
    await _checkMakers(run, request.threadId, request.sessions);
    final answers = await _serial(run, () async {
      final device = await _local(run);
      final trusted = own.devices.any((each) => each.id == request.deviceId && each.id != device.id && each.trusted);
      if (!trusted) return const <EnqueuedItem>[];
      final record = await _ThreadRecord.read(run, request.threadId);
      final inbound = await _InboundKeys.read(run, request.threadId);
      final made = {for (final key in record.own) key.sessionId};
      final passed = [
        for (final session in request.sessions.difference(made))
          if (inbound.keys[session] case (
            :final inbound,
            :final from,
            maker: _Maker(:final deviceId, :final String signingKey, :final proof),
            via: _,
          ))
            (inbound: inbound, from: from, deviceId: deviceId, signingKey: signingKey, proof: proof),
      ];
      if (passed.isEmpty) return const <EnqueuedItem>[];
      _checkSends(run, device);
      final items = [
        for (final key in passed)
          ...await _sealTo(
            run,
            device,
            own,
            kind: DeviceKeys.threadKeyForwardKind,
            payload: jsonEncode({
              't': request.threadId,
              'x': _guard(() => run.sealbox.exportThread(key.inbound)),
              'u': key.from,
              'd': key.deviceId,
              's': key.signingKey,
              'p': key.proof,
            }),
            to: (each) => each.id == request.deviceId,
          ),
      ];
      return _enqueue(run, device, items);
    });
    if (DeviceKeys._refusalIn(answers) case final ServerRefusal refusal) throw refusal;
  }

  /// Checks the proofs of [sessions]' keys that were kept unchecked, their
  /// device's list unread when they came: against that list, where it can be
  /// read now. One that doesn't hold, or whose device no list names, is
  /// dropped, and its key stays where it is; one still unread waits.
  Future<void> _checkMakers(_Run run, String threadId, Set<String> sessions) async {
    final held = await _serial(run, () => _InboundKeys.read(run, threadId));
    final unchecked = {
      for (final session in sessions)
        if (held.keys[session] case (inbound: _, :final from, maker: final _Maker maker, via: _) when !maker.proved)
          session: (from: from, maker: maker),
    };
    if (unchecked.isEmpty) return;
    final read = {
      for (final MapEntry(key: session, value: (:from, :maker)) in unchecked.entries)
        session: await _signingKeyOf(run, from, maker.deviceId),
    };
    await _serial(run, () async {
      final inbound = await _InboundKeys.read(run, threadId);
      for (final MapEntry(key: session, value: (:key, read: listed)) in read.entries) {
        final (:from, :maker) = unchecked[session]!;
        final now = inbound.keys[session];
        // replaced meanwhile, by a key that came with a proof of its own
        if (now == null || now.maker?.proof != maker.proof || !listed) continue;
        final proved = switch (key) {
          final String signingKey => _proves(
            signingKey: signingKey,
            proof: maker.proof,
            threadId: threadId,
            sessionId: session,
            userId: from,
            deviceId: maker.deviceId,
          ),
          null => false,
        };
        inbound.keys[session] = (
          inbound: now.inbound,
          from: now.from,
          maker: switch (proved) {
            true => _Maker(deviceId: maker.deviceId, signingKey: key, proof: maker.proof),
            false => null,
          },
          via: now.via,
        );
      }
      await inbound.save(run);
    });
  }

  /// Takes a thread key another device shared: the device that made it, by
  /// its own word.
  Future<void> _takeThreadKey(KeyDelivery delivery) async {
    final run = _run;
    if (run == null) throw StateError('device keys are off');
    final payload = _decodeMap(delivery.payload);
    final (threadId, sessionKey) = switch (payload) {
      {'t': final String threadId, 'k': final String sessionKey} => (threadId, sessionKey),
      // nothing will ever open it: taken, and dropped
      _ => (null, null),
    };
    if (threadId == null || sessionKey == null) {
      _report(const KeyFailure('unreadable_thread_key'));
      return;
    }
    // a key from the account's own devices only from one this device trusts:
    // kept until it is, and taken then
    if (delivery.fromUserId == run.userId) await _fromTrusted(run, delivery);
    // the sending device's word that it made the key, kept only when it is
    // that device's: what this one passes on with it (#756)
    final proof = switch (payload) {
      {'d': final String deviceId, 'p': final String proof} when deviceId == delivery.fromDeviceId => proof,
      _ => null,
    };
    final listed = switch (proof) {
      String _ => await _signingKeyOf(run, delivery.fromUserId, delivery.fromDeviceId),
      null => null,
    };
    final taken = await _serial(run, () async {
      final ({String inbound, String sessionId, int firstKnownIndex}) joined;
      try {
        joined = _guard(() => run.sealbox.joinThread(sessionKey));
      } on KeyFailure catch (failure) {
        // a key the library refuses opens nothing, however often it is handed
        // again: taken, and dropped
        _report(failure);
        return _Taken.dropped;
      }
      final maker = switch ((proof, listed)) {
        (final String proof, (key: final String signingKey, read: _))
            when _proves(
              signingKey: signingKey,
              proof: proof,
              threadId: threadId,
              sessionId: joined.sessionId,
              userId: delivery.fromUserId,
              deviceId: delivery.fromDeviceId,
            ) =>
          _Maker(deviceId: delivery.fromDeviceId, signingKey: signingKey, proof: proof),
        // its device's list couldn't be read: the proof is kept as it came,
        // and checked before it travels on, never thrown away for a timeout
        (final String proof, (key: null, read: false)) => _Maker(
          deviceId: delivery.fromDeviceId,
          signingKey: null,
          proof: proof,
        ),
        _ => null,
      };
      final inbound = await _InboundKeys.read(run, threadId);
      final held = inbound.keys[joined.sessionId];
      final same = held?.from == delivery.fromUserId;
      final kept = switch (held) {
        null => (inbound: joined.inbound, from: delivery.fromUserId, maker: maker, via: _Via.maker),
        // passed on, and now here from a device that says it made it: its own
        // word takes the place of another's for it. Under someone else's name
        // only with a proof that holds, or over a key that rested on a
        // device's word alone
        (via: .passed || .word, maker: final passedOn, inbound: _, from: _)
            when same || held.via == .word || (maker?.proved ?? false) =>
          (
            inbound: joined.inbound,
            from: delivery.fromUserId,
            maker:
                maker ??
                switch (same) {
                  true => passedOn,
                  false => null,
                },
            via: _Via.maker,
          ),
        // a proof that couldn't be checked yet might be the one that decides
        (via: .passed, maker: _, inbound: _, from: _) when maker != null => null,
        // the first one kept: a second share of the same key reaches no
        // further back. Its maker's proof is added where it has none checked
        (via: .maker, maker: final before, inbound: _, from: _)
            when same && maker != null && !(before?.proved ?? false) =>
          (inbound: held.inbound, from: held.from, maker: maker, via: _Via.maker),
        _ => held,
      };
      if (kept == null) return _Taken.later;
      inbound.keys[joined.sessionId] = kept;
      await inbound.save(run);
      // which device sealed under it: the first to hand the key over as its
      // own, or the one whose word took the place of a key passed on
      if (kept.via == .maker && kept.from == delivery.fromUserId) {
        final sealers = await _sealers(run, threadId);
        if (!sealers.containsKey(joined.sessionId) || held?.via != _Via.maker) {
          await run.write(
            'thread.$threadId.sealers',
            jsonEncode({...sealers, joined.sessionId: delivery.fromDeviceId}),
          );
        }
      }
      return _Taken.kept;
    });
    if (taken == .later) throw const _Held();
    if (taken == .kept) _backupSoon(run);
    if (taken == .kept && !_threadKeys.isClosed) _threadKeys.add(threadId);
  }

  /// [deviceId]'s signing key as [userId]'s devices were last read: for a
  /// check, when the queue was read, or by an earlier call here; read now,
  /// once, when none of those holds them. [read] is whether a list answered
  /// at all: with none, [key] is null and may be known later. A list that
  /// failed is not read again for [_reachAgain], however many keys wait.
  Future<({String? key, bool read})> _signingKeyOf(_Run run, String userId, String deviceId) async {
    String? among(Iterable<CryptoDevice>? devices) {
      return devices?.where((each) => each.id == deviceId).firstOrNull?.signingKey;
    }

    bool lately(DateTime? at) => switch (at) {
      final DateTime at => !_now().isBefore(at) && _now().difference(at) < _reachAgain,
      null => false,
    };

    final seen = run.listed[userId];
    final known = among(run.peers[userId]?.devices.map((each) => each.device)) ?? among(seen?.devices);
    if (known != null) return (key: known, read: true);
    if (lately(seen?.at)) return (key: null, read: true);
    if (lately(run.unlistedAt[userId])) return (key: null, read: false);
    try {
      final devices = await _serial(run, () => _listed(run, userId));
      run.listed[userId] = (at: _now(), devices: devices);
      return (key: among(devices), read: true);
    } on _Stopped {
      rethrow;
    } on Exception {
      run.unlistedAt[userId] = _now();
      return (key: null, read: false);
    }
  }

  /// Whether [proof] is [deviceId]'s word, under [signingKey], that it made
  /// [sessionId] for [threadId].
  bool _proves({
    required String signingKey,
    required String proof,
    required String threadId,
    required String sessionId,
    required String userId,
    required String deviceId,
  }) {
    final message = DeviceKeys.threadKeyMessage(
      threadId: threadId,
      sessionId: sessionId,
      userId: userId,
      deviceId: deviceId,
    );
    try {
      return Sealbox.verifySignature(signingKey: signingKey, message: message, signature: proof);
    } on SealboxException {
      // a signature or a key that isn't one proves nothing
      return false;
    }
  }

  /// Takes a thread key one of the account's own devices passed on (#756):
  /// only from a device this one trusts, and only with the proof of the
  /// device that made it. Where that device is still listed, its keys have
  /// to be the ones the proof was made under; where it is gone, the trusted
  /// device's word for them is all there is, as its vouch for a device is.
  ///
  /// What it opens is still checked against who sent each message: a key
  /// passed on says whose it is, and a message of anyone else's under it is
  /// refused.
  Future<void> _takeForwardedKey(KeyDelivery delivery) async {
    final run = _run;
    if (run == null) throw StateError('device keys are off');
    // the other person never passes on keys: what says so isn't one
    if (delivery.fromUserId != run.userId) {
      _report(const KeyFailure('forwarded_by_other'));
      return;
    }
    final forwarded = switch (_decodeMap(delivery.payload)) {
      {
        't': final String threadId,
        'x': final String exported,
        'u': final String userId,
        'd': final String deviceId,
        's': final String signingKey,
        'p': final String proof,
      } =>
        (
          threadId: threadId,
          exported: exported,
          userId: userId,
          deviceId: deviceId,
          signingKey: signingKey,
          proof: proof,
        ),
      _ => null,
    };
    if (forwarded == null) {
      _report(const KeyFailure('unreadable_thread_key'));
      return;
    }
    await _fromTrusted(run, delivery);
    // the device said to have made it has to be one this device would take
    // the key from itself, under the keys named. Only one of the account's
    // own may be gone from every list: for the other person's, the passing
    // device's word is not enough to say what they wrote
    final listed = await _listedMaker(run, forwarded.userId, forwarded.deviceId);
    final own = forwarded.userId == run.userId;
    final ({String inbound, String sessionId, int firstKnownIndex}) joined;
    try {
      joined = _guard(() => run.sealbox.importThread(forwarded.exported));
    } on KeyFailure catch (failure) {
      _report(failure);
      return;
    }
    switch (listed) {
      case null when !own:
        // nothing went wrong: they replaced that device, or can't be read
        // any more. Remembered, so it isn't asked for again, and the thread
        // says nobody hands it over
        await _serial(run, () async {
          final unpassable = await _unpassable(run, forwarded.threadId);
          if (!unpassable.add(joined.sessionId)) return;
          await run.write('thread.${forwarded.threadId}.unpassable', jsonEncode({'sessions': unpassable.toList()}));
        });
        if (!_threadKeys.isClosed) _threadKeys.add(forwarded.threadId);
        return;
      case (:final signingKey, :final taken) when !taken || signingKey != forwarded.signingKey:
        _report(const KeyFailure('forwarded_key_mismatch'));
        return;
      case _:
        break;
    }
    final proved = _proves(
      signingKey: forwarded.signingKey,
      proof: forwarded.proof,
      threadId: forwarded.threadId,
      sessionId: joined.sessionId,
      userId: forwarded.userId,
      deviceId: forwarded.deviceId,
    );
    if (!proved) {
      _report(const KeyFailure('forwarded_key_unproved'));
      return;
    }
    // a maker no list holds is known by the passing device's word alone
    final via = switch (listed) {
      null => _Via.word,
      _ => _Via.passed,
    };
    final taken = await _serial(run, () async {
      final inbound = await _InboundKeys.read(run, forwarded.threadId);
      // one held already stays: it came from the device that made it, or
      // from an earlier passing on. Only a key that rests on a device's word
      // gives way, to one whose maker a list names
      final gives = switch (inbound.keys[joined.sessionId]) {
        null => true,
        final held => held.via == .word && via == .passed,
      };
      if (!gives) return false;
      inbound.keys[joined.sessionId] = (
        inbound: joined.inbound,
        from: forwarded.userId,
        maker: _Maker(deviceId: forwarded.deviceId, signingKey: forwarded.signingKey, proof: forwarded.proof),
        via: via,
      );
      await inbound.save(run);
      return true;
    });
    if (taken) _backupSoon(run);
    if (taken && !_threadKeys.isClosed) _threadKeys.add(forwarded.threadId);
  }

  /// [deviceId] of [userId]'s as listed: its signing key, and whether this
  /// device would have [taken] a key from it, which for the other person's
  /// checked against a fingerprint is only a device that check trusts. The
  /// account's own count while in use, waiting or removed lately. Null for a
  /// device no list holds. Throws [_Held] when the list can't be read, and
  /// for the other person's while this device has checked nothing of theirs
  /// yet: taken once it can, or has.
  Future<({String signingKey, bool taken})?> _listedMaker(_Run run, String userId, String deviceId) async {
    final own = userId == run.userId;
    // as last checked, where it is known there
    if (run.peers[userId] case final Peer peer when !own) {
      if (peer.devices.where((each) => each.id == deviceId).firstOrNull case final PeerDevice known) {
        return (signingKey: known.device.signingKey, taken: peer.check != .mismatch && _receives(run, peer, known));
      }
    }
    if (run.ownListing case final CryptoDevices listing when own) {
      final held = [listing.devices, listing.waiting, listing.removed].expand((each) => each);
      if (held.where((each) => each.id == deviceId).firstOrNull case final CryptoDevice known) {
        return (signingKey: known.signingKey, taken: true);
      }
    }
    // whether the other person's devices answer to their fingerprint isn't
    // known until a thread of theirs is read: nothing said to be theirs is
    // taken before that
    final check = run.peers[userId]?.check;
    if (!own && check == null) throw const _Held();
    // a list read a moment ago didn't name it: the same answer, for every
    // key of that device's that waits, as a backup may hold many
    final unlisted = switch (run.makerless[(userId, deviceId)]) {
      final DateTime at => !_now().isBefore(at) && _now().difference(at) < _reachAgain,
      null => false,
    };
    if (unlisted) return null;
    final List<CryptoDevice> devices;
    try {
      devices = await _serial(run, () async {
        final listed = await _listed(run, userId);
        return switch ((own, run.ownListing)) {
          (true, final CryptoDevices listing) => [...listed, ...listing.waiting, ...listing.removed],
          _ => listed,
        };
      });
    } on _Stopped {
      rethrow;
    } on ServerRefusal catch (refusal) {
      return switch (refusal.code) {
        // someone this account can no longer read the devices of: none listed
        'forbidden' || 'not_found' || 'bad_request' => null,
        _ => throw const _Held(),
      };
    } on Exception {
      throw const _Held();
    }
    return switch (devices.where((each) => each.id == deviceId).firstOrNull) {
      // read without a check: with a fingerprint known for them, matched or
      // not, a device that check never saw is not one it trusts
      final CryptoDevice listed => (
        signingKey: listed.signingKey,
        taken:
            own ||
            switch (check) {
              .nothingToCheck || .noDevices => true,
              .matched || .mismatch || null => false,
            },
      ),
      null => _unlisted(run, userId, deviceId),
    };
  }

  Null _unlisted(_Run run, String userId, String deviceId) {
    run.makerless[(userId, deviceId)] = _now();
    return null;
  }
}

Map? _decodeMap(String json) {
  try {
    return switch (jsonDecode(json)) {
      final Map map => map,
      _ => null,
    };
  } on FormatException {
    return null;
  }
}

/// What travels as a thread item's content: the key's session, which the
/// ciphertext doesn't name, and the ciphertext. `m1.<session>.<ciphertext>`.
class _ThreadEnvelope {
  final String sessionId;
  final String ciphertext;

  const new({required this.sessionId, required this.ciphertext});

  static const _version = 'm1';

  String encode() => [_version, sessionId, ciphertext].join('.');

  static _ThreadEnvelope? decode(String content) {
    return switch (content.split('.')) {
      [_version, final String sessionId, final String ciphertext] when sessionId.isNotEmpty && ciphertext.isNotEmpty =>
        _ThreadEnvelope(sessionId: sessionId, ciphertext: ciphertext),
      _ => null,
    };
  }
}

/// This device's current key for sealing to a thread.
class _Outbound {
  final String outbound;
  final String sessionId;
  final DateTime createdAt;

  /// Messages sealed under it.
  final int count;

  const new({required this.outbound, required this.sessionId, required this.createdAt, required this.count});

  bool due(DateTime now, int most, Duration life) => count >= most || now.difference(createdAt) >= life;

  _Outbound copyWith({String? outbound, int? count}) {
    return _Outbound(
      outbound: outbound ?? this.outbound,
      sessionId: sessionId,
      createdAt: createdAt,
      count: count ?? this.count,
    );
  }

  Map<String, Object> toMap() => {
    'outbound': outbound,
    'sessionId': sessionId,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'count': count,
  };

  static _Outbound? of(Object? json) {
    return switch (json) {
      {
        'outbound': final String outbound,
        'sessionId': final String sessionId,
        'createdAt': final String createdAt,
        'count': final int count,
      } =>
        switch (DateTime.tryParse(createdAt)) {
          final DateTime at => _Outbound(outbound: outbound, sessionId: sessionId, createdAt: at, count: count),
          null => null,
        },
      _ => null,
    };
  }
}

/// A key this device made for a thread, and the devices it reached, each with
/// whose it is.
class _OwnKey {
  final String sessionId;
  final String sessionKey;
  final Map<String, String> shared;

  /// This device's signature that it made the key (#756); null on one made
  /// before there were any, until it next travels.
  String? proof;

  /// When it was made: what the other person's device nobody approved is
  /// held to, which gets no key from before it was added (#763). Null on one
  /// from before this was kept, which such a device never gets.
  final DateTime? madeAt;

  new({required this.sessionId, required this.sessionKey, required this.shared, this.proof, this.madeAt});

  Map<String, Object> toMap() => {
    'sessionId': sessionId,
    'sessionKey': sessionKey,
    'shared': shared,
    'proof': ?proof,
    'madeAt': ?madeAt?.toUtc().toIso8601String(),
  };

  static _OwnKey? of(Object? json) {
    return switch (json) {
      {'sessionId': final String sessionId, 'sessionKey': final String sessionKey, 'shared': final Map shared} &&
          final map =>
        _OwnKey(
          sessionId: sessionId,
          sessionKey: sessionKey,
          shared: {for (final MapEntry(:key, :value) in shared.entries) '$key': '$value'},
          proof: switch (map['proof']) {
            final String proof => proof,
            _ => null,
          },
          madeAt: switch (map['madeAt']) {
            final String at => DateTime.tryParse(at),
            _ => null,
          },
        ),
      _ => null,
    };
  }
}

/// What this device keeps of its own keys for one thread.
class _ThreadRecord {
  final String threadId;
  _Outbound? current;
  final List<_OwnKey> own;

  new(this.threadId, {this.current, List<_OwnKey>? own}) : own = own ?? [];

  /// The devices [out] reached, each with whose it is; null for none.
  Map<String, String>? held(_Outbound? out) {
    return own.where((each) => each.sessionId == out?.sessionId).firstOrNull?.shared;
  }

  static Future<_ThreadRecord> read(_Run run, String threadId) async {
    return switch (_Run._decode(await run.read('thread.$threadId'))) {
      {'own': final List own} && final map => _ThreadRecord(
        threadId,
        current: _Outbound.of(map['current']),
        own: [...own.map(_OwnKey.of).nonNulls],
      ),
      _ => _ThreadRecord(threadId),
    };
  }

  Future<void> save(_Run run) {
    return run.write(
      'thread.$threadId',
      jsonEncode({
        'current': ?current?.toMap(),
        'own': [for (final each in own) each.toMap()],
      }),
    );
  }
}

/// The device that made a thread key, as whoever holds the key can show it:
/// [proof] is its signature, under [signingKey], that it made the key (#756).
class _Maker {
  final String deviceId;

  /// The key [proof] was checked under. Null while it couldn't be, its
  /// device's list unread: kept so, and checked before the key travels on.
  final String? signingKey;
  final String proof;

  const new({required this.deviceId, required this.signingKey, required this.proof});

  /// Whether [proof] was checked.
  bool get proved => signingKey != null;

  Map<String, String> toMap() => {'deviceId': deviceId, 'signingKey': ?signingKey, 'proof': proof};

  static _Maker? of(Object? json) {
    return switch (json) {
      {'deviceId': final String deviceId, 'proof': final String proof} && final Map map => _Maker(
        deviceId: deviceId,
        signingKey: switch (map['signingKey']) {
          final String signingKey => signingKey,
          _ => null,
        },
        proof: proof,
      ),
      _ => null,
    };
  }
}

/// How a thread key came to this device.
enum _Via {
  /// From the device that says it made it.
  maker,

  /// Passed on by one of the account's own, its maker a device a list names.
  passed,

  /// Passed on, its maker a device of the account's that no list holds: known
  /// by the passing device's word alone, and the first to give way.
  word,
}

/// What became of a thread key handed to this device.
enum _Taken { kept, dropped, later }

/// One key this device reads a thread with: [from] is whose it is, [maker]
/// the device of theirs that made it, where it said so, and [via] how it got
/// here. Without a maker whose proof was checked the key opens what it opens
/// and is never passed on.
typedef _InboundKey = ({String inbound, String from, _Maker? maker, _Via via});

/// The keys this device reads a thread with, by session, each with whose it is.
class _InboundKeys {
  final String threadId;
  final Map<String, _InboundKey> keys;

  const new(this.threadId, this.keys);

  static Future<_InboundKeys> read(_Run run, String threadId) async {
    return switch (_Run._decode(await run.read('thread.$threadId.in'))) {
      final Map map => _InboundKeys(threadId, {
        for (final MapEntry(:key, :value) in map.entries)
          if (value case {'inbound': final String inbound, 'from': final String from} && final Map entry)
            '$key': (
              inbound: inbound,
              from: from,
              maker: _Maker.of(entry['maker']),
              via: _Via.values.where((each) => each.name == entry['via']).firstOrNull ?? .maker,
            ),
      }),
      null => _InboundKeys(threadId, {}),
    };
  }

  Future<void> save(_Run run) async {
    await run.write(
      'thread.$threadId.in',
      jsonEncode({
        for (final MapEntry(:key, :value) in keys.entries)
          key: {
            'inbound': value.inbound,
            'from': value.from,
            'maker': ?value.maker?.toMap(),
            if (value.via != .maker) 'via': value.via.name,
          },
      }),
    );
    await run.addReader(threadId);
  }
}

/// When each key of a thread this device lacks was last asked for, by
/// session: of the devices that made them, or of the account's [own], each
/// remembered apart. Kept in the vault, so a relaunch doesn't ask again at
/// once.
class _Asked {
  final String threadId;
  final bool own;
  final Map<String, DateTime> at;

  const new(this.threadId, this.at, {required this.own});

  static String _name(String threadId, {required bool own}) => switch (own) {
    true => 'thread.$threadId.asked.own',
    false => 'thread.$threadId.asked',
  };

  static Future<_Asked> read(_Run run, String threadId, {required bool own}) async {
    return switch (_Run._decode(await run.read(_name(threadId, own: own)))) {
      final Map map => _Asked(threadId, own: own, {
        for (final MapEntry(:key, :value) in map.entries)
          if (value case final String value)
            if (DateTime.tryParse(value) case final DateTime at) '$key': at,
      }),
      null => _Asked(threadId, own: own, {}),
    };
  }

  Future<void> save(_Run run) {
    return run.write(
      _name(threadId, own: own),
      jsonEncode({for (final MapEntry(:key, :value) in at.entries) key: value.toUtc().toIso8601String()}),
    );
  }
}
