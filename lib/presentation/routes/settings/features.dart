part of 'settings.dart';

/// The opt-in features (#138, `docs/opt-in.md`), on a page of their own
/// (#226): every feature after 1.9.0 lands here, each with its parts and
/// notes, which a section of Settings would soon not hold. One switch each,
/// always live, both ways. The switch is the answer — turning a feature on
/// here does not ask again, and turning it off takes it out of the app on the
/// spot.
class FeaturesPage extends StatefulWidget {
  /// The feature to open at (#239), from a What's new note or a link from
  /// outside the app: its row is scrolled to and lit up for a moment. Opening
  /// here changes nothing — the switch is still the answer.
  final Feature? focus;

  /// What sent the user to [focus]; meaningless without one.
  final FeatureLinkSource source;

  /// To the coaches themselves (#819), which Your coach's switch leads to
  /// and does not hold.
  final VoidCallback onPeople;

  const new({super.key, required this.onPeople, this.focus, this.source = .link});

  @override
  State<FeaturesPage> createState() => _FeaturesPageState();
}

/// Where a feature shows in the app, which is how the page groups its
/// switches (#819): a person scans for the place, not for the release.
enum _FeatureGroup {
  workout,
  profile,
  navigation,
  people;

  factory of(Feature feature) {
    return switch (feature) {
      .watchApp ||
      .rpe ||
      .keepAwake ||
      .setStopwatch ||
      .pauseWorkout ||
      .plateCalculator ||
      .warmups ||
      .defaultRest ||
      .liveRecords ||
      .setSides => workout,
      .muscleMap || .recaps || .copyForAi || .weeklySets || .entryReview || .pastWorkouts || .body => profile,
      .shortcuts ||
      .programs ||
      .dayPlans ||
      .notToday ||
      .sampleTemplates ||
      .exercisesTab ||
      .previousInTemplate => navigation,
      .coachPeople || .yourCoach => people,
    };
  }

  String title(L l) {
    return switch (this) {
      workout => l.featuresGroupWorkout,
      profile => l.featuresGroupProfile,
      navigation => l.featuresGroupNavigation,
      people => l.featuresGroupPeople,
    };
  }

  /// On a chip, where four of them share a phone's width.
  String short(L l) {
    return switch (this) {
      workout => l.featuresGroupWorkoutShort,
      profile => l.featuresGroupProfileShort,
      navigation => l.featuresGroupNavigationShort,
      people => l.people,
    };
  }

  IconData get icon {
    return switch (this) {
      workout => Icons.fitness_center_rounded,
      profile => Icons.person_outline_rounded,
      navigation => Icons.tab_rounded,
      people => Icons.group_outlined,
    };
  }
}

/// The least a page is wide before its sections and their switches sit side
/// by side: the section list, and a pane of switches no narrower than a
/// phone's page.
const _twoPanes = _sectionsWidth + 1 + 480.0;
const _sectionsWidth = 320.0;

class _FeaturesPageState extends State<FeaturesPage> {
  final _focused = GlobalKey();

  /// Whether the linked row has had its moment: picking its section again on
  /// a wide page builds the row anew, and it lights once per visit, not per
  /// build.
  final _spotlit = ValueNotifier(false);
  final _headings = {for (final group in _FeatureGroup.values) group: GlobalKey()};

  /// The section a wide page shows; the first with anything in it until one
  /// is picked, and a link's own from the start.
  late final _picked = ValueNotifier<_FeatureGroup?>(switch (widget.focus) {
    final Feature feature => .of(feature),
    null => null,
  });

  /// Whether a paired watch has Heart on it (#182): the watch app's switch is
  /// absent without one, and comes or goes while the page is open. Asked here
  /// and not in the row, since a section's count has to know too.
  final _watch = ValueNotifier(false);
  late final WatchLink? _link = switch (kIsWeb) {
    false => watchLink(Theme.of(context).platform),
    true => null,
  };
  StreamSubscription<WatchEvent>? _events;

  @override
  void initState() {
    super.initState();
    if (widget.focus case Feature feature) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        Analytics.of(context).featureLinked(feature: feature, source: widget.source);
        if (_focused.currentContext case BuildContext row) {
          // a third of the way down, not at the very top: the rows above it
          // say where on the page it is
          Scrollable.ensureVisible(
            row,
            alignment: .3,
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeOut,
          );
        }
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_events != null) return;
    if (_link case WatchLink link) {
      _check(link);
      _events = link.events.where((event) => event == .changed).listen((_) => _check(link));
    }
  }

  Future<void> _check(WatchLink link) async {
    final installed = await link.isInstalled();
    if (mounted) _watch.value = installed;
  }

  @override
  void dispose() {
    _events?.cancel();
    _watch.dispose();
    _picked.dispose();
    super.dispose();
  }

  /// A chip's jump: its section's heading to the top of the list.
  void _jump(_FeatureGroup group) {
    if (_headings[group]?.currentContext case BuildContext heading) {
      HapticFeedback.selectionClick();
      Scrollable.ensureVisible(
        heading,
        duration: switch (lessMotion(context)) {
          true => Duration.zero,
          false => const Duration(milliseconds: 300),
        },
        curve: Curves.easeOut,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final preferences = Preferences.watch(context);
    final auth = Auth.watch(context);

    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: _impliesBack(context),
        title: Text(l.features),
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(56),
          child: LogoStripe(),
        ),
      ),
      body: ValueListenableBuilder<bool>(
        valueListenable: _watch,
        builder: (context, watch, _) {
          // a switch this account has no use for is absent, not dead
          bool offered(Feature feature) {
            return switch (feature) {
              // only where there is a watch with Heart on it
              .watchApp => watch,
              // the server finds them, and an anonymous session has nothing
              // on a server to find (#428)
              .entryReview => !auth.isAnonymous,
              // sealed under the account's keys: an anonymous session has
              // none, nor a device with nowhere to keep them (web, macOS)
              .body => auth.user != null && !auth.isAnonymous && DeviceKeys.of(context).supported,
              // in the beta the server grants it by hand (#566)
              .coachPeople => auth.user?.mayCoach ?? false,
              // an invitation is the ask (#553): before one there is
              // nothing to switch
              .yourCoach => preferences.featureAnswer(.yourCoach) != .unasked,
              .muscleMap ||
              .rpe ||
              .keepAwake ||
              .setStopwatch ||
              .pauseWorkout ||
              .shortcuts ||
              .programs ||
              .dayPlans ||
              .previousInTemplate ||
              .notToday ||
              .plateCalculator ||
              .warmups ||
              .defaultRest ||
              .recaps ||
              .copyForAi ||
              .liveRecords ||
              .weeklySets ||
              .sampleTemplates ||
              .exercisesTab ||
              .pastWorkouts ||
              .setSides => true,
            };
          }

          final groups = {
            for (final group in _FeatureGroup.values)
              if (Feature.values.where((feature) => _FeatureGroup.of(feature) == group && offered(feature)).toList()
                  case final features when features.isNotEmpty)
                group: features,
          };

          return LayoutBuilder(
            builder: (context, constraints) {
              return switch (constraints.maxWidth >= _twoPanes) {
                true => _panes(context, groups),
                false => _column(context, groups, constraints.maxWidth),
              };
            },
          );
        },
      ),
    );
  }

  /// One column, every section under the last, and chips over it to jump
  /// between them: a phone, and a tablet's pane too narrow for two.
  Widget _column(BuildContext context, Map<_FeatureGroup, List<Feature>> groups, double width) {
    final l = L.of(context);
    final ThemeData(:textTheme, colorScheme: ColorScheme(:onSurfaceVariant)) = Theme.of(context);
    // a title and its switch per row: across a tablet pane they end up too
    // far apart to read as one line
    return Align(
      alignment: .topCenter,
      child: SizedBox(
        width: math.min(width, readableWidth),
        child: ListTileTheme.merge(
          shape: _rowShape(width - readableWidth),
          child: Column(
            crossAxisAlignment: .stretch,
            children: [
              // one section needs no way between sections
              if (groups.length > 1)
                SingleChildScrollView(
                  scrollDirection: .horizontal,
                  padding: const .fromLTRB(16, 8, 16, 0),
                  child: Row(
                    spacing: 8,
                    children: [
                      for (final group in groups.keys)
                        ActionChip(
                          key: AppKeys.featuresJump(group.name),
                          label: Text(group.short(l)),
                          tooltip: group.title(l),
                          onPressed: () => _jump(group),
                        ),
                    ],
                  ),
                ),
              Expanded(
                // every row built up front, not a lazy list: a link to a row
                // below the fold has to find it to scroll to it, and two
                // dozen switches cost nothing to build
                child: SingleChildScrollView(
                  padding: const .symmetric(vertical: 8),
                  child: Column(
                    key: AppKeys.featuresList,
                    crossAxisAlignment: .stretch,
                    children: [
                      for (final MapEntry(key: group, value: features) in groups.entries) ...[
                        Padding(
                          key: _headings[group],
                          padding: const .fromLTRB(16, 16, 16, 4),
                          child: Semantics(
                            header: true,
                            child: Text(group.title(l), style: textTheme.titleMedium),
                          ),
                        ),
                        ...features.map(_row),
                      ],
                      Padding(
                        padding: const .fromLTRB(16, 8, 16, 16),
                        child: Text(l.featuresFooter, style: textTheme.bodySmall?.copyWith(color: onSurfaceVariant)),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// The sections beside the one picked: a page wide enough that one column
  /// would leave most of it empty.
  Widget _panes(BuildContext context, Map<_FeatureGroup, List<Feature>> groups) {
    final l = L.of(context);
    final preferences = Preferences.of(context);
    final ThemeData(
      :textTheme,
      colorScheme: ColorScheme(:onSurfaceVariant, :outlineVariant, :surfaceContainerHighest),
    ) = Theme.of(
      context,
    );
    return ValueListenableBuilder<_FeatureGroup?>(
      valueListenable: _picked,
      builder: (context, asked, _) {
        // the one asked for may have emptied since: a watch unpaired
        final picked = switch (asked) {
          final _FeatureGroup group when groups.containsKey(group) => group,
          _ => groups.keys.first,
        };
        return Row(
          crossAxisAlignment: .stretch,
          children: [
            SizedBox(
              width: _sectionsWidth,
              child: SingleChildScrollView(
                padding: const .symmetric(vertical: 8),
                child: Column(
                  crossAxisAlignment: .stretch,
                  children: [
                    for (final MapEntry(key: group, value: features) in groups.entries)
                      ListTile(
                        key: AppKeys.featuresJump(group.name),
                        leading: Icon(group.icon),
                        title: Text(group.title(l)),
                        subtitle: Text(l.featuresOnCount(features.where(preferences.isOn).length, features.length)),
                        selected: group == picked,
                        selectedTileColor: surfaceContainerHighest,
                        onTap: () {
                          HapticFeedback.selectionClick();
                          _picked.value = group;
                        },
                      ),
                  ],
                ),
              ),
            ),
            VerticalDivider(width: 1, color: outlineVariant),
            Expanded(
              child: Align(
                alignment: .topCenter,
                child: ConstrainedBox(
                  // a title and its switch stay one line to the eye
                  constraints: const BoxConstraints(maxWidth: dialogWidth),
                  // capped and centred in a pane always wider than the cap
                  child: ListTileTheme.merge(
                    shape: _rowShape(1),
                    child: SingleChildScrollView(
                      // a section picked starts at its top
                      key: ValueKey(picked),
                      padding: const .symmetric(vertical: 8),
                      child: Column(
                        key: AppKeys.featuresList,
                        crossAxisAlignment: .stretch,
                        children: [
                          Padding(
                            padding: const .fromLTRB(16, 16, 16, 8),
                            child: Semantics(
                              header: true,
                              child: Text(picked.title(l), style: textTheme.headlineSmall),
                            ),
                          ),
                          ...?groups[picked]?.map(_row),
                          Padding(
                            padding: const .fromLTRB(16, 8, 16, 16),
                            child: Text(
                              l.featuresFooter,
                              style: textTheme.bodySmall?.copyWith(color: onSurfaceVariant),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _row(Feature feature) {
    final row = switch (feature) {
      .watchApp => const _WatchAppSwitch(),
      // the ramp itself, which only the switch's own page can hold
      .warmups => const _FeatureSwitch(.warmups, extra: _WarmupScheme()),
      .coachPeople => const _FeatureSwitch(.coachPeople, beta: true),
      // who they are, what each sees and leaving them: a page about people
      .yourCoach => _FeatureSwitch(
        .yourCoach,
        beta: true,
        extra: _InsetRow(
          key: const ValueKey('feature-yourCoach-people'),
          label: L.of(context).peopleCoaches,
          onTap: widget.onPeople,
        ),
      ),
      .muscleMap ||
      .rpe ||
      .keepAwake ||
      .setStopwatch ||
      .pauseWorkout ||
      .shortcuts ||
      .programs ||
      .body ||
      .dayPlans ||
      .previousInTemplate ||
      .notToday ||
      .plateCalculator ||
      .defaultRest ||
      .recaps ||
      .copyForAi ||
      .liveRecords ||
      .entryReview ||
      .weeklySets ||
      .sampleTemplates ||
      .exercisesTab ||
      .pastWorkouts ||
      .setSides => _FeatureSwitch(feature),
    };
    return switch (feature == widget.focus) {
      true => _Spotlight(key: _focused, played: _spotlit, child: row),
      false => row,
    };
  }
}

/// The row a link opened Features at (#239), lit for a moment so the eye
/// finds it among the others, then fading back to the page's surface. With
/// animations off it is simply lit, then not.
class _Spotlight extends StatefulWidget {
  final Widget child;

  /// The page's own record that the light has shown, kept past this row.
  final ValueNotifier<bool> played;

  const new({super.key, required this.played, required this.child});

  @override
  State<_Spotlight> createState() => _SpotlightState();
}

class _SpotlightState extends State<_Spotlight> {
  late final _lit = ValueNotifier(!widget.played.value);
  Timer? _dim;

  @override
  void initState() {
    super.initState();
    if (widget.played.value) return;
    widget.played.value = true;
    _dim = Timer(const Duration(seconds: 2), () => _lit.value = false);
  }

  @override
  void dispose() {
    _dim?.cancel();
    _lit.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme(:tertiaryContainer) = Theme.of(context).colorScheme;
    final still = lessMotion(context);
    return ValueListenableBuilder<bool>(
      valueListenable: _lit,
      builder: (context, lit, child) {
        return AnimatedContainer(
          duration: switch (still) {
            true => Duration.zero,
            false => const Duration(milliseconds: 600),
          },
          curve: Curves.easeOut,
          // edge to edge, like a selected row: an inset would pull this one
          // row's content out of line with the rest
          color: switch (lit) {
            true => tertiaryContainer.withValues(alpha: .35),
            false => tertiaryContainer.withValues(alpha: 0),
          },
          child: child,
        );
      },
      // the row's ink lands on the nearest Material, which would otherwise be
      // under the light rather than over it
      child: Material(type: .transparency, child: widget.child),
    );
  }
}

/// One feature's switch: the answer, always live, both ways — and, while it
/// is on, what unfolds under it (#213): a row to the parts of the feature the
/// user can leave out, and the notes worth knowing about it. Off, they fold
/// away with the feature.
class const _FeatureSwitch(
  final Feature feature, {
  final VoidCallback? onSwitched,
  final Widget? extra,
  final bool beta = false,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final preferences = Preferences.watch(context);
    final ThemeData(
      :textTheme,
      colorScheme: ColorScheme(:tertiaryContainer, :onTertiaryContainer, :outlineVariant, :onSurfaceVariant),
    ) = Theme.of(
      context,
    );
    final on = preferences.isOn(feature);
    final options = feature.options.toList();
    final notes = feature.notes(l, Theme.of(context).platform);
    final unfolds = options.isNotEmpty || notes.isNotEmpty || extra != null;

    final toggle = SwitchListTile.adaptive(
      key: ValueKey('feature-${feature.value}'),
      secondary: Icon(feature.icon),
      title: switch (beta) {
        // still early: the word alone, since the row is the switch's
        true => Row(
          spacing: 8,
          children: [
            Flexible(child: Text(feature.title(l, Theme.of(context).platform))),
            const BetaTag.mark(),
          ],
        ),
        false => Text(feature.title(l, Theme.of(context).platform)),
      },
      subtitle: Text(feature.subtitle(l, Theme.of(context).platform)),
      value: on,
      // the lock-screen switch's colors: the accent as a fill, and a
      // hairline track so "off" is still a visible control
      activeTrackColor: tertiaryContainer,
      activeThumbColor: onTertiaryContainer,
      inactiveTrackColor: outlineVariant,
      onChanged: (on) {
        // the row as well as the thumb flips it, and neither clicks by itself
        HapticFeedback.selectionClick();
        preferences.setFeature(feature, on: on, source: .settings);
        onSwitched?.call();
      },
    );

    if (!unfolds) return toggle;

    return Column(
      crossAxisAlignment: .stretch,
      children: [
        // a switch that unfolds says so: expanded while on
        Semantics(expanded: on, child: toggle),
        AnimatedSize(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
          alignment: .topCenter,
          child: switch (on) {
            false => const SizedBox(width: double.infinity),
            true => Padding(
              // under the title, past the switch's icon
              padding: const .fromLTRB(48, 0, 8, 8),
              child: Column(
                crossAxisAlignment: .stretch,
                children: [
                  // its parts a level down (#819): one row here, whatever
                  // their number, so a feature with five does not push the
                  // next switch off the page
                  if (options.isNotEmpty) _OptionsRow(feature),
                  ?extra,
                  for (final note in notes)
                    Padding(
                      padding: const .fromLTRB(8, 4, 8, 4),
                      child: Text(note, style: textTheme.bodySmall?.copyWith(color: onSurfaceVariant)),
                    ),
                ],
              ),
            ),
          },
        ),
      ],
    );
  }
}

/// The watch app's switch (#182), which the page shows only while a paired
/// watch has Heart on it. Its value before the user has answered reads as off:
/// the answer is opening Heart on the watch, which turns it on without passing
/// through here. Its notes — the phone catching up (#206), Apple's Always On
/// switch (#213) — unfold under it with the rest of the feature.
class const _WatchAppSwitch() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return _FeatureSwitch(
      .watchApp,
      onSwitched: () {
        final on = Preferences.of(context).isOn(.watchApp);
        Analytics.of(context).watchAppSwitched(on: on, fromWatch: false);
      },
      // a Wear OS watch's readings in Health Connect (#461); the Apple
      // Watch saves its own
      extra: switch (Theme.of(context).platform) {
        .android => const _WatchReadingsSwitch(),
        .iOS || .macOS || .fuchsia || .linux || .windows => null,
      },
    );
  }
}

/// Whether a Wear OS watch's heart rate and energy go into Health Connect
/// with each workout it measured (#461): the user's say, first asked at such a
/// finish, and changed here either way. On asks Health Connect for the write
/// if it was never granted; off keeps the readings on the watch.
class const _WatchReadingsSwitch() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final preferences = Preferences.watch(context);
    return SwitchListTile.adaptive(
      key: const ValueKey('feature-watchApp-readings'),
      value: preferences.watchReadings ?? false,
      onChanged: (on) async {
        HapticFeedback.selectionClick();
        final health = Health.of(context);
        final granted = switch (on) {
          true => await health.watchReadingsGranted() || await health.askWatchReadings(),
          false => false,
        };
        await preferences.setWatchReadings(on: granted);
      },
      title: Text(l.watchReadings),
      subtitle: Text(l.watchReadingsSubtitle),
      contentPadding: const .symmetric(horizontal: 8),
      shape: const RoundedRectangleBorder(borderRadius: .all(.circular(12))),
    );
  }
}

/// The parts of a feature that can be left out, as one row under its switch:
/// it names the ones kept, and unfolds them in place to change, live, with no
/// dialog to dismiss.
class _OptionsRow extends StatefulWidget {
  final Feature feature;

  const new(this.feature);

  @override
  State<_OptionsRow> createState() => _OptionsRowState();
}

class _OptionsRowState extends State<_OptionsRow> {
  final _open = ValueNotifier(false);

  @override
  void dispose() {
    _open.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final feature = widget.feature;
    final preferences = Preferences.watch(context);
    final kept = feature.options.where(preferences.isOptionOn).map((option) => option.title(l));
    return ValueListenableBuilder<bool>(
      valueListenable: _open,
      builder: (context, open, _) {
        return Column(
          crossAxisAlignment: .stretch,
          children: [
            _InsetRow(
              key: ValueKey('feature-${feature.value}-options'),
              // an add-on left out is still what the row leads to
              label: switch (kept.isEmpty) {
                false => kept.join(', '),
                true => feature.options.map((option) => option.title(l)).join(', '),
              },
              quiet: kept.isEmpty,
              expanded: open,
              onTap: () {
                HapticFeedback.selectionClick();
                _open.value = !open;
              },
            ),
            // unfolded by the switch's own AnimatedSize around this row
            if (open) Padding(padding: const .only(left: 8, right: 8, bottom: 4), child: _Options(feature)),
          ],
        );
      },
    );
  }
}

/// A feature's parts, each a checkbox: live, as the switch is.
class const _Options(final Feature feature) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final preferences = Preferences.watch(context);
    return Column(
      mainAxisSize: .min,
      crossAxisAlignment: .stretch,
      children: [
        for (final option in feature.options)
          CheckboxListTile.adaptive(
            key: ValueKey('feature-${feature.value}-${option.value}'),
            value: preferences.isOptionOn(option),
            onChanged: (checked) {
              HapticFeedback.selectionClick();
              // leaving out the last one turns the feature off, which folds
              // this away with the rest of what the switch unfolded
              preferences.setOption(option, on: checked ?? false, source: .settings);
            },
            title: Text(option.title(l)),
            controlAffinity: ListTileControlAffinity.trailing,
            contentPadding: const .symmetric(horizontal: 8),
            shape: const RoundedRectangleBorder(borderRadius: .all(.circular(8))),
          ),
      ],
    );
  }
}

/// What a switch leads to a level down, as one row under it: inset in the
/// fill, with the mark that says it opens something.
class const _InsetRow({
  super.key,
  required final String label,
  required final VoidCallback onTap,
  final bool quiet = false,

  /// Set where the row unfolds what it leads to in place rather than opening
  /// a page: its mark turns, and a screen reader hears open or closed.
  final bool? expanded,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final ThemeData(:textTheme, colorScheme: ColorScheme(:surfaceContainerHighest, :onSurfaceVariant)) = Theme.of(
      context,
    );
    return Semantics(
      expanded: expanded,
      child: Padding(
        padding: const .fromLTRB(8, 0, 8, 4),
        child: Material(
          color: surfaceContainerHighest,
          borderRadius: const .all(.circular(8)),
          clipBehavior: .antiAlias,
          child: InkWell(
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Padding(
                padding: const .fromLTRB(12, 8, 8, 8),
                child: Row(
                  spacing: 8,
                  children: [
                    Expanded(
                      child: Text(
                        label,
                        style: switch (quiet) {
                          true => textTheme.bodyMedium?.copyWith(color: onSurfaceVariant),
                          false => textTheme.bodyMedium,
                        },
                        maxLines: 2,
                        overflow: .ellipsis,
                      ),
                    ),
                    Icon(
                      switch (expanded) {
                        null => Icons.chevron_right_rounded,
                        true => Icons.expand_less_rounded,
                        false => Icons.expand_more_rounded,
                      },
                      color: onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
