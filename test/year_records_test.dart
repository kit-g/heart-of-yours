import 'package:flutter_test/flutter_test.dart';
import 'package:heart/core/utils/year_records.dart';
import 'package:heart_models/heart_models.dart';

/// The year a best of the year is the best of (#550): the calendar year, from
/// 1 January on the device's own clock.
void main() {
  final bench = Exercise(name: 'Bench Press', category: .barbell, target: .chest);

  test('the year is the one the device is in, and starts at its own midnight', () async {
    final asked = <DateTime>[];
    final records = YearRecords(
      since: (_, _, since) async {
        asked.add(since);
        return null;
      },
      // the last evening of the year, local
      now: () => DateTime(2026, 12, 31, 23, 30),
    );

    expect(records.year, 2026);
    await records.of(bench, userId: 'u1', year: records.year);

    expect(asked.single, DateTime(2026));
    expect(asked.single.isUtc, isFalse);
  });
}
