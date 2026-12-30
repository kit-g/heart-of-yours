// A provider's `create` sees only the providers listed before it. `Workouts`
// reads the running build through `AppInfo` when its change feed lands, so
// `AppInfo` has to come first, or the read throws long after start-up.
import 'package:flutter_test/flutter_test.dart';
import 'package:heart_state/heart_state.dart';

import 'mocks.mocks.dart';
import 'support/harness.dart';

void main() {
  testWidgets('the context Workouts is made in can read AppInfo', (tester) async {
    final db = MockLocalDatabase();
    final api = MockApi();
    stubStartup(db, api);
    SharedPreferences.setMockInitialValues(pastOnboarding());
    await const TestAppHarness().pumpHeartApp(tester, db: db, api: api, cdn: MockCdn(), settle: false);

    final scope = find.byWidgetPredicate(
      (widget) => widget.runtimeType.toString() == '_InheritedProviderScope<Workouts?>',
    );
    expect(scope, findsOneWidget);
    expect(() => AppInfo.of(tester.element(scope)), returnsNormally);
  });
}
