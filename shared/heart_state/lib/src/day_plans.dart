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
    editable = null;
    _draftDay = null;
    _editing = null;
    _plans.clear();
    notifyListeners();
  }

  Future<void> init() async {
    final id = userId;
    if (id == null) return;
    try {
      final stored = await _local.getDayPlans(id);
      // the session ended, or another began, while the store was read
      if (userId != id) return;
      _plans
        ..clear()
        ..addEntries(stored.map((plan) => MapEntry(plan.id, plan)));
      notifyListeners();
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
    }
  }

  /// Plans [template] for [day]: a copy, whole, under the template's own id,
  /// so on its day it starts as that template does — a program's session as
  /// the program has it then.
  Future<DayPlan?> planFrom(Template template, DateTime day) {
    analytics?.dayPlanned(from: .template);
    return _keep(
      DayPlan(
        id: uuidV7(),
        day: day,
        template: _copyOf(template),
        templateId: template.id,
        updatedAt: _now(),
      ),
    );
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
        analytics?.dayPlanned(from: .empty);
        await _keep(DayPlan(id: uuidV7(), day: day, template: written, templateId: null, updatedAt: _now()));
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
  /// leaves: nothing planned is lost to a move.
  Future<void> move(DayPlan plan, DateTime day) async {
    final to = DateUtils.dateOnly(day);
    if (to == plan.day) return;
    final at = _now();
    await _keepAll([
      plan.on(to, at: at),
      if (on(to) case final DayPlan other) other.on(plan.day, at: at),
    ]);
  }

  /// Takes [plan] off its day.
  Future<void> unplan(DayPlan plan) async {
    if (_plans.remove(plan.id) == null) return;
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

  Future<DayPlan?> _keep(DayPlan plan) async {
    await _keepAll([plan]);
    return _plans[plan.id];
  }

  Future<void> _keepAll(List<DayPlan> plans) async {
    final id = userId;
    if (id == null) return;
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
