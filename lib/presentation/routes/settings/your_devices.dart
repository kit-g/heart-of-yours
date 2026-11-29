part of 'settings.dart';

/// The account's devices that hold coaching's encryption keys (#555), and the
/// way to let one in: a device the account adds gets none of its messages
/// and notes until one it already has compares a code with it.
///
/// Reads the account's devices on every open: one added elsewhere since the
/// last look belongs here.
class YourDevicesPage extends StatefulWidget {
  final void Function(dynamic error, {dynamic stacktrace})? onError;

  const new({super.key, this.onError});

  @override
  State<YourDevicesPage> createState() => _YourDevicesPageState();
}

class _YourDevicesPageState extends State<YourDevicesPage> {
  /// The last read failed: said with a way to read again.
  final _failed = ValueNotifier(false);

  /// Reading the queue for a comparison asked for elsewhere, which no push may
  /// tell of (#734): while the page is on screen, for as long as one lives.
  VoidCallback? _stopExpecting;
  Timer? _expecting;
  ValueListenable<TickerModeData>? _visible;

  static const _expectsFor = Duration(minutes: 5);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // off on another tab, whose pages stay built, and under another page
    final visible = TickerMode.getValuesNotifier(context);
    if (identical(visible, _visible)) return;
    _visible?.removeListener(_expect);
    _visible = visible..addListener(_expect);
    _expect();
  }

  void _expect() {
    _expecting?.cancel();
    _stopExpecting?.call();
    _expecting = null;
    _stopExpecting = null;
    if (!(_visible?.value.enabled ?? false)) return;
    final stop = _stopExpecting = DeviceKeys.of(context).approval.expectAsk();
    _expecting = Timer(_expectsFor, stop);
  }

  @override
  void initState() {
    super.initState();
    // after the first frame: the read notifies, and the page watches it
    WidgetsBinding.instance.addPostFrameCallback((_) => _read());
  }

  @override
  void dispose() {
    _visible?.removeListener(_expect);
    _expecting?.cancel();
    _stopExpecting?.call();
    _failed.dispose();
    _removing.dispose();
    _startingOver.dispose();
    super.dispose();
  }

  Future<void> _read() async {
    if (!mounted) return;
    final userId = Auth.of(context).user?.id;
    if (userId == null) return;
    _failed.value = false;
    final keys = DeviceKeys.of(context);
    // one already asked for shows at once
    unawaited(keys.refresh());
    try {
      await keys.devicesOf(userId);
    } catch (_) {
      // offline, or keys not running yet: the page offers to read again
      if (mounted) _failed.value = true;
    }
  }

  /// A comparison this page is starting, until its sheet closes: a second
  /// tap before the sheet covers the button starts nothing.
  bool _starting = false;

  Future<void> _compare(String deviceId) async {
    if (_starting) return;
    _starting = true;
    try {
      final approval = DeviceKeys.of(context).approval;
      final Future<void> asking;
      try {
        asking = approval.start(deviceId);
      } on StateError {
        // another comparison runs, or keys stopped meanwhile: nothing began,
        // so there is no sheet to show, and nothing for the logs
        snack(context, L.of(context).compareCodesCantStart);
        return;
      }
      // the sheet follows the comparison from its first step, and only it
      final sheet = showCodeComparison(context, approval, approval.value!.id);
      try {
        await asking;
      } catch (error, stacktrace) {
        // the sheet says it failed: the cause goes to the logs
        widget.onError?.call(error, stacktrace: stacktrace);
      }
      await sheet;
    } finally {
      _starting = false;
    }
  }

  /// The devices being removed from here: their menus are gone until it ends.
  final _removing = ValueNotifier(const <String>{});

  /// Starting over as a new device, while it runs.
  final _startingOver = ValueNotifier(false);

  /// After this device was removed: new keys, then the list again.
  Future<void> _startOver() async {
    if (_startingOver.value) return;
    _startingOver.value = true;
    final l = L.of(context);
    try {
      await DeviceKeys.of(context).startOver();
      await _read();
    } catch (error, stacktrace) {
      if (mounted) snack(context, l.deviceStartOverFailed);
      widget.onError?.call(error, stacktrace: stacktrace);
    } finally {
      if (mounted) _startingOver.value = false;
    }
  }

  /// Asks once, then removes [device] for good, from the menu [anchor]
  /// opened under. One this device may not remove yet is offered greyed,
  /// saying when it may.
  Future<void> _remove(BuildContext anchor, CryptoDevice device) async {
    final l = L.of(context);
    final keys = DeviceKeys.of(context);
    final deviceId = device.id;
    final later = keys.removableAt(device);
    final picked = await showMenu<_DeviceAction>(
      context: anchor,
      position: menuUnder(anchor),
      items: [
        PopupMenuItem(
          key: AppKeys.deviceRemove(deviceId),
          value: .remove,
          enabled: later == null,
          child: switch (later) {
            null => Text(l.deviceRemove),
            final DateTime at => Column(
              crossAxisAlignment: .start,
              children: [
                Text(l.deviceRemove),
                Text(l.deviceRemovableFrom(_when(l, at)), style: Theme.of(context).textTheme.bodySmall),
              ],
            ),
          },
        ),
      ],
    );
    if (picked != .remove || !mounted) return;
    final sure = await confirmDestructive(
      context,
      title: l.deviceRemoveTitle(deviceName(l, deviceId)),
      body: l.deviceRemoveBody,
      confirm: l.deviceRemove,
      cancel: l.cancel,
      key: AppKeys.deviceRemoveConfirm,
    );
    if (!sure || !mounted || _removing.value.contains(deviceId)) return;
    _removing.value = {..._removing.value, deviceId};
    try {
      await keys.remove(deviceId);
    } on RemovalRefused catch (refused) {
      // the server's reasons, said as they are: none of them a failure here
      if (mounted) {
        snack(context, switch (refused) {
          RemovalRefused(reason: .tooNew, removableAt: final DateTime at) => l.deviceRemoveTooNew(_when(l, at)),
          RemovalRefused(reason: .tooNew) => l.deviceRemoveTooNewUnknown,
          RemovalRefused(reason: .notJoined) => l.deviceRemoveNotJoined,
          RemovalRefused(reason: .clock) => l.deviceRemoveClock,
        });
      }
    } catch (error, stacktrace) {
      if (mounted) snack(context, l.deviceRemoveFailed);
      widget.onError?.call(error, stacktrace: stacktrace);
    } finally {
      if (mounted) _removing.value = {..._removing.value}..remove(deviceId);
    }
  }

  /// A moment, in the reader's language: the day and the time.
  static String _when(L l, DateTime at) => DateFormat.MMMd(l.localeName).add_jm().format(at.toLocal());

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final keys = DeviceKeys.watch(context);
    final peer = switch (Auth.of(context).user?.id) {
      final String userId => keys.peer(userId),
      null => null,
    };

    return Scaffold(
      appBar: AppBar(
        title: Text(l.yourDevices),
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(56),
          child: LogoStripe(),
        ),
      ),
      body: LayoutBuilder(
        builder: (context, constraints) => ListView(
          padding: .fromLTRB(
            math.max(0, (constraints.maxWidth - _maxWidth) / 2),
            0,
            math.max(0, (constraints.maxWidth - _maxWidth) / 2),
            // over the whole app, nothing below it keeps clear of the edge
            MediaQuery.paddingOf(context).bottom,
          ),
          children: switch (keys.status) {
            // it holds nothing now, and lists nothing: only the way back
            .removed => [_RemovedHere(startingOver: _startingOver, onStartOver: _startOver)],
            .off || .local || .published || .failed || .waiting || .full => [
              ...switch (keys.status) {
                .waiting => [_Full(words: l.yourDevicesFull)],
                .full => [_Full(words: l.yourDevicesFullElsewhere)],
                .off || .local || .published || .failed || .removed => const <Widget>[],
              },
              Padding(
                padding: const .all(16),
                child: Text(l.yourDevicesExplainer),
              ),
              ...switch (peer) {
                final Peer peer => [
                  ..._rows(context, l, keys, peer),
                  ..._waiting(context, l, keys),
                  ..._removedLately(context, l, keys),
                ],
                null => [
                  ValueListenableBuilder(
                    valueListenable: _failed,
                    builder: (context, failed, _) {
                      return switch (failed) {
                        true => Align(
                          child: PrimaryButton.shrunk(onPressed: _read, child: Text(l.retry)),
                        ),
                        false => const LinearProgressIndicator(),
                      };
                    },
                  ),
                ],
              },
            ],
          },
        ),
      ),
    );
  }

  List<Widget> _rows(BuildContext context, L l, DeviceKeys keys, Peer peer) {
    final self = keys.deviceId;
    final ThemeData(:colorScheme, :textTheme, :platform) = Theme.of(context);
    // this device first, then the others newest first
    final devices = [...peer.devices]
      ..sort(
        (a, b) => switch ((a.id == self, b.id == self)) {
          (true, _) => -1,
          (_, true) => 1,
          _ => b.device.createdAt.compareTo(a.device.createdAt),
        },
      );
    // comparing a code travels through the queue, which needs this device's
    // keys on the server
    final canCompare = keys.status == .published;
    // the one device the app knows the shape of is the one it runs on: the
    // display's short edge, as the orientation lock reads it, never the window
    final here = switch ((FormFactorWatch.isPhone(View.of(context).display), platform)) {
      (true || null, _) => Icons.smartphone_rounded,
      (false, .iOS || .macOS) => Icons.tablet_mac_rounded,
      (false, .android || .fuchsia || .linux || .windows) => Icons.tablet_android_rounded,
    };
    return [
      for (final each in devices)
        switch (each.id == self) {
          // this device is never approved or removed from here
          true => _DeviceRow(
            key: AppKeys.deviceRow(each.id),
            leading: Icon(here),
            name: deviceName(l, each.id),
            detail: Column(
              crossAxisAlignment: .start,
              children: [
                Text(l.thisDevice, style: textTheme.labelMedium?.copyWith(color: colorScheme.primary)),
                Text(l.deviceAddedOn(_day(l, each.device.createdAt.toLocal()))),
              ],
            ),
          ),
          false => _DeviceRow(
            key: AppKeys.deviceRow(each.id),
            leading: const Icon(Icons.devices_other_rounded),
            name: deviceName(l, each.id),
            // approved: trusted from here, by a compared code or a vouch
            // from one that was, and on the server for the account's other
            // devices too; one whose vouch from here hasn't landed yet says
            // so, and the vouch is tried again on its own
            state: _Approval(
              key: AppKeys.deviceApproval(each.id),
              approval: switch ((each.trusted, keys.owesVouch(each.id))) {
                (true, false) => .everywhere,
                (true, true) => .hereOnly,
                (false, _) => .none,
              },
            ),
            detail: _dates(context, l, each.device),
            action: switch (canCompare && !each.trusted) {
              true => QuietButton(
                key: AppKeys.compareCodes(each.id),
                onPressed: () => _compare(each.id),
                child: Text(l.compareCodes),
              ),
              false => null,
            },
            menu: _menu(l, keys, each.device),
          ),
        },
    ];
  }

  /// When [device] was added and when it last reached the server, as one
  /// line that wraps where it has to. One not seen for two weeks carries a
  /// quiet mark before saying so.
  Widget _dates(BuildContext context, L l, CryptoDevice device) {
    final added = l.deviceAddedOn(_day(l, device.createdAt.toLocal()));
    return switch (_seen(l, device)) {
      null => Text(added),
      (:final words, stale: false) => Text('$added · $words'),
      (:final words, stale: true) => Text.rich(
        TextSpan(
          children: [
            TextSpan(text: '$added · '),
            WidgetSpan(
              alignment: .middle,
              child: Padding(
                padding: const .only(right: 4),
                child: Icon(
                  Icons.history_rounded,
                  key: AppKeys.deviceStale(device.id),
                  size: 14,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            TextSpan(text: words),
          ],
        ),
      ),
    };
  }

  /// [device]'s menu, while this device may sign a removal at all: the server
  /// knows it, in its place or waiting for one. Gone while [device] is on its
  /// way out.
  Widget? _menu(L l, DeviceKeys keys, CryptoDevice device) {
    final signs = switch (keys.status) {
      .published || .waiting => true,
      .off || .local || .failed || .full || .removed => false,
    };
    if (!signs) return null;
    return ValueListenableBuilder(
      valueListenable: _removing,
      builder: (context, removing, _) => switch (removing.contains(device.id)) {
        // on its way out: nothing more to ask of it
        true => const SizedBox.square(dimension: kMinInteractiveDimension),
        false => Builder(
          builder: (anchor) => IconButton(
            key: AppKeys.deviceMenu(device.id),
            tooltip: l.deviceOptions,
            icon: Icon(switch (Theme.of(context).platform) {
              .iOS || .macOS => Icons.more_horiz_rounded,
              _ => Icons.more_vert_rounded,
            }),
            onPressed: () => _remove(anchor, device),
          ),
        ),
      },
    );
  }

  /// The account's other devices waiting for a place (#750): nothing is sent
  /// to them, and they may be removed like the rest.
  List<Widget> _waiting(BuildContext context, L l, DeviceKeys keys) {
    final waiting = keys.waiting;
    if (waiting.isEmpty) return const [];
    return [
      _Heading(key: AppKeys.yourDevicesWaiting, words: l.yourDevicesWaiting),
      for (final each in waiting)
        _DeviceRow(
          key: AppKeys.waitingRow(each.id),
          leading: const Icon(Icons.hourglass_empty_rounded),
          name: deviceName(l, each.id),
          detail: Text(l.deviceWaitingSince(_day(l, each.createdAt.toLocal()))),
          menu: _menu(l, keys, each),
        ),
    ];
  }

  /// What the account removed in the last weeks (#750), newest first, by
  /// which device: one this device didn't remove stands out, since a removal
  /// nobody recognises means someone else has the password.
  List<Widget> _removedLately(BuildContext context, L l, DeviceKeys keys) {
    final removed = keys.removedLately;
    if (removed.isEmpty) return const [];
    final colorScheme = Theme.of(context).colorScheme;
    return [
      _Heading(key: AppKeys.yourDevicesRemovedLately, words: l.yourDevicesRemovedLately),
      for (final each in removed)
        _DeviceRow(
          key: AppKeys.removedRow(each.id),
          leading: switch (each.removedBy == keys.deviceId) {
            true => Icon(Icons.remove_circle_outline_rounded, color: colorScheme.onSurfaceVariant),
            false => Icon(
              Icons.warning_amber_rounded,
              color: colorScheme.error,
              semanticLabel: l.deviceRemovedElsewhere,
            ),
          },
          name: deviceName(l, each.id),
          detail: Text(switch ((each.removedBy, each.removedAt)) {
            (final String by, final DateTime at) when by == keys.deviceId => l.deviceRemovedByThis(
              _day(l, at.toLocal()),
            ),
            (final String by, final DateTime at) => l.deviceRemovedBy(deviceName(l, by), _day(l, at.toLocal())),
            (null, final DateTime at) => l.deviceRemovedOn(_day(l, at.toLocal())),
            (_, null) => l.deviceRemovedUnknown,
          }),
        ),
    ];
  }
}

/// From this width a row has room for its action beside its words; under it
/// (a phone), the action goes below them, so the name keeps the row's width
/// in every language and at large text. The row's own width, which is the
/// page's capped column on a tablet, never the window's.
const _actionBesideFrom = 560.0;

/// A device on the page: its glyph, its name with what [state] says of it,
/// a line or two of [detail], and what can be done with it.
class _DeviceRow extends StatelessWidget {
  final Widget leading;
  final String name;

  /// A mark beside the name.
  final Widget? state;
  final Widget detail;

  /// The row's one call to action: before [menu] on a wide row, under
  /// [detail] on a narrow one.
  final Widget? action;
  final Widget? menu;

  const new({
    super.key,
    required this.leading,
    required this.name,
    required this.detail,
    this.state,
    this.action,
    this.menu,
  });

  @override
  Widget build(BuildContext context) {
    final ThemeData(:colorScheme, :textTheme) = Theme.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final (beside, under) = switch (constraints.maxWidth >= _actionBesideFrom) {
          true => (action, null),
          false => (null, action),
        };
        return ListTile(
          // a menu's glyph sits 12 inside its button: ending at 4 keeps it
          // on the page's 16
          contentPadding: menu == null ? null : const .only(left: 16, right: 4),
          leading: leading,
          title: Row(
            spacing: 6,
            children: [
              Flexible(child: Text(name, style: textTheme.titleMedium)),
              ?state,
            ],
          ),
          subtitle: DefaultTextStyle.merge(
            style: textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
            child: Column(
              crossAxisAlignment: .start,
              children: [
                detail,
                if (under != null) Padding(padding: const .only(top: 8), child: under),
              ],
            ),
          ),
          trailing: switch ((beside, menu)) {
            (null, null) => null,
            (final beside, final menu) => Row(mainAxisSize: .min, children: [?beside, ?menu]),
          },
        );
      },
    );
  }
}

/// How far another device's approval has got.
enum _Approved { everywhere, hereOnly, none }

/// Whether a device is approved, as a mark beside its name that says so in
/// words when touched, and to a screen reader.
class _Approval extends StatelessWidget {
  final _Approved approval;

  const new({super.key, required this.approval});

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final (glyph, color, words) = switch (approval) {
      // settled, so quiet: the one mark with a colour is the one to act on
      .everywhere => (Icons.verified_user_outlined, colorScheme.onSurfaceVariant, l.deviceApproved),
      .hereOnly => (Icons.safety_check_outlined, colorScheme.onSurfaceVariant, l.deviceApprovedHereOnly),
      // the accent: it asks for a look, and nothing here has gone wrong
      .none => (Icons.gpp_maybe_outlined, colorScheme.tertiary, l.deviceNotApproved),
    };
    return Tooltip(
      message: words,
      // a touch has no hover, and a mark is not something to hold down
      triggerMode: .tap,
      // the glyph says it once, as its label
      excludeFromSemantics: true,
      child: Icon(glyph, size: 20, color: color, semanticLabel: words),
    );
  }
}

/// A day in the reader's language, without its year while that is this one.
String _day(L l, DateTime day) {
  final format = switch (day.year == DateTime.now().year) {
    true => DateFormat.MMMd(l.localeName),
    false => DateFormat.yMMMd(l.localeName),
  };
  return format.format(day);
}

/// A section's heading on the page.
class _Heading extends StatelessWidget {
  final String words;

  const new({super.key, required this.words});

  @override
  Widget build(BuildContext context) {
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    return Padding(
      padding: const .fromLTRB(16, 24, 16, 4),
      child: Semantics(
        header: true,
        child: Text(words, style: textTheme.titleSmall?.copyWith(color: colorScheme.primary)),
      ),
    );
  }
}

/// Two weeks unseen, a device may be one no longer used.
const _staleAfterDays = 14;

/// When [device] last reached the server, by day: today or yesterday (while
/// the reader's day is the server's UTC one), a date, and, once `stale`,
/// since when it hasn't. Null for one never seen.
({String words, bool stale})? _seen(L l, CryptoDevice device) {
  final on = device.lastSeenOn;
  if (on == null) return null;
  final here = DateTime.now();
  final now = here.toUtc();
  // both UTC days, as the server keeps them
  final days = DateTime.utc(now.year, now.month, now.day).difference(on).inDays;
  final date = _day(l, on);
  // "today" is the reader's day: said only while it is the server's too
  final sameDay = (here.year, here.month, here.day) == (now.year, now.month, now.day);
  return switch (days) {
    >= _staleAfterDays => (words: l.deviceNotSeenSince(date), stale: true),
    <= 0 when sameDay => (words: l.deviceSeenToday, stale: false),
    1 when sameDay => (words: l.deviceSeenYesterday, stale: false),
    _ => (words: l.deviceSeenOn(date), stale: false),
  };
}

/// This device was removed and forgot its keys (#750): said, with the one
/// way back, as a new device.
class _RemovedHere extends StatelessWidget {
  final ValueListenable<bool> startingOver;
  final VoidCallback onStartOver;

  const new({required this.startingOver, required this.onStartOver});

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    return Padding(
      key: AppKeys.yourDevicesRemoved,
      padding: const .all(16),
      child: Column(
        crossAxisAlignment: .start,
        spacing: 16,
        children: [
          Text(l.yourDevicesRemoved),
          ValueListenableBuilder(
            valueListenable: startingOver,
            builder: (context, starting, _) => switch (starting) {
              true => const LinearProgressIndicator(),
              false => PrimaryButton.shrunk(
                key: AppKeys.deviceStartOver,
                hitHeight: kMinInteractiveDimension,
                onPressed: onStartOver,
                child: Text(l.deviceStartOver),
              ),
            },
          ),
        ],
      ),
    );
  }
}

/// What a device's menu offers.
enum _DeviceAction { remove }

/// Said at the top while the account has no place for this device (#750):
/// what to do, here or on another device.
class _Full extends StatelessWidget {
  final String words;

  const new({required this.words});

  @override
  Widget build(BuildContext context) {
    final ThemeData(:colorScheme, :textTheme) = Theme.of(context);
    return Padding(
      key: AppKeys.yourDevicesFull,
      padding: const .fromLTRB(16, 16, 16, 0),
      child: Row(
        crossAxisAlignment: .start,
        spacing: 12,
        children: [
          Icon(Icons.info_outline_rounded, size: 20, color: colorScheme.error),
          Expanded(
            child: Text(words, style: textTheme.bodyMedium),
          ),
        ],
      ),
    );
  }
}
