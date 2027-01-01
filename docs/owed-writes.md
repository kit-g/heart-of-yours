# Owed writes: the state model (#917)

What the device owes the account, row by row: the states a row can be in,
what moves it between them, and who may. `docs/local-first.md` says why; this
says how. Workouts are below; #943 adds own exercises, pins and units.

This is the model #942 and #943 are rebuilt on (one worker per area). The
tests named in the tables are today's; the rebuild keeps them as its net, and
renames those whose words still speak of passes.

## One worker per area

Every server call of an area goes through that area's one `SyncWorker`, and
the worker runs one job at a time. Nothing else in the area calls the
server: not the write's own send, not a pass, not a screen.

The areas:

- **workouts**: finished and logged workouts, their edits, time moves and
  deletes, the change feed, History's pages, a workout fetched by id, the
  stripped-copy heal.
- **own exercises**: creates, edits, archives, pins and units (#943), the
  account's list, the preferences read.
- **check-ins**, when they come.

### Local writes stay where they are

A write lands on the device at once, in the caller, as it does now: memory,
then the mirror, the row marked owed. It bumps the row's write counter. It
never talks to the server. Its last step is to enqueue the job that tells
the server (`send(id)`, `delete(id)`), and return. The screen shows the write
before any of this is heard of.

### Jobs

A job is a small value naming what to do, never carrying a copy of a row:

| Job | Does |
|---|---|
| `send(id)` | the row's create or edit, as the device holds it when the job starts |
| `times(id)` | a time move of a workout held whole, the times read as the job starts; out of reach or failing, it is held and tried again, the server's times before it kept for a refusal to go back to |
| `patch(id)` | a time move of a workout the mirror holds stripped, read from the moves kept with the row; the editor waits on it, as on a read |
| `plan(id)` | a workout's plan, once the server has the workout |
| `delete(id)` | the row's delete |
| `readFeed` | one page of the change feed, from the cursor held |
| `readPage(cursor)` | one page of History |
| `fetch(id)` | one workout by id, for a screen that has none of it |
| `heal(ids)` | a batch of stripped copies, read whole |
| `readList` | the account's own exercises (#943) |
| `readPrefs` | the account's pins and units (#943) |

Enqueuing is idempotent per (kind, id): a `send(X)` already queued is the one
job however many writes ask for it, and runs once, sending whatever X is by
then. A `delete(X)` takes any queued `send(X)` (and time move) off the
queue, and goes at its back. A fetch of a workout already queued or out is
not queued twice: the asker joins it. Walk pages and batches are each their
own.

### The loop

The worker takes the job at the front, and:

1. reads what the device holds of the row now, and its write counter;
2. checks its preconditions (below); a job that can't go yet is parked;
3. makes the one request;
4. reads the answer through the classifier;
5. applies it: memory and the mirror, in one step, before the next job
   starts.

No answer is ever applied while another job of the area is out, so a read
can never land between a send and its answer, and a send never goes while a
read of the same rows is out. Screens keep showing what the device holds
meanwhile: local first is unchanged.

**A write made while its send is out** has bumped the counter. When the
answer lands, the worker compares the counter it started with: unchanged,
the row is landed; moved, the answer only says the older copy arrived, the
row stays owed, and `send(X)` goes to the back of the queue, which sends the
newer copy.

**A read answer** (a feed page, a History page, a fetched copy, a heal, the
account's list, the preferences) is applied row by row: a row the device
still owes (owed, or a send of it queued or parked) keeps the device's copy,
and the read's word on it is asked again later rather than lost (the feed
marks it out of date). Every other row takes the server's copy. Because
nothing else ran between the request and its answer, there is no window in
which a write here or another answer could have landed: the only thing to
compare is what is owed, never a counter or a snapshot.

### Four rules a job keeps

The worker leaves no race between two calls of the server. What is left is
the gap between a job's awaits and the local writes, which are not jobs and
never wait for one. These four close it; a change that breaks one is a
review finding.

1. **Check, then change, with no await between.** A job never carries a
   copy of a row across an await, nor the change it was asked for: it reads
   the row as the device holds it when it runs. After its last await on the
   network it reads the row and its write counter again, and changes memory
   in the same synchronous step. Memory decides, and the mirror follows:
   check (the counter, `_writtenHereSince`), change memory, then queue the
   mirror write on the row's queue (rule 2), in that order and with nothing
   awaited between the check and the change. A read that stores what it
   brought (a page, the feed, a fetch, a heal) does the same per row: check,
   memory, queued mirror write. A mirror write that fails is reported, and
   the row stays owed: memory is the truth until the next launch reads the
   mirror again.
2. **A row's mirror writes go in order.** Every mirror write for a row, a
   user's or a job's, goes through one local queue per row, so the mirror
   ends as memory did. It holds local I/O only, never a call of the server,
   and is the one per-row lock left: it never waits on the network.
3. **Lanes.** The reads a screen waits on (a page the user scrolled to, a
   fetch, a photo, Move history's preview and move) go first, ahead even of
   the owed writes queued before them: a slow network never holds a scroll
   behind every send. Owed writes go next, ahead of background reads. A background walk (the feed, the heal, the backfill)
   is one job per page, queued again behind what waits, so nothing the user
   waits on sits behind a walk of fifty pages.
4. **The gate is checked as a job runs.** Whether the server may be called
   (`RemoteAccess.allowed`: an account, the build not outdated, no replay
   open) is read when the job starts, not only when it was queued. A job
   whose body throws is reported (`SyncWorker`'s `onError`), never let go
   silently.

The worker strands nothing: a job backing off has a timer for its due, and
one whose due has passed while it could go runs at once; a stopped worker
arms none, as only a wake runs what it holds. The wakes: a resume (the
feed's read, a resend), a launch or sign-in and the replay closing (History
read again), and a local write.

### What an answer does to the queue

The classifier is the same (below), and its readings move the queue:

- **offline**: the job goes back to the front, and the worker stops until
  something wakes it: a resume, a launch or sign-in, the replay opening the
  remote leg, or a new local write (the user acting is a good moment to try
  once). Or until it tries again on its own (`offlineRetry`: 15 s, a minute,
  then every 5 min while still offline): the network coming back with the
  app open says nothing else, and the app takes on no connectivity plugin
  for it. A wake starts those waits over. And one area's worker hearing
  the server again tells every other (`NetworkSignal.shared`): each stopped
  offline goes at once. An area without a `SyncWorker` listens on it too. No write behind it is tried: it would fare the same. A read
  still goes (a page, the feed, a fetch): a screen is waiting on it, and a
  server truly out of reach answers it with its own failure.
- **later**: the job goes to the back, with a backoff before that row's job
  runs again, and the worker goes on to the next. One row the server or the
  gateway keeps answering holds none behind it. The backoff is the row's
  own (a job given no row backs off on its key), and capped: 1 s, 5 s,
  30 s, then 5 min each time after. Only a write of the row starts it over;
  a wake doesn't, so a row the server keeps failing never goes ahead, at
  each resume, of what was written since. Offline needs none: it waits for
  a wake.
- **skip**: counted against the row once a launch on this build
  (`owed_tries`); the job is parked till the next sync (a resume, a launch)
  queues it, as the same build fails it the same way at every try. On the
  third launch the row is
  refused (below), unless giving up would put the account's copy back over
  the user's: then it stays owed and is reported once.
- **refused**: the area's rule for a refusal, applied in step 5: a workout
  is kept on the device, out of the queue until written again, and the user
  told once; a delete is never let go (owed, said once); an exercise's
  create is kept, marked refused, and holds what names it. A refusal counts
  only where the app tells of it (`hearsRefusals`); with nobody to tell, it
  is reported once (once while it stands, across launches: `workout
  unheard` in `owed_tries`) and the row parked until the next launch's
  sync, or until it is written again.
- **landed**, or a 2xx naming the row that this build couldn't read: the row
  is the server's, the job is done, and its counts are forgotten.

### The deadline

Every request ends: network_utils aborts one at `requestTimeout` (60 s),
closing its connection, and throws `TimeoutException` (*later*, below). So
does the fresh sign-in token a 401 asks for (`reauthenticate`, 60 s), which
no request timeout covers. A
body may still outlast the worker's own deadline (30 s), and what the worker
does then frees the queue, never the row:

- **The row stays busy until its body settles.** Other rows go meanwhile;
  no job of the same row or key runs until the late body's future settles,
  and its outcome then moves the queue as any would. No delete or newer PUT
  overtakes an older request of its row.
- **A read** (`OnDeadline.gives`) answers its callers "not answered" (they
  fall back on what is held) and is done: never backed off, never asked
  again, and what it brings late applies to nothing (`session.current`).
- **A job its caller waits on** (`OnDeadline.carriesOn`: a stripped copy's
  move) tells the caller `JobStillGoing`, and the body's answer is applied
  as it settles. It is never sent a second time.
- What a body throws after its deadline is reported.

Every retry is safe against a copy that landed late: a create goes as the
same row, its id the device's.

### Dependencies between areas

A workout, a template or a program's row can name an own exercise the
server has yet to have. Its `send` checks that as a precondition, against
the exercises area's state (made here and not landed, or refused). Not
there yet, the job is **parked**: off the queue, nothing sent, no request
made, and never counted as an attempt. When the exercises worker lands a create it signals the area that
named it, and the parked jobs naming that exercise go back on the queue. No
polling, and no job waits inside another. A refused exercise holds
what names it parked until the user fixes it and it lands.

### Sessions

The worker belongs to one session: it carries the session's id, and so does
every job. On sign-out or an account switch it **drains**: every queued and
parked job is dropped (what is owed stays owed in the mirror, for that
account's next session), and the answer to the job in flight is ignored when
it comes, applied to nothing. The next session's worker starts empty, and
the launch's own jobs (the owed rows read from the mirror, the feed, the
pages) are its first.

### At launch

The launch reads the mirror (memory and the owed marks), then queues, in
order: the reads a screen waits on (History's first page; the account's list
and preferences for exercises), a `send` or `delete` for each row owed, then
the background walks (the heal, the feed), each a page at a time behind
whatever else is queued. A launch never waits on the worker (History's
launch read queues the owed sends and goes on): the catalog and
History show what the device holds, and fill in as jobs land.

### What this replaces

Before the worker, each path called the server itself and the paths guarded
each other: a turn per row (`RowTurns`), write counters snapshotted before a
read and compared after (`_writes`, `_touches`, `_heldHere`), a session
check after every await, a write's own send joined to the pass
(`_sendingOf`, `landed`), passes that joined or chained one another, and the
feed's and pages' stand-back rules. The worker makes those interleavings
impossible, so that machinery goes. What stays: the classifier, the state
tables below, the write counter (between a send and its answer, and for a
read of the server against a write made here meanwhile), `owed_tries`, and
the rule that giving up never reverts silently.

**A read of the device's own mirror** (a launch's, History's, a pass's, a
reread after an exercise moved, a fetch's first look) is never a worker job:
local first, it never waits behind a request on the network. It stands back,
instead, for any row changed in memory since it was asked (a write here, an
answer applied, a copy the feed brought, a delete the feed made): one change
counter per row (`_touches`), compared as the rows are put in memory.

The answer to a send is read once, through `RemoteAccess.owedAnswerOf`:

- *offline*: nothing reaches the server (no answer, a socket, a 401 a
  reauth couldn't mend, 426). The row stays owed, uncounted; the worker
  stops.
- *later*: an answer that may differ next time (5xx, 408, 425, 429, or a
  request network_utils aborted at its timeout: that proves nothing of the
  network, and the server may have read it), the
  gateway's own and the router's (`route_not_found`, `method_not_allowed`,
  `gateway_rejected`, or a 4xx with no code but 400, 409, 413, 422), or a
  2xx that names no row. The row stays owed, uncounted; the worker goes on. A
  gateway outage, or a deploy that drops a route, never refuses anything,
  and one row it always answers holds none behind it. A 2xx this build
  couldn't read, its body a JSON object naming the row (its `id`), reads so
  too, but is the server having the write: its owner lands it as sent,
  reported once, never sending it again. Any other 2xx body (empty, `{}`,
  a proxy's or the edge's page, another row) says nothing: heart_api throws
  `UnplacedAnswer`, and the write is sent again, the server keeping its id.
- *skip*: this build's own failure: a body it couldn't build, an answer it
  couldn't parse. The row stays owed and the worker goes on, but it is
  counted, once a launch (`owed_tries`), and refused on the third.
- *refused*: the server's word on the row (a 4xx naming it, or a code-less
  400, 409, 413, 422).

## Workouts

| State | Means | Mirror |
|---|---|---|
| local-only | no account, or refused: kept and shown, never sent | `synced = 0`; refused: `owed_tries` (`workout refused`) |
| owed | finished or written here, the server not told | `synced = 0`; in memory, `_owedHere` |
| queued | its `send` or `delete` is on the worker's queue, or parked | `synced = 0` |
| sending | its job is the one out | `synced = 0` |
| landed | the server's copy is the device's | `synced = 1`; in memory, `_onServer` |
| deleted | gone here, owed to the server until it answers | row gone, owed delete |

| From → to | Who | How | Test (`workouts_test.dart`) |
|---|---|---|---|
| — → owed | user | finish, log, edit, move times: memory and the mirror, counter + 1, then `send(id)` queued | "finishActiveWorkout saves workout…" |
| owed → queued | the write, or the launch | `send(id)`, once however many writes ask | "what waits for a workout waits for its resend too" |
| queued → sending | worker | the job at the front: the row and its counter read now, preconditions met | |
| queued → parked | worker | it names an exercise the server has yet to have: off the queue until that one lands | |
| sending → landed | server answer | counter unchanged → the server's copy into memory and the mirror; counts forgotten | "a workout finished offline goes up…" (scenarios) |
| sending → queued | server answer | counter moved → the newer write is owed, `send(id)` to the back; the answer only forgets counts | "an edit made while the resend pass runs is not overwritten…" |
| sending → queued | *offline* / *later* / *skip* | stays owed; *offline* puts it back at the front and stops the worker until the server may be back; *later* and *skip* put it at the back, and the worker goes on | "a resend with no answer stops the pass…", "a resend the server keeps failing waits alone…", "a row the gateway always answers holds none behind it" |
| sending → landed | a 2xx this build couldn't read | the device's copy, as sent, lands, reported once. A resend's replay can't say whether it created the row, so the edit goes after it | "a resend answered with a 2xx this build cannot read has landed…", "an edit resent, answered with a 2xx this build can't read, still goes as the edit", "an answer this build can't read is said once, as it lands" |
| sending → local-only | *refused*, or *skip* on a third launch | kept and shown, never queued until written again; reported once, and the user told once (`onWorkoutRefused`) | "refused for its skips, a workout stays refused…", "a refused workout is told once, when the app can hear it" |
| local-only → owed | user | any new write: its counts and its refusal are forgotten | "a refused workout is the device's: no pass sends it until it is written again", "a workout written here again forgets what was counted of it" |
| any → deleted | user | removed here, then `delete(id)` queued in place of any queued `send(id)`; one out goes first, its answer applied to nothing | "deleted while the pass ran, it is not brought back", "a workout deleted while queued for the pass is never sent…" |
| deleted → gone | server answer | done, or the API's 404 (one naming the row); any other refusal, and the gateway's 404 (`route_not_found`, or one with no code), is owed still, as is *skip*. A refusal is said once. A delete never gives up: let go, the workout would come back with the next read. Skipped three launches, it is reported once and stays owed | "a delete the API answers 404 is done, silently…", "an owed delete never gives up…" |

Whether the server has a workout, or is owed it, is read from the mirror's
flag and kept in memory as `_onServer` and `_owedHere`, from the mirror's rows
and the server's answers; never from a workout's own `synced`, which a copy
made for an editor always says. A 2xx this build couldn't read, naming the
row, is the server having it: the row lands as the device holds it, and the
next read reconciles. A refusal counts against the row only when the copy
refused is the one there (the counter unchanged); only where the app tells of it
(`hearsRefusals`), and an `unknown_exercise` only where something answers
for what the workout names (`namedFirst`): otherwise it stays owed, and goes
again (an unheard refusal at the next launch, or once written again).

A count of skipped launches (`owed_tries`) is forgotten when the row lands, is
deleted, or is written again here; a count still being written is waited for
first. Counts are the build's that kept them, a refusal for skips with them
(`workout refused for its skips`): a skip is this build's bug, and a new
build starts again on what an older one couldn't send. The server's own
refusal (`workout refused`) is kept whatever the build
(`RemoteAccess.lastingKinds`): an update never sends it again to be refused
and announced again.

A delete made while the server is closed to the account for now (a token on
its way, a replay running) is owed, as one the server couldn't be reached
for; a delete answered with a 2xx this build couldn't read is done, as a
PATCH so answered has landed. Each is reported once.

**Giving up never reverts silently.** Where letting a row go would put the
server's copy back over something the user did here, the row never gives up:
it stays owed and is reported once (a delete). Where letting go keeps the
device's copy (a create the server never took, kept as the device's), the user
is told once.
