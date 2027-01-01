part of 'profile.dart';

/// Body numbers' slot on the profile (#910).
///
/// Off, an empty sliver that reads nothing, and the profile is what it was
/// before. Asked once, here, at either moment that marks someone who tracks
/// their body: the health store holds a weighing, or a coach asked for
/// check-ins. An anonymous session is never asked: what it would log is
/// sealed under an account's keys.
class _BodySection extends StatelessWidget {
  final VoidCallback onOpen;

  const new({required this.onOpen});

  static const _feature = Feature.body;

  @override
  Widget build(BuildContext context) {
    final preferences = Preferences.watch(context);
    final auth = Auth.watch(context);
    final weighed = bodyWeighed(context);
    // a coach who set a schedule is the other moment it is offered at: read
    // for a client with a coach while Body can still be offered, or is on
    final coached = preferences.isOn(.yourCoach);
    final offerable = preferences.shouldOffer(.body) || preferences.isOn(.body);
    final asked = context.select<CheckIns, bool>((checkIns) => coached && checkIns.given.isNotEmpty);
    // read once a session, however often this builds: done once the server
    // was read; one that couldn't be is tried again when the app comes back
    final checkIns = CheckIns.of(context);
    if (auth.user != null &&
        !auth.isAnonymous &&
        DeviceKeys.of(context).supported &&
        coached &&
        offerable &&
        !checkIns.hasRead &&
        checkIns.status != .loading &&
        _offerRead[checkIns] != checkIns.session) {
      _offerRead[checkIns] = checkIns.session;
      scheduleMicrotask(() {
        if (context.mounted) unawaited(_readForOffer(checkIns, checkIns.session));
      });
    }

    final Widget? child = switch (preferences) {
      // sealing needs an account's keys, kept on this device
      _ when auth.user == null || auth.isAnonymous || !DeviceKeys.of(context).supported => null,
      _ when preferences.owesDeclineNotice(_feature) => FeatureDeclinedNotice(
        onDismiss: () => preferences.acknowledgeDeclineNotice(_feature),
      ),
      _ when preferences.isOn(_feature) => _BodyCard(onOpen: onOpen),
      _ when (weighed || asked) && preferences.shouldOffer(_feature) => FeatureOffer(
        key: AppKeys.bodyOffer,
        acceptKey: AppKeys.bodyAccept,
        declineKey: AppKeys.bodyDecline,
        icon: Feature.body.icon,
        title: asked ? L.of(context).bodyOfferCoachTitle : L.of(context).bodyOfferTitle,
        body: asked ? L.of(context).bodyOfferCoachBody : L.of(context).bodyOfferBody,
        onAnswer: (yes) {
          // the coaches' ask was the yes's reason: reminders of every schedule
          // it was about come with it, as the offer says
          final checkIns = CheckIns.of(context);
          final offered = asked ? [for (final each in checkIns.given) each.connectionId] : const <String>[];
          preferences.answerOffer(_feature, yes: yes);
          if (!yes) return;
          for (final connectionId in offered) {
            unawaited(_remind(checkIns, connectionId));
          }
        },
        onShown: () => preferences.markOffered(_feature),
      ),
      _ => null,
    };

    return SliverToBoxAdapter(
      child: switch (child) {
        null => const SizedBox.shrink(),
        final Widget child => LayoutBuilder(
          builder: (_, constraints) => Padding(
            padding: const .only(left: 16, right: 16, bottom: 8),
            child: Align(
              alignment: .centerLeft,
              child: SizedBox(width: tileWidth(constraints.maxWidth - 32), child: child),
            ),
          ),
        ),
      },
    );
  }
}

Future<void> _remind(CheckIns checkIns, String connectionId) async {
  try {
    await checkIns.setReminders(connectionId, on: true);
  } catch (error, stacktrace) {
    reportHealthFailure(error, stacktrace: stacktrace);
  }
}

/// The session each check-ins' read for the offer was started in: once a
/// session, however often Profile builds.
final _offerRead = Expando<int>('offer read');

/// Reads a coach's schedules for the offer: once, and again on each return to
/// the app until one gets through, for as long as [session] lasts.
Future<void> _readForOffer(CheckIns checkIns, int session) async {
  await checkIns.load();
  if (checkIns.hasRead || checkIns.session != session) return;
  late final AppLifecycleListener listener;
  listener = AppLifecycleListener(
    onResume: () {
      listener.dispose();
      if (checkIns.session == session) unawaited(_readForOffer(checkIns, session));
    },
  );
}

/// The weight as last logged, how it moved, and the way to every body number.
class _BodyCard extends StatefulWidget {
  final VoidCallback onOpen;

  const new({required this.onOpen});

  @override
  State<_BodyCard> createState() => _BodyCardState();
}

class _BodyCardState extends State<_BodyCard> {
  static const _weight = KnownField(.bodyWeight);

  @override
  void initState() {
    super.initState();
    scheduleMicrotask(() {
      if (!mounted) return;
      Body.of(context).load();
      if (Preferences.of(context).isOn(.yourCoach)) CheckIns.of(context).load();
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final body = Body.watch(context);
    final preferences = Preferences.watch(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final coached = preferences.isOn(.yourCoach);
    // what the card says of a check-in due, which compares: a rebuild only
    // when that changes, not with every news of check-ins
    final due = context.select<CheckIns, String?>(
      (checkIns) => switch (coached) {
        true => switch (checkIns.given.where((each) => each.openDue(clock.now()) != null).firstOrNull) {
          final CheckInRequest request => checkInStanding(l, request),
          null => null,
        },
        false => null,
      },
    );
    final latest = body.latest(_weight);
    final previous = body.previous(_weight);

    return Material(
      key: AppKeys.bodyCard,
      color: colorScheme.surfaceContainer,
      borderRadius: const .all(.circular(12)),
      clipBehavior: .antiAlias,
      child: InkWell(
        onTap: widget.onOpen,
        child: Padding(
          padding: const .symmetric(horizontal: 16, vertical: 12),
          child: Row(
            spacing: 12,
            children: [
              Icon(Feature.body.icon, color: colorScheme.onSurfaceVariant),
              Expanded(
                child: RedactedInCapture(
                  child: Column(
                    crossAxisAlignment: .start,
                    children: [
                      Text(l.body, style: textTheme.titleMedium),
                      Text(
                        switch ((latest, previous)) {
                          _ when due != null => due,
                          (final BodyValue latest, final BodyValue previous) => l.bodyChange(
                            _weight.number(previous.value, preferences, l),
                            _weight.format(latest.value, preferences, l),
                          ),
                          (final BodyValue latest, null) => _weight.format(latest.value, preferences, l),
                          (null, _) => l.bodyCardEmpty,
                        },
                        style: textTheme.bodyMedium?.copyWith(color: colorScheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
              ),
              const Icon(Icons.chevron_right_rounded),
            ],
          ),
        ),
      ),
    );
  }
}
