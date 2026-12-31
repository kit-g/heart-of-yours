# Local first

For one person, the app never waits on the server to show what the device
already has. Testers on slow and unreliable networks found it doing exactly
that in places where the answer was on the phone (#919). This is the rule, and
how to hold a change to it in review.

## The rule

1. **A screen shows local data at once.** It refreshes from the server behind
   it. A spinner is for what the device has never seen: the first launch on a
   device, a page of history older than the mirror, another person's data the
   first time it's opened.
2. **A write lands on the device first.** It goes into memory and the mirror
   and shows, then goes to the server. A write the server can't take is owed:
   kept, marked, and sent again by the next sync. Never lost, and never shown
   as saved only after the server agrees.
3. **The launch never waits on the network.** Not on the Firebase token, not on
   the CDN's catalog check, not on History's first page. Everything local starts
   at once. What needs the server runs when the token is on the client, and
   runs again when a token that came late arrives (`Auth.onConnected`).
4. **Coordination between two people may wait.** A coach's read of a client,
   a message, a program sent: the server is the meeting point. Even then, what
   the device last saw shows first (`Snapshot`, #918), and nothing that
   replaces a whole list on the server is ever sent from that copy.
5. **The server's word is never undone by a late answer.** An answer to an
   earlier write must not land over a later one, or settle what the later one
   owes. Count the writes, and take only the last one's answer.

## In review

Look for these, and treat each as a finding:

- **`await` on a remote call before `notifyListeners`** in a notifier's
  `init`, read or refresh, when there is a local store it could read first.
- **A ready flag set after the network.** Examples: `isInitialized`,
  `historyInitialized`, a status set to `loaded` only once the server answered,
  when the local copy was already in memory.
- **A `FutureBuilder` or spinner over a server call** where the mirror, or a
  kept copy, could stand in.
- **A dialog or form that stays open until the server answers** a write the
  device could keep as owed. The exception: a refusal the dialog exists to show,
  such as a taken name. There the server may be asked first, but an unanswered
  request still keeps the write, owed, rather than throwing it away.
- **A write that stores only after the server answers**, or throws offline.
- **A background write whose answer is taken without checking** that it is
  still the last write of that row, and still the same session's.
- **A new list read from the server with no local copy.** It needs a mirror
  table, or a `Snapshot` keyed by uid and erased with it.

## Where the pieces are

- **Launch.** `Auth` hands `onEnter` no token past `tokenWait`, asks for the
  token again, and calls `onConnected` when it comes. `_initApp` and
  `_connected` in `app.dart` start the local half at once and the server half
  when the token is in. See `test/offline_launch_test.dart`.
- **Catalog and History.** `Exercises.init` is ready on a held library.
  `Workouts.historyInitialized` is set on the mirror's merge, and
  `historyShown` completes with it.
- **Workout writes.** `Workouts.saveWorkout`, `editWorkout`,
  `editWorkoutTimes` and `cancelActiveWorkout` write locally, push behind, and
  count writes. `landed(id)` is what waits for the server: goal credit and
  program steps need the workout to be there.
- **Server-only lists.** `Coaching`, `Roster`, `CoachLibrary` and `Pushes`
  keep their last copy through `Snapshot`. `Preferences.lastMayCoach` keeps the
  Coaching tab's answer.
- **What is owed, and what is not (#917).** Custom exercises (made, edited,
  archived) and pinned notes are written on the device first and owed to the
  server. Template folders and programs stay server first, with #925's owed
  fallback; a template's save and a program's rows wait for an exercise
  made offline that they name.
- **One reading of an answer.** Every write the device owes reads a failed
  answer through `RemoteAccess.owedAnswerOf`, one of four; the model, row by
  row, is `docs/owed-writes.md`.
  - *offline*: nothing reaches the server (no answer, a timeout, a socket,
    a 401 a reauth couldn't mend, an anonymous session's 403, a build the
    server no longer serves). It stays owed and the pass stops.
  - *later*: an answer that may differ next time (5xx, 408, 425, 429), the
    gateway's own (`route_not_found`, `gateway_rejected`, a 4xx with no code
    but 400, 409, 413, 422), or a 2xx this build couldn't read, which is the
    server having it. That row stays owed, uncounted, and the pass goes on:
    an outage refuses nothing, and one row the gateway always answers holds
    none behind it.
  - *skip*: this build's own failure: a body it couldn't build, an answer
    it couldn't parse. It stays owed, the pass goes on, and it is counted once a launch (`owed_tries`):
    on the third it is refused, unless giving up would put the account's
    copy back over the user's, which never happens silently.
  - *refused*: a 4xx naming the row's code, or a 400, 409, 413 or 422 with
    none. The server's word on the row.
  What passes is the client's own reading (`NetworkException.isTransient`),
  the same one `remoteFailure` takes. A delete answered 404 by the API is
  done. A send held back for what it names throws `NamedNotYetSent`.
  `test/owed_scenarios_test.dart` in heart_state drives the flow offline and
  back.
- **Creates the app names first.** A custom exercise takes an id on the
  device and is owed until the server has it: `Exercises.makeExercise` marks
  `PendingExerciseEdit.created`. A resend carries the same id, so it lands
  once. What names one (a workout, a template, a program's rows) waits for
  it through `namedFirst`, which answers whether it may go; held back, a row
  stays owed and goes when the create lands (`onCreatesLanded`). An edit
  made while the create was out goes as soon as it lands. A unit set on it
  meanwhile is owed until it lands (`exercise_details.unit_owed`), across
  launches. The row and its mark are kept in one write. What the user is to
  be told waits in the model until the app can show it.
- **The user's, held.** A create the server won't take as it is stays on
  the device, and so does what names it. An exercise whose name the
  account already has (made on another device meanwhile) takes the next free
  number of the name the user last gave it, never of a number already put
  on it (kept with the row, `exercises.numbered_from`), and goes again; the user is told once, when it lands, that "Move
  history" can merge the two (`onCreateRenamed`), and Move history is
  offered for no exercise the server has yet to have, and its picker greys
  one as a target. An exercise refused for
  anything else stays on the device, marked `refused`, and what names it
  stays owed, never sent to be refused for it: the user is told once
  (`onCreateRefused`), and once they fix it and it lands, what names it goes.
  A launch that can't read the marks sends nothing of its own exercises
  until it can. Only *offline* stops a pass.
- **Pins.** A pinned note is owed the same way (`ExerciseNoteService.owed`),
  sent as the device last wrote it, and a read of the account's preferences
  keeps the device's copy of each pin owed as the read left or set while it
  was out. A pin on an exercise the server never took stays on the device
  and is never sent. A pin the server refuses is told once
  (`onNoteRefused`), and the account's copy is read back over it.
