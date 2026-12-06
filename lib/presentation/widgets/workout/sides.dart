part of 'workout_detail.dart';

const _sidesFeature = Feature.setSides;

/// Which sides the set did, picked in its number's popup (#624).
final class _SidesChoice extends _SetChoice {
  final SetSides sides;

  const new(this.sides);
}

/// The row that stands for the feature before it is on: picking it is asking
/// for it, and opens the one offer.
final class _SidesAsked extends _SetChoice {
  const new();
}

/// What the set-number popup has to say about sides, for [set]: nothing on an
/// exercise that isn't done one side at a time or a screen that only shows
/// sets, the choice while the feature is on, and the offer's row for the
/// session the feature is first seen in (`docs/opt-in.md`).
enum _SidesRow {
  none,
  choice,
  offer;

  static _SidesRow of(BuildContext context, ExerciseSet set, {required bool editable}) {
    if (!editable || !set.exercise.oneSided) return none;
    final preferences = Preferences.of(context);
    return switch ((preferences.isOn(_sidesFeature), preferences.shouldOffer(_sidesFeature))) {
      (true, _) => choice,
      (false, true) => offer,
      (false, false) => none,
    };
  }
}

/// Sides in the set-number popup: left, both, right, in the app's one
/// pick-one control. Its own entry rather than a [PopupMenuItem], because it
/// is three choices, each closing the popup with itself.
class _SidesEntry extends PopupMenuEntry<_SetChoice> {
  final ExerciseSet set;

  const new({required this.set});

  @override
  double get height => 48;

  @override
  bool represents(_SetChoice? value) => false;

  @override
  State<_SidesEntry> createState() => _SidesEntryState();
}

class _SidesEntryState extends State<_SidesEntry> {
  @override
  Widget build(BuildContext context) {
    final ThemeData(:colorScheme) = Theme.of(context);
    final l = L.of(context);

    Widget segment(SetSides sides) {
      return Semantics(
        key: WorkoutDetailKeys.setSidesOption(sides),
        label: sides.copy(l),
        excludeSemantics: true,
        child: Text(sides.letters(l)),
      );
    }

    return Container(
      width: _setTypeMenuWidth,
      // the hairline that sets what was done apart from what the set is
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: colorScheme.outlineVariant, width: .5)),
      ),
      padding: const .symmetric(horizontal: 12, vertical: 8),
      // the glyph and the letters say it; the word is the screen reader's
      child: Semantics(
        container: true,
        label: l.setSides,
        child: Row(
          spacing: 12,
          children: [
            SizedBox(
              width: 20,
              child: Icon(_sidesFeature.icon, size: 18, color: colorScheme.onSurfaceVariant),
            ),
            Expanded(
              child: Align(
                alignment: .centerLeft,
                child: SettingSwitcher<SetSides>(
                  value: widget.set.sides,
                  children: {
                    for (final sides in const [SetSides.left, SetSides.both, SetSides.right]) sides: segment(sides),
                  },
                  // the side it already is changes nothing, on either
                  // platform: Android's buttons report that tap, and a word
                  // this build cannot read would be written over by it
                  onValueChanged: (sides) => switch (sides) {
                    final SetSides sides when sides != widget.set.sides => Navigator.of(
                      context,
                    ).pop(_SidesChoice(sides)),
                    SetSides _ || null => null,
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The popup's row while the feature has only been seen: one line, and the
/// tap that asks.
PopupMenuItem<_SetChoice> _sidesOfferItem(BuildContext context) {
  final ThemeData(:colorScheme, :textTheme) = Theme.of(context);
  return PopupMenuItem<_SetChoice>(
    key: WorkoutDetailKeys.setSidesOffer,
    value: const _SidesAsked(),
    padding: .zero,
    child: Container(
      width: _setTypeMenuWidth,
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: colorScheme.outlineVariant, width: .5)),
      ),
      padding: const .symmetric(horizontal: 12, vertical: 10),
      child: Row(
        spacing: 12,
        children: [
          SizedBox(
            width: 20,
            child: Icon(_sidesFeature.icon, size: 18, color: colorScheme.onSurfaceVariant),
          ),
          Expanded(child: Text(L.of(context).setSidesOffer, style: textTheme.titleSmall)),
        ],
      ),
    ),
  );
}

/// The one ask for the feature, from its row in a set's popup. Yes turns it
/// on; the caller opens the popup again, now with the choice in it.
Future<bool> _askForSides(BuildContext context) {
  final L(:setSidesOfferTitle, :setSidesOfferBody) = L.of(context);
  return askInSheet(
    context,
    _sidesFeature,
    icon: _sidesFeature.icon,
    title: setSidesOfferTitle,
    body: setSidesOfferBody,
    offerKey: WorkoutDetailKeys.setSidesAsk,
    acceptKey: WorkoutDetailKeys.setSidesAccept,
    declineKey: WorkoutDetailKeys.setSidesDecline,
  );
}

/// The one side [set] did, on an exercise done one side at a time. Null for
/// both sides, which needs no mark. Said whatever the feature's switch: the
/// set counts once either way (`docs/opt-in.md`, the stated exception), and a
/// halved number with nothing beside it would be a wrong one.
SetSides? _markedSide(ExerciseSet set) {
  if (!set.exercise.oneSided) return null;
  return switch (set.sides) {
    .both => null,
    .left || .right => set.sides,
  };
}

/// Copy for a [SetSides]; the model carries the wire word only.
extension SetSidesCopy on SetSides {
  String copy(L l) {
    return switch (this) {
      .both => l.setSidesBoth,
      .left => l.setSidesLeft,
      .right => l.setSidesRight,
    };
  }

  /// What the choice shows: a side's letter, and the two of them for both.
  String letters(L l) {
    return switch (this) {
      .both => '${l.setSidesLeftLetter}+${l.setSidesRightLetter}',
      .left => l.setSidesLeftLetter,
      .right => l.setSidesRightLetter,
    };
  }
}
