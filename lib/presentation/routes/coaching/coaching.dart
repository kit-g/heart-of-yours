/// The Coaching space (#168, #566): a coach's work in tabs of its own, apart
/// from their training. Clients, Messages, Programs and Me, behind one button
/// on Profile, while Coach people is on.
library;

import 'dart:async';
import 'dart:math';

import 'package:clock/clock.dart';
import 'package:go_router/go_router.dart';
import 'package:heart/core/env/config.dart';
import 'package:heart/core/env/sentry.dart';
import 'package:heart/core/theme/state.dart';
import 'package:heart/core/utils/lifecycle.dart';
import 'package:heart/core/utils/records.dart';
import 'package:heart/core/utils/plates.dart';
import 'package:heart/core/utils/visual.dart';
import 'package:heart/presentation/navigation/pushes.dart';
import 'package:heart/presentation/navigation/remote_leg.dart';
import 'package:heart/presentation/routes/body/body.dart'
    show BodyFieldCopy, BodyGroup, bodyDayLabel, bodyDaysBetween, bodyRuns;
import 'package:heart/presentation/routes/messages/messages.dart';
import 'package:heart/presentation/widgets/avatar.dart';
import 'package:heart/presentation/widgets/beta.dart';
import 'package:heart/presentation/widgets/blocked_people.dart';
import 'package:heart/presentation/widgets/buttons.dart';
import 'package:heart/presentation/widgets/date_picker.dart';
import 'package:heart/presentation/widgets/redacted.dart';
import 'package:heart/presentation/widgets/timeline_chart.dart';
import 'package:heart/presentation/widgets/cheer.dart';
import 'package:heart/presentation/widgets/in_view.dart';
import 'package:heart/presentation/widgets/confirm.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart/presentation/widgets/menu.dart';
import 'package:heart/presentation/widgets/person_name.dart';
import 'package:heart/presentation/widgets/program_card.dart';
import 'package:heart/presentation/widgets/program_progress.dart';
import 'package:heart/presentation/widgets/workout/past_workout.dart';
import 'package:heart/presentation/widgets/workout/workout_detail.dart'
    show baseLine, growsDistanceIn, ruleDetailLine, ruleLine, showGrowthPicker;
import 'package:heart/presentation/widgets/shared_program.dart';
import 'package:heart/presentation/widgets/responsive/master_detail.dart';
import 'package:heart/presentation/widgets/responsive/metrics.dart';
import 'package:heart/presentation/widgets/responsive/responsive_builder.dart';
import 'package:heart/presentation/widgets/setting_picker.dart';
import 'package:heart/presentation/widgets/tab_frame.dart';
import 'package:heart/presentation/widgets/template_picker.dart';
import 'package:heart/presentation/widgets/info_plaque.dart';
import 'package:heart_language/heart_language.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

part 'activity.dart';
part 'check_ins.dart';
part 'client.dart';
part 'client_program.dart';
part 'clients.dart';
part 'desk.dart';
part 'frame.dart';
part 'invitation.dart';
part 'invite.dart';
part 'library.dart';
part 'library_program.dart';
part 'messages.dart';
part 'log_for.dart';
part 'notes.dart';
part 'pages.dart';
part 'review.dart';
part 'session_start.dart';

/// [coachingSpaceRuns], read off [context]: off for either reason, the app
/// looks as if coaching had never been built.
bool coachingSpaceOn(BuildContext context, {bool listen = false}) {
  return coachingSpaceRuns(
    Provider.of<Preferences>(context, listen: listen),
    Provider.of<Auth>(context, listen: listen),
  );
}
