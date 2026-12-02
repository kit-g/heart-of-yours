part of 'exercises.dart';

class _Records extends StatefulWidget {
  final Exercise exercise;
  final Future<Map?> Function(Exercise exercise) recordsLookup;
  final Future<void> Function(String) onTapWorkout;

  const new({
    required this.exercise,
    required this.recordsLookup,
    required this.onTapWorkout,
  });

  @override
  State<_Records> createState() => _RecordsState();
}

class _RecordsState extends State<_Records> {
  /// null until the first lookup lands; then the error, or the records map —
  /// itself null when the exercise has never been performed.
  final _query = ValueNotifier<({Object? error, Map? records, _Year? year})?>(null);
  Workouts? _workouts;
  YearRecords? _yearly;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Records read the local mirror, but edits write through [Workouts] — the
    // editor a record opens sits right on top of this tab, and backing out
    // must not land on a record the edit already outdated.
    final workouts = Workouts.of(context);
    _yearly = YearRecords.maybeOf(context);
    if (!identical(_workouts, workouts)) {
      _workouts?.removeListener(_refetch);
      _workouts = workouts..addListener(_refetch);
      _refetch();
    }
  }

  @override
  void dispose() {
    _workouts?.removeListener(_refetch);
    _query.dispose();

    super.dispose();
  }

  /// Counts the reads, so one overtaken by a later read is dropped.
  int _reads = 0;

  Future<void> _refetch() async {
    final userId = Exercises.of(context).userId;
    final read = ++_reads;
    try {
      // asked for together, so the store answers both before any write queued
      // behind them: a year's best read after a set was ticked would stand
      // above an all-time record read before it
      final (records, year) = await (widget.recordsLookup(widget.exercise), _thisYear(userId)).wait;
      if (!mounted || read != _reads) return;
      _query.value = (
        error: null,
        records: records,
        // nothing all-time, nothing this year either
        year: switch (records) {
          null => null,
          Map() => year,
        },
      );
    } on ParallelWaitError<(Map?, _Year?), (AsyncError?, AsyncError?)> catch (failed) {
      final (error, _) = failed.errors;
      if (error != null) unawaited(reportToSentry(error.error, stacktrace: error.stackTrace));
      if (!mounted || read != _reads) return;
      // a failed refresh keeps what the user is reading; only a failed first
      // load has nothing better to show than the error state
      if (_query.value?.records == null) {
        _query.value = (error: error?.error ?? failed, records: null, year: null);
      }
    }
  }

  /// The year's bests (#550), or null: none provided, nobody signed in, the
  /// exercise not done since January, or the read failed. The year is an
  /// addition: its failure is reported and leaves the all-time records up.
  Future<_Year?> _thisYear(String? userId) async {
    final yearly = _yearly;
    if (yearly == null || userId == null) return null;

    final year = yearly.year;
    try {
      return switch (await yearly.of(widget.exercise, userId: userId, year: year)) {
        Map records => (year: year, records: records),
        null => null,
      };
    } catch (error, stack) {
      unawaited(reportToSentry(error, stacktrace: stack));
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: _query,
      builder: (_, query, _) {
        return switch (query) {
          null => const Center(
            child: CircularProgressIndicator(),
          ),
          (error: Object _, records: _, year: _) => const _ErrorState(),
          (error: null, records: null, year: _) => const Column(
            children: [
              _EmptyState(),
            ],
          ),
          (error: null, records: Map records, :final year) => _Content(
            exercise: widget.exercise,
            records: records,
            year: year,
            onTapWorkout: widget.onTapWorkout,
          ),
        };
      },
    );
  }
}

/// One calendar year's records, shaped as the all-time map is.
typedef _Year = ({int year, Map records});

/// One headline record's place on the tab: its key in the records map, its
/// name, its value, and the set it happened on.
typedef _Headline = ({
  String key,
  String label,
  String Function(Map record) value,
  String Function(Map record)? detail,
});

class _Content extends StatelessWidget {
  final Exercise exercise;
  final Map records;

  /// This year's bests, null when the exercise has not been done this year.
  final _Year? year;
  final Future<void> Function(String) onTapWorkout;

  const new({
    required this.exercise,
    required this.records,
    required this.year,
    required this.onTapWorkout,
  });

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final prefs = Preferences.watch(context);
    final unit = Exercises.watch(context).unitFor(exercise.id);
    final formats = RecordFormats(l: l, prefs: prefs, unit: unit, category: exercise.category);

    final headlines = _headlines(l, formats);
    final tiles = _tiles(headlines, formats);
    final yearRows = _yearRows(l, headlines, formats);
    final lifetime = _lifetime(l, formats);
    final repMaxes = switch (records['repMaxes']) {
      List rows => rows.cast<Map>(),
      _ => null,
    };

    return ListView(
      padding: const EdgeInsets.only(bottom: 16),
      children: [
        // measured off the pane, not the window: inside the iPad two-pane
        // this tab gets a fraction of what MediaQuery reports
        LayoutBuilder(
          builder: (_, constraints) {
            // 240, not less: columnsFor only ever narrows cells, and under
            // ~170pt the uppercase labels start to ellipsize
            final columns = columnsFor(constraints.maxWidth, maxExtent: 240);
            final width = (constraints.maxWidth - (columns - 1) * 8) / columns;
            return Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final tile in tiles) SizedBox(width: width, child: tile),
              ],
            );
          },
        ),
        if (year case (:final year, records: _) when yearRows.isNotEmpty) ...[
          const SizedBox(height: 16),
          _SectionTitle(l.bestOfYear('$year')),
          Card(
            margin: .zero,
            clipBehavior: .antiAlias,
            child: Column(children: yearRows),
          ),
        ],
        if (repMaxes case final rows?) ...[
          const SizedBox(height: 16),
          _SectionTitle(l.repMaxes),
          Card(
            margin: .zero,
            child: Column(
              children: [
                for (final row in rows)
                  _RepMaxRow(
                    reps: row['reps'] as int,
                    weight: formats.weight(row['weight'] as num),
                    date: formats.date(row['at'] as String),
                    onTap: () => onTapWorkout(row['workoutId'] as String),
                  ),
              ],
            ),
          ),
        ],
        if (lifetime.isNotEmpty) ...[
          const SizedBox(height: 16),
          _SectionTitle(l.allTime),
          Card(
            margin: .zero,
            child: Padding(
              padding: const .symmetric(horizontal: 12, vertical: 8),
              child: Column(
                children: [
                  for (final (name, value) in lifetime) _LifetimeRow(name: name, value: value),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  /// The headline records an exercise can hold, in the order the tab shows
  /// them, all-time and this year alike.
  List<_Headline> _headlines(L l, RecordFormats formats) {
    String setContext(Map record) {
      return switch ((record['weight'], record['reps'])) {
        (num weight, num reps) => '${formats.weight(weight)} × ${reps.toInt()}',
        (num weight, _) => formats.weight(weight),
        (_, num reps) => '× ${reps.toInt()}',
        _ => '',
      };
    }

    // the load a carry or a hold went the distance with; a run has none
    String loaded(Map record) {
      return switch (record['weight']) {
        num weight => formats.weight(weight),
        _ => '',
      };
    }

    return [
      (
        key: 'heaviest',
        label: l.maxWeight,
        value: (r) => formats.weight(r['weight'] as num),
        detail: (r) => switch (r) {
          {'reps': num reps} => '× ${reps.toInt()}',
          // a carry's or a hold's load went with a distance or a time
          {'distance': num distance} => formats.distance(distance),
          {'duration': num duration} => formats.time(duration),
          _ => '',
        },
      ),
      (
        key: 'oneRepMax',
        label: l.estimatedOneRepMax,
        value: (r) => formats.weight(r['value'] as num),
        detail: setContext,
      ),
      (key: 'bestVolume', label: l.bestSetVolume, value: (r) => formats.weight(r['value'] as num), detail: setContext),
      (
        key: 'mostReps',
        label: l.mostReps,
        value: (r) => '${(r['reps'] as num).toInt()}',
        detail: (r) => switch (r['weight']) {
          num weight => formats.weight(weight),
          _ => '',
        },
      ),
      (
        key: 'lightestAssistance',
        label: l.leastAssistance,
        value: (r) => formats.weight(r['weight'] as num),
        detail: (r) => switch (r['reps']) {
          num reps => '× ${reps.toInt()}',
          _ => '',
        },
      ),
      (
        key: 'longestDistance',
        label: l.maxDistance,
        value: (r) => formats.distance(r['distance'] as num),
        detail: loaded,
      ),
      (key: 'longestDuration', label: l.maxDuration, value: (r) => formats.time(r['duration'] as num), detail: loaded),
      (key: 'bestPace', label: l.bestPace, value: (r) => formats.pace(r['pace'] as num), detail: null),
    ];
  }

  /// What a record's second line says of it: the set it happened on, where
  /// the value alone does not say, and anything [more], with the day.
  String _detail(_Headline headline, Map record, RecordFormats formats, {String? more}) {
    return [
      if (headline.detail?.call(record) case final context? when context.isNotEmpty) context,
      formats.date(record['at'] as String),
      ?more,
    ].join(' · ');
  }

  List<_RecordTile> _tiles(List<_Headline> headlines, RecordFormats formats) {
    return [
      for (final headline in headlines)
        if (records[headline.key] case Map record)
          _RecordTile(
            label: headline.label,
            value: headline.value(record),
            detail: _detail(headline, record, formats),
            onTap: () => onTapWorkout(record['workoutId'] as String),
          ),
    ];
  }

  /// The year's best of each headline record (#550), beside the all-time
  /// ones. Empty when every one of them is the all-time record itself, set
  /// this year: the tiles above already say all of it, dates included.
  List<Widget> _yearRows(L l, List<_Headline> headlines, RecordFormats formats) {
    final bests = [
      for (final headline in headlines)
        if (year?.records[headline.key] case Map record)
          (headline: headline, record: record, standing: _standing(headline, record)),
    ];
    if (bests.every((best) => best.standing)) return const [];

    return [
      for (final (:headline, :record, :standing) in bests)
        _YearRow(
          label: headline.label,
          value: headline.value(record),
          detail: _detail(
            headline,
            record,
            formats,
            more: standing ? l.allTimeRecord : null,
          ),
          onTap: () => onTapWorkout(record['workoutId'] as String),
        ),
    ];
  }

  /// Whether the year's best is the all-time record: the same set (the fold
  /// credits a record to the first workout to reach it), or one that reads
  /// the same, a record matched again this year.
  bool _standing(_Headline headline, Map best) {
    return switch (records[headline.key]) {
      Map record => record['workoutId'] == best['workoutId'] || headline.value(record) == headline.value(best),
      _ => false,
    };
  }

  List<(String, String)> _lifetime(L l, RecordFormats formats) {
    return [
      if (records['sessions'] case num sessions) (l.sessions, '${sessions.toInt()}'),
      if (records['totalVolume'] case num volume) (l.totalVolume, formats.weight(volume)),
      if (records['totalReps'] case num reps) (l.totalReps, '${reps.toInt()}'),
      if (records['totalDuration'] case num seconds) (l.totalTime, formats.time(seconds)),
      if (records['totalDistance'] case num distance) (l.totalDistance, formats.distance(distance)),
      if (records['firstAt'] case String at) (l.firstPerformed, formats.date(at)),
    ];
  }
}

/// One record, in the workout card's hero-stat language: the number in the
/// display face and tertiary color, a tiny uppercase label, and the set it
/// happened on underneath. Tapping opens that workout, in this stack.
class _RecordTile extends StatelessWidget {
  final String label;
  final String value;
  final String detail;
  final VoidCallback onTap;

  const new({
    required this.label,
    required this.value,
    required this.detail,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final ThemeData(:textTheme, :colorScheme, :cardTheme) = Theme.of(context);

    return Card(
      margin: .zero,
      child: Tooltip(
        message: L.of(context).goToWorkout,
        child: InkWell(
          customBorder: cardTheme.shape,
          onTap: onTap,
          child: Padding(
            padding: const .all(12.0),
            child: Column(
              crossAxisAlignment: .start,
              spacing: 2,
              children: [
                Text(
                  value,
                  style: textTheme.headlineMedium?.copyWith(fontSize: 22, color: colorScheme.tertiary),
                  maxLines: 1,
                  overflow: .ellipsis,
                ),
                Text(
                  label.toUpperCase(),
                  style: textTheme.labelSmall,
                  maxLines: 1,
                  overflow: .ellipsis,
                ),
                Text(
                  detail,
                  style: textTheme.bodySmall,
                  maxLines: 1,
                  overflow: .ellipsis,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One best of the year (#550), in the rep-max table's language: quieter
/// than the all-time tiles above it, and it opens its workout the same way.
class _YearRow extends StatelessWidget {
  final String label;
  final String value;
  final String detail;
  final VoidCallback onTap;

  const new({
    required this.label,
    required this.value,
    required this.detail,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final ThemeData(:textTheme) = Theme.of(context);

    return Tooltip(
      message: L.of(context).goToWorkout,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const .symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              // as in _LifetimeRow: the words give way, the number doesn't
              Expanded(
                child: Column(
                  crossAxisAlignment: .start,
                  spacing: 2,
                  children: [
                    Text(label, style: textTheme.titleSmall),
                    Text(detail, style: textTheme.bodySmall),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Text(value, style: textTheme.bodyLarge),
            ],
          ),
        ),
      ),
    );
  }
}

class _RepMaxRow extends StatelessWidget {
  final int reps;
  final String weight;
  final String date;
  final VoidCallback onTap;

  const new({
    required this.reps,
    required this.weight,
    required this.date,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final ThemeData(:textTheme) = Theme.of(context);
    final l = L.of(context);

    return Tooltip(
      message: l.goToWorkout,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const .symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              // as in _LifetimeRow: the label gives way, the numbers don't
              Expanded(child: Text(l.repMaxCount(reps), style: textTheme.titleSmall)),
              const SizedBox(width: 12),
              Text(weight, style: textTheme.bodyLarge),
              const SizedBox(width: 12),
              Text(date, style: textTheme.bodySmall),
            ],
          ),
        ),
      ),
    );
  }
}

class _LifetimeRow extends StatelessWidget {
  final String name;
  final String value;

  const new({required this.name, required this.value});

  @override
  Widget build(BuildContext context) {
    final ThemeData(:textTheme) = Theme.of(context);

    return Padding(
      padding: const .symmetric(vertical: 4),
      // the label gives way, not the number: a long label (or a long
      // language) wraps under itself rather than pushing the value off-screen
      child: Row(
        children: [
          Expanded(child: Text(name, style: textTheme.titleSmall)),
          const SizedBox(width: 12),
          Text(value, style: textTheme.bodyMedium),
        ],
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  final String title;

  const new(this.title);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const .only(bottom: 6),
      child: Text(title, style: Theme.of(context).textTheme.titleMedium),
    );
  }
}
