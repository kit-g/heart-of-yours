part of '../device_keys.dart';

/// How far a device of someone else's can be trusted to be theirs.
enum DeviceTrust {
  /// Its keys match the fingerprint the person's invitation link carried, it
  /// is this device, or it is one this device compared a code with: one of
  /// the account's, or someone else's checked in person (#763).
  pinned,

  /// A device that is [pinned], or vouched for in turn, signed its keys.
  vouched,

  /// Nothing on this device can tell whether it is theirs.
  unverified,
}

/// What a person's devices say, checked against what this device knows.
enum PeerCheck {
  /// One device matches the fingerprint this device was given.
  matched,

  /// There was no fingerprint to check against: their link was opened some
  /// other way, or this is someone who never sent one. Comparing a code is
  /// the only check left.
  nothingToCheck,

  /// A fingerprint was given and none of their devices matches it: the keys
  /// the server handed out may not be theirs. Nothing is sent to them.
  mismatch,

  /// They hold no keys yet, as someone who accepted on the web and never
  /// opened Heart on a device.
  noDevices,
}

/// One device of a person's, and how far it is trusted.
class PeerDevice {
  final CryptoDevice device;
  final DeviceTrust trust;

  /// When this device first saw it, for a device that came after the first
  /// look at the person's devices, or that was there at it and has nothing
  /// to be taken for theirs by. Null for one that was there from the start
  /// and is taken for theirs.
  final DateTime? addedAt;

  /// Whether this device compared a code with it, and it still holds the
  /// keys compared: for someone else's device, checked in person (#763).
  final bool checked;

  /// Whether this device has reason to take it for its owner's (#763): its
  /// keys match the invitation's fingerprint, a code was compared with it,
  /// one of its owner's devices that is itself approved signed for it, or,
  /// with no fingerprint to go by, it was there at the first look. One that
  /// is not gets everything the others get, and is marked where it shows.
  final bool approved;

  const new({
    required this.device,
    required this.trust,
    this.addedAt,
    this.checked = false,
    this.approved = true,
  });

  String get id => device.id;

  bool get vouched => device.vouchedBy != null;

  /// Whether this device trusts it at all, pinned or vouched for.
  bool get trusted => trust != .unverified;
}

/// A device of someone's that was said to be added and not approved, and
/// that their list has stopped naming since (#763): what it read while it
/// was there stays read, so the conversation goes on saying it was.
class LeftDevice {
  final String id;

  /// When this device first saw it.
  final DateTime addedAt;

  /// When this device first read a list without it.
  final DateTime leftAt;

  const new({required this.id, required this.addedAt, required this.leftAt});
}

/// A person's devices as last read.
class Peer {
  final String userId;
  final List<PeerDevice> devices;
  final PeerCheck check;

  /// Every device of theirs this one ever took for theirs, [devices] and the
  /// ones gone since: what they wrote is not marked for having gone.
  final Set<String> settled;

  /// The devices that were announced as not approved and are gone since,
  /// newest first.
  final List<LeftDevice> left;

  const new({
    required this.userId,
    required this.devices,
    required this.check,
    this.settled = const {},
    this.left = const [],
  });

  /// Whether what [deviceId] wrote is marked (#763): a device of theirs that
  /// its owner didn't approve and nobody checked in person. A device no list
  /// named yet is marked until one does.
  bool marks(String deviceId) => !settled.contains(deviceId);

  /// Devices added after the first look, and the ones there at it that
  /// nothing says are theirs, newest first: what a thread says when the other
  /// person added one, and whether it was vouched for.
  Iterable<PeerDevice> get added {
    return devices.where((each) => each.addedAt != null).toList()..sort((a, b) => b.addedAt!.compareTo(a.addedAt!));
  }
}

/// Checking someone's devices: against a fingerprint, against each other's
/// vouches, and against what this device saw of them before.
extension _Checking on DeviceKeys {
  /// Reads [userId]'s devices as [run]'s account: the account's own id reads
  /// its own other devices.
  ///
  /// The account's own list says this device was removed by naming it among
  /// the removed, or, once it published, by leaving it out: it forgets its
  /// keys and throws [_Removed]. Not a list read before its publish went
  /// through, which couldn't have held it, and not one that lists it as
  /// waiting, which only took its place: it waits again, keys kept.
  Future<List<CryptoDevice>> _listed(_Run run, String userId) async {
    final own = userId == run.userId;
    final (device, since) = (run.device, run.publishes);
    final listed = await run.service
        .getCryptoDevices(
          userId: switch (own) {
            true => null,
            false => userId,
          },
        )
        .timeout(DeviceKeys._answerTime);
    if (!own) return listed.devices;
    final named = switch (run.device?.id) {
      final String id => listed.removed.any((each) => each.id == id),
      null => false,
    };
    // read before its latest publish, a list can't tell where it stands
    final current = switch (device) {
      _Device(published: true, :final id) when since == run.publishes && run.device?.id == id => id,
      _ => null,
    };
    final waits = current != null && listed.waiting.any((each) => each.id == current);
    final left = current != null && !waits && !listed.devices.any((each) => each.id == current);
    if (named || left) {
      await _forgetRemoved(run);
      throw _Removed();
    }
    // not seen for long, its place went to another and it waits for one
    // again: it keeps its keys, and asks for a place at the next publish
    if (waits) {
      await run.saveDevice(device!.copyWith(published: false));
      run.status = .waiting;
      _changed(run);
    }
    run.ownListing = listed;
    return listed.devices;
  }

  /// What was ever taken for [userId]'s, [kept], with [approved] of
  /// [devices] added: a device gone since stays, and one listed under other
  /// keys than it was taken with, and not approved as it is now, goes.
  /// Written the first time whatever it holds, [first], so a later look
  /// knows it isn't the first.
  Future<Set<String>> _settle(
    _Run run,
    String userId,
    List<CryptoDevice> devices,
    Set<String> approved, {
    required Map<String, String> before,
    required Map<String, String> kept,
    required bool first,
  }) async {
    final listed = {for (final each in devices) each.id: _keysOf(each)};
    final settled = {
      for (final MapEntry(:key, :value) in kept.entries)
        if (listed[key] == null || listed[key] == value) key: value,
      for (final id in approved) id: listed[id]!,
    };
    final same = settled.length == before.length && settled.entries.every((each) => before[each.key] == each.value);
    if (first || !same) await run.saveSettled(userId, settled);
    return settled.keys.toSet();
  }

  /// The devices of [userId]'s said to be added and not approved, kept so
  /// the line stays once one is removed (#763): one approved or checked since
  /// is forgotten, as its line then says so while it is listed, and one their
  /// list stopped naming is kept with when that was seen.
  Future<List<LeftDevice>> _announce(
    _Run run,
    String userId,
    Map<String, DateTime?> unapproved,
    Set<String> listed,
  ) async {
    final before = await run.announced(userId);
    final now = _now();
    final announced = {
      for (final MapEntry(:key, :value) in before.entries)
        if (unapproved.containsKey(key))
          key: (at: value.at, left: null)
        else if (!listed.contains(key))
          key: (at: value.at, left: value.left ?? now),
      for (final MapEntry(:key, :value) in unapproved.entries)
        if (value case final DateTime at when !before.containsKey(key)) key: (at: at, left: null),
    };
    final same = announced.length == before.length && announced.entries.every((each) => before[each.key] == each.value);
    if (!same) await run.saveAnnounced(userId, announced);
    final left = [
      for (final MapEntry(:key, :value) in announced.entries)
        if (value.left case final DateTime leftAt) LeftDevice(id: key, addedAt: value.at, leftAt: leftAt),
    ];
    return left..sort((a, b) => b.addedAt.compareTo(a.addedAt));
  }

  Future<Peer> _check(_Run run, String userId, List<CryptoDevice> devices, {String? fingerprint}) async {
    final own = userId == run.userId;
    // someone else's are checked against the fingerprint their link carried
    // from the first check that had it since the launch, whether or not this
    // one was given it
    if (!own) {
      fingerprint ??= run.fingerprints[userId];
      if (fingerprint != null) run.fingerprints[userId] = fingerprint;
    }
    final seen = await run.seen(userId);
    final now = _now();
    final before = switch (own) {
      true => const <String, String>{},
      false => await run.settled(userId),
    };
    // the first look at someone else's is the one before anything was kept
    // of what is theirs: a list once read empty is a look like any other,
    // and the device that comes after it was added (#763)
    final firstLook = switch (own) {
      true => seen.isEmpty,
      false => !await run.everSettled(userId),
    };

    final compared = switch (own) {
      true => await run.compared(),
      // someone else's, compared in person (#763)
      false => await run.comparedWith(userId),
    };
    final checked = {
      for (final each in devices)
        if (compared[each.id] == _keysOf(each)) each.id,
    };
    final anchors = switch (own) {
      // the account's own: checked against this device, and the ones it
      // compared a code with, as long as their keys are the ones compared
      true => {?run.device?.id, ...checked},
      // someone else's: the fingerprint their link carried, and the ones a
      // code was compared with in person
      false => {
        if (fingerprint case final String expected)
          for (final each in devices)
            if (_fingerprintOf(each) == expected) each.id,
        ...checked,
      },
    };
    final trusted = _vouchedFrom(anchors, devices);
    // what is taken for theirs without a mark (#763) goes by the fingerprint
    // their link ever carried here, kept across launches: a check made
    // before this launch was given it must not take a device for theirs
    // that the link never anchored
    final linkedBefore = switch (own) {
      true => null,
      false => await run.linked(userId),
    };
    final linked = fingerprint ?? linkedBefore;
    // the first check that has a fingerprint, or another one than before,
    // starts over from what that fingerprint approves: what a look without
    // one took for theirs was never anchored
    final relinked = !own && fingerprint != null && fingerprint != linkedBefore;
    if (fingerprint != null && relinked) await run.saveLinked(userId, fingerprint);
    final kept = switch (relinked) {
      true => const <String, String>{},
      false => before,
    };
    // taken for theirs before, and still under the keys it was taken with:
    // it stays so whoever signed for it has gone since, and goes on signing
    // for the ones after it. Under other keys it is a device nobody knows
    final held = {
      for (final each in devices)
        if (kept[each.id] == _keysOf(each)) each.id,
    };
    final approved = switch ((own, linked)) {
      (true, _) => trusted,
      (false, final String expected) => _vouchedFrom({
        for (final each in devices)
          if (_fingerprintOf(each) == expected) each.id,
        ...checked,
        ...held,
      }, devices),
      // with no fingerprint ever, there is nothing to anchor on but the
      // devices there at the first look, and what those, or a checked one,
      // signed for since
      (false, null) => _vouchedFrom({
        ...checked,
        ...held,
        if (firstLook)
          for (final each in devices) each.id,
      }, devices),
    };
    final remembered = {
      for (final each in devices)
        each.id: switch (seen[each.id]) {
          final DateTime at => at,
          null => switch ((seen.containsKey(each.id) || firstLook) && (own || approved.contains(each.id))) {
            // there from the first look, and taken for theirs: nothing was
            // added
            true => null,
            // added since, or there all along with nothing to say it is
            // theirs: said from now, and written to from now
            false => now,
          },
        },
    };
    await run.saveSeen(userId, remembered);
    // one of the account's own gone since the last look
    if (own && seen.keys.any((id) => !remembered.containsKey(id))) await run.ownDeviceWent(_now());

    final settled = switch (own) {
      true => const <String>{},
      false => await _settle(run, userId, devices, approved, before: before, kept: kept, first: firstLook),
    };
    final left = switch (own) {
      true => const <LeftDevice>[],
      false => await _announce(
        run,
        userId,
        {
          for (final each in devices)
            if (!approved.contains(each.id)) each.id: remembered[each.id],
        },
        {for (final each in devices) each.id},
      ),
    };
    final check = switch ((devices.isEmpty, fingerprint, anchors.isEmpty)) {
      (true, _, _) => PeerCheck.noDevices,
      (false, null, _) when !own => PeerCheck.nothingToCheck,
      (false, _, true) when !own => PeerCheck.mismatch,
      _ => PeerCheck.matched,
    };
    return Peer(
      userId: userId,
      check: check,
      settled: settled,
      left: left,
      devices: [
        for (final each in devices)
          PeerDevice(
            device: each,
            addedAt: remembered[each.id],
            checked: checked.contains(each.id),
            approved: approved.contains(each.id),
            trust: switch ((anchors.contains(each.id), trusted.contains(each.id))) {
              (true, _) => DeviceTrust.pinned,
              (false, true) => DeviceTrust.vouched,
              (false, false) => DeviceTrust.unverified,
            },
          ),
      ],
    );
  }
}

/// Every device reached from [anchors] by vouches that check out.
Set<String> _vouchedFrom(Set<String> anchors, List<CryptoDevice> devices) {
  final byId = {for (final each in devices) each.id: each};
  final trusted = {...anchors};
  var grew = true;
  while (grew) {
    final next = devices.where((each) {
      if (trusted.contains(each.id)) return false;
      final (voucher, signature) = (byId[each.vouchedBy], each.signature);
      if (voucher == null || signature == null || !trusted.contains(voucher.id)) return false;
      return _signed(voucher, each, signature);
    }).toList();
    grew = next.isNotEmpty;
    trusted.addAll(next.map((each) => each.id));
  }
  return trusted;
}

bool _signed(CryptoDevice voucher, CryptoDevice device, String signature) {
  try {
    return Sealbox.verifySignature(
      signingKey: voucher.signingKey,
      message: DeviceKeys.vouchMessage(device),
      signature: signature,
    );
  } on SealboxException {
    // a signature or a key that isn't one vouches for nothing
    return false;
  }
}

/// A device's two public keys, as a comparison proves them and this device
/// remembers them.
String _keysOf(CryptoDevice device) => _keyPair(device.identityKey, device.signingKey);

/// The one spelling of a device's two public keys: what a comparison's proof
/// covers, and what [_Run.compared] keeps. Any other would never match.
String _keyPair(String identityKey, String signingKey) => '$identityKey|$signingKey';

String? _fingerprintOf(CryptoDevice device) {
  try {
    return Sealbox.fingerprint(
      identityKey: device.identityKey,
      signingKey: device.signingKey,
      context: DeviceKeys.fingerprintContext,
    );
  } on SealboxException {
    // keys that aren't keys match nothing
    return null;
  }
}
