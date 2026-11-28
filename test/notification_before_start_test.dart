import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart/core/env/notifications.dart';

/// Scheduling before the app has started a session.
///
/// `initNotifications` runs once a session has started, and for an account
/// that waits on a token fetched over the network. A launch on a bad
/// connection never got that far, and the time zone database, which was
/// loaded only there, stayed unloaded: every set marked done then threw
/// `LateInitializationError: Field '_local'` from the idle-workout schedule,
/// recorded fatal each time (#774, HEART-OF-YOURS-3B and six siblings).
///
/// Nothing here calls `initNotifications` or loads a time zone database, which
/// is the state that launch was in.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('dexterous.com/flutter/local_notifications');

  late List<MethodCall> calls;

  setUpAll(() {
    // `flutter test` runs no plugin registrant; see notification_refusal_test
    FlutterLocalNotificationsPlatform.instance = AndroidFlutterLocalNotificationsPlugin();
  });

  setUp(() {
    calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });

  final soon = DateTime.now().add(const Duration(minutes: 2));

  Map<Object?, Object?> scheduled() {
    final call = calls.singleWhere((each) => each.method == 'zonedSchedule');
    return call.arguments as Map<Object?, Object?>;
  }

  test('the idle-workout notification schedules', () async {
    await expectLater(scheduleWorkoutTimeoutNotification(soon, title: 'Still training?'), completes);

    expect(scheduled()['timeZoneName'], 'Etc/UTC');
  });

  test('a rest-timer notification schedules, for the instant it was asked for', () async {
    await expectLater(scheduleExerciseNotification('bench-press', soon, title: 'Rest complete!'), completes);

    final at = DateTime.parse('${scheduled()['scheduledDateTime']}Z');
    expect(at.difference(soon.toUtc()).inSeconds.abs(), lessThan(2));
  });
}
