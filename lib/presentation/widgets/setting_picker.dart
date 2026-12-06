import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:heart/core/utils/visual.dart';
import 'package:heart/presentation/widgets/heading_row.dart';
import 'package:heart/presentation/widgets/menu.dart' show MenuValue;
import 'package:material_ui/material_ui.dart';

/// A settings row that picks one of a few: its title, and the choices as
/// segments beside it or, when the title leaves them no room, under it.
///
/// Segments have to fit one row (docs/style.md). Where they cannot — at the
/// largest text sizes ru «Полные | Компактные» is wider than a phone (#769) —
/// the row shows the value at its end and opens a menu of the choices, as the
/// picker grouping row does. Measured, at the reader's text size and for the
/// control this platform draws, so the same row is segments wherever they fit.
class FixedLengthSettingPicker<T extends Object> extends StatelessWidget {
  final String title;
  final T value;
  final ValueChanged<T?> onValueChanged;

  /// What each choice reads on its segment, and in the menu.
  final Map<T, String> labels;

  /// What a choice is read out as, and reads in the menu where there is the
  /// room, when its segment is an abbreviation: a weekday's whole name.
  final Map<T, String>? spoken;

  /// The title's style where the row is not a setting's: a section's own
  /// heading over what the choice governs. A settings row's when null.
  final TextStyle? titleStyle;

  const new({
    super.key,
    required this.title,
    required this.value,
    required this.onValueChanged,
    required this.labels,
    this.spoken,
    this.titleStyle,
  });

  @override
  Widget build(BuildContext context) {
    final ThemeData(:textTheme) = Theme.of(context);
    final heading = Text(title, style: titleStyle ?? textTheme.bodyLarge);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4.0),
      child: LayoutBuilder(
        builder: (context, constraints) {
          return switch (SettingSwitcher.widthOf(context, labels.values) <= constraints.maxWidth) {
            // The title wraps beside the segments rather than overflow: a
            // long one beside wide ones (ru «Карточки истории») outgrew a
            // 360dp phone at larger text; they go under it when even a
            // wrapped title has no room beside them.
            true => HeadingRow(
              headingWraps: true,
              heading: heading,
              actions: [
                SettingSwitcher<T>(
                  value: value,
                  onValueChanged: onValueChanged,
                  children: {
                    for (final MapEntry(:key, value: label) in labels.entries)
                      key: switch (spoken?[key]) {
                        final String whole => Semantics(label: whole, excludeSemantics: true, child: Text(label)),
                        null => Text(label),
                      },
                  },
                ),
              ],
            ),
            false => _MenuRow<T>(
              heading: heading,
              value: value,
              labels: {...labels, ...?spoken},
              shown: labels[value] ?? '',
              onValueChanged: onValueChanged,
            ),
          };
        },
      ),
    );
  }
}

/// A [FixedLengthSettingPicker] whose choices do not fit as segments: the one
/// chosen at the row's end, and a menu of them under it.
class _MenuRow<T extends Object> extends StatefulWidget {
  final Widget heading;
  final T value;
  final Map<T, String> labels;
  final String shown;
  final ValueChanged<T?> onValueChanged;

  const new({
    required this.heading,
    required this.value,
    required this.labels,
    required this.shown,
    required this.onValueChanged,
  });

  @override
  State<_MenuRow<T>> createState() => _MenuRowState<T>();
}

class _MenuRowState<T extends Object> extends State<_MenuRow<T>> {
  /// The value at the row's end, which the menu hangs off.
  final _valueKey = GlobalKey();

  Future<void> _open() async {
    final anchor = _valueKey.currentContext;
    if (anchor == null) return;
    final picked = await showMenu<T>(
      context: anchor,
      position: menuUnder(anchor),
      initialValue: widget.value,
      items: [
        for (final MapEntry(:key, value: label) in widget.labels.entries) PopupMenuItem(value: key, child: Text(label)),
      ],
    );
    if (picked != null && picked != widget.value) {
      HapticFeedback.selectionClick();
      widget.onValueChanged(picked);
    }
  }

  @override
  Widget build(BuildContext context) {
    // The value beside the title while the title's longest word has the
    // room, under it past that: at the sizes that bring this row out, a list
    // tile's share of the line broke the title mid-word.
    return InkWell(
      onTap: _open,
      child: Container(
        constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
        alignment: .centerLeft,
        child: HeadingRow(
          headingWraps: true,
          heading: widget.heading,
          actions: [MenuValue(widget.shown, key: _valueKey, share: 1)],
        ),
      ),
    );
  }
}

/// The app's segmented control: Cupertino on Apple platforms, [ToggleButtons]
/// elsewhere. Public because it is the house language for "pick one of these
/// few", and charts want it as much as settings rows do.
class SettingSwitcher<T extends Object> extends StatelessWidget {
  final T value;
  final Map<T, Widget> children;
  final ValueChanged<T?> onValueChanged;

  const new({
    super.key,
    required this.children,
    required this.value,
    required this.onValueChanged,
  });

  /// A pick that changes something clicks, as a picker wheel does; tapping
  /// the segment already chosen does not.
  void _onPicked(T? picked) {
    if (picked != value) HapticFeedback.selectionClick();
    onValueChanged(picked);
  }

  /// The room a switch of [labels] takes on one line, at the reader's text
  /// size: on Apple's platforms every segment is as wide as the widest, in
  /// the control's own 13pt at its selected weight; elsewhere each is its own
  /// label's, 48 at the least. Rounded up, so a row that is told its segments
  /// fit is never a pixel short.
  static double widthOf(BuildContext context, Iterable<String> labels) {
    final ThemeData(:platform, :textTheme) = Theme.of(context);
    switch (platform) {
      case .iOS:
      case .macOS:
        const drawn = TextStyle(fontSize: 13, fontWeight: .w600);
        final widest = labels.map((label) => lineWidth(context, label, style: drawn)).fold(0.0, math.max);
        // 10 either side of a label, a hairline between segments, 3 at each end
        return ((widest + 20).ceilToDouble() + 1) * labels.length + 6;

      case .android:
      case .fuchsia:
      case .linux:
      case .windows:
        final widths = labels.map((label) => lineWidth(context, label, style: textTheme.bodyMedium));
        // 8 either side of a label, and a border between segments and at each end
        return widths.fold(1.0, (sum, width) => sum + math.max(48.0, (width + 16).ceilToDouble()) + 1);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData(:colorScheme, :platform) = Theme.of(context);
    switch (platform) {
      case .iOS:
      case .macOS:
        return CupertinoSlidingSegmentedControl<T>(
          groupValue: value,
          children: children,
          onValueChanged: _onPicked,
          thumbColor: colorScheme.surface,
          backgroundColor: colorScheme.surfaceContainerHighest,
        );

      case .android:
      case .fuchsia:
      case .linux:
      case .windows:
        return ToggleButtons(
          isSelected: [
            for (final key in children.keys) key == value,
          ],
          // 48 wide at the least: a segment as short as "kg" is a tap target
          // like any other (Android's guideline, held by the a11y matrix).
          // 28 tall at the least and no ceiling: pinned there, a label at
          // twice its size lost its descenders (#769).
          constraints: const BoxConstraints(minHeight: 28, minWidth: 48),
          children: children.values.map(
            (child) {
              return Padding(
                padding: const .symmetric(horizontal: 8.0),
                child: child,
              );
            },
          ).toList(),
          onPressed: (index) {
            _onPicked(children.keys.elementAt(index));
          },
        );
    }
  }
}
