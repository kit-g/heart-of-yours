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
    _recoveryUnread.dispose();
    _recovering.dispose();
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
    unawaited(_readRecovery());
    try {
      await keys.devicesOf(userId);
    } catch (_) {
      // offline, or keys not running yet: the page offers to read again
      if (mounted) _failed.value = true;
    }
  }

  /// Whether the account keeps a recovery key couldn't be read (#764).
  final _recoveryUnread = ValueNotifier(false);

  /// A step of the recovery key's is on its way: its row offers nothing.
  final _recovering = ValueNotifier(false);

  Future<void> _readRecovery() async {
    _recoveryUnread.value = false;
    try {
      await DeviceKeys.of(context).readRecovery();
    } on RecoveryRefused {
      if (mounted) _recoveryUnread.value = true;
    }
  }

  /// Runs [step], one at a time.
  Future<void> _recover(Future<void> Function() step) async {
    if (_recovering.value) return;
    _recovering.value = true;
    try {
      await step();
    } finally {
      if (mounted) _recovering.value = false;
    }
  }

  Future<void> _enterRecoveryKey() {
    return _recover(() async {
      final l = L.of(context);
      final opened = await showRecoveryKeyEntry(context, onError: widget.onError);
      if (opened && mounted) snack(context, l.recoveryKeyRestored);
    });
  }

  Future<void> _replaceRecoveryKey() {
    return _recover(() async {
      final l = L.of(context);
      final sure = await confirmDestructive(
        context,
        title: l.recoveryKeyReplaceTitle,
        body: l.recoveryKeyReplaceBody,
        confirm: l.recoveryKeyReplace,
        cancel: l.cancel,
        key: AppKeys.recoveryConfirm,
      );
      if (sure && mounted) await makeRecoveryKey(context, replace: true, onError: widget.onError);
    });
  }

  Future<void> _turnOffRecovery() {
    return _recover(() async {
      final l = L.of(context);
      final keys = DeviceKeys.of(context);
      final sure = await confirmDestructive(
        context,
        title: l.recoveryKeyTurnOffTitle,
        body: l.recoveryKeyTurnOffBody,
        confirm: l.recoveryKeyTurnOff,
        cancel: l.cancel,
        key: AppKeys.recoveryConfirm,
      );
      if (!sure) return;
      try {
        await keys.turnOffRecovery();
      } on RecoveryRefused catch (refused) {
        if (mounted) snack(context, recoveryFailureWords(l, refused.reason));
      }
    });
  }

  Future<void> _recoveryMenu(BuildContext anchor) async {
    final l = L.of(context);
    final picked = await showMenu<_RecoveryAction>(
      context: anchor,
      position: menuUnder(anchor),
      items: [
        PopupMenuItem(key: AppKeys.recoveryReplace, value: .replace, child: Text(l.recoveryKeyReplace)),
        PopupMenuItem(key: AppKeys.recoveryTurnOff, value: .turnOff, child: Text(l.recoveryKeyTurnOff)),
      ],
    );
    if (!mounted) return;
    await switch (picked) {
      .replace => _replaceRecoveryKey(),
      .turnOff => _turnOffRecovery(),
      null => Future<void>.value(),
    };
  }

  /// The recovery key (#764), under the devices: how it stands, the one
  /// thing to do about it, and the rest in a menu. Nothing until it is
  /// known, and only while this device can ask the server.
  List<Widget> _recoveryRow(BuildContext context, L l, DeviceKeys keys) {
    if (keys.status != .published) return const [];
    return [
      ListenableBuilder(
        listenable: Listenable.merge([_recoveryUnread, _recovering]),
        builder: (context, _) {
          final busy = _recovering.value;
          final status = keys.recovery;
          final (String? words, _RowAction? action) = switch (status) {
            .unknown when _recoveryUnread.value => (
              l.recoveryKeyUnread,
              (key: AppKeys.recoveryAction, label: l.retry, onPressed: _readRecovery),
            ),
            .unknown => (null, null),
            .off => (
              l.recoveryKeyOff,
              (
                key: AppKeys.recoveryAction,
                label: l.recoveryKeySetUp,
                onPressed: () => _recover(() => makeRecoveryKey(context, replace: false, onError: widget.onError)),
              ),
            ),
            .on => (l.recoveryKeyOn, null),
            .exposed => (
              l.recoveryKeyExposed,
              (key: AppKeys.recoveryAction, label: l.recoveryKeyReplace, onPressed: _replaceRecoveryKey),
            ),
            .elsewhere => (
              l.recoveryKeyElsewhere,
              (key: AppKeys.recoveryAction, label: l.recoveryKeyEnter, onPressed: _enterRecoveryKey),
            ),
            // nothing to do about it here but update the app
            .newer => (l.recoveryKeyNewer, null),
          };
          if (words == null) return const SizedBox.shrink();
          final hasMenu = switch (status) {
            .on || .exposed || .elsewhere => !busy,
            .off || .unknown || .newer => false,
          };
          return Column(
            crossAxisAlignment: .stretch,
            children: [
              const Padding(padding: .only(top: 16), child: Divider(height: 1)),
              _DeviceRow(
                key: AppKeys.recoveryRow,
                leading: const Icon(Icons.key_rounded),
                name: l.recoveryKey,
                detail: Text(words),
                action: busy ? null : action,
                menu: switch (hasMenu) {
                  true => Builder(
                    builder: (anchor) => IconButton(
                      key: AppKeys.recoveryMenu,
                      tooltip: l.recoveryKeyOptions,
                      icon: Icon(switch (Theme.of(context).platform) {
                        .iOS || .macOS => Icons.more_horiz_rounded,
                        _ => Icons.more_vert_rounded,
                      }),
                      onPressed: () => _recoveryMenu(anchor),
                    ),
                  ),
                  false => null,
                },
              ),
            ],
          );
        },
      ),
    ];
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
      title: l.deviceRemoveTitle(deviceName(l, deviceId, kind: device.kind)),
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
                  ..._recoveryRow(context, l, keys),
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
    // a device says its kind as it joins, so one from before that (#785)
    // has none. The one the app runs on it can still tell: the display's
    // short edge, as the orientation lock reads it, never the window
    final here = FormFactorWatch.kind(View.of(context), platform);
    return [
      for (final each in devices)
        switch (each.id == self) {
          // this device is never approved or removed from here
          true => _DeviceRow(
            key: AppKeys.deviceRow(each.id),
            leading: Icon(deviceIcon(each.device.kind ?? here)),
            name: deviceName(l, each.id, kind: each.device.kind ?? here),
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
            leading: Icon(deviceIcon(each.device.kind)),
            name: deviceName(l, each.id, kind: each.device.kind),
            // approved: trusted from here, by a compared code or a vouch
            // from one that was, and on the server for the account's other
            // devices too; one whose vouch from here hasn't landed yet says
            // so, and the vouch is tried again on its own
            approval: (
              key: AppKeys.deviceApproval(each.id),
              state: switch ((each.trusted, keys.owesVouch(each.id))) {
                (true, false) => .everywhere,
                (true, true) => .hereOnly,
                (false, _) => .none,
              },
            ),
            detail: _dates(context, l, each.device),
            action: switch (canCompare && !each.trusted) {
              true => (
                key: AppKeys.compareCodes(each.id),
                label: l.compareCodes,
                onPressed: () => _compare(each.id),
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
  /// quiet mark before saying so, which never ends a line alone.
  Widget _dates(BuildContext context, L l, CryptoDevice device) {
    final added = l.deviceAddedOn(_day(l, device.createdAt.toLocal()));
    return switch (_seen(l, device)) {
      null => Text(added),
      (:final words, stale: false) => Text('$added · $words'),
      (:final words, stale: true) => Text.rich(
        key: AppKeys.deviceStale(device.id),
        TextSpan(
          children: [
            TextSpan(text: '$added · '),
            // the mark as a glyph of the line, tied to the words it marks by
            // a no-break space: an icon set in as a widget could end a line
            // alone, which no joiner after it prevents
            TextSpan(
              text: String.fromCharCode(_staleMark.codePoint),
              style: TextStyle(fontFamily: _staleMark.fontFamily, package: _staleMark.fontPackage),
              semanticsLabel: '',
            ),
            TextSpan(text: '\u00A0$words'),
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
          // its kind when it said one: the heading and the line under the
          // name say it waits
          leading: Icon(switch (each.kind) {
            final DeviceKind kind => deviceIcon(kind),
            null => Icons.hourglass_empty_rounded,
          }),
          name: deviceName(l, each.id, kind: each.kind),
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
          name: deviceName(l, each.id, kind: each.kind),
          detail: Text(switch ((each.removedBy, each.removedAt)) {
            (final String by, final DateTime at) when by == keys.deviceId => l.deviceRemovedByThis(
              _day(l, at.toLocal()),
            ),
            (final String by, final DateTime at) => l.deviceRemovedBy(
              deviceName(l, by, kind: keys.kindOf(by)),
              _day(l, at.toLocal()),
            ),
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

/// What a row with its action beside its words spends on everything but
/// the name and the action's label: its start inset and glyph (16 + 24 +
/// 16), the mark after the name (6 + 20), the gap before the trailing side
/// (16), the button's own inset (8 + 8), and the menu ending at 4 (48 + 4).
const _besideChrome = 166.0;

/// A row's call to action, by its words: the row has to measure them.
typedef _RowAction = ({Key key, String label, VoidCallback onPressed});

/// The mark that a device hasn't been seen lately.
const _staleMark = Icons.history_rounded;

/// A device on the page: its glyph, its name with the mark of its [approval],
/// a line or two of [detail], and what can be done with it.
class _DeviceRow extends StatefulWidget {
  final Widget leading;
  final String name;

  /// How far its approval has got, as a mark beside the name.
  final ({Key key, _Approved state})? approval;
  final Widget detail;

  /// The row's one call to action: before [menu] on a row with room for it,
  /// under [detail] on one without.
  final _RowAction? action;
  final Widget? menu;

  const new({
    super.key,
    required this.leading,
    required this.name,
    required this.detail,
    this.approval,
    this.action,
    this.menu,
  });

  @override
  State<_DeviceRow> createState() => _DeviceRowState();
}

class _DeviceRowState extends State<_DeviceRow> {
  /// What the mark of approval means, said when the row is touched.
  final _meaning = GlobalKey<TooltipState>();

  /// A sentence, in the longest of them: long enough to read. A tooltip
  /// shown by hand stays until told to go.
  static const _readingTime = Duration(seconds: 5);
  Timer? _said;

  void _say() {
    _meaning.currentState?.ensureTooltipVisible();
    _said?.cancel();
    _said = Timer(_readingTime, Tooltip.dismissAllToolTips);
  }

  @override
  void dispose() {
    _said?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final _DeviceRow(:leading, :name, :approval, :detail, :action, :menu) = widget;
    final ThemeData(:colorScheme, :textTheme) = Theme.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final (beside, under) = switch (action) {
          (:final key, :final label, :final onPressed) => () {
            final button = QuietButton(key: key, onPressed: onPressed, child: Text(label));
            // beside only while the name still has its line, at the reader's
            // text size: at large text the trailing side clipped the button
            // and left the name a sliver of the row
            final words = lineWidth(context, name, style: textTheme.titleMedium) + lineWidth(context, label);
            final fits = width >= _actionBesideFrom && words <= width - _besideChrome;
            return fits ? (button, null) : (null, button);
          }(),
          null => (null, null),
        };
        return ListTile(
          contentPadding: switch (menu) {
            // a menu's glyph sits 12 inside its button: ending at 4 keeps it
            // on the page's 16
            _? => const .only(left: 16, right: 4),
            null => null,
          },
          leading: leading,
          // the row is the mark's target: a 48pt box around a 20pt glyph
          // set the name a line apart from its dates, and the row read as
          // loose parts, not one tile
          onTap: switch (approval) {
            _? => _say,
            null => null,
          },
          title: switch (approval) {
            (:final key, :final state) => Align(
              alignment: AlignmentDirectional.centerStart,
              heightFactor: 1,
              child: _Approval(
                key: key,
                meaning: _meaning,
                approval: state,
                name: name,
              ),
            ),
            null => Text(name, style: textTheme.titleMedium),
          },
          subtitle: DefaultTextStyle.merge(
            style: textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
            child: Column(
              crossAxisAlignment: .start,
              children: [
                detail,
                // its button draws 8 inside the band that takes its taps: that
                // is the gap, and more would set it adrift from its row
                ?under,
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

/// A device's [name] with whether it is approved: a mark after it that
/// says so in words to a screen reader, and to a touch on the name or the
/// mark. The two answer together because a 20pt glyph is no target, and a
/// target of its own beside the name would take the name's width on a phone.
class _Approval extends StatelessWidget {
  final _Approved approval;
  final String name;

  /// Shows what the mark means, for the row to call: the row is its target.
  final GlobalKey<TooltipState> meaning;

  const new({super.key, required this.approval, required this.name, required this.meaning});

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final (glyph, color, words) = switch (approval) {
      // settled, so quiet: the one mark with a colour is the one to act on
      .everywhere => (Icons.verified_user_outlined, colorScheme.onSurfaceVariant, l.deviceApproved),
      // on its way to the rest: no shield yet, so it is not taken for one
      .hereOnly => (Icons.cloud_sync_outlined, colorScheme.onSurfaceVariant, l.deviceApprovedHereOnly),
      // the accent: it asks for a look, and nothing here has gone wrong
      .none => (Icons.gpp_maybe_outlined, colorScheme.tertiary, l.deviceNotApproved),
    };
    return Tooltip(
      key: meaning,
      message: words,
      // shown by the row, which is a full target where the glyph is not
      triggerMode: .manual,
      // the glyph says it once, as its label
      excludeFromSemantics: true,
      // the mark as a glyph of the name's last line, tied to its last word:
      // a name that wraps keeps its mark at its end, not adrift beside it
      child: Text.rich(
        TextSpan(
          text: name,
          children: [
            const TextSpan(text: '\u00A0'),
            TextSpan(
              text: String.fromCharCode(glyph.codePoint),
              style: TextStyle(
                fontFamily: glyph.fontFamily,
                package: glyph.fontPackage,
                // the name's weight is not the glyph's
                fontWeight: .normal,
                color: color,
              ),
              semanticsLabel: words,
            ),
          ],
        ),
        style: Theme.of(context).textTheme.titleMedium,
      ),
    );
  }
}

/// A day in the reader's language, without its year while that is this one.
String _day(L l, DateTime day) {
  final format = switch (day.year == clock.now().year) {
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

/// When [device] last reached the server, by day: today, yesterday, a date,
/// and, once `stale`, since when it hasn't. Null for one never seen.
///
/// The server keeps a UTC day and the reader lives in a local one, so the
/// days are counted from whichever of the two dates is the earlier now. West
/// of UTC in the evening the server is a day ahead, and a device seen "on
/// the 28th" was seen today, the 27th, not on a date still to come; east of
/// it in the morning the server's today is the reader's yesterday, and a
/// device seen a minute ago was not seen yesterday.
({String words, bool stale})? _seen(L l, CryptoDevice device) {
  final on = device.lastSeenOn;
  if (on == null) return null;
  final here = clock.now();
  final there = here.toUtc();
  final local = DateTime.utc(here.year, here.month, here.day);
  final server = DateTime.utc(there.year, there.month, there.day);
  final days = (local.isBefore(server) ? local : server).difference(on).inDays;
  final date = _day(l, on);
  return switch (days) {
    >= _staleAfterDays => (words: l.deviceNotSeenSince(date), stale: true),
    <= 0 => (words: l.deviceSeenToday, stale: false),
    1 => (words: l.deviceSeenYesterday, stale: false),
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

/// What the recovery key's menu offers (#764).
enum _RecoveryAction { replace, turnOff }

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
