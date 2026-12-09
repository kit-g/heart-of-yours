// An options (⋯) menu's choice (optionItem) has one ink, the item's own,
// covering the whole row: its tile takes no pointer, as a checked choice's
// does, and the two kinds line up.
import 'package:flutter_test/flutter_test.dart';
import 'package:heart/core/theme/theme.dart';
import 'package:heart/core/theme/tokens.dart';
import 'package:heart/presentation/widgets/menu.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  const option = ValueKey('option');
  const checked = ValueKey('checked');

  Future<void> openMenu(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: theme(Preset.ink, Brightness.light),
        home: Scaffold(
          body: Builder(
            builder: (context) {
              return TextButton(
                onPressed: () => showMenu<int>(
                  context: context,
                  position: const .fromLTRB(0, 0, 0, 0),
                  constraints: const .tightFor(width: optionsMenuWidth),
                  items: [
                    optionItem<int>(1, key: option, icon: Icons.add_circle_outline_rounded, title: 'New exercise'),
                    const CheckedPopupMenuItem<int>(key: checked, value: 2, checked: true, child: Text('By category')),
                  ],
                ),
                child: const Text('open'),
              );
            },
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  Iterable<InkWell> inks(WidgetTester tester, Key key) {
    return tester.widgetList<InkWell>(find.descendant(of: find.byKey(key), matching: find.byType(InkWell)));
  }

  testWidgets('the item\'s own ink is the only live one, and covers the row', (tester) async {
    await openMenu(tester);

    final row = tester.getRect(find.byKey(option));
    final live = [
      for (final ink in inks(tester, option))
        if (ink.onTap != null) ink,
    ];
    expect(live, hasLength(1));
    expect(tester.getRect(find.byWidget(live.single)), row);

    // the tile inside lays the row out and takes no pointer
    expect(
      find.ancestor(of: find.byType(ListTile).first, matching: find.byType(IgnorePointer)),
      findsWidgets,
    );
  });

  for (final (edge, dy) in [('top', 2.0), ('bottom', -2.0)]) {
    testWidgets('a tap at the row\'s $edge edge picks it', (tester) async {
      int? picked;
      await tester.pumpWidget(
        MaterialApp(
          theme: theme(Preset.ink, Brightness.light),
          home: Scaffold(
            body: Builder(
              builder: (context) {
                return TextButton(
                  onPressed: () async {
                    picked = await showMenu<int>(
                      context: context,
                      position: const .fromLTRB(0, 0, 0, 0),
                      constraints: const .tightFor(width: optionsMenuWidth),
                      items: [
                        optionItem<int>(1, key: option, icon: Icons.add_circle_outline_rounded, title: 'New exercise'),
                      ],
                    );
                  },
                  child: const Text('open'),
                );
              },
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      final row = tester.getRect(find.byKey(option));
      final y = switch (dy > 0) {
        true => row.top + dy,
        false => row.bottom + dy,
      };
      await tester.tapAt(Offset(row.center.dx, y));
      await tester.pumpAndSettle();
      expect(picked, 1);
    });
  }

  testWidgets('a choice\'s icon and words line up with a checked choice\'s', (tester) async {
    await openMenu(tester);

    final icon = tester.getRect(find.descendant(of: find.byKey(option), matching: find.byType(Icon)));
    final check = tester.getRect(find.descendant(of: find.byKey(checked), matching: find.byType(Icon)));
    expect(icon.left, check.left);

    final words = tester.getRect(find.text('New exercise'));
    final checkedWords = tester.getRect(find.text('By category'));
    expect(words.left, checkedWords.left);

    expect(tester.getSize(find.byKey(option)).height, tester.getSize(find.byKey(checked)).height);
  });
}
