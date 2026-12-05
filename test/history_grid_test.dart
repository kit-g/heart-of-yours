import 'package:clock/clock.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart/presentation/routes/history/history.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart/presentation/widgets/responsive/metrics.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart' hide Page;
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';
import 'support/harness.dart';

/// History on a wide page (#787): its cards and its calendar's months are
/// grids there, one column again beside an open pane, and a phone's as it was.
void main() {
  Exercise exercise(String id, String name, String target, String group) => Exercise.fromJson({
    'id': id,
    'name': name,
    'category': 'Barbell',
    'target': target,
    'muscles': {
      'primary': {
        'ids': <String>[],
        'groups': [group],
      },
    },
  });
  final bench = exercise('bench', 'Bench Press', 'Chest', 'chest');
  final squat = exercise('squat', 'Squat', 'Legs', 'legs');

  final now = DateTime(2026, 11, 20, 12);
  void testGrid(String description, WidgetTesterCallback body) {
    testWidgets(description, (tester) => withClock(Clock.fixed(now), () => body(tester)));
  }

  Workout finished(String name, Exercise exercise, DateTime start) {
    final workout = Workout(name: name)
      ..start = start
      ..add(exercise);
    workout.completeAllSets();
    return workout..finish(start.add(const Duration(hours: 1)));
  }

  // November holds four, newest first; October two; August one
  final november = [
    finished('Nov 12', bench, DateTime(2026, 11, 12, 9)),
    finished('Nov 9', squat, DateTime(2026, 11, 9, 9)),
    finished('Nov 6', bench, DateTime(2026, 11, 6, 9)),
    finished('Nov 3', squat, DateTime(2026, 11, 3, 9)),
  ];
  final october = [
    finished('Oct 20', bench, DateTime(2026, 10, 20, 9)),
    finished('Oct 2', squat, DateTime(2026, 10, 2, 9)),
  ];
  final august = finished('Aug 8', bench, DateTime(2026, 8, 8, 9));
  final history = [...november, ...october, august];

  const phone = Size(390, 844);
  const tablet = Size(1194, 834);
  const portrait = Size(834, 1194);
  // wide enough that the list beside an open pane has room for two columns
  const desktop = Size(2000, 1100);

  Future<MockApi> pumpApp(
    WidgetTester tester, {
    required Size size,
    List<Workout>? workouts,
    bool compact = false,
    bool account = false,
    void Function(MockLocalDatabase db, MockApi api)? stub,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = MockLocalDatabase();
    final api = MockApi();
    stubStartup(db, api);
    SharedPreferences.setMockInitialValues({
      ...pastOnboarding(),
      if (compact) 'screen-historyDensity': 'compact',
      if (compact) 'screen-historyDensity-at': now.toUtc().toIso8601String(),
    });
    when(db.getWorkoutHistory(any)).thenAnswer((_) async => workouts ?? history);
    when(db.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, [bench, squat]));
    stub?.call(db, api);
    await const TestAppHarness().pumpHeartApp(
      tester,
      db: db,
      api: api,
      cdn: MockCdn(),
      firebaseAuth: MockFirebaseAuth(
        mockUser: switch (account) {
          true => MockUser(uid: 'u1', email: 'muffin@test'),
          false => MockUser(uid: 'u1', isAnonymous: true),
        },
        signedIn: true,
      ),
      settle: false,
    );
    await tester.tapByKey(AppKeys.historyStack);
    await tester.pumpTimes();
    return api;
  }

  Finder card(Workout workout) => find.byWidgetPredicate(
    (widget) => widget is WorkoutItem && widget.workout.id == workout.id,
  );
  Rect rectOf(WidgetTester tester, Workout workout) => tester.getRect(card(workout));
  Rect heading(WidgetTester tester, String month) => tester.getRect(
    find.ancestor(of: find.text(month), matching: find.byType(SizedBox)).first,
  );

  /// The page the list has: the window less the rail, or less the pane.
  Rect page(WidgetTester tester) => tester.getRect(find.byType(CustomScrollView).first);

  /// Every card under the one before it, at the same start: one column.
  void expectOneColumn(WidgetTester tester, List<Workout> shown) {
    final rects = [for (final workout in shown) rectOf(tester, workout)];
    for (final (index, rect) in rects.indexed.skip(1)) {
      expect(rect.left, rects.first.left, reason: 'card $index starts where the first does');
      expect(rect.top, greaterThanOrEqualTo(rects[index - 1].bottom), reason: 'card $index is under the one before');
    }
    expect(rects.first.width, lessThanOrEqualTo(readableWidth + 32));
  }

  testGrid('on a phone the list is one column, as it was', (tester) async {
    await pumpApp(tester, size: phone);

    expectOneColumn(tester, november.take(3).toList());
    final first = rectOf(tester, november.first);
    // the whole phone: the card carries its own margins inside it
    expect(first.left, 0);
    expect(first.right, phone.width);
    expect(tester.takeException(), isNull);
  });

  for (final (name, size, columns) in [('a landscape tablet', tablet, 3), ('a portrait tablet', portrait, 2)]) {
    testGrid('on $name the cards are $columns to a line, newest first, across then down', (tester) async {
      await pumpApp(tester, size: size);
      final whole = page(tester);

      final rects = [for (final workout in november) rectOf(tester, workout)];
      // the first line: one top, each after the one before
      for (final (index, rect) in rects.take(columns).indexed.skip(1)) {
        expect(rect.top, rects.first.top, reason: 'card $index shares the first line');
        expect(rect.left, greaterThanOrEqualTo(rects[index - 1].right), reason: 'card $index comes after');
        expect(rect.width, closeTo(rects.first.width, .01), reason: 'the columns are one width');
      }
      // what does not fit starts the next, under the first, in its column
      final wrapped = rects[columns];
      expect(wrapped.left, rects.first.left);
      expect(wrapped.top, greaterThanOrEqualTo(rects.first.bottom));
      // no wider than a readable line, no narrower than a small phone
      expect(rects.first.width, lessThanOrEqualTo(readableWidth + 32));
      expect(rects.first.width, greaterThanOrEqualTo(320));
      // and together they take the page, not a column in the middle of it
      expect(rects.first.left, whole.left);
      expect(rects[columns - 1].right, closeTo(whole.right, .01));
      expect(tester.takeException(), isNull);
    });
  }

  testGrid("a month's heading spans its cards, and each month starts a line of its own", (tester) async {
    await pumpApp(tester, size: tablet, compact: true);
    final width = page(tester).width;

    final title = heading(tester, 'NOVEMBER 2026');
    expect(title.width, width);
    final rects = [for (final workout in november) rectOf(tester, workout)];
    expect(rects.every((rect) => rect.top >= title.bottom), isTrue);

    // October's heading under all of November, and its first card back at the start
    final next = heading(tester, 'OCTOBER 2026');
    expect(next.top, greaterThanOrEqualTo(rects.last.bottom));
    expect(next.width, width);
    final first = rectOf(tester, october.first);
    expect(first.left, rects.first.left);
    expect(first.top, greaterThanOrEqualTo(next.bottom));
    // November's last line is short: nothing of October moves up into it
    expect(rectOf(tester, october.last).top, first.top);
    expect(tester.takeException(), isNull);
  });

  for (final size in [tablet, desktop]) {
    testGrid('a workout picked, the list is one column again beside the pane, and the pick is marked, at $size', (
      tester,
    ) async {
      await pumpApp(tester, size: size, compact: true);
      final alone = rectOf(tester, november.first);

      await tester.tap(card(november[1]));
      await tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 5),
      );

      expect(find.byType(WorkoutEditor), findsOneWidget);
      expectOneColumn(tester, november);
      expect(tester.widget<WorkoutItem>(card(november[1])).highlighted, isTrue);
      expect(tester.widget<WorkoutItem>(card(november[0])).highlighted, isFalse);
      // in the list's own pane, at the leading edge, and the pane after it
      expect(rectOf(tester, november.first).left, greaterThanOrEqualTo(alone.left));
      expect(page(tester).left, alone.left);
      expect(
        tester.getRect(find.byType(WorkoutEditor)).left,
        greaterThanOrEqualTo(rectOf(tester, november.first).right),
      );
      expect(tester.takeException(), isNull);
    });
  }

  testGrid('a filter leaves the cards it keeps in order, closed up into the grid', (tester) async {
    await pumpApp(tester, size: tablet);
    final context = tester.element(find.byType(HistoryPage));
    await Exercises.of(context).init();
    HistoryFilter.of(context).toggle(.legs);
    await tester.pumpTimes();

    // the two squat days of November, side by side from the start
    expect(card(november[0]), findsNothing);
    expect(card(november[2]), findsNothing);
    final first = rectOf(tester, november[1]);
    final second = rectOf(tester, november[3]);
    expect(second.top, first.top);
    expect(second.left, greaterThanOrEqualTo(first.right));
    expect(first.left, page(tester).left);
    // and October's one, under its own heading
    expect(rectOf(tester, october.last).left, first.left);
    expect(card(october.first), findsNothing);

    HistoryFilter.of(context).clear();
    await tester.pumpTimes();
    expect(rectOf(tester, november[0]).left, first.left);
    expect(rectOf(tester, november[1]).top, rectOf(tester, november[0]).top);
    expect(tester.takeException(), isNull);
  });

  testGrid('older workouts page in as the last line comes into view, and join the grid', (tester) async {
    var pages = 0;
    await pumpApp(
      tester,
      size: tablet,
      account: true,
      workouts: november,
      stub: (_, api) =>
          when(
            api.getWorkouts(any, pageSize: anyNamed('pageSize'), since: anyNamed('since')),
          ).thenAnswer((_) async {
            pages++;
            return switch (pages) {
              1 => Page(items: november.reversed.toList(), hasMore: true),
              _ => Page(items: october.reversed.toList(), hasMore: false),
            };
          }),
    );
    await tester.pumpTimes();

    expect(pages, greaterThan(1), reason: 'the tail of a grid of four cards is in view');
    final first = rectOf(tester, october.first);
    expect(first.left, rectOf(tester, november.first).left);
    expect(rectOf(tester, october.last).top, first.top);
    expect(tester.takeException(), isNull);
  });

  group('the calendar', () {
    Finder month(String key) => find.byKey(ValueKey(key));

    Future<void> open(WidgetTester tester, Size size) async {
      await pumpApp(tester, size: size);
      Preferences.of(tester.element(find.byType(HistoryPage))).setHistoryView(.calendar);
      await tester.pumpTimes();
    }

    testGrid('on a phone is one column of months, the current one last', (tester) async {
      await open(tester, phone);

      final current = tester.getRect(month('2026-11'));
      final before = tester.getRect(month('2026-10'));
      expect(before.left, current.left);
      expect(before.bottom, lessThanOrEqualTo(current.top));
      expect(current.width, lessThanOrEqualTo(400));
      expect(find.text('M'), findsOneWidget, reason: 'one row of weekdays');
      expect(tester.takeException(), isNull);
    });

    testGrid('on a landscape tablet is three months to a line, each under its weekdays', (tester) async {
      await open(tester, tablet);
      final width = tester.getSize(find.byKey(AppKeys.historyCalendar)).width;

      final [september, october, current] = [
        for (final key in ['2026-09', '2026-10', '2026-11']) tester.getRect(month(key)),
      ];
      // one line, read as the one column was: older first, the current month last
      expect(october.top, current.top);
      expect(september.top, current.top);
      expect(september.left, lessThan(october.left));
      expect(october.right, lessThanOrEqualTo(current.left));
      expect(current.right, closeTo(width + tester.getRect(find.byKey(AppKeys.historyCalendar)).left, .01));
      expect(september.left, closeTo(tester.getRect(find.byKey(AppKeys.historyCalendar)).left, .01));
      for (final rect in [september, october, current]) {
        expect(rect.width, lessThanOrEqualTo(400));
        expect(rect.width, greaterThanOrEqualTo(7 * 44));
      }
      // August is a line up, and in the column it would have had in one
      final earlier = tester.getRect(month('2026-08'));
      expect(earlier.left, current.left);
      expect(earlier.bottom, lessThanOrEqualTo(current.top));
      // a row of weekdays over each column
      expect(find.text('M'), findsNWidgets(3));
      expect(tester.takeException(), isNull);
    });

    for (final size in [tablet, desktop]) {
      testGrid('a workout picked, is one column again beside the pane, at $size', (tester) async {
        await open(tester, size);
        tester.widget<HistoryPage>(find.byType(HistoryPage)).onTapWorkout?.call(november.first);
        await tester.pumpAndSettle(
          const Duration(milliseconds: 100),
          EnginePhase.sendSemanticsUpdate,
          const Duration(seconds: 5),
        );

        expect(find.byType(WorkoutEditor), findsOneWidget);
        final current = tester.getRect(month('2026-11'));
        final before = tester.getRect(month('2026-10'));
        expect(before.left, current.left);
        expect(before.bottom, lessThanOrEqualTo(current.top));
        expect(find.text('M'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    testGrid('turning one month at a time is not a grid', (tester) async {
      await pumpApp(tester, size: tablet);
      Preferences.of(tester.element(find.byType(HistoryPage))).setHistoryView(.month);
      await tester.pumpTimes();

      expect(tester.getSize(month('2026-11')).width, lessThanOrEqualTo(400));
      expect(find.text('M'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
