import SwiftUI

/// The workout in progress, as the phone summarised it (#182), in two pages.
///
/// The first is the set up next: which set beside the clock, the exercise, its
/// values and last time's, and the tick (#183) in the bottom toolbar, on screen
/// at every watch size and text size without a scroll (#492); below, where the
/// workout stands. While a rest runs, its countdown leads the page. The second, a swipe
/// away, is the whole workout, for going back to a set already done: new
/// values, or the tick taken off. Adding sets or exercises stays the phone's.
///
/// The clocks are instants, never counts: the countdown and the elapsed time
/// tick here, natively, and the phone only speaks when something changes — the
/// same contract as the lock screen's Live Activity (#133).
struct WorkoutView: View {
    let workout: WatchState.Workout

    /// Wrist down, screen dimmed (#185) — only reachable while a workout
    /// session keeps the app frontmost. Back to the set up next, which is
    /// what is worth a glance.
    @Environment(\.isLuminanceReduced) private var dimmed
    @State private var page = Page.upNext

    private enum Page { case upNext, workout }

    var body: some View {
        TabView(selection: $page) {
            UpNextPage(workout: workout)
                .tag(Page.upNext)
            // absent from a phone that predates it, rather than an empty page
            if !workout.exercises.isEmpty {
                WorkoutList(workout: workout)
                    .tag(Page.workout)
            }
        }
        .tabViewStyle(.page)
        .onChange(of: dimmed) { _, dimmed in
            if dimmed { page = .upNext }
        }
    }
}

/// The first page: the set up next, and everything about the moment.
struct UpNextPage: View {
    /// As the phone last had it, with what was done here since.
    private let given: WatchState.Workout
    @EnvironmentObject private var phone: PhoneSession

    init(workout: WatchState.Workout) {
        given = workout
    }

    /// Out of reach, past a set only the phone could fill in (#839).
    private var workout: WatchState.Workout {
        phone.reachable ? given : given.pastUnloggable()
    }
    @EnvironmentObject private var session: WorkoutSession

    /// The controls go while dimmed, since nothing can be tapped until the
    /// wrist comes up, and the rest dims.
    @Environment(\.isLuminanceReduced) private var dimmed

    /// The stopwatch on a hold (#484). Here, not in the controls, which a
    /// lowered wrist takes away mid-hold.
    @State private var hold: SetControls.Hold?

    /// How tall the bottom toolbar's button is: watchOS floats it over the
    /// scroll view without making room, and the foot — pause, the clock, the
    /// vitals — sat under Done with no way to scroll it out.
    @State private var bar: CGFloat = 0

    var body: some View {
        // for the bottom toolbar, where the page's one action sits (#492)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    // paused (#134), that leads, with the way back: nothing else
                    // on the page moves until the clock does
                    if workout.pausedAt != nil, let controls = workout.controls {
                        PausedView(workoutId: workout.workoutId, controls: controls, accent: workout.accent, dimmed: dimmed)
                        Divider()
                            .padding(.vertical, 6)
                    }

                    // resting, the countdown leads: it is what a lowered wrist
                    // comes up to check, and below the set it sat off-screen on
                    // every watch size. The rest over, the page is as before
                    if let rest = workout.rest {
                        RestView(rest: rest, accent: workout.accent)
                        if let controls = workout.controls, !dimmed {
                            RestControls(workoutId: workout.workoutId, controls: controls)
                        }
                        Divider()
                            .padding(.vertical, 6)
                    }

                    heading

                    if let controls = workout.controls, !dimmed {
                        // out of reach too (#206): what is done here queues, and
                        // reaches the phone when it is back
                        if let set = workout.set {
                            SetControls(
                                workoutId: workout.workoutId, set: set, controls: controls, accent: workout.accent,
                                timed: workout.exercises.first { $0.id == set.exerciseId }?.timed ?? false,
                                tickable: workout.exercises.lazy.flatMap(\.sets).first { $0.id == set.setId }?.tickable ?? true,
                                reachable: phone.reachable,
                                hold: $hold, bar: $bar
                            )
                        }
                        // the phone away, or back and still being handed what it missed
                        switch (phone.reachable, phone.waiting) {
                        case (false, _):
                            Label(controls.unreachable, systemImage: "iphone.slash")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .padding(.top, 2)
                        case (true, true):
                            Label(controls.sending.isEmpty ? controls.unreachable : controls.sending,
                                  systemImage: "iphone.radiowaves.left.and.right")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .padding(.top, 2)
                        case (true, false):
                            EmptyView()
                        }
                    }

                    footer
                        .padding(.top, 8)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // the system's margins, which the bottom toolbar's button keeps:
                // without them the page ran edge to edge and Done sat inset,
                // skewed against everything above it
                .scenePadding(.horizontal)
                .opacity(dimmed ? 0.6 : 1)
            }
            .contentMargins(.bottom, bar, for: .scrollContent)
            // which set, beside the clock: the line the page had spent on it
            // goes to the values and Done (#492)
            .navigationTitle(workout.set?.position ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // every set ticked: the one thing left to do
                if workout.set == nil, let controls = workout.controls, !dimmed {
                    ToolbarItem(placement: .bottomBar) {
                        FinishControl(workoutId: workout.workoutId, controls: controls, accent: workout.accent)
                            .measuresBar($bar)
                    }
                }
            }
        }
    }

    /// The exercise: two lines, shrinking before it truncates, so a long name
    /// leaves the values their room.
    @ViewBuilder
    private var heading: some View {
        if !workout.exercise.isEmpty {
            Text(workout.exercise)
                .font(.headline)
                .foregroundStyle(workout.accent)
                .lineLimit(2)
                .minimumScaleFactor(0.6)
        }
    }

    /// Where the workout stands: its name, how long it has run, and what the
    /// session measures.
    private var footer: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .center) {
                Text(workout.title)
                    .lineLimit(1)
                Spacer(minLength: 4)
                // pausing is the phone's opt-in (#134): off, no control
                if workout.pausable, workout.pausedAt == nil, let controls = workout.controls, !dimmed {
                    Button {
                        phone.send(.pause(workoutId: workout.workoutId))
                    } label: {
                        Image(systemName: "pause.fill")
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.circle)
                    .controlSize(.mini)
                    .accessibilityLabel(controls.pause)
                }
                ElapsedClock(workout: workout)
            }
            .font(.footnote)
            .foregroundStyle(.secondary)

            if let controls = workout.controls, session.workoutId == workout.workoutId {
                Vitals(heartRate: session.heartRate, energy: session.energy, controls: controls)
            }
        }
    }
}

/// How long the workout has run, ticking by itself — or standing where it was
/// paused (#134).
struct ElapsedClock: View {
    let workout: WatchState.Workout

    var body: some View {
        if let pausedAt = workout.pausedAt, workout.clock <= pausedAt {
            Text(timerInterval: workout.clock...Date.distantFuture, pauseTime: pausedAt, countsDown: false)
                .monospacedDigit()
                .accessibilityLabel(workout.controls?.paused ?? "")
                .accessibilityValue(
                    Text(timerInterval: workout.clock...Date.distantFuture, pauseTime: pausedAt, countsDown: false)
                )
        } else {
            Text(workout.clock, style: .timer)
                .monospacedDigit()
        }
    }
}

/// The workout is paused (#134): saying so, and the way back.
struct PausedView: View {
    let workoutId: String
    let controls: WatchState.Workout.Controls
    let accent: Color
    let dimmed: Bool
    @EnvironmentObject private var phone: PhoneSession

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(controls.paused, systemImage: "pause.fill")
                .font(.headline)
                .foregroundStyle(accent)
            if !dimmed {
                Button {
                    phone.send(.resume(workoutId: workoutId))
                } label: {
                    Label(controls.resume, systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(accent)
                .frame(maxWidth: .infinity)
            }
        }
    }
}

/// The second page: every set of the workout, done or not. A set is a way in
/// to its editor while the phone can hear; out of reach it is only a line.
struct WorkoutList: View {
    let workout: WatchState.Workout
    @EnvironmentObject private var phone: PhoneSession
    @State private var editing: Editing?

    private struct Editing: Identifiable {
        let exercise: WatchState.Workout.Exercise
        let row: WatchState.Workout.Exercise.Row
        var id: String { row.id }
    }

    var body: some View {
        List {
            ForEach(workout.exercises) { exercise in
                Section {
                    ForEach(Array(exercise.sets.enumerated()), id: \.element.id) { index, row in
                        // nothing to open: an open set the phone would not
                        // tick, whose stopwatch is on the first page (#839)
                        if let controls = workout.controls, row.done || row.tickable || !exercise.timed {
                            Button {
                                editing = .init(exercise: exercise, row: row)
                            } label: {
                                line(index, row, of: exercise, controls: controls)
                            }
                        } else {
                            line(index, row, of: exercise, controls: workout.controls)
                        }
                    }
                } header: {
                    Text(exercise.name)
                        .textCase(nil)
                        .foregroundStyle(workout.accent)
                        .lineLimit(2)
                }
            }
        }
        .sheet(item: $editing) { editing in
            if let controls = workout.controls {
                SetEditor(
                    workoutId: workout.workoutId,
                    exercise: editing.exercise,
                    row: editing.row,
                    controls: controls,
                    accent: workout.accent
                )
            }
        }
        // the set changed under the editor — ticked or edited on the phone —
        // and what it would save is no longer what the user saw
        .onChange(of: workout.exercises) {
            editing = nil
        }
    }

    private func line(
        _ index: Int,
        _ row: WatchState.Workout.Exercise.Row,
        of exercise: WatchState.Workout.Exercise,
        controls: WatchState.Workout.Controls?
    ) -> some View {
        // the phone's set column: W, 1, 2, F (#236)
        let mark = row.mark.isEmpty ? "\(index + 1)" : row.mark
        return HStack(spacing: 8) {
            Text(mark)
                .font(.footnote.monospacedDigit())
                .foregroundStyle(row.id == workout.set?.setId ? workout.accent : .secondary)
                .frame(minWidth: 14, alignment: .leading)
                .accessibilityLabel(row.type ?? mark)
            let values = WorkoutView.values(of: row, in: exercise, reps: controls?.reps ?? "")
            Text(values)
                .font(.body.monospacedDigit())
                .foregroundStyle(row.done ? .primary : .secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                // a dash is for the eye: a set with nothing in it has nothing to say
                .accessibilityHidden(values == WorkoutView.nothingYet)
            Spacer(minLength: 4)
            // on the watch, not yet on the phone (#206)
            if phone.unsynced.contains(row.id) {
                Image(systemName: "iphone.slash")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(controls?.unreachable ?? "")
            }
            if row.done {
                Image(systemName: "checkmark")
                    .foregroundStyle(workout.accent)
                    .accessibilityLabel(controls?.done ?? "")
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A set gone back to from the workout page. Done, it can take new values or
/// lose its tick; not done yet, it can be done from here, as the set up next
/// would be. Every button sends and closes: the list shows what the phone
/// makes of it.
struct SetEditor: View {
    let workoutId: String
    let exercise: WatchState.Workout.Exercise
    let row: WatchState.Workout.Exercise.Row
    let controls: WatchState.Workout.Controls
    let accent: Color
    @EnvironmentObject private var phone: PhoneSession
    @Environment(\.dismiss) private var dismiss

    @State private var weight: Double = 0
    @State private var reps: Double = 0
    @State private var field: ValueField?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    Text(exercise.name)
                        .font(.headline)
                        .foregroundStyle(accent)
                        .lineLimit(2)

                    // values go with Save or Done: with neither, a pill
                    // would take a load nothing can send (#839)
                    if row.done || row.tickable, exercise.weighted || exercise.counted {
                        HStack(spacing: 6) {
                            if exercise.weighted, let unit = exercise.unit {
                                ValuePill(value: weight, unit: unit, accent: accent) { field = .weight }
                            }
                            if exercise.counted {
                                ValuePill(value: reps, unit: controls.reps, accent: accent, counted: true) { field = .reps }
                            }
                        }
                    }

                    if row.done {
                        Button {
                            if changed {
                                phone.send(.edit(workoutId: workoutId, setId: row.id, weight: sentWeight, reps: sentReps))
                            }
                            dismiss()
                        } label: {
                            Text(controls.save)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(accent)
                        .frame(maxWidth: .infinity)
                        .disabled(exercise.counted && reps < 1)

                        Button(role: .destructive) {
                            phone.send(.untick(workoutId: workoutId, setId: row.id))
                            dismiss()
                        } label: {
                            Text(controls.notDone)
                                .frame(maxWidth: .infinity)
                        }
                        .frame(maxWidth: .infinity)
                    } else if row.tickable {
                        Button {
                            phone.send(.complete(workoutId: workoutId, setId: row.id, weight: sentWeight, reps: sentReps))
                            dismiss()
                        } label: {
                            Text(controls.done)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(accent)
                        .frame(maxWidth: .infinity)
                        .disabled(exercise.counted && reps < 1)
                    } else if SetOffer.entersOnPhone(tickable: row.tickable, timed: exercise.timed, line: controls.enterOnPhone) {
                        // the phone would refuse the tick (#839): say where the
                        // set is filled in. A timed one is the stopwatch's, on
                        // the first page
                        Label(controls.enterOnPhone, systemImage: "iphone")
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationDestination(item: $field) { field in
                switch field {
                case .weight:
                    ValueEditor(
                        value: $weight, step: exercise.step, unit: exercise.unit ?? "", accent: accent,
                        offers: [row.last, row.before].compactMap { $0?.offer(.weight) }
                    )
                case .reps:
                    ValueEditor(
                        value: $reps, step: 1, unit: controls.reps, accent: accent,
                        offers: [row.last, row.before].compactMap { $0?.offer(.reps) }
                    )
                }
            }
        }
        .task {
            weight = row.weight ?? 0
            reps = Double(row.reps ?? 0)
        }
    }

    /// Only what the set takes: a reps-only set sends no weight.
    private var sentWeight: Double? { exercise.weighted ? weight : nil }
    private var sentReps: Int? { exercise.counted ? Int(reps) : nil }

    private var changed: Bool {
        sentWeight != row.weight || sentReps != row.reps
    }
}

/// What the watch's workout session measures (#184), as it measures it. Only
/// while Heart's own session runs — absent before the first reading, and for a
/// user who declined Health access, so it never shows a dash for "unknown".
struct Vitals: View {
    let heartRate: Double?
    let energy: Double?
    let controls: WatchState.Workout.Controls

    var body: some View {
        HStack(spacing: 10) {
            if let heartRate {
                HStack(spacing: 3) {
                    Image(systemName: "heart.fill")
                        .foregroundStyle(.red)
                    Text("\(Int(heartRate.rounded())) \(controls.bpm)")
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(controls.heartRate)
                .accessibilityValue("\(Int(heartRate.rounded())) \(controls.bpm)")
            }
            if let energy {
                HStack(spacing: 3) {
                    Image(systemName: "flame.fill")
                        .foregroundStyle(.orange)
                    Text("\(Int(energy.rounded())) \(controls.kcal)")
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(controls.energy)
                .accessibilityValue("\(Int(energy.rounded())) \(controls.kcal)")
            }
        }
        .font(.footnote.monospacedDigit())
    }
}

/// The rest countdown, and what it says once it has run out. The phone's next
/// update would take the rest away anyway; this covers the wait for it.
struct RestView: View {
    let rest: WatchState.Workout.Rest
    let accent: Color

    /// Flipped once, when the window closes — not a tick: the countdown
    /// itself is drawn by the system.
    @State private var over = false

    var body: some View {
        Group {
            if !over {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(rest.label)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Text(timerInterval: rest.window, countsDown: true)
                            .font(.system(.title2, design: .rounded).monospacedDigit())
                            .multilineTextAlignment(.trailing)
                    }
                    ProgressView(timerInterval: rest.window, countsDown: true) {
                        EmptyView()
                    } currentValueLabel: {
                        EmptyView()
                    }
                    .tint(accent)
                    .accessibilityHidden(true)
                }
                .accessibilityElement(children: .combine)
            } else {
                Text(rest.over)
                    .font(.headline)
                    .foregroundStyle(accent)
            }
        }
        // restarted whenever the window moves — an adjusted rest reopens it
        .task(id: rest.window) {
            let remaining = rest.window.upperBound.timeIntervalSinceNow
            over = remaining <= 0
            guard remaining > 0 else { return }
            try? await Task.sleep(for: .seconds(remaining))
            if !Task.isCancelled { over = true }
        }
    }
}

/// Shorter, longer, or over: the three things the phone's countdown offers.
struct RestControls: View {
    let workoutId: String
    let controls: WatchState.Workout.Controls
    @EnvironmentObject private var phone: PhoneSession

    var body: some View {
        // one row, so the set's Done beneath never covers any of it; Skip is
        // its glyph, named for VoiceOver, since "Пропустить" or "Passer" leaves
        // a 40 mm screen no room for three words to a row (#502)
        HStack(spacing: 4) {
            Button(controls.subtract) { phone.send(.adjustRest(workoutId: workoutId, seconds: -10)) }
            Button(controls.add) { phone.send(.adjustRest(workoutId: workoutId, seconds: 10)) }
            Button {
                phone.send(.skipRest(workoutId: workoutId))
            } label: {
                Image(systemName: "forward.end.fill")
            }
            .accessibilityLabel(controls.skip)
        }
        .font(.footnote)
        .buttonStyle(.bordered)
    }
}

/// The next set's values and its tick. The values start as the phone sent them
/// and the Digital Crown moves whichever one is focused; they only become the
/// set's when Done sends them. The watch moves on at once, and the phone's
/// answer — now, or once it is back in reach (#206) — is what stands.
struct SetControls: View {
    let workoutId: String
    let set: WatchState.Workout.UpNext
    let controls: WatchState.Workout.Controls
    let accent: Color
    /// Whether this set offers the stopwatch (#484).
    var timed = false
    /// Whether the phone would take a plain tick of this set (#839). A timed
    /// set it would not still offers its stopwatch, whose time is the value.
    var tickable = true
    /// Whether the phone can hear. Out of reach nothing is entered on it, and
    /// the line that says to is left out.
    var reachable = true
    @Binding var hold: Hold?
    /// The height of the button this puts in the bottom toolbar.
    @Binding var bar: CGFloat
    @EnvironmentObject private var phone: PhoneSession

    /// A stopwatch running on a set.
    struct Hold: Equatable {
        let setId: String
        let start: Date
    }

    /// Whether the bottom bar has a button: the stopwatch's, or a Done the
    /// phone would take.
    private var offersAction: Bool {
        holding != nil || SetOffer.logs(tickable: tickable, timed: timed)
    }

    /// When this set's stopwatch started, nil while it isn't running.
    private var holding: Date? {
        hold.flatMap { $0.setId == set.setId ? $0.start : nil }
    }

    @State private var weight: Double = 0
    @State private var reps: Double = 0
    /// The value open in the editor, if any.
    @State private var editing: ValueField?

    var body: some View {
        VStack(spacing: 2) {
            // values go with a tick or a stopwatch's time: with neither, a
            // pill would take a load nothing can send (#839)
            if SetOffer.logs(tickable: tickable, timed: timed), set.weight != nil || set.reps != nil {
                // where the row is too wide — 227.5 lbs on a 40mm, or the
                // largest text — tighter, then the count as "× 10", and never
                // a number into an ellipsis
                ViewThatFits(in: .horizontal) {
                    values(compact: false)
                    values(compact: true)
                    values(compact: true, times: true)
                }
            }

            if let last = set.last {
                Text(last.line)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            // the hold is on: Done logs what it took, as the phone's does (#171)
            if let holding {
                Text(holding, style: .timer)
                    .font(.title2.monospacedDigit())
                    .foregroundStyle(accent)
                Button(controls.cancel) { hold = nil }
                    .buttonStyle(.bordered)
            } else if timed, tickable {
                // with a stopwatch on offer, Done is the quiet way: ticked as prescribed
                Button(controls.done) { complete(seconds: nil) }
                    .buttonStyle(.bordered)
            } else if SetOffer.entersOnPhone(tickable: tickable, timed: timed, reachable: reachable, line: controls.enterOnPhone) {
                // no Done the phone would refuse: where the set is filled in
                Label(controls.enterOnPhone, systemImage: "iphone")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        // one column with Done, which the toolbar centres beneath
        .frame(maxWidth: .infinity)
        // where the thumb expects it, and on screen however long the page is:
        // logging the set is what the page is for (#492)
        .toolbar {
            // no item at all for a set with nothing to press (#839): an empty
            // one still draws its capsule
            if offersAction {
                ToolbarItem(placement: .bottomBar) {
                    Group {
                        switch (holding, timed) {
                        case let (start?, _):
                            primary(controls.done) {
                                complete(seconds: max(1, Int(Date().timeIntervalSince(start))))
                            }
                        case (nil, true):
                            primary(controls.start) {
                                hold = Hold(setId: set.setId, start: Date())
                            }
                        case (nil, false):
                            // absent, not dead: the phone ticks no set without
                            // its time or distance (#839)
                            if tickable {
                                primary(controls.done) { complete(seconds: nil) }
                                    // a counted set needs a count; the phone would refuse it anyway
                                    .disabled(set.reps != nil && reps < 1)
                            }
                        }
                    }
                    .measuresBar($bar)
                }
            }
        }
        // the button gone with the item, its room goes too
        .onChange(of: offersAction, initial: true) {
            if !offersAction { bar = 0 }
        }
        // a new set — or the same set sent again with new values — starts over
        .task(id: set) {
            weight = set.weight ?? 0
            reps = Double(set.reps ?? 0)
        }
        .sheet(item: $editing) { field in
            switch field {
            case .weight:
                ValueEditor(
                    value: $weight, step: set.step, unit: set.unit ?? "", accent: accent,
                    offers: [set.last, set.before].compactMap { $0?.offer(.weight) }
                )
            case .reps:
                ValueEditor(
                    value: $reps, step: 1, unit: controls.reps, accent: accent,
                    offers: [set.last, set.before].compactMap { $0?.offer(.reps) }
                )
            }
        }
    }

    private func primary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(accent)
    }

    private func complete(seconds: Int?) {
        hold = nil
        phone.send(.complete(
            workoutId: workoutId,
            setId: set.setId,
            // only what this set takes: a reps-only set sends no weight
            weight: set.weight.map { _ in weight },
            reps: set.reps.map { _ in Int(reps) },
            seconds: seconds
        ))
    }

    private func values(compact: Bool, times: Bool = false) -> some View {
        HStack(spacing: compact ? 4 : 6) {
            if set.weight != nil, let unit = set.unit {
                ValuePill(value: weight, unit: unit, accent: accent, compact: compact) { editing = .weight }
            }
            if set.reps != nil {
                ValuePill(value: reps, unit: controls.reps, accent: accent, counted: true, compact: compact, times: times) { editing = .reps }
            }
        }
    }
}

/// Which of a set's values is open in its editor.
enum ValueField: Hashable, Identifiable {
    case weight, reps
    var id: Self { self }
}

/// A value on a set, shown as it will be logged; tapping it opens the editor.
/// Not edited in place: in a scrolling view the crown would scroll the page as
/// often as it changed the number, and nothing on a two-inch screen can say
/// "now turn the crown".
///
/// A value, not a field (#492): the number and its unit on one line, on a light
/// tint that says it can be tapped, in a target the size of a fingertip rather
/// than of an input box. No weight yet — a bodyweight set, as a rule — is only
/// the unit and a plus, one tap from adding some.
struct ValuePill: View {
    let value: Double
    let unit: String
    let accent: Color
    /// A count, which zero does not leave unset: a set of no reps is asked for.
    var counted = false
    /// Tighter, for a narrow row.
    var compact = false
    /// A count as "× 10", without its word, for the narrowest row.
    var times = false
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(alignment: .firstTextBaseline, spacing: compact ? 2 : 3) {
                if times {
                    Text(verbatim: "×")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                number
                    .layoutPriority(1)
                if !times {
                    Text(unit)
                        .font(compact ? .caption2 : .footnote)
                        .foregroundStyle(.secondary)
                        // smaller rather than an ellipsis
                        .minimumScaleFactor(0.6)
                }
            }
            .lineLimit(1)
            .padding(.horizontal, compact ? 7 : 10)
            .padding(.vertical, 3)
            .background(accent.opacity(0.18), in: .capsule)
            // the HIG's comfortable target, around a smaller-looking value
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(unit)
        .accessibilityValue(WorkoutView.format(value))
    }

    @ViewBuilder
    private var number: some View {
        if value == 0 && !counted {
            Image(systemName: "plus")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(accent)
        } else {
            Text(WorkoutView.format(value))
                .font(.system(.title3, design: .rounded).weight(.semibold).monospacedDigit())
                // the last resort, when even the tighter row is too wide
                .minimumScaleFactor(0.7)
        }
    }
}

/// Finish, once every set is ticked, behind the phone's own question: it
/// cannot be undone from the wrist. The phone does the finishing — saves,
/// writes Health, shows the summary — and this goes idle when it has.
struct FinishControl: View {
    let workoutId: String
    let controls: WatchState.Workout.Controls
    let accent: Color
    @EnvironmentObject private var phone: PhoneSession
    @State private var confirming = false

    var body: some View {
        Button {
            confirming = true
        } label: {
            Text(controls.finish)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(accent)
        .frame(maxWidth: .infinity)
        .confirmationDialog(controls.finishTitle, isPresented: $confirming, titleVisibility: .visible) {
            Button(controls.finishConfirm) { phone.send(.finish(workoutId: workoutId)) }
            Button(controls.finishCancel, role: .cancel) {}
        }
    }
}

/// One value, full screen: − and + a step at a time, the Digital Crown for
/// bigger moves — focused from the start, with nothing else on screen to
/// scroll. The system's close button puts it away; the set's own Done is what
/// logs it.
struct ValueEditor: View {
    @Binding var value: Double
    let step: Double
    let unit: String
    let accent: Color
    /// Values this one held earlier, which a tap sets (#586): last session's,
    /// and the set before's — a range that starts the count at its floor is
    /// often far from where it ends.
    var offers: [Offer] = []
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 8) {
            Text(unit)
                .font(.footnote)
                .foregroundStyle(.secondary)
            HStack {
                Button { nudge(-1) } label: { Image(systemName: "minus") }
                    .accessibilityHidden(true)
                Text(WorkoutView.format(value))
                    .font(.system(size: 40, weight: .semibold, design: .rounded).monospacedDigit())
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                    .focusable()
                    .focused($focused)
                    .digitalCrownRotation(
                        $value,
                        from: 0,
                        through: 1000,
                        by: step,
                        sensitivity: .medium,
                        isContinuous: false,
                        isHapticFeedbackEnabled: true
                    )
                    // the buttons are hidden from VoiceOver: this is the control
                    .accessibilityLabel(unit)
                    .accessibilityValue(WorkoutView.format(value))
                    .accessibilityAdjustableAction { direction in
                        nudge(direction == .increment ? 1 : -1)
                    }
                Button { nudge(1) } label: { Image(systemName: "plus") }
                    .accessibilityHidden(true)
            }
            .buttonStyle(.bordered)
            .tint(accent)

            // one tap to an earlier value; already there, it is only said
            ForEach(offers, id: \.line) { offer in
                switch offer.value {
                case let earlier? where earlier != value:
                    Button { value = earlier } label: {
                        LastTimeLine(line: offer.line, accent: accent, offered: true)
                    }
                    .buttonStyle(.plain)
                default:
                    LastTimeLine(line: offer.line, accent: accent, offered: false)
                }
            }
        }
        .task { focused = true }
    }

    private func nudge(_ steps: Double) {
        value = max(0, value + steps * step)
    }
}

extension ValueEditor {
    /// An earlier value on offer: its line, and the value a tap sets — nil
    /// where that set had none, and the line is only said.
    struct Offer {
        let line: String
        let value: Double?
    }
}

extension WatchState.Workout.Earlier {
    /// This as the editor of one of its values offers it.
    func offer(_ field: ValueField) -> ValueEditor.Offer {
        switch field {
        case .weight: .init(line: line, value: weight)
        case .reps: .init(line: line, value: reps.map(Double.init))
        }
    }
}

/// An earlier value's line under a value (#586). Offered, a quiet outline says it
/// can be tapped — the bare line read as a caption, a filled button pulled the
/// eye off the number. Said, the same line in the same place without it, so
/// nothing moves when the value gets there.
private struct LastTimeLine: View {
    let line: String
    let accent: Color
    let offered: Bool

    var body: some View {
        let (colour, outline): (Color, Double) = switch offered {
        case true: (accent, 0.6)
        case false: (.secondary, 0)
        }
        Text(line)
            .font(.footnote)
            .multilineTextAlignment(.center)
            .foregroundStyle(colour)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .overlay {
                Capsule()
                    .strokeBorder(accent.opacity(outline), lineWidth: 1)
            }
            .frame(minHeight: 44)
            .contentShape(.rect)
    }
}

extension View {
    /// Writes this view's height to [height], and zero once it is gone: for a
    /// page to keep its foot clear of the bottom toolbar this sits in.
    func measuresBar(_ height: Binding<CGFloat>) -> some View {
        onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height.wrappedValue = $0 }
            .onDisappear { height.wrappedValue = 0 }
    }
}

/// What the watch offers for a set it may have no way to log (#839), on the
/// page of the set up next and in the editor alike.
enum SetOffer {
    /// Whether a button logs the set: a Done the phone takes, or the
    /// stopwatch, whose time is the value. Without one its values have
    /// nothing to go with, and are not offered either.
    static func logs(tickable: Bool, timed: Bool) -> Bool {
        tickable || timed
    }

    /// Whether [line], which sends the set to the phone, is said: only for a
    /// set with no button, and only while the phone can hear.
    static func entersOnPhone(tickable: Bool, timed: Bool, reachable: Bool = true, line: String) -> Bool {
        !logs(tickable: tickable, timed: timed) && reachable && !line.isEmpty
    }
}

extension WorkoutView {
    /// A weight or count as the watch shows it: whole when it is whole, up to
    /// two decimals otherwise (62.5, 1.25).
    static func format(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...2)))
    }

    /// What an empty set of time or distance reads (#825): a row left blank
    /// looks broken.
    static let nothingYet = "–"

    /// A set's values on one line, as the workout page lists them: "60 kg × 5",
    /// "12 Reps". A set that takes neither is the phone's to word (#825):
    /// "2.5 km · 12:00", a dash with nothing in it yet, and nothing at all
    /// from a phone that sends no such line. A load carried or held reads its
    /// distance or time after the load (#838): "40 kg · 30 m".
    static func values(of row: WatchState.Workout.Exercise.Row, in exercise: WatchState.Workout.Exercise, reps label: String) -> String {
        switch (exercise.weighted ? row.weight : nil, exercise.counted ? row.reps : nil, row.measured) {
        case let (weight?, reps?, _): "\(format(weight)) \(exercise.unit ?? "") × \(reps)"
        case let (weight?, nil, measured?) where !measured.isEmpty: "\(format(weight)) \(exercise.unit ?? "") · \(measured)"
        case let (weight?, nil, _): "\(format(weight)) \(exercise.unit ?? "")"
        case let (nil, reps?, _): "\(reps) \(label)"
        // ticked on the watch, its values not yet worded by the phone: no
        // dash beside a tick, the set holds something
        case (nil, nil, ""?): row.done ? "" : nothingYet
        case let (nil, nil, measured?): measured
        case (nil, nil, nil): ""
        }
    }
}

#Preview("Resting") {
    WorkoutView(workout: .init(
        workoutId: "w",
        startedAt: .now.addingTimeInterval(-1260),
        title: "Push day",
        exercise: "Bench Press (Barbell)",
        next: "Next: set 2 · 62.5 kg x 5",
        rest: .init(window: Date.now.addingTimeInterval(-30)...Date.now.addingTimeInterval(60), label: "Rest", over: "Rest complete!"),
        accent: .orange,
        set: .init(
            exerciseId: "e", setId: "s2", weight: 62.5, reps: 5, unit: "kg", step: 2.5,
            last: .init(line: "Thu: 60 kg × 5", weight: 60, reps: 5), position: "Set 2 of 3"
        ),
        exercises: [
            .init(id: "e", name: "Bench Press (Barbell)", unit: "kg", step: 2.5, weighted: true, counted: true, sets: [
                .init(id: "s1", weight: 60, reps: 5, done: true),
                .init(id: "s2", weight: 62.5, reps: 5, done: false),
                .init(id: "s3", weight: 62.5, reps: 5, done: false),
            ]),
        ],
        controls: .init(
            done: "Done",
            skip: "Skip",
            add: "+10s",
            subtract: "-10s",
            reps: "Reps",
            unreachable: "Bring your iPhone closer to log from here",
            heartRate: "Heart rate",
            bpm: "bpm",
            energy: "Active energy",
            kcal: "kcal",
            finish: "Finish",
            finishTitle: "Complete your workout?",
            finishConfirm: "Yes, I'm done!",
            finishCancel: "No, one more set!",
            save: "Save",
            notDone: "Not done"
        ),
        activity: "strength"
    ))
    .environmentObject(PhoneSession())
    .environmentObject(WorkoutSession())
}
