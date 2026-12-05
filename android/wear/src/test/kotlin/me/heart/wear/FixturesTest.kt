package me.heart.wear

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test
import java.io.File

/// What the phone sends, as `test/watch_fixtures_test.dart` writes it to
/// `test/fixtures/watch/` (#466) — the same files ios/WatchTests reads. A
/// change on the phone that this watch cannot read fails here.
class FixturesTest {
    private fun fixture(name: String) = File("../../test/fixtures/watch/$name").readText()

    @Test
    fun `a resting workout reads whole`() {
        val workout = PhoneState.from(JSONObject(fixture("workout_resting.json"))) as PhoneState.Workout
        assertEquals("w1", workout.workoutId)
        assertEquals(90_000L, workout.rest!!.end - workout.rest!!.start)
        assertEquals("b3", workout.set?.setId)
        assertEquals(62.5, workout.set?.weight)
        // what the editor offers (#586)
        assertEquals(PhoneState.Workout.Earlier("Thu: 60 kg × 5", 60.0, 5), workout.set?.last)
        assertEquals(PhoneState.Workout.Earlier("Set 1: 60 kg × 6", 60.0, 6), workout.set?.before)
        assertEquals(PhoneState.Workout.Earlier("Nov 6: 7 Reps", reps = 7), workout.exercises[1].sets.first().last)
        assertNull(workout.exercises[1].sets.first().before)
        assertEquals(listOf("bench", "pullup", "elliptical", "carry"), workout.exercises.map { it.id })
        // a load carried reads its distance after the load (#838)
        val carry = workout.exercises[3]
        assertEquals(listOf("40 kg · 30 m", "40 kg"), carry.sets.map { rowValues(it, carry, "Reps") })
        // and the phone says which ticks it would refuse (#839)
        assertEquals(listOf(true, false), workout.exercises[2].sets.map { it.tickable })
        assertEquals(listOf(true, false), carry.sets.map { it.tickable })
        assertEquals("a phone that does not say takes the tick", true, workout.exercises[0].sets.all { it.tickable })
        assertEquals("Enter this set on your phone", workout.controls?.enterOnPhone)
        // time and distance come worded (#825), empty with nothing in them
        assertEquals(listOf("2.5 km · 12:00", ""), workout.exercises[2].sets.map { it.measured })
        assertNull("a set of weight or reps has no such line", workout.exercises[0].sets[0].measured)
        assertEquals("W", workout.exercises[0].sets[0].mark)
        assertEquals("Warm-up", workout.exercises[0].sets[0].type)
        assertNull("a reps-only exercise has no unit", workout.exercises[1].unit)
        assertNotNull("every control's copy is there", workout.controls)
        assertEquals("Reps", workout.controls?.reps)
        assertEquals(1, workout.pauses.size)
        assertEquals(workout.startedAt + 30_000, workout.clock)
    }

    @Test
    fun `a set up next the phone would refuse is known as one, and stepped past out of reach`() {
        val workout = PhoneState.from(JSONObject(fixture("workout_refused.json"))) as PhoneState.Workout
        assertEquals("c2", workout.set?.setId)
        val (exercise, row) = workout.exercises.firstNotNullOf { exercise -> exercise.sets.firstOrNull { it.id == "c2" }?.let { exercise to it } }
        assertEquals(false, row.tickable)
        assertEquals(false, exercise.timed)
        // the next set the watch can log, in the phone's order: none after it, so one skipped earlier
        val past = workout.pastUnloggable()
        assertEquals("b3", past.set?.setId)
        assertEquals("Bench Press (Barbell)", past.exercise)
        assertEquals(62.5, past.set?.weight)
    }

    @Test
    fun `a paused workout with every set ticked has nothing up next`() {
        val workout = PhoneState.from(JSONObject(fixture("workout_paused_done.json"))) as PhoneState.Workout
        assertNull(workout.set)
        assertNull(workout.rest)
        assertNotNull(workout.pausedAt)
        assertEquals("All done", workout.next)
    }

    @Test
    fun `idle and off`() {
        assertEquals(PhoneState.Idle("Start a workout on your phone"), PhoneState.from(JSONObject(fixture("idle.json"))))
        assertEquals(PhoneState.Off("Turned off in Heart on your phone"), PhoneState.from(JSONObject(fixture("off.json"))))
    }

    @Test
    fun `the commands this watch sends are the ones the phone reads`() {
        val commands = JSONArray(fixture("commands.json"))
        (0 until commands.length()).map { commands.getJSONObject(it) }.forEach { sent ->
            val command = Command.from(sent)
            assertNotNull("${sent.optString("action")} reads", command)
            // what this watch writes for it is the same command, key for key
            val written = command!!.json(sent.getString("id"), sent.getLong("at"))
            assertEquals(sent.keys().asSequence().toSet(), written.keys().asSequence().toSet())
            assertEquals(command, Command.from(written))
        }
    }
}
