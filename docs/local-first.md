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
- **One reading of an answer.** Every write the device owes reads a failed
  answer through `RemoteAccess.owedAnswerOf` (#917), one of three:
  - *wait*: nothing said of the row (no answer, a timeout, 5xx, 408, 425,
    426, 429, a 401 a reauth couldn't mend, an anonymous session's 403, the
    gateway's own `route_not_found` or `gateway_rejected`, a 403 or 404 with
    no code). It stays owed and the pass stops.
  - *skip*: this build couldn't build the body or read the answer. It stays
    owed, the pass goes on to the next row, and after three launches
    (`owed_tries`, counted once a launch through `owedAnswerFor`) it is
    refused.
  - *refused*: a 4xx naming the row's code, or a 400, 409, 413 or 422 with
    none. The server's word on the row.
  What passes is the client's own reading (`NetworkException.isTransient`),
  the same one `remoteFailure` takes. A send held back for what it names
  throws `NamedNotYetSent`, read as wait. `test/owed_scenarios_test.dart` in
  heart_state drives the flow offline and back, a case for each kind of
  owed write.
- **Creates the app names first.** A custom exercise takes an id on the
  device and is owed until the server has it (#917): `Exercises.makeExercise`
  marks `PendingExerciseEdit.created`. A resend carries the same id, so it
  lands once. What names one (a workout, a template, a program's rows) waits
  for it through `namedFirst`, which answers whether it may go; held back, a
  row stays owed and goes when the create lands (`onCreatesLanded`). An edit
  made while the create was out goes as soon as it lands, its unit with it.
- **Never held for good.** A create the server won't take as it is never
  keeps itself, or what names it, off the server. An exercise whose name the
  account already has (made on another device meanwhile) takes the next free
  number of the name the user last gave it, and goes again; the user is told
  once, as soon as the pass is done with it, that "Move history" can merge
  the two (`onCreateRenamed`). An exercise refused for anything else stays on
  the device, marked `refused`, and what names it is let go, to be refused in
  turn the way each of those rows already is; the user is told once
  (`onCreateRefused`), and of a number it took before the refusal too. Only
  *wait* stops a pass.
- **Pins.** A pinned note is owed the same way (`ExerciseNoteService.owed`),
  and a read of the account's preferences keeps the device's copy of each
  pin owed as the read left or set while it was out. A pin on an exercise
  the server never took stays on the device and is never sent. A pin the
  server refuses is told once (`onNoteRefused`), and the account's copy is
  read back over it.
- **Folders and filings.** A template folder takes an id on the device:
  `Templates.createFolder` owes `OwedFolder.created`, the mirror written
  before memory. Its filings wait for it. A folder the server refuses is taken
  off the device and its templates unfiled (`onFolderRefused`); a rename it
  refuses is told (`onFolderRenameRefused`). A folder whose name the account
  already has becomes the account's, as the account has it: a rename or
  delete made to the device's meanwhile is let go, and what the device filed
  in it is filed in the account's. A folder delete sends only the delete (the
  server unfiles what was in it); a read before it lands shows them unfiled
  all the same, and one filed in it here and not yet sent is owed unfiled. A
  move is sent from the server's latest copy of the template, never the
  device's, until heart-api has a folder-only move (heart-api#576), and that
  copy is kept only when the device owes no change of the template.
  Whatever lands that something waited on (an exercise, a folder, a workout
  sent again) fires one signal in the app (`somethingLanded`), which sends
  what waited.
- **Programs.** `Programs` returns on the local write and sends its owed rows
  one after another on `_queue`, the program's create first; a step or base
  goes on the same queue. A create row waits for the exercises, folders and
  workout it names (`namedFirst`, `foldersFirst`, `workoutFirst`); an edit of
  a program's own fields names no session. A workout the server refused is
  no workout to wait for, so the row goes and is refused or settled in turn.
  A program create the server refuses stays on the device, marked `refused`
  with its rows, never sent again and kept over every read of the server;
  the user is told once (`onProgramRefused`).
