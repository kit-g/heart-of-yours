// The name dialog (#753), pumped directly: a coach's name for a client, a
// student's for a coach.
import 'dart:async';

import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:heart/core/utils/coaching.dart';
import 'package:heart/presentation/widgets/buttons.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart/presentation/widgets/person_name.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';
import 'support/harness.dart';

void main() {
  late MockApi api;
  late Coaching coaching;
  final navigator = GlobalKey<NavigatorState>();

  Connection whiskers(String? given) => Connection(
    targetId: 'whiskers',
    role: .student,
    domain: .fitness,
    status: .active,
    createdAt: DateTime.utc(2026, 11, 8),
    connectionId: 'c1',
    name: given ?? 'Whiskers',
    namedByYou: given != null,
    nameSetByYou: given != null,
  );

  setUp(() async {
    api = MockApi();
    when(api.getConnections()).thenAnswer((_) async => [whiskers('Coach W')]);
    when(api.getHiddenWorkouts()).thenAnswer((_) async => []);
    coaching = Coaching(service: RemoteCoaching(api));
    await coaching.load();
  });

  /// A page with the way to the dialog, on a screen of [size] with [keyboard]
  /// points of it under the keyboard, at [textScale].
  Future<void> pump(
    WidgetTester tester, {
    Size size = const Size(400, 800),
    double keyboard = 0,
    double textScale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ChangeNotifierProvider<Coaching>.value(
        value: coaching,
        child: MaterialApp(
          navigatorKey: navigator,
          localizationsDelegates: localizationsDelegates,
          supportedLocales: L.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              viewInsets: .only(bottom: keyboard),
              textScaler: .linear(textScale),
            ),
            child: child!,
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => renamePerson(context, connectionId: 'c1', given: 'Coach W', removable: true),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpTimes();
  }

  testWidgets('with the keyboard up on a short phone it scrolls, and every button is reached', (tester) async {
    // 360x640 with a 270pt keyboard overflowed by 42pt once Remove showed
    for (final (size, scale) in [
      (const Size(360, 640), 1.0),
      (const Size(375, 667), 1.0),
      (const Size(360, 640), 2.0),
    ]) {
      await pump(tester, size: size, keyboard: 270, textScale: scale);

      expect(tester.takeException(), isNull, reason: 'nothing overflows at $size x$scale');
      for (final key in [AppKeys.personNameRemove, AppKeys.personNameSave]) {
        await tester.ensureVisible(find.byKey(key));
        await tester.pump();
        expect(find.byKey(key).hitTestable(), findsOneWidget, reason: '$key at $size x$scale');
      }
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets("Save's label is the accent fill's own ink, not the page's", (tester) async {
    // a theme's text style handed to the label carried the page's dark ink
    // onto the accent: Save read as a slab with no word on it
    await pump(tester);

    final label = find.descendant(of: find.byKey(AppKeys.personNameSave), matching: find.text('Save'));
    final colorScheme = Theme.of(tester.element(label)).colorScheme;
    final drawn = tester.renderObject<RenderParagraph>(label).text.style!.color;
    expect(drawn, colorScheme.onTertiaryContainer);
  });

  testWidgets('a save that lands under a page opened over the dialog leaves it usable, not stuck', (tester) async {
    final answer = Completer<Connection>();
    when(api.nameConnection('c1', 'Whisk')).thenAnswer((_) => answer.future);
    await pump(tester);
    await tester.enterText(find.byKey(AppKeys.personNameField), 'Whisk');
    await tester.pump();
    await tester.tapByKey(AppKeys.personNameSave);

    // a push note's tap, a link: something opens over it while it saves
    unawaited(
      navigator.currentState!.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('over')))),
    );
    await tester.pumpTimes();
    answer.complete(whiskers('Whisk'));
    await tester.pumpTimes();
    expect(find.text('over'), findsOneWidget, reason: 'the page over it was not the one popped');

    navigator.currentState!.pop();
    await tester.pumpTimes();

    expect(coaching.coaches.single.name, 'Whisk', reason: 'the name was saved');
    expect(find.byKey(AppKeys.personNameField), findsOneWidget);
    expect(
      tester.widget<PrimaryButton>(find.byKey(AppKeys.personNameSave)).onPressed,
      isNotNull,
      reason: 'usable again',
    );
    await tester.tap(find.text('Cancel'));
    await tester.pumpTimes();
    expect(find.byKey(AppKeys.personNameField), findsNothing, reason: 'and it closes');
  });
}
