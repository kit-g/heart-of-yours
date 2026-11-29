// The program fields form, pumped directly: what a save does to the page once
// it answers.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:heart/presentation/routes/workout/workout.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart' show Program;
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';

import 'support/harness.dart';

void main() {
  final program = Program(id: 'p1', name: 'Waves', perWeek: 3, createdAt: DateTime.utc(2026, 10, 1));

  late Preferences preferences;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    preferences = Preferences();
    await preferences.init();
  });

  /// The form while [shown] says so, saving through [onSave].
  Future<void> pump(
    WidgetTester tester, {
    required ValueNotifier<bool> shown,
    required Future<bool> Function() onSave,
    required VoidCallback onDone,
  }) {
    return tester.pumpWidget(
      ChangeNotifierProvider<Preferences>.value(
        value: preferences,
        child: MaterialApp(
          localizationsDelegates: localizationsDelegates,
          supportedLocales: L.supportedLocales,
          home: ValueListenableBuilder(
            valueListenable: shown,
            builder: (_, shown, _) => switch (shown) {
              true => ProgramFieldsForm(
                initial: program,
                title: 'Program',
                saveLabel: 'Save',
                onSave: (_) => onSave(),
                onDone: onDone,
              ),
              false => const SizedBox.shrink(),
            },
          ),
        ),
      ),
    );
  }

  Future<void> save(WidgetTester tester) async {
    await tester.ensureVisible(find.byKey(AppKeys.programFormSave));
    await tester.tapByKey(AppKeys.programFormSave);
  }

  testWidgets('a save that went through leaves the page', (tester) async {
    final shown = ValueNotifier(true);
    addTearDown(shown.dispose);
    var left = 0;
    await pump(tester, shown: shown, onSave: () async => true, onDone: () => left++);

    await save(tester);
    await tester.pump();

    expect(left, 1);
  });

  testWidgets('a save that did not go through stays', (tester) async {
    final shown = ValueNotifier(true);
    addTearDown(shown.dispose);
    var left = 0;
    await pump(tester, shown: shown, onSave: () async => false, onDone: () => left++);

    await save(tester);
    await tester.pump();

    expect(left, 0);
  });

  testWidgets('a save that answers after the form has gone leaves nothing (#775)', (tester) async {
    // The routes hand `context.pop` over as the way out. With the form's route
    // already gone, that looked a router up from a dead context and threw
    // "No GoRouter found in context", recorded fatal (HEART-OF-YOURS-36).
    final shown = ValueNotifier(true);
    addTearDown(shown.dispose);
    final answer = Completer<bool>();
    var left = 0;
    await pump(tester, shown: shown, onSave: () => answer.future, onDone: () => left++);

    await save(tester);
    shown.value = false;
    await tester.pump();
    expect(find.byType(ProgramFieldsForm), findsNothing);

    answer.complete(true);
    await tester.pump();

    expect(left, 0);
    expect(tester.takeException(), isNull);
  });
}
