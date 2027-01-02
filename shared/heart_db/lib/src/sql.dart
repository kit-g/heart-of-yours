/// Where a count leaves out the sets the user discarded (#428): every query
/// that counts sets — records, charts, the muscle map and the pattern lens,
/// and through them goal progress — carries `/*discarded:<alias>*/` after its
/// warm-up clause. As written it is a comment, and the count is the one it was
/// before suspicious entries existed. While the feature is on,
/// [LocalDatabase.leavesOutDiscarded], the marker becomes [leaveOutDiscarded]
/// over the query's own alias for `sets`. The log itself (a workout, an
/// exercise's history, last time) is never filtered: a discarded set stays in
/// it.
final discarded = RegExp(r'/\*discarded:(\w+)\*/');

/// How many times volume counts a set's logged weight (#624), as
/// `ExerciseSet.multiplier` in heart_models and `_setMultiplier` in heart-api
/// count it: the exercise's implements, times the sides done when it is
/// one-sided. A one-sided set did both unless it names the one, so a word a
/// newer build wrote counts as both, as it reads. An exercise the join did not
/// find is one implement, both sides at once. [sets] and [exercises] are the
/// query's own aliases for the two tables.
///
/// Only volume reads it. The weight a record, a rep max, the estimated 1RM
/// and the average working weight are made of stays the one logged.
String setMultiplier({required String sets, required String exercises}) {
  return """(coalesce($exercises.implements, 1) * CASE
        WHEN $exercises.one_sided AND $sets.sides IN ('left', 'right') THEN 1
        WHEN $exercises.one_sided THEN 2
        ELSE 1
    END)""";
}

/// Where a read of a workout's time learns that the user discarded it (#428).
/// A discarded duration takes only the time: the workout still counts. As
/// written it selects a plain 0; while the feature is on, whether there is such
/// a decision for the workout the alias names.
final discardedTime = RegExp(r'/\*discardedTime:(\w+)\*/ 0');

/// [discardedTime]'s expression, for the alias it names.
String timeLeftOut(String alias) {
  return """EXISTS (
      SELECT 1
      FROM anomalies
      WHERE anomalies.workout_id = $alias.id
        AND anomalies.set_id IS NULL
        AND anomalies.status = 'invalid'
  )""";
}

/// [discarded]'s clause, for the alias it names.
String leaveOutDiscarded(String alias) {
  return """AND NOT EXISTS (
      SELECT 1
      FROM anomalies
      WHERE anomalies.set_id = $alias.id
        AND anomalies.status = 'invalid'
  )""";
}

/// Which of [count] exercises, by id, the store holds a row for.
String heldExercises(int count) {
  return 'SELECT id FROM exercises WHERE id IN (${List.filled(count, '?').join(', ')})';
}

/// The session in progress *on this device*.
///
/// `synced = 0` is what makes it this device's: the app never posts an
/// unfinished workout — `saveWorkout` runs on finish, and `syncPendingWorkouts`
/// only pushes `isCompleted && !synced` — so a synced row with no `end` is an
/// abandoned session the server handed us, not one the user is in the middle
/// of. Without the clause, pulling an account's history (heart-of-yours#113)
/// resurrects the oldest of those as an open workout hours-old in the hundreds.
const activeWorkout = """
WITH
  _workout AS (
    SELECT *
    FROM workouts
    WHERE "end" IS NULL
      AND synced = 0
      AND user_id = ?
    ORDER BY start DESC
    LIMIT 1
)
, _ex AS (
    SELECT 
        workout_exercises.*,
        json_object(
            'id', exercises.id,
            'name', exercises.name,
            'category', exercises.category,
            'target', exercises.target,
            'asset', exercises.asset,
            'assetWidth', exercises.asset_width,
            'assetHeight', exercises.asset_height,
            'thumbnail', exercises.thumbnail,
            'thumbnailWidth', exercises.thumbnail_width,
            'thumbnailHeight', exercises.thumbnail_height,
            'instructions', exercises.instructions,
            'own', exercises.own,
            'archived', exercises.archived,
            'implements', exercises.implements,
            'oneSided', exercises.one_sided,
            'muscles', json(coalesce(exercises.muscles, '{}'))
        ) AS exercise_json
    FROM workout_exercises
    INNER JOIN _workout ON _workout.id = workout_exercises.workout_id
    INNER JOIN exercises ON exercises.id = workout_exercises.exercise_id
)
, _sets AS (
    SELECT *
    FROM sets
    WHERE exercise_id IN (SELECT id FROM _ex)
)
SELECT
    _workout.id AS id,
    _workout.start,
    _workout."end",
    _workout.name,
    _workout.images,
    _workout.synced,
    _workout.note,
    _workout.pauses,
    _workout.template_id AS templateId,
    _workout.program_id AS programId,
    _workout.logged_by AS loggedBy,
    _workout.logged_by_name AS loggedByName,
    _workout.unread,
    (
        SELECT json_group_array(
            json_object(
                'id', _ex.id,
                'order', _ex.exercise_order,
                'note', _ex.note,
                'exercise', json(_ex.exercise_json),
                -- what a template planned for it, spread back by toWorkout
                'plan', json(_ex.plan),
                -- sets this build could not read, put back by toWorkout (#277)
                'unread', json(_ex.unread),
                -- json(): a subquery's result may not stay marked as JSON, and json_object
                -- would store it as a string; SQLite 3.54.1 does exactly that
                'sets', json((
                    SELECT json_group_array(
                        json_object(
                            'id', _sets.id,
                            'weight', _sets.weight,
                            'reps', _sets.reps,
                            'duration', _sets.duration,
                            'distance', _sets.distance,
                            'completed', _sets.completed,
                            'set_type', _sets.set_type,
                            'rpe', _sets.rpe,
                            'completed_at', _sets.completed_at,
                            'target', json(_sets.target),
                            'sides', _sets.sides
                        )
                    )
                    FROM _sets
                    WHERE exercise_id = _ex.id
                ))
            )
        )
        FROM _ex
        WHERE workout_id = _workout.id
    )
AS exercises
FROM _workout
;
""";

const getWorkout = """
WITH
  _workout AS (
    SELECT *
    FROM workouts
    WHERE id = ?
      AND user_id = ?
    ORDER BY start DESC
    LIMIT 1
)
, _ex AS (
    SELECT 
        workout_exercises.*,
        json_object(
            'id', exercises.id,
            'name', exercises.name,
            'category', exercises.category,
            'target', exercises.target,
            'asset', exercises.asset,
            'assetWidth', exercises.asset_width,
            'assetHeight', exercises.asset_height,
            'thumbnail', exercises.thumbnail,
            'thumbnailWidth', exercises.thumbnail_width,
            'thumbnailHeight', exercises.thumbnail_height,
            'instructions', exercises.instructions,
            'own', exercises.own,
            'archived', exercises.archived,
            'implements', exercises.implements,
            'oneSided', exercises.one_sided,
            'muscles', json(coalesce(exercises.muscles, '{}'))
        ) AS exercise_json
    FROM workout_exercises
    INNER JOIN _workout ON _workout.id = workout_exercises.workout_id
    INNER JOIN exercises ON exercises.id = workout_exercises.exercise_id
)
, _sets AS (
    SELECT *
    FROM sets
    WHERE exercise_id IN (SELECT id FROM _ex)
)
SELECT
    _workout.id AS id,
    _workout.start,
    _workout."end",
    _workout.name,
    _workout.images,
    _workout.synced,
    _workout.note,
    _workout.pauses,
    _workout.template_id AS templateId,
    _workout.program_id AS programId,
    _workout.logged_by AS loggedBy,
    _workout.logged_by_name AS loggedByName,
    _workout.unread,
    (
        SELECT json_group_array(
            json_object(
                'id', _ex.id,
                'order', _ex.exercise_order,
                'note', _ex.note,
                'exercise', json(_ex.exercise_json),
                -- what a template planned for it, spread back by toWorkout
                'plan', json(_ex.plan),
                -- sets this build could not read, put back by toWorkout (#277)
                'unread', json(_ex.unread),
                -- json(): a subquery's result may not stay marked as JSON, and json_object
                -- would store it as a string; SQLite 3.54.1 does exactly that
                'sets', json((
                    SELECT json_group_array(
                        json_object(
                            'id', _sets.id,
                            'weight', _sets.weight,
                            'reps', _sets.reps,
                            'duration', _sets.duration,
                            'distance', _sets.distance,
                            'completed', _sets.completed,
                            'set_type', _sets.set_type,
                            'rpe', _sets.rpe,
                            'completed_at', _sets.completed_at,
                            'target', json(_sets.target),
                            'sides', _sets.sides
                        )
                    )
                    FROM _sets
                    WHERE exercise_id = _ex.id
                ))
            )
        )
        FROM _ex
        WHERE workout_id = _workout.id
    )
AS exercises
FROM _workout
;
""";

const history = """
WITH
  _workouts AS (
    SELECT *
    FROM workouts
    WHERE "end" IS NOT NULL
      AND user_id = ?
)
, _ex AS (
    SELECT 
        workout_exercises.*,
        json_object(
            'id', exercises.id,
            'name', exercises.name,
            'category', exercises.category,
            'target', exercises.target,
            'asset', exercises.asset,
            'assetWidth', exercises.asset_width,
            'assetHeight', exercises.asset_height,
            'thumbnail', exercises.thumbnail,
            'thumbnailWidth', exercises.thumbnail_width,
            'thumbnailHeight', exercises.thumbnail_height,
            'instructions', exercises.instructions,
            'own', exercises.own,
            'archived', exercises.archived,
            'implements', exercises.implements,
            'oneSided', exercises.one_sided,
            'muscles', json(coalesce(exercises.muscles, '{}'))
        ) AS exercise_json
    FROM workout_exercises
    INNER JOIN exercises ON exercises.id = workout_exercises.exercise_id
    WHERE workout_id IN (SELECT id FROM _workouts)
)
, _sets AS (
    SELECT *
    FROM sets
    WHERE exercise_id IN (SELECT id FROM _ex)
)
SELECT
    _workouts.id AS id,
    _workouts.start,
    _workouts."end",
    _workouts.name,
    _workouts.images,
    _workouts.synced,
    _workouts.note,
    _workouts.pauses,
    _workouts.template_id AS templateId,
    _workouts.program_id AS programId,
    _workouts.logged_by AS loggedBy,
    _workouts.logged_by_name AS loggedByName,
    _workouts.unread,
    (
        SELECT json_group_array(
            json_object(
                'id', _ex.id,
                'order', _ex.exercise_order,
                'note', _ex.note,
                'exercise', json(_ex.exercise_json),
                -- what a template planned for it, spread back by toWorkout
                'plan', json(_ex.plan),
                -- sets this build could not read, put back by toWorkout (#277)
                'unread', json(_ex.unread),
                -- json(): a subquery's result may not stay marked as JSON, and json_object
                -- would store it as a string; SQLite 3.54.1 does exactly that
                'sets', json((
                    SELECT json_group_array(
                        json_object(
                            'id', _sets.id,
                            'weight', _sets.weight,
                            'reps', _sets.reps,
                            'duration', _sets.duration,
                            'distance', _sets.distance,
                            'completed', _sets.completed,
                            'set_type', _sets.set_type,
                            'rpe', _sets.rpe,
                            'completed_at', _sets.completed_at,
                            'target', json(_sets.target),
                            'sides', _sets.sides
                        )
                    )
                    FROM _sets
                    WHERE exercise_id = _ex.id
                ))
            )
        )
        FROM _ex
        WHERE workout_id = _workouts.id
        )
    AS exercises
FROM _workouts;
""";

const removeUnfinished = '''
DELETE
FROM sets
WHERE completed = 0
  AND exercise_id IN (
          SELECT id
          FROM workout_exercises
          WHERE workout_id = ?
      );
''';

/// The targets a workout's sets hold in the mirror (#173): what a server copy
/// without them must not wipe, since the server keeps no target on a
/// workout's sets.
const setTargetsOfWorkout = '''
SELECT
    s.id AS id,
    s.target AS target
FROM sets s
INNER JOIN workout_exercises we ON we.id = s.exercise_id
WHERE we.workout_id = ?
  AND s.target IS NOT NULL
;
''';

/// Writes the workout row in place. Never `INSERT OR REPLACE` here: with
/// foreign keys on, REPLACE is a delete + insert, and the delete cascades
/// through `workout_exercises` into `sets` (heart-of-yours#85).
const upsertWorkout = '''
INSERT INTO workouts (id, start, user_id, name, "end", images, synced, note, pauses, template_id, program_id, unread, logged_by, logged_by_name)
VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
ON CONFLICT(id) DO UPDATE SET
    start   = EXCLUDED.start,
    user_id = EXCLUDED.user_id,
    name    = EXCLUDED.name,
    "end"   = EXCLUDED."end",
    images  = EXCLUDED.images,
    synced  = EXCLUDED.synced,
    note    = EXCLUDED.note,
    pauses  = EXCLUDED.pauses,
    -- links, never requirements (#346): a shallow payload (a list page) that
    -- leaves them out leaves the stored ones; one authoritative for the
    -- workout (the arguments before the last) may also let them go
    template_id = CASE WHEN ? THEN EXCLUDED.template_id ELSE coalesce(EXCLUDED.template_id, workouts.template_id) END,
    program_id  = CASE WHEN ? THEN EXCLUDED.program_id ELSE coalesce(EXCLUDED.program_id, workouts.program_id) END,
    -- who logged it never changes once known (#560): an edit made here, which
    -- doesn't carry it, leaves it
    logged_by      = coalesce(EXCLUDED.logged_by, workouts.logged_by),
    logged_by_name = coalesce(EXCLUDED.logged_by_name, workouts.logged_by_name),
    -- the exercises this build could not read belong with the children: only
    -- a payload authoritative for them (the last argument) replaces them
    unread  = CASE WHEN ? THEN EXCLUDED.unread ELSE workouts.unread END;
''';

const getTemplates = """
WITH
  _templates AS (
    SELECT *
    FROM templates
    WHERE user_id = ?
)
, _ex AS (
    SELECT 
        template_exercises.*,
        json_object(
            'id', exercises.id,
            'name', exercises.name,
            'category', exercises.category,
            'target', exercises.target,
            'asset', exercises.asset,
            'assetWidth', exercises.asset_width,
            'assetHeight', exercises.asset_height,
            'thumbnail', exercises.thumbnail,
            'thumbnailWidth', exercises.thumbnail_width,
            'thumbnailHeight', exercises.thumbnail_height,
            'instructions', exercises.instructions,
            'own', exercises.own,
            'archived', exercises.archived,
            'implements', exercises.implements,
            'oneSided', exercises.one_sided,
            'muscles', json(coalesce(exercises.muscles, '{}'))
        ) AS exercise_json
    FROM template_exercises
    INNER JOIN exercises ON exercises.id = template_exercises.exercise_id
    WHERE template_id IN (SELECT id FROM _templates)
)
SELECT
    _templates.id,
    _templates.name,
    _templates.order_in_parent AS "order",
    _templates.unread,
    _templates.program_id AS programId,
    _templates.note,
    _templates.joined,
    _templates.assigned_by AS assignedBy,
    _templates.source_template_id AS sourceTemplateId,
    _templates.sync_enabled AS syncEnabled,
    (
        SELECT json_group_array(
            json_object(
                'id', _ex.id,
                'sets', json(_ex.description),
                'exercise', json(_ex.exercise_json),
                'plan', json(_ex.plan)
            )
        )
        FROM _ex
        WHERE _ex.template_id = _templates.id
    ) AS exercises,
    CASE
        WHEN folder.id IS NULL THEN NULL
        ELSE json_object(
            'id', folder.id,
            'name', folder.name,
            'order', folder.order_index,
            'createdAt', folder.created_at
        )
    END AS folder
FROM _templates
LEFT JOIN template_folders AS folder ON folder.id = _templates.folder_id
;
""";

/// Marks a template as owing the server a change, from the copy the change
/// started from; one already marked keeps the copy it has (#448).
const markTemplatePending = '''
UPDATE templates
SET pending_base = coalesce(pending_base, ?)
WHERE id = ?
;
''';

const getTemplateFolders = '''
SELECT
    template_folders.*,
    (
        SELECT count(*)
        FROM templates
        WHERE templates.folder_id = template_folders.id
    ) AS template_count
FROM template_folders
WHERE user_id = ?
ORDER BY order_index, name COLLATE NOCASE
;
''';

const getSampleTemplates = """
WITH
  _templates AS (
    SELECT *
    FROM templates
    WHERE user_id IS NULL
)
, _ex AS (
    SELECT 
        template_exercises.*,
        json_object(
            'id', exercises.id,
            'name', exercises.name,
            'category', exercises.category,
            'target', exercises.target,
            'asset', exercises.asset,
            'assetWidth', exercises.asset_width,
            'assetHeight', exercises.asset_height,
            'thumbnail', exercises.thumbnail,
            'thumbnailWidth', exercises.thumbnail_width,
            'thumbnailHeight', exercises.thumbnail_height,
            'instructions', exercises.instructions,
            'own', exercises.own,
            'archived', exercises.archived,
            'implements', exercises.implements,
            'oneSided', exercises.one_sided,
            'muscles', json(coalesce(exercises.muscles, '{}'))
        ) AS exercise_json
    FROM template_exercises
    INNER JOIN exercises ON exercises.id = template_exercises.exercise_id
    WHERE template_id IN (SELECT id FROM _templates)
)
SELECT
    id,
    name,
    order_in_parent AS "order",
    unread,
    (
        SELECT json_group_array(
            json_object(
                'id', _ex.id,
                'sets', json(_ex.description),
                'exercise', json(_ex.exercise_json),
                'plan', json(_ex.plan)
            )
        )
        FROM _ex
        WHERE _ex.template_id = _templates.id
    ) AS exercises
FROM _templates
;
""";

const getExerciseHistory = '''
SELECT
   we.id AS exercise_id,
   workouts.id AS workout_id,
   workouts.name AS workout_name,
   -- when it was done, which a workout moved or logged after the fact does
   -- not carry in its ids (#966)
   workouts.start AS workout_start,
   sets.weight,
   sets.reps,
   sets.duration,
   sets.completed,
   sets.id AS set_id,
   sets.distance,
   -- a warm-up is no partner, and a side pairs with the other (#549)
   sets.set_type,
   sets.sides
FROM workout_exercises we
INNER JOIN workouts ON we.workout_id = workouts.id
INNER JOIN sets ON we.id = sets.exercise_id
WHERE we.exercise_id = ?
  AND workouts.user_id = ?
  AND sets.completed
  -- a page is the latest sessions by start (#966), however many sets each
  -- holds; a limit of -1 is none
  AND workouts.id IN (
    SELECT w.id
    FROM workouts w
    INNER JOIN workout_exercises e ON e.workout_id = w.id
    INNER JOIN sets s ON s.exercise_id = e.id
    WHERE e.exercise_id = ?
      AND w.user_id = ?
      AND s.completed
    GROUP BY w.id
    ORDER BY julianday(w.start) DESC
    LIMIT ?
  )
-- newest first, each session's sets in the order they were stored
ORDER BY julianday(workouts.start) DESC, workouts.id, we.rowid, sets.rowid
;
''';

/// Every completed set of one exercise with its workout's identity and start
/// — the raw material [LocalDatabase.getRecord] folds into the records map.
/// One query instead of per-metric aggregates so a record can carry the *set*
/// it happened on (its own reps, its own date), never two independent maxima
/// glued together. Warm-ups are no one's record (heart-api#83); `IS NOT`
/// keeps the sets stored before types existed, whose column is null. A drop
/// is marked rather than left out: it holds no record (#614), but its load and
/// its session are the lifetime totals' all the same.
final recordSets =
    '''
SELECT
    sets.weight,
    sets.reps,
    sets.duration,
    sets.distance,
    workouts.id AS workout_id,
    workouts.start AS start,
    sets.set_type IS 'drop' AS is_drop,
    ${setMultiplier(sets: 'sets', exercises: 'e')} AS multiplier
FROM sets
INNER JOIN workout_exercises we ON sets.exercise_id = we.id
INNER JOIN workouts ON we.workout_id = workouts.id
LEFT JOIN exercises e ON e.id = we.exercise_id
WHERE workouts.user_id = ?
  AND we.exercise_id = ?
  AND sets.completed
  AND sets.set_type IS NOT 'warmup'
  /*discarded:sets*/
ORDER BY workouts.start, workouts.id;
''';

/// [recordSets] as of one workout: its own sets and every earlier
/// workout's, so the records it set stay its own after a later session beats
/// them.
final recordSetsAsOf =
    '''
SELECT
    sets.weight,
    sets.reps,
    sets.duration,
    sets.distance,
    workouts.id AS workout_id,
    workouts.start AS start,
    sets.set_type IS 'drop' AS is_drop,
    ${setMultiplier(sets: 'sets', exercises: 'e')} AS multiplier
FROM sets
INNER JOIN workout_exercises we ON sets.exercise_id = we.id
INNER JOIN workouts ON we.workout_id = workouts.id
LEFT JOIN exercises e ON e.id = we.exercise_id
WHERE workouts.user_id = ?
  AND we.exercise_id = ?
  AND sets.completed
  AND sets.set_type IS NOT 'warmup'
  /*discarded:sets*/
  AND (workouts.id = ? OR workouts.start < (SELECT start FROM workouts WHERE id = ?))
ORDER BY workouts.start, workouts.id;
''';

/// [recordSets] over every workout but one: the past a workout in progress
/// is measured against (#160). Its own sets stay out, so a set ticked before
/// the app restarted is not counted as something the session has to beat.
final recordSetsWithout =
    '''
SELECT
    sets.weight,
    sets.reps,
    sets.duration,
    sets.distance,
    workouts.id AS workout_id,
    workouts.start AS start,
    sets.set_type IS 'drop' AS is_drop,
    ${setMultiplier(sets: 'sets', exercises: 'e')} AS multiplier
FROM sets
INNER JOIN workout_exercises we ON sets.exercise_id = we.id
INNER JOIN workouts ON we.workout_id = workouts.id
LEFT JOIN exercises e ON e.id = we.exercise_id
WHERE workouts.user_id = ?
  AND we.exercise_id = ?
  AND workouts.id IS NOT ?
  AND sets.completed
  AND sets.set_type IS NOT 'warmup'
  /*discarded:sets*/
ORDER BY workouts.start, workouts.id;
''';

/// [recordSets] from one moment on: the sets a best of the year is the best
/// of (#550). The moment is a UTC instant in ISO 8601, as `start` is stored.
final recordSetsSince =
    '''
SELECT
    sets.weight,
    sets.reps,
    sets.duration,
    sets.distance,
    workouts.id AS workout_id,
    workouts.start AS start,
    sets.set_type IS 'drop' AS is_drop,
    ${setMultiplier(sets: 'sets', exercises: 'e')} AS multiplier
FROM sets
INNER JOIN workout_exercises we ON sets.exercise_id = we.id
INNER JOIN workouts ON we.workout_id = workouts.id
LEFT JOIN exercises e ON e.id = we.exercise_id
WHERE workouts.user_id = ?
  AND we.exercise_id = ?
  AND workouts.start >= ?
  AND sets.completed
  AND sets.set_type IS NOT 'warmup'
  /*discarded:sets*/
ORDER BY workouts.start, workouts.id;
''';

const getWeightHistory = '''
SELECT
    MAX(sets.weight) AS "value",
    workouts.start AS "when"  
FROM sets
INNER JOIN main.workout_exercises we ON we.id = sets.exercise_id
INNER JOIN main.workouts ON workouts.id = we.workout_id
WHERE workouts.user_id = ?
  AND we.exercise_id = ?
  AND sets.completed
  AND sets.set_type IS NOT 'warmup'
  AND sets.set_type IS NOT 'drop' -- a best no drop sets (#614)
  /*discarded:sets*/
GROUP BY workouts.id
ORDER BY "when" DESC
LIMIT ?
;
''';

const getRepsHistory = '''
SELECT
    MAX(sets.reps) AS "value",
    workouts.start AS "when"  
FROM sets
INNER JOIN main.workout_exercises we ON we.id = sets.exercise_id
INNER JOIN main.workouts ON workouts.id = we.workout_id
WHERE workouts.user_id = ?
  AND we.exercise_id = ?
  AND sets.completed
  AND sets.set_type IS NOT 'warmup'
  AND sets.set_type IS NOT 'drop' -- a best no drop sets (#614)
  /*discarded:sets*/
GROUP BY workouts.id 
ORDER BY "when" DESC
LIMIT ?
;
''';

const getDurationHistory = '''
SELECT
    MAX(sets.duration) AS "value",
    workouts.start AS "when"  
FROM sets
INNER JOIN main.workout_exercises we ON we.id = sets.exercise_id
INNER JOIN main.workouts ON workouts.id = we.workout_id
WHERE workouts.user_id = ?
  AND we.exercise_id = ?
  AND sets.completed
  AND sets.set_type IS NOT 'warmup'
  AND sets.set_type IS NOT 'drop' -- a best no drop sets (#614)
  /*discarded:sets*/
GROUP BY workouts.id 
ORDER BY "when" DESC
LIMIT ?
;
''';

const getDistanceHistory = '''
SELECT
    MAX(sets.distance) AS "value",
    workouts.start AS "when"  
FROM sets
INNER JOIN main.workout_exercises we ON we.id = sets.exercise_id
INNER JOIN main.workouts ON workouts.id = we.workout_id
WHERE workouts.user_id = ?
  AND we.exercise_id = ?
  AND sets.completed
  AND sets.set_type IS NOT 'warmup'
  AND sets.set_type IS NOT 'drop' -- a best no drop sets (#614)
  /*discarded:sets*/
GROUP BY workouts.id
ORDER BY "when" DESC
LIMIT ?
;
''';

final getPreviousExercises = _previousExercises('');

/// [getPreviousExercises] as of a moment: last time *before* the workout
/// starting at the second argument — what a past workout's editor shows,
/// where the newest session would otherwise be the one being edited.
final getPreviousExercisesBefore = _previousExercises('AND julianday(w.start) < julianday(?)');

/// [getPreviousExercises] within one template (#172): last time this
/// template, or a program session, was run — the template's id second.
final getPreviousExercisesInTemplate = _previousExercises('AND w.template_id = ?');

/// [getPreviousExercisesInTemplate] as of a moment, for a past workout.
final getPreviousExercisesInTemplateBefore = _previousExercises(
  'AND w.template_id = ? AND julianday(w.start) < julianday(?)',
);

String _previousExercises(String before) =>
    """
WITH _recent AS (
    SELECT
        we.exercise_id,
        we.workout_id,
        we.id AS workout_exercise_id,
        w.start AS last_workout_date
    FROM workout_exercises we
    JOIN sets s ON s.exercise_id = we.id
    JOIN workouts w ON w.id = we.workout_id
    WHERE s.completed = 1
      AND w.user_id = ?
      -- finished sessions only: the workout in progress is never "last
      -- time", and after a restart mid-workout it was the newest one
      AND w."end" IS NOT NULL
      $before
    GROUP BY we.exercise_id
    HAVING max(w.start)
)
SELECT
    _recent.exercise_id AS "exerciseId",
    _recent.workout_exercise_id,
    _recent.last_workout_date,
    json_group_array(
        json_object(
            'set_id', s.id,
            'weight', s.weight,
            'reps', s.reps,
            'duration', s.duration,
            'distance', s.distance,
            'set_type', s.set_type,
            -- a one-sided set's side: Previous matches a side to its own (#549)
            'sides', s.sides,
            -- when last time was: the picker ranks search results by it (#135)
            'workout_start', _recent.last_workout_date
        )
    ) AS sets
FROM _recent
JOIN sets s ON s.exercise_id = _recent.workout_exercise_id
WHERE s.completed = 1
GROUP BY _recent.exercise_id, _recent.workout_exercise_id, _recent.last_workout_date
;
""";

/// Whether the set aliased `s` continues the effort before it (#614): a drop
/// whose nearest earlier counted set in its exercise entry, ticked and not
/// discarded, is not a warm-up; the rule [DropEfforts] keeps in Dart. A set
/// never ticked or discarded is passed over, so discarding the set a drop
/// follows leaves the drop to count, and discarding a drop never adds a set.
/// Sets are in the order they were stored, which is the order the workout
/// lists them. A drop set counts as one set however many drops it has, so
/// the counts below leave these out; volume does not. The subquery runs for a
/// drop alone.
const _continuesEffort = """(CASE WHEN s.set_type IS 'drop' THEN coalesce(
    (SELECT coalesce(p.set_type, 'normal') IS NOT 'warmup' FROM sets p
     WHERE p.exercise_id = s.exercise_id AND p.rowid < s.rowid AND p.completed
       /*discarded:p*/
     ORDER BY p.rowid DESC LIMIT 1),
    0
) ELSE 0 END)""";

/// How many finished workouts each exercise was done in: a workout counts
/// when it holds a completed working set of the exercise. Warm-ups and
/// discarded sets are no session of it, as everywhere else that counts. A
/// grouped picker pictures each group by the one done most (#711).
const sessionsPerExercise = '''
SELECT
    we.exercise_id AS exercise_id,
    count(DISTINCT w.id) AS sessions
FROM workouts w
INNER JOIN workout_exercises we ON we.workout_id = w.id
INNER JOIN sets s ON s.exercise_id = we.id
WHERE w.user_id = ?
  AND w."end" IS NOT NULL
  AND s.completed
  AND s.set_type IS NOT 'warmup'
  /*discarded:s*/
GROUP BY we.exercise_id
;
''';

/// Completed working sets per exercise per finished workout started in a
/// window, with the exercise's muscle tagging: the muscle map's read.
const muscleSets =
    '''
SELECT
    w.start AS start,
    e.muscles AS muscles,
    e.target AS target,
    count(*) AS sets
FROM workouts w
INNER JOIN workout_exercises we ON we.workout_id = w.id
INNER JOIN sets s ON s.exercise_id = we.id
LEFT JOIN exercises e ON e.id = we.exercise_id
WHERE w.user_id = ?
  AND w."end" IS NOT NULL
  AND w.start >= ?
  AND w.start < ?
  AND s.completed
  AND s.set_type IS NOT 'warmup'
  AND NOT $_continuesEffort
  /*discarded:s*/
GROUP BY w.id, we.exercise_id
;
''';

/// The muscle map's read with the rest of the exercise, for the pattern lens
/// (#341): the workout, the movement and the target beside the tagging.
const lensSets =
    '''
SELECT
    w.id AS workout_id,
    we.exercise_id AS exercise_id,
    w.start AS start,
    e.muscles AS muscles,
    e.movement AS movement,
    e.target AS target,
    count(*) AS sets
FROM workouts w
INNER JOIN workout_exercises we ON we.workout_id = w.id
INNER JOIN sets s ON s.exercise_id = we.id
LEFT JOIN exercises e ON e.id = we.exercise_id
WHERE w.user_id = ?
  AND w."end" IS NOT NULL
  AND w.start >= ?
  AND w.start < ?
  AND s.completed
  AND s.set_type IS NOT 'warmup'
  AND NOT $_continuesEffort
  /*discarded:s*/
GROUP BY w.id, we.exercise_id
;
''';

/// Finished workouts that started in a window, with what their trained time
/// is made of: a recap's sessions (#154). Never `calories`, nor anything else
/// a health source wrote (`docs/2026-09-05.health-data.md`).
const recapWorkouts = '''
SELECT
    id,
    start,
    "end",
    pauses,
    /*discardedTime:workouts*/ 0 AS time_left_out
FROM workouts
WHERE user_id = ?
  AND "end" IS NOT NULL
  AND start >= ?
  AND start < ?
ORDER BY start, id
;
''';

/// Every completed working set of each exercise done in a finished workout
/// started in a window, from its first time up to the window's end, with what
/// the exercise is: a recap's sets, and the history its records beat (#154).
/// Ordered as [recordSets] is, so the shared records fold reads the same.
final recapSets =
    '''
SELECT
    w.id AS workout_id,
    w.start AS start,
    we.exercise_id AS exercise_id,
    e.category AS category,
    e.movement AS movement,
    e.muscles AS muscles,
    e.target AS target,
    s.weight AS weight,
    s.reps AS reps,
    s.duration AS duration,
    s.distance AS distance,
    s.set_type AS set_type,
    ${setMultiplier(sets: 's', exercises: 'e')} AS multiplier,
    $_continuesEffort AS continues_effort
FROM workouts w
INNER JOIN workout_exercises we ON we.workout_id = w.id
INNER JOIN sets s ON s.exercise_id = we.id
LEFT JOIN exercises e ON e.id = we.exercise_id
WHERE w.user_id = ?
  AND w."end" IS NOT NULL
  AND w.start < ?
  AND s.completed
  AND s.set_type IS NOT 'warmup'
  /*discarded:s*/
  AND we.exercise_id IN (
      SELECT pwe.exercise_id
      FROM workouts pw
      INNER JOIN workout_exercises pwe ON pwe.workout_id = pw.id
      WHERE pw.user_id = ?
        AND pw."end" IS NOT NULL
        AND pw.start >= ?
        AND pw.start < ?
  )
ORDER BY w.start, w.id
;
''';

/// Finished workouts that started in a window: every period's count (#339).
const workoutCountBetween = '''
SELECT count(*) AS c
FROM workouts
WHERE start >= ?
  AND start < ?
  AND "end" IS NOT NULL
  AND user_id = ?
;
''';

/// Every finished workout there has been.
const workoutCount = '''
SELECT count(*) AS c
FROM workouts
WHERE "end" IS NOT NULL
  AND user_id = ?
;
''';

/// What the dashboard's training charts are drawn from (#137): every finished
/// workout started in a window, with its working sets counted and its volume
/// summed across every exercise in it.
///
/// Warm-ups count toward neither, as in every other chart. Volume is weight
/// times reps, times the implements and the sides done ([setMultiplier],
/// #624), and an assisted exercise's weight is the help it gave rather than a
/// load lifted, so it adds none. The `LEFT JOIN`s keep a workout with
/// no working sets at all: it still took time, which the duration chart shows.
///
/// `/*discarded:s*/` sits inside the join, after the warm-up clause, where the
/// rest of the counts carry it: a set the user marks as a bad entry (#428)
/// drops out of both totals once that marker is honoured.
final trainingTotals =
    '''
SELECT
    w.start AS start,
    w."end" AS "end",
    w.pauses AS pauses,
    /*discardedTime:w*/ 0 AS time_left_out,
    -- an effort, not each of its drops (#614)
    count(CASE WHEN NOT $_continuesEffort THEN s.id END) AS sets,
    coalesce(
        sum(
            CASE e.category
                WHEN 'Assisted Body Weight' THEN 0
                ELSE coalesce(s.weight, 0) * coalesce(s.reps, 0) * ${setMultiplier(sets: 's', exercises: 'e')}
            END
        ),
        0
    ) AS volume
FROM workouts w
LEFT JOIN workout_exercises we ON we.workout_id = w.id
LEFT JOIN sets s ON s.exercise_id = we.id
    AND s.completed
    AND s.set_type IS NOT 'warmup'
    /*discarded:s*/
LEFT JOIN exercises e ON e.id = we.exercise_id
WHERE w.user_id = ?
  AND w."end" IS NOT NULL
  AND w.start >= ?
  AND w.start < ?
GROUP BY w.id
;
''';

/// Sets that carry an RPE in the user's finished workouts (#244): how the app
/// tells that an import brought ratings, by counting before and after it.
const ratedSetCount = '''
SELECT count(*) AS c
FROM sets
INNER JOIN workout_exercises ON workout_exercises.id = sets.exercise_id
INNER JOIN workouts ON workouts.id = workout_exercises.workout_id
WHERE sets.rpe IS NOT NULL
  AND workouts."end" IS NOT NULL
  AND workouts.user_id = ?
;
''';

/// One more launch on which an owed row went unsent (heart-of-yours#917),
/// on the build given: a count another build kept starts again at one.
const countOwedTry = '''
INSERT INTO owed_tries (user_id, kind, row_id, build, tries)
VALUES (?, ?, ?, ?, 1)
ON CONFLICT (user_id, kind, row_id) DO UPDATE SET
    tries = CASE WHEN build = excluded.build THEN tries + 1 ELSE 1 END,
    build = excluded.build
''';

/// An own exercise marked as made here, owed to the account as made
/// (heart-of-yours#917): `pending_edit`, then the row's id and owner.
const markExerciseMade = '''
UPDATE exercises
SET pending_edit = ?
WHERE id = ? AND user_id = ?
''';

/// An own exercise numbered here from the name the user gave it
/// (heart-of-yours#917): `numbered_from`, then the row's id and owner.
const numberExercise = '''
UPDATE exercises
SET numbered_from = ?
WHERE id = ? AND user_id = ?
''';

/// An exercise row, written over the one with its id: every column given
/// but the id is updated.
///
/// Built, not a constant, as the few statements here that take a part are
/// (`setMultiplier`, `timeLeftOut`, `leaveOutDiscarded`, `heldExercises`):
/// its columns are the row's, which differ by who writes it (the catalog,
/// an own exercise, one made or numbered here, #917).
String upsertExercise(Iterable<String> columns) {
  final names = columns.toList();
  final values = List.filled(names.length, '?').join(', ');
  final updates = names.where((each) => each != 'id').map((each) => '$each = EXCLUDED.$each').join(', ');
  return '''
INSERT INTO exercises (${names.join(', ')})
VALUES ($values)
ON CONFLICT(id) DO UPDATE SET $updates
''';
}
