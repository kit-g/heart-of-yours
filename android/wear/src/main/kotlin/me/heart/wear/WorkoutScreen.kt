package me.heart.wear

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.produceState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.wear.compose.foundation.lazy.TransformingLazyColumn
import androidx.wear.compose.foundation.lazy.TransformingLazyColumnScope
import androidx.wear.compose.foundation.lazy.rememberTransformingLazyColumnState
import androidx.wear.compose.foundation.pager.HorizontalPager
import androidx.wear.compose.foundation.pager.rememberPagerState
import androidx.wear.compose.material3.AnimatedPage
import androidx.wear.compose.material3.HorizontalPageIndicator
import androidx.wear.compose.material3.HorizontalPagerScaffold
import androidx.wear.compose.material3.Icon
import androidx.wear.compose.material3.LinearProgressIndicator
import androidx.wear.compose.material3.MaterialTheme
import androidx.wear.compose.material3.ProgressIndicatorDefaults
import androidx.wear.compose.material3.ScreenScaffold
import androidx.wear.compose.material3.Text
import androidx.wear.compose.material3.lazy.TransformationSpec
import androidx.wear.compose.material3.lazy.rememberTransformationSpec
import androidx.wear.compose.ui.tooling.preview.WearPreviewDevices
import kotlinx.coroutines.delay
import android.text.format.DateFormat
import java.text.DecimalFormat
import java.util.Date
import kotlin.math.roundToInt

/// The workout in progress, as the phone summarised it (#459), in two pages.
/// The first is the set up next, read top to bottom in the order it is used —
/// the exercise and which set, its values, last time's — and at the foot where
/// the workout stands. While a rest runs its countdown leads the page; paused,
/// that leads. The second, a swipe away (#464), is the whole workout, for
/// going back to a set already done.
///
/// The clocks are instants, never counts: the countdown and the elapsed time
/// tick here, and the phone only speaks when something changes — the same
/// contract as the Apple Watch's page (ios/Watch/WorkoutView.swift).
///
/// The controls (#460) are there only while the phone can hear them; a
/// command is applied here at once, and the phone's answer replaces it.
@Composable
fun WorkoutScreen(
    workout: PhoneState.Workout,
    reachable: Boolean,
    send: (Command) -> Unit,
    waiting: Boolean = false,
    unsynced: Set<String> = emptySet(),
) {
    // absent from a phone that predates it, rather than an empty page
    if (workout.exercises.isEmpty()) return UpNextPage(workout, reachable, waiting, send)
    val pages = rememberPagerState { 2 }
    // wrist down: back to the set up next, which is what is worth a glance
    val dimmed = LocalDimmed.current
    LaunchedEffect(dimmed) {
        if (dimmed) pages.scrollToPage(0)
    }
    HorizontalPagerScaffold(
        pages,
        // wrist down there is one page and nothing to swipe, and the dots sat
        // over the set's values at the foot of a small round screen (#502)
        pageIndicator = when (dimmed) {
            true -> null
            false -> { { HorizontalPageIndicator(pages) } }
        },
    ) {
        HorizontalPager(pages) { page ->
            AnimatedPage(page, pages) {
                when (page) {
                    0 -> UpNextPage(workout, reachable, waiting, send)
                    else -> WorkoutList(workout, reachable, unsynced, send)
                }
            }
        }
    }
}

/// The first page: the set up next, and everything about the moment.
@Composable
private fun UpNextPage(phone: PhoneState.Workout, reachable: Boolean, waiting: Boolean, send: (Command) -> Unit) {
    // out of reach, past a set only the phone could fill in (#839)
    val workout = if (reachable) phone else remember(phone) { phone.pastUnloggable() }
    val accent = Color(workout.accent)
    // wrist down (#462): once a minute, when the system says, and no controls
    val dimmed = LocalDimmed.current
    val ticking by ticking()
    val now = if (dimmed) LocalAmbientTick.current else ticking
    // the stopwatch on a hold (#484): which set, and since when. Here, not in the
    // controls, which a lowered wrist takes away mid-hold
    var hold by rememberSaveable { mutableStateOf<Pair<String, Long>?>(null) }
    val list = rememberTransformingLazyColumnState()
    // back to the top, which is what is worth a glance: with the wrist down,
    // and when the moment moves on — a new set up next, a rest begun
    LaunchedEffect(dimmed, workout.set?.setId, workout.rest?.start) {
        list.scrollToItem(0)
    }

    val spec = rememberTransformationSpec()
    val set = workout.set
    // what the crown has made of the set, held here for the same reason as the
    // hold, and because the dialog it opens lives outside the list
    val draft = remember(set) { set?.let(::SetDraft) }
    // out of reach too (#465): what is done here queues, and reaches the
    // phone when it is back
    val controls = workout.controls?.takeIf { !dimmed }
    val reading by Measuring.now.collectAsStateWithLifecycle()
    val measured = reading?.takeIf { it.workoutId == workout.workoutId }

    ScreenScaffold(scrollState = list) { padding ->
        TransformingLazyColumn(
            state = list,
            contentPadding = listPadding(padding),
            modifier = Modifier.fillMaxWidth(),
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            // paused (#134), that leads, with the way back: nothing else on
            // the page moves until the clock does
            if (workout.pausedAt != null) {
                workout.controls?.let { copy ->
                    item {
                        Text(
                            copy.paused,
                            style = MaterialTheme.typography.titleMedium,
                            color = accent,
                            textAlign = TextAlign.Center,
                            modifier = line(spec),
                        )
                    }
                }
                controls?.let { item { ResumeButton(workout.workoutId, it, accent, send, spec) } }
            }
            workout.rest?.let { rest ->
                item { Rest(rest, now, accent, line(spec)) }
                if (controls != null && now < rest.end) {
                    item { RestControls(workout.workoutId, controls, send, line(spec)) }
                }
            }
            if (workout.exercise.isNotEmpty()) {
                item { ExerciseHeader(workout.exercise, accent, spec, large = true) }
            }
            set?.position?.let { position ->
                item { Muted(position, line(spec)) }
            }
            when {
                controls != null && set != null && draft != null -> setControls(
                    workout.workoutId,
                    set,
                    draft,
                    controls,
                    accent,
                    send,
                    spec,
                    timed = workout.exercises.firstOrNull { it.id == set.exerciseId }?.timed == true,
                    tickable = workout.exercises.flatMap { it.sets }.firstOrNull { it.id == set.setId }?.tickable != false,
                    reachable = reachable,
                    holding = hold?.takeIf { it.first == set.setId }?.second,
                    onHold = { since -> hold = since?.let { set.setId to it } },
                    now = now,
                )
                // every set ticked: the one thing left to do
                controls != null -> item { FinishControl(workout.workoutId, controls, accent, send, spec) }
                set != null -> {
                    values(set)?.let { values ->
                        item {
                            Text(
                                values,
                                style = MaterialTheme.typography.displaySmall,
                                textAlign = TextAlign.Center,
                                modifier = line(spec),
                            )
                        }
                    }
                    set.last?.let { last -> item { Muted(last.line, line(spec)) } }
                }
            }
            // the phone away, or back and still being handed what it missed
            controls?.let { copy ->
                when {
                    !reachable -> item { Away(copy.unreachable, line(spec)) }
                    waiting -> item { Away(copy.sending.ifEmpty { copy.unreachable }, line(spec)) }
                }
            }
            footer(workout, now, measured, controls, send, spec)
        }
    }

    if (set != null && draft != null && controls != null) {
        SetValueDialog(set, draft, controls, accent)
    }
}

/// The rest countdown, and what it says once it has run out. The phone's next
/// state would take the rest away anyway; this covers the wait for it.
@Composable
private fun Rest(rest: PhoneState.Workout.Rest, now: Long, accent: Color, modifier: Modifier) {
    if (now >= rest.end) {
        Text(
            rest.over,
            style = MaterialTheme.typography.titleMedium,
            color = accent,
            textAlign = TextAlign.Center,
            modifier = modifier,
        )
        return
    }
    // dimmed, a countdown would be wrong between the minute's redraws: when
    // the rest ends is true all minute long
    if (LocalDimmed.current) {
        // centred: the page's top is where a round screen is narrowest, and a
        // label at either end meets its edge. One line, so the set's values
        // below stay on a small screen that cannot be scrolled (#502)
        Row(
            modifier,
            horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Muted(rest.label, Modifier.weight(1f, fill = false))
            Text(timeOfDay(rest.end), style = MaterialTheme.typography.titleMedium, maxLines = 1)
        }
        return
    }
    val left = rest.end - now
    Column(
        modifier
            // it leads the page, where a round screen is narrowest
            .padding(horizontal = 20.dp)
            .clearAndSetSemantics { contentDescription = "${rest.label} ${clock(left, up = false)}" },
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Row(
            Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Muted(rest.label)
            Text(clock(left, up = false), style = MaterialTheme.typography.numeralSmall)
        }
        LinearProgressIndicator(
            progress = { (left.toFloat() / (rest.end - rest.start)).coerceIn(0f, 1f) },
            colors = ProgressIndicatorDefaults.colors(indicatorColor = accent),
        )
    }
}

/// Where the workout stands: its name, and how long it has run — or where it
/// stood when it was paused. What the watch measures (#461), while it measures
/// this workout: heart rate and energy, labelled in the phone's words. What
/// reaches Health Connect, and only with the user's say, is [Readings]'s
/// business, never this page's.
private fun TransformingLazyColumnScope.footer(
    workout: PhoneState.Workout,
    now: Long,
    measured: Measuring.Reading?,
    controls: PhoneState.Workout.Controls?,
    send: (Command) -> Unit,
    spec: TransformationSpec,
) {
    val until = workout.pausedAt?.takeIf { it >= workout.clock } ?: now
    item {
        Row(
            line(spec).padding(top = 8.dp, start = 12.dp, end = 12.dp),
            horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally),
        ) {
            Muted(workout.title, Modifier.weight(1f, fill = false))
            Muted(
                when (LocalDimmed.current) {
                    true -> minutes(until - workout.clock)
                    false -> clock(until - workout.clock, up = true)
                },
            )
        }
    }
    val copy = workout.controls
    if (measured != null && copy != null) {
        item {
            Row(line(spec), horizontalArrangement = Arrangement.spacedBy(10.dp, Alignment.CenterHorizontally)) {
                measured.heartRate?.let { bpm ->
                    val text = "${bpm.roundToInt()} ${copy.bpm}"
                    Muted(text, Modifier.semantics(mergeDescendants = true) { contentDescription = "${copy.heartRate} $text" })
                }
                measured.energy?.let { kcal ->
                    val text = "${kcal.roundToInt()} ${copy.kcal}"
                    Muted(text, Modifier.semantics(mergeDescendants = true) { contentDescription = "${copy.energy} $text" })
                }
            }
        }
    }
    // pausing is the phone's opt-in (#134): off, no control
    if (workout.pausable && workout.pausedAt == null && controls != null) {
        item {
            Box(line(spec), contentAlignment = Alignment.Center) {
                PauseButton(workout.workoutId, controls, send)
            }
        }
    }
}

/// The phone out of reach, or catching up: one line, with a phone.
@Composable
private fun Away(text: String, modifier: Modifier) {
    Row(
        modifier.padding(horizontal = 12.dp),
        horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(
            painterResource(R.drawable.ic_phone),
            contentDescription = null,
            tint = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.size(14.dp),
        )
        Text(
            text,
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            textAlign = TextAlign.Center,
        )
    }
}

@Composable
private fun Muted(text: String, modifier: Modifier = Modifier) {
    Text(
        text,
        modifier = modifier,
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        maxLines = 1,
        overflow = TextOverflow.Ellipsis,
        textAlign = TextAlign.Center,
    )
}

/// The clock, read once a second, on the second.
@Composable
private fun ticking() = produceState(System.currentTimeMillis()) {
    while (true) {
        value = System.currentTimeMillis()
        delay(1000 - value % 1000)
    }
}

/// When [millis] falls, as the watch tells the time: "12:41", or "12:41 PM".
@Composable
private fun timeOfDay(millis: Long): String {
    val context = LocalContext.current
    return DateFormat.getTimeFormat(context).format(Date(millis))
}

/// "0:12", "1:05": an elapsed clock to the minute, for the dimmed page.
internal fun minutes(millis: Long): String {
    val minutes = (millis / 60_000).coerceAtLeast(0)
    return "%d:%02d".format(minutes / 60, minutes % 60)
}

/// "60 kg × 5", "× 12", "60 kg": the set's values as the phone shows them,
/// null for a set that counts neither.
internal fun values(set: PhoneState.Workout.UpNext): String? {
    val weight = set.weight?.let { listOfNotNull(number(it), set.unit).joinToString(" ") }
    return when {
        weight != null && set.reps != null -> "$weight × ${set.reps}"
        weight != null -> weight
        set.reps != null -> "× ${set.reps}"
        else -> null
    }
}

/// A weight as the phone writes one: no trailing zeros, the locale's decimal mark.
internal fun number(value: Double): String = DecimalFormat("#.##").format(value)

/// "1:05", or "1:02:03" past the hour. The countdown rounds up, so it reads
/// 0:01 in its last second rather than 0:00.
internal fun clock(millis: Long, up: Boolean): String {
    val seconds = when (up) {
        true -> millis / 1000
        false -> (millis + 999) / 1000
    }.coerceAtLeast(0)
    val (h, m, s) = Triple(seconds / 3600, seconds / 60 % 60, seconds % 60)
    return when (h) {
        0L -> "%d:%02d".format(m, s)
        else -> "%d:%02d:%02d".format(h, m, s)
    }
}

@WearPreviewDevices
@Composable
private fun WorkoutPreview() {
    val now = System.currentTimeMillis()
    HeartTheme {
        WorkoutScreen(
            reachable = false,
            send = {},
            workout = PhoneState.Workout(
                workoutId = "w",
                startedAt = now - 754_000,
                title = "Push day",
                exercise = "Bench Press (Barbell)",
                next = "Next: 60 kg × 5",
                rest = PhoneState.Workout.Rest(now - 30_000, now + 60_000, "Rest", "Rest's up"),
                accent = 0xFFD4F547.toInt(),
                set = PhoneState.Workout.UpNext("e", "s", 60.0, 5, "kg", 2.5, PhoneState.Workout.Earlier("Thu: 57.5 kg × 5", 57.5, 5), "Set 2 of 3"),
                exercises = emptyList(),
                controls = null,
                activity = null,
                clockStart = null,
                pausedAt = null,
                pausable = false,
                pauses = emptyList(),
            ),
        )
    }
}
