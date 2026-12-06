// The new-exercise dialog's header — Close, its title, Save — on a narrow
// phone, in every language and at twice the text size, measured with the
// app's own fonts (#853).
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart/presentation/widgets/buttons.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart_language/heart_language.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';
import 'support/harness.dart';

void main() {
  late MockLocalDatabase db;
  late MockApi api;
  late MockCdn cdn;

  setUpAll(loadAppFonts);

  setUp(() {
    db = MockLocalDatabase();
    api = MockApi();
    cdn = MockCdn();
    stubStartup(db, api);
    when(db.storeExercises(any, userId: anyNamed('userId'))).thenAnswer((_) async {});
  });

  for (final locale in L.supportedLocales) {
    for (final width in [320.0, 390.0]) {
      for (final scale in [1.0, 2.0]) {
        testWidgets(
          'under $locale at ${width.round()}dp and ${scale}x text the header keeps Close, its title and Save',
          (
            tester,
          ) async {
            tester.platformDispatcher.textScaleFactorTestValue = scale;
            addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
            tester.view.physicalSize = Size(width, 780) * 3;
            tester.view.devicePixelRatio = 3;
            addTearDown(tester.view.reset);
            tester.platformDispatcher.localesTestValue = [locale];
            addTearDown(tester.platformDispatcher.clearLocalesTestValue);
            await const TestAppHarness().pumpHeartApp(
              tester,
              db: db,
              api: api,
              cdn: cdn,
              firebaseAuth: MockFirebaseAuth(signedIn: false),
              hasLocalNotifications: false,
              settle: false,
            );
            await tester.pumpTimes();
            final l = L.of(tester.element(find.byType(Navigator).first));

            await tester.tapByKey(AppKeys.exercisesStack);
            await tester.pumpTimes();
            await tester.tap(find.byTooltip(l.exerciseOptions));
            await tester.pumpTimes();
            await tester.tap(find.text(l.newExercise));
            await tester.pumpTimes();

            final header = tester.renderObject<RenderFlex>(
              find.ancestor(of: find.byTooltip(l.close).last, matching: find.byType(Row)).first,
            );
            var taken = 0.0;
            header.visitChildren((child) => taken += (child as RenderBox).size.width);
            expect(taken, lessThanOrEqualTo(header.size.width + .5), reason: 'the header runs past its row');

            final card = tester.getRect(
              find.ancestor(of: find.text(l.createNewExercise), matching: find.byType(Card)).first,
            );
            final title = tester.renderObject<RenderParagraph>(find.text(l.createNewExercise));
            expect(title.didExceedMaxLines, isFalse, reason: 'the title is cut');
            expect(
              title.getMinIntrinsicWidth(double.infinity),
              lessThanOrEqualTo(title.size.width + .5),
              reason: 'a word of the title is broken',
            );
            final save = tester.getRect(find.widgetWithText(PrimaryButton, l.save));
            final close = tester.getRect(find.byTooltip(l.close).last);
            for (final (what, rect) in [
              ('Close', close),
              ('the title', tester.getRect(find.text(l.createNewExercise))),
              ('Save', save),
            ]) {
              expect(rect.left, greaterThanOrEqualTo(card.left), reason: '$what leaves the card');
              expect(rect.right, lessThanOrEqualTo(card.right), reason: '$what leaves the card');
            }
            final label = tester.renderObject<RenderParagraph>(
              find.descendant(of: find.widgetWithText(PrimaryButton, l.save), matching: find.text(l.save)),
            );
            expect(label.didExceedMaxLines, isFalse, reason: 'Save is cut');

            // …and further down, the muscles' role: segments while they fit
            // the card, the role and a menu of the two where they cannot
            // (#861). Either way nothing under the header runs off the card.
            await tester.ensureVisible(find.byKey(AppKeys.musclePickerRole));
            await tester.pumpTimes();
            final role = tester.getRect(find.byKey(AppKeys.musclePickerRole));
            expect(role.left, greaterThanOrEqualTo(card.left), reason: 'the role leaves the card');
            expect(role.right, lessThanOrEqualTo(card.right), reason: 'the role leaves the card');
            final segments = find.descendant(
              of: find.byKey(AppKeys.musclePickerRole),
              matching: find.text(l.exerciseMusclesSecondary),
            );
            if (segments.evaluate().isEmpty) {
              // the menu's: the chosen role is shown, and the other is a tap away
              await tester.tap(
                find.descendant(
                  of: find.byKey(AppKeys.musclePickerRole),
                  matching: find.text(l.exerciseMusclesPrimary),
                ),
              );
              await tester.pumpTimes();
              await tester.tap(find.text(l.exerciseMusclesSecondary).last);
              await tester.pumpTimes();
              expect(
                find.descendant(
                  of: find.byKey(AppKeys.musclePickerRole),
                  matching: find.text(l.exerciseMusclesSecondary),
                ),
                findsOneWidget,
              );
            }
          },
        );
      }
    }
  }
}
