part of 'coaching.dart';

/// How a new session of a program begins.
enum _SessionStart { blank, template }

/// Whether a session can start from [template]: one with no exercise holding
/// a set has nothing to copy, and its editor would open on nothing.
bool _copies(Template template) => template.any((exercise) => exercise.isNotEmpty);

/// What Add a session does on a program's page, the coach's own or a
/// client's copy, from the button [context] belongs to: a menu under it,
/// between a [blank] session and one started [from] a template the coach
/// picks. Either way the editor opens on something unsaved.
///
/// A coach with no template to copy gets no menu of one choice: the tap
/// opens a blank session. While the templates are still being read at
/// start-up nobody knows that yet, so the menu shows, and the list waits for
/// them.
///
/// The button is a row of a list, and is built anew when the list changes
/// shape under the open menu, as when a read of the program lands. So
/// nothing after the menu goes by [context]: what is picked is always acted
/// on, and the list of templates opens from the navigator, which stays.
Future<void> _startSession(
  BuildContext context, {
  required VoidCallback blank,
  required void Function(Template template) from,
}) async {
  final l = L.of(context);
  final templates = Templates.of(context);
  final navigator = Navigator.of(context);
  if (templates.hasLoaded && !templates.any(_copies)) return blank();
  final picked = await showMenu<_SessionStart>(
    context: context,
    position: menuUnder(context),
    items: [
      PopupMenuItem(
        key: AppKeys.coachingSessionBlank,
        value: .blank,
        child: Row(
          spacing: 6,
          children: [
            const Icon(Icons.add_rounded),
            // at the largest text the words wrap inside the menu's width
            Flexible(child: Text(l.coachingProgramNewSession)),
          ],
        ),
      ),
      PopupMenuItem(
        key: AppKeys.coachingSessionFromTemplate,
        value: .template,
        child: Row(
          spacing: 6,
          children: [
            const Icon(Icons.playlist_add_rounded),
            Flexible(child: Text(l.coachingSessionFromTemplate)),
          ],
        ),
      ),
    ],
  );
  switch (picked) {
    case .blank:
      blank();
    case .template:
      // the page itself left while the menu was open: nowhere to pick from
      if (!navigator.mounted) return;
      final template = await _pickTemplate(navigator.context);
      if (template != null) from(template);
    case null:
      break;
  }
}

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
        Templates(isEmpty: false) && final templates => SingleChildScrollView(
          child: Column(
            mainAxisSize: .min,
            spacing: 2,
            children: [
              for (final template in templates)
                TemplateChoice(
                  key: AppKeys.coachingSessionTemplate(template.id),
                  template: template,
                  name: _sessionName(l, template),
                  taken: _copies(template) ? null : l.coachingSessionTemplateEmpty,
                  onTap: () => Navigator.of(context, rootNavigator: true).pop(template),
                ),
            ],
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
