part of '../../heart_db.dart';

/// Body entries (heart-of-yours#910): what a person logs about their body,
/// a weight, a waist, a day's food, kept so it shows offline. Ciphertext
/// only, as the server holds it, opened in memory each time: the kind, the
/// day and the value are all inside `content`. A change made here and not yet
/// sent is `pending`; a removal waits as a row marked `deleted`, so it isn't
/// shown meanwhile.
const createSealedEntries = '''
CREATE TABLE IF NOT EXISTS sealed_entries
(
    user_id    TEXT    NOT NULL,
    id         TEXT    NOT NULL,
    content    TEXT    NOT NULL,
    updated_at TEXT    NOT NULL,
    pending    INTEGER NOT NULL DEFAULT 0,
    deleted    INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (user_id, id)
);
''';
