part of 'messages.dart';

/// What a conversation offers as a whole (#556): deleting it, reporting the
/// other person, and blocking them while a connection stands to block.
/// Absent until the thread is known.
class ThreadMenu extends StatelessWidget {
  final String connectionId;

  /// Once the conversation was deleted: what showed it has nothing left to
  /// show, and closes.
  final VoidCallback? onDeleted;

  const new({super.key, required this.connectionId, this.onDeleted});

  @override
  Widget build(BuildContext context) {
    final thread = Messages.watch(context).threadOf(connectionId);
    if (thread == null) return const SizedBox.shrink();
    return IconButton(
      key: AppKeys.threadMenu,
      tooltip: L.of(context).messagesOptions,
      icon: Icon(switch (Theme.of(context).platform) {
        .iOS || .macOS => Icons.more_horiz_rounded,
        _ => Icons.more_vert_rounded,
      }),
      onPressed: () => _open(context, thread),
    );
  }

  Future<void> _open(BuildContext context, Thread thread) async {
    final l = L.of(context);
    final connection = _connectionOf(context, connectionId);
    final picked = await showMenu<_ThreadAction>(
      context: context,
      position: menuUnder(context),
      items: [
        // the other person's devices, and comparing a code with one (#763):
        // only while this device's keys run
        if (thread.otherId != null && Provider.of<DeviceKeys?>(context, listen: false)?.status == .published)
          PopupMenuItem(
            key: AppKeys.threadDevices,
            value: .devices,
            child: _Item(icon: Icons.devices_rounded, label: l.messagesDevices),
          ),
        PopupMenuItem(
          key: AppKeys.threadDelete,
          value: .delete,
          child: _Item(icon: Icons.delete_outline_rounded, label: l.messagesDelete),
        ),
        PopupMenuItem(
          key: AppKeys.threadReport,
          value: .report,
          child: _Item(icon: Icons.flag_outlined, label: l.messagesReport),
        ),
        if (_blockable(connection))
          PopupMenuItem(
            key: AppKeys.threadBlock,
            value: .block,
            child: _Item(icon: Icons.block_rounded, label: l.messagesBlock),
          ),
        // where Block was, once it was used: only the one who blocked reads
        // the connection as blocked (#818)
        if (connection?.status == .blocked)
          PopupMenuItem(
            key: AppKeys.threadUnblock,
            value: .unblock,
            child: _Item(icon: Icons.lock_open_rounded, label: l.yourCoachUnblock),
          ),
      ],
    );
    if (!context.mounted) return;
    final name = threadName(context, thread, connectionId: connectionId);
    switch (picked) {
      case .devices:
        await showPersonDevices(context, thread, name: name);
      case .delete:
        if (await _delete(context, thread, name)) onDeleted?.call();
      case .report:
        await showReportSheet(context, thread, name: name);
      case .block:
        if (connection != null) await _block(context, connection, name);
      case .unblock:
        if (connection != null) await _unblock(context, connection, name);
      case null:
        break;
    }
  }

  /// Deleting takes every message from both people at once, so it is asked.
  /// Answers whether it went.
  static Future<bool> _delete(BuildContext context, Thread thread, String name) async {
    final l = L.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final messages = Messages.of(context);
    final sure = await confirmDestructive(
      context,
      title: l.messagesDeleteTitle,
      body: l.messagesDeleteBody(name),
      confirm: l.delete,
      cancel: l.cancel,
      key: AppKeys.threadDeleteConfirm,
    );
    if (!sure) return false;
    try {
      await messages.clear(thread.id);
      return true;
    } catch (_) {
      messenger.snack(l.messagesDeleteFailed);
      return false;
    }
  }

  static Future<void> _block(BuildContext context, Connection connection, String name) async {
    final l = L.of(context);
    final sure = await confirmDestructive(
      context,
      title: l.messagesBlockTitle(name),
      // a coach lifts it here or on Me; a client's list is in Settings
      body: switch (connection.role) {
        .coach => l.messagesBlockBodyCoach,
        .student || .peer => l.messagesBlockBody,
      },
      confirm: l.messagesBlock,
      cancel: l.cancel,
      key: AppKeys.threadBlockConfirm,
    );
    if (!sure || !context.mounted) return;
    await _blockNow(context, connection, name);
  }
}

/// What the conversation's menu offers.
enum _ThreadAction { devices, delete, report, block, unblock }

class _Item extends StatelessWidget {
  final IconData icon;
  final String label;

  const new({required this.icon, required this.label});

  @override
  Widget build(BuildContext context) {
    return Row(
      spacing: 12,
      children: [
        Icon(icon),
        Flexible(child: Text(label)),
      ],
    );
  }
}

/// The connection a conversation belongs to, as this device last read it.
Connection? _connectionOf(BuildContext context, String? connectionId, {bool listen = false}) {
  if (connectionId == null) return null;
  final coaching = listen ? Coaching.watch(context) : Coaching.of(context);
  return coaching.all.where((each) => each.connectionId == connectionId).firstOrNull;
}

/// A connection a block may be put on: one still standing, which it would
/// end, or one already ended, as a block just lifted leaves it. So a slip on
/// Unblock is taken back where it was made (#818).
bool _blockable(Connection? connection) {
  return switch (connection?.status) {
    .pending || .active || .paused || .severed => true,
    .declined || .blocked || null => false,
  };
}

/// A conversation that takes nothing more: its connection ended, or a block
/// stands between the two.
bool _ended(Connection? connection) {
  return switch (connection?.status) {
    .blocked || .severed || .declined => true,
    .pending || .active || .paused || null => false,
  };
}

Future<void> _blockNow(BuildContext context, Connection connection, String name) async {
  final l = L.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final coaching = Coaching.of(context);
  try {
    await coaching.block(connection);
    // over "You unblocked …", when this takes a slip back
    messenger
      ..hideCurrentSnackBar()
      ..snack(l.messagesBlocked(name));
  } catch (_) {
    messenger
      ..hideCurrentSnackBar()
      ..snack(l.messagesBlockFailed(name));
  }
}

/// Lifts the block from the conversation it was made in. Nothing is asked:
/// it takes nothing away, and Block is back in the menu's place if it was a
/// slip. Picked again while the first is on its way, it is the first.
Future<void> _unblock(BuildContext context, Connection connection, String name) async {
  final l = L.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final coaching = Coaching.of(context);
  final roster = Roster.of(context);
  if (coaching.lifting(connection.targetId)) return;
  try {
    await coaching.unblock(connection);
    // over "You blocked …", which would otherwise stand for its four seconds
    messenger
      ..hideCurrentSnackBar()
      ..snack(l.messagesUnblocked(name));
    // unblocked, a client is among the coach's former ones again
    unawaited(roster.reloadFormer());
  } catch (_) {
    messenger
      ..hideCurrentSnackBar()
      ..snack(l.messagesUnblockFailed(name));
  }
}

/// Reports the other person of [thread] (#556): why, with their messages
/// this device opened unless left out, and a block in the same breath.
/// [message] reports that one message rather than the recent ones.
Future<void> showReportSheet(BuildContext context, Thread thread, {required String name, Message? message}) {
  final messages = Messages.of(context);
  final theirs = switch (message) {
    final Message one => [one],
    // the most a report takes is far more than a reviewer reads
    null => [
      for (final each in messages.thread(thread.id).messages)
        if (!each.mine && each.opened is Opened) each,
    ].reversed.take(_reportedAtMost).toList().reversed.toList(),
  };
  final connection = _connectionOf(context, thread.connectionId);
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: dialogWidth),
    builder: (_) => _ReportSheet(
      thread: thread,
      name: name,
      theirs: theirs,
      one: message != null,
      connection: _blockable(connection) ? connection : null,
      messages: messages,
      coaching: Coaching.of(context),
      analytics: Analytics.of(context),
      messenger: ScaffoldMessenger.of(context),
    ),
  );
}

const _reportedAtMost = 20;

class _ReportSheet extends StatefulWidget {
  final Thread thread;
  final String name;
  final List<Message> theirs;

  /// One message picked out, rather than their recent ones.
  final bool one;

  /// The connection a block would end, when one stands.
  final Connection? connection;

  /// Passed in: the sheet is a route of its own.
  final Messages messages;
  final Coaching coaching;
  final Analytics analytics;
  final ScaffoldMessengerState messenger;

  const new({
    required this.thread,
    required this.name,
    required this.theirs,
    required this.one,
    this.connection,
    required this.messages,
    required this.coaching,
    required this.analytics,
    required this.messenger,
  });

  @override
  State<_ReportSheet> createState() => _ReportSheetState();
}

class _ReportSheetState extends State<_ReportSheet> {
  final _reason = ValueNotifier<ReportReason?>(null);
  final _include = ValueNotifier(true);
  final _block = ValueNotifier(false);
  final _sending = ValueNotifier(false);

  /// The last send failed: said here, since the sheet covers the page's
  /// snackbars.
  final _failed = ValueNotifier(false);

  @override
  void dispose() {
    _reason.dispose();
    _include.dispose();
    _block.dispose();
    _sending.dispose();
    _failed.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final reason = _reason.value;
    if (reason == null) return;
    final l = L.of(context);
    final route = ModalRoute.of(context);
    final _ReportSheet(:thread, :theirs, :connection, :messenger, :name) = widget;
    _sending.value = true;
    _failed.value = false;
    final int attached;
    try {
      attached = await widget.messages.report(thread, reason, messages: _include.value ? theirs : const []);
    } catch (_) {
      if (!mounted) {
        messenger.snack(l.reportFailed);
        return;
      }
      _sending.value = false;
      _failed.value = true;
      return;
    }
    // closed meanwhile by the person: popping now would close what is under it
    if (mounted) popIfCurrent(route);
    // a block that failed is no block
    var blocked = false;
    switch ((_block.value, connection)) {
      case (true, final Connection connection):
        try {
          await widget.coaching.block(connection);
          blocked = true;
          messenger.snack(l.reportSentBlocked(name));
        } catch (_) {
          messenger.snack(l.messagesBlockFailed(name));
        }
      case _:
        messenger.snack(l.reportSent);
    }
    // counted once the block, if one was asked for, is settled
    widget.analytics.personReported(reason: reason, withMessages: attached > 0, alsoBlocked: blocked);
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final _ReportSheet(:name, :theirs, :one, :connection) = widget;
    return SafeArea(
      child: SingleChildScrollView(
        key: AppKeys.reportSheet,
        padding: const .fromLTRB(16, 24, 16, 8),
        child: Column(
          mainAxisSize: .min,
          crossAxisAlignment: .stretch,
          spacing: 12,
          children: [
            Text(l.reportTitle(name), style: textTheme.titleMedium),
            Text(l.reportWhy, style: textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant)),
            ValueListenableBuilder(
              valueListenable: _reason,
              builder: (context, picked, _) => Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final reason in ReportReason.values)
                    ChoiceChip(
                      key: AppKeys.reportReason(reason.wire),
                      label: Text(_reasonLabel(l, reason)),
                      selected: picked == reason,
                      onSelected: (_) => _reason.value = reason,
                    ),
                ],
              ),
            ),
            if (theirs.isNotEmpty)
              ValueListenableBuilder(
                valueListenable: _include,
                builder: (context, include, _) => SwitchListTile(
                  key: AppKeys.reportInclude,
                  contentPadding: .zero,
                  title: Text(switch (one) {
                    true => l.reportIncludeThis,
                    false => l.reportIncludeRecent(theirs.length),
                  }),
                  subtitle: Text(l.reportIncludeBody),
                  value: include,
                  onChanged: (on) => _include.value = on,
                ),
              ),
            if (connection != null)
              ValueListenableBuilder(
                valueListenable: _block,
                builder: (context, block, _) => SwitchListTile(
                  key: AppKeys.reportBlock,
                  contentPadding: .zero,
                  title: Text(l.reportAlsoBlock(name)),
                  value: block,
                  onChanged: (on) => _block.value = on,
                ),
              ),
            ValueListenableBuilder(
              valueListenable: _failed,
              builder: (context, failed, _) => failed
                  ? Text(l.reportFailed, style: textTheme.bodyMedium?.copyWith(color: colorScheme.error))
                  : const SizedBox.shrink(),
            ),
            // sent once a reason is picked: until then there is nothing to send
            ListenableBuilder(
              listenable: Listenable.merge([_reason, _sending]),
              builder: (context, _) => Align(
                alignment: .centerRight,
                child: switch ((_reason.value, _sending.value)) {
                  (null, _) => const SizedBox(height: 48),
                  (_, true) => const SizedBox.square(
                    dimension: 48,
                    child: Center(child: CircularProgressIndicator.adaptive()),
                  ),
                  (_, false) => PrimaryButton.shrunk(
                    key: AppKeys.reportSend,
                    onPressed: _send,
                    child: Text(l.reportSend),
                  ),
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  static String _reasonLabel(L l, ReportReason reason) {
    return switch (reason) {
      .harassment => l.reportHarassment,
      .spam => l.reportSpam,
      .inappropriate => l.reportInappropriate,
      .unsafeAdvice => l.reportUnsafeAdvice,
      .other => l.reportOther,
    };
  }
}
