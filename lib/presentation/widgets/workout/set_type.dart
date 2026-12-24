part of 'workout_detail.dart';

/// The menu's one width, open explanation or not: wide enough to wrap a short
/// paragraph, and fixed so the help buttons stay where the finger left them
/// when a row grows. A multiple of 56, the step a popup menu rounds its width
/// up to, or the rows stop short of its right edge.
const _setTypeMenuWidth = 224.0;

/// The set's place in its exercise, and the way to say what kind of set it was
/// (#151). A plain set shows its number, a warm-up, drop or failure set its
/// letter. Tapping it opens the types, in the same popup the workout's options
/// use; picking the one the set already is makes it a plain set again, so the
/// menu never needs a fourth row.
///
/// Without [onSetType] (a screen that does not type sets) it is the number
/// alone, not a button that does nothing.
class _SetTypeButton extends StatefulWidget {
  final ExerciseSet set;
  final int number;
  final Color fill;
  final void Function(ExerciseSet, SetType)? onSetType;

  /// Rates the set, or clears its rating (#234). With it, and RPE on, the
  /// popup carries the ratings under the types.
  final void Function(ExerciseSet, double?)? onSetRpe;

  /// Says which sides the set did (#624). With it, on an exercise done one
  /// side at a time and with the feature on, the popup carries the choice.
  final void Function(ExerciseSet, SetSides)? onSetSides;

  /// Sets what the set aims for (#173). With it, the popup ends on a row that
  /// opens the target's dialog: a template's editor, not a workout.
  final void Function(ExerciseSet, SetTarget?)? onSetTarget;

  /// Where the set stands in a drop set (#614): the set its drops hang off,
  /// or one of the drops, which shows the rail and no letter.
  final _DropPlace drop;

  /// Adds a drop after the set's effort. With it, the popup carries the row.
  final VoidCallback? onAddDrop;

  const new({
    super.key,
    required this.set,
    required this.number,
    required this.fill,
    this.drop = .none,
    this.onAddDrop,
    this.onSetType,
    this.onSetRpe,
    this.onSetSides,
    this.onSetTarget,
  });

  @override
  State<_SetTypeButton> createState() => _SetTypeButtonState();
}

class _SetTypeButtonState extends State<_SetTypeButton> with HasHaptic<_SetTypeButton> {
  /// Where the popup opens from: just under the set's number.
  final _anchor = GlobalKey();

  /// The type whose explanation is open under its row, if any. Closed again
  /// with the menu, so the next opening starts as short as it can be.
  final _explained = ValueNotifier<SetType?>(null);

  /// Whether the RPE scale is unfolded in the popup; folded with it too.
  final _rpeExplained = ValueNotifier(false);

  @override
  void dispose() {
    _explained.dispose();
    _rpeExplained.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData(:textTheme, :brightness, :colorScheme) = Theme.of(context);
    final l = L.of(context);
    final ExerciseSet(:setType) = widget.set;
    // a program's supplemental set (#349): after the main ones, never judged
    final supplemental =
        setType == .normal && (widget.set.target?.supplemental ?? false) && _Plan.of(context, listen: true).shown;

    final label = switch ((setType, supplemental)) {
      (.normal, true) => Text(
        l.supplementalSetLetter,
        style: textTheme.titleSmall?.copyWith(color: colorScheme.tertiary, fontWeight: .w700),
      ),
      (.normal, false) => Text('${widget.number}'),
      _ => Text(
        setType.letter(l),
        style: textTheme.titleSmall?.copyWith(
          color: setType.color(brightness),
          fontWeight: .w700,
        ),
      ),
    };

    // the one side the set did, said quietly beside its number (#624)
    final side = markedSide(widget.set);
    // and in a template, the effort its target asks for (#765)
    final reserve = switch ((widget.onSetTarget, widget.set.target?.rir)) {
      (_?, final num rir) => rir,
      _ => null,
    };
    final hangs = widget.drop == .middle || widget.drop == .last;
    final marks = [
      if (side case final SetSides side)
        Text(
          side.letters(l),
          key: WorkoutDetailKeys.setSideMark(widget.set.id),
          style: textTheme.labelSmall?.copyWith(color: colorScheme.onSurfaceVariant, fontWeight: .w700),
        ),
      if (reserve case final num reserve)
        Text(
          l.setReserveMark(NumberFormat('#.#').format(reserve)),
          key: WorkoutDetailKeys.setReserveMark(widget.set.id),
          style: textTheme.labelSmall?.copyWith(color: colorScheme.primary, fontWeight: .w700),
        ),
    ];
    final numbered = SizedBox(
      width: _setColumnWidth,
      height: _fixedButtonHeight,
      child: Center(
        child: switch (marks) {
          // a drop hanging off its set is the rail alone: no letter, no number
          [] when hangs => const SizedBox.shrink(),
          [] => label,
          // scaled down before it runs out of the column: two digits and a
          // letter at a large text size
          _ => FittedBox(
            fit: .scaleDown,
            child: Row(
              mainAxisSize: .min,
              crossAxisAlignment: .start,
              spacing: 2,
              children: [
                // a drop on its rail says its side, and still no letter
                if (!hangs) label,
                ...marks,
              ],
            ),
          ),
        },
      ),
    );
    // through the rows' own padding, so the rail runs unbroken from the
    // set's number to the middle of its last drop
    final rail = switch (widget.drop) {
      .none => null,
      .lead => (top: _fixedButtonHeight, bottom: -_dropRailReach),
      .middle => (top: -_dropRailReach, bottom: -_dropRailReach),
      .last => (top: -_dropRailReach, bottom: _fixedButtonHeight / 2),
    };
    final face = switch (rail) {
      null => numbered,
      (:final top, :final bottom) => Stack(
        clipBehavior: .none,
        alignment: .center,
        children: [
          Positioned(
            top: top,
            bottom: bottom,
            child: IgnorePointer(
              child: switch ((widget.drop, side)) {
                // the last drop's piece turns toward its fields at its
                // middle: the effort ends here. A side mark sits there, and
                // the hook would strike through it, so a marked drop keeps
                // the plain line
                (.last, null) => CustomPaint(
                  key: WorkoutDetailKeys.dropRail(widget.set.id),
                  size: const .fromWidth(2 * _dropHookLength),
                  painter: _DropHookPainter(
                    colorScheme.outlineVariant,
                    rtl: Directionality.of(context) == .rtl,
                  ),
                ),
                _ => Container(
                  key: WorkoutDetailKeys.dropRail(widget.set.id),
                  width: 2,
                  color: colorScheme.outlineVariant,
                ),
              },
            ),
          ),
          numbered,
        ],
      ),
    };
    // said after the set's kind, where a reader hears it
    final sided = [
      if (side case final SetSides side) ', ${side.copy(l)}',
      if (reserve case final num reserve) ', ${l.planReserve(reserve)}',
    ].join();

    final onSetType = widget.onSetType;
    if (onSetType == null) {
      return Semantics(
        value: switch ((setType, supplemental, side)) {
          (.normal, true, _) => '${l.supplementalSet}$sided',
          (.normal, false, final SetSides side) => side.copy(l),
          (.normal, false, null) => null,
          _ => '${setType.copy(l)}$sided',
        },
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: hangs ? Colors.transparent : widget.fill,
            borderRadius: const .all(.circular(8)),
          ),
          child: face,
        ),
      );
    }

    void open() => _open(onSetType);

    // one node that says it all: which set, what kind, and that it opens the
    // types — a merge of the tooltip and the button's own node left the
    // tappable one unlabelled
    return Semantics(
      container: true,
      button: true,
      excludeSemantics: true,
      label: switch ((setType, supplemental)) {
        (.normal, true) => '${l.setType} ${widget.number}: ${l.supplementalSet}$sided',
        (.normal, false) => '${l.setType} ${widget.number}$sided',
        _ => '${l.setType}: ${setType.copy(l)}$sided',
      },
      onTap: open,
      child: Tooltip(
        key: _anchor,
        message: l.setType,
        excludeFromSemantics: true,
        child: PrimaryButton.shrunk(
          margin: .zero,
          backgroundColor: hangs ? Colors.transparent : widget.fill,
          onPressed: open,
          child: face,
        ),
      ),
    );
  }

  /// The types a set can be marked as; [SetType.normal] is what un-marking
  /// one leaves.
  static const _typed = [SetType.warmup, SetType.drop, SetType.failure];

  Future<void> _open(void Function(ExerciseSet, SetType) onSetType) async {
    final ExerciseSet(setType: current, rpe: rated) = widget.set;
    final preferences = Preferences.of(context);
    final onSetRpe = preferences.isOn(.rpe) ? widget.onSetRpe : null;
    // the "+" says what it is where it is tapped: a line, not a choice
    final supplemental = current == .normal && (widget.set.target?.supplemental ?? false) && _Plan.of(context).shown;
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final onSetSides = widget.onSetSides;
    final sides = _SidesRow.of(context, widget.set, editable: onSetSides != null);
    // seeing the row is being shown the offer: it stays for this session
    if (sides == .offer) preferences.markOffered(_sidesFeature);
    final picked = await showMenu<_SetChoice>(
      context: context,
      position: _anchor.position(),
      items: [
        if (supplemental)
          PopupMenuItem<_SetChoice>(
            key: WorkoutDetailKeys.supplementalExplained,
            enabled: false,
            child: Text(
              L.of(context).supplementalSetExplained,
              style: textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
            ),
          ),
        ..._typed.map((type) => _item(type, selected: type == current)),
        if (onSetRpe != null) _RpeEntry(set: widget.set, explained: _rpeExplained),
        ...switch (sides) {
          .choice => [_SidesEntry(set: widget.set)],
          .offer => [_sidesOfferItem(context)],
          .none => const <PopupMenuEntry<_SetChoice>>[],
        },
        // after what the set is, the one row that adds to it
        if (widget.onAddDrop != null) _addDropItem(),
        if (widget.onSetTarget != null) _targetItem(),
      ],
    );
    _explained.value = null;
    _rpeExplained.value = false;
    if (!mounted) return;

    switch (picked) {
      case _TypeChoice(:final type):
        buzz();
        // the type a set already is makes it plain again
        final retyped = type == current ? SetType.normal : type;
        Analytics.of(context).setTypeChanged(type: retyped);
        onSetType(widget.set, retyped);
      case _DropAdded():
        buzz();
        widget.onAddDrop?.call();
      case _RpeChoice(:final rpe):
        buzz();
        // and the rating it already has clears it
        onSetRpe?.call(widget.set, rpe == rated ? null : rpe);
      case _RpeCleared():
        buzz();
        onSetRpe?.call(widget.set, null);
      case _SidesChoice(:final sides):
        buzz();
        onSetSides?.call(widget.set, sides);
      case _SidesAsked():
        // yes goes straight on: the popup again, with the choice in it
        if (await _askForSides(context) && mounted) await _open(onSetType);
      case _TargetChoice():
        await _openTarget();
      case null:
        return;
    }
  }

  _Cells _cells() {
    final ExerciseSet(:exercise, :category) = widget.set;
    return _Cells(Preferences.of(context), Exercises.of(context).unitFor(exercise.id), category);
  }

  /// "Add drop" (#614): the next drop of this set, straight after the last.
  PopupMenuItem<_SetChoice> _addDropItem() {
    return PopupMenuItem<_SetChoice>(
      key: WorkoutDetailKeys.addDrop,
      value: const _DropAdded(),
      padding: .zero,
      // the theme read where the row is drawn, not where the popup was opened
      // from: the row follows a change of theme while it is open
      child: Builder(
        builder: (context) {
          final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
          return Container(
            width: _setTypeMenuWidth,
            padding: const .symmetric(horizontal: 12, vertical: 10),
            child: Row(
              spacing: 12,
              children: [
                SizedBox(
                  width: 20,
                  child: Icon(Icons.subdirectory_arrow_right_rounded, size: 18, color: colorScheme.onSurfaceVariant),
                ),
                Expanded(child: Text(L.of(context).addDrop, style: textTheme.titleSmall)),
              ],
            ),
          );
        },
      ),
    );
  }

  /// The popup's last row: what the set aims for, and the way to change it.
  PopupMenuItem<_SetChoice> _targetItem() {
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final l = L.of(context);
    final summary = _cells().summary(widget.set);

    return PopupMenuItem<_SetChoice>(
      key: WorkoutDetailKeys.setTarget,
      value: const _TargetChoice(),
      padding: .zero,
      child: Semantics(
        label: switch (summary) {
          final String summary => l.setTargetSummary(summary),
          null => l.setTarget,
        },
        excludeSemantics: true,
        child: Container(
          width: _setTypeMenuWidth,
          // the hairline that sets the plan apart from what the set is
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: colorScheme.outlineVariant, width: .5)),
          ),
          padding: const .symmetric(horizontal: 12, vertical: 10),
          child: Row(
            spacing: 12,
            children: [
              SizedBox(
                width: 20,
                child: Icon(Icons.track_changes_rounded, size: 18, color: colorScheme.onSurfaceVariant),
              ),
              Text(l.setTarget, style: textTheme.titleSmall),
              // a load and a range ("132.3 · 6–10") outgrow the popup's width;
              // the dialog behind the row has the whole of it
              Expanded(
                child: switch (summary) {
                  final String summary => Text(
                    summary,
                    textAlign: .end,
                    maxLines: 1,
                    overflow: .ellipsis,
                    style: textTheme.bodyMedium?.copyWith(color: colorScheme.onSurfaceVariant),
                  ),
                  null => const SizedBox.shrink(),
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openTarget() async {
    final onSetTarget = widget.onSetTarget;
    if (onSetTarget == null) return;
    final l = L.of(context);
    final prefs = Preferences.of(context);
    final ExerciseSet(:exercise, :category) = widget.set;
    final override = Exercises.of(context).unitFor(exercise.id);
    final target = await _showTargetDialog(
      context,
      set: widget.set,
      number: widget.number,
      cells: _cells(),
      label: (column) => _columnLabel(l, prefs, override, category, column),
    );
    if (target == null || !mounted) return;
    buzz();
    onSetTarget(widget.set, target);
  }

  PopupMenuItem<_SetChoice> _item(SetType type, {required bool selected}) {
    final ThemeData(:textTheme, :brightness, :colorScheme) = Theme.of(context);
    final l = L.of(context);

    return PopupMenuItem<_SetChoice>(
      key: WorkoutDetailKeys.setTypeOption(type),
      value: _TypeChoice(type),
      padding: .zero,
      child: Semantics(
        selected: selected,
        child: Container(
          width: _setTypeMenuWidth,
          // the menu's own surface is the fill tone, so the type's hue, faint,
          // is what tells the current one apart
          color: selected ? type.color(brightness).withValues(alpha: .16) : null,
          padding: const .symmetric(horizontal: 12, vertical: 4),
          child: ValueListenableBuilder<SetType?>(
            valueListenable: _explained,
            builder: (context, explained, _) {
              return Column(
                crossAxisAlignment: .start,
                mainAxisSize: .min,
                children: [
                  Row(
                    spacing: 12,
                    children: [
                      SizedBox(
                        width: 20,
                        child: Text(
                          type.letter(l),
                          textAlign: .center,
                          style: textTheme.titleMedium?.copyWith(color: type.color(brightness), fontWeight: .w700),
                        ),
                      ),
                      Expanded(child: Text(type.copy(l), style: textTheme.titleSmall)),
                      IconButton(
                        tooltip: l.aboutSetType(type.copy(l)),
                        visualDensity: .compact,
                        style: IconButton.styleFrom(
                          // the fill tone: the page's own ground is the popup's in light
                          backgroundColor: colorScheme.surfaceContainerHighest,
                          shape: const RoundedRectangleBorder(borderRadius: .all(.circular(8))),
                        ),
                        icon: const Icon(Icons.question_mark_rounded, size: 18),
                        onPressed: () {
                          _explained.value = explained == type ? null : type;
                        },
                      ),
                    ],
                  ),
                  AnimatedSize(
                    duration: const Duration(milliseconds: 180),
                    curve: Curves.easeOut,
                    alignment: .topCenter,
                    child: switch (explained == type) {
                      true => Padding(
                        padding: const .only(top: 2, bottom: 8),
                        child: Text(
                          type.explanation(l),
                          style: textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
                        ),
                      ),
                      false => const SizedBox(width: double.infinity),
                    },
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// A set's place in a drop set (#614).
enum _DropPlace {
  /// No drops, or a drop with no set to hang off.
  none,

  /// The set its drops hang off.
  lead,

  /// A drop with another after it.
  middle,

  /// The effort's last drop, where the rail ends.
  last,
}

/// How far the rail runs past a row's controls: the row's own padding and
/// half the gap to the next row, and a point more so two rows' pieces overlap
/// rather than leave a seam. Measured: the pieces stood 6 apart at 5.
const _dropRailReach = 9.0;

/// How far the hook at the end of the rail reaches right of the line.
const _dropHookLength = 8.0;

/// The rail's last piece: down the middle of a box twice the hook wide, so
/// the line stays where the other pieces are, then a rounded turn right that
/// ends a hook's length past it, toward the row's fields: left under [rtl].
class _DropHookPainter extends CustomPainter {
  final Color color;
  final bool rtl;

  const new(this.color, {required this.rtl});

  @override
  void paint(Canvas canvas, Size size) {
    const radius = _dropHookLength / 2;
    final x = size.width / 2;
    final y = size.height - 1;
    final toward = switch (rtl) {
      true => -1.0,
      false => 1.0,
    };
    final path = Path()
      ..moveTo(x, 0)
      ..lineTo(x, y - radius)
      ..arcToPoint(.new(x + toward * radius, y), radius: const .circular(radius), clockwise: rtl)
      ..lineTo(x + toward * _dropHookLength, y);
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = .stroke
        ..strokeWidth = 2
        ..strokeCap = .round,
    );
  }

  @override
  bool shouldRepaint(_DropHookPainter oldDelegate) => oldDelegate.color != color || oldDelegate.rtl != rtl;
}

/// Copy and color for a [SetType]; the model carries the wire word only.
/// A set type's copy, for every surface that names one: the set column and
/// its menu, and the watch (#236).
extension SetTypeCopy on SetType {
  String copy(L l) {
    return switch (this) {
      .normal => '',
      .warmup => l.setTypeWarmup,
      .drop => l.setTypeDrop,
      .failure => l.setTypeFailure,
    };
  }

  String letter(L l) {
    return switch (this) {
      .normal => '',
      .warmup => l.setTypeWarmupLetter,
      .drop => l.setTypeDropLetter,
      .failure => l.setTypeFailureLetter,
    };
  }

  String explanation(L l) {
    return switch (this) {
      .normal => '',
      .warmup => l.setTypeWarmupExplained,
      .drop => l.setTypeDropExplained,
      .failure => l.setTypeFailureExplained,
    };
  }

  /// A hue per type, readable as text on the set's fill in either brightness.
  /// Warm for the warm-up, red for failure, violet for the drop: none of
  /// them the accent, which belongs to completion.
  Color color(Brightness brightness) {
    return switch ((this, brightness)) {
      (.warmup, .light) => const Color(0xFFB0640A),
      (.warmup, .dark) => const Color(0xFFF2A33A),
      (.drop, .light) => const Color(0xFF6D45C9),
      (.drop, .dark) => const Color(0xFFA98BF5),
      (.failure, .light) => const Color(0xFFC93636),
      (.failure, .dark) => const Color(0xFFEE6B6B),
      (.normal, _) => Colors.transparent,
    };
  }
}
