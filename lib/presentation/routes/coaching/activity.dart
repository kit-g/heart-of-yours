part of 'coaching.dart';

/// What every client did, newest first, as one stream (#559): workouts,
/// skipped sessions, and programs nearing their end. Older pages come as the
/// coach scrolls.
class _ActivityView extends StatefulWidget {
  const new();

  @override
  State<_ActivityView> createState() => _ActivityViewState();
}

class _ActivityViewState extends State<_ActivityView> with ReadsOnceOpen {
  @override
  void initState() {
    super.initState();
    // on a cold launch, once the token is in (#952)
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) readOnceOpen(() => unawaited(Roster.of(context).loadFeed()));
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final roster = Roster.watch(context);
    // a kind this build has no words for is left out, not shown as nothing
    final items = [
      for (final item in roster.feed)
        if (FeedKind.of(item) case final FeedKind kind) (item, kind),
    ];
    return switch ((roster.feedStatus, items)) {
      (.idle || .loading, []) => const Center(child: CircularProgressIndicator.adaptive()),
      (.failed, []) => _Empty(
        icon: Icons.cloud_off_rounded,
        title: l.coachingActivityFailed,
        action: QuietButton(onPressed: roster.loadFeed, child: Text(l.retry)),
      ),
      (_, []) => _Empty(icon: Icons.timeline_rounded, title: l.coachingNoActivity, body: l.coachingNoActivityBody),
      // a column of sentences, not as wide as the roster's table
      _ => Align(
        alignment: .topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: readableWidth),
          child: NotificationListener<ScrollNotification>(
            onNotification: (notification) {
              if (notification.metrics.extentAfter < 400) roster.moreFeed();
              return false;
            },
            child: RefreshIndicator.adaptive(
              onRefresh: roster.loadFeed,
              child: ListView(
                padding: const .only(bottom: 24),
                children: [
                  for (final (item, kind) in items) _FeedTile(item: item, kind: kind),
                  if (roster.feedHasMore)
                    const Padding(
                      padding: .all(16),
                      child: Center(child: CircularProgressIndicator.adaptive()),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    };
  }
}

class _FeedTile extends StatelessWidget {
  final CoachFeedItem item;
  final FeedKind kind;

  const new({required this.item, required this.kind});

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final client = Roster.watch(context).clients.where((each) => each.studentId == item.studentId).firstOrNull;
    // as the roster names them now, a name given since the feed was read
    // included (#753)
    final name = switch ((client, item.name?.trim())) {
      (final ClientSummary client, _) => clientName(l, client),
      (null, final String name) when name.isNotEmpty => name,
      _ => l.coachingClientUnnamed,
    };
    final title = switch (item.title?.trim()) {
      final String title when title.isNotEmpty => title,
      _ => null,
    };
    final at = item.at.toLocal();
    final opener = _ClientOpener.of(context);
    return ListTile(
      // a workout opens target beside done; a skip or an ending has nothing more to show
      onTap: switch ((kind, opener, client)) {
        (.workout, final opener?, final client?) => () => opener.onOpenWorkout(client.connectionId, item.id),
        _ => null,
      },
      leading: Avatar(remote: item.avatar, radius: 20),
      title: Text(switch ((kind, title)) {
        (.workout, final String title) => l.coachingFeedWorkout(name, title),
        (.workout, null) => l.coachingFeedWorkoutUntitled(name),
        (.skip, _) => l.coachingFeedSkip(name),
        (.ending, final String title) => l.coachingFeedEnding(name, title),
        (.ending, null) => l.coachingFeedEndingUntitled(name),
      }),
      subtitle: Text(DateFormat.MMMEd(l.localeName).add_jm().format(at)),
      // the sentence says what happened; the end of the row says only
      // whether it opens (#686)
      trailing: switch ((kind, client)) {
        (.workout, _?) => const Icon(Icons.chevron_right_rounded),
        _ => null,
      },
    );
  }
}
