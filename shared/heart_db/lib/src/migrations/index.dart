part of '../../heart_db.dart';

const _migrations = <int, List<String>>{
  1: [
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
  ],
  2: [
    addExerciseUnitSystem,
    addExerciseId,
  ],
  3: [
    rebuildTemplateExercisesCreate,
    rebuildTemplateExercisesCopy,
    rebuildTemplateExercisesDrop,
    rebuildTemplateExercisesRename,
    rebuildTemplateExercisesIndex,
    addWorkoutSynced,
    backfillWorkoutSynced,
  ],
  4: [
    dedupeChartPreferences,
    chartsUniqueIndex,
    addChartsSortOrder,
    backfillChartsSortOrder,
  ],
  5: [
    addExerciseMovement,
  ],
  6: [
    addSetsExerciseIndex,
    dropChartsUniqueIndex,
    dedupeNullDataChartPreferences,
    chartsUniqueIndexNullSafe,
  ],
  7: [
    goals,
    goalsIndex,
  ],
  8: [
    templateFolders,
    templateFoldersIndex,
    addTemplateFolderId,
  ],
  9: [
    healthSamples,
    healthSamplesIndex,
  ],
  10: [
    addExerciseHealth,
  ],
  11: [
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
  ],
  12: [
    addSyncsVersion,
    addSyncsEtag,
  ],
  13: [
    upsync,
  ],
  14: [
    addWorkoutExerciseNote,
    addPinnedExerciseNote,
  ],
  15: [
    addSetType,
    addSetRpe,
    addWorkoutNote,
  ],
  16: [
    clearNormalSetType,
  ],
  17: [
    addWorkoutPauses,
    addWorkoutPausedAt,
    addSetCompletedAt,
  ],
  18: [
    addExerciseAliases,
    addCatalogGlossary,
    invalidateCatalogStamp,
  ],
  19: [
    addWorkoutUnread,
    addWorkoutExerciseUnread,
    addTemplateUnread,
  ],
  20: [
    addSetTarget,
  ],
  21: [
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
  ],
  22: [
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
  ],
  23: [
    createSkips,
    skipsProgramIndex,
  ],
  24: [
    createContent,
  ],
  25: [
    createGoEasy,
  ],
  26: [
    addGoalPattern,
    addGoalMuscle,
  ],
  27: [
    addProgramActionExercise,
    addProgramActionSlot,
    addProgramActionStage,
  ],
  28: [
    createAnomalies,
    anomaliesSetIndex,
    anomaliesWorkoutIndex,
  ],
  29: [
    createWorkoutPlans,
  ],
  30: [
    addProgramCoachId,
    addProgramCoachName,
    addProgramWaitingSince,
  ],
  31: [
    addProgramRevision,
    addProgramSessionRevisions,
  ],
  32: [
    createThreads,
    createThreadItems,
    threadItemsIndex,
  ],
  33: [
    createCoachNotes,
  ],
  34: [
    addWorkoutLoggedBy,
    addWorkoutLoggedByName,
  ],
  35: [
    addExerciseEditPending,
  ],
  36: [
    addExerciseLearned,
  ],
  37: [
    createSkipSnapshots,
  ],
  38: [
    addTemplatePendingBase,
    addTemplateAssignedBy,
    addTemplateSource,
    addTemplateSyncEnabled,
  ],
  39: [
    addExerciseImplements,
    addExerciseOneSided,
    addSetSides,
    // the library was read into rows with no place for the two exercise
    // columns, and its stamp says the file has not changed since: without
    // this the library's own marks would wait for its next edit to arrive
    invalidateCatalogStamp,
  ],
  40: [
    createDayPlans,
    indexDayPlans,
  ],
  41: [
    forgetPlacedThreadItems,
  ],
  42: [
    addExerciseNoteOwed,
    addExerciseUnitOwed,
    addExerciseNumberedFrom,
    createOwedTries,
  ],
  43: [
    createSealedEntries,
  ],
  44: [
    createCheckInSchedules,
    createCheckIns,
  ],
  45: [
    addExerciseLanded,
  ],
};
