// The launches an owed row went unsent on, and the server's refusals of a
// workout, as the device keeps them (#917).
import 'package:flutter_test/flutter_test.dart';
import 'package:heart/core/utils/remote_failures.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';

void main() {
  test("a server's refusal outlasts an update; a count of this build's skips is the build's", () async {
    final db = MockLocalDatabase();
    when(db.countOwedTry(any, any, any, build: anyNamed('build'))).thenAnswer((_) async => 1);
    when(db.getOwedTryRows(any, any, build: anyNamed('build'))).thenAnswer((_) async => <String>{});
    final tries = OwedTries(db, build: () => '1.20.0+1');

    await tries.countTry('workout refused', 'w1', 'u1');
    await tries.counted('workout refused', 'u1');
    await tries.countTry('workout', 'w1', 'u1');
    await tries.countTry('workout refused for its skips', 'w1', 'u1');

    verify(db.countOwedTry('workout refused', 'w1', 'u1', build: '')).called(1);
    verify(db.getOwedTryRows('workout refused', 'u1', build: '')).called(1);
    verify(db.countOwedTry('workout', 'w1', 'u1', build: '1.20.0+1')).called(1);
    verify(db.countOwedTry('workout refused for its skips', 'w1', 'u1', build: '1.20.0+1')).called(1);
  });
}
