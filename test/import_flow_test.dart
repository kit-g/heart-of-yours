// The import page end to end minus the native pieces: the platform file
// picker is faked at the platform-interface seam and the HTTP layer is a
// canned handler, so the test drives the real page through the real
// Api.importWorkouts — pick a file, watch the report render, or the
// rejection, or nothing at all when the picker is dismissed.
import 'dart:convert';

import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart/presentation/routes/settings/settings.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart_api/heart_api.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';
import 'support/file_picker.dart';
import 'support/harness.dart';

const _csv =
    'Date,Workout Name,Exercise Name,Set Order,Weight,Reps\n'
    '2024-01-01 10:00:00,Push Day,Bench Press (Barbell),1,60,8';

void main() {
  late MockLocalDatabase db;
  late MockApi api;
  late MockCdn cdn;
  late TestAppHarness harness;
  late List<http.Request> requests;

  setUp(() {
    SharedPreferences.setMockInitialValues({});

    db = MockLocalDatabase();
    api = MockApi();
    cdn = MockCdn();
    harness = const TestAppHarness();
    requests = [];

    // same baseline stubs as a11y.dart
    when(
      db.getWorkoutSummary(weeksBack: anyNamed('weeksBack'), userId: anyNamed('userId')),
    ).thenAnswer((_) async => WorkoutAggregation.empty());
    when(db.getWeeklyWorkoutCount(any)).thenAnswer((_) async => 0);
    when(db.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, <Exercise>[]));
    when(api.getExercises()).thenAnswer((_) async => <Exercise>[]);
    when(api.getOwnExerciseList()).thenAnswer((_) async => (exercises: <Exercise>[], listed: null));
    when(db.getChartRows(any)).thenAnswer((_) async => <Map<String, Object?>>[]);
    when(db.getActiveWorkout(any)).thenAnswer((_) async => null);
    when(db.getWorkoutHistory(any)).thenAnswer((_) async => <Workout>[]);
    when(
      db.getWorkoutGallery(userId: anyNamed('userId')),
    ).thenAnswer((_) async => ProgressGalleryResponse(images: <WorkoutImage>[]));
    when(
      api.getWorkoutGallery(cursor: anyNamed('cursor')),
    ).thenAnswer((_) async => ProgressGalleryResponse.fromJson({}));
  });

  /// The page calls the [Api] singleton; point its HTTP layer at canned
  /// bodies — [preview] answers the dry run, [report] the commit.
  void serveImport({
    int statusCode = 200,
    Map<String, dynamic> preview = const {},
    Map<String, dynamic> report = const {},
  }) {
    Api(
      gateway: 'api.example.com',
      client: MockClient(
        (request) async {
          requests.add(request);
          final dryRun = request.url.queryParameters['dryRun'] == 'true';
          return http.Response(
            jsonEncode(dryRun ? preview : report),
            statusCode,
            headers: {'content-type': 'application/json'},
            request: request,
          );
        },
      ),
    );
  }

  Future<void> pumpImportPage(WidgetTester tester, {MockFirebaseAuth? firebase}) async {
    // wide enough for the logo stripe under the test environment's fallback
    // font — see a11y.dart
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await harness.pumpHeartApp(
      tester,
      db: db,
      api: api,
      cdn: cdn,
      firebaseAuth:
          firebase ??
          MockFirebaseAuth(
            mockUser: MockUser(uid: 'u1', email: 'u1@test'),
            signedIn: true,
          ),
      settle: false,
    );
    await tester.pumpTimes();

    await tester.tap(find.byIcon(Icons.settings_rounded));
    await tester.pumpTimes();
    await tester.tap(find.byIcon(Icons.upload_file_rounded));
    await tester.pumpTimes();
  }

  testWidgets('nothing unmatched: the preview flows straight into the commit and the report', (tester) async {
    FileSelectorPlatform.instance = FakePicker(
      XFile.fromData(utf8.encode(_csv), name: 'strong.csv'),
    );
    serveImport(
      preview: {
        'source': 'strong',
        'workoutsFound': 5,
        'workoutsAlreadyImported': 2,
        'setsFound': 41,
        'exercisesMatched': 4,
        'exercisesUnmatched': [],
        'rowsSkipped': 1,
      },
      report: {
        'source': 'strong',
        'workoutsFound': 5,
        'workoutsCreated': 3,
        'workoutsSkipped': 2,
        'setsCreated': 40,
        'exercisesMatched': 4,
        'exercisesCreated': [],
        'rowsSkipped': 1,
      },
    );

    await pumpImportPage(tester);
    await tester.tap(find.text('Choose file'));
    await tester.pumpTimes();

    // two trips: the dry run, then the commit — both carrying the raw CSV,
    // not a JSON-quoted copy of it
    expect(requests, hasLength(2));
    final [preview, commit] = requests;
    expect(preview.method, 'POST');
    expect(preview.url.path, '/v1/workouts/imports');
    expect(preview.url.queryParameters['source'], 'strong');
    expect(preview.url.queryParameters['dryRun'], 'true');
    expect(jsonDecode(preview.body), {'csv': _csv});
    expect(commit.url.queryParameters, isNot(contains('dryRun')));
    expect(jsonDecode(commit.body), {'csv': _csv});

    // no consent step — there was nothing to decide
    expect(find.text('New exercises found'), findsNothing);

    // the report, in words
    expect(find.text('Imported!'), findsOneWidget);
    expect(find.text('3 workouts imported'), findsOneWidget);
    expect(find.text('40 sets in all'), findsOneWidget);
    expect(find.text('2 workouts were already here — skipped'), findsOneWidget);
    expect(find.text("1 row couldn't be read"), findsOneWidget);
    expect(find.text('New custom exercises'), findsNothing);
  });

  testWidgets('a finished import sends the backfill back for what it brought', (tester) async {
    FileSelectorPlatform.instance = FakePicker(
      XFile.fromData(utf8.encode(_csv), name: 'strong.csv'),
    );
    serveImport(
      preview: {
        'source': 'strong',
        'workoutsFound': 21,
        'workoutsAlreadyImported': 0,
        'setsFound': 760,
        'exercisesMatched': 252,
        'exercisesUnmatched': [],
        'rowsSkipped': 0,
      },
      report: {
        'source': 'strong',
        'workoutsFound': 21,
        'workoutsCreated': 21,
        'workoutsSkipped': 0,
        'setsCreated': 760,
        'exercisesMatched': 252,
        'exercisesCreated': [],
        'rowsSkipped': 0,
      },
    );
    // a device that had been marked whole — which a brand new account is, the
    // moment it signs in, seconds before an import fills it
    when(db.isHistoryBackfilled(any)).thenAnswer((_) async => true);

    await pumpImportPage(tester);
    await tester.tap(find.text('Choose file'));
    await tester.pumpTimes();

    expect(find.text('21 workouts imported'), findsOneWidget);
    // without this the mark stands, the backfill never runs, and the newest
    // page is all of a 21-workout import that ever reaches the device (#113)
    verify(db.clearHistoryBackfilled(any)).called(1);
  });

  testWidgets('unmatched exercises are each their own checkbox; unchecked ones stay behind', (tester) async {
    FileSelectorPlatform.instance = FakePicker(
      XFile.fromData(utf8.encode(_csv), name: 'strong.csv'),
    );
    serveImport(
      preview: {
        'source': 'strong',
        'workoutsFound': 5,
        'workoutsAlreadyImported': 2,
        'setsFound': 43,
        'exercisesMatched': 4,
        'exercisesUnmatched': [
          {'name': 'Zercher Squat', 'sets': 12},
          {'name': 'Building Climbing', 'sets': 3},
        ],
        'rowsSkipped': 0,
      },
      report: {
        'source': 'strong',
        'workoutsFound': 5,
        'workoutsCreated': 3,
        'workoutsSkipped': 2,
        'setsCreated': 40,
        'setsSkipped': 3,
        'exercisesMatched': 4,
        'exercisesCreated': ['Zercher Squat'],
        'exercisesSkipped': ['Building Climbing'],
        'rowsSkipped': 0,
      },
    );

    await pumpImportPage(tester);
    await tester.tap(find.text('Choose file'));
    await tester.pumpTimes();

    // the consent step: nothing written yet, the stock side of the story told,
    // each unmatched name its own decision with the cost of declining spelled
    // out — and no second file until this one is settled
    expect(requests, hasLength(1));
    expect(find.text('Ready to import'), findsOneWidget);
    // 2 of the 5 were imported before — the headline counts only the new,
    // never the whole file over again
    expect(find.text('3 workouts are new'), findsOneWidget);
    expect(find.text('4 exercises already match the library'), findsOneWidget);
    expect(find.text('2 workouts are already here — they will be skipped'), findsOneWidget);
    expect(find.text('New exercises found'), findsOneWidget);
    expect(find.text('Zercher Squat'), findsOneWidget);
    expect(find.text('Building Climbing'), findsOneWidget);
    expect(find.text('12 sets'), findsOneWidget);
    expect(find.text('3 sets'), findsOneWidget);
    expect(find.text('Choose file'), findsNothing);

    // decline one, commit the rest
    await tester.tap(find.text('Building Climbing'));
    await tester.pump();
    await tester.tap(find.text('Import'));
    await tester.pumpTimes();

    // the commit carries the allowlist in the JSON envelope
    final commit = requests.last;
    expect(commit.headers['content-type'], startsWith('application/json'));
    expect(
      jsonDecode(commit.body),
      {
        'csv': _csv,
        'createCustom': ['Zercher Squat'],
      },
    );

    // the report counts what declining cost
    expect(find.text('Imported!'), findsOneWidget);
    expect(find.text('3 sets stayed behind with the exercises you declined'), findsOneWidget);
    expect(find.text('•  Zercher Squat'), findsOneWidget);
  });

  testWidgets('deselect all clears the list; select all takes everything back', (tester) async {
    FileSelectorPlatform.instance = FakePicker(
      XFile.fromData(utf8.encode(_csv), name: 'strong.csv'),
    );
    serveImport(
      preview: {
        'source': 'strong',
        'workoutsFound': 5,
        'workoutsAlreadyImported': 0,
        'setsFound': 43,
        'exercisesMatched': 4,
        'exercisesUnmatched': [
          {'name': 'Zercher Squat', 'sets': 12},
          {'name': 'Building Climbing', 'sets': 3},
        ],
        'rowsSkipped': 0,
      },
      report: {'source': 'strong'},
    );

    await pumpImportPage(tester);
    await tester.tap(find.text('Choose file'));
    await tester.pumpTimes();

    // everything starts approved, so the toggle offers the clean slate
    expect(find.text('Deselect all'), findsOneWidget);
    await tester.tap(find.text('Deselect all'));
    await tester.pump();
    expect(find.text('Select all'), findsOneWidget);

    // committing the clean slate is decline-all: an empty allowlist, sent as-is
    await tester.tap(find.text('Import'));
    await tester.pumpTimes();
    expect(jsonDecode(requests.last.body), containsPair('createCustom', isEmpty));
  });

  testWidgets('a full re-upload says nothing is new, not that everything is coming over', (tester) async {
    FileSelectorPlatform.instance = FakePicker(
      XFile.fromData(utf8.encode(_csv), name: 'strong.csv'),
    );
    serveImport(
      preview: {
        'source': 'strong',
        'workoutsFound': 537,
        'workoutsAlreadyImported': 537,
        'setsFound': 10467,
        'exercisesMatched': 61,
        'exercisesUnmatched': [
          {'name': 'Zercher Squat', 'sets': 12},
        ],
        'rowsSkipped': 0,
      },
    );

    await pumpImportPage(tester);
    await tester.tap(find.text('Choose file'));
    await tester.pumpTimes();

    expect(find.text('Nothing new — all 537 workouts in this file are already here'), findsOneWidget);
    // the one line says it all; neither half of the contradiction renders
    expect(find.textContaining('ready to come over'), findsNothing);
    expect(find.textContaining('they will be skipped'), findsNothing);
  });

  testWidgets('cancelling the consent step walks away without writing anything', (tester) async {
    FileSelectorPlatform.instance = FakePicker(
      XFile.fromData(utf8.encode(_csv), name: 'strong.csv'),
    );
    serveImport(
      preview: {
        'source': 'strong',
        'workoutsFound': 5,
        'workoutsAlreadyImported': 0,
        'setsFound': 43,
        'exercisesMatched': 4,
        'exercisesUnmatched': [
          {'name': 'Zercher Squat', 'sets': 12},
        ],
        'rowsSkipped': 0,
      },
    );

    await pumpImportPage(tester);
    await tester.tap(find.text('Choose file'));
    await tester.pumpTimes();
    expect(find.text('Ready to import'), findsOneWidget);

    await tester.tap(find.text('Cancel'));
    await tester.pumpTimes();

    // the dry run stays the only trip; the page is back where it started
    expect(requests, hasLength(1));
    expect(find.text('Ready to import'), findsNothing);
    expect(find.text('Imported!'), findsNothing);
    expect(find.text('Choose file'), findsOneWidget);
  });

  testWidgets('a rejected file gets the friendly headline with the reason as detail', (tester) async {
    FileSelectorPlatform.instance = FakePicker(
      XFile.fromData(utf8.encode('not,a,strong,export'), name: 'random.csv'),
    );
    serveImport(statusCode: 400, preview: {'code': 'bad_request', 'reason': 'missing "Workout Name" column'});

    await pumpImportPage(tester);
    await tester.tap(find.text('Choose file'));
    await tester.pumpTimes();

    expect(requests, hasLength(1));
    expect(find.text("That file didn't work"), findsOneWidget);
    expect(find.text('missing "Workout Name" column'), findsOneWidget);
    expect(find.text('Imported!'), findsNothing);
  });

  testWidgets('backing out of the picker is a non-event', (tester) async {
    FileSelectorPlatform.instance = FakePicker(null);
    serveImport();

    await pumpImportPage(tester);
    await tester.tap(find.text('Choose file'));
    await tester.pumpTimes();

    expect(requests, isEmpty);
    expect(find.text('Imported!'), findsNothing);
    expect(find.text("That file didn't work"), findsNothing);
    expect(find.text('Choose file'), findsOneWidget);
  });

  group('a Hevy export (#324)', () {
    const hevy =
        'title,start_time,end_time,description,exercise_title,superset_id,exercise_notes,'
        'set_index,set_type,weight_kg,reps,distance_km,duration_seconds,rpe\n'
        '"Push","1 Jan 2027, 09:00","1 Jan 2027, 10:00","","Bench Press (Barbell)",,"",0,"normal",60,8,,,';

    testWidgets('goes up as source=hevy, with no unit question and no unit', (tester) async {
      FileSelectorPlatform.instance = FakePicker(
        XFile.fromData(utf8.encode(hevy), name: 'workout_data.csv'),
      );
      serveImport(
        preview: {'source': 'hevy', 'workoutsFound': 1, 'setsFound': 1, 'exercisesUnmatched': []},
        report: {'source': 'hevy', 'workoutsFound': 1, 'workoutsCreated': 1, 'setsCreated': 1},
      );

      await pumpImportPage(tester);
      expect(find.text('Weights in your export'), findsOneWidget);
      await tester.tap(find.text('Hevy'));
      await tester.pumpTimes();

      // the file names its own units; the question has no Hevy form
      expect(find.text('Weights in your export'), findsNothing);
      expect(find.textContaining('Lifted with Hevy before?'), findsOneWidget);

      await tester.tap(find.text('Choose file'));
      await tester.pumpTimes();

      expect(requests, hasLength(2));
      for (final request in requests) {
        expect(request.url.queryParameters['source'], 'hevy');
        expect(request.url.queryParameters, isNot(contains('unit')));
        expect(jsonDecode(request.body), {'csv': hevy});
      }
      expect(find.text('1 workout imported'), findsOneWidget);
    });

    testWidgets('a rejected Hevy file points back at Hevy, not Strong', (tester) async {
      FileSelectorPlatform.instance = FakePicker(
        XFile.fromData(utf8.encode(_csv), name: 'strong.csv'),
      );
      serveImport(
        statusCode: 400,
        preview: {'code': 'bad_request', 'reason': 'not a readable Hevy export: missing "title"'},
      );

      await pumpImportPage(tester);
      await tester.tap(find.text('Hevy'));
      await tester.pumpTimes();
      await tester.tap(find.text('Choose file'));
      await tester.pumpTimes();

      expect(find.text("That file didn't work"), findsOneWidget);
      expect(find.textContaining('as a Hevy export'), findsOneWidget);
    });

    testWidgets('a parked file says it was kept, and nothing is committed', (tester) async {
      FileSelectorPlatform.instance = FakePicker(
        XFile.fromData(utf8.encode(hevy), name: 'workouts.csv'),
      );
      serveImport(
        statusCode: 202,
        preview: {
          'source': 'hevy',
          'status': 'parked',
          'message': "We couldn't read this Hevy export automatically.",
          'reason': 'unreadable date "22.09.2026, 17:00"',
        },
      );

      await pumpImportPage(tester);
      await tester.tap(find.text('Hevy'));
      await tester.pumpTimes();
      await tester.tap(find.text('Choose file'));
      await tester.pumpTimes();

      // the dry run parked it — no commit follows, no empty preview renders
      expect(requests, hasLength(1));
      expect(find.text('We kept your file'), findsOneWidget);
      expect(find.text('unreadable date "22.09.2026, 17:00"'), findsOneWidget);
      expect(find.text('Ready to import'), findsNothing);
      expect(find.text('Imported!'), findsNothing);
      expect(find.text("That file didn't work"), findsNothing);
    });
  });

  group("Heart's own CSV export (#357)", () {
    const heart =
        'workout_id,start,end,exercise_id,exercise_name,set_index,weight,unit,reps,duration,distance,notes\n'
        '019a,2027-01-01T07:00:00.000Z,2027-01-01T08:00:00.000Z,019b,Bench Press,1,60,kg,8,,,\n';

    testWidgets('goes up as source=heart, with no unit question, no unit and no offset', (tester) async {
      FileSelectorPlatform.instance = FakePicker(
        XFile.fromData(utf8.encode(heart), name: 'heart.csv'),
      );
      serveImport(
        preview: {'source': 'heart', 'workoutsFound': 1, 'setsFound': 1, 'exercisesUnmatched': []},
        report: {'source': 'heart', 'workoutsFound': 1, 'workoutsCreated': 1, 'setsCreated': 1},
      );

      await pumpImportPage(tester);
      await tester.tap(find.text('Heart'));
      await tester.pumpTimes();

      // the file names its own units and offsets; nothing to ask
      expect(find.text('Weights in your export'), findsNothing);
      expect(find.textContaining('Bring your Heart history along'), findsOneWidget);

      await tester.tap(find.text('Choose file'));
      await tester.pumpTimes();

      expect(requests, hasLength(2));
      for (final request in requests) {
        expect(request.url.queryParameters['source'], 'heart');
        expect(request.url.queryParameters, isNot(contains('unit')));
        expect(request.url.queryParameters, isNot(contains('tzOffset')));
        expect(jsonDecode(request.body), {'csv': heart});
      }
      expect(find.text('1 workout imported'), findsOneWidget);
    });

    testWidgets('a rejected file points back at Export my data', (tester) async {
      FileSelectorPlatform.instance = FakePicker(
        XFile.fromData(utf8.encode(_csv), name: 'strong.csv'),
      );
      serveImport(statusCode: 400, preview: {'code': 'bad_request', 'reason': 'not a Heart CSV export'});

      await pumpImportPage(tester);
      await tester.tap(find.text('Heart'));
      await tester.pumpTimes();
      await tester.tap(find.text('Choose file'));
      await tester.pumpTimes();

      expect(find.text("That file didn't work"), findsOneWidget);
      expect(find.textContaining('as a Heart export'), findsOneWidget);
    });
  });

  group("Heart's own JSON export (#329)", () {
    final bench = Exercise.fromJson({
      'id': 'ex-bench',
      'name': 'Bench Press (Barbell)',
      'category': 'Barbell',
      'target': 'Chest',
    });

    /// What "Export my data" writes for one workout and one template.
    String export() {
      Map<String, dynamic> entry(String id) {
        return {
          'id': id,
          'order': 0,
          'exercise': bench.toMap(),
          'sets': [
            {'id': '$id-s', 'weight': 60, 'reps': 8, 'completed': 1},
          ],
        };
      }

      return ExportSnapshot(
        workouts: [
          Workout.fromJson({
            'id': 'w1',
            'start': '2027-01-01T09:00:00.000Z',
            'end': '2027-01-01T10:00:00.000Z',
            'exercises': [entry('w1-0')],
          }),
        ],
        templates: [
          Template.fromJson({
            'id': 't1',
            'name': 'Push day',
            'order': 0,
            'exercises': [entry('t1-0')],
          }),
        ],
        folders: const [],
        exercises: const [],
        weightUnit: .metric,
        distanceUnit: .metric,
        exerciseUnits: const {},
        goals: const [],
      ).toJson(exportedAt: DateTime.utc(2027, 1, 2));
    }

    setUp(() {
      when(db.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, [bench]));
      when(db.getTemplates(any)).thenAnswer((_) async => <Template>[]);
      when(db.getTemplateFolders(any)).thenAnswer((_) async => <TemplateFolder>[]);
      when(db.getExerciseUnits(any)).thenAnswer((_) async => <String, MeasurementUnit>{});
      when(
        db.getTargetUserGoals(
          requesterId: anyNamed('requesterId'),
          targetUserId: anyNamed('targetUserId'),
          archived: anyNamed('archived'),
        ),
      ).thenAnswer((_) async => <Goal>[]);
    });

    testWidgets('is read by the app, not sent, and the account is owed the replay', (tester) async {
      FileSelectorPlatform.instance = FakePicker(
        XFile.fromData(utf8.encode(export()), name: 'heart-export.json'),
      );
      serveImport();

      await pumpImportPage(tester);
      await tester.tap(find.text('Heart'));
      await tester.pumpTimes();
      expect(find.textContaining('The JSON brings everything back'), findsOneWidget);

      await tester.tap(find.text('Choose file'));
      await tester.pumpTimes();

      expect(requests, isEmpty, reason: 'nothing went to the import endpoint');
      verify(db.finishWorkout(argThat(isA<Workout>().having((w) => w.id, 'id', 'w1')), 'u1')).called(1);
      verify(db.storeTemplates(any, userId: 'u1')).called(1);
      verify(db.oweUpsync('u1')).called(1);
      expect(find.text('Imported!'), findsOneWidget);
      expect(find.text('1 workout imported'), findsOneWidget);
      expect(find.text('1 template imported'), findsOneWidget);
    });

    testWidgets('one that brought ratings offers RPE under its report (#244)', (tester) async {
      FileSelectorPlatform.instance = FakePicker(
        XFile.fromData(utf8.encode(export()), name: 'heart-export.json'),
      );
      serveImport();
      var reads = 0;
      when(db.getRatedSetCount(any)).thenAnswer((_) async => reads++ == 0 ? 0 : 1);

      await pumpImportPage(tester);
      await tester.tap(find.text('Heart'));
      await tester.pumpTimes();
      await tester.tap(find.text('Choose file'));
      await tester.pumpTimes();

      expect(find.text('1 workout imported'), findsOneWidget);
      expect(find.byKey(AppKeys.rpeImportOffer), findsOneWidget);
    });

    testWidgets('a newer layout is refused with a reason the user can act on', (tester) async {
      final newer = {...jsonDecode(export()) as Map, 'schemaVersion': exportSchemaVersion + 1};
      FileSelectorPlatform.instance = FakePicker(
        XFile.fromData(utf8.encode(jsonEncode(newer)), name: 'heart-export.json'),
      );
      serveImport();

      await pumpImportPage(tester);
      await tester.tap(find.text('Heart'));
      await tester.pumpTimes();
      await tester.tap(find.text('Choose file'));
      await tester.pumpTimes();

      expect(find.text("That file didn't work"), findsOneWidget);
      expect(find.textContaining('a newer version of Heart'), findsOneWidget);
      verifyNever(db.finishWorkout(any, any));
    });

    testWidgets('without an account it is the only import, and nothing asks where the file came from', (
      tester,
    ) async {
      FileSelectorPlatform.instance = FakePicker(
        XFile.fromData(utf8.encode(export()), name: 'heart-export.json'),
      );
      serveImport();
      // an anonymous session past onboarding opens on the profile
      SharedPreferences.setMockInitialValues(pastOnboarding());

      await pumpImportPage(tester, firebase: MockFirebaseAuth(signedIn: false));

      expect(find.text('Exported from'), findsNothing);
      expect(find.text('Strong'), findsNothing);
      expect(find.text('Weights in your export'), findsNothing);
      expect(find.textContaining('Export as JSON'), findsOneWidget);

      await tester.tap(find.text('Choose file'));
      await tester.pumpTimes();

      expect(requests, isEmpty);
      verify(db.finishWorkout(any, any)).called(1);
      verifyNever(db.oweUpsync(any));
      expect(find.text('1 workout imported'), findsOneWidget);
    });
  });

  group('RPE after an import that carries ratings (#244)', () {
    /// Muffin's Strong export: one set rated.
    const rated =
        'Date,Workout Name,Exercise Name,Set Order,Weight,Reps,RPE\n'
        '2024-01-01 10:00:00,Push Day,Bench Press (Barbell),1,60,8,8.5';

    setUp(() {
      FileSelectorPlatform.instance = FakePicker(
        XFile.fromData(utf8.encode(rated), name: 'strong.csv'),
      );
      serveImport(
        preview: {'source': 'strong', 'workoutsFound': 1, 'setsFound': 1, 'exercisesUnmatched': []},
        report: {'source': 'strong', 'workoutsFound': 1, 'workoutsCreated': 1, 'setsCreated': 1},
      );
    });

    /// The store's rated sets: [before] until the import's workouts come
    /// down, [after] from then on.
    void storeRates({required int before, required int after}) {
      var reads = 0;
      when(db.getRatedSetCount(any)).thenAnswer((_) async => reads++ == 0 ? before : after);
    }

    FeatureAnswer answerOnPage(WidgetTester tester) {
      return Preferences.of(tester.element(find.byType(ImportDataPage))).featureAnswer(.rpe);
    }

    Future<void> importFile(WidgetTester tester) async {
      await pumpImportPage(tester);
      await tester.tap(find.text('Choose file'));
      await tester.pumpTimes();
    }

    testWidgets('unanswered, the report offers it once, and yes turns it on', (tester) async {
      storeRates(before: 0, after: 1);
      await importFile(tester);

      expect(find.text('1 workout imported'), findsOneWidget);
      expect(find.byKey(AppKeys.rpeImportOffer), findsOneWidget);
      expect(find.text('Your workouts include RPE'), findsOneWidget);

      await tester.tap(find.byKey(AppKeys.rpeImportAccept));
      await tester.pumpTimes();

      expect(find.byKey(AppKeys.rpeImportOffer), findsNothing);
      expect(find.byKey(AppKeys.featureDeclinedNotice), findsNothing);
      expect(answerOnPage(tester), FeatureAnswer.on);
    });

    testWidgets('no gets the one notice, and the answer sticks', (tester) async {
      storeRates(before: 0, after: 1);
      await importFile(tester);

      await tester.tap(find.byKey(AppKeys.rpeImportDecline));
      await tester.pumpTimes();

      expect(find.byKey(AppKeys.rpeImportOffer), findsNothing);
      expect(find.text('You can always turn this on in Settings › Features.'), findsOneWidget);
      expect(answerOnPage(tester), FeatureAnswer.off);
    });

    testWidgets('an import that brought no ratings offers nothing', (tester) async {
      // ratings already in the store from an earlier import, none new
      storeRates(before: 4, after: 4);
      await importFile(tester);

      expect(find.text('1 workout imported'), findsOneWidget);
      expect(find.byKey(AppKeys.rpeImportOffer), findsNothing);
    });

    for (final answer in [FeatureAnswer.on, FeatureAnswer.off, FeatureAnswer.pending]) {
      testWidgets('already ${answer.name}, nothing', (tester) async {
        SharedPreferences.setMockInitialValues({'feature-rpe': answer.name});
        storeRates(before: 0, after: 1);
        await importFile(tester);

        expect(find.text('1 workout imported'), findsOneWidget);
        expect(find.byKey(AppKeys.rpeImportOffer), findsNothing);
        expect(find.byKey(AppKeys.featureDeclinedNotice), findsNothing);
      });
    }
  });

  group('the unit the export was made in (#307)', () {
    testWidgets('starts on the account\'s unit and sends what the user picks, to both halves', (tester) async {
      await Preferences().let((p) async {
        await p.init();
        await p.setWeightUnit(MeasurementUnit.metric);
      });
      FileSelectorPlatform.instance = FakePicker(
        XFile.fromData(utf8.encode(_csv), name: 'strong.csv'),
      );
      serveImport();
      await pumpImportPage(tester);

      // the question is on the page, with the account's unit selected
      expect(find.text('Weights in your export'), findsOneWidget);
      await tester.tap(find.text('lbs'));
      await tester.pumpTimes();

      await tester.tap(find.text('Choose file'));
      await tester.pumpTimes();

      expect(requests, hasLength(2));
      final [preview, commit] = requests;
      expect(preview.url.queryParameters['unit'], 'imperial');
      expect(commit.url.queryParameters['unit'], 'imperial');
    });

    testWidgets('left alone, the account\'s unit is what goes', (tester) async {
      await Preferences().let((p) async {
        await p.init();
        await p.setWeightUnit(MeasurementUnit.metric);
      });
      FileSelectorPlatform.instance = FakePicker(
        XFile.fromData(utf8.encode(_csv), name: 'strong.csv'),
      );
      serveImport();
      await pumpImportPage(tester);
      await tester.tap(find.text('Choose file'));
      await tester.pumpTimes();

      expect(requests, hasLength(2));
      expect(requests.first.url.queryParameters['unit'], 'metric');
    });
  });
}

extension<T> on T {
  R let<R>(R Function(T it) block) => block(this);
}
