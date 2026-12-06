import 'sql.dart' show setMultiplier;

// Every chart reads working sets only: warm-ups are left out the way the
// records are (heart-api#83), and `IS NOT` keeps the sets stored before types
// existed, whose column is null. `/*discarded:sets*/` is where a set the user
// discarded drops out (#428): see `sql.discarded`.

const getCardioDurationHistory = '''
SELECT
    sum(coalesce(sets.duration, 0)) AS "value",
    workouts.start AS "when"
FROM sets
INNER JOIN workout_exercises we ON sets.exercise_id = we.id
INNER JOIN workouts ON we.workout_id = workouts.id
WHERE workouts.user_id = ?
  AND we.exercise_id = ?
  AND sets.completed = 1
  AND sets.set_type IS NOT 'warmup'
  /*discarded:sets*/
GROUP BY workouts.id, workouts.start
ORDER BY "when" DESC
LIMIT ?
;
''';

const getCardioDistanceHistory = '''
SELECT
    sum(coalesce(sets.distance, 0)) AS "value",
    workouts.start AS "when"
FROM sets
INNER JOIN workout_exercises we ON sets.exercise_id = we.id
INNER JOIN workouts ON we.workout_id = workouts.id
WHERE workouts.user_id = ?
  AND we.exercise_id = ?
  AND sets.completed = 1
  AND sets.set_type IS NOT 'warmup'
  /*discarded:sets*/
GROUP BY workouts.id, workouts.start
ORDER BY "when" DESC
LIMIT ?
;
''';

const getAveragePaceHistory = '''
SELECT
    sum(coalesce(sets.duration, 0)) / sum(coalesce(sets.distance, 0)) AS "value",
    workouts.start AS "when"
FROM sets
INNER JOIN workout_exercises we ON sets.exercise_id = we.id
INNER JOIN workouts ON we.workout_id = workouts.id
WHERE workouts.user_id = ?
  AND we.exercise_id = ?
  AND sets.completed = 1
  AND sets.set_type IS NOT 'warmup'
  /*discarded:sets*/
GROUP BY workouts.id, workouts.start
HAVING sum(sets.distance) > 0
ORDER BY "when" DESC
LIMIT ?
;
''';

// Volume-weighted average: Total Volume / Total Reps
// A weighted-bodyweight set logged at bodyweight carries no weight at all, and
// a bare `sum(sets.weight * ...)` over a workout of them is NULL, not 0 — which
// no longer matches the `{'value': num value}` row pattern, so the whole chart
// fell to its *error* state (heart-of-yours: "Back Extension has a broken
// chart"). Coalescing reads a bodyweight set as nought added weight, the way
// getTopSetWeightHistory and getTotalVolumeHistory already do. `sets.reps > 0`
// below keeps the divisor off zero.
const getAverageWorkingWeightHistory = ''' 
SELECT
    sum(coalesce(sets.weight, 0) * sets.reps) / sum(sets.reps) AS "value",
    workouts.start AS "when"
FROM sets
INNER JOIN workout_exercises we ON sets.exercise_id = we.id
INNER JOIN workouts ON we.workout_id = workouts.id
WHERE workouts.user_id = ?
  AND we.exercise_id = ?
  AND sets.completed = 1
  AND sets.set_type IS NOT 'warmup'
  AND sets.set_type IS NOT 'drop' -- a best no drop sets (#614)
  /*discarded:sets*/
  AND sets.reps > 0
GROUP BY workouts.id, workouts.start
ORDER BY "when" DESC
LIMIT ?
;
''';

// Specifically for weighted bodyweight exercises
const getTopSetWeightHistory = '''
SELECT
    max(coalesce(sets.weight, 0)) AS "value",
    workouts.start AS "when"
FROM sets
INNER JOIN workout_exercises we ON sets.exercise_id = we.id
INNER JOIN workouts ON we.workout_id = workouts.id
WHERE workouts.user_id = ?
  AND we.exercise_id = ?
  AND sets.completed = 1
  AND sets.set_type IS NOT 'warmup'
  AND sets.set_type IS NOT 'drop' -- a best no drop sets (#614)
  /*discarded:sets*/
GROUP BY workouts.id, workouts.start
ORDER BY "when" DESC
LIMIT ?
;
''';

// for reps-only exercises, we take the best single set
const getMaxConsecutiveRepsHistory = ''' 
SELECT
    max(sets.reps) AS "value",
    workouts.start AS "when"
FROM sets
INNER JOIN workout_exercises we ON sets.exercise_id = we.id
INNER JOIN workouts ON we.workout_id = workouts.id
WHERE workouts.user_id = ?
  AND we.exercise_id = ?
  AND sets.completed = 1
  AND sets.set_type IS NOT 'warmup'
  AND sets.set_type IS NOT 'drop' -- a best no drop sets (#614)
  /*discarded:sets*/
GROUP BY workouts.id, workouts.start
ORDER BY "when" DESC
LIMIT ?
;
''';

// sum of all reps across all sets performed in a workout
const getTotalRepsHistory = '''
SELECT
    sum(coalesce(sets.reps, 0)) AS "value",
    workouts.start AS "when"
FROM sets
INNER JOIN workout_exercises we ON sets.exercise_id = we.id
INNER JOIN workouts ON we.workout_id = workouts.id
WHERE workouts.user_id = ?
  AND we.exercise_id = ?
  AND sets.completed = 1
  AND sets.set_type IS NOT 'warmup'
  /*discarded:sets*/
GROUP BY workouts.id, workouts.start
ORDER BY "when" DESC
LIMIT ?
;
''';

// specifically for assisted exercises (pull-ups, etc.)
const getAssistanceWeightHistory = '''
SELECT
    min(coalesce(sets.weight, 0)) AS "value",
    workouts.start AS "when"
FROM sets
INNER JOIN workout_exercises we ON sets.exercise_id = we.id
INNER JOIN workouts ON we.workout_id = workouts.id
WHERE workouts.user_id = ?
  AND we.exercise_id = ?
  AND sets.completed = 1
  AND sets.set_type IS NOT 'warmup'
  AND sets.set_type IS NOT 'drop' -- a best no drop sets (#614)
  /*discarded:sets*/
GROUP BY workouts.id, workouts.start
ORDER BY "when" DESC
LIMIT ?
;
''';

// sum of all duration fields for the exercise in a workout
const getTotalTimeUnderTensionHistory = '''
SELECT
    sum(coalesce(sets.duration, 0)) AS "value",
    workouts.start AS "when"
FROM sets
INNER JOIN workout_exercises we ON sets.exercise_id = we.id
INNER JOIN workouts ON we.workout_id = workouts.id
WHERE workouts.user_id = ?
  AND we.exercise_id = ?
  AND sets.completed = 1
  AND sets.set_type IS NOT 'warmup'
  /*discarded:sets*/
GROUP BY workouts.id, workouts.start
ORDER BY "when" DESC
LIMIT ?
;
''';

// Brzycki Formula: Weight / (1.0278 - (0.0278 * Reps))
// We take the best E1RM achieved in any single set during the session
const getEstimatedOneRepMaxHistory = '''
SELECT
    MAX(sets.weight / (1.0278 - (0.0278 * sets.reps))) AS "value",
    workouts.start AS "when"
FROM sets
INNER JOIN workout_exercises we ON sets.exercise_id = we.id
INNER JOIN workouts ON we.workout_id = workouts.id
WHERE workouts.user_id = ?
  AND we.exercise_id = ?
  AND sets.completed = 1
  AND sets.set_type IS NOT 'warmup'
  AND sets.set_type IS NOT 'drop' -- a best no drop sets (#614)
  /*discarded:sets*/
  AND sets.reps > 0
  AND sets.weight > 0
GROUP BY workouts.id, workouts.start
ORDER BY "when" DESC
LIMIT ?
;
''';

// total tonnage lifted:
// sum of (weight * reps) for the entire workout, each set counted for the
// implements it moved and the sides it did (#624): the whole load, where the
// weight is one dumbbell or one side
final getTotalVolumeHistory =
    '''
SELECT
    sum(coalesce(sets.weight, 0) * coalesce(sets.reps, 0) * ${setMultiplier(sets: 'sets', exercises: 'e')}) AS "value",
    workouts.start AS "when"
FROM sets
INNER JOIN workout_exercises we ON sets.exercise_id = we.id
INNER JOIN workouts ON we.workout_id = workouts.id
LEFT JOIN exercises e ON e.id = we.exercise_id
WHERE workouts.user_id = ?
  AND we.exercise_id = ?
  AND sets.completed = 1
  AND sets.set_type IS NOT 'warmup'
  /*discarded:sets*/
GROUP BY workouts.id, workouts.start
ORDER BY "when" DESC
LIMIT ?
;
''';

// A cumulative metric — steps, active energy, sleep minutes — bucketed by the
// user's local day.
//
// The nested query is the whole point. HealthKit and Health Connect both hold
// the same hour's steps from the phone, the watch and any syncing third-party
// app as *distinct* samples, not duplicates, so a plain `sum(value)` multiplies
// the user's step count by however many devices they own. Instead: total each
// source separately, then let the best-covered source win the day.
//
// This can undercount a day genuinely split across devices (morning on the
// phone, evening on the watch). That is the right way to be wrong — a chart
// that quietly invents 12,000 extra steps is worse than one that misses a few.
//
// `date(start, 'localtime')` is safe because `start` is always stored UTC with
// a trailing `Z`; see HealthSample.toRow.
const dailyCumulativeHealth = '''
SELECT day, max(source_total) AS "value"
FROM (
    SELECT
        date(start, 'localtime') AS day,
        source_id,
        sum(value) AS source_total
    FROM health_samples
    WHERE user_id = ?
      AND metric = ?
      AND start >= ?
      AND start < ?
    GROUP BY day, source_id
)
GROUP BY day
ORDER BY day
;
''';

// An instantaneous metric — resting heart rate, HRV, body mass, body fat —
// bucketed by the user's local day.
//
// Averaged rather than reconciled: these are repeated point readings, so two
// sources measuring the same morning are two opinions of one number, and their
// mean is a fair summary. Nothing accumulates, so there is nothing to
// double-count.
const dailyAverageHealth = '''
SELECT
    date(start, 'localtime') AS day,
    avg(value) AS "value"
FROM health_samples
WHERE user_id = ?
  AND metric = ?
  AND start >= ?
  AND start < ?
GROUP BY day
ORDER BY day
;
''';
