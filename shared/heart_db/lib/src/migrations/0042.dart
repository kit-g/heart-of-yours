part of '../../heart_db.dart';

/// What the device still owes the account of its pins, and how long it has
/// tried (heart-of-yours#917), each written on the device first and sent
/// behind:
///
/// - `exercise_details.note_owed`: a pinned note changed here and not yet
///   sent, which the next read of the account's preferences must not take
///   back.
/// - `exercise_details.unit_owed`: a unit set on an exercise made offline,
///   owed until it reaches the account with the exercise.
/// - `exercises.numbered_from`: the name an exercise made offline was
///   numbered from, the account having one by it already: what a resend
///   numbers again, never a number this device put on it.
const addExerciseNoteOwed = 'ALTER TABLE exercise_details ADD COLUMN note_owed INTEGER NOT NULL DEFAULT 0';

const addExerciseUnitOwed = 'ALTER TABLE exercise_details ADD COLUMN unit_owed INTEGER NOT NULL DEFAULT 0';

const addExerciseNumberedFrom = 'ALTER TABLE exercises ADD COLUMN numbered_from TEXT';

/// The launches each owed row went unsent on for a reason on this build: a
/// body it could not build, an answer it could not read. Three, and the row
/// is let go of as refused. Kept with the build that counted them: a count,
/// or a refusal, of another build is its bug, and a new build starts again.
const createOwedTries = '''
CREATE TABLE IF NOT EXISTS owed_tries
(
    user_id TEXT    NOT NULL,
    kind    TEXT    NOT NULL,
    row_id  TEXT    NOT NULL,
    build   TEXT    NOT NULL DEFAULT '',
    tries   INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (user_id, kind, row_id)
)
''';
