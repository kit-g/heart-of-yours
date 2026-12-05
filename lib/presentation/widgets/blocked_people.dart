import 'package:heart/core/utils/visual.dart';
import 'package:heart/presentation/widgets/avatar.dart';
import 'package:heart/presentation/widgets/buttons.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';

/// Who the person has blocked, with the way to lift each: under Your coach in
/// Settings for someone coached, and on Me in the Coaching space for a coach,
/// who may never have been asked about a coach of their own (#818). Nothing
/// at all while nobody is blocked.
class BlockedPeople extends StatefulWidget {
  const new({super.key});

  @override
  State<BlockedPeople> createState() => _BlockedPeopleState();
}

class _BlockedPeopleState extends State<BlockedPeople> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Coaching.of(context).loadBlocks().catchError((_) {});
    });
  }

  /// A lift the server refused or never heard: said once, and the list is as
  /// it was, since it follows the server's answer.
  static Future<void> _lift(BuildContext context, BlockedPerson person) async {
    final messenger = ScaffoldMessenger.of(context);
    final failed = L.of(context).invitationFailed;
    try {
      await Coaching.of(context).lift(person);
    } catch (_) {
      messenger.snack(failed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final blocks = Coaching.watch(context).blocks;
    if (blocks.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const .symmetric(horizontal: 16),
      child: Column(
        crossAxisAlignment: .stretch,
        children: [
          Padding(
            padding: const .only(top: 8, bottom: 4),
            child: Text(l.yourCoachBlocked, style: textTheme.titleSmall?.copyWith(color: colorScheme.onSurfaceVariant)),
          ),
          for (final person in blocks)
            ListTile(
              contentPadding: .zero,
              leading: Avatar(remote: person.avatar, radius: 16),
              title: Text(person.name ?? ''),
              trailing: QuietButton(
                key: AppKeys.yourCoachUnblock(person.id),
                onPressed: () => _lift(context, person),
                child: Text(l.yourCoachUnblock),
              ),
            ),
        ],
      ),
    );
  }
}
