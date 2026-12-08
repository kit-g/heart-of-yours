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

    expect(find.text('12 kg x 10 / 9'), findsOneWidget);
    expect(find.text('(L/R)'), findsOneWidget);
    expect(find.text('Curl ×2'), findsOneWidget);
  });

  testWidgets('a pair at two loads says both', (tester) async {
    await pump(tester, [done(12, 10, .left), done(10, 9, .right)]);

    expect(find.text('12 kg x 10 / 10 kg x 9'), findsOneWidget);
    expect(find.text('(L/R)'), findsOneWidget);
  });

  testWidgets("a side's set alone says its side", (tester) async {
    await pump(tester, [done(16, 8, .left), done(12, 6, .left)]);

    expect(find.text('16 kg x 8'), findsOneWidget);
    expect(find.text('(L)'), findsOneWidget);
  });

  testWidgets('a set taken to failure still pairs with the other side', (tester) async {
    await pump(tester, [done(12, 10, .left), done(12, 8, .right)..setType = .failure]);

    expect(find.text('12 kg x 10 / 8'), findsOneWidget);
    expect(find.text('(L/R)'), findsOneWidget);
  });

  testWidgets("a side's drops follow its own number, and a drop between the sides does not part them", (tester) async {
    final drop = ExerciseSet(curl, weight: 8, reps: 8, setType: .drop)..isCompleted = true;
    await pump(tester, [done(12, 10, .left), drop, done(12, 9, .right)]);

    expect(find.text('12 kg x 10 → 8 x 8 / 9'), findsOneWidget);
    expect(find.text('(L/R)'), findsOneWidget);
  });

  testWidgets('on a narrow phone the numbers are cut short and the side mark is kept whole', (tester) async {
    tester.view
      ..physicalSize = const Size(320, 640)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pump(tester, [done(26.5, 10, .left), done(22.5, 9, .right)]);

    final mark = find.text('(L/R)');
    expect(mark, findsOneWidget);
    final numbers = tester.widget<Text>(find.textContaining('26.5 kg x 10 / 22.5 kg x 9'));
    expect(numbers.overflow, TextOverflow.ellipsis);
    expect(tester.getRect(mark).right, lessThanOrEqualTo(320));
  });
}
