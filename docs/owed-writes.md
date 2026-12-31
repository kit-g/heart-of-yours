# Owed writes: the state model (#917)

What the device owes the account, row by row: the states a row can be in,
what moves it between them, and who may. `docs/local-first.md` says why; this
says how: workouts, then own exercises, pins and units.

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

- *offline*: nothing reaches the server (no answer, a timeout, a socket, a
  401 a reauth couldn't mend, 426). The row stays owed, uncounted; the pass
  stops.
- *later*: an answer that may differ next time (5xx, 408, 425, 429), the
  gateway's own and the router's (`route_not_found`, `method_not_allowed`,
  `gateway_rejected`, or a 4xx with no code but 400, 409, 413, 422), or a
  2xx that names no row. The row stays owed, uncounted; the pass goes on. A
  gateway outage, or a deploy that drops a route, never refuses anything,
  and one row it always answers holds none behind it. A 2xx this build
  couldn't read, its body a JSON object naming the row (its `id`), reads so
  too, but is the server having the write: its owner lands it as sent,
  reported once, never sending it again. Any other 2xx body (empty, `{}`,
  a proxy's or the edge's page, another row) says nothing: heart_api throws
  `UnplacedAnswer`, and the write is sent again, the server keeping its id.
- *skip*: this build's own failure: a body it couldn't build, an answer it
  couldn't parse. The row stays owed and the pass goes on, but it is
  counted, once a launch (`owed_tries`), and refused on the third.
- *refused*: the server's word on the row (a 4xx naming it, or a code-less
  400, 409, 413, 422).

## Workouts

| State | Means | Mirror |
|---|---|---|
| local-only | no account, or refused: kept and shown, never sent | `synced = 0`; refused: `owed_tries` (`workout refused`) |
| owed | finished or written here, the server not told | `synced = 0`; in memory, `_owedHere` |
| sending | a send of it is out | `synced = 0`, in `_sendingOf` |
| landed | the server's copy is the device's | `synced = 1`; in memory, `_onServer` |
| deleted | gone here, owed to the server until it answers | row gone, owed delete |

| From → to | Who | How | Test (`workouts_test.dart`) |
|---|---|---|---|
| — → owed | user | finish, log, edit, move times: in the row's turn, counter + 1 | "finishActiveWorkout saves workout…" |
| owed → sending | pass, or the write's own send | copy and counter read in a turn; send outside it | "what waits for a workout waits for its resend too" |
| sending → landed | server answer | new turn: counter unchanged → absorb and store; counts forgotten | "a workout finished offline goes up…" (scenarios) |
| sending → owed | server answer | new turn: counter moved → the newer write is owed, the answer only forgets counts | "an edit made while the resend pass runs is not overwritten…" |
| sending → owed | *offline* / *later* / *skip* | stays owed; *offline* stops the pass (the plans of those that landed before still go), the others go on to the next row | "a resend with no answer stops the pass…", "a resend the server keeps failing waits alone…", "a row the gateway always answers holds none behind it" |
| sending → landed | a 2xx this build couldn't read | the device's copy, as sent, lands, reported once. A resend's replay can't say whether it created the row, so the edit goes after it | "a resend answered with a 2xx this build cannot read has landed…", "an edit resent, answered with a 2xx this build can't read, still goes as the edit", "an answer this build can't read is said once, as it lands" |
| sending → local-only | *refused*, or *skip* on a third launch | kept and shown, out of every pass until written again; reported once, and the user told once (`onWorkoutRefused`) | "refused for its skips, a workout stays refused…", "a refused workout is told once, when the app can hear it" |
| local-only → owed | user | any new write: its counts and its refusal are forgotten | "a refused workout is the device's: no pass sends it until it is written again", "a workout written here again forgets what was counted of it" |
| any → deleted | user | in the row's turn: removed here, then a queued send cancelled, never waited on; one the pass has read is in flight, and the delete goes after it | "deleted while the pass ran, it is not brought back", "a workout deleted while queued for the pass is never sent…" |
| deleted → gone | server answer | done, or the API's 404 (one naming the row); any other refusal, and the gateway's 404 (`route_not_found`, or one with no code), is owed still, as is *skip*. A refusal is said once. A delete never gives up: let go, the workout would come back with the next read. Skipped three launches, it is reported once and stays owed | "a delete the API answers 404 is done, silently…", "an owed delete never gives up…" |

Whether the server has a workout, or is owed it, is read from the mirror's
flag and kept in memory as `_onServer` and `_owedHere`, from the mirror's rows
and the server's answers; never from a workout's own `synced`, which a copy
made for an editor always says. A 2xx this build couldn't read, naming the
row, is the server having it: the row lands as the device holds it, and the
next read reconciles. A refusal counts against the row only in its turn, and
only when the copy refused is the one there; only where the app tells of it
(`hearsRefusals`), and an `unknown_exercise` only where something answers
for what the workout names (`namedFirst`): otherwise it stays owed, and goes
again.

A read of the mirror taken in after it was asked for (the pass's and
History's mirror reads, a reread, a fetch) is checked against the row's
touches (`_touches`): a write here, an answer taken in, a copy from the feed,
a feed delete. One touched since is newer than the read, which takes nothing
of it. A read of the server (the feed, a page, a heal) stands back only for a
write made here since (`_writes`): a server copy taken in meanwhile is no
newer than what the server says now. What the feed said of a row it stood
back for is not let go: marked out of date, it is asked again. Every turn's body checks the
session first, and again after each await, before it writes: a session that
changed takes nothing of the last one's. A PATCH's echo on a workout still
owing a fuller edit takes only its times.

A count of skipped launches (`owed_tries`) is forgotten when the row lands, is
deleted, or is written again here; a count still being written is waited for
first. Counts are the build's that kept them, a refusal for skips with them
(`workout refused for its skips`): a skip is this build's bug, and a new
build starts again on what an older one couldn't send. The server's own
refusal (`workout refused`) is kept whatever the build
(`RemoteAccess.lastingKinds`): an update never sends it again to be refused
and announced again.

Every send checks the session after each await before it goes: one that
changed sends nothing under the next session's token, the pass drops the row,
and a delete waiting on an earlier send is owed to its own session. A copy
the server answered with counts as held here (`_heldHere`) as a write does: a
page asked for before it never puts an older copy over it. A turn takes its
place in its row's line before its body starts. A replay (upsync) answered
with a 2xx naming no row leaves the row owed and goes on.

A delete made while the server is closed to the account for now (a token on
its way, a replay running) is owed, as one the server couldn't be reached
for; a delete answered with a 2xx this build couldn't read is done, as a
PATCH so answered has landed. Each is reported once.

Every read-modify-write of a workout runs in its turn: saving (finish, log),
an edit, a time move (and the stripped copy's), a delete, the pass's read and
its answer, the write's own send's answer, a history page taken, the feed's
copies taken and its deletes, a stripped copy healed, and a workout fetched.
A server copy read while the row was written here never lands over it. A pass whose session ends stops, and moves
nothing of the next session's.

**Giving up never reverts silently.** Where letting a row go would put the
server's copy back over something the user did here, the row never gives up:
it stays owed and is reported once (a delete). Where letting go keeps the
device's copy (a create the server never took, kept as the device's), the user
is told once.

## Own exercises

Every read-modify-write of an own exercise runs in its turn
(`Exercises._turns`): made, edited (renamed, archived), numbered, its
create's answer applied, its refusal marked, the copy an owed edit settled on
applied, its edit's mark settled, a mark the account's list lets go of, the
list's copy taken; its unit (set here, the list's, the preferences', owed or
settled) and its pin (set here, the preferences' copy stored). A refusal of a
copy the user has since edited is no refusal: the edit goes.

| State | Means | Mirror |
|---|---|---|
| local-only | no account | the row |
| owed create | made here, the server not told | the row and `pending_edit = created`, one write |
| numbered | the account had its name: the device's takes the next free number of the user's name | the numbered row and `numbered_from`, one write |
| landed | the server has it | no mark |
| owed edit | edited, renamed or archived here, not sent | `pending_edit` edited / renamed |
| refused | the server refused its create | `pending_edit = refused`: kept, shown, never sent until edited |

| From → to | Who | How | Test (`exercises_test.dart`) |
|---|---|---|---|
| — → owed create | user | the row and its mark in one write | "made for an account, the row and its mark are one write" |
| owed create → landed | server answer | applied in a new turn; an edit made while it was out is owed after it, and sent. Only a pass that landed something tells what waits (`onCreatesLanded`) | "a create the server already had answers its older copy, and the edit goes after it", "a pass that only refused tells nothing waiting…" |
| owed create → landed | the account's list has it | its answer lost: sent as the edit it is, and landed as a create would, its counts forgotten, its number told, and what waited on it let go (`onCreatesLanded`); one refused there too. One a create pass is sending is that pass's | "one numbered is told its number once…", "one the account's list finds landed lets go of what waited on it…" |
| owed create → numbered | server answer (name taken) | in a turn: the row read there, numbered from the name the user last gave it, written with `numbered_from`; an edit saved meanwhile is the copy numbered | "an edit saved while the number is written is kept…", "renamed while the server has yet to have it, the next number goes on the new name" |
| numbered → read again | the pass | once it is done with the row, landed or not: what holds a copy reads the number | "numbered, then refused: what holds it reads the number…" |
| numbered → told | server answer | once it lands, at whichever launch, and once: `numbered_from` is forgotten as it is told; only then is there a history to move; never for a number the user's rename replaced. Move history is offered for no exercise owed or refused (`canMoveHistoryOf`), and its picker greys one as a target | "numbered for a name taken, it is read again at once, and told once the resend lands…", "renamed by the user mid-pass, no number is told that was never kept" |
| owed create → refused | *refused*, or *skip* on a third launch | kept, and so is what names it: owed, never sent to be refused for it (`namedFirst` answers false); told once | "a refusal of another kind keeps it on the device… and holds what names it" |
| refused → owed create | user | an edit asks again; landed, what names it goes (`onCreatesLanded`) | "an exercise the server refuses stays on the device, what names it stays owed, and both go once it is fixed" (`owed_scenarios_test.dart`) |
| owed edit → landed | server answer | in a turn: settled unless edited again since | "an edit owed when the create lands that gets no answer stays owed" |
| owed edit → server's copy | *refused* | the account's copy is back, and the user told once (`onEditRefused`) | "an edit the server refuses is told once: the account's copy is back" |
| owed edit → owed | *skip* on a third launch | never given up: owed still, reported once | "an edit skipped three launches is never given up…" |

A launch that can't read the marks (`pending_edit`) can't tell an own
exercise made here from the account's: nothing of its own exercises goes up
(no create, edit, pin or unit), what names one waits, and the account's list
writes over none of them, until a later read (by a send, an account's edit
or a resume, which asks whatever is owed or not) has them. Move history is
offered for the library meanwhile. The numbers (`numbered_from`) are a read of their own: one
unread costs no marks. A mark written or settled while a read is out is
newer than the read, which leaves it be. A mark changing tells listeners:
an open page's Move history comes up as its create lands.

A notice the app couldn't show waits, and is tried again after each pass, on
a resume and when a teller is set; one no longer so (the exercise fixed, or
renamed since) is never said.

*offline* stops a pass; *later* and *skip* wait that row alone, and what names
it is answered from that pass rather than starting one of its own. One
create's mirror failing never stops the next, and what waited still hears of
those that landed.

## Units

A unit saved straight to the account is owed no more. One owed with nothing
else is sent on a resume (`hasPendingEdits` counts it). A unit is owed on
its own, never as an edit: marking one to carry it would send this device's
whole copy over the account's. An edit that lands is settled whatever its
unit fares. One owed with an edit the server refuses still goes, alone. A
unit goes in line, one send of it at a time, so the newest lands last, and
is settled only if it wasn't set again while out. One set while the marks are
unread, while the server is closed to the account, or failing with nothing
said (or this build's own failure), is owed. While the device's units are
unread, an owed one isn't sent (it would go as none and take the account's
off) until a resume reads them. A unit set as the session changes is owed to
none. A launch that can't read which units, or
pins, it owes takes none of the account's over the device's.

A unit set on an exercise made here is owed (`exercise_details.unit_owed`)
until it reaches the account, across launches, and sent with whatever edit is
owed, or alone. A unit is never given up: let go, the account's would come
back over the user's with the next read. Refused, or skipped three launches,
it is reported once and stays owed. A read of the account's list asked for
before a unit was set here never takes it back.

## Pins

A pin is owed once the mirror has it (`exercise_details.note_owed`), sent as
the device last wrote it, and a read of the account's preferences keeps every
pin owed or set while it was out. A pin on an exercise the server never took
is never sent. A pin the server refuses is told once (`onNoteRefused`), and
the account's copy read back over it, the device's owed pins read or not:
given up, the user knows.

## Notices

What the user is to be told waits in the model until the app can show it: a
listener answers whether it could, and one that couldn't leaves the notice
waiting for the next. The app sets its listeners after the frame, so a notice
is never shown during a build (`refused_creates_test.dart`).

