# Owed writes: the state model (#917)

What the device owes the account, row by row: the states a row can be in,
what moves it between them, and who may. `docs/local-first.md` says why; this
says how. Workouts are below; #943 adds own exercises, pins and units.

## The one rule

**Every read-modify-write of a row runs in that row's turn.** A turn is one
slot in a queue kept per row id: a user's write, a delete, a pass applying a
server's answer. Inside a turn the row is read from memory at the start; no
copy is carried from one turn into the next. A send to the server happens
outside any turn, from a copy read in a turn, with the row's write counter as
it stood then. Its answer is applied in a new turn that reads the row again
and compares the counter: a write made in between wins, and stays owed. A
delete runs in a turn too, and cancels a send of the row still queued rather
than waiting for it. Mirror writes that must agree are one transaction.

The answer to a send is read once, through `RemoteAccess.owedAnswerOf`:

- *offline*: nothing reaches the server. The row stays owed; the pass stops.
- *later*: an answer that may differ next time (5xx, 408, 425, 429), or a
  2xx this build couldn't read, which is the server having it. The row stays
  owed, uncounted; the pass goes on.
- *skip*: an answer that will be the same next time and says nothing of the
  row: a body this build couldn't build, a gateway's answer, a code-less 4xx
  other than 400/409/413/422. The row stays owed and the pass goes on, but
  it is counted, once a launch (`owed_tries`), and refused on the third.
- *refused*: the server's word on the row (a 4xx naming it, or a code-less
  400, 409, 413, 422).

## Workouts

| State | Means | Mirror |
|---|---|---|
| local-only | no account, or refused: kept and shown, never sent | `synced = 0`, refused (memory, this launch) |
| owed | finished or written here, the server not told | `synced = 0` |
| sending | a send of it is out | `synced = 0`, in `_sendingOf` |
| landed | the server's copy is the device's | `synced = 1` |
| deleted | gone here, owed to the server until it answers | row gone, owed delete |

| From → to | Who | How | Test (`workouts_test.dart`) |
|---|---|---|---|
| — → owed | user | finish, log, edit, move times: in the row's turn, counter + 1 | "finishActiveWorkout saves workout…" |
| owed → sending | pass, or the write's own send | copy and counter read in a turn; send outside it | "what waits for a workout waits for its resend too" |
| sending → landed | server answer | new turn: counter unchanged → absorb and store; counts forgotten | "a workout finished offline goes up…" (scenarios) |
| sending → owed | server answer | new turn: counter moved → the newer write is owed, the answer only forgets counts | "an edit made while the resend pass runs is not overwritten…" |
| sending → owed | *offline* / *later* / *skip* | stays owed; *offline* stops the pass, the others go on to the next row | "a resend with no answer stops the pass…", "a resend the server keeps failing waits alone…" |
| sending → local-only | *refused*, or *skip* on a third launch | kept and shown, out of every pass until written again; reported once | "refused for its skips, a workout stays refused…" |
| local-only → owed | user | any new write | "a refusal after the workout landed in between is reported again" |
| any → deleted | user | in the row's turn: removed here, a queued send cancelled, never waited on; an in-flight one goes first | "deleted while the pass ran, it is not brought back" |
| deleted → gone | server answer | the API's 404, or done; a gateway's, *later*, *skip*: owed still | "a delete the API answers 404 is done, silently…" |

A count of skipped launches (`owed_tries`) is forgotten when the row lands, is
deleted, or is written again here.

