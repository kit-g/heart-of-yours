# House style

What the linter cannot say. `make lint` enforces the mechanical part
(`analysis_options.yaml`: trailing commas, const, single quotes, null-aware
elements, declaring parameters…); this page is the rest — the shapes that get a
change sent back even when analysis is clean. Each entry is a no-no and the
form that replaces it. Add to it when a review finds a new one.

## Control flow

**No multi-line ternaries, and no negative framing.** A `?:` is fine when it
fits on one line. Anything longer, or anything shaped `x != null ? a : b`, is a
`switch` expression with the positive case first — it reads top-down and
matches on the value's shape.

```dart
// no
final g = accent != null
    ? solid(accent)
    : fallback();

// yes
final g = switch (accent) {
  Color c => solid(c),
  null => fallback(),
};
```

A one-line `??` fallback is fine.

**A ternary when the whole choice fits in half a line.** A `switch` on a bare
`bool` whose arms are two small values says nothing a condition could not, at
four times the length.

```dart
// no
final retyped = switch (type == current) {
  true => SetType.normal,
  false => type,
};

// yes
final retyped = type == current ? SetType.normal : type;
```

The `switch` on a `bool` stays when its arms carry more than a value: a
`loading` flag choosing between a spinner and the content is two states, each a
widget, and reads better as two arms than as one squeezed condition.

```dart
child: switch (loading) {
  true => const Center(child: CircularProgressIndicator()),
  false => _HistoryList(workouts: workouts),
},
```

**Functional first, loops last.** Walk a collection with `Iterable` methods —
`map`, `where`, `indexed`, `fold`, `expand` — or a collection-`for` over it;
`List.generate` / `Iterable.generate` when there is only a count. A C-style
`for (var i = 0; i < n; i++)` is not how this codebase walks anything.

```dart
// no
for (var i = 0; i < screens; i++) _Dot(active: i == page),

// yes
...screens.indexed.map((e) => _Dot(active: e.$1 == page)),
...List.generate(screens, (i) => _Dot(active: i == page)),
```

The one place an index loop earns its keep is index *arithmetic* — bucketing a
series into `n` slices — and even then it lives in a small helper, not in a
`children:` list.

**No sacrificial accumulator.** A collection declared empty only so a loop can
fill it is a `map`/`where`/`expand`/`fold` with extra steps. Comprehensions are
welcome — a collection-`for` inside a literal is the expression itself — until
they need a throwaway variable to build into.

```dart
// no
final names = <String>[];
for (final each in exercises) {
  names.add(each.name);
}

// yes
final names = exercises.map((each) => each.name).toList();
final names = [for (final each in exercises) each.name];
```

**Name every value of our own enums.** A `_ =>` or `default:` arm over
`Category`, `Target`, `SetType` and the like gives up the analyzer's
exhaustiveness check. That check is what lists every place a new value has to
be handled: `Category.weightedDistance` arrived with nine compile errors, plus
every wildcard that had already decided for it without anyone looking. List
every value, even in a long `||` arm. A wildcard is fine over a *shape*, such as a map
pattern, a record of measurements, or a nullable value. It is not fine over an
enum we extend.

```dart
// no
final lifted = switch (exercise.category) {
  .barbell || .dumbbell || .machine => true,
  _ => false,
};

// yes
final lifted = switch (exercise.category) {
  .barbell || .dumbbell || .machine => true,
  .repsOnly || .cardio || .duration || .weightedDistance || .weightedDuration => false,
};
```

**`async`/`await`, not `.then` chains.** An `await` costs about 90 ns more than
`.then` (measured AOT, 2026-11-21), which is nothing against a request's
milliseconds. In exchange the VM's async stack traces follow `await` back up
through every caller, so a Sentry report shows who asked. A `.then` callback runs
from the microtask queue and its trace starts there. An `async` function also
turns a synchronous throw into a failed future, so its caller has one error
path. Keep `.then` only where a sync context starts work it doesn't wait for
(`unawaited(x.then(...))` in `initState`, say). A future that only ever completes
with null is `Future<void>`.

```dart
// no
Future<String?> undoAccountDeletion() {
  return put(Router.accounts, body: body).then((_) => null);
}

// yes
Future<void> undoAccountDeletion() async {
  await put(Router.accounts, body: body);
}
```

## Naming and notation

- **Dot-shorthand for constructors**, not only enums, wherever the type is
  inferred: `const .only(left: 16)`, `.circular(8)`, `mainAxisAlignment:
  .center`. Not `EdgeInsets.only(...)` when the parameter already says
  `EdgeInsetsGeometry`.
- **No `k`-prefixed constants.** `historyChartLeftAxisSize`, not
  `kHistoryChartLeftAxisSize`.
- **Private by default.** Helpers, widgets and constants are `_named` unless
  something outside the file needs them. Do not pollute a library's namespace
  to make a test easier; test through the public surface.
- **Nullable parameters are never `required`.** `Color? color` that every
  caller must pass as `null` is wrong — make it optional and omit it at call
  sites.
- Identifiers name the *thing*: an exercise is its `id`, never its `name`
  (names are localized display copy — see "Copy").
- **SQL is a constant in `heart_db`'s `sql.dart`**, written as a multi-line
  string with one column or condition per line, and read as `sql.name`. Never
  a query built from adjacent string fragments inside a method.
  What a constant can't carry is a function in `sql.dart` itself, beside
  the constants, never in a method: a fragment for an alias the caller names
  (`setMultiplier`, `timeLeftOut`, `leaveOutDiscarded`), a list of
  placeholders as long as the ids (`heldExercises`), or a row's own columns
  (`upsertExercise`: an exercise row is written by three writers with three
  column sets). A new write of an exercise row takes `upsertExercise` and
  adds its own constant for anything beyond the row (`markExerciseMade`,
  `numberExercise`); it doesn't build another.

## State

**No `setState`.** It repaints the whole `State`'s subtree for a change that
usually touches one widget. Hold the value in a `ValueNotifier` (or a
`ChangeNotifier`) on the `State`, dispose it, and wrap only the widgets that
depend on it in a `ValueListenableBuilder`. Several values driving the same
widgets: one `ListenableBuilder` over `Listenable.merge([...])`, not nested
builders. A plain field is fine only for something that must *not* cause a
frame.

App-level state lives in the `heart_state` notifiers and is read through
`X.of(context)` (no rebuild) or `X.watch(context)` (rebuild); `Selector` when
one field is enough.

## Copy

**Presentation owns copy.** A model, a state class, an enum in `shared/`
carries an identifier — `horizontal_press`, `moderate` — never words. The
presentation layer turns it into copy next to the localizations, via an
extension taking `L`. `shared/heart_state` cannot reach `L` at all, so any
string built there is permanently unlocalizable.

Every user-facing string, tooltips and semantic labels included, is an `L`
getter that went through the translations workflow (`translations` skill):
hand-edit `intl_en.arb` only; every other locale flows through the CSV, one
row at a time. A literal in a widget is a finding.

## Widgets and layout

- **Measure, and cap.** Pages measure `LayoutBuilder` constraints, never
  `MediaQuery.sizeOf`, and cap what they fill: `readableWidth`, `columnsFor`,
  `dialogWidth`. See CLAUDE.md, *Large screens*, for the failures this
  prevents.
- **Every control announces itself** — a `tooltip` or a `Semantics` label, and
  it is copy, so it is an `L` getter. Screens keep their row in the
  `test/a11y.dart` matrix honest (`docs/a11y.md`).
- **Material defaults are not decisions.** Stock colours, densities and
  shapes get called out in review; contrast and affordance are chosen. Buttons
  are the `PrimaryButton` family and the theme's tokens, not ad-hoc
  `ElevatedButton`s with inline colours.
- **No outlined button.** Material's `OutlinedButton` is not drawn in the
  app: a page's way on is `PrimaryButton` (wide, as a workout's Add exercises
  and a program's Add a session are), a side action or a Retry is
  `QuietButton`. The sign-in screen's provider buttons are the one exception.
- **A page explains itself in an `InfoPlaque`** (`widgets/info_plaque.dart`)
  when the explanation stands on its own on the page: why something is
  locked, who can read this, what went wrong and how to put it right. Words
  on the fill, a glyph before them, an action or two at its bottom right; the
  kind (`note`, `ask`, `wrong`) only colours the glyph. Never a hand-laid
  `Row` of an icon and grey text. A line of helper text stays plain when it
  belongs to one control (the sentence under a switch, a field's hint, a
  row's subtitle) or is a whole empty state (a centred glyph, title and
  body). Its actions are the one outlined button the app draws.
- **16 on both sides.** A page's content, its list rows and its buttons start
  and end 16 from the edge: the theme gives `ListTile` that, where Material's
  own row ends at 24. A trailing `IconButton` draws its glyph 12 inside its
  48, so its row ends at 4 and the glyph still sits on the 16. Anything else
  is a special case, and says why in a comment.
- **Ink goes end to end, or it is rounded.** A tappable row's highlight
  either spans the screen edge to edge, or, where the rows are capped and
  centred short of both edges (a tablet's readable column), it takes the card
  corner (12). Never a square slab that stops short of both edges. In
  Settings, `_InkInset` gives a capped column's `ListTile`s that shape.
- **No tall text button.** A `TextButton` stretched to 48pt with `minimumSize`
  is not drawn anywhere: a dialog's way out, a Retry, a page's side action is
  `QuietButton`, and the action beside it `PrimaryButton.shrunk` with a
  `hitHeight`: the Goals header's pair. Both draw 32pt and answer taps over 48.
  `make lint` fails on a hand-set `minimumSize`.
- **Pick-one-of-a-few is `SettingSwitcher`** (`widgets/setting_picker.dart`):
  the native-ish sliding control Settings uses for Imperial/Metric, Cupertino
  on Apple platforms. Not Material's rounded `SegmentedButton`, which reads as
  a different app.
  Its segments have to fit one row at the largest text in every language;
  when they don't (four groupings in Russian on a 360dp phone), the row shows
  the value at its end and opens a `showMenu` of the choices from it, as the
  API token purpose and the picker grouping rows do. The value is `MenuValue`
  (`widgets/menu.dart`), which caps its width so the title keeps the rest of
  the row; key it and anchor the menu on the key's context.
- **A snackbar is `snack`** (`core/utils/visual.dart`), never a bare
  `SnackBar`: with an action, Flutter's `persist` defaults to true and the bar
  stays until tapped — an Undo that followed the user through a workout.
- **Absent, not dead.** A control that cannot work in the current state (no
  account, no server) is left out, not rendered disabled or made to fail on
  tap — a row that apologises when tapped is a reminder in disguise. The
  exception is a primary action whose absence would leave the user guessing
  why (a library program's Start when its sessions don't fit the template
  allowance): it stays, disabled, with the reason and the way out beside it.
  So does a form's way on: a dialog's Save or Make a link is there from the
  start and disabled until the form can be sent, never appearing as the user
  types.

## UX

The governing rule is **annoy the user as little as possible**. It settles
most design arguments:

- No confirm dialog for a reversible action; no dialog at all where a live,
  undoable change will do. The dialog is itself the annoyance.
- No nags, banners, or reminders. A feature that needs an account explains
  itself in the one place that opens it, once.
- Refuse an ambiguous action rather than guess behind a confirmation.
- When a control needs a footnote to be understood, change the control, not
  the footnote.
- Prefer visible, clearable, session-scoped state to a persistent setting
  that becomes invisible three months later.
- **Symbols over words.** An action with a glyph of its own is an icon
  button named by its tooltip, not a labelled button, and sibling actions
  take one form: never one glyph beside two labels. Say a thing once per
  screen; a clarification is a tooltip, not a line of text.
- **One thing, one widget.** A kind of thing looks like itself on every
  screen that lists it, as it has one glyph. A program is `ProgramCard`
  (`presentation/widgets/program_card.dart`) wherever one is shown as a
  thing to open: build that, with the screen's own extras in its slots,
  rather than a new card or row. Before a new summary widget for a thing,
  look for the one it already has.

## Comments and leftovers

Comments say *why* — the constraint, the bug this shape avoids, the thing
that looks redundant and isn't. Not what the next line does. No
`TODO(agent)`, no commented-out code, no `debugPrint` left behind; a genuine
open end goes in the handoff, not the source.

**A divider comment is a missing file.** `// ---- connections ----` inside a
class or a test file means the file holds more than one thing: split it, one
domain to a file, as `heart_api`'s routes are (`lib/src/routes/`, a mixin
each, #584). When a growing file needs a heading to be readable, the heading
is the new file's name.
