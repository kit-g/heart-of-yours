part of '../../heart_db.dart';

/// v45: whether the device has seen the account have an own exercise
/// (heart-of-yours#948): on a list of the account's, or in the answer to its
/// create. Only one seen so may be let go of when the account's list no
/// longer has it: an own row with no mark is no proof the server ever had
/// it (one a replay into an account skipped, for an id another account
/// holds). None is seen to start: a row from before this is kept until a
/// list names it.
const addExerciseLanded = 'ALTER TABLE exercises ADD COLUMN landed INTEGER NOT NULL DEFAULT 0';
