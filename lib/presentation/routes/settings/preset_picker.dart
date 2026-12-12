part of 'settings.dart';

class _PresetPicker extends StatefulWidget {
  const new();

  @override
  State<_PresetPicker> createState() => _PresetPickerState();
}

class _PresetPickerState extends State<_PresetPicker> with HasHaptic<_PresetPicker> {
  @override
  Widget build(BuildContext context) {
    final L(:themePresetSetting, :themePresetSettingSubtitle) = L.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 12,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                themePresetSetting,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              Text(
                themePresetSettingSubtitle,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
        Consumer<AppTheme>(
          builder: (context, theme, _) {
            void pick(Preset preset) {
              buzz();
              final auth = Auth.of(context);
              theme.preset = preset;
              Preferences.of(context).setBaseColor(auth.user?.id, preset.name);
            }

            return LayoutBuilder(
              builder: (context, constraints) {
                // all four across when they fit at the strip's size: a page of
                // its own beside the list (#897), or a tablet's column
                final across = constraints.maxWidth >= _swatchesAcross;
                final swatches = [
                  for (final preset in Preset.values)
                    _PresetSwatch(
                      preset: preset,
                      selected: theme.preset == preset,
                      height: across ? _swatchHeightAcross : _swatchHeight,
                      onPressed: () => pick(preset),
                    ),
                ];
                return switch (across) {
                  true => Padding(
                    padding: const .symmetric(horizontal: 16),
                    child: Row(
                      crossAxisAlignment: .start,
                      spacing: _swatchGap,
                      children: [for (final swatch in swatches) Expanded(child: swatch)],
                    ),
                  ),
                  // the roster outgrew a phone row; the strip scrolls to the
                  // screen edge, with the page inset on its content
                  false => SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const .symmetric(horizontal: 16),
                    child: Row(
                      spacing: _swatchGap,
                      children: [for (final swatch in swatches) SizedBox(width: _swatchWidth, child: swatch)],
                    ),
                  ),
                };
              },
            );
          },
        ),
      ],
    );
  }
}

const _swatchWidth = 96.0;
const _swatchHeight = 72.0;
const _swatchHeightAcross = 96.0;
const _swatchGap = 12.0;

/// Room for every preset in a row at the strip's width, inside the page's
/// insets.
final _swatchesAcross = Preset.values.length * _swatchWidth + (Preset.values.length - 1) * _swatchGap + 32;

class _PresetSwatch extends StatelessWidget {
  final Preset preset;
  final bool selected;
  final double height;
  final VoidCallback onPressed;

  const new({required this.preset, required this.selected, required this.height, required this.onPressed});

  @override
  Widget build(BuildContext context) {
    final ThemeData(:colorScheme, :textTheme) = Theme.of(context);
    final label = switch (preset) {
      .forge => L.of(context).themePresetForge,
      .ink => L.of(context).themePresetInk,
      .utility => L.of(context).themePresetUtility,
      .ember => L.of(context).themePresetEmber,
    };
    // Each half is the preset in one brightness as a screen in miniature: a
    // card on its ground with a title in its display face, a line of muted
    // text and a fill well, and the accent as the one button. Two colours
    // could not tell the presets apart; their faces and greys do.
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: GestureDetector(
        onTap: onPressed,
        child: Column(
          spacing: 6,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: const .all(.circular(10)),
                border: .all(
                  color: selected ? colorScheme.tertiary : colorScheme.outlineVariant,
                  width: selected ? 2 : 1,
                ),
              ),
              child: SizedBox(
                height: height,
                child: Padding(
                  padding: const .all(2),
                  // clipped a step inside the frame so the halves' corners
                  // follow the rounding instead of poking into it
                  child: ClipRRect(
                    borderRadius: const .all(.circular(7)),
                    child: ExcludeSemantics(
                      child: Row(
                        crossAxisAlignment: .stretch,
                        children: [
                          Expanded(
                            child: _ScreenInMiniature(preset: preset, tokens: preset.light, height: height),
                          ),
                          Expanded(
                            child: _ScreenInMiniature(preset: preset, tokens: preset.dark, height: height),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            // the name in the preset's own face, as its specimen is
            Text(
              label,
              style: switch (selected) {
                true => textTheme.bodySmall?.copyWith(
                  color: colorScheme.tertiary,
                  fontWeight: .w600,
                  fontFamily: preset.textFont,
                ),
                false => textTheme.bodySmall?.copyWith(fontFamily: preset.textFont),
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// One brightness of a preset, drawn small: what [_PresetSwatch] puts in each
/// half. Sized off [height], so the strip's and the page's read alike.
class const _ScreenInMiniature({
  required final Preset preset,
  required final Tokens tokens,
  required final double height,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = height / _swatchHeightAcross;
    final bar = BorderRadius.circular(2 * scale);
    return ColoredBox(
      color: tokens.ground,
      child: Padding(
        padding: .all(6 * scale),
        child: Column(
          crossAxisAlignment: .stretch,
          spacing: 5 * scale,
          children: [
            Expanded(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: tokens.surface,
                  borderRadius: .circular(5 * scale),
                  border: .all(color: tokens.border),
                ),
                child: Padding(
                  padding: .fromLTRB(6 * scale, 3 * scale, 6 * scale, 5 * scale),
                  child: Column(
                    crossAxisAlignment: .start,
                    mainAxisAlignment: .spaceBetween,
                    children: [
                      Text(
                        L.of(context).themePresetSpecimen,
                        maxLines: 1,
                        overflow: .clip,
                        textScaler: .noScaling,
                        style: TextStyle(
                          fontFamily: preset.displayFont,
                          fontWeight: preset.headlineWeight,
                          fontSize: 17 * scale,
                          height: 1.15,
                          color: tokens.ink,
                        ),
                      ),
                      FractionallySizedBox(
                        widthFactor: .6,
                        child: Container(
                          height: 4 * scale,
                          decoration: BoxDecoration(color: tokens.muted, borderRadius: bar),
                        ),
                      ),
                      Container(
                        height: 8 * scale,
                        decoration: BoxDecoration(color: tokens.fill, borderRadius: bar),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Container(
              height: 12 * scale,
              decoration: BoxDecoration(color: tokens.accent, borderRadius: .circular(3 * scale)),
            ),
          ],
        ),
      ),
    );
  }
}
