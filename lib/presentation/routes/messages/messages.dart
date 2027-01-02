/// Coaching messages (#556): one conversation per connection, sealed on the
/// device before it goes anywhere. A student reads theirs over the app; a
/// coach reads theirs in Coaching, beside the inbox on a wide window.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:clock/clock.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:heart/core/env/config.dart';
import 'package:heart/core/utils/message_runs.dart';
import 'package:heart/core/utils/records.dart';
import 'package:heart/core/utils/visual.dart';
import 'package:heart/presentation/navigation/pushes.dart' show askForPushes, pushesOn;
import 'package:heart/presentation/navigation/remote_leg.dart';
import 'package:heart/presentation/navigation/router/router.dart' show HeartRouter;
import 'package:heart/presentation/widgets/beta.dart';
import 'package:heart/presentation/widgets/buttons.dart';
import 'package:heart/presentation/widgets/cheer.dart';
import 'package:heart/presentation/widgets/compare_codes.dart';
import 'package:heart/presentation/widgets/confirm.dart';
import 'package:heart/presentation/widgets/in_view.dart';
import 'package:heart/presentation/widgets/info_plaque.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart/presentation/widgets/message_text.dart';
import 'package:heart/presentation/widgets/recovery_key.dart';
import 'package:heart/presentation/widgets/redacted.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

part 'actions.dart';
part 'devices.dart';

/// The conversation of [connectionId] as a page of its own.
class ThreadPage extends StatelessWidget {
  final String connectionId;

  /// Who it is with, when the caller knows better than the server.
  final String? name;

  /// Opens a workout a message is about, where there's somewhere to open it.
  final WorkoutOpeners? onOpenWorkout;

  const new({super.key, required this.connectionId, this.name, this.onOpenWorkout});

  @override
  Widget build(BuildContext context) {
    final thread = Messages.watch(context).threadOf(connectionId);
    final route = ModalRoute.of(context);
    return Scaffold(
      appBar: AppBar(
        title: BetaTitle(threadName(context, thread, connectionId: connectionId, fallback: name, listen: true)),
        // deleted, there is no conversation to stay on: back to where it was
        // opened from, if this is still the page in front
        actions: [ThreadMenu(connectionId: connectionId, onDeleted: () => popIfCurrent(route))],
      ),
      body: SafeArea(
        top: false,
        child: Align(
          alignment: .topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: threadWidth),
            child: ThreadView(key: ValueKey(connectionId), connectionId: connectionId, onOpenWorkout: onOpenWorkout),
          ),
        ),
      ),
    );
  }
}

/// How many messages wait unread, as the inbox shows them, the count said as
/// unread to a screen reader: over [child], or standing alone without one.
/// Nothing at none.
class UnreadBadge extends StatelessWidget {
  final int count;
  final Widget? child;

  const new({super.key, required this.count, this.child});

  @override
  Widget build(BuildContext context) {
    if (count == 0) return child ?? const SizedBox.shrink();
    final colorScheme = Theme.of(context).colorScheme;
    return Badge(
      label: Text('$count', semanticsLabel: L.of(context).messagesUnread(count)),
      backgroundColor: colorScheme.primary,
      textColor: colorScheme.onPrimary,
      child: child,
    );
  }
}

/// How wide a conversation grows: past this, bubbles drift too far apart to
/// read as a back and forth.
const threadWidth = 720.0;

/// Who a conversation is with: as their connection names them, which a name
/// given or taken back since the threads were read changes at once (#753),
/// else the name the thread holds, else the one [fallback] gives, else, for a
/// coach, as [coachLabel] has them, else the word for a client. Before the
/// thread is read, [connectionId] says which conversation it is.
///
/// [listen] where it is built, so a rename shows there at once; never from a
/// callback.
String threadName(
  BuildContext context,
  Thread? thread, {
  String? connectionId,
  String? fallback,
  bool listen = false,
}) {
  final id = thread?.connectionId ?? connectionId;
  final coach = Coaching.of(context).coaches.where((each) => id != null && each.connectionId == id).firstOrNull;
  return switch ((_knownName(context, thread, connectionId: connectionId, fallback: fallback, listen: listen), coach)) {
    (final String name, _) => name,
    // with no name anywhere, since when: two such are told apart
    (null, final Connection coach) => coachLabel(context, coach),
    (null, null) => L.of(context).coachingClientUnnamed,
  };
}

/// Whether [connectionId] is with one of this account's coaches.
bool _isCoach(BuildContext context, String? connectionId) {
  return Coaching.of(context).coaches.any((each) => each.connectionId == connectionId);
}

/// A name for who a conversation is with, as [threadName] has it, or null
/// where only the role they play is known.
String? _knownName(
  BuildContext context,
  Thread? thread, {
  String? connectionId,
  String? fallback,
  bool listen = false,
}) {
  final id = thread?.connectionId ?? connectionId;
  final connection = _connectionOf(context, id, listen: listen);
  // the connection first: it is what a name given or taken back changes, and
  // the thread's copy of the name is as old as its last read
  return switch ((connection?.name?.trim(), thread?.otherName?.trim(), fallback?.trim())) {
    (final String name, _, _) when name.isNotEmpty => name,
    (_, final String name, _) when name.isNotEmpty => name,
    (_, _, final String name) when name.isNotEmpty => name,
    _ => switch (id) {
      final String id when _isCoach(context, id) => Preferences.of(context).coachName(id),
      _ => null,
    },
  };
}

/// The coaches a student can write to: live or paused, with a connection to
/// write in.
List<Connection> coachesToWrite(Coaching coaching) {
  return [
    for (final coach in coaching.coaches)
      if ((coach.connectionId, coach.status) case (String(), ConnectionStatus.active || ConnectionStatus.paused)) coach,
  ];
}

/// A coach as their student names them: as their connection does, which
/// carries a name the student gave once the server keeps one (heart-api#480)
/// and else what the coach goes by in Heart, else as their invitation did on
/// this device.
String coachName(BuildContext context, Connection coach) => knownCoachName(context, coach) ?? L.of(context).yourCoach;

/// [coach]'s name where there is one, by the same rule: the one place a
/// coach's name is decided. Null for one with no name anywhere, so a
/// sentence can say "your coach" in its own words.
String? knownCoachName(BuildContext context, Connection coach) {
  return switch ((coach.name?.trim(), coach.connectionId)) {
    (final String name, _) when name.isNotEmpty => name,
    (_, final String id) => Preferences.of(context).coachName(id),
    _ => null,
  };
}

/// The words on the way to [coach]'s conversation: by name, or "your coach"
/// inside the sentence for one with no name anywhere.
String messageCoach(BuildContext context, Connection coach) {
  final l = L.of(context);
  return switch (knownCoachName(context, coach)) {
    final String name => l.messagesWith(name),
    null => l.messagesYourCoach,
  };
}

/// [coach]'s name where it stands alone, as a card's title or a row among
/// other coaches: for one with no name at all, since when they are this
/// person's coach, so two such can be told apart (#753).
String coachLabel(BuildContext context, Connection coach) {
  final l = L.of(context);
  return switch ((knownCoachName(context, coach), coach.acceptedAt)) {
    (final String name, _) => name,
    (null, final DateTime since) => l.yourCoachSince(DateFormat.yMMMd(l.localeName).format(since.toLocal())),
    (null, null) => l.yourCoach,
  };
}

/// What a student calls the coach whose account is [coachId], where
/// something they hold names that coach itself: a program's `coachName`, a
/// workout's `loggedByName`. As their connection names them, so a name given
/// or taken back shows at once, and not only once what holds the older one
/// is read again (#753). A coach they have left is named the same way, by the
/// connection that ended, so what they sent and what they logged agree.
/// [held] is that older name: what stands where no connection carries one.
/// Null with neither.
///
/// [listen] where it is built; never from a callback.
String? coachNameOf(BuildContext context, String? coachId, {String? held, bool listen = false}) {
  final coaching = listen ? Coaching.watch(context) : Coaching.of(context);
  // a live connection before an ended one with the same coach
  final theirs = [
    ...coaching.coaches,
    ...coaching.all.where((each) => each.role == .student),
  ].where((each) => coachId != null && each.targetId == coachId).firstOrNull;
  return switch ((theirs?.name?.trim(), held?.trim())) {
    (final String name, _) when name.isNotEmpty => name,
    (_, final String name) when name.isNotEmpty => name,
    _ => null,
  };
}

/// Where opening a conversation stands.
enum _Opening { opening, open, failed }

/// The conversation of [connectionId]: its messages, oldest at the top, and
/// the box to write in. Opens the thread on the server the first time.
class ThreadView extends StatefulWidget {
  final String connectionId;

  /// Opens a workout a message is about, where there's somewhere to open it.
  final WorkoutOpeners? onOpenWorkout;

  const new({super.key, required this.connectionId, this.onOpenWorkout});

  @override
  State<ThreadView> createState() => _ThreadViewState();
}

class _ThreadViewState extends State<ThreadView> with ReadsOnceOpen {
  final _opening = ValueNotifier(_Opening.opening);
  final _text = TextEditingController();
  late final Messages _messages;
  late final DeviceKeys? _keys;
  String? _threadId;

  /// The account's devices were read for this conversation, or are being.
  bool _readDevices = false;

  /// So were the other person's (#763).
  bool _readTheirs = false;

  /// When reading theirs last failed: tried again at the next word of a
  /// change, not at every one.
  DateTime? _theirsFailedAt;

  static const _readsAgainAfter = Duration(seconds: 5);

  @override
  void initState() {
    super.initState();
    _messages = Messages.of(context)..addListener(_devicesFor);
    _keys = Provider.of<DeviceKeys?>(context, listen: false)?..addListener(_devicesFor);
    _text.addListener(_keepDraft);
    WidgetsBinding.instance.addPostFrameCallback((_) => _open());
  }

  @override
  void dispose() {
    _messages.removeListener(_devicesFor);
    _keys?.removeListener(_devicesFor);
    if (_threadId case final String id) _messages.close(id);
    _text
      ..removeListener(_keepDraft)
      ..dispose();
    _opening.dispose();
    super.dispose();
  }

  void _keepDraft() {
    if (_threadId case final String id) _messages.keepDraft(id, _text.text);
  }

  /// What opens locked messages turns on the account's devices, which nothing
  /// may have read since the app started: read once, while some are shown and
  /// this device's keys run.
  Future<void> _devicesFor() async {
    final keys = _keys;
    final (userId, threadId) = (_messages.userId, _threadId);
    if (keys == null || userId == null || threadId == null) return;
    unawaited(_theirDevices(keys, threadId));
    if (_readDevices || keys.status != .published || keys.peer(userId) != null) return;
    if (_messages.thread(threadId).locked.isEmpty) return;
    _readDevices = true;
    try {
      await keys.devicesOf(userId);
    } catch (_) {
      // offline, or keys stopped on the way: nothing is said of them
    }
  }

  /// Whether the other person added a device, and how each of theirs stands,
  /// is said in the conversation (#763): read once it is open and this
  /// device's keys run, against the fingerprint their invitation carried.
  Future<void> _theirDevices(DeviceKeys keys, String threadId) async {
    final thread = _messages.lookup(threadId);
    final otherId = thread?.otherId;
    if (_readTheirs || thread == null || otherId == null || keys.status != .published) return;
    if (_theirsFailedAt case final DateTime at when clock.now().difference(at) < _readsAgainAfter) return;
    _readTheirs = true;
    try {
      await keys.devicesOf(otherId, fingerprint: _messages.fingerprintFor?.call(thread));
    } catch (_) {
      // offline, blocked, or keys stopped on the way: read again once
      // something changes, or what an unapproved device wrote would show
      // unmarked for as long as the conversation stays open
      _readTheirs = false;
      _theirsFailedAt = clock.now();
    }
  }

  Future<void> _open() async {
    if (!mounted) return;
    _opening.value = .opening;
    try {
      final thread = await _messages.threadFor(widget.connectionId);
      if (!mounted) return;
      _threadId = thread.id;
      // what was being written here before, kept across a fold
      _text.text = _messages.draft(thread.id);
      _opening.value = .open;
      await _messages.open(thread.id);
      if (mounted) unawaited(_devicesFor());
      // what the messages are about, the server's: on a cold launch, once
      // the token is in (#952)
      if (mounted) readOnceOpen(() => unawaited(_readSubjects(thread.id)));
    } catch (_) {
      if (mounted) _opening.value = .failed;
    }
  }

  /// A coach's device names what a client's message is about from that
  /// client's workouts, which nothing may have read yet, or not as far back:
  /// read when a message here, or the one being written, is about one this
  /// device doesn't hold.
  Future<void> _readSubjects(String threadId) async {
    final roster = Provider.of<Roster?>(context, listen: false);
    final subjects = {
      ..._messages.thread(threadId).messages.map((each) => each.subject).nonNulls,
      ?_messages.about(widget.connectionId),
    };
    if (roster == null || subjects.isEmpty) return;
    // opened from a push, before anything read the roster
    // a row restored from the last copy (#918) is no read of the roster
    if ((roster.client(widget.connectionId) == null || roster.restored) && roster.status == .idle) await roster.load();
    final client = roster.client(widget.connectionId);
    if (client == null) return;
    final id = client.studentId;
    bool missing(MessageSubject subject) => _find(subject, roster.heldOf(id), own: false) == null;
    if (!subjects.any(missing)) return;
    // the record may predate them, or have failed
    if (roster.recordStatus(id) != .loading) await roster.loadRecord(id);
    // a workout further back is read by itself
    await Future.wait([
      for (final subject in subjects.where(missing))
        if (subject.type == .workout) roster.loadWorkout(id, subject.id),
    ]);
  }

  Future<void> _send() async {
    final threadId = _threadId;
    final text = _text.text.trim();
    if (threadId == null || text.isEmpty) return;
    final messenger = ScaffoldMessenger.of(context);
    final failed = L.of(context).messagesSendFailed;
    _text.clear();
    try {
      await _messages.send(threadId, text);
      // the answer to what was just written comes by push: the OS's own
      // ask, on a device that never sent or took the invitation (a second
      // phone, a reinstall) and so was never asked
      if (mounted) await askForPushes(context);
      // and once, on a device that has sent something worth keeping, the
      // recovery key (#764): after the push ask, never over it
      if (mounted) unawaited(offerRecoveryKey(context));
    } catch (_) {
      // nothing was kept: the words go back where they were written
      if (_text.text.isEmpty) _text.text = text;
      messenger.snack(failed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    return ValueListenableBuilder(
      valueListenable: _opening,
      builder: (context, opening, _) {
        // on screen from the moment it opens, so a push about it says
        // nothing (#724), and not at all once opening failed
        return InView(
          subject: (.thread, widget.connectionId),
          shown: opening != .failed,
          child: switch ((opening, _threadId)) {
            (.open, final String threadId) => _Conversation(
              threadId: threadId,
              connectionId: widget.connectionId,
              text: _text,
              onSend: _send,
              onOpenWorkout: widget.onOpenWorkout,
            ),
            (.failed, _) => _Note(
              icon: Icons.cloud_off_rounded,
              title: l.messagesFailed,
              action: QuietButton(onPressed: _open, child: Text(l.retry)),
            ),
            _ => const Center(child: CircularProgressIndicator.adaptive()),
          },
        );
      },
    );
  }
}

class _Conversation extends StatelessWidget {
  final String threadId;
  final String connectionId;
  final TextEditingController text;
  final VoidCallback onSend;
  final WorkoutOpeners? onOpenWorkout;

  const new({
    required this.threadId,
    required this.connectionId,
    required this.text,
    required this.onSend,
    this.onOpenWorkout,
  });

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final messages = Messages.watch(context);
    final thread = messages.thread(threadId);
    final closed = thread.closed || _ended(_connectionOf(context, connectionId, listen: true));
    // a device with no place among the account's sends nothing, a reaction
    // included: what it left would only wait
    final noPlace = _noPlace(context.select<DeviceKeys?, DeviceKeysStatus?>((keys) => keys?.status)) != null;
    // a deletion leaves a line where the messages before it were
    final cleared = switch (messages.lookup(threadId)) {
      Thread(clearedAt: DateTime(), :final clearedBy) && final inbox =>
        clearedBy == messages.userId ? l.messagesClearedByYou : l.messagesClearedBy(threadName(context, inbox)),
      _ => null,
    };
    // what the account wrote on a device that is gone, with none of its own
    // left to hold the keys, never opens: not shown, and nothing said (#756).
    // Decided on every locked message of the account's, looked for or not,
    // and none is drawn before it is: a bubble that came and went would move
    // the list each time the conversation opens
    final ownReason = _lockedReason(
      context,
      connectionId: connectionId,
      thread: thread,
      closed: closed,
      mine: true,
      theirs: false,
      lookedFor: false,
    );
    final held = ownReason == null || ownReason == .gone;
    final kept = switch (held) {
      true => [...thread.messages.where((each) => !(each.mine && each.opened is Locked))],
      false => thread.messages,
    };
    // newest at the bottom, where the eye and the box are
    final shown = kept.reversed.toList();
    final newestLocked = thread.locked.where((each) => !(held && each.mine)).lastOrNull?.id;
    // nothing at all, on this device or the server: with messages held back
    // the list stays, and its way to the older ones
    final empty = thread.messages.isEmpty && !thread.hasOlder;
    final places = const MessageRuns().of([
      for (final each in kept) (at: each.at, mine: each.mine),
    ]);
    // the other person's devices (#763): each one added since is said where
    // it was, after the newest message from before it, and what a device
    // nobody approved wrote is marked
    final inbox = messages.lookup(threadId);
    final peer = switch (inbox?.otherId) {
      final String otherId => Provider.of<DeviceKeys?>(context)?.peer(otherId),
      null => null,
    };
    // oldest first; one removed since keeps its line where it was added
    final lines = <({String id, DateTime at, _Standing standing})>[
      for (final each in [...?peer?.added])
        (id: each.id, at: each.addedAt!, standing: _standing(l, each, announced: true)),
      for (final each in [...?peer?.left])
        (
          id: each.id,
          at: each.addedAt,
          standing: (icon: Icons.gpp_maybe_outlined, words: l.messagesDeviceNotApprovedRemoved, marked: true),
        ),
    ]..sort((a, b) => a.at.compareTo(b.at));
    final after = {
      for (final each in lines) each.id: shown.where((message) => !message.at.isAfter(each.at)).firstOrNull?.id,
    };
    final name = threadName(context, inbox, connectionId: connectionId, listen: true);
    _DeviceLine line(({String id, DateTime at, _Standing standing}) each) => _DeviceLine(
      deviceId: each.id,
      standing: each.standing,
      name: name,
      onOpen: () => switch (inbox) {
        final Thread inbox => showPersonDevices(context, inbox, name: name),
        null => null,
      },
    );
    // added before the oldest message here: said above it, once there is
    // nothing older to read, on the side of the deletion they were on
    final first = lines.where((each) => after[each.id] == null);
    final clearedAt = inbox?.clearedAt;
    bool beforeClearing(({String id, DateTime at, _Standing standing}) each) =>
        clearedAt != null && each.at.isBefore(clearedAt);
    return Column(
      children: [
        Expanded(
          child: switch ((empty, shown, thread.status)) {
            (_, [], .idle || .loading) => const Center(child: CircularProgressIndicator.adaptive()),
            (true, _, .failed) => _Note(
              icon: Icons.cloud_off_rounded,
              title: l.messagesFailed,
              action: QuietButton(onPressed: () => messages.refresh(threadId), child: Text(l.retry)),
            ),
            (true, _, _) => switch (cleared) {
              final String cleared => _Note(icon: Icons.delete_sweep_outlined, title: cleared),
              null => _Note(icon: Icons.lock_outline_rounded, title: l.messagesEmpty, body: l.messagesEmptyBody),
            },
            _ => RefreshIndicator.adaptive(
              onRefresh: () => messages.pull(threadId, asked: true),
              child: ListView.builder(
                key: AppKeys.thread,
                reverse: true,
                padding: const .symmetric(horizontal: 12, vertical: 8),
                itemCount: shown.length + 1,
                itemBuilder: (context, index) => switch (index < shown.length) {
                  true => Column(
                    crossAxisAlignment: .stretch,
                    children: [
                      if (places[shown.length - 1 - index].newDay) _Day(at: shown[index].at),
                      _Bubble(
                        message: shown[index],
                        place: places[shown.length - 1 - index],
                        connectionId: connectionId,
                        onOpenWorkout: onOpenWorkout,
                        // a conversation that takes nothing more, or a device
                        // that can send nothing, takes no reaction either
                        canReact: !closed && !noPlace,
                        unapproved: switch ((shown[index].mine, shown[index].deviceId, peer)) {
                          (false, final String deviceId, final Peer peer) => peer.marks(deviceId),
                          _ => false,
                        },
                      ),
                      if (shown[index].id == newestLocked)
                        _LockedLine(connectionId: connectionId, thread: thread, closed: closed),
                      for (final each in lines.where((each) => after[each.id] == shown[index].id)) line(each),
                    ],
                  ),
                  false => switch (thread.hasOlder) {
                    true => Center(
                      child: QuietButton(
                        onPressed: () => messages.older(threadId),
                        child: Text(l.messagesOlder),
                      ),
                    ),
                    // the deletion's line and the devices' both: neither
                    // stands in for the other
                    false => Column(
                      children: [
                        for (final each in first.where(beforeClearing)) line(each),
                        switch (cleared) {
                          final String cleared => Padding(
                            padding: const .symmetric(vertical: 12),
                            child: Text(
                              cleared,
                              key: AppKeys.threadCleared,
                              textAlign: .center,
                              style: textTheme.labelMedium?.copyWith(color: colorScheme.onSurfaceVariant),
                            ),
                          ),
                          null => const SizedBox(height: 8),
                        },
                        for (final each in first.where((each) => !beforeClearing(each))) line(each),
                      ],
                    ),
                  },
                },
              ),
            ),
          },
        ),
        switch ((closed, _noPlace(context.select<DeviceKeys?, DeviceKeysStatus?>((keys) => keys?.status)))) {
          (true, _) => _Closed(),
          // nothing this device seals would reach anyone: a message written
          // here would only wait, so the box gives way to why
          (false, final DeviceKeysStatus status?) => _NoPlace(status: status),
          (false, null) => _Composer(connectionId: connectionId, text: text, onSend: onSend),
        },
      ],
    );
  }
}

/// What opens [thread]'s locked messages, [mine] and [theirs] saying whose
/// are asked about, as this device and the account's others stand: those
/// whose keys were [lookedFor], or every one locked.
LockedReason? _lockedReason(
  BuildContext context, {
  required String connectionId,
  required MessageThread thread,
  required bool closed,
  required bool mine,
  required bool theirs,
  bool lookedFor = true,
}) {
  final messages = Messages.watch(context);
  final keys = Provider.of<DeviceKeys?>(context);
  final connection = _connectionOf(context, connectionId, listen: true);
  final inbox = messages.lookup(thread.threadId);
  final locked = switch (lookedFor) {
    true => thread.locked,
    false => thread.messages.where((each) => each.opened is Locked),
  };
  return lockedReason(
    supported: keys?.supported ?? false,
    full: keys?.status == .waiting || keys?.status == .full,
    removed: keys?.status == .removed,
    mine: mine && locked.any((each) => each.mine),
    theirs: theirs && locked.any((each) => !each.mine),
    awaited: locked.any(
      (each) => switch (each.opened) {
        Locked(:final awaited) => !each.mine && awaited,
        _ => false,
      },
    ),
    // a student's device holds their coach's fingerprint: it is the coach's
    // devices that are checked
    checked: connection?.role == .coach,
    closed: closed || (inbox != null && inbox.connectionId == null),
    own: switch (messages.userId) {
      final String userId => keys?.peer(userId),
      null => null,
    },
    deviceId: keys?.deviceId,
  );
}

/// What opens the messages this device has no key for, after the newest of
/// them: with the way to Your devices and its link, to open on the device that
/// approves this one, where that is what helps. Nothing until it is known.
class _LockedLine extends StatelessWidget {
  final String connectionId;
  final MessageThread thread;

  /// The conversation takes nothing more.
  final bool closed;

  const new({required this.connectionId, required this.thread, required this.closed});

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final messages = Messages.watch(context);
    final keys = Provider.of<DeviceKeys?>(context);
    final inbox = messages.lookup(thread.threadId);
    final reason = _lockedReason(
      context,
      connectionId: connectionId,
      thread: thread,
      closed: closed,
      mine: thread.locked.any((each) => each.mine),
      theirs: thread.locked.any((each) => !each.mine),
    );
    // gone: those messages aren't shown, so there is nothing to say it beside
    if (reason == null || reason == .gone) return const SizedBox.shrink();
    // said once, where the box would be: see [_NoPlace]
    if (!closed && _noPlace(keys?.status) != null && (reason == .full || reason == .removed)) {
      return const SizedBox.shrink();
    }
    final words = switch (reason) {
      .elsewhere => l.messagesLockedElsewhere,
      .full => _noPlaceWords(l, full: keys?.status == .full, removed: false),
      .removed => _noPlaceWords(l, full: false, removed: true),
      .approve => l.messagesLockedApprove,
      .others => switch (_knownName(context, inbox, connectionId: connectionId)) {
        final String name => l.messagesLockedOthers(name),
        null => l.messagesLockedOthersUnnamed,
      },
      .ownLater => l.messagesLockedLater,
      .ended || .gone => l.messagesLockedEnded,
    };
    // Your devices is there only while coaching runs
    final actions = switch (reason) {
      .approve when pushesOn(context, listen: true) => _devicesActions(context, link: true),
      // what helps is done on this device, so the link is no help
      // removed from another device: the link is for that one
      .full when pushesOn(context, listen: true) => _devicesActions(context, link: keys?.status == .full),
      .removed when pushesOn(context, listen: true) => _devicesActions(context, link: false),
      .approve || .full || .removed => const <PlaqueAction>[],
      .elsewhere || .others || .ownLater || .ended || .gone => const <PlaqueAction>[],
    };
    return Padding(
      key: AppKeys.messagesLockedLine,
      padding: const .symmetric(vertical: 8),
      child: InfoPlaque(
        icon: Icons.key_rounded,
        kind: switch (reason) {
          .approve || .full || .removed => .ask,
          .elsewhere || .others || .ownLater || .ended || .gone => .note,
        },
        words: words,
        actions: actions,
      ),
    );
  }
}

/// The status of a device that has no place among the account's: waiting
/// for one, with nowhere to wait, or removed (#750). Null for any other.
DeviceKeysStatus? _noPlace(DeviceKeysStatus? status) {
  return switch (status) {
    final DeviceKeysStatus status when status.hasNoPlace => status,
    _ => null,
  };
}

/// What a device with no place says of its messages. With nowhere even to
/// wait ([full]), a device is removed from another one.
String _noPlaceWords(L l, {required bool full, required bool removed}) {
  return switch ((removed, full)) {
    (true, _) => l.messagesLockedRemoved,
    (false, true) => l.messagesLockedFullElsewhere,
    (false, false) => l.messagesLockedFull,
  };
}

/// In place of the box on a device with no place among the account's: what
/// it writes would be sealed for nobody and wait, so it says why it can't
/// send or open, and where that is put right.
class _NoPlace extends StatelessWidget {
  final DeviceKeysStatus status;

  const new({required this.status});

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    // a footer under the conversation, so it is capped and scrolls: at the
    // largest text the sentence and its buttons are taller than a small
    // phone has to give, and would push the messages out and themselves off
    return ConstrainedBox(
      key: AppKeys.messagesNoPlace,
      constraints: const BoxConstraints(maxHeight: _noPlaceHeight),
      child: SingleChildScrollView(
        padding: const .fromLTRB(16, 8, 16, 12),
        child: InfoPlaque(
          icon: Icons.key_rounded,
          kind: .ask,
          words: _noPlaceWords(l, full: status == .full, removed: status == .removed),
          // Your devices is there only while coaching runs. Removed from
          // another device: the link is for that one
          actions: switch (pushesOn(context, listen: true)) {
            true => _devicesActions(context, link: status == .full),
            false => const [],
          },
        ),
      ),
    );
  }
}

/// The most of the screen [_NoPlace] takes before it scrolls.
const _noPlaceHeight = 220.0;

/// The way to Your devices, and with [link] its link for the device that
/// approves.
List<PlaqueAction> _devicesActions(BuildContext context, {required bool link}) {
  final l = L.of(context);
  final router = HeartRouter.maybeOf(context);
  final domain = Provider.of<AppConfig?>(context, listen: false)?.appDomain;
  return [
    if (domain != null && link)
      PlaqueAction(
        key: AppKeys.messagesCopyDevicesLink,
        icon: Icons.link_rounded,
        label: l.messagesCopyDevicesLink,
        onPressed: () async {
          final messenger = ScaffoldMessenger.maybeOf(context);
          await Clipboard.setData(ClipboardData(text: '${HeartRouter.yourDevicesLink(domain)}'));
          messenger?.snack(l.copiedToClipboard);
        },
      ),
    if (router != null)
      PlaqueAction(
        key: AppKeys.messagesYourDevices,
        label: l.yourDevices,
        onPressed: () => router.pushYourDevices(context),
      ),
  ];
}

/// A day's heading, above its first message.
class _Day extends StatelessWidget {
  final DateTime at;

  const new({required this.at});

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final locale = Localizations.localeOf(context).toString();
    final day = DateUtils.dateOnly(at.toLocal());
    final today = DateUtils.dateOnly(clock.now());
    // counted in calendar days: a day a clock change shortened is still a day
    final ago = DateTime.utc(today.year, today.month, today.day).difference(.utc(day.year, day.month, day.day)).inDays;
    final label = switch (ago) {
      0 => l.messagesToday,
      1 => l.messagesYesterday,
      _ when day.year == today.year => DateFormat.MMMMEEEEd(locale).format(day),
      _ => DateFormat.yMMMMEEEEd(locale).format(day),
    };
    return Padding(
      padding: const .only(top: 16, bottom: 8),
      child: Center(
        child: Semantics(
          header: true,
          child: Text(label, style: textTheme.labelMedium?.copyWith(color: colorScheme.onSurfaceVariant)),
        ),
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  final Message message;
  final MessagePlace place;
  final String connectionId;
  final WorkoutOpeners? onOpenWorkout;

  /// Sent from a device its owner didn't approve and nobody checked (#763).
  final bool unapproved;

  /// Whether the conversation still takes a reaction to it (#580).
  final bool canReact;

  const new({
    required this.message,
    required this.place,
    required this.connectionId,
    this.onOpenWorkout,
    this.unapproved = false,
    this.canReact = false,
  });

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final mine = message.mine;
    final (background, foreground, quiet, link) = switch (mine) {
      true => (
        colorScheme.primary,
        colorScheme.onPrimary,
        colorScheme.onPrimary.withValues(alpha: .72),
        colorScheme.onPrimary,
      ),
      false => (
        // the design system's fill: surfaceContainerHigh is the page itself
        colorScheme.surfaceContainerHighest,
        colorScheme.onSurface,
        colorScheme.onSurfaceVariant,
        colorScheme.primary,
      ),
    };
    final time = DateFormat.jm(Localizations.localeOf(context).toString()).format(message.at.toLocal());
    final words = textTheme.bodyLarge?.copyWith(color: foreground) ?? TextStyle(color: foreground);
    final (text, style, leading) = switch (message.opened) {
      Opened(:final text) => (text, words, null),
      // a line under the conversation says what opens it: the device has
      // already asked for its key
      Locked() => (
        l.messagesLocked,
        words.copyWith(fontStyle: .italic),
        Icons.key_rounded,
      ),
      Refused() => (l.messagesRefused, words.copyWith(fontStyle: .italic), Icons.block_rounded),
    };
    final (status, said) = switch ((mine, message.delivery)) {
      (false, _) => (null, null),
      (true, .sent) => (Icons.done_rounded, l.messagesSent),
      (true, .waiting) => (Icons.schedule_rounded, l.messagesWaiting),
      (true, .closed) => (null, l.messagesNotSent),
    };
    // on the writer's side a run reads as one: the corners that meet a
    // neighbour of the same run are tight, and the run's first and last are
    // round where nothing follows. What it is about sits inside, so the
    // bubble keeps its shape
    const round = Radius.circular(18);
    const tight = Radius.circular(6);
    final top = place.firstOfRun ? round : tight;
    final bottom = place.lastOfRun ? round : tight;
    final radius = switch (mine) {
      true => BorderRadius.only(topLeft: round, bottomLeft: round, topRight: top, bottomRight: bottom),
      false => BorderRadius.only(topRight: round, bottomRight: round, topLeft: top, bottomLeft: bottom),
    };
    // never in a feedback screenshot: the words are the two people's, and
    // the capture goes to the server, which can read neither otherwise
    final content = RedactedInCapture(
      child: MessageText(
        text: text,
        style: style,
        linkStyle: style.copyWith(color: link, decoration: .underline, decorationColor: link),
        time: time,
        // tight: the time is a quiet stamp, never a second line of words
        timeStyle:
            textTheme.labelSmall?.copyWith(
              color: quiet,
              fontSize: 11,
              letterSpacing: 0,
              height: 1,
              fontFeatures: const [.tabularFigures()],
            ) ??
            TextStyle(color: quiet, fontSize: 11),
        status: status,
        leading: leading,
        onLink: switch (message.opened) {
          Opened() => (uri) => _open(context, uri),
          _ => null,
        },
        linkAction: l.messagesOpenLink,
        semanticsLabel: [text, time, ?said].join(', '),
      ),
    );
    return Padding(
      key: AppKeys.message(message.id),
      padding: .only(
        top: switch (place.firstOfRun) {
          true => 8,
          false => 2,
        },
      ),
      child: Column(
        crossAxisAlignment: switch (mine) {
          true => .end,
          false => .start,
        },
        children: [
          LayoutBuilder(
            builder: (context, constraints) => _Cheered(
              message: message,
              // a bubble a hand can follow: never across the whole pane
              maxWidth: math.min(480, constraints.maxWidth * .8),
              child: GestureDetector(
                onLongPressStart: switch (message.opened) {
                  Opened(:final text) => (details) => _menu(context, details.globalPosition, text),
                  _ => null,
                },
                child: DecoratedBox(
                  decoration: BoxDecoration(color: background, borderRadius: radius),
                  child: switch (message.subject) {
                    // what it's about, quoted at the top of the bubble: a
                    // workout or one set, opened from there
                    final MessageSubject subject => _Quoted(
                      quote: _SubjectLine(
                        subject: subject,
                        connectionId: connectionId,
                        ink: foreground,
                        tint: quiet,
                        accent: link,
                        onOpenWorkout: onOpenWorkout,
                      ),
                      words: Padding(padding: const .fromLTRB(14, 0, 12, 7), child: content),
                    ),
                    null => Padding(padding: const .fromLTRB(14, 8, 12, 7), child: content),
                  },
                ),
              ),
            ),
          ),
          if (unapproved)
            Padding(
              key: AppKeys.messageUnapproved(message.id),
              padding: const .only(top: 2, left: 4),
              child: const _UnapprovedMark(),
            ),
          if (message.delivery == .closed && mine)
            Padding(
              padding: const .only(top: 2, right: 4),
              // said once: the bubble's own label ends with it
              child: ExcludeSemantics(
                child: Text(l.messagesNotSent, style: textTheme.labelSmall?.copyWith(color: colorScheme.error)),
              ),
            ),
        ],
      ),
    );
  }

  /// Our own links open in the app, where they lead; anything else, and
  /// the site's pages, in the browser.
  static Future<void> _open(BuildContext context, Uri uri) async {
    final domain = Provider.of<AppConfig?>(context, listen: false)?.appDomain;
    final router = HeartRouter.maybeOf(context);
    if (domain != null && router != null && router.openOwnLink(context, uri, domain: domain)) return;
    await launchUrl(uri, mode: .externalApplication);
  }

  Future<void> _menu(BuildContext context, Offset at, String text) async {
    final l = L.of(context);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final messages = Messages.of(context);
    final picked = await showMenu<_MessageAction>(
      context: context,
      position: menuAt(context, at),
      items: [
        // the other person's words, in a conversation that still takes
        // something (#580): one's own are not one's to cheer
        if (canReact && !message.mine)
          PopupMenuItem(
            key: AppKeys.messageCheer,
            value: .cheer,
            child: Row(
              spacing: 6,
              children: [
                ...switch (message.reactions.mine) {
                  null => [const Icon(cheerIcon), Flexible(child: Text(l.reactionCheer))],
                  _ => [const Icon(cheeredIcon), Flexible(child: Text(l.reactionCheerTakeBack))],
                },
              ],
            ),
          ),
        PopupMenuItem(
          value: .copy,
          child: Row(
            spacing: 6,
            children: [
              const Icon(Icons.content_copy_rounded),
              Flexible(child: Text(l.messagesCopy)),
            ],
          ),
        ),
        // only what the other person wrote is theirs to answer for
        if (!message.mine)
          PopupMenuItem(
            key: AppKeys.messageReport,
            value: .report,
            child: Row(
              spacing: 6,
              children: [
                const Icon(Icons.flag_outlined),
                Flexible(child: Text(l.messagesReport)),
              ],
            ),
          ),
      ],
    );
    switch (picked) {
      case .cheer:
        try {
          await messages.react(message.item.threadId, message.id, switch (message.reactions.mine) {
            null => WorkoutReactions.cheer,
            _ => null,
          });
        } catch (_) {
          // not sealed, so not kept: nothing shows, and this says why
          messenger?.snack(l.reactionFailed);
        }
      case .copy:
        // needs nothing of the bubble, which may have gone meanwhile
        await Clipboard.setData(ClipboardData(text: text));
        messenger?.snack(l.copiedToClipboard);
      case .report:
        if (!context.mounted) return;
        if (Messages.of(context).lookup(message.item.threadId) case final Thread thread) {
          await showReportSheet(context, thread, name: threadName(context, thread), message: message);
        }
      case null:
        break;
    }
  }
}

/// What a long press on a message offers.
enum _MessageAction { cheer, copy, report }

/// A bubble, with the cheer it got beside it (#580): in the room a bubble
/// always leaves on its far side, at its foot, so one that arrives moves
/// neither the bubble nor the line under it.
class _Cheered extends StatelessWidget {
  final Message message;
  final double maxWidth;
  final Widget child;

  const new({required this.message, required this.maxWidth, required this.child});

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final bubble = ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: child,
    );
    final (:mine, :theirs, :waiting) = message.reactions;
    if (mine == null && theirs == null) return bubble;
    final said = [
      if (mine != null) l.reactionCheeredByYou,
      if (mine != null && waiting) l.messagesWaiting,
      if (theirs != null)
        switch (Messages.of(context).lookup(message.item.threadId)) {
          final Thread thread => l.reactionCheeredBy(threadName(context, thread)),
          null => l.reactionCheers(1),
        },
    ].join(', ');
    // said once: the tooltip shows it, the label reads it
    final mark = Semantics(
      label: said,
      child: Tooltip(
        message: said,
        excludeFromSemantics: true,
        child: Padding(
          key: AppKeys.messageCheered(message.id),
          padding: const .only(bottom: 4),
          child: Icon(
            cheeredIcon,
            size: 16,
            // one's own in the accent, as a set one ticked, once sent;
            // theirs, and one still waiting, quiet
            color: switch ((mine, waiting)) {
              (String(), false) => colorScheme.primary,
              _ => colorScheme.onSurfaceVariant,
            },
          ),
        ),
      ),
    );
    return Row(
      mainAxisSize: .min,
      crossAxisAlignment: .end,
      spacing: 4,
      children: switch (message.mine) {
        true => [mark, Flexible(child: bubble)],
        false => [Flexible(child: bubble), mark],
      },
    );
  }
}

class _Composer extends StatelessWidget {
  final String connectionId;
  final TextEditingController text;
  final VoidCallback onSend;

  const new({required this.connectionId, required this.text, required this.onSend});

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final messages = Messages.watch(context);
    return Column(
      mainAxisSize: .min,
      crossAxisAlignment: .stretch,
      children: [
        // what the next message is about, until it's said or let go
        if (messages.about(connectionId) case final MessageSubject subject)
          Padding(
            padding: const .fromLTRB(12, 4, 12, 0),
            child: Align(
              alignment: .centerLeft,
              child: InputChip(
                key: AppKeys.messageAbout,
                avatar: Icon(_subjectIcon(subject), size: 18),
                label: Text(
                  l.messagesAbout(_subjectLabel(context, subject, _placeOf(context, subject, connectionId))),
                  maxLines: 1,
                  overflow: .ellipsis,
                ),
                deleteButtonTooltipMessage: l.messagesAboutNothing,
                onDeleted: () => messages.writeAbout(connectionId, null),
              ),
            ),
          ),
        _box(l),
      ],
    );
  }

  Widget _box(L l) {
    return Padding(
      padding: const .fromLTRB(12, 4, 8, 12),
      child: Row(
        crossAxisAlignment: .end,
        spacing: 4,
        children: [
          Expanded(
            child: TextField(
              key: AppKeys.messageBox,
              controller: text,
              minLines: 1,
              maxLines: 5,
              textCapitalization: .sentences,
              decoration: InputDecoration(hintText: l.messagesHint),
            ),
          ),
          ValueListenableBuilder(
            valueListenable: text,
            builder: (context, value, _) => IconButton(
              key: AppKeys.messageSend,
              tooltip: l.messagesSend,
              icon: const Icon(Icons.send_rounded),
              onPressed: switch (value.text.trim().isEmpty) {
                true => null,
                false => onSend,
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Where a conversation's subjects open: a client's workout, for the coach
/// (the connection is known), and one of the reader's own. Either may be
/// absent where there's nowhere to open it.
typedef WorkoutOpeners = ({ValueChanged<String>? client, ValueChanged<String>? own});

/// What a message is about, quoted at the top of its bubble: tapped, the
/// workout opens, where it is one this device holds and there's somewhere to
/// open it.
class _SubjectLine extends StatelessWidget {
  final MessageSubject subject;
  final String connectionId;

  /// The bubble's own ink, which the quote is written in.
  final Color ink;

  /// Its quiet ink, which tints the quote's box.
  final Color tint;

  /// The bar down its leading edge: the bubble's own accent.
  final Color accent;
  final WorkoutOpeners? onOpenWorkout;

  const new({
    required this.subject,
    required this.connectionId,
    required this.ink,
    required this.tint,
    required this.accent,
    this.onOpenWorkout,
  });

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final textTheme = Theme.of(context).textTheme;
    final place = _placeOf(context, subject, connectionId);
    final words = l.messagesAbout(_subjectLabel(context, subject, place));
    // a client's opens as the coach reads it, one's own as History does
    final open = switch ((place, onOpenWorkout)) {
      ((:final workout, own: false, exercise: _, set: _), (client: final open?, own: _)) => () => open(workout.id),
      ((:final workout, own: true, exercise: _, set: _), (own: final open?, client: _)) => () => open(workout.id),
      _ => null,
    };
    // a quote, as a reply wears one: a tint of the bubble's own ink with a
    // bar down its leading edge. Inside the bubble, so the two are one shape
    // whichever side wrote it, and never a second grey box on a grey one
    final quote = Padding(
      padding: const .fromLTRB(8, 8, 8, 8),
      child: ClipRRect(
        borderRadius: const .all(.circular(8)),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: tint.withValues(alpha: .14),
            border: BorderDirectional(start: BorderSide(color: accent, width: 3)),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 32),
            child: Padding(
              // room above and below at any text size, not only the least
              padding: const .symmetric(horizontal: 8, vertical: 5),
              child: Row(
                // as wide as its words: the bubble decides the rest
                mainAxisSize: .min,
                spacing: 6,
                children: [
                  Icon(_subjectIcon(subject), size: 16, color: ink),
                  // two lines before it is cut: the end of a set's name is
                  // its weight and reps
                  Flexible(
                    child: Text(
                      words,
                      style: textTheme.labelMedium?.copyWith(color: ink),
                      maxLines: 2,
                      overflow: .ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    return switch (open) {
      // with the space around it, the quote answers taps over a full target
      final VoidCallback open => Semantics(
        key: AppKeys.messageSubject,
        button: true,
        label: words,
        excludeSemantics: true,
        onTap: open,
        child: GestureDetector(behavior: .opaque, onTap: open, child: quote),
      ),
      null => KeyedSubtree(key: AppKeys.messageSubject, child: quote),
    };
  }
}

/// A bubble's two parts, one over the other: what it is about, quoted, and
/// its words. As wide as the wider of the two as they are laid out, so words
/// that wrap still hug their longest line, and a short message under a long
/// quote is given the quote's width to end its time at.
class _Quoted extends MultiChildRenderObjectWidget {
  new({required Widget quote, required Widget words}) : super(children: [quote, words]);

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderQuoted();
}

class _QuotedData extends ContainerBoxParentData<RenderBox>;

class _RenderQuoted extends RenderBox
    with ContainerRenderObjectMixin<RenderBox, _QuotedData>, RenderBoxContainerDefaultsMixin<RenderBox, _QuotedData> {
  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _QuotedData) child.parentData = _QuotedData();
  }

  Size _layout(BoxConstraints constraints, Size Function(RenderBox, BoxConstraints) lay, {bool place = false}) {
    final quote = firstChild!;
    final words = childAfter(quote)!;
    final loose = BoxConstraints(maxWidth: constraints.maxWidth);
    final natural = lay(words, loose);
    // the quote at least as wide as the words, and the words then as wide as
    // the quote where that is wider
    final quoted = lay(quote, BoxConstraints(minWidth: natural.width, maxWidth: constraints.maxWidth));
    final written = switch (quoted.width > natural.width) {
      true => lay(words, BoxConstraints.tightFor(width: quoted.width)),
      false => natural,
    };
    if (place) (words.parentData! as _QuotedData).offset = Offset(0, quoted.height);
    return constraints.constrain(Size(quoted.width, quoted.height + written.height));
  }

  @override
  void performLayout() {
    size = _layout(constraints, (child, constraints) {
      child.layout(constraints, parentUsesSize: true);
      return child.size;
    }, place: true);
  }

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) {
    return _layout(constraints, (child, constraints) => child.getDryLayout(constraints));
  }

  double _widest(double Function(RenderBox) of) {
    final quote = firstChild!;
    return math.max(of(quote), of(childAfter(quote)!));
  }

  @override
  double computeMinIntrinsicWidth(double height) => _widest((child) => child.getMinIntrinsicWidth(height));

  @override
  double computeMaxIntrinsicWidth(double height) => _widest((child) => child.getMaxIntrinsicWidth(height));

  @override
  double computeMinIntrinsicHeight(double width) => computeMaxIntrinsicHeight(width);

  @override
  double computeMaxIntrinsicHeight(double width) {
    final quote = firstChild!;
    return quote.getMaxIntrinsicHeight(width) + childAfter(quote)!.getMaxIntrinsicHeight(width);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    return defaultHitTestChildren(result, position: position);
  }

  @override
  void paint(PaintingContext context, Offset offset) => defaultPaint(context, offset);
}

IconData _subjectIcon(MessageSubject subject) {
  return switch (subject.type) {
    .workout => Icons.fitness_center_rounded,
    .exerciseSet => Icons.format_list_numbered_rounded,
  };
}

/// Where a message's subject is among the workouts this device holds: the
/// workout, and for a set its exercise and the set; own for one of the
/// reader's own.
typedef _Place = ({Workout workout, WorkoutExercise? exercise, ExerciseSet? set, bool own});

/// Where [subject] is: among a client's workouts, as the roster holds them,
/// in a conversation with a client; among the reader's own otherwise. Null
/// where this device doesn't hold it.
_Place? _placeOf(BuildContext context, MessageSubject subject, String connectionId) {
  final roster = Provider.of<Roster?>(context);
  if (roster?.client(connectionId) case final ClientSummary client) {
    return _find(subject, roster!.heldOf(client.studentId), own: false);
  }
  final workouts = Provider.of<Workouts?>(context);
  return switch ((subject.type, workouts)) {
    (_, null) => null,
    (.workout, final workouts?) => switch (workouts.lookup(subject.id)) {
      final Workout workout when workout.isCompleted => (workout: workout, exercise: null, set: null, own: true),
      _ => null,
    },
    (.exerciseSet, final workouts?) => _find(subject, workouts.history, own: true),
  };
}

_Place? _find(MessageSubject subject, Iterable<Workout> workouts, {required bool own}) {
  return switch (subject.type) {
    .workout =>
      workouts
          .where((workout) => workout.id == subject.id)
          .map<_Place>((workout) => (workout: workout, exercise: null, set: null, own: own))
          .firstOrNull,
    .exerciseSet =>
      workouts
          .expand(
            (workout) => workout.expand(
              (exercise) => exercise
                  .where((set) => set.id == subject.id)
                  .map<_Place>((set) => (workout: workout, exercise: exercise, set: set, own: own)),
            ),
          )
          .firstOrNull,
  };
}

/// What [subject] is, in words: "Squat (Barbell), 60 kg x 5", "Day A, Tue
/// 12 Nov", or only a workout or a set where this device doesn't hold it.
/// A set by what was done in it, never its place: the two devices may hold
/// different sets around it.
String _subjectLabel(BuildContext context, MessageSubject subject, _Place? place) {
  final l = L.of(context);
  return switch ((subject.type, place)) {
    (_, (workout: _, exercise: final WorkoutExercise exercise, set: final ExerciseSet set, own: _)) =>
      l.messagesSubjectSet(
        exercise.exercise.name,
        setInWords(
          l,
          RecordFormats(
            l: l,
            prefs: Preferences.of(context),
            unit: Exercises.of(context).unitFor(exercise.exercise.id),
            category: exercise.exercise.category,
          ),
          (weight: set.weight, reps: set.reps, duration: set.duration, distance: set.distance),
        ),
      ),
    (_, (:final workout, exercise: _, set: _, own: _)) => l.messagesSubjectWorkout(
      workoutTitle(l, workout),
      DateFormat.MMMEd(l.localeName).format(workout.start.toLocal()),
    ),
    (.workout, null) => l.messagesSubjectSomeWorkout,
    (.exerciseSet, null) => l.messagesSubjectSomeSet,
  };
}

class _Closed extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    return Padding(
      padding: const .all(16),
      child: Text(
        L.of(context).messagesClosed,
        style: textTheme.bodyMedium?.copyWith(color: colorScheme.onSurfaceVariant),
        textAlign: .center,
      ),
    );
  }
}

/// What a conversation says in place of messages.
class _Note extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? body;
  final Widget? action;

  const new({required this.icon, required this.title, this.body, this.action});

  @override
  Widget build(BuildContext context) {
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const .all(32),
        child: Column(
          mainAxisSize: .min,
          children: [
            Icon(icon, size: 48, color: colorScheme.onSurfaceVariant),
            const SizedBox(height: 16),
            Text(title, style: textTheme.titleMedium, textAlign: .center),
            if (body case final String body) ...[
              const SizedBox(height: 8),
              Text(
                body,
                style: textTheme.bodyMedium?.copyWith(color: colorScheme.onSurfaceVariant),
                textAlign: .center,
              ),
            ],
            if (action case final Widget action) ...[const SizedBox(height: 24), action],
          ],
        ),
      ),
    );
  }
}
