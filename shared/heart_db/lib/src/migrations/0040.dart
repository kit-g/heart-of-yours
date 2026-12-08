part of '../../heart_db.dart';

/// The days a user has planned (heart-of-yours#871): one plan a row, its
/// template whole as JSON, as a program's sessions are kept. `day` is a
/// calendar date, `yyyy-MM-dd`, with no zone: the day the user meant.
///
/// `removed_at` marks a plan started or taken away, and is kept: nothing on
/// the server holds plans yet, and when something does, a removal is what a
/// device has to be able to tell it.
const createDayPlans = '''
CREATE TABLE IF NOT EXISTS day_plans
(
    id          TEXT NOT NULL PRIMARY KEY,
    user_id     TEXT NOT NULL,
    day         TEXT NOT NULL,
    template_id TEXT,
    template    TEXT NOT NULL,
    updated_at  TEXT NOT NULL,
    removed_at  TEXT
);
''';

const indexDayPlans = 'CREATE INDEX IF NOT EXISTS day_plans_user ON day_plans (user_id, day)';
