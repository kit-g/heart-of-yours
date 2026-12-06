// A settings row that picks one of a few (#769): segments while they fit one
// row, the value and a menu of the choices when they do not (docs/style.md),
// on the control each platform draws.
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart/presentation/widgets/menu.dart' show MenuValue;
import 'package:heart/presentation/widgets/setting_picker.dart';
import 'package:material_ui/material_ui.dart';

const _labels = {'full': 'Полные', 'compact': 'Компактные'};

Future<List<String?>> _pump(
  WidgetTester tester, {
  required TargetPlatform platform,
  required double textScale,
  double width = 320,
  Map<String, String>? spoken,
}) async {
  final picked = <String?>[];
  tester.view.physicalSize = Size(width, 700);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(platform: platform),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: .linear(textScale)),
        child: child!,
      ),
      home: Scaffold(
        body: Padding(
          padding: const .symmetric(horizontal: 16),
          child: FixedLengthSettingPicker<String>(
            title: 'Карточки истории',
            value: 'full',
            onValueChanged: picked.add,
            labels: _labels,
            spoken: spoken,
          ),
        ),
      ),
    ),
  );
  return picked;
}

final _switcher = find.byWidgetPredicate((widget) => widget is SettingSwitcher);

void main() {
  for (final platform in const [TargetPlatform.android, TargetPlatform.iOS]) {
    group('$platform', () {
      for (final scale in const [1.0, 1.3, 2.0, 3.1]) {
        testWidgets('at ${scale}x the choices are on the screen, as segments only where they fit', (tester) async {
          await _pump(tester, platform: platform, textScale: scale);
          expect(tester.takeException(), isNull);
          expect(find.byType(SingleChildScrollView), findsNothing);

          final segments = _switcher.evaluate().isNotEmpty;
          expect(find.byType(MenuValue), segments ? findsNothing : findsOneWidget);
          final drawn = tester.getRect(segments ? _switcher : find.byType(MenuValue));
          expect(drawn.left, greaterThanOrEqualTo(16));
          expect(drawn.right, lessThanOrEqualTo(320 - 16));
          if (segments) {
            // what the row was told the segments take is what they take
            final told = SettingSwitcher.widthOf(tester.element(_switcher), _labels.values);
            expect(drawn.width, lessThanOrEqualTo(told));
            expect(told - drawn.width, lessThan(8), reason: 'the measure gives up segments that would fit');
          }
        });
      }

      testWidgets('segments at the ordinary size, a menu at the largest', (tester) async {
        // the test font is wider than any the app ships: a wider phone for it
        await _pump(tester, platform: platform, textScale: 1, width: 400);
        expect(_switcher, findsOneWidget);
        await _pump(tester, platform: platform, textScale: 3.1, width: 400);
        expect(_switcher, findsNothing);
        expect(find.descendant(of: find.byType(MenuValue), matching: find.text('Полные')), findsOneWidget);
      });

      testWidgets('the menu picks, and says nothing for the choice already made', (tester) async {
        final picked = await _pump(tester, platform: platform, textScale: 3.1);
        await tester.tap(find.byType(MenuValue));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Компактные').last);
        await tester.pumpAndSettle();
        expect(picked, ['compact']);

        await tester.tap(find.byType(MenuValue));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Полные').last);
        await tester.pumpAndSettle();
        expect(picked, ['compact']);
      });

      testWidgets('an abbreviated choice is read out whole, and is whole in the menu', (tester) async {
        const spoken = {'full': 'Полные карточки', 'compact': 'Компактные карточки'};
        final handle = tester.ensureSemantics();
        await _pump(tester, platform: platform, textScale: 1, width: 400, spoken: spoken);
        expect(find.bySemanticsLabel('Компактные карточки'), findsOneWidget);
        handle.dispose();

        await _pump(tester, platform: platform, textScale: 3.1, spoken: spoken);
        await tester.tap(find.byType(MenuValue));
        await tester.pumpAndSettle();
        expect(find.text('Компактные карточки'), findsOneWidget);
      });
    });
  }

  testWidgets('a taller label is not cut by its segment (Android)', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.android),
        home: Scaffold(
          body: Center(
            child: MediaQuery(
              data: const MediaQueryData(textScaler: .linear(2)),
              child: SettingSwitcher<String>(
                value: 'kg',
                onValueChanged: (_) {},
                children: const {'kg': Text('kg'), 'lb': Text('lb')},
              ),
            ),
          ),
        ),
      ),
    );
    final label = tester.getRect(find.text('kg'));
    final segments = tester.getRect(find.byType(ToggleButtons));
    expect(label.height, greaterThan(28));
    expect(label.top, greaterThanOrEqualTo(segments.top));
    expect(label.bottom, lessThanOrEqualTo(segments.bottom));
  });

  test('platform override is not left on', () => expect(debugDefaultTargetPlatformOverride, isNull));
}
