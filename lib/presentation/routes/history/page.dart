part of 'history.dart';

class HistoryPage extends StatefulWidget {
  final VoidCallback onNewWorkout;
  final void Function(Workout)? onSaveAsTemplate;
  final void Function(Workout)? onEditWorkout;
  final void Function(Workout)? onTapWorkout;
  final void Function(Workout)? onDeleteWorkout;

  /// A day set aside with "Not today" (#312): opens its page (#391).
  final void Function(TrainingSkip)? onTapSkip;

  /// Opens the list of suspicious entries (#428). Without it, or with the
  /// feature off, History has no way there.
  final VoidCallback? onEntryReview;

  /// Logs a workout that already happened (#530), by default in the last
  /// hour, or [on] a day tapped in the calendar (#618), empty or as [fill]
  /// makes it once its times are known (#737). Without it, or with the feature
  /// off, History has no way in.
  final void Function({DateTime? on, PastWorkout Function(PastWorkout past)? fill})? onLogPastWorkout;
  final VoidCallback onOpenActiveWorkout;
  final Widget? detail;
  final Future<void> Function(Iterable<Media>, {required int startingIndex, String? workoutId})? onTapImage;

  /// Id of the workout open in [detail], so the list can mark which card the
  /// pane is showing. Null in compact, where the detail covers the list anyway.
  final String? selectedId;

  /// Opens the editor on the plan [DayPlans] is drafting (#871): a new one,
  /// or one already made. Without it, the calendar plans nothing.
  final void Function({required bool isNew})? onEditPlan;

  const new({
    super.key,
    required this.onNewWorkout,
    required this.onSaveAsTemplate,
    required this.onEditWorkout,
    this.onTapWorkout,
    this.onDeleteWorkout,
    this.onTapSkip,
    this.onEntryReview,
    this.onLogPastWorkout,
    required this.onOpenActiveWorkout,
    this.detail,
    this.onTapImage,
    this.selectedId,
    this.onEditPlan,
  });

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

const _imageSize = 120.0;

/// The widest a row of History's list gets (#611): a readable line, plus the
/// cards' own 16pt margins either side.
const _rowWidth = readableWidth + 32;

/// The narrowest a card of the list gets where several share a line (#787):
/// a small phone's, which every card is already drawn for.
const _cardMinWidth = 320.0;

/// The colour key, the weekday row and one six-week month: less than this,
/// and the calendar is not worth showing beside its header.
const _calendarMinHeight = 460.0;

class _HistoryPageState extends State<HistoryPage> with AfterLayoutMixin<HistoryPage>, HasHaptic {
  late final Exercises _exercises;
  late final Templates _templates;
  late final Preferences _preferences;

  /// What workouts trained (#610, #617), kept across builds — the page
  /// rebuilds every second of an active workout — and read afresh whenever
  /// the library changes under it.
  WorkoutGroups? _trained;

  WorkoutGroups get _workoutGroups => _trained ??= WorkoutGroups(_exercises.lookup);

  void _forgetGroups() => _trained = null;

  /// The cards the list has built, by what each shows, so one can be found
  /// again when the lines are remade (#787).
  final _cards = <String, GlobalKey>{};

  /// The list's lines, its columns and its width as last built, and its place
  /// among them.
  var _lines = const <Object>[];
  int? _columns;
  double? _width;
  final _place = _Place();

  static String? _idOf(Object item) => switch (item) {
    Workout(:final id) => id,
    TrainingSkip(:final id) => id,
    _ => null,
  };

  BuildContext? _built(Object item) => _cards[_idOf(item)]?.currentContext;

  /// The first card in view, of the list as it was last laid out.
  String? _firstInView(ScrollPosition position) {
    bool inView(Object item) => switch (_built(item)?.findRenderObject()) {
      // from where it would sit at the top, clear of the header, to its foot
      final RenderBox box when box.attached && box.hasSize =>
        RenderAbstractViewport.of(box).getOffsetToReveal(box, 0).offset + box.size.height >
            position.pixels + precisionErrorTolerance,
      _ => false,
    };
    return _lines.whereType<List<Object>>().expand((line) => line).where(inView).map(_idOf).firstOrNull;
  }

  /// Keeps the list's place when its [lines] are remade (#787): [columns] or
  /// [width] changed, as a card is picked, the pane closes or the device
  /// turns. The card picked is brought back into view, or the first one that
  /// was in it.
  void _keepPlace(List<Object> lines, int columns, double width) {
    final controller = Scrolls.of(context).historyScrollController;
    final remade = _columns != null && (columns != _columns || width != _width);
    // read off the list as it stood, before it is laid out anew
    final seen = switch ((remade, controller.positions.singleOrNull)) {
      (true, final ScrollPosition position) => _place.pending ?? _firstInView(position),
      _ => null,
    };
    _lines = lines;
    _columns = columns;
    _width = width;
    if (!remade) return;
    int lineOf(Object? id) => switch (id) {
      null => -1,
      _ => lines.indexWhere((line) => line is List<Object> && line.any((item) => _idOf(item) == id)),
    };
    final (anchor, index) = [
      widget.selectedId,
      seen,
    ].map((id) => (id, lineOf(id))).firstWhere((found) => found.$2 != -1, orElse: () => (null, -1));
    if (anchor == null) return;
    _place.keep(
      controller,
      anchor: anchor,
      find: () => _cards[anchor]?.currentContext,
      index: index,
      count: lines.length,
      built: () =>
          switch (_lines.indexWhere((line) => line is List<Object> && line.any((item) => _built(item) != null))) {
            -1 => null,
            final line => line,
          },
    );
  }

  @override
  void initState() {
    super.initState();
    _exercises = Exercises.of(context)..addListener(_forgetGroups);
    _templates = Templates.of(context)..addListener(_dropTemplates);
    _preferences = Preferences.of(context)..addListener(_dropTemplates);
  }

  /// Takes out of the filter a template that is here no more (#740): deleted,
  /// or a sample with Example templates off. The history lets go of a deleted
  /// one too, so the page would only empty under it.
  void _dropTemplates() {
    if (!mounted) return;
    final filter = HistoryFilter.of(context);
    final samples = _preferences.isOn(.sampleTemplates);
    [...filter.templates].where((id) => !_isHere(_templates, id, samples: samples)).forEach(filter.removeTemplate);
  }

  @override
  void dispose() {
    _exercises.removeListener(_forgetGroups);
    _templates.removeListener(_dropTemplates);
    _preferences.removeListener(_dropTemplates);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData(scaffoldBackgroundColor: backgroundColor, :textTheme, :colorScheme, :sectionHeader) = Theme.of(
      context,
    );

    final L(:myProgression) = L.of(context);
    final workouts = Workouts.watch(context);
    final byMonth = workouts.byMonth;
    // History narrowed to some muscle groups (#610), templates or days (#740).
    // What a workout trained is read off the library, so the page hears when
    // it loads or changes.
    final filter = HistoryFilter.watch(context);
    final exercises = Exercises.watch(context);
    final trained = _workoutGroups;
    final bool Function(Workout)? shows = switch (filter.isOn) {
      true => (workout) => filter.shows(workout, trained),
      false => null,
    };
    // How much of history the filter sees: all of it once the backfill (#113)
    // has it on the device — the server's pages say there is more on every
    // launch, so they are not the word on that. Until then, the backfill is
    // the one bringing it down; the filter never pages for itself.
    final backfill = Backfill.watch(context);
    final whole = !workouts.hasMoreHistory || backfill.isWhole;
    final (searching, stalled) = switch (whole) {
      true => (false, false),
      false => (backfill.status == .running, backfill.status == .failed),
    };
    // the days set aside: a program's while it is shown (Programs on, or a
    // coach's under Your coach, #593), a plain day's while "Not today" is
    // (#312); with all off, History is as it was
    final preferences = Preferences.watch(context);
    final programs = Programs.watch(context);
    final skips = programs.skips.where(
      (skip) => switch (skip.isDay) {
        true => preferences.isOn(.notToday),
        false => preferences.programShown(programs.programOf(skip)),
      },
    );
    // the photo strip is the whole history's, so a filter puts it away
    final images = filter.isOn ? const <WorkoutImage>[] : workouts.images;
    final layout = LayoutProvider.of(context);
    final view = preferences.historyView;
    final compact = preferences.historyDensity == .compact;
    SliverAppBar bar(double height, double extent) => SliverAppBar(
      // Narrows every view to some workouts (#610, #740). On the leading side,
      // which the centred title leaves free: the actions already reach the
      // title on a phone with Copy for AI and Past workouts on, and in a
      // tablet's narrow list pane.
      leading: switch (workouts.history.isNotEmpty || filter.isOn) {
        true => _FilterButton(
          filter: filter,
          trained: trained,
          whole: whole,
          // a group is greyed only off the library's tags
          tagged: exercises.isInitialized,
        ),
        false => null,
      },
      actions: [
        _HistoryActions(
          extent: extent,
          onEntryReview: widget.onEntryReview,
          before: [
            // Copy for AI (#259): a stretch of training, while it is on
            if (preferences.isOn(.copyForAi) && workouts.history.isNotEmpty)
              HeaderAction(
                key: AppKeys.copyForAiHistory,
                label: L.of(context).copyForAi,
                icon: const Icon(Icons.auto_awesome_outlined),
                onPressed: (_) => copyPeriodForAi(context),
                rank: 3,
              ),
          ],
          after: [
            // a workout that already happened (#530), while it is on
            if ((widget.onLogPastWorkout, preferences.isOn(.pastWorkouts)) case (
              final void Function({DateTime? on}) log,
              true,
            ))
              HeaderAction(
                key: AppKeys.logPastWorkout,
                label: L.of(context).logPastWorkout,
                icon: const Icon(Icons.more_time_rounded),
                onPressed: (_) => log(),
                rank: 2,
              ),
            // the menu of the views (#609, #739), remembered as the view
            // History opens on. Last, and the last to give way: the button
            // at the far end is always this one
            HeaderAction(
              key: AppKeys.historyViewSwitch,
              label: L.of(context).historyChangeView,
              icon: _SwitchGlyph(view: view),
              // the glyph turns with the swap, which the menu is no part of
              menuIcon: Icon(view.icon),
              onPressed: (anchor) {
                buzz();
                showHistoryViewMenu(anchor);
              },
              rank: 0,
            ),
          ],
        ),
      ],
      scrolledUnderElevation: 0,
      backgroundColor: backgroundColor,
      pinned: true,
      expandedHeight: height,
      flexibleSpace: FlexibleSpaceBar(
        title: _HistoryTitle(extent: extent),
        centerTitle: true,
      ),
    );
    // built only for the view on screen, and for the one leaving while the
    // two swap: the rows are a pass over all of history, and Workouts
    // notifies every second of an active workout
    Widget listview(Widget Function(double height) appBar, {required int columns, required double width}) {
      final oldest = byMonth.values.lastOrNull?.lastOrNull?.start;
      final items = switch (shows) {
        final bool Function(Workout) shows => _historyRows(
          {
            for (final MapEntry(:key, :value) in byMonth.entries)
              if (value.where(shows).toList() case final shown when shown.isNotEmpty) key: shown,
          },
          skips.where(filter.showsSkip),
          since: whole ? null : oldest,
        ),
        null => _historyRows(byMonth, skips, since: workouts.hasMoreHistory ? oldest : null),
      };
      // what the list scrolls: a heading, or the cards that share its line
      final lines = _historyLines(items, columns);
      _keepPlace(lines, columns, width);
      return CustomScrollView(
        physics: const ClampingScrollPhysics(),
        controller: Scrolls.of(context).historyScrollController,
        slivers: [
          _SwitchHeader(builder: appBar),
          // the one ask for suspicious entries, once there is one (#428); it
          // and the filter's chips are the same in both views, so they hold
          // still while the views swap under them
          const SliverToBoxAdapter(child: _EntryReviewOffer()),
          if (filter.isOn) SliverToBoxAdapter(child: _FilterChips(filter: filter)),
          _Arriving(
            slivers: [
              if (images.isNotEmpty)
                SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: .start,
                    children: [
                      Padding(
                        padding: const .symmetric(horizontal: 16, vertical: 8),
                        child: Text(
                          myProgression.toUpperCase(),
                          style: sectionHeader,
                        ),
                      ),
                      SizedBox(
                        height: _imageSize,
                        child: ListView.builder(
                          scrollDirection: .horizontal,
                          itemBuilder: (context, index) {
                            final image = images[index];
                            final last = index == images.length - 1;
                            final first = index == 0;
                            return GestureDetector(
                              onTap: () {
                                widget.onTapImage?.call(
                                  images,
                                  startingIndex: index,
                                  workoutId: image.workoutId,
                                );
                              },
                              child: Padding(
                                padding: .only(left: first ? 16 : 2, right: last ? 16 : 2),
                                child: SizedBox(
                                  width: _imageSize,
                                  child: ClipRRect(
                                    borderRadius: .circular(4),
                                    child: AppImage(
                                      url: image.link,
                                      bytes: image.bytes,
                                      fit: .cover,
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                          itemCount: images.length,
                        ),
                      ),
                    ],
                  ),
                ),
              if (items.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: switch ((filter.isOn, searching, stalled)) {
                    (false, _, _) => const _EmptyState(),
                    // nothing yet, and older workouts still coming down
                    (true, true, _) => const _Searching(),
                    // and they stopped coming: no saying there is nothing
                    (true, _, true) => Center(
                      child: _HistoryTail(
                        loading: false,
                        error: true,
                        hasMore: true,
                        onRetry: () => Backfill.of(context).retry(),
                      ),
                    ),
                    (true, false, false) => _FilteredEmpty(onClear: filter.clear),
                  },
                )
              else
                SliverList.builder(
                  itemCount: lines.length,
                  itemBuilder: (context, index) {
                    // Build-position trigger: as the tail of the list comes into view,
                    // pull the next page. Deferred a frame so it never notifies during
                    // build; loadMoreHistory is a no-op when already loading or done.
                    // Pauses on error so a failed page doesn't auto-retry in a loop —
                    // the tail shows a manual retry instead.
                    // Under a filter the list is a few rows of the whole history, its
                    // tail always in sight: the backfill brings the rest, not this.
                    if (!filter.isOn &&
                        workouts.hasMoreHistory &&
                        !workouts.historyPageError &&
                        index >= lines.length - 3) {
                      WidgetsBinding.instance.addPostFrameCallback(
                        (_) {
                          if (context.mounted) Workouts.of(context).loadMoreHistory();
                        },
                      );
                    }
                    Widget shown(Object item) => switch (item) {
                      Workout workout => WorkoutItem(
                        workout: workout,
                        onStartNewWorkout: widget.onNewWorkout,
                        onSaveAsTemplate: widget.onSaveAsTemplate,
                        onEditWorkout: widget.onEditWorkout,
                        onTap: widget.onTapWorkout,
                        onDeleteWorkout: widget.onDeleteWorkout,
                        onTapImageIcon: widget.onTapImage,
                        highlighted: workout.id == widget.selectedId,
                        compact: compact,
                        trained: trained,
                        showsCheers: true,
                      ),
                      TrainingSkip skip => _SkipItem(skip: skip, onTap: widget.onTapSkip),
                      _ => const SizedBox.shrink(),
                    };
                    // keyed by what it shows: found again when the lines are
                    // remade, and the same card in whichever line it lands
                    Widget card(Object item) => switch (_idOf(item)) {
                      final String id => KeyedSubtree(key: _cards.putIfAbsent(id, GlobalKey.new), child: shown(item)),
                      null => shown(item),
                    };
                    // Measured and capped, every row alike (#611): a compact card's
                    // three lines must not stretch into a bar across a wide pane,
                    // and the rows beside it keep the same width.
                    // A column of its own width in the middle of a wide page:
                    // held to the start, it left half the page empty beside it.
                    Widget column(Widget row) => Align(
                      alignment: .topCenter,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: _rowWidth),
                        // the month's heading takes the column's width too,
                        // and so starts where its cards do
                        child: SizedBox(width: double.infinity, child: row),
                      ),
                    );
                    return switch ((lines[index], columns)) {
                      (String key, 1) => column(_MonthHeader(monthKey: key)),
                      (List<Object> line, 1) => column(card(line.single)),
                      // where cards share a line (#787), the heading spans them
                      (String key, _) => SizedBox(
                        width: double.infinity,
                        child: _MonthHeader(monthKey: key),
                      ),
                      // each as wide as the others, and as tall as it is: a
                      // short card beside a long one keeps its own height
                      (List<Object> line, _) => Row(
                        crossAxisAlignment: .start,
                        children: [
                          for (final item in line) Expanded(child: card(item)),
                          // a month's last line keeps the columns of the rest
                          ...List.filled(columns - line.length, const Spacer()),
                        ],
                      ),
                      _ => const SizedBox.shrink(),
                    };
                  },
                ),
              if (items.isNotEmpty)
                SliverToBoxAdapter(
                  child: switch (filter.isOn) {
                    // where the filter's search stands (#610)
                    true => _HistoryTail(
                      loading: searching,
                      error: stalled,
                      hasMore: !whole,
                      onRetry: () => Backfill.of(context).retry(),
                    ),
                    false => _HistoryTail(
                      loading: workouts.loadingMoreHistory,
                      error: workouts.historyPageError,
                      hasMore: workouts.hasMoreHistory,
                      onRetry: () => Workouts.of(context).loadMoreHistory(),
                    ),
                  },
                ),
            ],
          ),
        ],
      );
    }

    // The same header over the calendar, whose months scroll by themselves
    // (#609), or turn one at a time when [paged] (#739). The calendar takes
    // what is left under the header and any offer; when that is too little for a month (a small phone, large text,
    // an offer showing), it takes the screen under the collapsed bar instead,
    // and the header and offer scroll away to make room.
    Widget calendar(Widget Function(double height) appBar, {required bool paged, required bool single}) {
      return CustomScrollView(
        physics: const ClampingScrollPhysics(),
        slivers: [
          _SwitchHeader(builder: appBar),
          const SliverToBoxAdapter(child: _EntryReviewOffer()),
          if (filter.isOn) SliverToBoxAdapter(child: _FilterChips(filter: filter)),
          _Arriving(
            slivers: [
              SliverLayoutBuilder(
                builder: (context, constraints) {
                  final remaining = constraints.viewportMainAxisExtent - constraints.precedingScrollExtent;
                  return SliverToBoxAdapter(
                    child: SizedBox(
                      height: switch (remaining >= _calendarMinHeight) {
                        true => remaining,
                        false => constraints.viewportMainAxisExtent - kToolbarHeight,
                      },
                      child: HistoryCalendar(
                        key: AppKeys.historyCalendar,
                        byMonth: byMonth,
                        shows: shows,
                        // coloured once the library's tags are read (#617)
                        trained: exercises.isInitialized ? trained : null,
                        onTapWorkout: widget.onTapWorkout,
                        selectedId: widget.selectedId,
                        paged: paged,
                        // one column of months beside a pane (#787)
                        single: single,
                        controller: Scrolls.of(context).historyCalendarScrollController,
                        pages: Scrolls.of(context).historyMonthController,
                        // not while everything is on the device already, nor
                        // while the server can't be asked
                        older: _olderToCome(workouts, backfill, RemoteAccess.of(context)),
                        onLogOn: switch (widget.onLogPastWorkout) {
                          final log? => (day) => log(on: day),
                          null => null,
                        },
                        onStartWorkout: () async {
                          final workouts = Workouts.of(context);
                          // read at the tap: the day's list may have been up while one started
                          // somewhere else — the watch, a shortcut — and that one is the way in
                          if (!workouts.hasActiveWorkout) {
                            await workouts.startWorkout(source: .blank, name: L.of(context).defaultWorkoutName());
                          }
                          if (mounted && workouts.hasActiveWorkout) widget.onNewWorkout();
                        },
                        sources: {
                          if (Templates.watch(context).any(_fills)) .template,
                          if (byMonth.values.any((month) => month.any(_fills))) .workout,
                        },
                        onMakeFrom: _makeFrom,
                        // read only while shown: off, the page is as it was before plans
                        plans: switch (preferences.isOn(.dayPlans)) {
                          true => {for (final plan in DayPlans.watch(context).plans) plan.day: plan},
                          false => const {},
                        },
                        onOpenPlan: _openPlan,
                        onPlan: switch (widget.onEditPlan) {
                          Function _ => _plan,
                          null => null,
                        },
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        ],
      );
    }

    // the views turn into each other under a header that stays put (#712)
    // The header is told its width: its actions have to stop short of the
    // centred title, which a row of buttons cannot see (#826). Measured
    // around the views and not inside their scroll, whose constraints change
    // with every frame of a fling and would rebuild the header with them.
    // [settled] is the width the page comes to rest at, where it is on its
    // way there: the whole page, while a pane beside it closes.
    Widget page({double? settled}) => LayoutBuilder(
      builder: (_, constraints) {
        Widget appBar(double height) => bar(height, constraints.maxWidth);
        // One column beside an open pane, whatever the list is left with: the
        // pick is being read there, and the list is what it is read from. And
        // one until a closing pane is gone, so the cards are regrouped once,
        // at rest, not at every count the growing width passes through.
        final beside = widget.detail != null || constraints.maxWidth < (settled ?? constraints.maxWidth);
        // Otherwise as many columns of cards as the page has the width for (#787).
        final columns = switch (beside) {
          true => 1,
          false => columnsFor(constraints.maxWidth, maxExtent: _rowWidth, minExtent: _cardMinWidth),
        };
        return _ViewSwitch(
          view: view,
          builder: (view) => switch (view) {
            .list => listview(appBar, columns: columns, width: constraints.maxWidth),
            .calendar => calendar(appBar, paged: false, single: beside),
            .month => calendar(appBar, paged: true, single: beside),
          },
        );
      },
    );

    return SafeArea(
      child: Scaffold(
        // the view is a stored choice: until it is read, neither one
        body: switch (workouts.historyInitialized && preferences.isInitialized) {
          false => const Center(
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          true => switch (layout) {
            .compact => page(),
            // nothing picked, the list has the page; a pick opens beside it
            .wide => LayoutBuilder(
              builder: (_, whole) => MasterDetail(
                // beside the pane it is a column of rows again, and no wider
                // than any other list is
                masterWidth: (width) => math.min(width * 2 / 5, MasterDetail.defaultMaxMasterWidth),
                // the whole page while nothing is picked: its cards and months
                // are a grid there (#787), not a column with the rest empty
                maxMasterWidth: double.infinity,
                master: page(settled: whole.maxWidth),
                detail: widget.detail,
              ),
            ),
          },
        },
        floatingActionButton: WorkoutTimerFloatingButton(onPressed: widget.onOpenActiveWorkout),
        floatingActionButtonLocation: .endFloat,
      ),
    );
  }

  /// Plans [day] (#871): one of the lifter's templates as it stands, or a
  /// plan built in the editor.
  Future<void> _plan(DateTime day, {required bool fromTemplate}) async {
    final plans = DayPlans.of(context);
    if (!fromTemplate) {
      plans.draft(day);
      return widget.onEditPlan?.call(isNew: true);
    }
    final template = await _pickTemplate(context, title: L.of(context).planFromTemplate);
    if (template != null) await plans.planFrom(template, day);
  }

  /// A planned day's sheet (#871).
  Future<void> _openPlan(DayPlan plan) {
    return showDayPlanSheet(
      context,
      plan,
      today: DateUtils.dateOnly(clock.now()),
      onEdit: switch (widget.onEditPlan) {
        final edit? => () {
          DayPlans.of(context).edit(plan);
          edit(isNew: false);
        },
        null => null,
      },
      onStarted: widget.onNewWorkout,
    );
  }

  /// Makes a workout from what is picked of [source] (#737): started now, or
  /// logged [on] a past day.
  Future<void> _makeFrom(DaySource source, {DateTime? on}) async {
    switch (source) {
      case .template:
        final template = await _pickTemplate(context, title: L.of(context).calendarFromTemplate);
        if (template != null && mounted) await _makeFromTemplate(template, on);
      case .workout:
        final workout = await _pickWorkout(context);
        if (workout != null && mounted) await _makeFromWorkout(workout, on);
    }
  }

  Future<void> _makeFromTemplate(Template template, DateTime? on) async {
    if (on != null) {
      // read now: this page may be gone by the time the times are picked
      final layout = layoutOf(context, template);
      final exercises = Exercises.of(context);
      return widget.onLogPastWorkout?.call(
        on: on,
        // laid out once its time is known: a program's session as it stood
        // then, with the plan it was asked to be
        fill: (past) {
          final (:workout, :plan) = layout(past.workout.start);
          // the pinned notes a start brings
          for (final exercise in workout) {
            exercise.note ??= exercises.noteFor(exercise.exercise.id);
          }
          return past.holding(workout, logTo: (context, workout) => logToHistory(context, workout, plan: plan));
        },
      );
    }
    final started = await startWorkoutOverActive(
      context,
      () => startPlanned(
        context,
        Workouts.of(context),
        template,
        source: programIdShown(context, template.programId) ? .program : .template,
      ),
    );
    if (started && mounted) widget.onNewWorkout();
  }

  Future<void> _makeFromWorkout(Workout workout, DateTime? on) async {
    if (on != null) {
      return widget.onLogPastWorkout?.call(on: on, fill: (past) => past.holding(repeatOf(workout)));
    }
    final started = await startWorkoutOverActive(
      context,
      () => Workouts.of(context).startWorkout(source: .repeat, template: repeatOf(workout)),
    );
    if (started && mounted) widget.onNewWorkout();
  }

  @override
  void afterFirstLayout(BuildContext context) {
    Workouts.of(context).initHistory();
  }
}

class _MonthHeader extends StatelessWidget {
  final String monthKey;

  const new({required this.monthKey});

  @override
  Widget build(BuildContext context) {
    final ThemeData(:textTheme, :colorScheme, :sectionHeader) = Theme.of(context);

    final date = DateTime.parse('$monthKey-01');
    final label = DateFormat.yMMMM(L.of(context).localeName).format(date);

    return Container(
      padding: const .symmetric(horizontal: 16, vertical: 8),
      child: Text(
        label.toUpperCase(),
        style: sectionHeader,
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final L(:emptyHistoryTitle, :emptyHistoryBody) = L.of(context);
    return _Placeholder(title: emptyHistoryTitle, body: emptyHistoryBody);
  }
}

class _Placeholder extends StatelessWidget {
  final String title;
  final String body;

  /// The way out of the state, under its words.
  final Widget? action;

  const new({super.key, required this.title, required this.body, this.action});

  @override
  Widget build(BuildContext context) {
    final ThemeData(:textTheme) = Theme.of(context);

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: readableWidth),
          child: Column(
            mainAxisSize: .min,
            mainAxisAlignment: .center,
            spacing: 12,
            children: [
              Text(
                title,
                style: textTheme.headlineSmall,
                textAlign: .center,
              ),
              Text(
                body,
                style: textTheme.bodyLarge,
                textAlign: .center,
              ),
              ?action,
            ],
          ),
        ),
      ),
    );
  }
}

/// The tail beneath the workout list: a page spinner while loading, a retry on
/// failure, or a quiet "you've reached the end" once everything is loaded.
class _HistoryTail extends StatelessWidget {
  final bool loading;
  final bool error;
  final bool hasMore;
  final VoidCallback onRetry;

  const new({
    required this.loading,
    required this.error,
    required this.hasMore,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final L(:historyEndReached, :historyLoadMoreError, :retry) = L.of(context);

    final muted = textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant);

    final child = switch ((loading, error, hasMore)) {
      (true, _, _) => const SizedBox(
        height: 24,
        width: 24,
        child: CircularProgressIndicator(strokeWidth: 2),
      ),
      (_, true, _) => Column(
        mainAxisSize: .min,
        spacing: 4,
        children: [
          Text(historyLoadMoreError, style: muted, textAlign: .center),
          QuietButton(
            onPressed: onRetry,
            icon: Icons.refresh,
            child: Text(retry),
          ),
        ],
      ),
      (_, _, false) => Text(historyEndReached, style: muted, textAlign: .center),
      _ => const SizedBox.shrink(),
    };

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      child: Center(child: child),
    );
  }
}

/// History's actions in the room the title leaves them (#826). The flag
/// that opens the entry review is built here, under the header: what it
/// reads rebuilds these buttons and not the page, a pass over all of history.
class _HistoryActions extends StatelessWidget {
  final double extent;

  /// The actions ahead of the flag, and those after it.
  final List<HeaderAction> before;
  final List<HeaderAction> after;

  /// Opens the entry review; null where the page has none.
  final VoidCallback? onEntryReview;

  const new({required this.extent, required this.before, required this.after, this.onEntryReview});

  @override
  Widget build(BuildContext context) {
    return HeaderActions(
      actions: [
        ...before,
        if (onEntryReview case final VoidCallback open) ?_entryReviewAction(context, open),
        ...after,
      ],
      width: headerActionsWidth(extent: extent, title: _HistoryTitle.widthIn(context, extent)),
    );
  }
}

/// History's title, centred in a header [extent] wide. On one line, and
/// scaled down where the largest text would carry it into the buttons at
/// either end.
class _HistoryTitle extends StatelessWidget {
  final double extent;

  const new({required this.extent});

  /// What the open header draws its title at: [FlexibleSpaceBar]'s default.
  static const _open = 1.5;

  /// What the glyph of a button at either end takes: the filter's at the
  /// leading one, and at least the menu's at the trailing. The glyph and not
  /// the button's box, whose padding the title may run under: in a tablet's
  /// narrowest list pane the whole boxes left the title less than it needs.
  static const _ends = 2 * 40.0;

  /// The widest the title is laid out, before the open header scales it.
  static double _most(double extent) => math.max(0, extent - _ends) / _open;

  /// How wide the title is drawn in a header [extent] wide, at its largest.
  static double widthIn(BuildContext context, double extent) {
    final painter = TextPainter(
      text: TextSpan(text: L.of(context).history, style: Theme.of(context).textTheme.titleLarge),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final width = math.min(painter.width, _most(extent)) * _open;
    painter.dispose();
    return width;
  }

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: _most(extent)),
      child: FittedBox(
        fit: .scaleDown,
        child: Text(L.of(context).history, maxLines: 1),
      ),
    );
  }
}
