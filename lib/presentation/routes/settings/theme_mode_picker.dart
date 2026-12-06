part of 'settings.dart';

class _ThemeModePicker extends StatelessWidget with HasHaptic {
  const new();

  /// A segment's icon and the gap after it, and the padding around both.
  static const _iconWidth = 24.0 + 4.0;
  static const _padding = 8.0;
  static const _radius = 4.0;

  /// As small as a label is drawn in its third before the three stack:
  /// four fifths of its size.
  static const _givesWay = .8;

  @override
  Widget build(BuildContext context) {
    final L(:toDarkMode, :toLightMode, :toSystemMode) = L.of(context);
    final style = Theme.of(context).textTheme.bodyMedium;
    const segments = [Icons.settings_suggest_rounded, Icons.wb_sunny_rounded, Icons.nights_stay_rounded];
    final labels = [toSystemMode, toLightMode, toDarkMode];
    return Consumer<AppTheme>(
      builder: (_, appTheme, _) {
        final isSelected = ThemeMode.values.map((mode) => mode == appTheme.mode).toList();
        return SizedBox(
          width: double.infinity,
          child: LayoutBuilder(
            builder: (context, box) {
              // Three across while each label fits its third, giving way
              // a little before the row is given up: ru «Системная» is a
              // few points wider than a third of a 360dp phone at the
              // ordinary size, and three rows for that is too much. At the
              // largest sizes none fits, and an ellipsis left it as "С…"
              // (#769): then one under another, each with the whole width,
              // shrinking only for a word wider than that.
              final third = (box.maxWidth - _radius) / 3;
              final whole = box.maxWidth - _radius;
              final room = third - _iconWidth - 2 * _padding;
              final across = labels.every((label) => lineWidth(context, label, style: style) * _givesWay <= room);
              final wide = whole - _iconWidth - 2 * _padding;
              return ToggleButtons(
                direction: across ? .horizontal : .vertical,
                constraints: switch (across) {
                  true => .expand(width: third),
                  false => .new(minWidth: whole, maxWidth: whole, minHeight: 48),
                },
                isSelected: isSelected,
                onPressed: (index) => _onPressed(context, index, appTheme),
                children: [
                  for (final (index, label) in labels.indexed)
                    Padding(
                      padding: const .symmetric(horizontal: _padding),
                      child: Row(
                        children: [
                          Icon(segments[index]),
                          const SizedBox(width: 4),
                          Flexible(
                            // no style of their own: the buttons set it,
                            // and with it the tint of the one chosen
                            child: switch (across) {
                              true => FittedBox(fit: .scaleDown, child: Text(label, maxLines: 1)),
                              false => Text(
                                label,
                                textScaler: WholeWords.scalerFor(context, label, style: style, width: wide),
                              ),
                            },
                          ),
                        ],
                      ),
                    ),
                ],
              );
            },
          ),
        );
      },
    );
  }

  void _onPressed(BuildContext context, int index, AppTheme appTheme) {
    buzz();
    switch (index) {
      case 0:
        Preferences.of(context).setThemeMode(ThemeMode.system);
      case 1:
        Preferences.of(context).setThemeMode(ThemeMode.light);
      case 2:
        Preferences.of(context).setThemeMode(ThemeMode.dark);
    }
    return switch (index) {
      0 => appTheme.toSystem(),
      1 => appTheme.toLight(),
      2 => appTheme.toDark(),
      _ => () {},
    };
  }
}
