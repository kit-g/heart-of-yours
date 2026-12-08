import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';

/// The store, in memory: what [DayPlans] wrote, and what it took away.
class _Store implements LocalDayPlanService {
  final stored = <String, Map<String, DayPlan>>{};
  final removed = <String>[];

  @override
  Future<List<DayPlan>> getDayPlans(String userId) async => [...?stored[userId]?.values];

  @override
  Future<void> storeDayPlans(Iterable<DayPlan> plans, String userId) async {
    stored.putIfAbsent(userId, () => {}).addEntries(plans.map((plan) => MapEntry(plan.id, plan)));
  }

  @override
  Future<void> removeDayPlan(String id, {required DateTime at}) async {
    removed.add(id);
    for (final plans in stored.values) {
      plans.remove(id);
    }
  }
}

/// A store whose read waits until [answer] is called: what it hands back is
/// what it held when the read began.
class _SlowStore extends _Store {
  final _gate = Completer<void>();

  void answer() => _gate.complete();

  @override
  Future<List<DayPlan>> getDayPlans(String userId) async {
    final held = [...?stored[userId]?.values];
    await _gate.future;
    return held;
  }
}

/// Days planned ahead (#871): one a day, a copy of its own, moved without
/// losing another, and gone once started.
void main() {
  late _Store store;
  late DayPlans plans;

  final bench = Exercise.fromJson({'id': 'bench', 'name': 'Bench Press', 'category': 'Barbell', 'target': 'Chest'});
  final row = Exercise.fromJson({'id': 'row', 'name': 'Row', 'category': 'Barbell', 'target': 'Back'});
  final thursday = DateTime(2026, 12, 10);
  final saturday = DateTime(2026, 12, 12);

  Template template({String id = 'push', String name = 'Push Day'}) {
    return Template.empty(id: id, order: 0)
      ..name = name
      ..add(bench);
  }

  setUp(() {
    store = _Store();
    plans = DayPlans(local: store, now: () => DateTime(2026, 12, 6, 9))..userId = 'user-1';
  });

  test('a template planned for a day is kept, as a copy of its own', () async {
    final source = template();

    final plan = await plans.planFrom(source, DateTime(2026, 12, 10, 18, 30));
    source
      ..name = 'Renamed since'
      ..add(row);

    expect(plan!.day, thursday);
    expect(plans.on(thursday)!.template.name, 'Push Day');
    expect(plans.on(thursday)!.template.length, 1);
    // it starts as the template it came from
    expect(plan.templateId, 'push');
    expect(plan.template.id, 'push');
    expect(store.stored['user-1']!.keys, [plan.id]);
  });

  test('a plan built from nothing is saved from the editor, on the day it was opened for', () async {
    plans.draft(saturday);
    expect(plans.draftDay, saturday);
    await plans.add(bench);
    plans.editable!.name = 'Something light';

    await plans.saveEditable();

    final plan = plans.on(saturday)!;
    expect(plan.template.name, 'Something light');
    expect(plan.templateId, isNull);
    expect(plans.editable, isNull);
    expect(plans.draftDay, isNull);
  });

  test('a draft let go plans nothing', () async {
    plans.draft(saturday);
    await plans.add(bench);

    await plans.discardEditable();

    expect(plans.on(saturday), isNull);
    expect(store.stored, isEmpty);
  });

  test('an edit reaches the plan only on a save', () async {
    final plan = (await plans.planFrom(template(), thursday))!;

    plans.edit(plan);
    await plans.add(row);
    expect(plans.on(thursday)!.template.length, 1);
    await plans.discardEditable();
    expect(plans.on(thursday)!.template.length, 1);

    plans.edit(plan);
    await plans.add(row);
    await plans.saveEditable();

    final saved = plans.on(thursday)!;
    expect(saved.id, plan.id);
    expect(saved.template.map((each) => each.exercise.name), ['Bench Press', 'Row']);
    expect(saved.templateId, 'push');
  });

  test('a plan moves to another day', () async {
    final plan = (await plans.planFrom(template(), thursday))!;

    await plans.move(plan, saturday);

    expect(plans.on(thursday), isNull);
    expect(plans.on(saturday)!.id, plan.id);
    expect(store.stored['user-1']![plan.id]!.day, saturday);
  });

  test('moved onto a planned day, the two trade days: neither is lost', () async {
    final push = (await plans.planFrom(template(), thursday))!;
    final pull = (await plans.planFrom(template(id: 'pull', name: 'Pull Day'), saturday))!;

    await plans.move(push, saturday);

    expect(plans.on(saturday)!.id, push.id);
    expect(plans.on(thursday)!.id, pull.id);
    expect(plans.plans.map((each) => each.template.name), ['Pull Day', 'Push Day']);
  });

  test('a plan removed is gone, and the store is told', () async {
    final plan = (await plans.planFrom(template(), thursday))!;

    await plans.unplan(plan);

    expect(plans.on(thursday), isNull);
    expect(store.removed, [plan.id]);
  });

  test('a plan started is done being a plan', () async {
    final plan = (await plans.planFrom(template(), thursday))!;

    await plans.started(plan);

    expect(plans.plans, isEmpty);
    expect(store.removed, [plan.id]);
  });

  test('plans are read for the session, and forgotten with it', () async {
    await plans.planFrom(template(), thursday);
    final again = DayPlans(local: store)..userId = 'user-1';

    await again.init();
    expect(again.on(thursday)!.template.name, 'Push Day');

    again.onSignOut();
    expect(again.plans, isEmpty);
    expect(again.userId, isNull);
    // memory only: the rows wait for the account to come back
    expect(store.stored['user-1'], isNotEmpty);
  });

  test('without a session nothing is planned', () async {
    plans.userId = null;

    expect(await plans.planFrom(template(), thursday), isNull);
    expect(store.stored, isEmpty);
  });

  test('a read that lands after the session ended is dropped', () async {
    await plans.planFrom(template(), thursday);
    final late = DayPlans(local: store)..userId = 'user-1';

    final reading = late.init();
    late.onSignOut();
    await reading;

    expect(late.plans, isEmpty);
  });

  test('a day planned again holds the new plan; the old one is taken away', () async {
    final push = (await plans.planFrom(template(), thursday))!;

    final pull = (await plans.planFrom(template(id: 'pull', name: 'Pull Day'), thursday))!;

    expect(plans.on(thursday)!.id, pull.id);
    expect(plans.plans, hasLength(1));
    expect(store.removed, [push.id]);
  });

  test('a plan whose day went by is not swapped onto a planned day: the other would land in the past', () async {
    final missed = (await plans.planFrom(template(), DateTime(2026, 11, 12)))!;
    final pull = (await plans.planFrom(template(id: 'pull', name: 'Pull Day'), saturday))!;

    expect(await plans.move(missed, saturday), isFalse);

    expect(plans.on(saturday)!.id, pull.id);
    expect(plans.on(DateTime(2026, 11, 12))!.id, missed.id);
    // to a free day it still goes
    expect(await plans.move(missed, thursday), isTrue);
    expect(plans.on(thursday)!.id, missed.id);
  });

  test('a read that began before a move does not put the plan back where it was', () async {
    final plan = (await plans.planFrom(template(), thursday))!;
    final slow = _SlowStore()..stored.addAll(store.stored);
    final again = DayPlans(local: slow, now: () => DateTime(2026, 12, 6, 9))..userId = 'user-1';
    final held = (await again.planFrom(template(id: 'pull', name: 'Pull Day'), saturday))!;

    // the read sees Saturday's plan where it is now; the move lands first
    final reading = again.init();
    await again.move(held, DateTime(2026, 12, 14));
    slow.answer();
    await reading;

    expect(again.on(saturday), isNull);
    expect(again.on(DateTime(2026, 12, 14))!.id, held.id);
    // what the store had and this session never did still arrives
    expect(again.on(thursday)!.id, plan.id);
  });

  test('two plans on one day after a rekey: the one written last stays', () async {
    final older = DayPlan(
      id: 'older',
      day: thursday,
      template: template(),
      templateId: 'push',
      updatedAt: DateTime(2026, 12, 1),
    );
    final newer = DayPlan(
      id: 'newer',
      day: thursday,
      template: template(id: 'pull', name: 'Pull Day'),
      templateId: 'pull',
      updatedAt: DateTime(2026, 12, 2),
    );
    await store.storeDayPlans([older, newer], 'user-1');

    await plans.init();

    expect(plans.plans.map((each) => each.id), ['newer']);
    expect(store.removed, ['older']);
  });
}
