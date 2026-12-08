part of '../../heart_db.dart';

/// A planned day as its row holds it (#871): the calendar [day] it is for,
/// the [template] it starts as, and the template it was planned from, if any.
typedef DayPlanRow = ({String id, DateTime day, String? templateId, Template template, DateTime updatedAt});

/// The days a user has planned (heart-of-yours#871), on this device only:
/// nothing here has a remote counterpart yet.
mixin _DayPlans on _LocalDatabase {
  /// [userId]'s plans, removed ones left out, earliest day first.
  Future<List<DayPlanRow>> getDayPlans(String userId) async {
    final rows = await _db.query(
      _dayPlans,
      where: 'user_id = ? AND removed_at IS NULL',
      whereArgs: [userId],
      orderBy: 'day, id',
    );
    return _readable(rows, _planOf, what: 'day plan');
  }

  /// Adds each plan, or replaces the one under its id.
  Future<void> storeDayPlans(Iterable<DayPlanRow> plans, String userId) {
    return _db.transaction(
      (txn) async {
        for (final plan in plans) {
          await txn.insert(
            _dayPlans,
            {
              'id': plan.id,
              'user_id': userId,
              'day': _dateOf(plan.day),
              'template_id': plan.templateId,
              'template': jsonEncode(plan.template.toMap()),
              'updated_at': plan.updatedAt.toUtc().toIso8601String(),
              'removed_at': null,
            },
            conflictAlgorithm: .replace,
          );
        }
      },
    );
  }

  /// Marks the plan removed, and keeps the row: nothing on the server holds
  /// plans yet, and a removal is what a device will have to be able to say.
  Future<void> removeDayPlan(String id, {required DateTime at}) {
    final stamp = at.toUtc().toIso8601String();
    return _db.update(_dayPlans, {'removed_at': stamp, 'updated_at': stamp}, where: 'id = ?', whereArgs: [id]);
  }

  static String _dateOf(DateTime day) {
    return '${day.year.toString().padLeft(4, '0')}-'
        '${day.month.toString().padLeft(2, '0')}-'
        '${day.day.toString().padLeft(2, '0')}';
  }

  static DayPlanRow _planOf(Map<String, Object?> row) {
    return (
      id: row['id'] as String,
      day: DateTime.parse(row['day'] as String),
      template: Template.fromJson(jsonDecode(row['template'] as String) as Map),
      templateId: row['template_id'] as String?,
      updatedAt: DateTime.parse(row['updated_at'] as String),
    );
  }
}
