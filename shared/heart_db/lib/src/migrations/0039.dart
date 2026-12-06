part of '../../heart_db.dart';

/// How an exercise's weight counts toward volume (#624, heart-api#445): how
/// many of the logged weight a rep moves at once, 2 for a dumbbell in each
/// hand, and whether it is done one side at a time, so a set is its reps on
/// each side. Every exercise there was is one implement, both sides at once,
/// until a read of the library or of the account's own says otherwise.
const addExerciseImplements = 'ALTER TABLE exercises ADD COLUMN implements INT NOT NULL DEFAULT 1';
const addExerciseOneSided = 'ALTER TABLE exercises ADD COLUMN one_sided INT NOT NULL DEFAULT 0';

/// The one side a set did, `left` or `right`, as the word the server says;
/// null is both, which every set before this means. A word a newer build
/// wrote is kept as it came. A template's sets keep theirs in the JSON they
/// are stored as, and a program's sessions in theirs.
const addSetSides = 'ALTER TABLE sets ADD COLUMN sides TEXT';
