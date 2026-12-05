import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:heart/presentation/widgets/heading_row.dart';
import 'package:material_ui/material_ui.dart';

class FixedLengthSettingPicker<T extends Object> extends StatelessWidget {
  final String title;
  final T value;
  final ValueChanged<T?> onValueChanged;
  final Map<T, Widget> children;

  const new({
    super.key,
    required this.title,
    required this.value,
    required this.onValueChanged,
    required this.children,
  });

  @override
  Widget build(BuildContext context) {
    final ThemeData(:textTheme) = Theme.of(context);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4.0),
      // The title wraps beside the segments rather than overflow: a long one
      // beside wide ones (ru «Карточки истории» beside «Полные | Компактные»)
      // outgrew a 360dp phone at larger text. At the largest sizes the
      // segments alone are wider than what a wrapped title leaves, and then
      // than the phone (#769): they go under the title, and scroll when even
      // a line of their own is too short for them.
      child: HeadingRow(
        headingWraps: true,
        heading: Text(title, style: textTheme.bodyLarge),
        actions: [
          SingleChildScrollView(
            scrollDirection: .horizontal,
            child: SettingSwitcher(
              children: children,
              value: value,
              onValueChanged: onValueChanged,
            ),
          ),
        ],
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
          // like any other (Android's guideline, held by the a11y matrix)
          constraints: const BoxConstraints(maxHeight: 28, minHeight: 28, minWidth: 48),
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
