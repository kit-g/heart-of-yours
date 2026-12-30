part of '../../heart_db.dart';

/// Check-ins (heart-of-yours#910), migration 44: the schedules a coach set and a client was
/// given, and the check-ins between them, kept so they show offline.
/// Ciphertext only, as the server holds it: `body` is the item as the server
/// sends it, its sealed `content` inside. A check-in sent here and not yet
/// taken is `pending`; one taken back here waits as `deleted`.
const createCheckInSchedules = '''
CREATE TABLE IF NOT EXISTS check_in_schedules
(
    user_id       TEXT NOT NULL,
    connection_id TEXT NOT NULL,
    body          TEXT NOT NULL,
    PRIMARY KEY (user_id, connection_id)
);
''';

const createCheckIns = '''
CREATE TABLE IF NOT EXISTS check_ins
(
    user_id       TEXT    NOT NULL,
    id            TEXT    NOT NULL,
    connection_id TEXT    NOT NULL,
    body          TEXT    NOT NULL,
    pending       INTEGER NOT NULL DEFAULT 0,
    deleted       INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (user_id, id)
);
''';
