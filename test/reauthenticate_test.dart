import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart/core/utils/reauthenticate.dart';

void main() {
  test('a token fetch that never answers is given up on at its bound, as a request is (#917)', () {
    fakeAsync((async) {
      Object? failed;
      String? taken;
      unawaited(
        reauthenticate(
          () => Completer<String?>().future,
          take: (token) => taken = token,
        ).then<void>((_) {}, onError: (Object error) => failed = error),
      );

      async.elapse(tokenTimeout + const Duration(seconds: 1));

      expect(failed, isA<TimeoutException>());
      expect(taken, isNull);
    });
  });

  test('a fresh token is handed to the API, and the request goes again', () async {
    String? taken;

    final mended = await reauthenticate(() async => 'fresh', take: (token) => taken = token);

    expect(mended, isTrue);
    expect(taken, 'fresh');
  });

  test('no token: nothing to mend', () async {
    expect(await reauthenticate(() async => null, take: (_) => fail('nothing to take')), isFalse);
  });
}
