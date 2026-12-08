import 'dart:async';
import 'dart:convert';

import 'package:heart_models/heart_models.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'analytics.dart';
import 'template_drafting.dart';

/// A workout planned for a day (#871): what the user means to do then.
///
/// A plan is not a workout. It counts in nothing — charts, records, totals,
/// goals, streaks, the health write-back — and only starting it, on its day,
/// makes one. So it is no row among the workouts, and nothing that reads them
/// can find it.
final class DayPlan {
  final String id;

  /// The day it is for, on the user's calendar: a date, with no time or zone.
  final DateTime day;

  /// What is planned, as it will start: a copy of its own, so the template
  /// it came from goes on being edited without it.
  final Template template;

  /// The template it was planned from, whose session it starts as; null for
  /// one built on the day itself.
  final String? templateId;

  /// When it was last written. What settles two devices that disagree, once
  /// plans travel.
  final DateTime updatedAt;

  new({
    required this.id,
    required DateTime day,
    required this.template,
    required this.templateId,
    required this.updatedAt,
  }) : day = DateUtils.dateOnly(day);

  DayPlan on(DateTime day, {required DateTime at}) {
    return DayPlan(id: id, day: day, template: template, templateId: templateId, updatedAt: at);
  }

  DayPlan holding(Template template, {required DateTime at}) {
    return DayPlan(id: id, day: day, template: template, templateId: templateId, updatedAt: at);
  }
}

/// Where a device keeps the days planned (#871). The app's `LocalDatabase` is
/// one.
///
/// The only keeper there is so far: nothing on the server holds a plan, so a
/// plan lives on the device it was made on. A removal is remembered rather
/// than forgotten ([removeDayPlan]), which is what a sync will need to tell
/// "removed here" from "never seen here".
abstract interface class LocalDayPlanService {
  /// [userId]'s plans, removed ones left out, earliest day first.
  Future<List<DayPlan>> getDayPlans(String userId);

  /// Adds [plan], or replaces the one under its id.
  Future<void> storeDayPlans(Iterable<DayPlan> plans, String userId);

  /// Takes the plan away: started, or removed by hand.
  Future<void> removeDayPlan(String id, {required DateTime at});
}

/// The days the user has planned (#871), and the editor's hold on one being
/// written ([TemplateDrafting]).
///
/// One plan a day: a second thing to do on a day is the same plan, longer.
/// Opt-in (`Feature.dayPlans`), and gated in presentation: the plans are read
/// and kept whatever the switch says, so one made while it was on is where it
/// was when it comes back.
class DayPlans with ChangeNotifier, TemplateDrafting implements SignOutStateSentry {
  final LocalDayPlanService _local;
  final Analytics? analytics;
  final void Function(dynamic error, {dynamic stacktrace})? onError;

  /// The clock, for tests.
  final DateTime Function() _now;

  new({
    required this._local,
    this.analytics,
    this.onError,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  String? userId;

  final _plans = <String, DayPlan>{};

  /// The day the editor's draft is for.
  DateTime? _draftDay;

  /// The plan the editor is on; null while it writes a new one.
  DayPlan? _editing;

  /// Bumped by every write, so a read of the store that began before one
  /// knows it is out of date by the time it lands ([init]).
  int _writes = 0;

  /// Plans taken away this session: a read that began before one went still
  /// holds it, and must not bring it back.
  final _gone = <String>{};

  static DayPlans of(BuildContext context) => Provider.of<DayPlans>(context, listen: false);

  static DayPlans watch(BuildContext context) => Provider.of<DayPlans>(context, listen: true);

  /// Every plan, earliest day first.
  List<DayPlan> get plans => _plans.values.toList()..sort((one, two) => one.day.compareTo(two.day));

  /// What is planned for [day], if anything.
  DayPlan? on(DateTime day) {
    final date = DateUtils.dateOnly(day);
    return _plans.values.where((plan) => plan.day == date).firstOrNull;
  }

  /// The day the editor is planning: of the plan it is on, or of a new one.
  DateTime? get draftDay => _editing?.day ?? _draftDay;

  @override
  void onSignOut() {
    userId = null;
    _gone.clear();
    editable = null;
    _draftDay = null;
    _editing = null;
    _plans.clear();
    notifyListeners();
  }

  /// Reads the store. Runs again mid-session (the upsync's replay ends with
  /// it), so it merges: a plan written or taken away while the store was being
  /// read stays as this session left it.
  ///
  /// One plan a day: where the store holds two on a day (an account's plans
  /// rekeyed onto an anonymous session's), the one written last stays and the
  /// other is taken away, as a removal the store keeps.
  Future<void> init() async {
    final id = userId;
    if (id == null) return;
    final writes = _writes;
    try {
      final stored = await _local.getDayPlans(id);
      // the session ended, or another began, while the store was read
      if (userId != id) return;
      final read = {for (final plan in stored) plan.id: plan};
      switch (_writes == writes) {
        // nothing written since the read began: the store is the truth
        case true:
          _plans
            ..clear()
            ..addAll(read);
        // keep what this session wrote; add only what it never had
        case false:
          for (final MapEntry(key: id, value: plan) in read.entries) {
            if (!_plans.containsKey(id) && !_gone.contains(id)) _plans[id] = plan;
          }
      }
      final doubled = _doubled();
      for (final plan in doubled) {
        _plans.remove(plan.id);
      }
      notifyListeners();
      for (final plan in doubled) {
        await _local.removeDayPlan(plan.id, at: _now());
      }
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
    }
  }

  /// The plans that share a day with one written after them.
  List<DayPlan> _doubled() {
    final byDay = <DateTime, List<DayPlan>>{};
    for (final plan in _plans.values) {
      byDay.putIfAbsent(plan.day, () => []).add(plan);
    }
    return byDay.values
        .where((plans) => plans.length > 1)
        .expand((plans) => (plans..sort((one, two) => two.updatedAt.compareTo(one.updatedAt))).skip(1))
        .toList();
  }

  /// Plans [template] for [day]: a copy, whole, under the template's own id,
  /// so on its day it starts as that template does — a program's session as
  /// the program has it then.
  ///
  /// A day already planned is planned again: this takes its place.
  Future<DayPlan?> planFrom(Template template, DateTime day) async {
    final kept = await _keep(
      DayPlan(
        id: uuidV7(),
        day: day,
        template: _copyOf(template),
        templateId: template.id,
        updatedAt: _now(),
      ),
    );
    if (kept != null) analytics?.dayPlanned(from: .template);
    return kept;
  }

  /// Opens a blank draft for [day], for the editor to fill.
  void draft(DateTime day) {
    _editing = null;
    _draftDay = DateUtils.dateOnly(day);
    editable = null;
    notifyListeners();
  }

  /// Hands the editor a copy of [plan]: what it does there reaches the plan
  /// only on a save.
  void edit(DayPlan plan) {
    _editing = plan;
    _draftDay = null;
    editable = _copyOf(plan.template);
    notifyListeners();
  }

  @override
  Future<Template> startDraft() async => Template.empty(id: uuidV7(), order: 0);

  @override
  Future<void> saveEditable() async {
    final (written, editing, day) = (editable, _editing, _draftDay);
    editable = null;
    _editing = null;
    _draftDay = null;
    notifyListeners();
    if (written == null) return;
    switch ((editing, day)) {
      case (final DayPlan plan, _):
        await _keep(plan.holding(written, at: _now()));
      case (null, final DateTime day):
        final kept = await _keep(
          DayPlan(id: uuidV7(), day: day, template: written, templateId: null, updatedAt: _now()),
        );
        if (kept != null) analytics?.dayPlanned(from: .empty);
      case (null, null):
        break;
    }
  }

  @override
  Future<void> discardEditable() async {
    editable = null;
    _editing = null;
    _draftDay = null;
    notifyListeners();
  }

  /// Moves [plan] to [day]. A plan already there takes the day this one
  /// leaves, while that day is still to come: nothing planned is lost to a
  /// move. A plan whose day went by gives the other no day it could start on,
  /// so then the move is refused. Completes with whether it moved.
  Future<bool> move(DayPlan plan, DateTime day) async {
    final to = DateUtils.dateOnly(day);
    if (to == plan.day) return true;
    final other = on(to);
    final today = DateUtils.dateOnly(_now());
    if (other != null && plan.day.isBefore(today)) return false;
    final at = _now();
    await _keepAll([
      plan.on(to, at: at),
      ?other?.on(plan.day, at: at),
    ]);
    return true;
  }

  /// Takes [plan] off its day.
  Future<void> unplan(DayPlan plan) async {
    if (_plans.remove(plan.id) == null) return;
    _writes++;
    _gone.add(plan.id);
    notifyListeners();
    try {
      await _local.removeDayPlan(plan.id, at: _now());
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
    }
  }

  /// [plan] became a workout: it is done being a plan.
  Future<void> started(DayPlan plan) {
    analytics?.dayPlanStarted();
    return unplan(plan);
  }

  /// Keeps [plan], over whatever else held its day: one plan a day.
  Future<DayPlan?> _keep(DayPlan plan) async {
    final id = userId;
    if (id == null) return null;
    final displaced = on(plan.day);
    if (displaced != null && displaced.id != plan.id) await unplan(displaced);
    await _keepAll([plan]);
    return _plans[plan.id];
  }

  Future<void> _keepAll(List<DayPlan> plans) async {
    final id = userId;
    if (id == null) return;
    _writes++;
    _plans.addEntries(plans.map((plan) => MapEntry(plan.id, plan)));
    notifyListeners();
    try {
      await _local.storeDayPlans(plans, id);
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
    }
  }

  /// [template] again, whole, sharing nothing with it: through its own JSON,
  /// as the store keeps it.
  static Template _copyOf(Template template) {
    return Template.fromJson(jsonDecode(jsonEncode(template.toMap())) as Map);
  }
}
