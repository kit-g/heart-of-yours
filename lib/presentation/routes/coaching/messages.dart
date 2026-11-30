part of 'coaching.dart';

/// The Messages tab (#556): one conversation per client, last arrival first.
/// On a wide pane the open conversation sits beside the list; on a narrow
/// one it is a page of its own ([onOpen]).
class CoachMessagesPage extends StatefulWidget {
  final VoidCallback onYourTraining;
  final ValueChanged<String> onOpen;

  /// Opens a client's workout a message is about.
  final void Function(String connectionId, String workoutId)? onOpenWorkout;

  /// Opens a workout of the coach's own a message is about: one their own
  /// coach wrote about.
  final ValueChanged<String>? onOpenOwnWorkout;

  const new({
    super.key,
    required this.onYourTraining,
    required this.onOpen,
    this.onOpenWorkout,
    this.onOpenOwnWorkout,
  });

  @override
  State<CoachMessagesPage> createState() => _CoachMessagesPageState();
}

class _CoachMessagesPageState extends State<CoachMessagesPage> {
  /// The conversation open beside the list, by its connection.
  final _open = ValueNotifier<String?>(null);

  /// Wide enough for the list and a conversation side by side.
  static const _besideWidth = 600.0;
  static const _listWidth = 320.0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Messages.of(context).load();
    });
  }

  @override
  void dispose() {
    _open.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    return _CoachingPage(
      title: l.coachingMessages,
      onYourTraining: widget.onYourTraining,
      maxWidth: .infinity,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final beside = constraints.maxWidth >= _besideWidth;
          return ValueListenableBuilder(
            valueListenable: _open,
            builder: (context, picked, _) {
              // one deleted, here or anywhere else, leaves the pane as it
              // leaves the list
              final messages = Messages.watch(context);
              final open = switch (picked) {
                final String id when messages.threads.any((each) => each.connectionId == id && _listed(each)) => id,
                _ => null,
              };
              final inbox = _Inbox(
                selected: switch (beside) {
                  true => open,
                  false => null,
                },
                onOpen: (id) => switch (beside) {
                  true => _open.value = id,
                  false => widget.onOpen(id),
                },
              );
              if (!beside) {
                return Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: readableWidth),
                    child: inbox,
                  ),
                );
              }
              return Row(
                crossAxisAlignment: .stretch,
                children: [
                  SizedBox(width: _listWidth, child: inbox),
                  const VerticalDivider(width: 1),
                  Expanded(
                    child: switch (open) {
                      final String id => Align(
                        alignment: .topCenter,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: threadWidth),
                          child: Column(
                            crossAxisAlignment: .stretch,
                            children: [
                              _ThreadHeader(connectionId: id),
                              Expanded(
                                child: ThreadView(
                                  key: ValueKey(id),
                                  connectionId: id,
                                  onOpenWorkout: (
                                    client: switch (widget.onOpenWorkout) {
                                      final open? => (workoutId) => open(id, workoutId),
                                      null => null,
                                    },
                                    own: widget.onOpenOwnWorkout,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      null => _Empty(icon: Icons.forum_outlined, title: l.messagesPick),
                    },
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}

/// Whether the inbox lists [thread]: one under a connection, and not one
/// emptied by a deletion, either person's, which is gone until someone writes
/// in it again. One never written in stays: it is where the first is written.
bool _listed(Thread thread) {
  return thread.connectionId != null && !(thread.lastAt == null && thread.clearedAt != null);
}

/// Who the conversation beside the inbox is with, and what can be done to
/// it: what a page of its own says in its app bar.
class _ThreadHeader extends StatelessWidget {
  final String connectionId;

  const new({required this.connectionId});

  @override
  Widget build(BuildContext context) {
    final thread = Messages.watch(context).threadOf(connectionId);
    return Padding(
      padding: const .fromLTRB(16, 4, 4, 0),
      child: Row(
        children: [
          Expanded(
            child: Text(
              threadName(context, thread, connectionId: connectionId, listen: true),
              maxLines: 1,
              overflow: .ellipsis,
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          ThreadMenu(connectionId: connectionId),
        ],
      ),
    );
  }
}

class _Inbox extends StatelessWidget {
  final String? selected;
  final ValueChanged<String> onOpen;

  const new({required this.selected, required this.onOpen});

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final messages = Messages.watch(context);
    final threads = messages.threads.where(_listed).toList();
    if (threads.isEmpty) {
      return switch (messages.status) {
        .idle || .loading => const Center(child: CircularProgressIndicator.adaptive()),
        .failed => _Empty(
          icon: Icons.cloud_off_rounded,
          title: l.messagesFailed,
          action: QuietButton(onPressed: messages.load, child: Text(l.retry)),
        ),
        .loaded => _Empty(icon: Icons.forum_outlined, title: l.coachingNoMessages, body: l.coachingNoMessagesBody),
      };
    }
    return RefreshIndicator.adaptive(
      onRefresh: messages.load,
      child: ListView.builder(
        itemCount: threads.length,
        itemBuilder: (context, index) => _InboxRow(
          thread: threads[index],
          selected: threads[index].connectionId == selected,
          onOpen: onOpen,
        ),
      ),
    );
  }
}

class _InboxRow extends StatelessWidget {
  final Thread thread;
  final bool selected;
  final ValueChanged<String> onOpen;

  const new({required this.thread, required this.selected, required this.onOpen});

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final locale = Localizations.localeOf(context).toString();
    final last = switch (thread.lastAt?.toLocal()) {
      final DateTime at when DateUtils.isSameDay(at, clock.now()) => DateFormat.jm(locale).format(at),
      final DateTime at => DateFormat.MMMd(locale).format(at),
      null => null,
    };
    return ListTile(
      key: AppKeys.inboxThread(thread.id),
      selected: selected,
      leading: Avatar(remote: thread.otherAvatar, radius: 20),
      title: Text(
        threadName(context, thread, listen: true),
        maxLines: 1,
        overflow: .ellipsis,
        style: switch (thread.unread > 0) {
          true => textTheme.bodyLarge?.copyWith(fontWeight: .w600),
          false => null,
        },
      ),
      subtitle: switch (last) {
        final String last => Text(last),
        null => null,
      },
      trailing: switch (thread.unread) {
        0 => null,
        final int count => Badge(
          label: Text('$count', semanticsLabel: l.messagesUnread(count)),
          backgroundColor: colorScheme.primary,
          textColor: colorScheme.onPrimary,
        ),
      },
      onTap: () => onOpen(thread.connectionId!),
    );
  }
}
