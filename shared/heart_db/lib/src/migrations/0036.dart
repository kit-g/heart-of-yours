part of '../../heart_db.dart';

/// An exercise a workout or a template named before this device had read it
/// (#776): kept so the row that points at it can be stored, as the little
/// the payload says of it (a name, a category, a target), and no part of the
/// catalog until a read of the library or of the account's own replaces it.
const addExerciseLearned = 'ALTER TABLE exercises ADD COLUMN learned INT NOT NULL DEFAULT 0';
