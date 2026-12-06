import 'dart:math';

import 'package:heart/core/utils/visual.dart' show lineExtent;
import 'package:heart/presentation/widgets/responsive/columns.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart' show DropEffortRows;
import 'package:material_ui/material_ui.dart';

/// The corners of a template's card, and of what sits among the cards.
const templateCardShape = RoundedRectangleBorder(borderRadius: .all(.circular(8)));

/// The widest a template's card gets before its grid adds a column.
const maxTemplateCardWidth = 360.0;

/// How many of a template's exercises its card lists before trailing off.
const _maxPerCard = 5;

/// A template as the Workout tab shows it: its [name], and under it each
/// exercise with how many sets it has. The one face of a template wherever
/// one is picked, so it is known at a glance.
///
/// [trailing] ends the title's row: the Workout tab's menu. One that cannot be
/// picked says why ([taken]) where its exercises would be, and is greyed:
/// seen, and not taken for missing.
class TemplateCard extends StatelessWidget {
  final Template template;

  /// What the template is called on screen: the caller's, since a template
  /// without a name is given a word for one in some places.
  final String name;
  final VoidCallback onTap;
  final Widget? trailing;

  /// Why this one is not for picking, when it is not.
  final String? taken;

  const new({
    super.key,
    required this.template,
    required this.name,
    required this.onTap,
    this.trailing,
    this.taken,
  });

  @override
  Widget build(BuildContext context) {
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final style = textTheme.bodyMedium?.copyWith(color: colorScheme.outline);
    final title = Text(name, style: textTheme.titleMedium, maxLines: 1, overflow: .ellipsis);
    final card = Card(
      color: colorScheme.surfaceContainer,
      shape: templateCardShape,
      // a bare ink is no button to a screen reader, and a card is a node of
      // its own: the role and whether it can be picked go on the node that
      // holds the words
      child: Semantics(
        button: true,
        enabled: taken == null,
        child: InkWell(
          onTap: switch (taken) {
            null => onTap,
            _ => null,
          },
          customBorder: templateCardShape,
          child: Column(
            crossAxisAlignment: .start,
            children: [
              switch (trailing) {
                final Widget trailing => Padding(
                  padding: const .only(left: 8),
                  child: Row(
                    spacing: 8,
                    mainAxisAlignment: .spaceBetween,
                    children: [
                      Expanded(child: title),
                      trailing,
                    ],
                  ),
                ),
                // the row is as tall with nothing ending it: the cards of a
                // grid share one height
                null => ConstrainedBox(
                  constraints: const .new(minHeight: _menuButtonHeight),
                  child: Padding(
                    padding: const .symmetric(horizontal: 8),
                    child: Align(alignment: .centerLeft, heightFactor: 1, child: title),
                  ),
                ),
              },
              Padding(
                padding: const .symmetric(horizontal: 8),
                child: switch (taken) {
                  final String reason => Text(reason, style: style, maxLines: 2, overflow: .ellipsis),
                  null => Column(
                    children: [
                      for (final exercise in template.take(_maxPerCard))
                        Row(
                          spacing: 8,
                          mainAxisAlignment: .spaceBetween,
                          children: [
                            Expanded(
                              child: Text(exercise.exercise.name, style: style, maxLines: 1, overflow: .ellipsis),
                            ),
                            // a set and its drops are one set (#614)
                            Text('${exercise.efforts.length}x', style: style),
                          ],
                        ),
                      if (template.length > _maxPerCard) Text('...', style: style),
                    ],
                  ),
                },
              ),
            ],
          ),
        ),
      ),
    );
    return switch (taken) {
      null => card,
      // greyed as a disabled row is
      _ => Opacity(opacity: .5, child: card),
    };
  }
}

/// Tiles [TemplateCard]s to a comfortable reading width instead of a fixed
/// column count, in a box: what a folder's tile or a dialog holds. Never a
/// scrollable of its own.
///
/// A fixed count is what made these cards square: two columns of an iPad in
/// landscape is a 900pt cell holding two lines of text. Deriving the count from
/// the width the grid actually gets means the same code covers a phone, either
/// iPad orientation and a browser window being dragged around.
class TemplateCardGrid extends StatelessWidget {
  final List<Template> templates;
  final Widget Function(Template) card;

  const new({super.key, required this.templates, required this.card});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        return GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          padding: .zero,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columnsFor(constraints.maxWidth, maxExtent: maxTemplateCardWidth),
            mainAxisExtent: templateCardExtent(context, templates),
          ),
          itemCount: templates.length,
          itemBuilder: (_, index) => card(templates[index]),
        );
      },
    );
  }
}

/// Every cell in a grid shares one height, so reserve what the fullest
/// template here needs and no more. Derived from the text metrics rather than
/// hardcoded, because at 200% text scale a fixed height clips the rows.
double templateCardExtent(BuildContext context, List<Template> templates) {
  final TextTheme(:titleMedium, :bodyMedium) = Theme.of(context).textTheme;
  final scaler = MediaQuery.textScalerOf(context);
  final longest = templates.fold(0, (longest, t) => max(longest, t.length));
  final listed = min(longest, _maxPerCard);
  final overflow = switch (longest > _maxPerCard) {
    true => 1,
    false => 0,
  };
  // a one-exercise template still gets a card, not a sliver
  final rows = max(_minRowsPerCard, listed + overflow);

  // the title row is as tall as its popup menu button, not its text
  final title = max(_menuButtonHeight, lineExtent(titleMedium, scaler));
  return title + rows * lineExtent(bodyMedium, scaler) + _cardMargin + _cardBottomPadding;
}

/// An [IconButton] at the card's [VisualDensity] of -3.
const _menuButtonHeight = 36.0;

/// [Card]'s default margin, top and bottom.
const _cardMargin = 8.0;

/// Breathing room under the last exercise row, which is otherwise flush with
/// the bottom of the card.
const _cardBottomPadding = 8.0;

/// A card shorter than this reads as a fragment rather than a card, however few
/// exercises the template holds.
const _minRowsPerCard = 2;
