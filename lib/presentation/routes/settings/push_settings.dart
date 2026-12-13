part of 'settings.dart';

/// What reaches the person by push (#554): every topic the server lists, how
/// often each comes, and the same per person they train with.
///
/// Drawn from the server's answer, so a kind of push this build has never
/// heard of still shows and changes: its name and description are the
/// server's words. Only the deliveries (instant, daily, off) and the group
/// headings are this build's copy; a delivery it has no word for is not
/// offered, and a topic it could not offer any choice for is left out rather
/// than shown dead.
///
/// The way here is the Settings row that otherwise opens the system's
/// notification settings, and only while the push client runs (a coaching
/// switch on, with an account). Off, that row is what it always was.
class PushSettingsPage extends StatefulWidget {
  const new({super.key});

  @override
  State<PushSettingsPage> createState() => _PushSettingsPageState();
}

class _PushSettingsPageState extends State<PushSettingsPage> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Pushes.of(context).load();
      // who the per-person answers are about: a coach's clients, a student's
      // coaches
      if (Coaching.of(context).status == .idle) Coaching.of(context).load();
      if (coachingSpaceOn(context)) Roster.of(context).load();
    });
  }

  @override
  Widget build(BuildContext context) {
    final L(:pushSettings, :pushSettingsLoadFailed, :retry) = L.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final pushes = Pushes.watch(context);
    final topics = pushes.topics.where(_offerable).toList();

    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: _impliesBack(context),
        title: Text(pushSettings),
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(56),
          child: LogoStripe(),
        ),
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          // a name over a choice of two or three: across a tablet pane the
          // choice ends up nowhere near the name it answers
          final width = math.min(constraints.maxWidth, readableWidth);
          return Align(
            alignment: .topCenter,
            child: _InkInset(
              inset: constraints.maxWidth - width,
              child: SizedBox(
                width: width,
                child: ListView(
                  padding: const .symmetric(vertical: 8),
                  children: [
                    const _SystemNotificationsRow(),
                    const SizedBox(height: 8),
                    ...switch ((pushes.status, topics)) {
                      (.idle || .loading, []) => [
                        const Padding(
                          padding: .all(24),
                          child: Center(child: CircularProgressIndicator.adaptive()),
                        ),
                      ],
                      (.failed, []) => [
                        Padding(
                          padding: const .symmetric(horizontal: 16, vertical: 24),
                          child: Column(
                            children: [
                              Text(
                                pushSettingsLoadFailed,
                                textAlign: .center,
                                style: textTheme.bodyMedium?.copyWith(color: colorScheme.onSurfaceVariant),
                              ),
                              const SizedBox(height: 8),
                              QuietButton(
                                onPressed: Pushes.of(context).load,
                                child: Text(retry),
                              ),
                            ],
                          ),
                        ),
                      ],
                      _ => [
                        for (final (index, group) in _grouped(topics).indexed) ...[
                          if (index > 0) const SizedBox(height: 16),
                          if (_groupTitle(L.of(context), group.$1) case final String title)
                            _Section(title: title, children: const []),
                          ...group.$2.map((topic) => _TopicTile(topic: topic)),
                        ],
                        const _People(),
                      ],
                    },
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  /// Topics in the server's order, gathered under their groups in the order
  /// each group first appears.
  static List<(String, List<PushSetting>)> _grouped(List<PushSetting> topics) {
    final groups = <String>{for (final topic in topics) topic.group};
    return [
      for (final group in groups) (group, topics.where((topic) => topic.group == group).toList()),
    ];
  }
}

/// A heading for a group this build has words for; none for one it hasn't,
/// whose topics still show, under the one before.
String? _groupTitle(L l, String group) {
  return switch (group) {
    'comments' => l.pushKindComments,
    'reactions' => l.pushKindReactions,
    'coaching' => l.pushKindCoaching,
    _ => null,
  };
}

/// A delivery as this build says it, or null for one it has no word for.
String? _deliveryLabel(L l, String delivery) {
  return switch (PushDelivery.of(delivery)) {
    .instant => l.pushDeliveryInstant,
    .daily => l.pushDeliveryDaily,
    .off => l.pushDeliveryOff,
    null => null,
  };
}

/// Whether a topic can be offered: two or more deliveries this build can name,
/// the current one among them.
bool _offerable(PushSetting topic) {
  final known = topic.options.where((each) => PushDelivery.of(each) != null);
  return known.length > 1 && known.contains(topic.delivery);
}

class _TopicTile extends StatelessWidget {
  final PushSetting topic;

  const new({required this.topic});

  static const _gap = 12.0;

  /// The least the name and description keep beside the switch.
  static const _wordsWidth = 140.0;

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final labels = {
      for (final option in topic.options)
        if (_deliveryLabel(l, option) case final String label) option: label,
    };
    final words = Column(
      crossAxisAlignment: .start,
      children: [
        Text(topic.name, style: textTheme.bodyLarge),
        Text(topic.description, style: textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant)),
      ],
    );
    void pick(String? delivery) {
      if (delivery != null) _change(context, () => Pushes.of(context).set(topic.topic, delivery));
    }

    return Padding(
      key: ValueKey('pushTopic-${topic.topic}'),
      padding: const .symmetric(horizontal: 16, vertical: 8),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final switcher = SettingSwitcher<String>(
            value: topic.delivery,
            onValueChanged: pick,
            children: labels.map((option, label) => MapEntry(option, Text(label))),
          );
          final wide = _switcherWidth(context, labels.values);
          // the floor grows with the text around it, not as a font of its size
          // would: Android leaves the largest sizes unscaled
          final floor = _wordsWidth * MediaQuery.textScalerOf(context).scale(14) / 14;
          return switch (constraints.maxWidth - wide) {
            // beside the words while they keep enough to read
            final left when left - _gap >= floor => Row(
              spacing: _gap,
              children: [
                Expanded(child: words),
                switcher,
              ],
            ),
            // else below them
            >= 0 => Column(
              crossAxisAlignment: .start,
              spacing: 8,
              children: [words, switcher],
            ),
            // more than a row holds: its value, and the choices in a menu
            _ => _DeliveryMenu(words: words, labels: labels, value: topic.delivery, onPicked: pick),
          };
        },
      ),
    );
  }

  /// What the switch takes at the most: on Apple's platforms every segment is
  /// as wide as the widest, elsewhere each is its own label's.
  static double _switcherWidth(BuildContext context, Iterable<String> labels) {
    final widths = labels.map((label) => lineWidth(context, label));
    return switch (Theme.of(context).platform) {
      .iOS || .macOS => (widths.fold(0.0, math.max) + 28) * labels.length,
      .android ||
      .fuchsia ||
      .linux ||
      .windows => widths.map((width) => math.max(48.0, width + 16) + 2).fold(0.0, (sum, width) => sum + width),
    };
  }
}

/// A topic whose deliveries don't fit a row as segments: the one chosen, and
/// a menu of them.
class _DeliveryMenu extends StatelessWidget {
  final Widget words;
  final Map<String, String> labels;
  final String value;
  final ValueChanged<String?> onPicked;

  const new({required this.words, required this.labels, required this.value, required this.onPicked});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: .start,
      children: [
        words,
        Builder(
          builder: (context) => InkWell(
            onTap: () async {
              onPicked(
                await showMenu<String>(
                  context: context,
                  position: menuOver(context, context.findRenderObject()! as RenderBox),
                  initialValue: value,
                  items: [
                    for (final MapEntry(:key, value: label) in labels.entries)
                      PopupMenuItem(value: key, child: Text(label)),
                  ],
                ),
              );
            },
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
              child: MenuValue(labels[value] ?? '', share: 1),
            ),
          ),
        ),
      ],
    );
  }
}

/// A change the server refused: put back by [Pushes], and said once.
Future<void> _change(BuildContext context, Future<void> Function() change) async {
  final messenger = ScaffoldMessenger.of(context);
  final failed = L.of(context).pushSettingFailed;
  try {
    await change();
  } catch (_) {
    messenger.snack(failed);
  }
}

/// Someone the person trains with, as a per-person choice needs them: the
/// connection, what to call them, and the person's own side of it.
typedef _Person = ({String id, String name, ConnectionRole role});

/// The person's own answers for the people they train with: a coach's clients
/// and a student's coaches, each opening what reaches them from that one
/// person. A topic is offered for someone only when the server lists the
/// person's side of that connection in its `perPersonAs` (heart-api#416), so
/// a coach is never offered the programs only a student receives. Someone with
/// no such topic is left out, and the section with them when nobody is left.
class const _People() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    // a name an invitation showed is kept there
    Preferences.watch(context);
    final coaches = <_Person>[
      for (final coach in Coaching.watch(context).coaches)
        if (coach.connectionId case final String id) (id: id, name: coachLabel(context, coach), role: coach.role),
    ];
    final clients = switch (coachingSpaceOn(context, listen: true)) {
      true => <_Person>[
        for (final client in Roster.watch(context).clients)
          (id: client.connectionId, name: clientLabel(l, client), role: .coach),
      ],
      false => const <_Person>[],
    };
    final topics = Pushes.watch(context).topics.where(_offerable).toList();
    final people = [
      for (final person in [...coaches, ...clients])
        if (_topicsFor(person, topics) case final offered when offered.isNotEmpty) (person: person, topics: offered),
    ];
    if (people.isEmpty) return const SizedBox.shrink();

    return Padding(
      padding: const .only(top: 16),
      child: _Section(
        title: l.pushPeople,
        children: [
          Padding(
            padding: const .symmetric(horizontal: 16),
            child: Text(l.pushPeopleBody, style: textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant)),
          ),
          for (final (:person, :topics) in people)
            ListTile(
              key: ValueKey('pushPerson-${person.id}'),
              title: Text(person.name),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => _open(context, person, topics),
            ),
        ],
      ),
    );
  }

  /// The topics that can be chosen for [person] alone, from their side of the
  /// connection. The server's words are lower case; a role is matched in any.
  static List<PushSetting> _topicsFor(_Person person, List<PushSetting> topics) {
    return topics.where((topic) => topic.perPersonAs.any((each) => each.toLowerCase() == person.role.name)).toList();
  }

  void _open(BuildContext context, _Person person, List<PushSetting> topics) {
    showBrandedDialog<void>(
      context,
      title: Text(person.name),
      content: _PersonTopics(connectionId: person.id, topics: topics),
      actions: [
        QuietButton(
          onPressed: () => Navigator.of(context, rootNavigator: true).pop(),
          child: Text(L.of(context).close),
        ),
      ],
    );
  }
}

/// Each topic that can be chosen for one person: the topic's own answer by
/// default, or one of its deliveries for them alone. Always below its name:
/// three segments leave it no room beside them in a dialog's width.
class _PersonTopics extends StatelessWidget {
  final String connectionId;
  final List<PushSetting> topics;

  const new({required this.connectionId, required this.topics});

  /// The switcher's value for "as for everyone": a delivery is never empty.
  static const _follow = '';

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final ThemeData(:textTheme) = Theme.of(context);
    final pushes = Pushes.watch(context);
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: .start,
        mainAxisSize: .min,
        children: [
          for (final topic in topics) ...[
            const SizedBox(height: 8),
            Text(topic.name, style: textTheme.bodyLarge),
            const SizedBox(height: 4),
            SettingSwitcher<String>(
              key: ValueKey('pushPersonTopic-${topic.topic}'),
              value: pushes.deliveryFor(topic.topic, connectionId) ?? _follow,
              onValueChanged: (picked) {
                if (picked == null) return;
                // "as for all" clears the person's own answer
                final delivery = switch (picked) {
                  _follow => null,
                  final picked => picked,
                };
                _change(context, () => Pushes.of(context).setFor(topic.topic, connectionId, delivery));
              },
              children: {
                _follow: Text(l.pushDeliveryFollow),
                for (final option in topic.options)
                  if (_deliveryLabel(l, option) case final String label) option: Text(label),
              },
            ),
          ],
        ],
      ),
    );
  }
}

/// The way to the system's own settings for the app's notifications: banners,
/// sounds, the lock screen. Its icon says whether they are allowed at all.
class const _SystemNotificationsRow() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final L(:pushSystemSettings, :pushSystemSettingsBody) = L.of(context);
    return FutureBuilder<bool>(
      future: hasNotificationsPermission(Theme.of(context).platform),
      builder: (context, snapshot) {
        return ListTile(
          leading: switch (snapshot.data ?? false) {
            true => const Icon(Icons.edit_notifications_rounded),
            false => const Icon(Icons.notifications_off_rounded),
          },
          title: Text(pushSystemSettings),
          subtitle: Text(pushSystemSettingsBody),
          onTap: openNotificationSettings,
        );
      },
    );
  }
}
