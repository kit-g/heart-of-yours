import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';

/// The bests of the calendar year an exercise's page shows beside the
/// all-time ones (#550): the same records, over the workouts started since
/// 1 January of this year on the device's clock. Shown, never celebrated: the
/// live alert (#160) and the Done page's badges (#207) stay all-time.
class YearRecords {
  final Future<Map?> Function(String userId, Exercise exercise, DateTime since) _since;
  final DateTime Function() _now;

  new({required this._since, this._now = DateTime.now});

  /// Null where none is provided: a test of a page that never shows records.
  static YearRecords? maybeOf(BuildContext context) {
    try {
      return Provider.of<YearRecords>(context, listen: false);
    } on ProviderNotFoundException {
      return null;
    }
  }

  /// The year this moment is in, where the device is.
  int get year => _now().year;

  /// [exercise]'s records over [year], shaped as the all-time map is. Null
  /// when it has not been performed this year.
  Future<Map?> of(Exercise exercise, {required String userId, required int year}) {
    return _since(userId, exercise, DateTime(year));
  }
}
