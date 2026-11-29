part of 'workout.dart';

class _TemplateCard extends StatelessWidget with HasHaptic<_TemplateCard> {
  final Template template;
  final void Function(Template)? onDelete;
  final void Function(Template)? onEdit;
  final void Function(Template)? onDuplicate;
  final void Function(Template)? onMove;
  final void Function(Template)? onStartWorkout;

  /// Makes it a session of the program whose folder it sits in (#489).
  final void Function(Template)? onJoinProgram;

  /// Takes it, a program's session, out of the program.
  final void Function(Template)? onLeaveProgram;
  final void Function(Template) onTap;
  final List<_TemplateOption>? options;

  const new({
    required this.template,
    this.onDelete,
    this.onEdit,
    this.onDuplicate,
    this.onMove,
    this.onStartWorkout,
    this.onJoinProgram,
    this.onLeaveProgram,
    this.options,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return TemplateCard(
      template: template,
      name: template.name ?? '',
      onTap: () {
        buzz();
        onTap(template);
      },
      trailing: PopupMenuButton<_TemplateOption>(
        key: AppKeys.templateMenu(template.id),
        tooltip: L.of(context).moreOptions,
        style: const ButtonStyle(
          visualDensity: VisualDensity(vertical: -3, horizontal: -3),
        ),
        padding: .zero,
        icon: const Icon(Icons.more_horiz),
        itemBuilder: (_) {
          return (options ?? _TemplateOption.values).map(
            (option) {
              final (:copy, :style, :icon) = _item(context, option);
              return PopupMenuItem<_TemplateOption>(
                onTap: () => _onSelected(option),
                child: Row(
                  spacing: 4,
                  children: [
                    icon,
                    Text(
                      copy,
                      style: style,
                    ),
                  ],
                ),
              );
            },
          ).toList();
        },
      ),
    );
  }

  void _onSelected(_TemplateOption option) {
    return switch (option) {
      .edit => onEdit?.call(template),
      .duplicate => onDuplicate?.call(template),
      .move => onMove?.call(template),
      .delete => onDelete?.call(template),
      .startWorkout => onStartWorkout?.call(template),
      .joinProgram => onJoinProgram?.call(template),
      .leaveProgram => onLeaveProgram?.call(template),
    };
  }

  ({String copy, TextStyle? style, Widget icon}) _item(BuildContext context, _TemplateOption option) {
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);

    return switch (option) {
      .delete => (
        copy: L.of(context).delete,
        style: textTheme.titleSmall?.copyWith(color: colorScheme.error),
        icon: Icon(Icons.delete, size: 16, color: colorScheme.error),
      ),
      .edit => (
        copy: L.of(context).edit,
        style: textTheme.titleSmall,
        icon: const Icon(Icons.edit_rounded, size: 16),
      ),
      .duplicate => (
        copy: L.of(context).duplicate,
        style: textTheme.titleSmall,
        icon: const Icon(Icons.content_copy_rounded, size: 16),
      ),
      .move => (
        copy: L.of(context).moveToFolder,
        style: textTheme.titleSmall,
        icon: const Icon(Icons.drive_file_move_outlined, size: 16),
      ),
      .startWorkout => (
        copy: L.of(context).startWorkout,
        style: textTheme.titleSmall,
        icon: const Icon(Icons.fitness_center_rounded, size: 16),
      ),
      .joinProgram => (
        copy: L.of(context).templateAddToProgram,
        style: textTheme.titleSmall,
        icon: const Icon(Icons.event_repeat_rounded, size: 16),
      ),
      .leaveProgram => (
        copy: L.of(context).programRemoveSession,
        style: textTheme.titleSmall,
        icon: const Icon(Icons.event_busy_rounded, size: 16),
      ),
    };
  }
}

enum _TemplateOption { edit, duplicate, move, joinProgram, leaveProgram, startWorkout, delete }

/// [TemplateCardGrid] as a sliver: the Workout tab's own.
///
/// A fixed count is what made these cards square: two columns of an iPad in
/// landscape is a 900pt cell holding two lines of text. Deriving the count from
/// the width the grid actually gets means the same code covers a phone, either
/// iPad orientation and a browser window being dragged around.
class _TemplateGrid extends StatelessWidget {
  final List<Template> templates;
  final Widget Function(Template) card;

  const new({
    required this.templates,
    required this.card,
  });

  @override
  Widget build(BuildContext context) {
    return SliverPadding(
      padding: const EdgeInsets.all(8),
      sliver: SliverLayoutBuilder(
        builder: (context, constraints) {
          return SliverGrid(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columnsFor(constraints.crossAxisExtent, maxExtent: maxTemplateCardWidth),
              mainAxisExtent: templateCardExtent(context, templates),
            ),
            delegate: SliverChildBuilderDelegate(
              (_, index) => card(templates[index]),
              childCount: templates.length,
            ),
          );
        },
      ),
    );
  }
}
