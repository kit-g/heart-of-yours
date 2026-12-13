part of 'exercises.dart';

/// The small marks beside a library exercise, each one a fact about it worth
/// knowing at a glance (#624): an icon, said in a tooltip and to a screen
/// reader. Absent when the exercise has none.
///
/// They describe the exercise, not the features that use the facts, so they
/// show whatever those switches say: a badge reads the library's data.
class ExerciseBadges extends StatelessWidget {
  final Exercise exercise;
  final double size;

  const new({super.key, required this.exercise, this.size = 16});

  /// Whether [exercise] has any badge to show, for a layout that leaves the
  /// room out when it has none.
  static bool any(Exercise exercise) => _Badge.values.any((badge) => badge.applies(exercise));

  @override
  Widget build(BuildContext context) {
    final shown = _Badge.values.where((badge) => badge.applies(exercise)).toList();
    if (shown.isEmpty) return const SizedBox.shrink();

    final l = L.of(context);
    final color = Theme.of(context).colorScheme.onSurfaceVariant;
    return Wrap(
      spacing: 4,
      runSpacing: 4,
      crossAxisAlignment: .center,
      children: [
        for (final badge in shown)
          Tooltip(
            key: ValueKey('ExerciseBadge.${badge.name}'),
            message: badge.said(l),
            excludeFromSemantics: true,
            child: Semantics(
              label: badge.said(l),
              child: Icon(badge.icon, size: size, color: color),
            ),
          ),
      ],
    );
  }
}

/// Every badge there is, in the order they show. A new one is a value here
/// and a case in each switch below.
enum _Badge {
  oneSided;

  bool applies(Exercise exercise) {
    return switch (this) {
      .oneSided => exercise.oneSided,
    };
  }

  IconData get icon {
    return switch (this) {
      .oneSided => Icons.contrast_rounded,
    };
  }

  String said(L l) {
    return switch (this) {
      .oneSided => l.exerciseCanBeOneSided,
    };
  }
}
