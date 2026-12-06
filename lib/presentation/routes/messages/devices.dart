part of 'messages.dart';

/// The name of [userId], the other person of a conversation, as that
/// conversation names them. Before the conversation is among the ones read,
/// as when a coach asks to compare codes the moment it exists, they are named
/// by the connection with them: a coach is never called a client.
String personName(BuildContext context, String userId) {
  final thread = Messages.of(context).threads.where((each) => each.otherId == userId).firstOrNull;
  if (thread != null) return threadName(context, thread);
  final coaching = Coaching.of(context);
  // a live connection before an ended one with the same person
  final theirs = [...coaching.coaches, ...coaching.all].where((each) => each.targetId == userId).firstOrNull;
  return threadName(context, null, connectionId: theirs?.connectionId, fallback: theirs?.name);
}

/// How a device's line in the conversation, or its row, reads.
typedef _Standing = ({IconData icon, String words, bool marked});

/// How a device of the other person's stands (#763): what its line in the
/// conversation and its row among their devices say.
_Standing _standing(L l, PeerDevice device, {bool announced = false}) {
  return switch ((device.checked, device.approved, announced)) {
    (true, _, _) => (icon: Icons.verified_user_rounded, words: l.messagesDeviceChecked, marked: false),
    // added since: one of their own devices signed for it
    (false, true, true) => (icon: Icons.verified_user_outlined, words: l.messagesDeviceApproved, marked: false),
    (false, true, false) => (icon: Icons.verified_user_outlined, words: l.deviceApproved, marked: false),
    (false, false, _) => (icon: Icons.gpp_maybe_outlined, words: l.messagesDeviceNotApproved, marked: true),
  };
}

/// Says the other person added a device (#763), where in the conversation
/// they did, and whether one of their own devices approved it. Nothing is
/// held back for it: the line is the whole announcement. Opens their
/// devices, where a code is compared.
class _DeviceLine extends StatelessWidget {
  final String deviceId;
  final _Standing standing;
  final String name;
  final VoidCallback onOpen;

  const new({required this.deviceId, required this.standing, required this.name, required this.onOpen});

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final quiet = textTheme.labelMedium?.copyWith(color: colorScheme.onSurfaceVariant);
    return Center(
      child: Tooltip(
        message: l.messagesDevices,
        child: InkWell(
          key: AppKeys.messagesDeviceAdded(deviceId),
          borderRadius: .circular(8),
          onTap: onOpen,
          child: ConstrainedBox(
            // a line a thumb can hit
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const .symmetric(horizontal: 12, vertical: 6),
              child: Column(
                mainAxisSize: .min,
                mainAxisAlignment: .center,
                children: [
                  Text(l.messagesDeviceAdded(name), textAlign: .center, style: quiet),
                  Row(
                    mainAxisSize: .min,
                    spacing: 4,
                    children: [
                      Icon(
                        standing.icon,
                        size: 16,
                        color: switch (standing.marked) {
                          true => colorScheme.error,
                          false => colorScheme.onSurfaceVariant,
                        },
                      ),
                      Flexible(
                        child: Text(standing.words, textAlign: .center, style: quiet),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The quiet mark beside a message from a device its owner didn't approve
/// and nobody checked in person (#763): its tooltip says so, to a screen
/// reader too.
class _UnapprovedMark extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: L.of(context).messagesDeviceUnapprovedMark,
      child: Icon(Icons.gpp_maybe_outlined, size: 16, color: Theme.of(context).colorScheme.error),
    );
  }
}

/// Shows the devices of [thread]'s other person, [name], and how each
/// stands, with comparing a code for when the two meet (#763).
Future<void> showPersonDevices(BuildContext context, Thread thread, {required String name}) async {
  final userId = thread.otherId;
  if (userId == null) return;
  final fingerprint = Messages.of(context).fingerprintFor?.call(thread);
  final keys = DeviceKeys.of(context);
  await showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: dialogWidth),
    builder: (_) => _PersonDevices(keys: keys, userId: userId, name: name, fingerprint: fingerprint),
  );
}

class _PersonDevices extends StatefulWidget {
  final DeviceKeys keys;
  final String userId;
  final String name;
  final String? fingerprint;

  const new({required this.keys, required this.userId, required this.name, this.fingerprint});

  @override
  State<_PersonDevices> createState() => _PersonDevicesState();
}

class _PersonDevicesState extends State<_PersonDevices> {
  final _reading = ValueNotifier(true);
  late final DeviceKeys _keys = widget.keys;

  /// While this is up the other person may ask to compare: the queue is read
  /// whether or not a push says to.
  late final VoidCallback _stopExpecting;

  /// For as long as a comparison lives, as on Your devices: a sheet left up
  /// doesn't read the queue for good.
  late final Timer _expecting;

  static const _expectsFor = Duration(minutes: 5);

  /// A comparison is being started: a second tap starts nothing.
  bool _starting = false;

  /// Comparing couldn't start: said here, where a snackbar would sit under
  /// the sheet.
  final _cantStart = ValueNotifier(false);

  @override
  void initState() {
    super.initState();
    _stopExpecting = _keys.approval.expectAsk();
    _expecting = Timer(_expectsFor, _stopExpecting);
    // after the first frame: the read notifies, and screens watch the keys
    WidgetsBinding.instance.addPostFrameCallback((_) => _read());
  }

  @override
  void dispose() {
    _expecting.cancel();
    _stopExpecting();
    _cantStart.dispose();
    _reading.dispose();
    super.dispose();
  }

  Future<void> _read() async {
    if (!mounted) return;
    try {
      await _keys.devicesOf(widget.userId, fingerprint: widget.fingerprint);
    } catch (_) {
      // offline, or keys stopped: what was last read stands
    }
    if (mounted) _reading.value = false;
  }

  Future<void> _compare(String deviceId) async {
    if (_starting) return;
    _starting = true;
    _cantStart.value = false;
    try {
      final approval = _keys.approval;
      final Future<void> asking;
      try {
        asking = approval.start(deviceId, userId: widget.userId);
      } on StateError {
        // another comparison runs, or keys stopped meanwhile: nothing began
        _cantStart.value = true;
        return;
      }
      final sheet = showCodeComparison(context, approval, approval.value!.id, person: widget.name);
      try {
        await asking;
      } catch (_) {
        // the sheet says it failed, and the keys reported why
      }
      await sheet;
    } finally {
      _starting = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    return SafeArea(
      child: Padding(
        padding: const .fromLTRB(24, 24, 24, 16),
        child: Column(
          mainAxisSize: .min,
          crossAxisAlignment: .stretch,
          spacing: 12,
          children: [
            Semantics(
              header: true,
              child: Text(l.messagesDevices, style: textTheme.titleLarge, textAlign: .center),
            ),
            Text(
              l.messagesDevicesBody(widget.name),
              textAlign: .center,
              style: textTheme.bodyMedium?.copyWith(color: colorScheme.onSurfaceVariant),
            ),
            ValueListenableBuilder(
              valueListenable: _cantStart,
              builder: (context, failed, _) => switch (failed) {
                true => Semantics(
                  liveRegion: true,
                  child: Text(
                    l.compareCodesCantStart,
                    key: AppKeys.messagesDevicesCantStart,
                    textAlign: .center,
                    style: textTheme.bodyMedium?.copyWith(color: colorScheme.error),
                  ),
                ),
                false => const SizedBox.shrink(),
              },
            ),
            Flexible(
              child: ListenableBuilder(
                // their devices as the keys last read them, and whether a
                // read is still on its way
                listenable: Listenable.merge([_keys, _reading]),
                builder: (context, _) => switch ((_keys.peer(widget.userId)?.devices ?? const [], _reading.value)) {
                  ([], true) => const Padding(
                    padding: .all(16),
                    child: Center(child: CircularProgressIndicator.adaptive()),
                  ),
                  ([], false) => Padding(
                    padding: const .all(16),
                    child: Text(l.messagesDevicesNone, textAlign: .center),
                  ),
                  (final devices, _) => SingleChildScrollView(
                    child: Column(
                      key: AppKeys.messagesDevices,
                      children: [for (final each in devices) _row(context, l, each)],
                    ),
                  ),
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(BuildContext context, L l, PeerDevice device) {
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final standing = _standing(l, device, announced: device.addedAt != null && device.vouched);
    final tint = switch (standing.marked) {
      true => colorScheme.error,
      false => colorScheme.onSurfaceVariant,
    };
    return Padding(
      key: AppKeys.messagesDevice(device.id),
      padding: const .symmetric(vertical: 4),
      child: Row(
        spacing: 12,
        children: [
          Icon(deviceIcon(device.device.kind), color: colorScheme.onSurfaceVariant),
          Expanded(
            child: MergeSemantics(
              child: Column(
                crossAxisAlignment: .start,
                children: [
                  Text(deviceName(l, device.id, kind: device.device.kind), style: textTheme.bodyLarge),
                  Row(
                    spacing: 4,
                    children: [
                      Icon(standing.icon, size: 16, color: tint),
                      Flexible(
                        child: Text(
                          standing.words,
                          style: textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          // checked already: nothing left to compare
          if (!device.checked)
            IconButton(
              key: AppKeys.compareCodes(device.id),
              tooltip: l.compareCodes,
              icon: const Icon(Icons.compare_arrows_rounded),
              onPressed: () => _compare(device.id),
            ),
        ],
      ),
    );
  }
}
