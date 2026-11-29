import 'package:flutter_test/flutter_test.dart';
import 'package:heart/presentation/widgets/program_card.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  Future<void> pump(WidgetTester tester, Widget card) {
    return tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(child: SizedBox(width: 320, child: card)),
        ),
      ),
    );
  }

  testWidgets('the way in is a chevron, unless the card has its one action', (tester) async {
    await pump(tester, ProgramCard(name: 'Split', status: 'Paused', onTap: () {}));
    expect(find.byIcon(Icons.event_repeat_rounded), findsOneWidget);
    expect(find.text('Paused'), findsOneWidget);
    expect(find.byIcon(Icons.chevron_right_rounded), findsOneWidget);

    await pump(tester, ProgramCard(name: 'Split', action: const Icon(Icons.cloud_off_rounded), onTap: () {}));
    expect(find.byIcon(Icons.chevron_right_rounded), findsNothing);
    expect(find.byIcon(Icons.cloud_off_rounded), findsOneWidget);

    // open already: nothing to point at
    await pump(tester, const ProgramCard(name: 'Split'));
    expect(find.byIcon(Icons.chevron_right_rounded), findsNothing);
  });

  testWidgets('the one open beside a list says so, not only shows it', (tester) async {
    final said = find.byWidgetPredicate((it) => it is Semantics && it.properties.selected == true);
    await pump(tester, ProgramCard(name: 'Split', selected: true, onTap: () {}));
    expect(said, findsOneWidget);
    await pump(tester, ProgramCard(name: 'Split', onTap: () {}));
    expect(said, findsNothing);
  });

  testWidgets('a long name takes two lines before it is cut', (tester) async {
    await pump(tester, ProgramCard(name: 'A very long program name that goes on and on', onTap: () {}));
    expect(tester.widget<Text>(find.textContaining('A very long')).maxLines, 2);
  });
}
