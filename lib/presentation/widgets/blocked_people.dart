import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:heart/core/utils/visual.dart';
import 'package:heart/presentation/widgets/avatar.dart';
import 'package:heart/presentation/widgets/buttons.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:intl/intl.dart';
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
  ValueListenable<TickerModeData>? _visible;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // off on another tab, whose pages stay built, and under another page
    final visible = TickerMode.getValuesNotifier(context);
    if (identical(visible, _visible)) return;
    _visible?.removeListener(_read);
    _visible = visible..addListener(_read);
    _read();
  }

  @override
  void dispose() {
    _visible?.removeListener(_read);
    super.dispose();
  }

  /// Read each time the list comes on screen, not once for as long as its
  /// page stays built: a tab of the Coaching space is kept, so a block made
  /// elsewhere meanwhile shows on the way back, and a read that failed is
  /// asked again. A failure shows nothing, as nobody blocked does.
  void _read() {
    if (!(_visible?.value.enabled ?? false)) return;
    // after the frame: the read notifies, and the list watches it
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(Coaching.of(context).loadBlocks().catchError((_) {}));
    });
  }

  /// A lift the server refused or never heard: said once, and the list is as
  /// it was, since it follows the server's answer.
  static Future<void> _lift(BuildContext context, BlockedPerson person) async {
    final messenger = ScaffoldMessenger.of(context);
    final failed = L.of(context).invitationFailed;
    final coaching = Coaching.of(context);
    final roster = Roster.of(context);
    if (coaching.lifting(person.id)) return;
    try {
      await coaching.lift(person);
      // unblocked, a client is among the coach's former ones again
      unawaited(roster.reloadFormer());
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
              title: Text(switch (person.name) {
                final String name => name,
                // with no name anywhere, since when: two such are told apart
                null => l.yourCoachBlockedSince(DateFormat.yMMMd(l.localeName).format(person.since.toLocal())),
              }),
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
