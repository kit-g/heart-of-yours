part of '../../heart_db.dart';

/// What the device still owes the account of its folders and its pins
/// (heart-of-yours#917), each written on the device first and sent behind:
///
/// - `template_folders.owed`: a folder made, renamed or deleted here and not
///   yet sent. A deletion waits as a row marked so, out of every read, until
///   the server has it.
/// - `templates.filing_owed`: a template filed into a folder, or out of one,
///   here: its `folder_id` is the device's to send.
/// - `exercise_details.note_owed`: a pinned note changed here and not yet
///   sent, which the next read of the account's preferences must not take
///   back.
const addTemplateFolderOwed = 'ALTER TABLE template_folders ADD COLUMN owed INTEGER NOT NULL DEFAULT 0';

const addTemplateFilingOwed = 'ALTER TABLE templates ADD COLUMN filing_owed INTEGER NOT NULL DEFAULT 0';

const addExerciseNoteOwed = 'ALTER TABLE exercise_details ADD COLUMN note_owed INTEGER NOT NULL DEFAULT 0';
