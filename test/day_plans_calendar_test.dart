import 'package:clock/clock.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart/presentation/routes/history/history.dart';
import 'package:heart/presentation/widgets/day_plan.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import 'mocks.mocks.dart';

/// Plans kept in memory, for what the pages do with them.
class _Store implements LocalDayPlanService {
  final rows = <String, DayPlan>{};
  final removed = <String>[];

  @override
  Future<List<DayPlan>> getDayPlans(String userId) async => rows.values.toList();

  @override
  Future<void> storeDayPlans(Iterable<DayPlan> plans, String userId) async {
    rows.addEntries(plans.map((plan) => MapEntry(plan.id, plan)));
  }

  @override
  Future<void> removeDayPlan(String id, {required DateTime at}) async {
    rows.remove(id);
    removed.add(id);
  }
}

class _Workouts extends Workouts {
  new() : super(service: MockWorkoutService(), remoteService: MockRemoteWorkoutService());

  @override
  Map<String, List<Workout>> get byMonth => const {};

  // the whole history is here: a day gone by is known empty, and takes a log
  @override
  bool get hasMoreHistory => false;
}

void main() {
  // a fixed day, as the calendar reads it through package:clock
  final now = DateTime(2026, 11, 20, 12);
  final today = DateTime(2026, 11, 20);
  void testPlans(String description, WidgetTesterCallback body) {
    testWidgets(description, (tester) => withClock(Clock.fixed(now), () => body(tester)));
  }

  String said(int day) => DateFormat.yMMMMEEEEd('en').format(DateTime(now.year, now.month, day));
  const on = {'feature-dayPlans': 'on'};
  const off = {'feature-dayPlans': 'off'};

  Template template(String name) => Template.fromJson({'id': 'template-$name', 'order': 0, 'name': name});

  DayPlan planOn(DateTime day, {String name = 'Push Day'}) {
    return DayPlan(id: 'plan-${day.day}', day: day, template: template(name), templateId: null, updatedAt: now);
  }

  Future<DayPlans> pump(
    WidgetTester tester, {
    Map<String, Object> stored = const {},
    List<DayPlan> plans = const [],
    void Function(DateTime day, {required bool fromTemplate})? onPlan,
    void Function(DayPlan plan)? onOpenPlan,
    Set<DaySource> sources = const {},
    Map<String, List<Workout>> byMonth = const {},
    void Function(DateTime day)? onLogOn,
  }) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({...stored});
    final preferences = Preferences();
    await tester.runAsync(() => preferences.init(locale: const Locale('en')));
    final store = _Store()..rows.addEntries(plans.map((plan) => MapEntry(plan.id, plan)));
    final dayPlans = DayPlans(local: store, now: () => now)..userId = 'muffin';
    await tester.runAsync(dayPlans.init);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<Workouts>.value(value: _Workouts()),
          ChangeNotifierProvider<Preferences>.value(value: preferences),
          ChangeNotifierProvider<DayPlans>.value(value: dayPlans),
        ],
        child: MaterialApp(
          localizationsDelegates: localizationsDelegates,
          supportedLocales: L.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => HistoryCalendar(
                byMonth: byMonth,
                onLogOn: onLogOn,
                onTapWorkout: (_) {},
                sources: sources,
                plans: {for (final plan in DayPlans.watch(context).plans) plan.day: plan},
                onOpenPlan: onOpenPlan ?? (_) {},
                onPlan: onPlan,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    return dayPlans;
  }

  group('a day to come is a way to plan (#871)', () {
    testPlans('with planning on, an empty day to come plans one from scratch', (tester) async {
      final semantics = tester.ensureSemantics();
      final planned = <(DateTime, bool)>[];
      await pump(tester, stored: on, onPlan: (day, {required fromTemplate}) => planned.add((day, fromTemplate)));
      await tester.tap(find.bySemanticsLabel('${said(24)}, plan a workout'));
      await tester.pumpAndSettle();
      // no template to plan from: straight to building one
      expect(planned, [(DateTime(2026, 11, 24), false)]);
      semantics.dispose();
    });

    testPlans('with templates, the day asks which way', (tester) async {
      final semantics = tester.ensureSemantics();
      final planned = <(DateTime, bool)>[];
      await pump(
        tester,
        stored: on,
        sources: {.template},
        onPlan: (day, {required fromTemplate}) => planned.add((day, fromTemplate)),
      );
      await tester.tap(find.bySemanticsLabel('${said(24)}, plan a workout'));
      await tester.pumpAndSettle();
      expect(find.byKey(AppKeys.calendarPlanFromScratch), findsOneWidget);
      // each way carries its icon, as an options row does
      expect(
        find.descendant(of: find.byKey(AppKeys.calendarPlanFromTemplate), matching: find.byType(Icon)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: find.byKey(AppKeys.calendarPlanFromScratch), matching: find.byType(Icon)),
        findsOneWidget,
      );
      await tester.tap(find.byKey(AppKeys.calendarPlanFromTemplate));
      await tester.pumpAndSettle();
      expect(planned, [(DateTime(2026, 11, 24), true)]);
      semantics.dispose();
    });

    testPlans('never asked, the first day to come asks; yes turns it on and plans that day', (tester) async {
      final semantics = tester.ensureSemantics();
      final planned = <DateTime>[];
      await pump(tester, onPlan: (day, {required fromTemplate}) => planned.add(day));
      await tester.tap(find.bySemanticsLabel('${said(24)}, plan a workout'));
      await tester.pumpAndSettle();
      expect(find.byKey(AppKeys.dayPlansOffer), findsOneWidget);
      expect(planned, isEmpty);

      await tester.tap(find.byKey(AppKeys.dayPlansAccept));
      await tester.pumpAndSettle();
      final preferences = Preferences.of(tester.element(find.byType(HistoryCalendar)));
      expect(preferences.isOn(.dayPlans), isTrue);
      expect(planned, [DateTime(2026, 11, 24)]);
      semantics.dispose();
    });

    testPlans('off, a day to come does nothing and a plan wears nothing', (tester) async {
      final semantics = tester.ensureSemantics();
      await pump(tester, stored: off, plans: [planOn(DateTime(2026, 11, 24))], onPlan: (_, {required fromTemplate}) {});
      expect(find.byType(PlannedRing), findsNothing);
      final day = tester.getSemantics(find.bySemanticsLabel(said(25)));
      expect(day.getSemanticsData().hasAction(SemanticsAction.tap), isFalse);
      expect(find.bySemanticsLabel(RegExp('planned')), findsNothing);
      semantics.dispose();
    });

    testPlans('a planned day is ringed, read out with its plan, and opens it', (tester) async {
      final semantics = tester.ensureSemantics();
      final opened = <DayPlan>[];
      final plan = planOn(DateTime(2026, 11, 24));
      await pump(tester, stored: on, plans: [plan], onOpenPlan: opened.add, onPlan: (_, {required fromTemplate}) {});
      expect(find.byType(PlannedRing), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('${said(24)}, planned: Push Day'));
      await tester.pumpAndSettle();
      expect(opened.single.id, plan.id);
      semantics.dispose();
    });

    testPlans('a plan whose day went by stays on its day', (tester) async {
      final semantics = tester.ensureSemantics();
      await pump(tester, stored: on, plans: [planOn(DateTime(2026, 11, 12))], onPlan: (_, {required fromTemplate}) {});
      expect(find.byType(PlannedRing), findsOneWidget);
      expect(find.bySemanticsLabel('${said(12)}, planned: Push Day'), findsOneWidget);
      semantics.dispose();
    });
  });

  group("a plan's sheet (#871)", () {
    Future<DayPlans> sheet(WidgetTester tester, DayPlan plan) async {
      final plans = await pump(tester, stored: on, plans: [plan], onPlan: (_, {required fromTemplate}) {});
      final context = tester.element(find.byType(HistoryCalendar));
      showDayPlanSheet(context, plan, today: today, onEdit: () {}, onStarted: () {});
      await tester.pumpAndSettle();
      return plans;
    }

    testPlans('a day to come has no Start; its ⋯ removes it', (tester) async {
      final plans = await sheet(tester, planOn(DateTime(2026, 11, 24)));
      expect(find.byKey(AppKeys.dayPlanSheet), findsOneWidget);
      expect(find.byKey(AppKeys.dayPlanStart), findsNothing);
      expect(find.byKey(AppKeys.dayPlanEdit), findsOneWidget);

      await tester.tap(find.byKey(AppKeys.dayPlanMenu));
      await tester.pumpAndSettle();
      expect(find.descendant(of: find.byKey(AppKeys.dayPlanMove), matching: find.byType(Icon)), findsOneWidget);
      expect(find.descendant(of: find.byKey(AppKeys.dayPlanRemove), matching: find.byType(Icon)), findsOneWidget);
      await tester.tap(find.byKey(AppKeys.dayPlanRemove));
      await tester.pumpAndSettle();
      expect(plans.plans, isEmpty);
      expect(find.byType(PlannedRing), findsNothing);
    });

    testPlans("today's plan says so, and starts", (tester) async {
      await sheet(tester, planOn(today));
      final l = L.of(tester.element(find.byKey(AppKeys.dayPlanSheet)));
      expect(find.text(l.plannedToday), findsOneWidget);
      expect(find.byKey(AppKeys.dayPlanStart), findsOneWidget);
    });
  });

  group('where a plan sits among the rest (#871)', () {
    testPlans('a missed plan on a day that takes a log lists the plan beside logging', (tester) async {
      final semantics = tester.ensureSemantics();
      final opened = <DayPlan>[];
      final logged = <DateTime>[];
      await pump(
        tester,
        stored: {...on, 'feature-pastWorkouts': 'on'},
        plans: [planOn(DateTime(2026, 11, 12))],
        onOpenPlan: opened.add,
        onLogOn: logged.add,
        onPlan: (_, {required fromTemplate}) {},
      );
      await tester.tap(find.bySemanticsLabel('${said(12)}, planned: Push Day'));
      await tester.pumpAndSettle();
      expect(find.byKey(AppKeys.calendarLog), findsOneWidget);
      await tester.tap(find.byKey(AppKeys.calendarLog));
      await tester.pumpAndSettle();
      expect(logged, [DateTime(2026, 11, 12)]);
      expect(opened, isEmpty);
      semantics.dispose();
    });

    testPlans('a day trained that still holds its plan wears the ring and says the plan', (tester) async {
      final semantics = tester.ensureSemantics();
      final trained = Workout(name: 'Session')..start = DateTime(2026, 11, 18, 9);
      await pump(
        tester,
        stored: on,
        plans: [planOn(DateTime(2026, 11, 18))],
        byMonth: {
          '2026-11': [trained],
        },
        onPlan: (_, {required fromTemplate}) {},
      );
      expect(find.byType(PlannedRing), findsOneWidget);
      expect(find.bySemanticsLabel('${said(18)}, 1 workout, planned: Push Day'), findsOneWidget);
      semantics.dispose();
    });

    testPlans('a plan moved into a later month is there below the current one', (tester) async {
      final semantics = tester.ensureSemantics();
      await pump(tester, stored: on, plans: [planOn(DateTime(2027, 1, 8))], onPlan: (_, {required fromTemplate}) {});
      // the calendar still opens on November
      expect(find.bySemanticsLabel('${said(24)}, plan a workout'), findsOneWidget);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -1600));
      await tester.pumpAndSettle();
      final january = DateFormat.yMMMMEEEEd('en').format(DateTime(2027, 1, 8));
      expect(find.bySemanticsLabel('$january, planned: Push Day'), findsOneWidget);
      semantics.dispose();
    });

    testPlans('with planning on, the next month is there to plan in', (tester) async {
      final semantics = tester.ensureSemantics();
      await pump(tester, stored: on, onPlan: (_, {required fromTemplate}) {});
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -800));
      await tester.pumpAndSettle();
      final december = DateFormat.yMMMMEEEEd('en').format(DateTime(2026, 12, 31));
      expect(find.bySemanticsLabel('$december, plan a workout'), findsOneWidget);
      semantics.dispose();
    });
  });
}
