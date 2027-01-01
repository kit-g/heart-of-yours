/// Body numbers (#910): the pages that log, chart and set goals on a weight,
/// measurements, a day's food and the calories spent. Opt-in
/// ([Feature.body]); health data under `docs/2026-09-05.health-data.md`, so
/// every value on screen is hidden from a bug report's capture.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:clock/clock.dart';
import 'package:flutter/services.dart';
import 'package:heart/core/env/sentry.dart' show reportHealthFailure;
import 'package:heart/core/utils/visual.dart';
import 'package:heart/presentation/widgets/buttons.dart';
import 'package:heart/presentation/widgets/date_picker.dart';
import 'package:heart/presentation/widgets/info_plaque.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart/presentation/widgets/redacted.dart';
import 'package:heart/presentation/widgets/recovery_key.dart' show offerRecoveryKey;
import 'package:heart/presentation/widgets/responsive/metrics.dart';
import 'package:heart/presentation/widgets/timeline_chart.dart';
import 'package:heart_charts/heart_charts.dart' show ChartThreshold;
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart' show CheckInCadence;
import 'package:heart_state/heart_state.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

part 'check_in.dart';
part 'copy.dart';
part 'field.dart';
part 'form.dart';
part 'page.dart';
