part of 'history.dart';

/// History as a calendar (#609): months scrolling up into the past from the
/// current one, a marked day for each day trained.
///
/// It is the page itself, not a dialog over it, so a marked day opens its
/// workout the way a card in the list does — [onTapWorkout], pushed on a
/// phone and in the detail pane on a tablet — after asking which, on a day of
/// several (#619). [selectedId] marks the day the pane is showing.
///
/// A day is also a way in (#618): an empty past day logs a workout on it,
/// today starts or logs one, and a trained day can take another. Logging is
/// Past workouts' (#530), so it is there only while that is on; the first
/// tap of an empty past day while it was never asked about is its one ask.
/// Either can be made from a template, or from a past workout (#737): from
/// those of [sources].
///
/// [paged], it shows one month at a time instead, swiped sideways (#739): the
/// same months and days, under a header that names the month and goes to
/// another. Nothing is later than the current month, but for the months a
/// plan can go in (#871): the next one while planning, and any a plan is in.
///
/// A day to come can hold a plan (#871): ringed, it opens the plan; empty, it
/// plans one, from a template or from scratch. Planning is opt-in
/// ([Feature.dayPlans]); the first tap of a day to come while it was never
/// asked about is its one ask. Off, days to come do nothing, plans or not. A
/// plan whose day went by unstarted stays where it was, ringed.
///
/// Under History's muscle-group filter (#610) only the workouts [shows] lets
/// through mark a day. A day whose workouts it all leaves out reads as plain
/// and does nothing: it is not empty, so it never offers to log as if it were.
class HistoryCalendar extends StatefulWidget {
  /// History's workouts by month, newest first ([Workouts.byMonth]), as the
  /// page already has them.
  final Map<String, List<Workout>> byMonth;

  /// Which workouts mark their day, under History's filter (#610); null, all.
  final bool Function(Workout)? shows;

  /// What workouts trained (#610), for the colours a day wears (#617): its
  /// muscle families, busiest first, up to three, with a key above the
  /// weekdays. Null — the library not read yet, or a caller with none — and
  /// days are marked without colour.
  final WorkoutGroups? trained;

  final void Function(Workout)? onTapWorkout;

  /// Id of the workout open in the detail pane; null in compact.
  final String? selectedId;

  /// The month list's controller: History's own, so a navbar re-tap brings
  /// the current month back. Without one the calendar keeps its own.
  final ScrollController? controller;

  /// One month at a time (#739), turned by [pages]: History's own controller,
  /// as [controller] is, and the calendar's own without one.
  final bool paged;
  final PageController? pages;

  /// One column of months however wide the calendar is: beside a pane, open
  /// or still closing, where the months would otherwise be a grid (#787).
  final bool single;

  /// Whether older history can still come, for the paged months, which have a
  /// page for it: what the server says ([Workouts.hasMoreHistory]), unless
  /// the page knows better.
  final bool? older;

  /// Logs a workout that already happened, on the given day (#618).
  final void Function(DateTime day)? onLogOn;

  /// Starts a new workout now (#618). Offered on today, while none is going.
  final VoidCallback? onStartWorkout;

  /// What a workout can be made from (#737): only what there is any of.
  final Set<DaySource> sources;

  /// Makes a workout from a source: started now, or logged [on] a past day.
  final void Function(DaySource source, {DateTime? on})? onMakeFrom;

  /// The days planned (#871), by date: shown while planning is on.
  final Map<DateTime, DayPlan> plans;

  /// Opens a planned day's plan (#871).
  final void Function(DayPlan plan)? onOpenPlan;

  /// Plans a workout for a day to come (#871): from one of the lifter's
  /// templates, or built from scratch.
  final void Function(DateTime day, {required bool fromTemplate})? onPlan;

  const new({
    super.key,
    required this.byMonth,
    this.shows,
    this.trained,
    this.onTapWorkout,
    this.selectedId,
    this.controller,
    this.paged = false,
    this.pages,
    this.single = false,
    this.older,
    this.onLogOn,
    this.onStartWorkout,
    this.sources = const {},
    this.onMakeFrom,
    this.plans = const {},
    this.onOpenPlan,
    this.onPlan,
  });

  @override
  State<HistoryCalendar> createState() => _HistoryCalendarState();
}

class _HistoryCalendarState extends State<HistoryCalendar> {
  // a plain flag: it only debounces a request and must never cause a frame
  bool _pageScheduled = false;
  final _ownController = ScrollController();
  final _ownPages = PageController();

  /// The scrolling months as built, by their key, so one can be found again
  /// when the lines are remade (#787); their columns and width as last built,
  /// and the calendar's place among them.
  final _monthKeys = <String, GlobalKey>{};
  int? _columns;
  double? _width;
  final _place = _Place();

  /// Today, on the user's clock: what a day's tap does turns on it (#618), so
  /// it moves at midnight and on coming back to the app, not only on a build.
  final _today = ValueNotifier(DateUtils.dateOnly(clock.now()));
  Timer? _midnight;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _turnTheDay);
    _scheduleMidnight();
  }

  @override
  void dispose() {
    _midnight?.cancel();
    _lifecycle.dispose();
    _today.dispose();
    _ownController.dispose();
    _ownPages.dispose();
    super.dispose();
  }

  void _turnTheDay() {
    _today.value = DateUtils.dateOnly(clock.now());
    _scheduleMidnight();
  }

  void _scheduleMidnight() {
    _midnight?.cancel();
    final now = clock.now();
    final next = DateTime(now.year, now.month, now.day + 1);
    _midnight = Timer(next.difference(now), _turnTheDay);
  }

  void _loadOlder(Workouts workouts) {
    if (_pageScheduled || workouts.loadingMoreHistory || workouts.historyPageError || !workouts.hasMoreHistory) return;
    _pageScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pageScheduled = false;
      if (!mounted) return;
      final current = Workouts.of(context);
      if (!current.loadingMoreHistory && !current.historyPageError && current.hasMoreHistory) {
        current.loadMoreHistory();
      }
    });
  }

  /// The month in the middle of the calendar as it was last laid out; of a
  /// line of them, the newest.
  String? _centred() {
    final shown = [
      for (final MapEntry(:key, :value) in _monthKeys.entries)
        if (value.currentContext?.findRenderObject() case final RenderBox box when box.attached && box.hasSize)
          (key, box),
    ];
    final RenderObject? viewport = switch (shown.firstOrNull) {
      (_, final RenderBox box) => RenderAbstractViewport.maybeOf(box),
      null => null,
    };
    if (viewport is! RenderBox) return null;
    final middle = viewport.size.height / 2;
    double off(RenderBox box) {
      final top = box.localToGlobal(Offset.zero, ancestor: viewport).dy;
      final bottom = top + box.size.height;
      return switch (top <= middle && middle <= bottom) {
        true => 0,
        false => math.min((top - middle).abs(), (bottom - middle).abs()),
      };
    }

    final nearest = shown.map((month) => (month.$1, off(month.$2))).toList()
      ..sort(
        (one, two) => switch (one.$2.compareTo(two.$2)) {
          0 => two.$1.compareTo(one.$1),
          final byDistance => byDistance,
        },
      );
    return nearest.firstOrNull?.$1;
  }

  /// Keeps the calendar's place when its lines are remade (#787): [columns]
  /// or [width] changed, as a day is picked, the pane closes or the device
  /// turns. The month of the workout picked is brought back into view, or the
  /// one that was in the middle of it. [count] months back from [newest].
  void _keepPlace(int columns, double width, {required DateTime newest, required int count}) {
    final controller = widget.controller ?? _ownController;
    final remade = _columns != null && (columns != _columns || width != _width);
    _columns = columns;
    _width = width;
    if (!remade) return;
    final picked = widget.byMonth.entries
        .where((month) => month.value.any((workout) => workout.id == widget.selectedId))
        .map((month) => month.key)
        .firstOrNull;
    // read off the calendar as it stood, before it is laid out anew
    final anchor = picked ?? _place.pending ?? _centred();
    if (anchor is! String) return;
    int lineOf(String key) {
      final month = DateTime.parse('$key-01');
      return ((newest.year - month.year) * 12 + newest.month - month.month) ~/ columns;
    }

    final lines = (count / columns).ceil();
    final index = lineOf(anchor);
    if (index < 0 || index >= lines) return;
    _place.keep(
      controller,
      anchor: anchor,
      find: () => _monthKeys[anchor]?.currentContext,
      index: index,
      count: lines,
      built: () => _monthKeys.entries
          .where((month) => month.value.currentContext != null)
          .map((month) => lineOf(month.key))
          .firstOrNull,
      centred: true,
    );
  }

  /// The first tap of an empty past day while Past workouts was never asked
  /// about: the ask. On yes the day goes on to logging, or to the ways to.
  Future<bool> _ask() {
    final L(:pastWorkoutsOfferTitle, :pastWorkoutsOfferBody) = L.of(context);
    return askInSheet(
      context,
      .pastWorkouts,
      icon: Icons.more_time_rounded,
      title: pastWorkoutsOfferTitle,
      body: pastWorkoutsOfferBody,
      offerKey: AppKeys.pastWorkoutsOffer,
      acceptKey: AppKeys.pastWorkoutsAccept,
      declineKey: AppKeys.pastWorkoutsDecline,
    );
  }

  /// The first tap of a day to come while planning was never asked about
  /// (#871): the ask. On yes the day goes on to planning.
  Future<bool> _askToPlan() {
    final L(:dayPlansOfferTitle, :dayPlansOfferBody) = L.of(context);
    return askInSheet(
      context,
      .dayPlans,
      icon: Feature.dayPlans.icon,
      title: dayPlansOfferTitle,
      body: dayPlansOfferBody,
      offerKey: AppKeys.dayPlansOffer,
      acceptKey: AppKeys.dayPlansAccept,
      declineKey: AppKeys.dayPlansDecline,
    );
  }

  @override
  Widget build(BuildContext context) {
    final workouts = Workouts.watch(context);
    final preferences = Preferences.watch(context);
    final byMonth = widget.byMonth;
    final logs = preferences.isOn(.pastWorkouts);
    final planning = preferences.isOn(.dayPlans) && widget.onPlan != null;
    final actions = (
      open: widget.onTapWorkout,
      log: widget.onLogOn,
      logs: logs && widget.onLogOn != null,
      askToLog: switch ((widget.onLogOn, !logs && preferences.shouldOffer(.pastWorkouts))) {
        (void Function(DateTime) _, true) => _ask,
        _ => null,
      },
      // one workout at a time: with one going, its button is the way there
      start: workouts.hasActiveWorkout ? null : widget.onStartWorkout,
      sources: switch (widget.onMakeFrom) {
        Function _ => widget.sources,
        null => const <DaySource>{},
      },
      makeFrom: widget.onMakeFrom,
      // while older pages are still to come, a day before the oldest workout
      // here may hold one not fetched yet: not a day to log on as if empty
      loadedFrom: switch ((workouts.hasMoreHistory, byMonth.values.lastOrNull?.lastOrNull)) {
        (true, final Workout oldest) => DateUtils.dateOnly(oldest.start.toLocal()),
        (true, null) => DateUtils.dateOnly(clock.now()),
        (false, _) => null,
      },
      // off, a plan is not there to open: the calendar is as it was before
      // plans were built
      openPlan: preferences.isOn(.dayPlans) ? widget.onOpenPlan : null,
      // whatever the switch says: a yes to the ask plans the day it was asked on
      plan: widget.onPlan,
      planning: planning,
      askToPlan: switch ((widget.onPlan, !planning && preferences.shouldOffer(.dayPlans))) {
        (void Function(DateTime, {required bool fromTemplate}) _, true) => _askToPlan,
        _ => null,
      },
      plansFromTemplate: widget.sources.contains(DaySource.template),
    );

    return ValueListenableBuilder<DateTime>(
      valueListenable: _today,
      builder: (context, today, _) => _months(context, workouts, preferences, actions, today),
    );
  }

  Widget _months(
    BuildContext context,
    Workouts workouts,
    Preferences preferences,
    _DayActions actions,
    DateTime today,
  ) {
    final byMonth = widget.byMonth;
    final dates = byMonth.keys.map((key) => DateTime.parse('$key-01')).toList()..sort();
    // the page can stay open across a month's end: today moves it on
    final latest = DateTime(today.year, today.month);
    // paged, nothing is later than the current month (#739)
    final newest = !widget.paged && dates.isNotEmpty && dates.last.isAfter(latest) ? dates.last : latest;
    final oldest = switch (dates.firstOrNull) {
      final DateTime first when first.isBefore(newest) => first,
      _ => newest,
    };
    final count = (newest.year - oldest.year) * 12 + newest.month - oldest.month + 1;
    // months to come (#871): the next one while planning is on, so the
    // month's last day still has days to come after it, and as far as the
    // latest plan, wherever a move put it. Not while planning is still to be
    // asked about: the calendar is as it was until the yes
    final furthest = [
      if (actions.plan != null && actions.planning) DateTime(newest.year, newest.month + 1),
      if (actions.openPlan != null)
        for (final day in widget.plans.keys) DateTime(day.year, day.month),
    ].fold(newest, (latest, month) => month.isAfter(latest) ? month : latest);
    final ahead = (furthest.year - newest.year) * 12 + furthest.month - newest.month;
    final locale = L.of(context).localeName;
    // the user's first day (#339), counted the way Material's calendars do:
    // 0 is Sunday, so a DateTime weekday maps over by its remainder
    final firstWeekday = preferences.firstWeekday % 7;

    Widget tail() {
      return _HistoryTail(
        loading: workouts.loadingMoreHistory,
        error: workouts.historyPageError,
        hasMore: workouts.hasMoreHistory,
        onRetry: () => workouts.loadMoreHistory(),
      );
    }

    Widget month(DateTime month) {
      final key = DateFormat('yyyy-MM').format(month);
      // newest first, as byMonth has them; a workout counts on the
      // day it started, even one that ran past midnight
      final sessions = byMonth[key] ?? const <Workout>[];
      final shown = switch (widget.shows) {
        final bool Function(Workout) shows => sessions.where(shows).toList(),
        null => sessions,
      };
      final days = {
        for (final day in shown.map(_dayOf).toSet()) day: shown.where((workout) => _dayOf(workout) == day).toList(),
      };
      final built = _CalendarMonth(
        key: ValueKey(key),
        month: month,
        titled: !widget.paged,
        days: days,
        families: switch (widget.trained) {
          final WorkoutGroups trained => {
            for (final MapEntry(key: day, value: workouts) in days.entries)
              day: _ranked(trained.setsByFamily(workouts)),
          },
          null => const {},
        },
        // trained, but none of it under the filter
        hidden: sessions.map(_dayOf).toSet().difference(days.keys.toSet()),
        plans: switch (actions.openPlan) {
          Function _ => {
            for (final MapEntry(key: date, value: plan) in widget.plans.entries)
              if (date.year == month.year && date.month == month.month) date.day: plan,
          },
          null => const {},
        },
        firstWeekday: firstWeekday,
        selectedId: widget.selectedId,
        actions: actions,
        today: today,
      );
      return switch (widget.paged) {
        true => built,
        // found again by its key when the lines are remade
        false => KeyedSubtree(key: _monthKeys.putIfAbsent(key, GlobalKey.new), child: built),
      };
    }

    final weekdays = Padding(
      padding: const .symmetric(horizontal: 4, vertical: 12),
      child: Row(
        children: List.generate(7, (index) {
          final day = DateTime(2024, 1, 7 + (firstWeekday + index) % 7);
          return Expanded(
            child: Semantics(
              container: true,
              label: DateFormat.EEEE(locale).format(day),
              excludeSemantics: true,
              child: Text(DateFormat.EEEEE(locale).format(day), textAlign: .center),
            ),
          );
        }),
      ),
    );

    // Measured and capped: a seven-column grid stretched across a tablet's
    // pane is all gaps, so a month keeps phone proportions. Where the page
    // has the width for more than one, the months are a grid (#787), each
    // column with the weekdays over it; with one column or several it is the
    // same tree, so the list of months keeps its scroll through the change.
    //
    // Read as the one column is: older above, the current month last, at the
    // foot, where the calendar opens. A month keeps its column all the way
    // up, so the oldest line is the short one.
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = switch (widget.paged || widget.single) {
          true => 1,
          // as many as there is room for, and never more than there are
          // months to put in them: a first month alone is centred, as it was
          false => math.min(
            count + ahead,
            columnsFor(constraints.maxWidth, maxExtent: calendarWidth, minExtent: _monthMinWidth),
          ),
        };
        if (!widget.paged) _keepPlace(columns, constraints.maxWidth, newest: newest, count: count);
        // the gap between months side by side, out of what the months leave:
        // it never costs a column
        final gap = switch (columns) {
          1 => 0.0,
          _ => math.max(0.0, math.min(_monthGap, (constraints.maxWidth - columns * _monthMinWidth) / (columns - 1))),
        };
        final lines = (count / columns).ceil();
        // Capped as one column is: where the floor holds the count under what
        // the cap asks for (two months in a portrait tablet's 834pt), the
        // months keep their width and the grid centres.
        return Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: columns * calendarWidth + (columns - 1) * gap),
            child: Column(
              children: [
                // always there, so nothing below it moves when the colours arrive
                const Padding(
                  padding: .fromLTRB(12, 8, 12, 0),
                  child: FamilyLegend(),
                ),
                // paged, right over the days, under the month's name
                if (!widget.paged)
                  Row(
                    spacing: gap,
                    children: [
                      Expanded(child: weekdays),
                      // the same seven again over each further column: drawn,
                      // and read out once
                      ...List.filled(columns - 1, Expanded(child: ExcludeSemantics(child: weekdays))),
                    ],
                  ),
                Expanded(
                  child: switch (widget.paged) {
                    true => _MonthPages(
                      pages: widget.pages ?? _ownPages,
                      newest: furthest,
                      count: count + ahead,
                      ahead: ahead,
                      today: today,
                      // older ones are still to come: a page after the oldest
                      // month brings them
                      more: widget.older ?? workouts.hasMoreHistory,
                      onOldest: () => _loadOlder(workouts),
                      weekdays: weekdays,
                      tail: tail,
                      month: month,
                    ),
                    // the current month at the foot, where the calendar opens;
                    // months to come below it, a scroll further down (#871)
                    false => CustomScrollView(
                      controller: widget.controller ?? _ownController,
                      reverse: true,
                      center: ahead > 0 ? _present : null,
                      slivers: [
                        if (ahead > 0)
                          SliverPadding(
                            padding: const .only(bottom: 72),
                            sliver: SliverList.builder(
                              itemCount: (ahead / columns).ceil(),
                              itemBuilder: (context, index) => Row(
                                crossAxisAlignment: .start,
                                spacing: gap,
                                // months on from the current one, the nearest of the line first
                                children: List.generate(columns, (place) {
                                  final on = index * columns + place + 1;
                                  return Expanded(
                                    child: on <= ahead
                                        ? month(DateTime(newest.year, newest.month + on))
                                        : const SizedBox.shrink(),
                                  );
                                }),
                              ),
                            ),
                          ),
                        SliverPadding(
                          key: _present,
                          // clear of the active workout's button, over the current month
                          padding: const .only(bottom: 72),
                          sliver: SliverList.builder(
                            itemCount: lines + 1,
                            itemBuilder: (context, index) {
                              if (index >= lines - 1) _loadOlder(workouts);
                              if (index == lines) return tail();
                              return Row(
                                crossAxisAlignment: .start,
                                spacing: gap,
                                // months back from the newest, the oldest of the line first
                                children: List.generate(columns, (place) {
                                  final back = (index + 1) * columns - 1 - place;
                                  return Expanded(
                                    child: back < count
                                        ? month(DateTime(newest.year, newest.month - back))
                                        : const SizedBox.shrink(),
                                  );
                                }),
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Between months side by side: wide enough that a month's last column
/// doesn't read as the next one's first, with no rule drawn down the page.
const _monthGap = 32.0;

/// The sliver of months up to the current one: the scroll's centre where
/// months to come sit below it (#871).
const _present = ValueKey('calendar-present');

/// The narrowest a month gets where several share a line (#787): seven days,
/// each a tap target wide, and the month's own 4pt either side.
const _monthMinWidth = 7 * 48.0 + 8;

class _CalendarMonth extends StatelessWidget {
  final DateTime month;
  final Map<int, List<Workout>> days;

  /// The muscle families each day trained, busiest first (#617).
  final Map<int, List<MuscleFamily>> families;

  /// Days trained whose workouts the filter all leaves out (#610).
  final Set<int> hidden;

  /// The month's planned days (#871), by day of the month.
  final Map<int, DayPlan> plans;
  final int firstWeekday;
  final String? selectedId;
  final _DayActions actions;
  final DateTime today;

  /// Whether it says its own name: not where what is around it does (#739).
  final bool titled;

  const new({
    super.key,
    this.titled = true,
    required this.month,
    required this.days,
    this.families = const {},
    this.hidden = const {},
    this.plans = const {},
    required this.firstWeekday,
    required this.actions,
    required this.today,
    this.selectedId,
  });

  @override
  Widget build(BuildContext context) {
    final locale = L.of(context).localeName;
    final theme = Theme.of(context);
    final offset = (month.weekday % 7 - firstWeekday + 7) % 7;
    final length = DateTime(month.year, month.month + 1, 0).day;
    final rows = ((offset + length) / 7).ceil();
    return Padding(
      padding: .fromLTRB(4, titled ? 16 : 0, 4, 16),
      child: Column(
        crossAxisAlignment: .start,
        children: [
          if (titled)
            Padding(
              padding: const .fromLTRB(12, 0, 12, 16),
              child: Text(DateFormat.yMMM(locale).format(month), style: theme.textTheme.titleLarge),
            ),
          ...List.generate(
            rows,
            (row) => Row(
              children: List.generate(7, (column) {
                final day = row * 7 + column - offset + 1;
                if (day < 1 || day > length) return const Expanded(child: SizedBox(height: 48));
                final date = DateTime(month.year, month.month, day);
                final label = DateFormat.yMMMMEEEEd(locale).format(date);
                final number = Text('$day', style: theme.textTheme.bodyLarge);
                return Expanded(
                  child: SizedBox(
                    height: 52,
                    child: _CalendarDay(
                      date: date,
                      label: label,
                      sessions: days[day] ?? const [],
                      families: families[day] ?? const [],
                      filteredOut: hidden.contains(day),
                      plan: plans[day],
                      when: switch (date.compareTo(today)) {
                        < 0 => .past,
                        0 => .today,
                        _ => .future,
                      },
                      selectedId: selectedId,
                      actions: actions,
                      child: number,
                    ),
                  ),
                );
              }),
            ),
          ),
        ],
      ),
    );
  }
}

/// The day of the month a workout counts on: the one it started, on the
/// user's clock — a start is UTC.
int _dayOf(Workout workout) => workout.start.toLocal().day;

/// The families a day trained, from its sets per family: the busiest first,
/// ties in [MuscleFamily] order. All of them are read out; three are drawn.
List<MuscleFamily> _ranked(Map<MuscleFamily, int> sets) {
  return sets.keys.toList()..sort(
    (one, two) => switch (sets[two]!.compareTo(sets[one]!)) {
      0 => one.index.compareTo(two.index),
      final bySets => bySets,
    },
  );
}

/// As many dots as fit under a day's number.
const _dotsADay = 3;

/// What a day can do besides show what it holds (#618), the same for every
/// day of the calendar:
/// - [open]: open one of its workouts;
/// - [log]: log a workout on it, while [logs]: Past workouts is on;
/// - [askToLog]: the one ask for Past workouts, while it was never asked
///   about — offered only by an empty past day, which logs on a yes;
/// - [start]: start a workout now, while none is going — offered only today;
/// - [makeFrom]: either, from one of [sources] (#737): what starts today, and
///   is logged on a day past, so it is there where starting or logging is;
/// - [loadedFrom]: while older history is still to come, the first day known
///   whole. A day before it may hold workouts not fetched yet, so it never
///   offers logging as if it were empty;
/// - [openPlan]: open a day's plan (#871), while planning is on;
/// - [plan]: plan a day to come, from a template when [plansFromTemplate];
///   offered while [planning] is on, or after a yes to [askToPlan];
/// - [askToPlan]: the one ask for planning, while it was never asked about —
///   offered only by an empty day to come, which plans on a yes.
typedef _DayActions = ({
  void Function(Workout)? open,
  void Function(DateTime day)? log,
  bool logs,
  Future<bool> Function()? askToLog,
  VoidCallback? start,
  Set<DaySource> sources,
  void Function(DaySource source, {DateTime? on})? makeFrom,
  DateTime? loadedFrom,
  void Function(DayPlan plan)? openPlan,
  void Function(DateTime day, {required bool fromTemplate})? plan,
  bool planning,
  Future<bool> Function()? askToPlan,
  bool plansFromTemplate,
});

/// Where a day falls, against today.
enum _When { past, today, future }

/// What a workout can be made from, on a calendar day (#737).
enum DaySource {
  /// One of the lifter's own templates.
  template,

  /// A workout already in their history, copied into a new one.
  workout,
}

/// What a day's list offers after its workouts.
enum _Extra { start, log, fromTemplate, fromWorkout }

/// One day of the calendar.
///
/// A day trained is filled, and outlined while the detail pane shows one of
/// its workouts; it is marked whether or not it opens anything. One workout
/// carries a check, several their count (#619).
///
/// Tapped (#618):
/// - one workout, and nothing else to offer: opens it;
/// - anything more — several workouts, today's start, another to log — opens
///   a short list: the workouts earliest first, then the rest;
/// - an empty past day logs a workout on it, or asks first (see [_DayActions]):
///   straight away, unless there is something to make it from (#737), which
///   opens the list too;
/// - a planned day with nothing else on it opens its plan (#871); one with
///   workouts lists the plan among them;
/// - an empty day to come plans one, or asks first, while planning is on or
///   still to be asked about; otherwise it does nothing.
class _CalendarDay extends StatelessWidget {
  final DateTime date;

  /// The day, as read out: its full date.
  final String label;

  /// The day's workouts, newest first, as History holds them: those the
  /// filter lets through, while one is set (#610).
  final List<Workout> sessions;

  /// Whether the day holds workouts the filter all leaves out (#610).
  final bool filteredOut;

  /// The muscle families the day trained, busiest first (#617): every one
  /// read out by name after the day, the first [_dotsADay] drawn.
  final List<MuscleFamily> families;
  final _When when;

  /// The workout open in the detail pane, if any.
  final String? selectedId;
  final _DayActions actions;
  final Widget child;

  /// What is planned for the day (#871), while plans are shown.
  final DayPlan? plan;

  const new({
    required this.date,
    required this.label,
    required this.sessions,
    this.filteredOut = false,
    this.families = const [],
    required this.when,
    required this.actions,
    required this.child,
    this.selectedId,
    this.plan,
  });

  /// Whether the day is known whole: false for one before the oldest page
  /// fetched so far.
  bool get _known => switch (actions.loadedFrom) {
    final DateTime from => !date.isBefore(from),
    null => true,
  };

  /// What the day offers beside its workouts, logging among it while [logs].
  List<_Extra> _extras({required bool logs}) {
    final starts = when == .today && actions.start != null;
    final takesLog = logs && when != .future && _known;
    // today it starts, whether or not today takes a log too
    final makes = switch (when) {
      .today => starts,
      .past => takesLog,
      .future => false,
    };
    final sources = [
      if (makes && actions.sources.contains(DaySource.template)) _Extra.fromTemplate,
      if (makes && actions.sources.contains(DaySource.workout)) _Extra.fromWorkout,
    ];
    // right after what they are another way to do
    return [
      if (starts) ...[.start, ...sources],
      if (takesLog) .log,
      if (!starts) ...sources,
    ];
  }

  /// An empty day to come being planned (#871): from a template or from
  /// scratch, picked from a short list; from scratch at once when there is no
  /// template to plan from.
  Future<void> _plan(BuildContext context) async {
    final plan = actions.plan;
    if (plan == null) return;
    if (!actions.plansFromTemplate) return plan(date, fromTemplate: false);
    final l = L.of(context);
    final picked = await showMenu<bool>(
      context: context,
      position: menuOver(context, context.findRenderObject()! as RenderBox),
      constraints: const BoxConstraints(minWidth: 200, maxWidth: 280),
      items: [
        optionItem(
          true,
          key: AppKeys.calendarPlanFromTemplate,
          icon: Icons.playlist_add_rounded,
          title: l.planFromTemplate,
        ),
        optionItem(
          false,
          key: AppKeys.calendarPlanFromScratch,
          icon: Icons.edit_note_rounded,
          title: l.planFromScratch,
        ),
      ],
    );
    if (picked != null) plan(date, fromTemplate: picked);
  }

  Future<void> _askThenPlan(BuildContext context, Future<bool> Function() ask) async {
    if (await ask() && context.mounted) await _plan(context);
  }

  /// An empty past day taking a log: at once, or from a list of the ways to.
  void _log(BuildContext context) {
    switch (_extras(logs: true)) {
      case [.log]:
        actions.log?.call(date);
      case final extras:
        _choose(context, extras);
    }
  }

  Future<void> _askThenLog(BuildContext context, Future<bool> Function() ask) async {
    if (await ask() && context.mounted) _log(context);
  }

  Future<void> _choose(BuildContext context, List<_Extra> extras) async {
    final l = L.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final localizations = MaterialLocalizations.of(context);
    final h24 = MediaQuery.alwaysUse24HourFormatOf(context);
    final open = actions.open;
    // a workout is listed only where it opens: a row that does nothing is dead
    final listed = open == null ? const <Workout>[] : sessions;
    final checks = listed.any((each) => each.id == selectedId);

    Widget entry(Workout workout) {
      return Column(
        crossAxisAlignment: .start,
        mainAxisSize: .min,
        children: [
          Text(
            workout.name ?? l.defaultWorkoutName(workout.start),
            maxLines: 1,
            overflow: .ellipsis,
            style: textTheme.bodyLarge,
          ),
          Text(
            localizations.formatTimeOfDay(
              TimeOfDay.fromDateTime(workout.start.toLocal()),
              alwaysUse24HourFormat: h24,
            ),
            style: textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
          ),
        ],
      );
    }

    // checked only while the pane shows one of them: a check column with
    // nothing in it is an empty gutter on every row; and while it is there,
    // every row takes it, so the rows line up
    PopupMenuEntry<Object> item(Object value, Widget child, {Key? key, bool checked = false}) {
      return switch (checks) {
        true => CheckedPopupMenuItem<Object>(key: key, value: value, checked: checked, child: child),
        false => PopupMenuItem<Object>(key: key, value: value, child: child),
      };
    }

    final picked = await showMenu<Object>(
      context: context,
      position: menuOver(context, context.findRenderObject()! as RenderBox),
      constraints: const BoxConstraints(minWidth: 200, maxWidth: 280),
      items: [
        for (final workout in listed.reversed) item(workout, entry(workout), checked: workout.id == selectedId),
        if (plan case final DayPlan plan)
          item(
            plan,
            Column(
              crossAxisAlignment: .start,
              mainAxisSize: .min,
              children: [
                Text(
                  plan.template.name ?? l.defaultWorkoutName(),
                  maxLines: 1,
                  overflow: .ellipsis,
                  style: textTheme.bodyLarge,
                ),
                Text(
                  l.plannedOn(DateFormat.MMMd(l.localeName).format(plan.day)),
                  style: textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        if ((listed.isNotEmpty || plan != null) && extras.isNotEmpty) const PopupMenuDivider(),
        for (final extra in extras)
          item(
            extra,
            key: switch (extra) {
              .start => AppKeys.calendarStart,
              .log => AppKeys.calendarLog,
              .fromTemplate => AppKeys.calendarFromTemplate,
              .fromWorkout => AppKeys.calendarFromWorkout,
            },
            Text(switch ((extra, sessions.isEmpty)) {
              (.start, _) => l.startNewWorkout,
              (.log, true) => l.calendarLogOnDay,
              (.log, false) => l.calendarAddAnother,
              (.fromTemplate, _) => l.calendarFromTemplate,
              (.fromWorkout, _) => l.calendarFromWorkout,
            }),
          ),
      ],
    );
    switch (picked) {
      case Workout workout:
        open?.call(workout);
      case DayPlan plan:
        actions.openPlan?.call(plan);
      case _Extra.start:
        actions.start?.call();
      case _Extra.log:
        actions.log?.call(date);
      case _Extra.fromTemplate:
        _makeFrom(.template);
      case _Extra.fromWorkout:
        _makeFrom(.workout);
    }
  }

  void _makeFrom(DaySource source) {
    actions.makeFrom?.call(
      source,
      on: switch (when) {
        .past => date,
        .today || .future => null,
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final day = switch (when) {
      .today => l.calendarDayToday(label),
      .past || .future => label,
    };
    final extras = _extras(logs: actions.logs);
    final open = actions.open;
    // one choice of what the day says and does
    final openPlan = actions.openPlan;
    final planned = plan;
    final planName = planned?.template.name ?? l.defaultWorkoutName();
    // a trained day says its plan too, where it shows one
    String trained(int count) => switch (planned) {
      DayPlan _ => l.calendarDayPlanned(l.calendarDayWorkouts(day, count), planName),
      null => l.calendarDayWorkouts(day, count),
    };
    final (String spoken, VoidCallback? onTap) = switch ((sessions, extras)) {
      ([final Workout only], []) when open != null && planned == null => (l.calendarDayEdit(day), () => open(only)),
      ([_, ...], _) when open != null || extras.isNotEmpty || planned != null => (
        trained(sessions.length),
        () => _choose(context, extras),
      ),
      ([_, ...], _) => (trained(sessions.length), null),
      // trained, but nothing the filter lets through: plain, today too
      ([], _) when filteredOut => (day, null),
      // a plan on an otherwise empty day, gone by or to come: the plan, or,
      // where the day offers more (a log, a start), the list with it in it
      ([], []) when planned != null && openPlan != null => (
        l.calendarDayPlanned(day, planName),
        () => openPlan(planned),
      ),
      ([], _) when planned != null && openPlan != null => (
        l.calendarDayPlanned(day, planName),
        () => _choose(context, extras),
      ),
      ([], _) => switch (when) {
        .past when !_known => (day, null),
        .past => switch ((actions.logs, actions.askToLog)) {
          (true, _) => (l.calendarDayLog(day), () => _log(context)),
          (false, final ask?) => (l.calendarDayLog(day), () => _askThenLog(context, ask)),
          (false, null) => (day, null),
        },
        .today when extras.isNotEmpty => (day, () => _choose(context, extras)),
        .future => switch ((actions.planning, actions.askToPlan)) {
          (true, _) => (l.calendarDayPlan(day), () => _plan(context)),
          (false, final ask?) => (l.calendarDayPlan(day), () => _askThenPlan(context, ask)),
          (false, null) => (day, null),
        },
        .today => (day, null),
      },
    };

    // an empty day that does nothing is only its number: no ink, no button,
    // and nothing to build on every tick of an active workout
    if (sessions.isEmpty && onTap == null) {
      return Semantics(
        container: true,
        label: spoken,
        excludeSemantics: true,
        child: Center(child: child),
      );
    }

    final ThemeData(:textTheme, colorScheme: ColorScheme(:primary, :onPrimary, :surfaceContainerHighest)) = Theme.of(
      context,
    );
    final several = sessions.length > 1;
    final selected = sessions.any((workout) => workout.id == selectedId);

    return Semantics(
      container: true,
      button: onTap != null,
      selected: selected,
      label: spoken,
      // what the day trained, by name: its colours are not read out (#617)
      value: switch (families) {
        [] => null,
        _ => families.map((family) => family.label(l)).join(', '),
      },
      onTap: onTap,
      excludeSemantics: true,
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Center(
          child: switch (sessions) {
            [] when planned != null => PlannedRing(child: child),
            [] => child,
            _ => Stack(
              clipBehavior: .none,
              children: [
                Container(
                  width: 42,
                  height: 42,
                  alignment: .center,
                  decoration: BoxDecoration(
                    color: surfaceContainerHighest,
                    shape: .circle,
                    border: selected ? .all(color: primary, width: 2) : null,
                  ),
                  // a plan still there on a day trained (#871): ringed as well
                  child: planned != null ? PlannedRing(child: child) : child,
                ),
                // what it trained, by colour, under the number (#617)
                if (families.isNotEmpty)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 3,
                    child: Row(
                      mainAxisAlignment: .center,
                      spacing: 2,
                      children: [for (final family in families.take(_dotsADay)) FamilyDot(family, size: 5)],
                    ),
                  ),
                Positioned(
                  right: -2,
                  top: -2,
                  // grows with the count's text, so a large text size never
                  // clips it
                  child: Container(
                    constraints: const BoxConstraints(minWidth: 18, minHeight: 18),
                    padding: several ? const .symmetric(horizontal: 4, vertical: 2) : .zero,
                    alignment: .center,
                    decoration: BoxDecoration(color: primary, borderRadius: const .all(.circular(9))),
                    child: switch (several) {
                      true => Text(
                        '${sessions.length}',
                        style: textTheme.labelSmall?.copyWith(color: onPrimary, fontWeight: .w700, height: 1),
                      ),
                      false => Icon(Icons.check, size: 14, color: onPrimary),
                    },
                  ),
                ),
              ],
            ),
          },
        ),
      ),
    );
  }
}
