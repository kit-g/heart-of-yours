# Opt-in features

The app as of 1.9.0 is the baseline. Anything built after it asks first: the user decides
whether they want it, and the app takes that answer at its word. The
implementation, a Features section in Settings, is #138.

## The contract

1. **Ask once, in context.** The first time the feature would do something,
   the app asks whether the user wants it. The ask comes then, not at launch
   and not grouped with other asks. The question names what the user gets,
   in one line.
2. **Yes: the whole feature.** No trial, no reduced version, no follow-up
   upsell. If the feature needs an OS permission (notifications, HealthKit,
   Live Activities), the OS prompt comes *after* our yes, never before it.
3. **No: one notice, then silence.** A single line: *you can always turn this
   on in Settings*. After that the app never asks again, and never nudges
   with a badge, a "did you know", or a What's new entry aimed at people who
   said no.
4. **Unanswered counts as no.** An offer the user scrolls past or leaves on
   screen stays up for the rest of that session, so they can still take it.
   From the next launch on it reads as no: the feature stays off and is
   never offered again. There is no notice in that case, because a notice
   the user never asked for would be a second interruption. The Settings
   switch is still the way back.
5. **Off means never built.** A switched-off feature leaves the app exactly
   as it would be if the feature had never been written. That goes past
   hiding its controls: no gap where its card was, no empty tab, no
   leftover divider, no section header over nothing, and no layout sized
   for content that isn't there. The surrounding screens reflow as if the
   feature never existed. This is a design principle, not a cleanup step:
   every design for an opt-in feature has two states, **with** and
   **without**, and the *without* state has to look as deliberate as the
   version of the app before the feature was built. It builds on "controls
   absent rather than dead" in `docs/style.md`.
6. **The switch is always live.** Every opt-in feature has a switch in
   Settings › Features. It is always enabled and works both ways, as often
   as the user likes. Flipping it changes the app on the spot, with no
   restart, no confirmation, and no "takes effect next launch". Turning it
   on there does not ask again, because the switch is the answer.

The answer has three states, not two: *not asked yet*, *on*, and *off*. A
boolean that defaults to false cannot tell "said no" from "never asked", and
that difference is what separates asking once from asking every session.

## The data layer

"Never built" holds below the UI too. Whatever the switch says, nothing in
the feature's data can break the API, the database, or sync:

- **The switch gates presentation, not storage.** Migrations, tables,
  columns, and API fields a feature adds exist whether it is on or off.
  The schema never branches on a preference.
- **Off never deletes.** Turning a feature off keeps its data, and turning
  it back on finds everything where it was. Erasing a feature's data is a
  separate, explicit action, if the feature needs one.
- **Off still round-trips.** A device with the feature off still carries
  its data through sync unchanged, because another device may have it on.
  A field the off device doesn't show is still one it must not drop,
  blank, or overwrite.
- **Derived data is optional.** Anything the feature computes (aggregates,
  caches, indexes) can be skipped while it is off, but it must rebuild
  from source data on the next switch-on. Nothing else may depend on it.
- **Core never reads feature data.** Core code paths must work identically
  whether a feature's data is present, empty, or was written by a version
  of the app that had the feature on. Test the switch both ways with data
  present.

### The stated exception: a set's sides (#624)

One-side sets is opt-in for its **control** only: the row in a set's number
popup that picks left, both or right. The data it writes is not inert. A set
stored as left or right counts that side once everywhere volume is read, and
shows its `L` / `R` beside its number, whatever the switch says.

The reason is objective: volume is one rule shared with the server
(`ExerciseSet.volume`; heart-api's records, weekly volume, the assistant's
tools). A side can reach a device that never turned the feature on, from
another device, a coach's plan, or from before the switch went off. Counting
it as both there would make the app disagree with the server about the same
workout, and counting it once with nothing on the row would show a halved
number nobody could explain. So off means: nothing offers the choice, nothing
asks, and no new side can be set; what is already stored is counted and said.

Reading it follows from saying it (#549). Where sets are summarised, a left
set and the right one after it read as one pair, "12 kg x 10 / 9 (L/R)", and a
side's set alone carries its letter; Previous matches a side against last
time's same side. These are how the stored mark reads, not more of the
feature: with the switch off a stored left set must still read as one side, or
its number would read as both sides' and a pair as two unrelated sets. Nothing
here offers or sets a side.

This is the only feature whose data core reads. A new one needs the same kind
of reason, written here.

### The stated exception: what a live credential may read (#654, #448)

Settings › Developer API names everything a personal token or a connected app
may do, whatever the coaching switches say. A token made while Coach people
was on keeps "Reads your clients" on its row once it is off, and a connected
app keeps "Read your clients' training" the same way.

The reason is objective: the credential outlives the switch. Turning Coach
people off revokes nothing on the server, so the token still reads the
clients who share. Hiding the words would leave a working key on the page
with less said about it than it can do, and the row is the only place its
reach is shown and the only place it is revoked. Everything that *offers*
the reach stays behind the switch: the form's "Also read my clients" is there
only while the Coaching space runs (Coach people on, for an account that may
coach).

## Core vs opt-in

Core is the app as of **1.9.0**, the baseline: everything that version
shipped is always on and never asked about. That covers logging workouts,
exercises, templates, history, and the account. A new
feature is opt-in unless its ticket says why it is core. "Most people will
want it" is not a reason, because the user can say yes to it.

## Every ticket answers it

Every feature ticket states **Opt-in: yes / no (core, because …)**. If the
ticket doesn't say:

- **Interactive session:** ask the user before building. It is a product
  decision, not an implementation detail.
- **Autonomous agent:** build it as opt-in (the safe default: nothing is
  pushed on anyone), and flag the assumption in `HANDOFF.md` and the issue
  comment.

## Precedent

- The lock-screen workout (#133, `Preferences.lockScreenWorkout`) shipped in
  1.9.0, so it falls under the baseline. It is already off by default with a
  Settings switch, and it keeps that without an ask. It may move into
  Settings › Features, but it needs no retrofit.
- #98 was written as opt-in from the start.
- The watch app (`Feature.watchApp`, #175) is the first feature whose ask is
  not an in-app offer: **opening Heart on the watch is the yes**. Installing
  it is not, because Automatic App Install (on by default) puts it on the
  watch without the user choosing anything. Until that first launch the
  phone sends the watch nothing. Its switch in Settings › Features appears
  only when a paired watch has Heart installed. Switched off, the watch app
  cannot be uninstalled on the user's behalf, so it shows one calm screen
  saying the feature is off on the iPhone — the one exception to "off means
  never built". Like every answer, it syncs: a second phone of the same
  account starts sending to its own watch without asking again.
- Shortcuts (`Feature.shortcuts`, #284) follow the watch: the actions live in
  Siri, the Shortcuts app and the launcher, outside the app, and cannot be
  hidden per user — so **the first command that arrives is the yes**. Off, a
  command link is treated like any link the app has no screen for, and the
  app's own UI shows nothing of the feature but its switch.
- Copy for AI (`Feature.copyForAi`, #259) is offered as **a menu item**: "Copy
  for AI" in a History workout's ⋯ menu. Seeing the item is showing the
  offer (it stays for that session, then reads as no); tapping it opens the
  ask, and yes goes straight on to the copy. Nothing interrupts a user who
  never reaches for it.
- Past workouts (`Feature.pastWorkouts`, #530) shipped with **no ask at all**:
  an offer has to come at the moment the feature would help, and nothing in
  ordinary use marked a lifter who logs after the fact. History's calendar
  (#618) made that moment: **tapping an empty past day is the signal**. The
  first such tap asks; yes goes on to logging that day (straight on, or through the ways to: empty,
  from a template, as a copy of a past workout, #737), and after a
  no the tap does nothing. Off, the Workout tab and History have no way in;
  a workout already logged this way is an ordinary workout.
- Not today (`Feature.notToday`, #312) shipped settings-only, for want of a
  moment: a standing offer on the Workout tab would have been the nag the
  feature promises not to be. #445 found the moment: **a program's session
  gone undone past its day**, with nothing logged since. The first time that
  is true, the ask sits on the Workout tab where the day's button would be;
  yes puts the button there. Nobody without a program on set days is ever
  asked. Its ways in from outside the app (the Start widget's tile, the
  launcher's item on Android, the Shortcuts action and the control on iOS)
  are this feature's, not Shortcuts': published only while it is on, and
  absent otherwise. The two iOS ones declared in the binary stay, as App
  Shortcuts do, and answer that it is off.
- Planning ahead (`Feature.dayPlans`, #871) takes Past workouts' moment from
  the other side of today: **tapping an empty day to come is the signal**. The
  first such tap asks; yes goes on to planning that day, and after a no the tap
  does nothing, as it did before. Off, days to come do nothing, a planned day
  wears no ring, and the Workout tab has no "Planned for today" card. The plans
  stay on the device, inert, and are where they were when it comes back on. A
  plan is no workout: it counts in nothing, on or off, and only starting it on
  its day makes one.
- Coaching (#566) is two features, because it is two people's choices. **Coach
  people** (`Feature.coachPeople`) has no ask, as Past workouts had none before
  #618, and is the first switch that depends on the account: during the beta it shows only for an
  account holding the `coach` entitlement, which the server grants by hand. Off,
  or without the entitlement, Profile has no Coaching button and a link into the
  space lands on Profile. **Your coach** (`Feature.yourCoach`) is asked when an
  invitation arrives (#553), and shows in Settings › Features only once asked.
  It is also the first answer the server writes: accepting an invitation turns
  `extra.features.yourCoach` on, so the key is the server's as much as the app's.
  The coaches themselves, what each one sees and who is blocked are on
  Settings › People (#819), which is there whatever the switch says once an
  invitation has asked: leaving a coach never needs the feature on.

- Pushes (#567) have **no switch of their own**: they are opt-in through the
  features that push, today the two coaching ones. With both off there is no
  FCM token on the device, nothing is registered with the server, and no
  Android channel shows in the system's settings; turning one off drops the
  token. The OS's notification permission is asked by the first thing that
  would push (a coach's first invitation sent, a student's invitation
  accepted, a message sent from a device that did neither), after that
  feature's own yes, and once per install whichever comes first. Settings › Notification settings
  opens the app's own page only while pushes run, and the system's otherwise,
  as it always did.

- Device keys for end-to-end encryption (#555) follow the push client's rule
  exactly: an account and a coaching switch on, no switch or ask of their own.
  Until then no key is made and nothing reaches `/keys`. Turning the switches
  off stops them and keeps the keys on the device, inert, so turning back on is
  the same device; it never removes the device from the server. The keys live
  in the Keychain or the Keystore, this device only and out of every backup.

- Body (`Feature.body`, #910) is offered on Profile **once Apple Health or
  Health Connect holds a weighing**, the moment that marks someone who tracks
  their body, **or once a coach's check-in schedule arrives**, when the offer
  says so and its yes turns on the reminders of every schedule it was about.
  Nobody else is asked; the switch is in Settings › Features for them, and
  only where the device can keep an account's keys. Whether the first reach
  for the card should ask too is open for the Body redesign.
  A coach's side of check-ins is Coach people's, not Body's: its section,
  editor and pushes need no Body switch, and its own fields are kept in its
  schedules, never in the coach's Body store.

### Default on

Programs (`Feature.programs`, #340) was the first feature **on until the
user turns it off**, rather than off until they say yes: it is too large a part
of the app to hide behind an ask. `Feature.defaultOn` marks it. Never answered,
it reads as on, so its in-context offer (#345) was retired and nothing ever
asks. Everything else in the contract holds: the switch in Settings › Features
is live both ways, an explicit off stays off and the app looks as if Programs
had never been built, and the data stays whole either way. The default is not
an answer: only a switch the user actually flipped syncs to the account.

One exception crosses two switches (#593): with Programs off and Your coach
on, a program a coach sent (`Program.coachId`) is shown and runs as Programs
would run it — its band, its page, its plan, its growth, its calendar —
because a no to Programs is never asked again, and the student would otherwise
never see it. Their own programs, the library and every way of making one stay
Programs'. `Preferences.programShown` is the one rule every surface asks;
`Programs.shown` is the programs as it lets them be seen.

Sets a week (`Feature.weeklySets`, #526) is the second, and the first core
feature made a choice after it shipped: the profile card was core under #341,
and feedback from experienced lifters asked for a way to turn it off. Default
on keeps it where everyone already had it, and the switch removes it.
Example templates (`Feature.sampleTemplates`, #528) followed for the same
reason. Off, the Workout tab ends with the user's own templates, and neither
the assistant nor a pinned shortcut can name a sample. Off is the UI only: the
samples are still fetched and kept, and a copy made from one is the user's own
template either way.

The Exercises tab (`Feature.exercisesTab`, #608) is the first switch that
takes a core surface away rather than adding one: on by default, never asked,
and off leaves the navigation bar with three tabs, reflowed as if the fourth
had never been there. Its branch stays in the router, so turning it back on
finds the tab where it was left, and a way into it (a shared exercise link,
the archive) opens the same page over the screen on view while it is off.
The other home screens follow the same switch family as they become
optional.

## Answers follow the account

A signed-in account's answers sync. Each device keeps its own copy, which is
what the app reads, and the account's settings carry one too, under
`extra.features`: `{"muscleMap": {"on": true, "at": "…"}}`. `SettingsSync`
(heart_state) reconciles the two when the account arrives at sign-in and
whenever an answer is given, and the later answer wins on both sides. So a
second phone never asks a question the first one already heard.

- **Only real answers travel.** An unanswered offer and the notice after a no
  stay on the device that showed them.
- **Anonymous sessions stay on the device.** Their answers go up when the
  session becomes an account (below).
- **Nothing is deleted on either side.** An entry for a feature this version
  doesn't know passes through untouched.
- **The server merges settings rather than replacing them (heart-api#89).**
  Without that, every sign-in, including every 1.9.0 install, would reset them.
- **Health-backed features** still keep their data device-only
  (`docs/2026-09-05.health-data.md`). An answer is not health data, but check
  before syncing one that would be.

### Answers are the person's, not the device's (#951)

"Features cannot disappear because someone logged in", and no one's answers
reach anyone else. The device's copy belongs to whoever is here: it records
whose answers it holds (`Preferences.answersFor`), and `SettingsSync` hands it
over the moment the session changes, before the account has been read.

1. **Anonymous use, then sign-up.** The session's answers are the new
   account's, and go up to it.
2. **Anonymous use, then sign-in to an existing account.** The two merge
   once the account's answers on the server are read
   (`Preferences.settleAnswers`): where only one side answered, that answer;
   where both said the same, the later, options included; where they
   disagree, yes wins, so a feature the person is using never switches off on
   a sign-in. A yes the account didn't have goes up to it. After the merge
   the later answer wins again, as between any two devices, and two answers
   given at the same time settle on yes.
3. **Another account was here before.** Its answers never reach the next
   one: the next account starts from its own answers on the server, or never
   asked if it has none. Offers and the "you can turn this on in Settings"
   notice follow the same rule: an offer the last person left unanswered is
   not the next one's no, and the notice is once per person, not once per
   device.
4. **Signed out, anonymous again.** The session starts never asked, like a
   new phone: a default-on feature the last person switched off reads as on.
   Whatever it answers is its own, and carries into the account it becomes
   under rule 1 or 2. "Erase my data" in an anonymous session starts the next
   one over the same way.

The last person's answers are not deleted on sign-out: they are set aside on
the device under the account's uid, so that account signing back in here
finds them at once, before the server is read, and an answer it had not yet
written up is not lost. "Erase my data" and account deletion drop them with
the account's other keys (`Preferences.forgetUser`). A device from before
#951 has no owner on record, and its answers are taken as the present
session's, as they always were.

While a signed-in account is being read (or its read fails), nothing is
compared or written up: the device neither pushes a blank nor anyone else's
answers. Nothing is offered, since the account may have answered. Features
read as the session left them, default-on ones included, so nothing the
person is using disappears on a sign-in, offline or not; yes shows where the
session or the account's copy on this device said it. A feature the account
had switched off may show until the read lands, and the merge then settles
it. An answer given in the meantime is the new person's, and goes up once the
read lands.

## Options (#213)

Some features have parts the user can leave out — the muscle map's figures,
breakdown and heatmap. They are `FeatureOption`s, and they live under the
feature's switch in Settings › Features, unfolded only while it is on. Since
#819 that is one row under the switch, naming the parts kept, which opens them
as checkboxes: a feature with five parts no longer pushes the next switch off
the page.

- **No second ask.** Turning a feature on is the yes, and it turns on in full:
  every option selected. Turning it on again later selects them all again; it
  does not restore an earlier choice.
- **Leaving out the last one turns the feature off.** Choosing none is not a
  state; it is the switch.
- **An add-on is not a part.** Some options are something the feature adds,
  not a piece of it: Programs' calendar (#391) is one. It is selected with the
  feature like any option, but leaving it out leaves the feature on. An
  add-on that needs an OS permission asks for it when the user first uses it,
  never when the feature turns on.
- **Live, both ways,** like the switch. A part left out is not built, and the
  screen closes up around the rest: every combination has its *without*.
- **The data layer's rule holds.** Off, the choice is kept, stored and unused.
  It travels with the answer (`FeatureRecord.without`, the `"without"` list in
  `extra.features`), so changing options is a new answer at a new time, and
  the later one wins.
- **Only the switch is an analytics event.** Options send nothing.
- **Notes** can unfold there too: a line a control would not say, such as the
  watch app's pointer to Apple's own Always On setting, which Heart does not
  duplicate.

## Still open (#138)

- Do existing users see the ask for a feature that shipped in an update, or
  only when they first reach it? Rule 1 says when they first reach it.
