import 'device_keys.dart';

/// What opens a conversation's locked messages ([Locked]), or that nothing
/// does.
enum LockedReason {
  /// This device keeps no keys (the web, a desktop): they open on a phone.
  elsewhere,

  /// The account holds as many devices as it can, so this one's keys aren't
  /// on the server: removing one it no longer uses lets it in (#750).
  full,

  /// This device was removed and forgot its keys: it reads again only as a
  /// new device, let in by another (#750).
  removed,

  /// Another of the account's devices has to approve this one.
  approve,

  /// The other person's device hands over its keys when it is next there.
  others,

  /// One of the account's own devices does: for what the account wrote, and
  /// for what the other person did once nobody of theirs answers (#756).
  ownLater,

  /// The conversation is over and no device of the account's holds the keys,
  /// or none can pass them on, the device that made them gone from every
  /// list: nobody answers for them any more.
  ended,

  /// Written by the account, with no other device of its own left to hold
  /// the keys: nothing is said, and the messages aren't shown (#756).
  gone,
}

/// What opens the locked messages of a conversation, the one that helps most
/// where several would. Null while that isn't known yet.
///
/// A key comes from the device that made it, or from any of the account's
/// own devices that holds it (#756): those hand what they hold to a device
/// they let in, and the other person's to whichever devices they take for
/// this person's, while the conversation lasts.
///
/// - [supported]: this device can keep keys at all;
/// - [full]: its keys wait for room on the account;
/// - [removed]: it was removed, and forgot its keys;
/// - [mine], [theirs]: whose messages are locked;
/// - [awaited]: a device of the account's could still pass on a key for
///   some of the other person's ([Locked.awaited]);
/// - [checked]: the other person has a fingerprint to check this one's devices
///   against, as a student has of their coach's, and so leaves out one that
///   wasn't let in. A coach has none of a student's, and shares with each;
/// - [closed]: nothing more is answered in the conversation;
/// - [own]: the account's devices as last read, null before;
/// - [deviceId]: this device's, null while its keys don't run.
LockedReason? lockedReason({
  required bool supported,
  required bool full,
  required bool removed,
  required bool mine,
  required bool theirs,
  required bool awaited,
  required bool checked,
  required bool closed,
  required Peer? own,
  required String? deviceId,
}) {
  if (!mine && !theirs) return null;
  if (!supported) return .elsewhere;
  if (removed) return .removed;
  // nothing reaches it until it is in; once it is, the account's other
  // devices hand over what they hold, over or not
  if (full) return .full;
  // with no keys running, everything is locked: no reason of its own yet
  if (deviceId == null) return null;
  final theirsOpen = theirs && !closed;
  if (own == null) {
    // what doesn't turn on the account's devices is known without them
    if (mine || (theirs && (checked || closed))) return null;
    return .others;
  }

  final others = own.devices.where((each) => each.id != deviceId);
  final self = own.devices.where((each) => each.id == deviceId).firstOrNull;
  final letIn = (self?.vouched ?? false) || others.any((each) => each.trusted);
  final approves = others.isNotEmpty && !letIn;

  // approving hands over what the account's devices hold: its own, and the
  // other person's where theirs won't, checked or over
  if (approves && (mine || (theirs && (checked || closed)))) return .approve;
  if (theirsOpen) return .others;
  if (others.isNotEmpty && letIn && (mine || awaited)) return .ownLater;
  // over, and no device of the account's to ask, or none that can pass on
  // what a device no list holds any more made
  if (theirs) return .ended;
  return .gone;
}
