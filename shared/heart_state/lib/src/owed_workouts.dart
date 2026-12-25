import 'package:heart_models/heart_models.dart';

/// What this device still owes the server about its finished workouts, as the
/// store knows it: an edit that could not be sent leaves its row unsynced, and
/// a delete that could not be sent leaves a note where the row was.
///
/// Both are local truths a server copy must not be written over. A page of
/// history lists the workout as the server still has it: stored, it would
/// undo the edit and mark it sent, or bring the deleted workout back (#801).
abstract interface class LocalOwedWorkoutService {
  /// Ids of [userId]'s finished workouts the server has not confirmed.
  Future<Set<String>> unsentWorkouts(String userId);

  /// [workout], edited here, is the device's truth until the server has it:
  /// its row written unsynced, every set kept as it stands, unticked ones
  /// too (#916).
  Future<void> oweWorkoutEdit(Workout workout, String userId);

  /// [workoutId] is gone here and the server could not be told.
  Future<void> oweWorkoutDelete(String workoutId, String userId);

  /// The server has been told, or no longer has it.
  Future<void> settleWorkoutDelete(String workoutId, String userId);

  /// Ids of [userId]'s workouts whose delete the server is still owed.
  Future<Set<String>> owedWorkoutDeletes(String userId);
}
