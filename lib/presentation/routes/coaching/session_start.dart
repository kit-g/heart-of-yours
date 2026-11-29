part of 'coaching.dart';

/// Whether a session can start from [template]: one with no exercise holding
/// a set has nothing to copy, and its editor would open on nothing.
bool _copies(Template template) => template.any((exercise) => exercise.isNotEmpty);

/// A program page's way on, the coach's own or a client's copy: a [blank]
/// session, or one started [from] a template the coach picks. Two buttons
/// side by side, each one tap from what it does; one over the other where
/// the row has no room for both labels, as at large text.
///
/// A coach with no template to copy gets the one button, Add a session. While
/// the templates are still being read at start-up nobody knows that yet, so
/// both show, and the list waits for them.
///
/// The row is part of a list, and is built anew when the list changes shape
/// under the open list of templates, as when a read of the program lands. So
/// the list opens from the navigator, which stays, and what is picked is
/// always acted on.
class _AddSession extends StatelessWidget {
  final VoidCallback blank;
  final void Function(Template template) from;

  /// The key of the button that starts a blank session, the only one a coach
  /// without templates has.
  final Key blankKey;

  const new({required this.blankKey, required this.blank, required this.from});

  /// Between the two buttons in a row. One over the other they need none:
  /// each draws 8 inside the band that takes its taps.
  static const _gap = 8.0;

  /// What a button spends beside its label: its inset on both sides, its
  /// glyph and the gap after it.
  static final _chrome = primaryButtonPadding.horizontal + 20.0 + 6.0;

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final templates = Templates.watch(context);
    if (templates.hasLoaded && !templates.any(_copies)) {
      return PrimaryButton.wide(
        key: blankKey,
        // the house 32pt look, and a full tap target
        hitHeight: kMinInteractiveDimension,
        onPressed: blank,
        child: Center(child: Text(l.programAddSession)),
      );
    }
    final fresh = _half(
      key: blankKey,
      icon: Icons.add_rounded,
      label: l.coachingProgramNewSession,
      onPressed: blank,
    );
    final copied = _half(
      key: AppKeys.coachingSessionFromTemplate,
      icon: Icons.playlist_add_rounded,
      label: l.coachingSessionFromTemplate,
      onPressed: () async {
        final navigator = Navigator.of(context);
        final template = await _pickTemplate(navigator.context);
        if (template != null) from(template);
      },
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final style = Theme.of(context).textTheme.bodyMedium;
        final widest = [
          l.coachingProgramNewSession,
          l.coachingSessionFromTemplate,
        ].map((label) => lineWidth(context, label, style: style)).reduce(max);
        final beside = (constraints.maxWidth - _gap) / 2 >= widest + _chrome;
        return switch (beside) {
          true => Row(
            spacing: _gap,
            children: [
              Expanded(child: fresh),
              Expanded(child: copied),
            ],
          ),
          false => Column(mainAxisSize: .min, children: [fresh, copied]),
        };
      },
    );
  }

  Widget _half({required Key key, required IconData icon, required String label, required VoidCallback onPressed}) {
    return PrimaryButton.wide(
      key: key,
      hitHeight: kMinInteractiveDimension,
      onPressed: onPressed,
      child: Row(
        mainAxisAlignment: .center,
        spacing: 6,
        children: [
          Icon(icon, size: 20),
          // one over the other, a label still too long for the row wraps
          Flexible(child: Text(label, textAlign: .center)),
        ],
      ),
    );
  }
}

/// How wide a dialog of [count] template cards is: all it may be, but for a
/// single card, which is no wider than a card gets. A dialog asks its content
/// how wide it would be, which a grid cannot say.
double _cardsWidth(int count) => switch (count) {
  1 => maxTemplateCardWidth,
  _ => double.maxFinite,
};

/// The coach's own templates, as on their Workout tab, to start a session
/// from. The samples are not among them: they are Heart's, not the coach's.
/// One with nothing to copy is there, greyed, saying so: seen and not taken
/// for missing.
Future<Template?> _pickTemplate(BuildContext context) {
  final l = L.of(context);
  final ThemeData(:colorScheme) = Theme.of(context);
  return showBrandedDialog<Template>(
    context,
    title: Text(l.coachingSessionFromTemplate, textAlign: .center),
    icon: Icon(Icons.playlist_add_rounded, color: colorScheme.onPrimaryContainer),
    content: Builder(
      builder: (context) => switch (Templates.watch(context)) {
        // their cards, as the Workout tab shows them
        Templates(isEmpty: false) && final templates => SizedBox(
          width: _cardsWidth(templates.length),
          child: SingleChildScrollView(
            child: TemplateCardGrid(
              templates: templates.toList(),
              card: (template) => TemplateCard(
                key: AppKeys.coachingSessionTemplate(template.id),
                template: template,
                name: _sessionName(l, template),
                taken: _copies(template) ? null : l.coachingSessionTemplateEmpty,
                onTap: () => Navigator.of(context, rootNavigator: true).pop(template),
              ),
            ),
          ),
        ),
        // start-up is still reading them: they arrive under the open dialog
        Templates(hasLoaded: false) => const Padding(
          padding: .symmetric(vertical: 16),
          child: Center(heightFactor: 1, child: CircularProgressIndicator.adaptive()),
        ),
        _ => Text(l.noTemplatesYet, textAlign: .center),
      },
    ),
  );
}
