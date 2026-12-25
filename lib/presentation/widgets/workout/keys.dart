part of 'workout_detail.dart';

class WorkoutDetailKeys {
  new _();

  static const cancelWorkout = Key('WorkoutDetail.cancelWorkout');

  /// The set stopwatch's two steps: ten seconds off, ten on (#837).
  static const stopwatchBack = Key('WorkoutDetail.stopwatchBack');
  static const stopwatchForward = Key('WorkoutDetail.stopwatchForward');
  static const options = Key('WorkoutDetail.options');
  static const sessionNote = Key('WorkoutDetail.sessionNote');
  static const supplementalExplained = Key('WorkoutDetail.supplementalExplained');
  static const programBaseEditor = Key('WorkoutDetail.programBase');
  static Key recordPill(String kind) => Key('WorkoutDetail.recordPill.$kind');
  static const recordCount = Key('WorkoutDetail.recordCount');
  static const liveRecordNote = Key('WorkoutDetail.liveRecordNote');
  static const liveGoalBurst = Key('WorkoutDetail.liveGoalBurst');
  static const liveRecordsOffer = Key('WorkoutDetail.liveRecordsOffer');
  static const liveRecordsAccept = Key('WorkoutDetail.liveRecordsAccept');
  static const liveRecordsDecline = Key('WorkoutDetail.liveRecordsDecline');
  static Key openSlotFor(String exerciseId) => Key('WorkoutDetail.openSlot.$exerciseId');
  static const programBaseField = Key('WorkoutDetail.programBase.field');
  static const programBaseSave = Key('WorkoutDetail.programBase.save');
  static Key programBaseEdit(String key) => Key('WorkoutDetail.programBase.edit.$key');
  static const growthPicker = Key('WorkoutDetail.growth');
  static Key growthKind(String kind) => Key('WorkoutDetail.growth.kind.$kind');
  static const growthEverywhere = Key('WorkoutDetail.growth.everywhere');
  static const growthDone = Key('WorkoutDetail.growth.done');
  static const growthStep = Key('WorkoutDetail.growth.step');
  static const growthStepSmaller = Key('WorkoutDetail.growth.step.smaller');
  static const growthStepBigger = Key('WorkoutDetail.growth.step.bigger');
  static const growthByWeek = Key('WorkoutDetail.growth.byWeek');
  static const growthTop = Key('WorkoutDetail.growth.top');
  static const growthTopLower = Key('WorkoutDetail.growth.top.lower');
  static const growthTopHigher = Key('WorkoutDetail.growth.top.higher');
  static Key growthWeek(int week) => Key('WorkoutDetail.growth.week.$week');
  static const growthAddWeek = Key('WorkoutDetail.growth.addWeek');
  static Key growthReserve(int reserve) => Key('WorkoutDetail.growth.reserve.$reserve');
  static const growthRemoveWeek = Key('WorkoutDetail.growth.removeWeek');
  static const targetReserve = Key('WorkoutDetail.target.reserve');
  static Key setReserveMark(String setId) => Key('WorkoutDetail.setReserveMark.$setId');
  static const addExercises = Key('WorkoutDetail.addExercises');

  /// The picker's ⋯ (#827), and New exercise in its menu.
  static const libraryOptions = Key('WorkoutDetail.libraryOptions');
  static const newExercise = Key('WorkoutDetail.newExercise');
  static const platesOffer = Key('WorkoutDetail.platesOffer');
  static const platesAccept = Key('WorkoutDetail.platesAccept');
  static const platesDecline = Key('WorkoutDetail.platesDecline');
  static const platesButton = Key('WorkoutDetail.platesButton');
  static const plateCalculator = Key('WorkoutDetail.plateCalculator');
  static const plateBar = Key('WorkoutDetail.plateBar');
  static const customBarField = Key('WorkoutDetail.customBarField');
  static const customBarSave = Key('WorkoutDetail.customBarSave');
  static Key plateChip(String plate) => Key('WorkoutDetail.plateChip.$plate');
  static Key plateNearest(String total) => Key('WorkoutDetail.plateNearest.$total');
  static Key barOption(String bar) => Key('WorkoutDetail.barOption.$bar');
  static const startNewWorkout = Key('WorkoutDetail.startNewWorkout');

  /// Past workouts (#530): the way in beside an empty workout.
  static const logPastWorkout = Key('WorkoutDetail.logPastWorkout');
  static const finishWorkout = Key('WorkoutDetail.finishWorkout');
  static const saveUnticked = Key('WorkoutDetail.saveUnticked');
  static const discardUnticked = Key('WorkoutDetail.discardUnticked');
  static const timer = Key('WorkoutDetail.timer');
  static const resume = Key('WorkoutDetail.resume');
  static const keepGoing = Key('WorkoutDetail.keepGoing');
  static const finishAtLastSet = Key('WorkoutDetail.finishAtLastSet');
  static const addSet = Key('WorkoutDetail.addSet');
  static const addExerciseButton = Key('WorkoutDetail.addExerciseButton');
  static const discardAndStart = Key('WorkoutDetail.discardAndStart');

  /// The one offer of default rest (#174) and its two answers.
  static const defaultRestOffer = Key('WorkoutDetail.defaultRestOffer');
  static const defaultRestAccept = Key('WorkoutDetail.defaultRestAccept');
  static const defaultRestDecline = Key('WorkoutDetail.defaultRestDecline');

  /// The workout's own note under its title (#235), which opens its editor.
  static const workoutNote = Key('WorkoutDetail.workoutNote');

  /// The per-exercise overflow menu inside a workout.
  ///
  /// Every exercise in a workout renders one, so a finder needs the exercise
  /// too — [exerciseOptionsFor] scopes it by the exercise id: names are
  /// localized display copy and change with the device language, ids don't.
  static Key exerciseOptionsFor(String exerciseId) => Key('WorkoutDetail.exerciseOptions.$exerciseId');

  /// The ⋯ menu's row adding warm-up sets (#158), and the one offer of them.
  static Key addWarmupsFor(String exerciseId) => Key('WorkoutDetail.addWarmups.$exerciseId');
  static const warmupsOffer = Key('WorkoutDetail.warmupsOffer');
  static const warmupsAccept = Key('WorkoutDetail.warmupsAccept');
  static const warmupsDecline = Key('WorkoutDetail.warmupsDecline');

  /// The ⋯ menu's swap for an open slot (#349).
  static Key swapExerciseFor(String exerciseId) => Key('WorkoutDetail.swapExercise.$exerciseId');

  /// The ⋯ menu's replace, with suggestions (#354).
  static Key replaceExerciseFor(String exerciseId) => Key('WorkoutDetail.replaceExercise.$exerciseId');

  /// The answers to whether a replace in a program's workout reaches the
  /// program (#354).
  static const replaceInProgram = Key('WorkoutDetail.replaceInProgram');
  static const replaceJustToday = Key('WorkoutDetail.replaceJustToday');

  /// The ⋯ menu's superset options (#159), by the exercise and its neighbour.
  static Key groupWith(String exerciseId, String neighbourId) =>
      Key('WorkoutDetail.groupWith.$exerciseId.$neighbourId');
  static Key leaveGroup(String exerciseId) => Key('WorkoutDetail.leaveGroup.$exerciseId');

  /// An exercise's ⋯ row that takes it off the sheet.
  static Key removeExerciseFor(String exerciseId) => Key('WorkoutDetail.removeExercise.$exerciseId');

  /// The rail beside a superset's members.
  static Key groupRailFor(String exerciseId) => Key('WorkoutDetail.groupRail.$exerciseId');

  /// Per-set controls, scoped by exercise id and the set's position —
  /// the two coordinates a driver test can know up front.
  static Key doneFor(String exerciseId, int index) => Key('WorkoutDetail.done.$exerciseId.$index');

  /// A value column's header in an exercise's set table (#225); [column] is
  /// `SetColumn.key`.
  static Key fillFor(String exerciseId, String column) => Key('WorkoutDetail.fill.$exerciseId.$column');

  /// The ✓ column's header in an exercise's set table (#225).
  static Key tickAllFor(String exerciseId) => Key('WorkoutDetail.tickAll.$exerciseId');

  /// A set's number, which opens its type menu (#151).
  static Key setTypeFor(String exerciseId, int index) => Key('WorkoutDetail.setType.$exerciseId.$index');

  /// A row of the open set type menu; only one menu is open at a time.
  static Key setTypeOption(SetType type) => Key('WorkoutDetail.setTypeOption.${type.value}');

  /// The button that takes a set's rating away, in its open popup (#234).
  static const clearRpe = Key('WorkoutDetail.clearRpe');

  /// The set-number popup's choice of [sides], on a one-sided exercise (#624).
  static Key setSidesOption(SetSides sides) => Key('WorkoutDetail.setSides.${sides.value}');

  /// The popup's row that stands for one-side sets before the feature is on,
  /// and the offer it opens with its two answers.
  static const setSidesOffer = Key('WorkoutDetail.setSidesOffer');
  static const setSidesAsk = Key('WorkoutDetail.setSidesAsk');
  static const setSidesAccept = Key('WorkoutDetail.setSidesAccept');
  static const setSidesDecline = Key('WorkoutDetail.setSidesDecline');

  /// The small letter by a set's number saying it did one side only.
  static Key setSideMark(String setId) => Key('WorkoutDetail.setSideMark.$setId');

  /// The set-number popup's "Add drop" row (#614).
  static const addDrop = Key('WorkoutDetail.addDrop');

  /// The rail a drop hangs off its set by (#614).
  static Key dropRail(String setId) => Key('WorkoutDetail.dropRail.$setId');

  /// The set-number popup's row that opens the set's target (#173).
  static const setTarget = Key('WorkoutDetail.setTarget');

  /// The target dialog's from and to fields for [column] (#173).
  static Key targetFrom(SetColumn column) => Key('WorkoutDetail.targetFrom.${column.key}');

  static Key targetTo(SetColumn column) => Key('WorkoutDetail.targetTo.${column.key}');

  /// A rating in the open set-number popup (#234).
  static Key rpeValue(double value) => Key('WorkoutDetail.rpeValue.$value');

  static Key weightFor(String exerciseId, int index) => Key('WorkoutDetail.weight.$exerciseId.$index');

  static Key repsFor(String exerciseId, int index) => Key('WorkoutDetail.reps.$exerciseId.$index');

  static Key distanceFor(String exerciseId, int index) => Key('WorkoutDetail.distance.$exerciseId.$index');

  static Key durationFor(String exerciseId, int index) => Key('WorkoutDetail.duration.$exerciseId.$index');
}
