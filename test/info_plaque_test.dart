import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart/presentation/widgets/info_plaque.dart';
import 'package:material_ui/material_ui.dart';

/// The one info plaque (#786): words on the fill, a glyph before them, and
/// its actions after them at the bottom right.
void main() {
  const words = "This device can't open some messages yet. Approve it from another device where you use Heart.";

  Future<void> pump(WidgetTester tester, Widget child, {double width = 390, double scale = 1}) {
    tester.view.physicalSize = Size(width, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    return tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(size: Size(width, 900), textScaler: .linear(scale)),
          child: Scaffold(
            body: SingleChildScrollView(padding: const .all(16), child: child),
          ),
        ),
      ),
    );
  }

  testWidgets('its actions sit under its words, at the end', (tester) async {
    var taps = 0;
    await pump(
      tester,
      InfoPlaque(
        icon: Icons.key_rounded,
        kind: .ask,
        words: words,
        actions: [PlaqueAction(label: 'Your devices', onPressed: () => taps++)],
      ),
    );

    final plaque = tester.getRect(find.byType(InfoPlaque));
    final said = tester.getRect(find.text(words));
    final action = tester.getRect(find.text('Your devices'));
    expect(action.top, greaterThan(said.bottom));
    expect(plaque.right - action.right, lessThan(40));
    expect(action.left - plaque.left, greaterThan(plaque.right - action.right));

    await tester.tap(find.text('Your devices'));
    expect(taps, 1);
  });

  testWidgets('the glyph says what kind it is', (tester) async {
    for (final kind in PlaqueKind.values) {
      await pump(tester, InfoPlaque(icon: Icons.key_rounded, kind: kind, words: words));
      final context = tester.element(find.byType(InfoPlaque));
      final ColorScheme(:onSurfaceVariant, :primary, :error) = Theme.of(context).colorScheme;
      expect(
        tester.widget<Icon>(find.byIcon(Icons.key_rounded)).color,
        switch (kind) {
          .note => onSurfaceVariant,
          .ask => primary,
          .wrong => error,
        },
      );
    }
  });

  testWidgets('a screen reader hears the words, then the action', (tester) async {
    final handle = tester.ensureSemantics();
    await pump(
      tester,
      InfoPlaque(
        icon: Icons.key_rounded,
        words: words,
        actions: [PlaqueAction(label: 'Your devices', onPressed: () {})],
      ),
    );

    final said = tester.getSemantics(find.text(words));
    final action = tester.getSemantics(find.text('Your devices'));
    final order = <int>[];
    void walk(SemanticsNode node) {
      order.add(node.id);
      node.visitChildren((child) {
        walk(child);
        return true;
      });
    }

    walk(tester.getSemantics(find.byType(InfoPlaque)));
    expect(order.indexOf(said.id), lessThan(order.indexOf(action.id)));
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    handle.dispose();
  });

  testWidgets('busy, a spinner stands where the actions were', (tester) async {
    await pump(
      tester,
      InfoPlaque(
        words: words,
        busy: true,
        actions: [PlaqueAction(label: 'Retry', onPressed: () {})],
      ),
    );

    expect(find.text('Retry'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  });

  testWidgets('it holds on a small phone at the largest text, with two long actions', (tester) async {
    await pump(
      tester,
      width: 320,
      scale: 2,
      InfoPlaque(
        icon: Icons.key_rounded,
        kind: .wrong,
        words: words,
        actions: [
          PlaqueAction(label: 'Скопировать ссылку', icon: Icons.link_rounded, onPressed: () {}),
          PlaqueAction(label: 'Ваши устройства', onPressed: () {}),
        ],
      ),
    );

    expect(tester.takeException(), isNull);
    final plaque = tester.getRect(find.byType(InfoPlaque));
    for (final label in ['Скопировать ссылку', 'Ваши устройства']) {
      final rect = tester.getRect(find.text(label));
      expect(rect.left, greaterThanOrEqualTo(plaque.left));
      expect(rect.right, lessThanOrEqualTo(plaque.right));
    }
  });
}
