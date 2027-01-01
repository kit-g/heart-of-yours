// What becomes of a create made offline that the account would not take,
// told where the user is (#917): the presenter, pumped on its own over a real
// [Exercises].
import 'package:flutter_test/flutter_test.dart';
import 'package:heart/presentation/navigation/refused_creates.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';

void main() {
  final mine = Exercise.fromJson({
    'id': 'own-9',
    'name': 'Cable Fly',
    'category': 'Machine',
    'target': 'Chest',
    'own': 1,
  });
  late MockRemoteExerciseService remote;
  late Exercises exercises;
  late Workouts workouts;

  setUp(() {
    remote = MockRemoteExerciseService();
    exercises =
        Exercises(
            remoteService: remote,
            service: MockExerciseService(),
            libraryService: MockExerciseLibraryService(),
            catalogService: MockLocalCatalogService(),
            preferenceService: MockRemoteExercisePreferenceService(),
            pendingService: _Pending(),
          )
          ..userId = 'u1'
          ..isInitialized = true;
    workouts = Workouts(service: MockWorkoutService(), remoteService: MockRemoteWorkoutService());
  });

  /// The server refuses [mine] as made, with nobody there to hear it yet.
  Future<void> refuse(WidgetTester tester) async {
    when(remote.makeExercise(any)).thenThrow(
      ServerRefusal.tryParse(status: 400, method: 'POST', route: '/v1/exercises', body: {'code': 'invalid_category'})!,
    );
    await tester.runAsync(() async {
      await exercises.makeExercise(mine);
      await exercises.sendOwedCreates();
    });
  }

  Widget app({required bool messenger, Key? key, bool screen = true}) {
    final child = MultiProvider(
      providers: [
        ChangeNotifierProvider<Exercises>.value(value: exercises),
        ChangeNotifierProvider<Workouts>.value(value: workouts),
      ],
      child: RefusedCreatesPresenter(key: key, child: const SizedBox.shrink()),
    );
    return switch (messenger) {
      true when !screen => MaterialApp(
        localizationsDelegates: localizationsDelegates,
        supportedLocales: L.supportedLocales,
        home: child,
      ),
      true => MaterialApp(
        localizationsDelegates: localizationsDelegates,
        supportedLocales: L.supportedLocales,
        home: Scaffold(body: child),
      ),
      // no ScaffoldMessenger above it: nowhere to show a snack
      false => Localizations(
        locale: const Locale('en'),
        delegates: localizationsDelegates,
        child: Directionality(textDirection: TextDirection.ltr, child: child),
      ),
    };
  }

  testWidgets('a notice that waited is shown after the first frame, never during a build', (tester) async {
    await refuse(tester);

    await tester.pumpWidget(app(messenger: true));
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.text("Cable Fly couldn't be saved to your account. It stays on this device."), findsOneWidget);
  });

  testWidgets('a notice the presenter could not show waits for one that can', (tester) async {
    await refuse(tester);

    // up, but with nowhere to show it: it is not told, and waits
    await tester.pumpWidget(app(messenger: false));
    await tester.pump();
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(app(messenger: true));
    await tester.pump();

    expect(find.text("Cable Fly couldn't be saved to your account. It stays on this device."), findsOneWidget);
  });

  testWidgets('a notice with a messenger but no screen under it yet waits, quietly (#917)', (tester) async {
    final reported = <Object>[];
    exercises =
        Exercises(
            onError: (error, {stacktrace}) => reported.add(error as Object),
            remoteService: remote,
            service: MockExerciseService(),
            libraryService: MockExerciseLibraryService(),
            catalogService: MockLocalCatalogService(),
            preferenceService: MockRemoteExercisePreferenceService(),
            pendingService: _Pending(),
          )
          ..userId = 'u1'
          ..isInitialized = true;
    await refuse(tester);
    reported.clear();

    await tester.pumpWidget(app(messenger: true, screen: false));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(reported, isEmpty, reason: 'nothing to say yet is no fault');

    await tester.pumpWidget(app(messenger: true));
    await tester.pump();

    expect(find.text("Cable Fly couldn't be saved to your account. It stays on this device."), findsOneWidget);
  });

  testWidgets("one presenter gone after another came leaves the newer one's in place", (tester) async {
    await tester.pumpWidget(app(messenger: true, key: const ValueKey('first')));
    await tester.pump();

    // the next one comes up before the first is gone
    await tester.pumpWidget(app(messenger: true, key: const ValueKey('second')));
    await tester.pump();

    expect(exercises.numbered, isNotNull);
    expect(exercises.onCreateRefused, isNotNull);
  });

  testWidgets('gone, it leaves no listener of its own behind', (tester) async {
    await tester.pumpWidget(app(messenger: true));
    await tester.pump();
    expect(exercises.onCreateRefused, isNotNull);

    await tester.pumpWidget(const SizedBox.shrink());

    expect(exercises.onCreateRefused, isNull);
    expect(workouts.onWorkoutRefused, isNull);
  });

  testWidgets('a workout the account refused is told where the user is', (tester) async {
    await tester.pumpWidget(app(messenger: true));
    await tester.pump();

    workouts.onWorkoutRefused!(Workout(name: 'Push'));
    await tester.pump();

    expect(find.text("Push couldn't be saved to your account. It stays on this device."), findsOneWidget);
  });
}

/// Marks kept in memory.
class _Pending implements PendingExerciseEditService {
  final marked = <String, PendingExerciseEdit>{};

  @override
  Future<Map<String, PendingExerciseEdit>> read(String userId) async => {...marked};

  @override
  Future<void> mark(String exerciseId, String userId, PendingExerciseEdit? edit) async {
    switch (edit) {
      case final PendingExerciseEdit edit:
        marked[exerciseId] = edit;
      case null:
        marked.remove(exerciseId);
    }
  }

  @override
  Future<void> made(Exercise exercise, String userId, {bool unnumbered = false}) => mark(exercise.id, userId, .created);

  @override
  Future<Map<String, String>> numbered(String userId) async => {};

  @override
  Future<void> numberedFrom(String exerciseId, String userId, String? base) async {}

  @override
  Future<void> numberedAs(Exercise exercise, String userId, String base) async {}
}
