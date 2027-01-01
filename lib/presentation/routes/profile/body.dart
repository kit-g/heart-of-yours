part of 'profile.dart';

/// Body numbers' slot on the profile (#910).
///
/// Off, an empty sliver that reads nothing, and the profile is what it was
/// before. Asked once, here, at the one moment that marks someone who tracks
/// their body: the health store holds a weighing. An anonymous session is
/// never asked: what it would log is sealed under an account's keys.
class _BodySection extends StatelessWidget {
  final VoidCallback onOpen;

  const new({required this.onOpen});

  static const _feature = Feature.body;

  @override
  Widget build(BuildContext context) {
    final preferences = Preferences.watch(context);
    final auth = Auth.watch(context);
    final weighed = bodyWeighed(context);

    final Widget? child = switch (preferences) {
      // sealing needs an account's keys, kept on this device
      _ when auth.user == null || auth.isAnonymous || !DeviceKeys.of(context).supported => null,
      _ when preferences.owesDeclineNotice(_feature) => FeatureDeclinedNotice(
        onDismiss: () => preferences.acknowledgeDeclineNotice(_feature),
      ),
      _ when preferences.isOn(_feature) => _BodyCard(onOpen: onOpen),
      _ when weighed && preferences.shouldOffer(_feature) => FeatureOffer(
        key: AppKeys.bodyOffer,
        acceptKey: AppKeys.bodyAccept,
        declineKey: AppKeys.bodyDecline,
        icon: Feature.body.icon,
        title: L.of(context).bodyOfferTitle,
        body: L.of(context).bodyOfferBody,
        onAnswer: (yes) => preferences.answerOffer(_feature, yes: yes),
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
      if (mounted) Body.of(context).load();
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final body = Body.watch(context);
    final preferences = Preferences.watch(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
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
