package me.heart.wear

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.hasScrollToNodeAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.performScrollToNode
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.wear.compose.material3.AppScaffold
import androidx.test.platform.app.InstrumentationRegistry
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/// The watch's pages on a Wear OS emulator, drawn from what the phone sends
/// (test/fixtures/watch, #466) — the Wear OS counterpart of ios/WatchUITests.
@RunWith(AndroidJUnit4::class)
class PagesTest {
    @get:Rule
    val compose = createComposeRule()

    private val sent = mutableListOf<Command>()

    /// The page's own list, not the pager it sits in, which scrolls too.
    private val page = hasScrollToNodeAction() and SemanticsMatcher.keyIsDefined(SemanticsProperties.VerticalScrollAxisRange)

    private fun fixture(name: String): PhoneState {
        val assets = InstrumentationRegistry.getInstrumentation().context.assets
        return PhoneState.from(JSONObject(assets.open(name).bufferedReader().readText()))!!
    }

    /// The fixture's instants are fixed; a rest is moved to run now.
    private fun resting(): PhoneState.Workout {
        val workout = fixture("workout_resting.json") as PhoneState.Workout
        val now = System.currentTimeMillis()
        return workout.copy(rest = workout.rest!!.copy(start = now, end = now + 90_000))
    }

    private fun show(state: PhoneState, reachable: Boolean = true) {
        compose.setContent { HeartTheme { PhoneStateScreen(state, reachable, { sent += it }) } }
    }

    @Test
    fun theSetUpNextIsTickedWithTheValuesShown() {
        show(resting())
        // the rest's controls lead, so the set sits below them
        compose.onNode(page).performScrollToNode(hasText("Set 2 of 2"))
        compose.onNodeWithText("Bench Press (Barbell)").assertIsDisplayed()
        compose.onNodeWithText("Set 2 of 2").assertIsDisplayed()
        compose.onNode(page).performScrollToNode(hasText("Done"))
        compose.onNodeWithText("Done").performClick()
        assertEquals(listOf(Command.Complete("w1", "b3", 62.5, 5)), sent)
    }

    @Test
    fun restIsSkippedFromTheWrist() {
        show(resting())
        // one element for TalkBack: the label and the time left
        compose.onNodeWithContentDescription("Rest", substring = true).assertIsDisplayed()
        compose.onNodeWithText("Skip").performClick()
        assertEquals(listOf(Command.SkipRest("w1")), sent)
    }

    /// The set up next, offering the stopwatch (#484).
    private fun timed(): PhoneState.Workout {
        val workout = resting().copy(rest = null)
        return workout.copy(exercises = workout.exercises.map { it.copy(timed = true) })
    }

    @Test
    fun aHoldIsTimedAndLogsWhatItTook() {
        show(timed())
        compose.onNode(page).performScrollToNode(hasText("Start"))
        compose.onNodeWithText("Start").performClick()
        compose.waitForIdle()
        compose.mainClock.autoAdvance = true
        Thread.sleep(1100)
        compose.onNode(page).performScrollToNode(hasText("Done"))
        compose.onNodeWithText("Done").performClick()
        val tick = sent.single() as Command.Complete
        assertEquals("b3", tick.setId)
        assertTrue((tick.seconds ?: 0) >= 1)
    }

    @Test
    fun aHoldCanBeTickedAsPrescribed() {
        show(timed())
        compose.onNode(page).performScrollToNode(hasText("Done"))
        compose.onNodeWithText("Done").performClick()
        assertEquals(listOf(Command.Complete("w1", "b3", 62.5, 5)), sent)
    }

    @Test
    fun withEverySetTickedFinishAsksFirst() {
        show(fixture("workout_paused_done.json"))
        compose.onNodeWithText("Paused").assertIsDisplayed()
        compose.onNode(page).performScrollToNode(hasText("Finish"))
        compose.onNodeWithText("Finish").performClick()
        compose.onNodeWithText("Complete your workout?").assertIsDisplayed()
        assertTrue("nothing is sent before the answer", sent.isEmpty())
        compose.onNodeWithText("Yes, I'm done!").performClick()
        assertEquals(listOf(Command.Finish("w1")), sent)
    }

    @Test
    fun awayFromThePhoneTheControlsStayAndSaySo() {
        show(resting(), reachable = false)
        compose.onNode(page).performScrollToNode(hasText("Done"))
        compose.onNodeWithText("Done").assertExists()
        compose.onNode(page).performScrollToNode(hasText("Syncs with your phone when it's back"))
        compose.onNodeWithText("Syncs with your phone when it's back").assertIsDisplayed()
    }

    /// Play's review refused a build for this (Wear OS "watch shapes"): the
    /// first line of a list, a long name, ran past the round edge and under the
    /// time.
    @Test
    fun aListStartsInsideTheRoundScreen() {
        val name = "Triceps Pushdown (Cable)"
        val workout = resting().let { w ->
            w.copy(rest = null, exercise = name, exercises = w.exercises.map { it.copy(name = name) })
        }
        var page by mutableStateOf(0)
        compose.setContent {
            HeartTheme {
                AppScaffold {
                    when (page) {
                        0 -> WorkoutScreen(workout, reachable = true, send = {})
                        else -> WorkoutList(workout, reachable = true, unsynced = emptySet(), send = {})
                    }
                }
            }
        }
        listOf(0, 1).forEach {
            page = it
            compose.waitForIdle()
            assertClearOfTheEdge(compose.onAllNodesWithText(name)[0].fetchSemanticsNode().boundsInRoot)
        }
    }

    /// A set of time or distance was a number, a tick and nothing between
    /// them (#825): it reads what the phone worded, or a dash with nothing in
    /// it yet.
    @Test
    fun aSetOfTimeAndDistanceReadsItsValues() {
        val workout = resting().copy(rest = null)
        compose.setContent {
            HeartTheme {
                AppScaffold {
                    WorkoutList(workout, reachable = true, unsynced = emptySet(), send = {})
                }
            }
        }
        compose.waitForIdle()
        val list = compose.onNode(page)
        list.performScrollToNode(hasText("2.5 km · 12:00"))
        compose.onNodeWithText("2.5 km · 12:00").assertIsDisplayed()
        list.performScrollToNode(hasText(NOTHING_YET))
        compose.onNodeWithText(NOTHING_YET).assertIsDisplayed()
    }

    /// A carry with no distance yet up next: a set the phone would not tick.
    private fun refused() = fixture("workout_refused.json") as PhoneState.Workout

    /// A set the phone would not tick (#839): no Done to be refused, no load
    /// nothing could send, and where the set is entered.
    @Test
    fun aSetThePhoneWouldRefuseOffersNoDone() {
        show(refused())
        compose.onNode(page).performScrollToNode(hasText("Enter this set on your phone"))
        compose.onNodeWithText("Enter this set on your phone").assertIsDisplayed()
        compose.onNodeWithText("Farmer's Walk").assertExists()
        assertTrue(compose.onAllNodesWithText("Done").fetchSemanticsNodes().isEmpty())
        assertTrue("a load with no way to send it", compose.onAllNodesWithText("40").fetchSemanticsNodes().isEmpty())
    }

    /// Out of reach nothing can be entered on the phone, and a page with no
    /// Done would hold the sets after it: the watch carries on at one it can log.
    @Test
    fun outOfReachTheWatchStepsPastASetItCannotLog() {
        show(refused(), reachable = false)
        compose.onNode(page).performScrollToNode(hasText("Done"))
        compose.onNodeWithText("Bench Press (Barbell)").assertExists()
        assertTrue(compose.onAllNodesWithText("Enter this set on your phone").fetchSemanticsNodes().isEmpty())
        compose.onNodeWithText("Done").performClick()
        assertEquals("b3", (sent.single() as Command.Complete).setId)
    }

    /// The same set opened from the list: its editor has nothing to send either.
    @Test
    fun theEditorOfASetThePhoneWouldRefuseSaysWhereItIsEntered() {
        val workout = resting().copy(rest = null)
        compose.setContent {
            HeartTheme {
                AppScaffold {
                    WorkoutList(workout, reachable = true, unsynced = emptySet(), send = { sent += it })
                }
            }
        }
        compose.waitForIdle()
        compose.onNode(page).performScrollToNode(hasText(NOTHING_YET))
        compose.onNodeWithText(NOTHING_YET).performClick()
        compose.waitForIdle()
        compose.onNodeWithText("Enter this set on your phone").assertIsDisplayed()
        assertTrue(compose.onAllNodesWithText("Done").fetchSemanticsNodes().isEmpty())
        assertTrue(sent.isEmpty())
    }

    /// Wrist down nothing scrolls, so what the page leads with has to be on it
    /// whole: resting, with a name over two lines, the set's values were cut by
    /// the foot of a small round screen, under the pager's dots (#502).
    @Test
    fun wristDownAtRestTheSetIsWholeOnTheScreen() {
        compose.setContent {
            HeartTheme {
                CompositionLocalProvider(LocalDimmed provides true, LocalAmbientTick provides System.currentTimeMillis()) {
                    PhoneStateScreen(resting(), reachable = true, send = {})
                }
            }
        }
        compose.waitForIdle()
        compose.onNodeWithText("Rest").assertIsDisplayed()
        // a line as wide as the list, so its corners say nothing: its foot does,
        // clear of the last tenth of the screen, where the circle closes
        val height = compose.onRoot().fetchSemanticsNode().size.height
        val values = compose.onNodeWithText("62.5 kg × 5").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        assertTrue("$values runs into the foot of a screen $height tall", values.bottom <= height * 0.9f)
    }

    private fun assertClearOfTheEdge(bounds: Rect) {
        val radius = compose.onRoot().fetchSemanticsNode().size.width / 2f
        // the time has the top of the screen, about a tenth of it
        assertTrue("$bounds runs under the time", bounds.top >= radius * 2 * 0.13f)
        listOf(bounds.topLeft, bounds.topRight, bounds.bottomLeft, bounds.bottomRight).forEach { corner ->
            val distance = (corner - Offset(radius, radius)).getDistance()
            assertTrue("$bounds runs past the round edge, $distance from the centre of $radius", distance <= radius)
        }
    }

    @Test
    fun noWorkoutPointsAtThePhone() {
        show(fixture("idle.json"))
        compose.onNodeWithText("Start a workout on your phone").assertIsDisplayed()
    }
}
