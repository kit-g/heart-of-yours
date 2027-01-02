import 'package:heart_db/heart_db.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Every migration statement in order, mirroring the library-private
/// `_migrations` map in `lib/src/migrations/index.dart`. Keep in sync when a
/// schema version is added.
const _schema = [
  // v1
  exercises,
  syncs,
  workouts,
  workoutExercises,
  sets,
  templates,
  templatesExercises,
  exerciseDetails,
  workoutExerciseIndex1,
  workoutExerciseIndex2,
  setsIndex,
  detailsIndex,
  templatesExercisesIndex1,
  templatesExercisesIndex2,
  charts,
  chartsIndex1,
  // v2
  addExerciseUnitSystem,
  addExerciseId,
  // v3
  rebuildTemplateExercisesCreate,
  rebuildTemplateExercisesCopy,
  rebuildTemplateExercisesDrop,
  rebuildTemplateExercisesRename,
  rebuildTemplateExercisesIndex,
  addWorkoutSynced,
  backfillWorkoutSynced,
  // v4
  dedupeChartPreferences,
  chartsUniqueIndex,
  addChartsSortOrder,
  backfillChartsSortOrder,
  // v5
  addExerciseMovement,
  // v6
  addSetsExerciseIndex,
  dropChartsUniqueIndex,
  dedupeNullDataChartPreferences,
  chartsUniqueIndexNullSafe,
  // v7
  goals,
  goalsIndex,
  // v8
  templateFolders,
  templateFoldersIndex,
  addTemplateFolderId,
  // v9
  healthSamples,
  healthSamplesIndex,
  // v10
  addExerciseHealth,
  // v11
  rekeyExercisesCreate,
  rekeyExercisesCopy,
  rekeyWorkoutExercisesCreate,
  rekeyWorkoutExercisesCopy,
  rekeySetsCreate,
  rekeySetsCopy,
  rekeyTemplateExercisesCreate,
  rekeyTemplateExercisesCopy,
  rekeyExerciseDetailsCreate,
  rekeyExerciseDetailsCopy,
  rekeyExerciseCharts,
  rekeyDropSets,
  rekeyDropWorkoutExercises,
  rekeyDropTemplateExercises,
  rekeyDropExerciseDetails,
  rekeyDropExercises,
  rekeyExercisesRename,
  rekeyWorkoutExercisesRename,
  rekeySetsRename,
  rekeyTemplateExercisesRename,
  rekeyExerciseDetailsRename,
  rekeyWorkoutExercisesIndex1,
  rekeyWorkoutExercisesIndex2,
  rekeySetsIndex,
  rekeyTemplateExercisesIndex,
  rekeyExerciseDetailsIndex,
  addSyncsLocale,
  // v12
  addSyncsVersion,
  addSyncsEtag,
  // v13
  upsync,
  // v14
  addWorkoutExerciseNote,
  addPinnedExerciseNote,
  // v15
  addSetType,
  addSetRpe,
  addWorkoutNote,
  // v16
  clearNormalSetType,
  // v17
  addWorkoutPauses,
  addWorkoutPausedAt,
  addSetCompletedAt,
  // v18
  addExerciseAliases,
  addCatalogGlossary,
  invalidateCatalogStamp,
  // v19 (#277)
  addWorkoutUnread,
  addWorkoutExerciseUnread,
  addTemplateUnread,
  // v20 (#173)
  addSetTarget,
  // v21 (#346)
  createPrograms,
  programsUserIndex,
  createProgramActions,
  programActionsIndex,
  createProgramBases,
  programBasesIndex,
  addTemplateProgramId,
  addTemplateNote,
  templatesProgramIndex,
  addWorkoutTemplateId,
  addWorkoutProgramId,
  workoutsProgramIndex,
  createProgramsOwed,
  // v22 (#346, second round)
  addProgramDeload,
  addProgramPhases,
  addProgramTests,
  addTemplateJoined,
  addProgramActionFrom,
  addProgramActionTo,
  addProgramActionWorkout,
  addProgramBaseSlot,
  addTemplateExercisePlan,
  addWorkoutExercisePlan,
  // v23 (#312)
  createSkips,
  skipsProgramIndex,
  // v24 (#352)
  createContent,
  // v25 (#396)
  createGoEasy,
  // v26 (#344)
  addGoalPattern,
  addGoalMuscle,
  // v27 (#350)
  addProgramActionExercise,
  addProgramActionSlot,
  addProgramActionStage,
  // v28 (#428)
  createAnomalies,
  anomaliesSetIndex,
  anomaliesWorkoutIndex,
  // v29
  createWorkoutPlans,
  // v30 (#557)
  addProgramCoachId,
  addProgramCoachName,
  addProgramWaitingSince,
  // v31 (#558)
  addProgramRevision,
  addProgramSessionRevisions,
  // v32 (#556)
  createThreads,
  createThreadItems,
  threadItemsIndex,
  // v33 (#556)
  createCoachNotes,
  // v34 (#560)
  addWorkoutLoggedBy,
  addWorkoutLoggedByName,
  // v35 (#616)
  addExerciseEditPending,
  // v36 (#776)
  addExerciseLearned,
  // v37 (#445)
  createSkipSnapshots,
  // v38 (#448)
  addTemplatePendingBase,
  addTemplateAssignedBy,
  addTemplateSource,
  addTemplateSyncEnabled,
  // v39
  addExerciseImplements,
  addExerciseOneSided,
  addSetSides,
  // v40 (#871)
  createDayPlans,
  indexDayPlans,
  // v42 (#917)
  addExerciseNoteOwed,
  addExerciseUnitOwed,
  addExerciseNumberedFrom,
  createOwedTries,
  // v43 (#910)
  createSealedEntries,
  // v44 (#910)
  createCheckInSchedules,
  createCheckIns,
  // v45 (#948)
  addExerciseLanded,
];

/// Opens a throwaway in-memory sqlite database carrying the full production
/// schema, isolated per test.
Future<Database> openTestDatabase() {
  sqfliteFfiInit();
  return databaseFactoryFfi.openDatabase(
    inMemoryDatabasePath,
    options: OpenDatabaseOptions(
      version: 28,
      onCreate: (db, _) async {
        for (final statement in _schema) {
          await db.execute(statement);
        }
      },
    ),
  );
}
