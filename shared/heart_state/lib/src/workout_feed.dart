/// Where this device left the server's workout change feed (#885), and which
/// of the copies it holds the feed found out of date.
///
/// The place is the server's cursor as it gave it, kept per account: past it,
/// every change has been taken. A copy is out of date when the server changed
/// the workout in a shape this build cannot read: the copy stays, and a build
/// that can read the server's asks for it again, since the feed has moved on.
abstract interface class LocalWorkoutFeedService {
  /// Null before a first read, which starts from the beginning.
  Future<String?> getWorkoutFeedCursor(String userId);

  /// Null forgets the place: the next read starts from the beginning.
  Future<void> storeWorkoutFeedCursor(String userId, String? cursor);

  Future<void> markWorkoutsOutdated(Iterable<String> workoutIds, String userId);

  /// A readable copy has been taken, or the workout is gone.
  Future<void> settleOutdatedWorkouts(Iterable<String> workoutIds, String userId);

  /// Ids of [userId]'s workouts whose copy here is out of date.
  Future<Set<String>> outdatedWorkouts(String userId);
}
