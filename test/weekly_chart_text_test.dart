// The weekly chart's date labels under a text size that is not a multiple
// (#769): Android 14 grows small type by the whole factor and leaves large
// lengths nearly alone, so a box sized by running its width through the
// scaler stayed 44pt around a label half as large again, and the date lost
// its last digit.
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart/presentation/routes/profile/profile.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart';
import 'package:material_ui/material_ui.dart';

/// As Android's curve at 200%: type up to 20pt doubles, larger sizes less
/// and less, 44 hardly at all.
class _Curved extends TextScaler {
  const new();

  @override
  double scale(double fontSize) => fontSize <= 20 ? fontSize * 2 : fontSize + 2;

  @override
  double get textScaleFactor => 2;
}

void main() {
  testWidgets('a date\'s box grows as its label does under a curved text size', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L.localizationsDelegates,
        supportedLocales: L.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: const _Curved()),
          child: child!,
        ),
        home: Scaffold(
          body: SingleChildScrollView(child: WorkoutsAggregationChart(workouts: WorkoutAggregation.dummy())),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final chart = tester.getRect(find.byType(BarChart));
    final labels = find.descendant(of: find.byType(BarChart), matching: find.byType(RichText));
    final dates = [
      for (final element in labels.evaluate())
        if (element.renderObject! as RenderParagraph case final paragraph
            when paragraph.localToGlobal(Offset.zero).dy > chart.bottom - 40)
          paragraph,
    ];
    expect(dates, isNotEmpty);
    for (final date in dates) {
      // drawn larger, as far as the chart's cap lets it
      expect(date.textScaler.scale(12), 18);
      // and its box by as much as the label: 44pt at the ordinary size. (The
      // test font is wider than any the app ships, so the label itself is no
      // measure here.)
      expect(date.constraints.maxWidth, moreOrLessEquals(44 * 1.5, epsilon: .5));
    }
  });
}
