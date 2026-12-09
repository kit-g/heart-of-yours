import 'package:heart/core/utils/visual.dart';
import 'package:heart/presentation/widgets/template_card.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';

/// What a template is called on screen: its name, or the word for a template
/// while it has none.
String templateNameOf(L l, Template template) {
  return switch (template.name?.trim()) {
    final String name when name.isNotEmpty => name,
    _ => l.template,
  };
}

/// One of the user's own templates, picked wherever one is (#871): logging a
/// day, planning one, a coach's session, a program's session. The one picker,
/// so a template looks the same everywhere: its card as the Workout tab shows
/// it, filed under its folder as the Workout tab files it.
///
/// [candidates] are the templates offered, in the caller's order; [taken]
/// says why one is not for picking, which greys it and keeps it in view rather
/// than hiding it. [firstFolder] files that folder's templates before every
/// other, as a program's page does with its own folder.
Future<Template?> pickTemplate(
  BuildContext context, {
  required String title,
  required Iterable<Template> Function(Templates templates) candidates,
  String? Function(Template template)? taken,
  Key Function(String id)? keyOf,
  String? firstFolder,
  Key? key,
}) {
  final ThemeData(:colorScheme) = Theme.of(context);
  return showBrandedDialog<Template>(
    context,
    title: Text(title, textAlign: .center),
    icon: Icon(Icons.playlist_add_rounded, color: colorScheme.onPrimaryContainer),
    content: _TemplatePicker(
      key: key,
      candidates: candidates,
      taken: taken,
      keyOf: keyOf,
      firstFolder: firstFolder,
    ),
  );
}

class _TemplatePicker extends StatelessWidget {
  final Iterable<Template> Function(Templates templates) candidates;
  final String? Function(Template template)? taken;
  final Key Function(String id)? keyOf;
  final String? firstFolder;

  const new({
    super.key,
    required this.candidates,
    required this.taken,
    required this.keyOf,
    required this.firstFolder,
  });

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final templates = Templates.watch(context);
    final offered = candidates(templates).toList();
    return switch ((offered, templates.hasLoaded)) {
      // start-up is still reading them: they arrive under the open dialog
      ([], false) => const Padding(
        padding: .symmetric(vertical: 16),
        child: Center(heightFactor: 1, child: CircularProgressIndicator.adaptive()),
      ),
      ([], true) => Text(l.noTemplatesYet, textAlign: .center),
      _ => _sections(context, l, templates, offered),
    };
  }

  Widget _sections(BuildContext context, L l, Templates templates, List<Template> offered) {
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final sections = _filed(templates.folders, offered);
    // a width of its own: a dialog asks its content how wide it would be,
    // which a grid cannot say. A single card is no wider than a card gets
    return SizedBox(
      width: switch (offered.length) {
        1 => maxTemplateCardWidth,
        _ => double.maxFinite,
      },
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: .stretch,
          children: [
            for (final (:name, templates: filed) in sections) ...[
              if (name case final String name)
                Padding(
                  padding: const .fromLTRB(4, 12, 4, 4),
                  child: Semantics(
                    header: true,
                    child: Text(name, style: textTheme.titleSmall?.copyWith(color: colorScheme.onSurfaceVariant)),
                  ),
                )
              else if (sections.length > 1)
                const Divider(),
              TemplateCardGrid(
                templates: filed,
                card: (template) => TemplateCard(
                  key: keyOf?.call(template.id),
                  template: template,
                  name: templateNameOf(l, template),
                  taken: taken?.call(template),
                  onTap: () => Navigator.of(context, rootNavigator: true).pop(template),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// [offered] under their folders, in the folders' own order with
  /// [firstFolder] ahead of the rest, then those in no folder this device has
  /// read: one whose folder hasn't been read is with the rest, not nowhere.
  List<({String? name, List<Template> templates})> _filed(List<TemplateFolder> folders, List<Template> offered) {
    final ordered = [
      ...folders.where((folder) => folder.id == firstFolder),
      ...folders.where((folder) => folder.id != firstFolder),
    ];
    final known = {for (final folder in folders) folder.id};
    return [
      for (final folder in ordered)
        (name: folder.name as String?, templates: offered.where((each) => each.folderId == folder.id).toList()),
      (name: null, templates: offered.where((each) => !known.contains(each.folderId)).toList()),
    ].where((section) => section.templates.isNotEmpty).toList();
  }
}
