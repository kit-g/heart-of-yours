import 'package:flutter/foundation.dart';

/// Where one message sits among its neighbours: whether a new day starts at
/// it, and whether it starts or ends a run of one person's messages, which
/// are drawn close together as one turn of the conversation.
typedef MessagePlace = ({bool newDay, bool firstOfRun, bool lastOfRun});

/// A message as its run sees it: when and whose, and whether it is [headed],
/// with a line of its own above it (what it is about).
typedef RunMessage = ({DateTime at, bool mine, bool headed});

/// A run breaks where the writer changes, where a day ends, where more than
/// [pause] passes between two messages, and at a message that is headed:
/// the heading belongs to that one message, so it opens a run of its own.
@immutable
class MessageRuns {
  final Duration pause;

  const new({this.pause = const Duration(minutes: 5)});

  /// The place of each of [messages], oldest first, by the writer's own clock
  /// shown in local time.
  List<MessagePlace> of(List<RunMessage> messages) {
    bool starts(int index) => index == 0 || _breaks(messages[index - 1], messages[index]);
    return [
      for (final (index, message) in messages.indexed)
        (
          newDay: switch (index) {
            0 => true,
            _ => !_sameDay(messages[index - 1].at, message.at),
          },
          firstOfRun: starts(index),
          lastOfRun: index == messages.length - 1 || starts(index + 1),
        ),
    ];
  }

  bool _breaks(RunMessage before, RunMessage after) {
    return after.headed ||
        before.mine != after.mine ||
        !_sameDay(before.at, after.at) ||
        after.at.difference(before.at).abs() > pause;
  }

  static bool _sameDay(DateTime a, DateTime b) {
    final (x, y) = (a.toLocal(), b.toLocal());
    return x.year == y.year && x.month == y.month && x.day == y.day;
  }
}
