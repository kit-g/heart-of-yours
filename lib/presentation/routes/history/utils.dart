part of 'history.dart';

extension on Duration {
  String formatted(BuildContext context) {
    final L(:h, :min, :sec) = L.of(context);
    final minutes = inMinutes % 60;
    return [
      if (inHours > 0) '$inHours $h',
      if (minutes > 0) '$minutes $min',
      // Sub-minute durations (a very short workout, or a seconds-only set) have
      // no whole hours or minutes and would otherwise render as an empty string
      // — fall back to seconds so something always shows.
      if (inHours == 0 && minutes == 0) '${inSeconds % 60} $sec',
    ].join(' ');
  }
}

extension on int {
  String formatted(BuildContext context) {
    return Duration(seconds: this).formatted(context);
  }
}

/// How many times a place is looked for before it is let go.
const _placeTries = 20;

/// Keeps a lazy list's place while its lines are remade (#787).
///
/// A scroll offset is a distance, and it means other rows once the columns
/// change: three cards to a line, then one, puts a card three times as far
/// down. So the row that was being read is found again and brought back: the
/// list goes to where it probably is, then towards it a screen at a time until
/// it is built, and it is put in view. One already whole in view is left
/// where it is.
class _Place {
  /// What is being brought back, until it is in view or given up on.
  Object? get pending => _pending;
  Object? _pending;

  /// Which call is the latest: a newer one takes over from one still looking.
  int _turn = 0;

  /// Brings [anchor] back into view after this frame.
  ///
  /// [find] is its context once it is built. It is line [index] of [count];
  /// [built] is any line that is built now, which says which way it lies.
  /// It comes to rest at the list's leading edge, or [centred].
  void keep(
    ScrollController controller, {
    required Object anchor,
    required BuildContext? Function() find,
    required int index,
    required int count,
    required int? Function() built,
    bool centred = false,
  }) {
    final turn = ++_turn;
    _pending = anchor;

    void look(int left, {required bool guessed}) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (turn != _turn) return;
        _pending = null;
        final position = controller.positions.singleOrNull;
        if (position == null || !position.hasContentDimensions) return;
        if (find() case final BuildContext found) return _show(position, found, centred: centred);
        final towards = switch ((guessed, built())) {
          (false, _) => (position.maxScrollExtent + position.viewportDimension) * index / math.max(1, count),
          (true, final int line) => position.pixels + index.compareTo(line) * position.viewportDimension,
          (true, null) => position.pixels,
        }.clamp(position.minScrollExtent, position.maxScrollExtent);
        // nowhere left to look
        if (left == 0 || (guessed && (towards - position.pixels).abs() < precisionErrorTolerance)) return;
        _pending = anchor;
        position.jumpTo(towards);
        look(left - 1, guessed: true);
      });
    }

    look(_placeTries, guessed: false);
  }

  static void _show(ScrollPosition position, BuildContext found, {required bool centred}) {
    final box = found.findRenderObject();
    if (box is! RenderBox || !box.attached) return;
    final viewport = RenderAbstractViewport.of(box);
    // where the list stands with it at the leading edge, clear of a pinned
    // header, and at the trailing one
    final leading = viewport.getOffsetToReveal(box, 0).offset;
    final trailing = viewport.getOffsetToReveal(box, 1).offset;
    final whole =
        position.pixels >= trailing - precisionErrorTolerance && position.pixels <= leading + precisionErrorTolerance;
    if (whole) return;
    final to = switch (centred) {
      true => (leading + trailing) / 2,
      false => leading,
    };
    position.jumpTo(to.clamp(position.minScrollExtent, position.maxScrollExtent));
  }
}
