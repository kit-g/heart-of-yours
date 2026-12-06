import 'package:material_ui/material_ui.dart';

/// A switch row in the app's own colours: the accent as a fill, as
/// `PrimaryButton` has it and not the platform's green, and a hairline track
/// so "off" is still a visible control. The Settings switches' look, for any
/// row that is a switch.
class AccentSwitchTile extends StatelessWidget {
  final Widget title;
  final Widget? subtitle;
  final Widget? secondary;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final EdgeInsetsGeometry? contentPadding;

  const new({
    super.key,
    required this.title,
    required this.value,
    required this.onChanged,
    this.subtitle,
    this.secondary,
    this.contentPadding,
  });

  @override
  Widget build(BuildContext context) {
    final ColorScheme(:tertiaryContainer, :onTertiaryContainer, :outlineVariant) = Theme.of(context).colorScheme;
    return SwitchListTile.adaptive(
      contentPadding: contentPadding,
      secondary: secondary,
      title: title,
      subtitle: subtitle,
      value: value,
      activeTrackColor: tertiaryContainer,
      activeThumbColor: onTertiaryContainer,
      inactiveTrackColor: outlineVariant,
      onChanged: onChanged,
    );
  }
}
