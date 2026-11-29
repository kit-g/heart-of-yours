part of 'coaching.dart';

/// How a new session of a program begins.
enum _SessionStart { blank, template }

/// What Add a session does on a program's page, the coach's own or a
/// client's copy, from the button [context] belongs to: a menu under it,
/// between a [blank] session and one started [from] a template the coach
/// picks. Either way the editor opens on something unsaved.
///
/// A coach with no templates of their own gets no menu of one choice: the
/// tap opens a blank session.
Future<void> _startSession(
  BuildContext context, {
  required VoidCallback blank,
  required void Function(Template template) from,
}) async {
  final l = L.of(context);
  if (Templates.of(context).isEmpty) return blank();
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
  if (!context.mounted) return;
  switch (picked) {
    case .blank:
      blank();
    case .template:
      final template = await _pickTemplate(context);
      if (template != null && context.mounted) from(template);
    case null:
      break;
  }
}

/// The coach's own templates, as on their Workout tab, to start a session
/// from. The samples are not among them: they are Heart's, not the coach's.
Future<Template?> _pickTemplate(BuildContext context) {
  final l = L.of(context);
  final ThemeData(:colorScheme) = Theme.of(context);
  return showBrandedDialog<Template>(
    context,
    title: Text(l.coachingSessionFromTemplate, textAlign: .center),
    icon: Icon(Icons.playlist_add_rounded, color: colorScheme.onPrimaryContainer),
    content: Builder(
      builder: (context) => SingleChildScrollView(
        child: Column(
          mainAxisSize: .min,
          spacing: 2,
          children: [
            for (final template in Templates.watch(context))
              TemplateChoice(
                key: AppKeys.coachingSessionTemplate(template.id),
                template: template,
                name: _sessionName(l, template),
                onTap: () => Navigator.of(context, rootNavigator: true).pop(template),
              ),
          ],
        ),
      ),
    ),
  );
}
