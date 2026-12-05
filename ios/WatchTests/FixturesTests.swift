import XCTest
@testable import Watch

/// What the phone sends, as `test/watch_fixtures_test.dart` writes it to
/// `test/fixtures/watch/` (#466) — the same files the Wear OS app's tests read
/// (android/wear/src/test). A change on the phone that this watch cannot read
/// fails here. Read from the checkout: the simulator sees the host's files.
final class FixturesTests: XCTestCase {
    private func fixture(_ name: String) throws -> Any {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // WatchTests
            .deletingLastPathComponent() // ios
            .deletingLastPathComponent() // the checkout
            .appendingPathComponent("test/fixtures/watch/\(name)")
        return try JSONSerialization.jsonObject(with: Data(contentsOf: url))
    }

    private func workout(_ name: String) throws -> WatchState.Workout {
        let payload = try XCTUnwrap(fixture(name) as? [String: Any])
        guard case .workout(let workout) = WatchState(payload) else {
            XCTFail("\(name) did not read as a workout")
            throw XCTSkip()
        }
        return workout
    }

    func testARestingWorkoutReadsWhole() throws {
        let workout = try workout("workout_resting.json")
        XCTAssertEqual(workout.workoutId, "w1")
        XCTAssertEqual(workout.rest.map { $0.window.upperBound.timeIntervalSince($0.window.lowerBound) }, 90)
        XCTAssertEqual(workout.set?.setId, "b3")
        XCTAssertEqual(workout.set?.weight, 62.5)
        // what the editor offers (#586)
        XCTAssertEqual(workout.set?.last, .init(line: "Thu: 60 kg × 5", weight: 60, reps: 5))
        XCTAssertEqual(workout.set?.before, .init(line: "Set 1: 60 kg × 6", weight: 60, reps: 6))
        XCTAssertEqual(workout.exercises[1].sets.first?.last, .init(line: "Nov 6: 7 Reps", reps: 7), "a reps-only set had no weight")
        XCTAssertNil(workout.exercises[1].sets.first?.before)
        XCTAssertEqual(workout.exercises.map(\.id), ["bench", "pullup", "elliptical", "carry"])
        // time and distance come worded (#825), empty with nothing in them
        XCTAssertEqual(workout.exercises[2].sets.map(\.measured), ["2.5 km · 12:00", ""])
        XCTAssertNil(workout.exercises[0].sets[0].measured, "a set of weight or reps has no such line")
        let elliptical = workout.exercises[2]
        XCTAssertEqual(elliptical.sets.map { WorkoutView.values(of: $0, in: elliptical, reps: "Reps") }, ["2.5 km · 12:00", "–"])
        var old = elliptical.sets[0]
        old.measured = nil
        XCTAssertEqual(WorkoutView.values(of: old, in: elliptical, reps: "Reps"), "", "a phone from before it sends no line")
        var ticked = elliptical.sets[1]
        ticked.done = true
        XCTAssertEqual(WorkoutView.values(of: ticked, in: elliptical, reps: "Reps"), "", "ticked on the watch, not yet worded: no dash beside a tick")
        // a load carried reads its distance after the load (#838)
        let carry = workout.exercises[3]
        XCTAssertEqual(carry.sets.map { WorkoutView.values(of: $0, in: carry, reps: "Reps") }, ["40 kg · 30 m", "40 kg"])
        // and the phone says which ticks it would refuse (#839)
        XCTAssertEqual(elliptical.sets.map(\.tickable), [true, false])
        XCTAssertEqual(carry.sets.map(\.tickable), [true, false])
        XCTAssertTrue(workout.exercises[0].sets.allSatisfy(\.tickable), "a phone that does not say takes the tick")
        XCTAssertEqual(workout.controls?.enterOnPhone, "Enter this set on your phone")
        let bench = workout.exercises[0]
        XCTAssertEqual(WorkoutView.values(of: bench.sets[0], in: bench, reps: "Reps"), "40 kg × 10")
        XCTAssertEqual(workout.exercises.first?.sets.first?.mark, "W")
        XCTAssertNil(workout.exercises[1].unit, "a reps-only exercise has no unit")
        XCTAssertEqual(workout.controls?.reps, "Reps")
        XCTAssertEqual(workout.pauses.count, 1)
        XCTAssertEqual(workout.clock, workout.startedAt.addingTimeInterval(30))
    }

    /// A carry with no distance yet up next (#839): no Done the phone would
    /// refuse, no load with nothing to send it, and where the set is entered.
    func testASetUpNextThePhoneWouldRefuseOffersNoDone() throws {
        let workout = try workout("workout_refused.json")
        let set = try XCTUnwrap(workout.set)
        XCTAssertEqual(set.setId, "c2")
        let exercise = try XCTUnwrap(workout.exercises.first { $0.id == set.exerciseId })
        let row = try XCTUnwrap(exercise.sets.first { $0.id == set.setId })
        let line = try XCTUnwrap(workout.controls?.enterOnPhone)
        XCTAssertFalse(row.tickable)
        XCTAssertEqual(line, "Enter this set on your phone")
        // the page of the set up next, and the editor: no button, the line
        XCTAssertFalse(SetOffer.logs(tickable: row.tickable, timed: exercise.timed))
        XCTAssertTrue(SetOffer.entersOnPhone(tickable: row.tickable, timed: exercise.timed, line: line))
        // out of reach nothing is entered on the phone: no line, and the watch
        // carries on at the next set it can log, here one skipped earlier
        XCTAssertFalse(SetOffer.entersOnPhone(tickable: row.tickable, timed: exercise.timed, reachable: false, line: line))
        let past = workout.pastUnloggable()
        XCTAssertEqual(past.set?.setId, "b3")
        XCTAssertEqual(past.exercise, "Bench Press (Barbell)")
        XCTAssertEqual(past.set?.weight, 62.5)
        // a stopwatch's time is the value: timed, it starts from here, and no line
        XCTAssertTrue(SetOffer.logs(tickable: false, timed: true))
        XCTAssertFalse(SetOffer.entersOnPhone(tickable: false, timed: true, line: line))
        // a phone from before the line says nothing
        XCTAssertFalse(SetOffer.entersOnPhone(tickable: false, timed: false, line: ""))
    }

    func testAPausedWorkoutWithEverySetTickedHasNothingUpNext() throws {
        let workout = try workout("workout_paused_done.json")
        XCTAssertNil(workout.set)
        XCTAssertNil(workout.rest)
        XCTAssertNotNil(workout.pausedAt)
        XCTAssertEqual(workout.next, "All done")
    }

    func testIdleAndOff() throws {
        XCTAssertEqual(WatchState(try XCTUnwrap(fixture("idle.json") as? [String: Any])), .idle("Start a workout on your phone"))
        XCTAssertEqual(WatchState(try XCTUnwrap(fixture("off.json") as? [String: Any])), .off("Turned off in Heart on your phone"))
    }

    func testTheCommandsAWatchSendsAreTheOnesItReadsBack() throws {
        let commands = try XCTUnwrap(fixture("commands.json") as? [[String: Any]])
        for sent in commands {
            let command = try XCTUnwrap(PhoneSession.Command(message: sent), "\(sent["action"] ?? "") reads")
            // what this watch writes for it is the same command, key for key —
            // less the id and the time, which `send` stamps
            XCTAssertEqual(Set(command.message.keys).union(["id", "at"]), Set(sent.keys))
        }
    }
}
