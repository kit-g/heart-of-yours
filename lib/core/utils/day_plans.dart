import 'package:heart_db/heart_db.dart';
import 'package:heart_state/heart_state.dart';

/// Presents [LocalDatabase] as the [LocalDayPlanService] [DayPlans] wants
/// (#871): the row to the model and back. Pure delegation, for the reason
/// `LocalGoals` is.
class LocalDayPlans implements LocalDayPlanService {
  final LocalDatabase _db;

  const new(this._db);

  @override
  Future<List<DayPlan>> getDayPlans(String userId) async {
    return [
      for (final (:id, :day, :templateId, :template, :updatedAt) in await _db.getDayPlans(userId))
        DayPlan(id: id, day: day, template: template, templateId: templateId, updatedAt: updatedAt),
    ];
  }

  @override
  Future<void> storeDayPlans(Iterable<DayPlan> plans, String userId) {
    return _db.storeDayPlans(
      [
        for (final plan in plans)
          (
            id: plan.id,
            day: plan.day,
            templateId: plan.templateId,
            template: plan.template,
            updatedAt: plan.updatedAt,
          ),
      ],
      userId,
    );
  }

  @override
  Future<void> removeDayPlan(String id, {required DateTime at}) => _db.removeDayPlan(id, at: at);
}
