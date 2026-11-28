import 'package:flutter_test/flutter_test.dart';
import 'package:heart/core/utils/coaching.dart';
import 'package:heart/presentation/routes/history/history.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';

/// A session a coach logged for someone says so on its History card (#560),
/// while Your coach is on; one of their own says nothing.
void main() {
  /// [coaches] are who this person is a student of, as their connections
  /// name them.
  Future<void> pump(
    WidgetTester tester,
    Workout workout, {
    bool yourCoach = true,
    List<Connection> coaches = const [],
  }) async {
    SharedPreferences.setMockInitialValues({'feature-yourCoach': yourCoach ? 'on' : 'off'});
    final preferences = Preferences();
    await preferences.init();
    final api = MockApi();
    when(api.getConnections()).thenAnswer((_) async => coaches);
    when(api.getHiddenWorkouts()).thenAnswer((_) async => []);
    final coaching = Coaching(service: RemoteCoaching(api));
    await coaching.load();
    final exercises = Exercises(
      remoteService: MockRemoteExerciseService(),
      service: MockExerciseService(),
      libraryService: MockExerciseLibraryService(),
      catalogService: MockLocalCatalogService(),
      preferenceService: MockRemoteExercisePreferenceService(),
    );
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<Preferences>.value(value: preferences),
          ChangeNotifierProvider<Exercises>.value(value: exercises),
          ChangeNotifierProvider<Coaching>.value(value: coaching),
        ],
        child: MaterialApp(
          localizationsDelegates: localizationsDelegates,
          supportedLocales: L.supportedLocales,
          home: Scaffold(body: WorkoutItem(workout: workout, showsMenuButton: false)),
        ),
      ),
    );
  }

  Workout session({String? loggedByName}) {
    return Workout.fromJson({
      'id': 'w1',
      'name': 'Day B',
      'start': '2026-11-07T20:00:00Z',
      'end': '2026-11-07T21:00:00Z',
      'loggedBy': ?switch (loggedByName) {
        String _ => 'whiskers',
        null => null,
      },
      'loggedByName': ?loggedByName,
      'exercises': <Object>[],
    });
  }

  testWidgets("a coach's session names who logged it", (tester) async {
    await pump(tester, session(loggedByName: 'Whiskers'));

    expect(find.byKey(AppKeys.loggedBy('w1')), findsOneWidget);
    expect(find.text('Logged by Whiskers'), findsOneWidget);
  });

  testWidgets("the student's own name for that coach shows over the one the session came with (#753)", (
    tester,
  ) async {
    // the session was read before the rename: its name is the older one
    final whiskers = Connection(
      targetId: 'whiskers',
      role: .student,
      domain: .fitness,
      status: .active,
      createdAt: DateTime.utc(2026, 11, 1),
      connectionId: 'c-whiskers',
      name: 'Coach W',
      namedByYou: true,
      nameSetByYou: true,
    );
    await pump(tester, session(loggedByName: 'Whiskers'), coaches: [whiskers]);

    expect(find.text('Logged by Coach W'), findsOneWidget);
    expect(find.text('Logged by Whiskers'), findsNothing);
  });

  testWidgets('one of their own says nothing of it', (tester) async {
    await pump(tester, session());

    expect(find.byKey(AppKeys.loggedBy('w1')), findsNothing);
  });

  testWidgets('with Your coach off, it is a workout like any other', (tester) async {
    await pump(tester, session(loggedByName: 'Whiskers'), yourCoach: false);

    expect(find.byKey(AppKeys.loggedBy('w1')), findsNothing);
  });
}
