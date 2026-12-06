// The new-exercise dialog's header — Close, its title, Save — and the muscles'
// role under it, on a narrow phone, in every language and up to the largest
// text size, measured with the app's own fonts (#853, #861).
import 'dart:async';
import 'dart:math';

import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart/core/theme/state.dart';
import 'package:heart/core/theme/tokens.dart';
import 'package:heart/core/utils/visual.dart';
import 'package:heart/presentation/widgets/buttons.dart';
import 'package:heart/presentation/widgets/exercises/new_exercise_dialog.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';
import 'support/harness.dart';

/// Where the title is drawn: between Close and Save, or on a line under them.
enum _Title { beside, under }

void main() {
  late MockLocalDatabase db;
  late MockApi api;
  late MockCdn cdn;

  final own = Exercise.fromJson({
    'id': '019e8b5d-c52d-729e-be9c-a5403b04fd1b',
    'name': 'Landmine Press',
    'category': 'Barbell',
    'target': 'Shoulders',
    'own': 1,
  });

  setUpAll(loadAppFonts);

  setUp(() {
    db = MockLocalDatabase();
    api = MockApi();
    cdn = MockCdn();
    stubStartup(db, api);
    when(db.storeExercises(any, userId: anyNamed('userId'))).thenAnswer((_) async {});
  });

  /// Opens the dialog over the app at [width] and [scale], checks that
  /// nothing was reported on the way and that the header is whole, and
  /// answers where its title went.
  Future<_Title> header(
    WidgetTester tester, {
    required Locale locale,
    required double width,
    required double scale,
    Preset? preset,
    bool edit = false,
  }) async {
    final reported = <FlutterErrorDetails>[];
    final onError = FlutterError.onError;
    FlutterError.onError = reported.add;
    addTearDown(() => FlutterError.onError = onError);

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
    if (preset case final preset?) {
      AppTheme.of(tester.element(find.byType(MaterialApp))).preset = preset;
      await tester.pumpTimes();
    }
    // whatever the pages under the dialog do at this size is theirs to
    // answer for; from here on, every report is the dialog's
    reported.clear();

    // below the app's localizations and navigator, as a page's would be
    final context = tester.element(find.byType(Scaffold).first);
    final l = L.of(context);
    unawaited(switch (edit) {
      true => showEditExerciseDialog(context, own),
      false => showNewExerciseDialog(context),
    });
    await tester.pumpTimes();
    // put back before anything is expected: an expectation that fails with
    // the handler still ours is reported as the handler's fault, and the
    // file hangs on it
    FlutterError.onError = onError;
    expect(reported.map((details) => details.exceptionAsString()), isEmpty);
    final words = switch (edit) {
      true => l.editOwnExercise,
      false => l.createNewExercise,
    };

    final row = find.ancestor(of: find.byTooltip(l.close).last, matching: find.byType(Row)).first;
    final flex = tester.renderObject<RenderFlex>(row);
    var taken = 0.0;
    flex.visitChildren((child) => taken += (child as RenderBox).size.width);
    expect(taken, lessThanOrEqualTo(flex.size.width + .5), reason: 'the header runs past its row');

    final card = tester.getRect(find.ancestor(of: find.text(words), matching: find.byType(Card)).first);
    final title = tester.renderObject<RenderParagraph>(find.text(words));
    expect(
      title.textScaler.scale(10),
      lessThanOrEqualTo(10 * FixedHeightHeaderDelegate.pinnedTextScale),
      reason: 'the header grows past a pinned header\'s size',
    );
    expect(
      title.getMinIntrinsicWidth(double.infinity),
      lessThanOrEqualTo(title.size.width + .5),
      reason: 'a word of the title is broken',
    );
    final whole = TextPainter(text: title.text, textDirection: .ltr, textScaler: title.textScaler)
      ..layout(maxWidth: title.size.width);
    addTearDown(whole.dispose);
    expect(title.size.height, greaterThanOrEqualTo(whole.height - .5), reason: 'the title is cut');

    final save = find.widgetWithText(PrimaryButton, l.save);
    for (final (what, rect) in [
      ('Close', tester.getRect(find.byTooltip(l.close).last)),
      ('the title', tester.getRect(find.text(words))),
      ('Save', tester.getRect(save)),
    ]) {
      expect(rect.left, greaterThanOrEqualTo(card.left), reason: '$what leaves the card');
      expect(rect.right, lessThanOrEqualTo(card.right), reason: '$what leaves the card');
      expect(rect.top, greaterThanOrEqualTo(card.top), reason: '$what leaves the card');
    }
    // Save's label has the one line it asks for, at its full width
    final label = tester.renderObject<RenderParagraph>(find.descendant(of: save, matching: find.text(l.save)));
    expect(
      label.size.width,
      greaterThanOrEqualTo(label.getMaxIntrinsicWidth(double.infinity) - .5),
      reason: 'Save is squeezed',
    );

    // heard first, as the header it is, wherever it is drawn
    final heard = tester.getSemantics(find.text(words));
    expect(heard, isSemantics(isHeader: true, label: words));
    expect(heard.sortKey, const OrdinalSortKey(0));
    // …and Close after it: its own node sits under the one that orders it
    expect(
      find
          .ancestor(
            of: find.byTooltip(l.close).last,
            matching: find.byWidgetPredicate(
              (widget) => widget is Semantics && widget.properties.sortKey == const OrdinalSortKey(1),
            ),
            // the nearest: the route above has an order of its own
          )
          .first,
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: row,
        matching: find.byWidgetPredicate(
          (widget) => widget is Semantics && widget.properties.sortKey == const OrdinalSortKey(1),
        ),
      ),
      findsOneWidget,
    );

    final bar = tester.getRect(row);
    final place = tester.getRect(find.text(words));
    final where = switch (place.top >= bar.bottom - .5) {
      true => _Title.under,
      false => _Title.beside,
    };
    if (where == .beside) {
      expect(place.bottom, lessThanOrEqualTo(bar.bottom + .5), reason: 'the title hangs out of its row');
    }

    return where;
  }

  for (final locale in L.supportedLocales) {
    for (final width in [320.0, 360.0, 390.0]) {
      for (final scale in [1.0, 2.0, 3.1]) {
        testWidgets(
          'under $locale at ${width.round()}dp and ${scale}x text the header keeps Close, its title and Save',
          (tester) async {
            await header(tester, locale: locale, width: width, scale: scale);
            final l = L.of(tester.element(find.byKey(AppKeys.newExerciseName)));
            final reported = <FlutterErrorDetails>[];
            final onError = FlutterError.onError;
            FlutterError.onError = reported.add;
            addTearDown(() => FlutterError.onError = onError);

            // …and further down, the muscles' role: segments while they fit
            // the card, the role and a menu of the two where they cannot
            // (#861). Either way nothing under the header runs off the card.
            final card = tester.getRect(
              find.ancestor(of: find.byKey(AppKeys.newExerciseName), matching: find.byType(Card)).first,
            );
            await tester.ensureVisible(find.byKey(AppKeys.musclePickerRole));
            await tester.pumpTimes();
            FlutterError.onError = onError;
            expect(reported.map((details) => details.exceptionAsString()), isEmpty);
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
            expect(tester.takeException(), isNull);
          },
        );
      }
    }

    // the other title through the same header, and the widest face
    for (final scale in [1.0, 2.0, 3.1]) {
      testWidgets('under $locale at 320dp and ${scale}x text the edit title is whole too', (tester) async {
        await header(tester, locale: locale, width: 320, scale: scale, edit: true);

        // …and, on an exercise whose weight counts, the two switches that
        // say how (#624): inside the card, every word of them whole
        final reported = <FlutterErrorDetails>[];
        final onError = FlutterError.onError;
        FlutterError.onError = reported.add;
        addTearDown(() => FlutterError.onError = onError);
        final card = tester.getRect(
          find.ancestor(of: find.byKey(AppKeys.newExerciseName), matching: find.byType(Card)).first,
        );
        final rects = <Rect>[];
        final lines = <RenderParagraph>[];
        for (final key in const [AppKeys.newExerciseWeightInEachHand, AppKeys.newExerciseOneSided]) {
          await tester.ensureVisible(find.byKey(key));
          await tester.pumpTimes();
          rects.add(tester.getRect(find.byKey(key)));
          lines.addAll(
            tester.renderObjectList<RenderParagraph>(
              find.descendant(of: find.byKey(key), matching: find.byType(RichText)),
            ),
          );
        }
        FlutterError.onError = onError;
        expect(reported.map((details) => details.exceptionAsString()), isEmpty);
        expect(lines, hasLength(4));
        for (final rect in rects) {
          expect(rect.left, greaterThanOrEqualTo(card.left), reason: 'a switch leaves the card');
          expect(rect.right, lessThanOrEqualTo(card.right), reason: 'a switch leaves the card');
        }
        for (final line in lines) {
          // whole, unless the word is wider than the card has to give: then
          // the line has all of it, the switch under the words
          final room = rects.first.width;
          expect(
            line.getMinIntrinsicWidth(double.infinity),
            lessThanOrEqualTo(max(line.size.width, room) + .5),
            reason: 'a word of "${line.text.toPlainText()}" is broken',
          );
          if (line.getMinIntrinsicWidth(double.infinity) > line.size.width + .5) {
            expect(line.size.width, greaterThanOrEqualTo(room - .5), reason: 'broken with room to spare');
          }
          expect(line.didExceedMaxLines, isFalse);
        }
        expect(tester.takeException(), isNull);
      });

      testWidgets('under $locale at 320dp and ${scale}x text, in ember\'s wider face', (tester) async {
        await header(tester, locale: locale, width: 320, scale: scale, preset: .ember);
        await header(tester, locale: locale, width: 320, scale: scale, preset: .ember, edit: true);
      });
    }
  }

  // Where the title goes is the fix itself: beside the buttons while every
  // word of it fits there, under them only when one does not.
  for (final (locale, width, scale, where) in const [
    (Locale('en'), 390.0, 1.0, _Title.beside),
    (Locale('en'), 320.0, 1.0, _Title.beside),
    (Locale('fr'), 320.0, 2.0, _Title.under),
    (Locale('ru'), 320.0, 2.0, _Title.under),
  ]) {
    testWidgets('under $locale at ${width.round()}dp and ${scale}x text the title is ${where.name} the buttons', (
      tester,
    ) async {
      expect(await header(tester, locale: locale, width: width, scale: scale), where);
    });
  }
}
