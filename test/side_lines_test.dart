import 'package:flutter_test/flutter_test.dart';
import 'package:heart/presentation/routes/history/history.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';

import 'mocks.mocks.dart';

/// Left and right read as one (#549): the History card's best set says its
/// other side beside it, and a side's set alone says its side.
void main() {
  final curl = Exercise(name: 'Curl', category: .dumbbell, target: .arms).copyWith(oneSided: true);

  ExerciseSet done(double weight, int reps, SetSides sides) {
    return ExerciseSet(curl, weight: weight, reps: reps)
      ..sides = sides
      ..isCompleted = true;
  }

  Future<void> pump(WidgetTester tester, List<ExerciseSet> sets) async {
    SharedPreferences.setMockInitialValues({'weightUnit': 'metric', 'distanceUnit': 'metric'});
    final preferences = Preferences();
    await preferences.init();
    final exercises = Exercises(
      remoteService: MockRemoteExerciseService(),
      service: MockExerciseService(),
      libraryService: MockExerciseLibraryService(),
      catalogService: MockLocalCatalogService(),
      preferenceService: MockRemoteExercisePreferenceService(),
    );
    final exercise = WorkoutExercise(starter: sets.first);
    for (final set in sets.skip(1)) {
      exercise.add(set);
    }
    final workout = Workout.fromExercises([exercise])..finish(DateTime.now());

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<Preferences>.value(value: preferences),
          ChangeNotifierProvider<Exercises>.value(value: exercises),
        ],
        child: MaterialApp(
          localizationsDelegates: localizationsDelegates,
          supportedLocales: L.supportedLocales,
          home: Scaffold(
            body: WorkoutItem(workout: workout, showsMenuButton: false),
          ),
        ),
      ),
    );
  }

  testWidgets('a pair at one load says the weight once, left first, and still counts two sets', (tester) async {
    await pump(tester, [done(12, 9, .right), done(12, 10, .left)]);

    expect(find.text('12 kg x 10 / 9 (L/R)'), findsOneWidget);
    expect(find.text('Curl ×2'), findsOneWidget);
  });

  testWidgets('a pair at two loads says both', (tester) async {
    await pump(tester, [done(12, 10, .left), done(10, 9, .right)]);

    expect(find.text('12 kg x 10 / 10 kg x 9 (L/R)'), findsOneWidget);
  });

  testWidgets("a side's set alone says its side", (tester) async {
    await pump(tester, [done(16, 8, .left), done(12, 6, .left)]);

    expect(find.text('16 kg x 8 (L)'), findsOneWidget);
  });
}
