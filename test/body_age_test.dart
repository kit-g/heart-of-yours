import 'package:flutter_test/flutter_test.dart';
import 'package:heart/presentation/routes/body/body.dart';
import 'package:heart_language/heart_language.dart';
import 'package:material_ui/material_ui.dart';

/// How old a body reading reads (#910).
void main() {
  test('#937-9 a reading two days old across a clock change is two days old', () {
    // the clocks go forward in North America on 14 March 2027: run under a
    // zone that has them (TZ=America/Toronto) for this to say anything
    final l = lookupL(const Locale('en'));
    expect(bodyAge(l, DateTime(2027, 3, 13), today: DateTime(2027, 3, 15)), l.bodyAgeDays(2));
  });
}
