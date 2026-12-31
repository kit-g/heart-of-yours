import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:sealbox/sealbox.dart';

import 'test_utils.dart';

/// Device keys and key delivery (#555), through the real encryption library
/// and a server that behaves as heart-api's routes do.
void main() {
  late _Server server;
  late List<Object> errors;

  DeviceKeys device(
    String userId, {
    _Vault? vault,
    RemoteAccess? remote,
    DateTime Function()? now,
    bool Function()? sharesNoteKeys,
    DeviceKind? Function()? kind,
    int? mostBackup,
  }) {
    final keys = DeviceKeys(
      service: server.as(userId),
      vault: vault ?? _Vault(),
      remote: remote ?? (RemoteAccess(hasToken: () => true)..account = true),
      onError: (error, {stacktrace}) => errors.add(error),
      now: now,
      sharesNoteKeys: sharesNoteKeys,
      kind: kind,
      mostBackup: mostBackup ?? KeyBackup.maxLength,
    );
    // what it left running reads no more
    addTearDown(keys.dispose);
    return keys;
  }

  /// [a] and [b], two devices of one account, let each other in as a
  /// compared code would: each vouches for the other while the server lists
  /// it as vouched for by no one.
  Future<void> approve(DeviceKeys a, DeviceKeys b) async {
    for (final (voucher, vouched) in [(a, b), (b, a)]) {
      if (server.devices[vouched.deviceId]! case final CryptoDevice device when device.vouchedBy == null) {
        await voucher.vouchFor(device);
      }
    }
  }

  /// Each side reads its queue in turn until the codes are on both screens.
  Future<void> codes(DeviceKeys phone, DeviceKeys tablet) async {
    await phone.approval.start(tablet.deviceId!);
    await tablet.receive();
    await phone.receive();
    await tablet.receive();
  }

  /// The whole comparison, both sides saying the codes match, until each
  /// heard the other is done.
  Future<void> compare(DeviceKeys phone, DeviceKeys tablet) async {
    await codes(phone, tablet);
    await phone.approval.confirm();
    await tablet.approval.confirm();
    await tablet.receive();
    await phone.receive();
    await tablet.receive();
    await phone.receive();
  }

  setUp(() {
    server = _Server()..connect('dana', 'sam');
    errors = [];
  });

  group('publishing', () {
    test('a start makes the keys, publishes them and stocks single-use keys', () async {
      final phone = device('dana');

      await phone.start('dana');

      expect(phone.status, DeviceKeysStatus.published);
      expect(server.devices.keys, [phone.deviceId]);
      expect(server.oneTimeKeys[phone.deviceId], hasLength(Sealbox.maxOneTimeKeys));
      expect(errors, isEmpty);
    });

    test('a device says what kind it is as it publishes, and the account reads it back (#785)', () async {
      final phone = device('dana', kind: () => .iphone);
      await phone.start('dana');
      final tablet = device('dana', kind: () => .androidTablet);
      await tablet.start('dana');
      // one from a build before kinds, or where the app can't tell
      final old = device('dana');
      await old.start('dana');

      await phone.devicesOf('dana');

      expect(server.devices[phone.deviceId]!.kind, DeviceKind.iphone);
      expect(phone.kindOf(phone.deviceId!), DeviceKind.iphone);
      expect(phone.kindOf(tablet.deviceId!), DeviceKind.androidTablet);
      expect(phone.kindOf(old.deviceId!), isNull, reason: 'it never said');
      expect(phone.kindOf('nobody'), isNull, reason: 'not on the list');
      expect(errors, isEmpty);
    });

    test('an app that fails to tell its kind still publishes, without one', () async {
      final phone = device('dana', kind: () => throw StateError('no display'));

      await phone.start('dana');

      expect(phone.status, DeviceKeysStatus.published);
      expect(server.devices[phone.deviceId]!.kind, isNull);
      expect(errors.single, isA<StateError>());
    });

    test('nothing is made or sent before a start, nor without a vault', () async {
      final vault = _Vault();
      device('dana', vault: vault);
      final noVault = DeviceKeys(service: server.as('dana'), vault: null);

      await noVault.start('dana');

      expect(vault.entries, isEmpty);
      expect(server.calls, isEmpty);
      expect(noVault.status, DeviceKeysStatus.off);
    });

    test('#937r3-2 keys started offline run: what they hold opens, and the start is heard', () async {
      final phone = device('dana', remote: RemoteAccess(allowed: false));
      var heard = 0;
      phone.addListener(() => heard++);
      expect(phone.keysRunning, isFalse);
      await phone.start('dana');
      expect(phone.keysRunning, isTrue);
      expect(heard, greaterThan(0));
    });

    test('#937r4-4 a start is heard after it is asked for, never inside the asking', () async {
      final phone = device('dana', remote: RemoteAccess(allowed: false));
      var asking = false;
      var heardInside = false;
      phone.addListener(() => heardInside |= asking);
      asking = true;
      final started = phone.start('dana');
      asking = false;
      await started;
      expect(heardInside, isFalse);
      expect(phone.keysRunning, isTrue);
    });

    test('#937r5-2 keys let go of right after their start say nothing after', () async {
      final phone = DeviceKeys(service: server.as('dana'), vault: _Vault(), remote: RemoteAccess(allowed: false));
      final started = phone.start('dana');
      phone.dispose();
      await started.catchError((Object _) {});
      await pumpEventQueue();
    });

    test('nothing goes over the wire without an account behind the session', () async {
      final phone = device('dana', remote: RemoteAccess(allowed: false));

      await phone.start('dana');

      expect(server.calls, isEmpty);
    });

    test('a stop forgets nothing on the device, and the next start is the same device', () async {
      final vault = _Vault();
      final phone = device('dana', vault: vault);
      await phone.start('dana');
      final id = phone.deviceId;

      phone.stop();
      expect(phone.status, DeviceKeysStatus.off);
      expect(phone.deviceId, isNull);
      server.calls.clear();
      await phone.start('dana');

      expect(phone.deviceId, id);
      expect(server.calls.where((each) => each.startsWith('publish')), isEmpty);
      expect(vault.entries.keys, everyElement(startsWith('keys.dana.')));
    });

    test('an id the server refuses as removed, and never took from here, starts over under a new one', () async {
      final vault = _Vault();
      final phone = device('dana', vault: vault);
      await phone.start('dana');
      final old = phone.deviceId!;
      server.remove(old);

      // keys this install never published, under an id the server says was
      // removed: as a phone restored over a removed one would be
      vault
        ..unpublish('dana')
        ..entries.remove('keys.dana.known');
      final again = device('dana', vault: vault);
      await again.start('dana');

      expect(again.deviceId, isNot(old));
      expect(server.devices.keys, [again.deviceId]);
      expect(again.status, DeviceKeysStatus.published);
    });

    test('a refusal leaves the keys unpublished and is reported, not thrown', () async {
      server.refuseNext['publish'] = refusedAs({'error': 'conflict', 'code': 'rate_limited'}, status: 429);
      final phone = device('dana');

      await phone.start('dana');

      expect(phone.status, DeviceKeysStatus.failed);
      expect(errors, [
        isRefusal('rate_limited'),
      ]);
      await phone.refresh();
      expect(phone.status, DeviceKeysStatus.published);
    });
  });

  group('a full account (#750)', () {
    Object full() => refusedAs({'error': 'conflict', 'code': 'device_limit'}, status: 409);

    test('a device the account has no room for waits, says so, and reports nothing', () async {
      server.refuseNext['publish'] = full();
      final phone = device('dana');

      await phone.start('dana');

      expect(phone.status, DeviceKeysStatus.full);
      expect(phone.deviceId, isNotNull);
      expect(errors, isEmpty);
      // nothing else goes out for a device the server doesn't know
      expect(server.calls.where((each) => !each.startsWith('publish')), isEmpty);
    });

    test('it goes on by itself at the next resume once there is room', () async {
      server.refuseNext['publish'] = full();
      final phone = device('dana');
      await phone.start('dana');

      await phone.refresh();

      expect(phone.status, DeviceKeysStatus.published);
      expect(server.devices.keys, [phone.deviceId]);
    });

    test("it goes on as soon as another device of the account's is removed elsewhere", () async {
      final tablet = device('dana');
      await tablet.start('dana');
      server.refuseNext['publish'] = full();
      final phone = device('dana');
      await phone.start('dana');
      expect(phone.status, DeviceKeysStatus.full);

      server.remove(tablet.deviceId!);
      await phone.devicesChanged('dana');

      expect(phone.status, DeviceKeysStatus.published);
      expect(errors, isEmpty);
    });

    test('it removes nothing: the server knows nothing of it to take its word', () async {
      final tablet = device('dana');
      await tablet.start('dana');
      server.refuseNext['publish'] = full();
      final phone = device('dana');
      await phone.start('dana');

      await expectLater(
        phone.remove(tablet.deviceId!),
        throwsA(isA<RemovalRefused>().having((refused) => refused.reason, 'reason', RemovalRefusal.notJoined)),
      );
      expect(server.calls.where((each) => each.startsWith('remove')), isEmpty);
      expect(server.devices.keys, contains(tablet.deviceId));
    });

    test('still full after a removal elsewhere: it waits again, quietly', () async {
      final tablet = device('dana');
      await tablet.start('dana');
      server.refuseNext['publish'] = full();
      final phone = device('dana');
      await phone.start('dana');

      server.refuseNext['publish'] = full();
      await phone.devicesChanged('dana');

      expect(phone.status, DeviceKeysStatus.full);
      expect(errors, isEmpty);
    });
  });

  group('waiting for a place (#750)', () {
    late DeviceKeys tablet;
    late DeviceKeys phone;

    /// The tablet in the account's one place, the phone waiting for it.
    Future<void> waiting() async {
      server.places = 1;
      tablet = device('dana');
      await tablet.start('dana');
      server.calls.clear();
      phone = device('dana');
      await phone.start('dana');
    }

    test('what it seals goes to nobody, and the send says it is waiting (#777)', () async {
      await waiting();
      final student = device('sam');
      await student.start('sam');
      await phone.seal('thread-1', 'hello');

      await expectLater(
        phone.share('thread-1', userId: 'sam'),
        throwsA(isA<KeysNotPublished>().having((e) => e.status, 'status', DeviceKeysStatus.waiting)),
      );
    });

    test('the server records it, it says so, and reports nothing', () async {
      await waiting();

      expect(phone.status, DeviceKeysStatus.waiting);
      expect(server.waiting.keys, [phone.deviceId]);
      expect(errors, isEmpty);
      expect(server.calls, ['publish dana'], reason: 'nothing it would use the queue or its keys for');
    });

    test('the account lists it as waiting, apart from the devices sent to', () async {
      await waiting();

      await tablet.devicesOf('dana');

      expect(tablet.peer('dana')!.devices.map((each) => each.id), [tablet.deviceId]);
      expect(tablet.waiting.map((each) => each.id), [phone.deviceId]);
    });

    test('a waiting device added after this one is removed from here at once', () async {
      server.places = 1;
      phone = device('dana');
      await phone.start('dana');
      tablet = device('dana');
      await tablet.start('dana');
      expect(tablet.status, DeviceKeysStatus.waiting);

      await phone.devicesOf('dana');
      await phone.remove(tablet.deviceId!);

      expect(server.waiting, isEmpty);
      expect(server.removals.single.removedBy, phone.deviceId);
      expect(errors, isEmpty);
    });

    test('one added before it waits for its first day, said with when, and not reported', () async {
      await waiting();
      await phone.devicesOf('dana');
      final predicted = phone.removableAt(server.devices[tablet.deviceId]!);

      RemovalRefused? refused;
      try {
        await phone.remove(tablet.deviceId!);
      } on RemovalRefused catch (caught) {
        refused = caught;
      }

      expect(refused?.reason, RemovalRefusal.tooNew);
      final at = server.waiting[phone.deviceId]!.createdAt.add(const Duration(days: 1));
      expect(refused?.removableAt?.difference(at).inSeconds.abs(), lessThan(1));
      expect(predicted?.difference(at).inSeconds.abs(), lessThan(1), reason: 'told here before it is asked');
      expect(server.devices.keys, contains(tablet.deviceId));
      expect(errors, isEmpty);
    });

    test('a day on, it removes the older one, and takes its place at once', () async {
      await waiting();
      server.age(phone.deviceId!, const Duration(days: 1, minutes: 1));
      await phone.devicesOf('dana');
      expect(phone.removableAt(server.devices[tablet.deviceId]!), isNull);

      await phone.remove(tablet.deviceId!);

      expect(phone.status, DeviceKeysStatus.published);
      expect(server.devices.keys, [phone.deviceId]);
      expect(phone.peer('dana')!.devices.map((each) => each.id), [phone.deviceId]);
      expect(errors, isEmpty);
    });

    test('removed from elsewhere while it waits, it forgets its keys and comes back only when asked', () async {
      await waiting();
      final old = phone.deviceId!;

      server.remove(old, by: tablet.deviceId);
      // nothing tells it but its next try for a place
      await phone.refresh();

      expect(phone.status, DeviceKeysStatus.removed);
      expect(phone.deviceId, isNull);
      expect(server.devices.keys, [tablet.deviceId], reason: 'no new device by itself');
      expect(server.waiting, isEmpty);
      expect(errors, isEmpty);
    });

    test('a device whose place went to another while it was away waits again, keys kept', () async {
      final vault = _Vault();
      phone = device('dana', vault: vault);
      final student = device('sam');
      await phone.start('dana');
      await student.start('sam');
      final id = phone.deviceId!;
      final sealed = await phone.seal('thread-1', 'hello');
      // not seen for long: the server gave its place away, and keeps it waiting
      server
        ..waiting[id] = server.devices.remove(id)!
        ..places = 0;

      await phone.devicesOf('dana');

      expect(phone.status, DeviceKeysStatus.waiting);
      expect(phone.deviceId, id);
      final opened = await phone.open('thread-1', [
        (id: 'm1', senderId: 'dana', content: sealed.content, commitment: sealed.commitment),
      ]);
      expect((opened.single as Opened).text, 'hello', reason: 'nothing forgotten');

      server.places = 1;
      await phone.refresh();

      expect(phone.status, DeviceKeysStatus.published);
      expect(phone.deviceId, id);
      expect(errors, isEmpty);
    });

    test("it takes a place as soon as one is free, on a change to the account's devices", () async {
      await waiting();

      server.remove(tablet.deviceId!);
      await phone.devicesChanged('dana');

      expect(phone.status, DeviceKeysStatus.published);
      expect(phone.peer('dana')!.devices.map((each) => each.id), [phone.deviceId]);
    });
  });

  group('signing a removal (#750)', () {
    test('the message is these bytes, the removed id in lower case and the account id as it is', () {
      final message = DeviceKeys.removeMessage(
        ownerId: 'MuffinUid551191',
        deviceId: '01A1B7D4-BDD4-7E28-A0CD-B45015FF37B3',
        signedAt: 1764115200,
      );

      expect(
        utf8.encode(message),
        utf8.encode(
          'heart-of.me/remove-device/v1\n'
          'MuffinUid551191\n'
          '01a1b7d4-bdd4-7e28-a0cd-b45015ff37b3\n'
          '1764115200',
        ),
      );
    });

    test("each removal is signed by this device's key, over that message, now", () async {
      final phone = device('dana');
      final tablet = device('dana');
      await phone.start('dana');
      await tablet.start('dana');
      final before = DateTime.now().millisecondsSinceEpoch ~/ 1000;

      await phone.remove(tablet.deviceId!);

      final signed = server.signedRemovals.single;
      expect(signed.removedBy, phone.deviceId);
      expect(signed.signedAt, inInclusiveRange(before, before + 5));
      expect(
        Sealbox.verifySignature(
          signingKey: server.devices[phone.deviceId]!.signingKey,
          message: DeviceKeys.removeMessage(ownerId: 'dana', deviceId: tablet.deviceId!, signedAt: signed.signedAt),
          signature: signed.signature,
        ),
        isTrue,
      );
    });

    test("a clock too far off is said as that, and isn't reported", () async {
      final phone = device('dana', now: () => DateTime.now().subtract(const Duration(hours: 1)));
      final tablet = device('dana');
      await phone.start('dana');
      await tablet.start('dana');

      await expectLater(
        phone.remove(tablet.deviceId!),
        throwsA(isA<RemovalRefused>().having((refused) => refused.reason, 'reason', RemovalRefusal.clock)),
      );
      expect(errors, isEmpty);
    });

    test('a signature the server refuses goes to whoever asked, as it came', () async {
      final phone = device('dana');
      final tablet = device('dana');
      await phone.start('dana');
      await tablet.start('dana');
      server.refuseNext['remove'] = refusedAs({'error': 'bad request', 'code': 'bad_signature'});

      await expectLater(phone.remove(tablet.deviceId!), throwsA(isRefusal('bad_signature')));
    });

    test("one the server doesn't know is said, and reported: it thought it did", () async {
      final phone = device('dana');
      final tablet = device('dana');
      await phone.start('dana');
      await tablet.start('dana');
      server.refuseNext['remove'] = refusedAs({'error': 'bad request', 'code': 'unknown_device'});

      await expectLater(
        phone.remove(tablet.deviceId!),
        throwsA(isA<RemovalRefused>().having((refused) => refused.reason, 'reason', RemovalRefusal.notJoined)),
      );
      expect(errors, [isRefusal('unknown_device')]);
    });

    test('a device removed itself, on the way, forgets its keys and answers quietly', () async {
      final phone = device('dana');
      final tablet = device('dana');
      final ipad = device('dana');
      for (final keys in [phone, tablet, ipad]) {
        await keys.start('dana');
      }
      server.remove(phone.deviceId!, by: tablet.deviceId);

      await phone.remove(ipad.deviceId!);

      expect(phone.status, DeviceKeysStatus.removed);
      expect(server.devices.keys, contains(ipad.deviceId));
      expect(errors, isEmpty);
    });
  });

  group('what the account removed lately (#750)', () {
    test('is read with its devices, newest first, each by which device', () async {
      final phone = device('dana');
      final tablet = device('dana');
      final ipad = device('dana');
      for (final keys in [phone, tablet, ipad]) {
        await keys.start('dana');
      }
      server.remove(ipad.deviceId!, by: tablet.deviceId);
      await phone.remove(tablet.deviceId!);
      await phone.devicesOf('dana');

      expect(phone.removedLately.map((each) => (each.id, each.removedBy)), [
        (tablet.deviceId, phone.deviceId),
        (ipad.deviceId, tablet.deviceId),
      ]);
    });

    test('naming this device says it was removed, before its absence would', () async {
      final phone = device('dana');
      final tablet = device('dana');
      await phone.start('dana');
      await tablet.start('dana');
      server.remove(phone.deviceId!, by: tablet.deviceId);

      await expectLater(phone.devicesOf('dana'), throwsStateError);

      expect(phone.status, DeviceKeysStatus.removed);
      expect(errors, isEmpty);
    });
  });

  group('a device the server removed (#750)', () {
    test('learns it from a refusal, forgets every key it held, and says so without a report', () async {
      final vault = _Vault();
      final phone = device('dana', vault: vault);
      final student = device('sam');
      await phone.start('dana');
      await student.start('sam');
      await phone.seal('thread-1', 'hello');
      await phone.share('thread-1', userId: 'sam');
      await phone.sealNote('n1', connectionId: 'connection-sam', text: 'a note');
      expect(vault.entries.length, greaterThan(5));

      server.remove(phone.deviceId!);
      await phone.refresh();

      expect(phone.status, DeviceKeysStatus.removed);
      expect(phone.deviceId, isNull);
      expect(vault.entries.keys, ['keys.dana.removed'], reason: 'nothing but the mark that it was');
      expect(errors, isEmpty);
      expect(phone.seal('thread-1', 'again'), throwsStateError);
      expect(await phone.open('thread-1', []), isEmpty);
      // what a message still waiting here meets: a state, said as one (#777)
      await expectLater(
        phone.share('thread-1', userId: 'sam'),
        throwsA(isA<KeysNotPublished>().having((e) => e.status, 'status', DeviceKeysStatus.removed)),
      );
    });

    test('learns it from the account list it reads, as on a change to the devices', () async {
      final phone = device('dana');
      final tablet = device('dana');
      await phone.start('dana');
      await tablet.start('dana');

      server.remove(phone.deviceId!);
      await phone.devicesChanged('dana');

      expect(phone.status, DeviceKeysStatus.removed);
      expect(errors, isEmpty);
    });

    test('a device not on the server yet is not removed by a list without it', () async {
      final phone = device('dana');
      final tablet = device('dana');
      await tablet.start('dana');
      server.refuseNext['publish'] = refusedAs({'error': 'conflict', 'code': 'device_limit'}, status: 409);
      await phone.start('dana');

      await phone.devicesOf('dana');

      expect(phone.status, DeviceKeysStatus.full);
    });

    test('cut short while forgetting, a relaunch forgets the rest before it could seal or answer', () async {
      final vault = _Vault();
      final phone = device('dana', vault: vault);
      final student = device('sam');
      await phone.start('dana');
      await student.start('sam');
      final sealed = await phone.seal('thread-1', 'hello');
      phone.stop();
      // the mark went in, and the app was gone before the rest
      vault.entries['keys.dana.removed'] = '1';

      final again = device('dana', vault: vault);
      await again.start('dana');

      expect(again.status, DeviceKeysStatus.removed);
      expect(vault.entries.keys, ['keys.dana.removed']);
      expect(again.seal('thread-1', 'more'), throwsStateError);
      final opened = await again.open('thread-1', [
        (id: 'm1', senderId: 'dana', content: sealed.content, commitment: sealed.commitment),
      ]);
      expect(opened.single, isA<Locked>());
      expect(server.calls.where((each) => each.startsWith('enqueue')), isEmpty);
      expect(errors, isEmpty);
    });

    test('comes back only when asked, as a new device', () async {
      final vault = _Vault();
      final phone = device('dana', vault: vault);
      await phone.start('dana');
      final old = phone.deviceId;
      server.remove(old!);
      await phone.refresh();
      await phone.refresh();
      expect(phone.status, DeviceKeysStatus.removed, reason: 'not by itself');

      await phone.startOver();

      expect(phone.status, DeviceKeysStatus.published);
      expect(phone.deviceId, isNot(old));
      expect(server.devices.keys, [phone.deviceId]);
      expect(vault.entries.keys, isNot(contains('keys.dana.removed')));
      expect(errors, isEmpty);
    });
  });

  group('removing a device (#750)', () {
    test('this device is never removed from here', () async {
      final phone = device('dana');
      await phone.start('dana');

      expect(phone.remove(phone.deviceId!), throwsArgumentError);
      expect(server.removed, isEmpty);
    });

    test('what the server says goes to whoever asked, and nothing changes', () async {
      final phone = device('dana');
      final tablet = device('dana');
      await phone.start('dana');
      await tablet.start('dana');
      server.refuseNext['remove'] = refusedAs({'error': 'forbidden', 'code': 'forbidden'}, status: 403);

      await expectLater(phone.remove(tablet.deviceId!), throwsA(isRefusal('forbidden')));
      expect(server.devices.keys, contains(tablet.deviceId));
    });

    test('one removed already, elsewhere, counts as removed from here', () async {
      final phone = device('dana');
      final tablet = device('dana');
      await phone.start('dana');
      await tablet.start('dana');
      await phone.devicesOf('dana');
      server.remove(tablet.deviceId!);

      await phone.remove(tablet.deviceId!);

      expect(phone.peer('dana')!.devices.map((each) => each.id), [phone.deviceId]);
      expect(errors, isEmpty);
    });

    test('removed, even when the list after it fails to read: the removal is kept', () async {
      final phone = device('dana');
      final tablet = device('dana');
      await phone.start('dana');
      await tablet.start('dana');
      await phone.devicesOf('dana');
      server.refuseNext['devices'] = TimeoutException('offline');

      await phone.remove(tablet.deviceId!);

      expect(server.removed, {tablet.deviceId});
      expect(phone.peer('dana')!.devices.map((each) => each.id), [phone.deviceId]);
      expect(errors, [isA<TimeoutException>()]);
    });
  });

  group('stopping', () {
    test('a stop while a refresh is on its way ends it there', () async {
      final vault = _Vault();
      final coach = device('dana', vault: vault);
      await coach.start('dana');
      // enough claimed that the refresh would restock
      server.oneTimeKeys[coach.deviceId]!.removeRange(0, 30);
      final hold = server.holds['queue'] = Completer();
      server.calls.clear();
      final refreshing = coach.refresh();
      await server.called('queue');

      coach.stop();
      final stored = {...vault.entries};
      hold.complete();
      await refreshing;

      expect(server.calls, ['queue dana']);
      expect(server.oneTimeKeys[server.devices.keys.single], hasLength(20));
      expect(vault.entries, stored);
      expect(coach.deviceId, isNull);
      expect(coach.status, DeviceKeysStatus.off);
      expect(errors, isEmpty);
    });

    test('the next account to sign in gets its own device, never the last one', () async {
      final vault = _Vault();
      var who = 'dana';
      final phone = DeviceKeys(
        service: server.signedIn(() => who),
        vault: vault,
        remote: RemoteAccess(hasToken: () => true)..account = true,
        onError: (error, {stacktrace}) => errors.add(error),
      );
      await phone.start('dana');
      final dana = phone.deviceId!;
      final hold = server.holds['queue'] = Completer();
      final refreshing = phone.refresh();
      await server.called('queue');

      phone.onSignOut();
      Map<String, String> danas() => {
        for (final MapEntry(:key, :value) in vault.entries.entries)
          if (key.startsWith('keys.dana.')) key: value,
      };
      final stored = danas();
      who = 'sam';
      final starting = phone.start('sam');
      hold.complete();
      await refreshing;
      await starting;

      expect(phone.deviceId, isNot(dana));
      expect(server.devices[phone.deviceId]!.userId, 'sam');
      expect(phone.status, DeviceKeysStatus.published);
      // dana's queued restock never ran, as dana or on sam's keys
      expect(danas(), stored);
      expect(errors, isEmpty);
    });
  });

  group('fingerprint', () {
    test('is read while the network is busy, without waiting for it', () async {
      final coach = device('dana');
      await coach.start('dana');
      final hold = server.holds['devices'] = Completer();
      final reading = coach.devicesOf('sam');
      await server.called('devices');

      final fingerprint = await coach.fingerprint().timeout(const Duration(seconds: 1));

      expect(fingerprint, hasLength(22));
      hold.complete();
      await reading;
    });

    test('asked while the keys are first made, names the one device made and published', () async {
      final vault = _Vault();
      final coach = device('dana', vault: vault);

      final starting = coach.start('dana');
      final fingerprints = await Future.wait([coach.fingerprint(), coach.fingerprint()]);
      await starting;

      final published = server.devices.values.single;
      expect(published.id, coach.deviceId);
      expect(
        fingerprints,
        everyElement(
          Sealbox.fingerprint(
            identityKey: published.identityKey,
            signingKey: published.signingKey,
            context: DeviceKeys.fingerprintContext,
          ),
        ),
      );
    });

    test('is null while keys are off', () async {
      expect(await device('dana').fingerprint(), isNull);
    });
  });

  group('single-use keys', () {
    test('restocked once claims bring the server below half', () async {
      final phone = device('dana');
      await phone.start('dana');
      // claimed, and never used to start a session: the library still holds them
      server.oneTimeKeys[phone.deviceId]!.removeRange(0, 30);

      await phone.refresh();

      // only as many as the library has room for
      expect(server.oneTimeKeys[phone.deviceId], hasLength(20));
    });

    test('a key spent on a session makes room for a new one', () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      server.oneTimeKeys[coach.deviceId]!.removeRange(0, 30);
      await student.deliver(userId: 'dana', kind: 'sample', payload: 'k');
      await coach.refresh();

      expect(server.oneTimeKeys[coach.deviceId], hasLength(20));
    });

    test('the fallback key is replaced after a week', () async {
      var now = DateTime.utc(2026, 11, 11);
      final phone = device('dana', now: () => now);
      await phone.start('dana');
      final first = server.devices[phone.deviceId]!.fallbackKey;

      now = now.add(const Duration(days: 8));
      await phone.refresh();

      expect(server.devices[phone.deviceId]!.fallbackKey, isNot(first));
    });
  });

  group('checking the other side', () {
    test("an invitation's fingerprint pins the coach's device", () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      final fingerprint = await coach.fingerprint();

      final peer = await student.devicesOf('dana', fingerprint: fingerprint);

      expect(fingerprint, hasLength(22));
      expect(peer.check, PeerCheck.matched);
      expect(peer.devices.single.trust, DeviceTrust.pinned);
      expect(student.peer('dana'), same(peer));
    });

    test('without a fingerprint there is nothing to check against', () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');

      final peer = await student.devicesOf('dana');

      expect(peer.check, PeerCheck.nothingToCheck);
      expect(peer.devices.single.trust, DeviceTrust.unverified);
    });

    test('keys that do not match the fingerprint are refused, and nothing is sent', () async {
      final coach = device('dana');
      final impostor = device('dana');
      final student = device('sam');
      await coach.start('dana');
      final fingerprint = await coach.fingerprint();
      server.remove(coach.deviceId!);
      await impostor.start('dana');
      await student.start('sam');
      server.calls.clear();

      expect((await student.devicesOf('dana', fingerprint: fingerprint)).check, PeerCheck.mismatch);
      await expectLater(
        student.deliver(userId: 'dana', kind: 'sample', payload: 'k', fingerprint: fingerprint),
        throwsA(isA<KeyMismatch>()),
      );
      expect(server.calls.where((each) => each.startsWith('claim') || each.startsWith('enqueue')), isEmpty);
    });

    test('someone who accepted on the web holds no keys yet', () async {
      final student = device('sam');
      await student.start('sam');

      expect((await student.devicesOf('dana')).check, PeerCheck.noDevices);
    });

    test('a device vouched for by a pinned one is trusted, a bad vouch is not', () async {
      final phone = device('dana');
      final tablet = device('dana');
      final stranger = device('dana');
      final student = device('sam');
      await phone.start('dana');
      await tablet.start('dana');
      await stranger.start('dana');
      await student.start('sam');
      final vouched = await phone.vouchFor(server.devices[tablet.deviceId]!);
      // the phone's signature, over another device's keys
      server.vouch(stranger.deviceId!, by: phone.deviceId!, signature: vouched.signature!);

      final peer = await student.devicesOf('dana', fingerprint: await phone.fingerprint());
      final trust = {for (final each in peer.devices) each.id: each.trust};

      expect(trust, {
        phone.deviceId: DeviceTrust.pinned,
        tablet.deviceId: DeviceTrust.vouched,
        stranger.deviceId: DeviceTrust.unverified,
      });
    });

    test('a vouch reaches the server once, and a different one after it is refused', () async {
      final phone = device('dana');
      final tablet = device('dana');
      final laptop = device('dana');
      await phone.start('dana');
      await tablet.start('dana');
      await laptop.start('dana');
      await phone.devicesOf('dana');
      final fresh = server.devices[tablet.deviceId]!;

      final vouched = await phone.vouchFor(fresh);

      expect((vouched.vouchedBy, server.devices[tablet.deviceId]!.vouchedBy), (phone.deviceId, phone.deviceId));
      expect(phone.peer('dana')!.devices.firstWhere((each) => each.id == tablet.deviceId).trust, DeviceTrust.vouched);
      // the same again, as after a lost answer: the device as it is
      expect((await phone.vouchFor(fresh)).signature, vouched.signature);
      await expectLater(laptop.vouchFor(fresh), throwsA(isRefusal('already_vouched')));
      expect(server.devices[tablet.deviceId]!.vouchedBy, phone.deviceId);
    });

    test('a device vouches only once it is published, and never for itself', () async {
      server.refuseNext['publish'] = refusedAs({'error': 'conflict', 'code': 'device_limit'}, status: 409);
      final phone = device('dana');
      final tablet = device('dana');
      await phone.start('dana');
      await tablet.start('dana');
      server.calls.clear();

      await expectLater(phone.vouchFor(server.devices[tablet.deviceId]!), throwsStateError);
      await phone.refresh();
      await expectLater(tablet.vouchFor(server.devices[tablet.deviceId]!), throwsStateError);
      expect(server.calls.where((each) => each.startsWith('vouch')), isEmpty);
    });

    test('a device added after the first look is said to be new', () async {
      final phone = device('dana');
      final student = device('sam');
      await phone.start('dana');
      await student.start('sam');
      expect((await student.devicesOf('dana')).added, isEmpty);

      final tablet = device('dana');
      await tablet.start('dana');
      await student.devicesChanged('dana');

      expect(student.peer('dana')!.added.map((each) => each.id), [tablet.deviceId]);
      expect(student.peer('dana')!.added.single.vouched, isFalse);
    });

    test("someone the account has no connection with can't be read", () async {
      final student = device('sam');
      await student.start('sam');

      await student.devicesChanged('riley');

      expect(errors.single, isRefusal('forbidden'));
    });
  });

  group('delivery', () {
    test("reaches every one of the other person's devices, sealed, and back", () async {
      final phone = device('dana');
      final tablet = device('dana');
      final student = device('sam');
      await phone.start('dana');
      await tablet.start('dana');
      await student.start('sam');
      final received = <String, List<String>>{};
      for (final (name, keys) in [('phone', phone), ('tablet', tablet), ('student', student)]) {
        await keys.on('sample', (delivery) async {
          (received[name] ??= []).add('${delivery.fromUserId}: ${delivery.payload}');
        });
      }

      await student.deliver(userId: 'dana', kind: 'sample', payload: 'the key to a thread');
      // the server holds sealed text only
      expect(server.queue.map((each) => each.content), everyElement(isNot(contains('the key to a thread'))));
      await phone.receive();
      await tablet.receive();
      await phone.deliver(userId: 'sam', kind: 'sample', payload: 'one back');
      await student.receive();

      expect(received, {
        'phone': ['sam: the key to a thread'],
        'tablet': ['sam: the key to a thread'],
        'student': ['dana: one back'],
      });
      expect(server.queue, isEmpty);
      expect(errors, isEmpty);
    });

    test("a thread's key fits in one item, first message and all", () async {
      final coachVault = _Vault();
      final coach = device('dana', vault: coachVault);
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      // what messages (#556) send, as the share builds it: a stored thread's
      // key with the thread's id, the device that made it and its proof (#756)
      const threadId = '01a1b7d4-be57-7a8e-aad3-42e570245e85';
      await student.seal(threadId, 'hello');

      await student.share(threadId, userId: 'dana');

      final sent = server.queue.single;
      expect(sent.kind, DeviceKeys.threadKeyKind);
      expect(sent.content.length, lessThan(1024));
      // nothing the test's own ids made shorter: a device's id is as long as
      // the thread's, and the proof is a whole signature
      expect(student.deviceId, hasLength(threadId.length));
      await coach.receive();
      final kept = jsonDecode(coachVault.entries['keys.dana.thread.$threadId.in']!) as Map;
      expect(((kept.values.single as Map)['maker'] as Map)['proof'], hasLength(86));
    });

    test("a launch's worth of thread keys reads their sender's devices once (#756)", () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      for (final thread in ['t1', 't2', 't3']) {
        await coach.seal(thread, 'hello');
        await coach.share(thread, userId: 'sam');
      }
      server.calls.clear();

      await student.receive();

      // the list the queue was read against proves each key: no read per key
      expect(server.calls.where((each) => each == 'devices sam dana'), hasLength(1));
      expect(errors, isEmpty);
    });

    test('a session is started once: later items need no claim', () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      final payloads = <String>[];
      await coach.on('sample', (delivery) async => payloads.add(delivery.payload));

      await student.deliver(userId: 'dana', kind: 'sample', payload: 'one');
      await student.deliver(userId: 'dana', kind: 'sample', payload: 'two');
      await coach.receive();
      await student.deliver(userId: 'dana', kind: 'sample', payload: 'three');
      await coach.receive();

      expect(server.calls.where((each) => each == 'claim sam dana'), hasLength(1));
      expect(payloads, ['one', 'two', 'three']);
    });

    test('a send to someone who added a device spends a key on that device alone (heart-api#424)', () async {
      final phone = device('dana');
      final student = device('sam');
      await phone.start('dana');
      await student.start('sam');
      await student.deliver(userId: 'dana', kind: 'sample', payload: 'one');
      final tablet = device('dana');
      await tablet.start('dana');
      final phoneKeys = server.oneTimeKeys[phone.deviceId]!.length;

      await student.deliver(userId: 'dana', kind: 'sample', payload: 'two');

      expect(server.claims, [
        [phone.deviceId],
        [tablet.deviceId],
      ]);
      expect(server.oneTimeKeys[phone.deviceId], hasLength(phoneKeys));
      expect(server.queue.map((each) => each.recipientDeviceId), [phone.deviceId, phone.deviceId, tablet.deviceId]);
      expect(errors, isEmpty);
    });

    test('a device a send leaves out is not claimed from', () async {
      final phone = device('dana');
      final tablet = device('dana');
      final student = device('sam');
      await phone.start('dana');
      await tablet.start('dana');
      await student.start('sam');

      await student.deliver(userId: 'dana', kind: 'sample', payload: 'k', to: (each) => each.id == phone.deviceId);

      expect(server.claims, [
        [phone.deviceId],
      ]);
      expect(server.oneTimeKeys[tablet.deviceId], hasLength(Sealbox.maxOneTimeKeys));
    });

    test('more than ten devices are claimed from ten at a time', () async {
      final coach = List.generate(11, (_) => device('dana'));
      for (final each in coach) {
        await each.start('dana');
      }
      final student = device('sam');
      await student.start('sam');

      await student.deliver(userId: 'dana', kind: 'sample', payload: 'k');

      expect(server.claims.map((each) => each?.length), [10, 1]);
      expect(server.queue, hasLength(11));
    });

    test('a device gone between the list and the claim gets nothing now, and is reported', () async {
      final phone = device('dana');
      final tablet = device('dana');
      final student = device('sam');
      await phone.start('dana');
      await tablet.start('dana');
      await student.start('sam');
      final hold = server.holds['claim'] = Completer<void>();

      final sending = student.deliver(userId: 'dana', kind: 'sample', payload: 'k');
      await server.called('claim');
      server.remove(tablet.deviceId!);
      hold.complete();
      await sending;

      expect(server.queue.map((each) => each.recipientDeviceId), [phone.deviceId]);
      expect(errors.single, isA<KeysUnclaimed>().having((error) => error.count, 'count', 1));
    });

    test("the account's own id reaches its other devices", () async {
      final phone = device('dana');
      final tablet = device('dana');
      await phone.start('dana');
      await tablet.start('dana');
      final payloads = <String>[];
      await tablet.on('sample', (delivery) async => payloads.add(delivery.payload));

      await phone.deliver(userId: 'dana', kind: 'sample', payload: 'mine');
      await tablet.receive();

      expect(payloads, ['mine']);
      expect(server.queue, isEmpty);
    });

    test('what has no handler yet waits on the device, confirmed, until one comes', () async {
      final vault = _Vault();
      final coach = device('dana', vault: vault);
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');

      await student.deliver(userId: 'dana', kind: 'sample', payload: 'later');
      await coach.receive();
      expect(server.queue, isEmpty);

      // a later launch: the item opened once, and is still there
      final relaunched = device('dana', vault: vault);
      await relaunched.start('dana');
      final payloads = <String>[];
      await relaunched.on('sample', (delivery) async => payloads.add(delivery.payload));

      expect(payloads, ['later']);
      expect(vault.entries['keys.dana.inbox'], isNot(contains('later')));
    });

    test('a handler that fails is handed the item again', () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      var fail = true;
      final payloads = <String>[];
      await coach.on('sample', (delivery) async {
        if (fail) throw StateError('not yet');
        payloads.add(delivery.payload);
      });

      await student.deliver(userId: 'dana', kind: 'sample', payload: 'again');
      await coach.receive();
      fail = false;
      await coach.receive();

      expect(payloads, ['again']);
    });

    test('a handler may send in turn', () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      await coach.on('key_request', (delivery) {
        return coach.deliver(userId: delivery.fromUserId, kind: 'sample', payload: 'asked for');
      });
      final payloads = <String>[];
      await student.on('sample', (delivery) async => payloads.add(delivery.payload));

      await student.deliver(userId: 'dana', kind: 'key_request', payload: 'thread-1');
      await coach.receive();
      await student.receive();

      expect(payloads, ['asked for']);
    });

    test('an item from a device its sender does not list is dropped, and said by its code', () async {
      final coach = device('dana');
      await coach.start('dana');
      server.queue.add(
        QueuedItem(
          id: uuidV7(),
          recipientDeviceId: coach.deviceId!,
          senderDeviceId: '01a1b7d4-bdd4-7877-bb95-22ef017880bf',
          senderUserId: 'sam',
          kind: 'sample',
          content: 'v1.0.AAAA',
          createdAt: DateTime.now(),
        ),
      );

      await coach.receive();

      expect(server.queue, isEmpty);
      expect(errors.single, isA<KeyFailure>().having((error) => error.code, 'code', 'unknown_sender'));
    });

    test("whose it is comes from the server, and that account's list has to name the device", () async {
      final coach = device('dana');
      final student = device('sam');
      server.connect('dana', 'riley');
      await coach.start('dana');
      await student.start('sam');
      final from = <String>[];
      await coach.on('sample', (delivery) async => from.add(delivery.fromUserId));
      await student.deliver(userId: 'dana', kind: 'sample', payload: 'one');
      await coach.receive();
      expect(from, ['sam']);

      // the same device, said to be someone else's
      await student.deliver(userId: 'dana', kind: 'sample', payload: 'two');
      final [item] = server.queue;
      server.queue[0] = _sentBy(item, 'riley');
      await coach.receive();

      expect(server.queue, isEmpty);
      expect(from, ['sam']);
      expect(errors.single, isA<KeyFailure>().having((error) => error.code, 'code', 'unknown_sender'));
    });

    test("an item whose sender's account is gone can't be checked, and is dropped", () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      final payloads = <String>[];
      await coach.on('sample', (delivery) async => payloads.add(delivery.payload));
      await student.deliver(userId: 'dana', kind: 'sample', payload: 'k');
      server.queue[0] = _sentBy(server.queue.single, null);
      server.calls.clear();

      await coach.receive();

      expect(server.queue, isEmpty);
      expect(payloads, isEmpty);
      expect(server.calls.where((each) => each.startsWith('devices')), isEmpty);
      expect(errors.single, isA<KeyFailure>().having((error) => error.code, 'code', 'unknown_sender'));
    });

    test("a wake naming this device reads its queue, and one naming another device doesn't", () async {
      final phone = device('dana');
      final tablet = device('dana');
      final student = device('sam');
      await phone.start('dana');
      await tablet.start('dana');
      await student.start('sam');
      final payloads = <String>[];
      await phone.on('sample', (delivery) async => payloads.add(delivery.payload));
      await student.deliver(userId: 'dana', kind: 'sample', payload: 'k', to: (each) => each.id == phone.deviceId);
      server.calls.clear();

      await phone.queueWaiting(tablet.deviceId!);
      expect(server.calls, isEmpty);

      await phone.queueWaiting(phone.deviceId!);
      expect(payloads, ['k']);
      expect(server.queue, isEmpty);
    });

    test('a wake that finds the server out leaves the item for the next read, and is reported', () async {
      final coach = device('dana');
      await coach.start('dana');
      server.refuseNext['queue'] = TimeoutException('no answer');

      await coach.queueWaiting(coach.deviceId!);

      expect(errors.single, isA<TimeoutException>());
    });

    for (final (why, failure) in [
      (
        'a rate limit',
        refusedAs({'error': 'too many requests', 'code': 'rate_limited', 'retryAfter': 60}, status: 429),
      ),
      ('the server failing', const ServerFailed()),
      ('no network', TimeoutException('no answer')),
    ]) {
      test("$why reading the sender's devices leaves the item for the next receive", () async {
        final coach = device('dana');
        final student = device('sam');
        await coach.start('dana');
        await student.start('sam');
        final payloads = <String>[];
        await coach.on('sample', (delivery) async => payloads.add(delivery.payload));
        await student.deliver(userId: 'dana', kind: 'sample', payload: 'one');
        await student.deliver(userId: 'dana', kind: 'sample', payload: 'two');

        server.refuseNext['devices'] = failure;
        await coach.receive();

        // both wait, in order, rather than the second opening without the first
        expect(server.queue, hasLength(2));
        expect(payloads, isEmpty);
        expect(errors, [failure]);

        await coach.receive();

        expect(payloads, ['one', 'two']);
        expect(server.queue, isEmpty);
      });
    }

    test('an item from someone the account can no longer read keys of is dropped', () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      await student.deliver(userId: 'dana', kind: 'sample', payload: 'k');
      server.disconnect('dana', 'sam');

      await coach.receive();

      expect(server.queue, isEmpty);
      expect(errors.single, isA<KeyFailure>().having((error) => error.code, 'code', 'unknown_sender'));
    });

    test('words that are not a sealed message are dropped, and nothing of them is reported', () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      server.queue.add(
        QueuedItem(
          id: uuidV7(),
          recipientDeviceId: coach.deviceId!,
          senderDeviceId: student.deviceId,
          senderUserId: 'sam',
          kind: 'sample',
          content: 'v1.0.not-a-message',
          createdAt: DateTime.now(),
        ),
      );

      await coach.receive();

      expect(server.queue, isEmpty);
      expect(errors.single, isA<KeyFailure>());
      expect('${errors.single}', isNot(contains('not-a-message')));
    });

    test('a sign-out stops it, and nothing goes out after', () async {
      final coach = device('dana');
      await coach.start('dana');
      server.calls.clear();

      coach.onSignOut();
      await coach.refresh();
      await coach.receive();

      expect(server.calls, isEmpty);
      expect(coach.status, DeviceKeysStatus.off);
    });
  });
  group('threads (#556)', () {
    const thread = 'thread-1';

    ThreadCiphertext item(String id, SealedMessage sealed, String senderId) {
      return (id: id, senderId: senderId, content: sealed.content, commitment: sealed.commitment);
    }

    String sessionOf(SealedMessage sealed) => sealed.content.split('.')[1];

    test("a message opens on every device of both people's, and the server sees none of it", () async {
      final phone = device('dana');
      final tablet = device('dana');
      final student = device('sam');
      for (final (keys, user) in [(phone, 'dana'), (tablet, 'dana'), (student, 'sam')]) {
        await keys.start(user);
      }

      final sealed = await student.seal(thread, 'my knee hurts');
      await student.share(thread, userId: 'dana');
      await phone.receive();
      await tablet.receive();

      expect(sealed.content, isNot(contains('knee')));
      expect(server.queue.map((each) => each.content), everyElement(isNot(contains('knee'))));
      for (final keys in [student, phone, tablet]) {
        final opened = await keys.open(thread, [item('m1', sealed, 'sam')]);
        expect((opened.single as Opened).text, 'my knee hurts');
      }
      expect(errors, isEmpty);
    });

    group('requests (#778)', () {
      late DeviceKeys coachPhone;
      late DeviceKeys coachTablet;
      late DeviceKeys phone;
      late DeviceKeys tablet;

      /// Two people with two devices each; sam's two trust each other.
      setUp(() async {
        coachPhone = device('dana');
        coachTablet = device('dana');
        phone = device('sam');
        tablet = device('sam');
        for (final (keys, user) in [(coachPhone, 'dana'), (coachTablet, 'dana'), (phone, 'sam'), (tablet, 'sam')]) {
          await keys.start(user);
        }
        await approve(phone, tablet);
        await phone.devicesOf('sam');
        server.calls.clear();
        server.batches.clear();
      });

      test('pinned: a first share is five requests, and a later one none', () async {
        final first = await phone.seal(thread, 'one');
        await phone.share(thread, userId: 'dana');

        // each reader's devices once, a key claimed from each reader's, and
        // one request carrying the key to all three devices
        expect(server.calls, [
          'devices sam dana',
          'devices sam sam',
          'claim sam dana',
          'claim sam sam',
          'enqueue sam thread_key',
        ]);
        expect(server.batches, [3]);

        server.calls.clear();
        await phone.seal(thread, 'two');
        await phone.share(thread, userId: 'dana');
        expect(server.calls, isEmpty);

        for (final keys in [coachPhone, coachTablet, tablet]) {
          await keys.receive();
          expect((await keys.open(thread, [item('m1', first, 'sam')])).single, isA<Opened>());
        }
        expect(errors, isEmpty);
      });

      test('a device removed after its list was read is refused by the server, and the others hold the key', () async {
        final sealed = await phone.seal(thread, 'one');
        // a session with each of dana's, so the removed one is still sealed to
        await phone.deliver(userId: 'dana', kind: 'sample', payload: 'hello');
        server.holds['enqueue'] = Completer();
        server.calls.clear();
        final sharing = phone.share(thread, userId: 'dana');
        await server.called('enqueue');
        server.remove(coachTablet.deviceId!);
        server.holds.remove('enqueue')!.complete();

        await expectLater(sharing, throwsA(isRefusal('forbidden')));
        await coachPhone.receive();
        await tablet.receive();
        for (final keys in [coachPhone, tablet]) {
          expect((await keys.open(thread, [item('m1', sealed, 'sam')])).single, isA<Opened>());
        }
        expect(
          server.queue.where((each) => each.recipientDeviceId == coachTablet.deviceId).map((each) => each.kind),
          ['sample'],
        );

        // the next share reads the lists again, and sends nothing twice
        server.calls.clear();
        await phone.share(thread, userId: 'dana');
        expect(server.calls, ['devices sam dana', 'devices sam sam']);
      });

      test('an item the queue refuses throws as sending it alone did, whatever the code', () async {
        for (final code in ['forbidden', 'id_taken', 'queue_full']) {
          server.refuseItems[coachTablet.deviceId!] = code;
          await expectLater(
            phone.deliver(userId: 'dana', kind: 'sample', payload: code),
            throwsA(isRefusal(code)),
          );
        }
        // the other device got each of them
        expect(server.queue.where((each) => each.recipientDeviceId == coachPhone.deviceId), hasLength(3));
      });

      test("a key the queue took for none of the other person's devices holds the message back", () async {
        await phone.seal(thread, 'one');
        server.refuseItems.addAll({coachPhone.deviceId!: 'queue_full', coachTablet.deviceId!: 'queue_full'});

        await expectLater(phone.share(thread, userId: 'dana'), throwsA(isRefusal('queue_full')));

        // nothing counts as shared with dana: the next share sends again
        server.refuseItems.clear();
        server.batches.clear();
        await phone.share(thread, userId: 'dana');
        expect(server.batches, [2]);
      });
    });

    test('the franking key proves the words against the commitment', () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');

      final sealed = await coach.seal(thread, 'squats today');
      await coach.share(thread, userId: 'sam');
      await student.receive();
      final opened = (await student.open(thread, [item('m1', sealed, 'dana')])).single as Opened;

      expect(
        Sealbox.verifyFranked(
          frankingKey: opened.frankingKey,
          plaintext: 'squats today',
          commitment: sealed.commitment,
        ),
        isTrue,
      );
    });

    test("one sealed under a key that hasn't arrived is locked, and opens once it does", () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      final arrived = <String>[];
      final listening = student.threadKeys.listen(arrived.add);
      addTearDown(listening.cancel);

      final sealed = await coach.seal(thread, 'hello');
      expect((await student.open(thread, [item('m1', sealed, 'dana')])).single, isA<Locked>());

      await coach.share(thread, userId: 'sam');
      await student.receive();
      await pumpEventQueue();

      expect(arrived, [thread]);
      expect((await student.open(thread, [item('m1', sealed, 'dana')])).single, isA<Opened>());
    });

    test('a key reaches a device only once, and a device added later reads on from there (#763)', () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      final first = await student.seal(thread, 'one');
      await student.share(thread, userId: 'dana');
      await coach.receive();
      server.calls.clear();

      await student.share(thread, userId: 'dana');
      expect(
        server.calls.where((each) => each.startsWith('enqueue')),
        isEmpty,
        reason: 'shared a moment ago, to every device it knew of',
      );

      final tablet = device('dana');
      await tablet.start('dana');
      await student.devicesChanged('dana');
      final second = await student.seal(thread, 'two');
      await student.share(thread, userId: 'dana');
      await tablet.receive();

      // nobody of the coach's approved the tablet: what was said before it
      // was added stays shut, what is said from then on reaches it at once
      final items = [item('m1', first, 'sam'), item('m2', second, 'sam')];
      final opened = await tablet.open(thread, items);
      expect(opened.first, isA<Locked>());
      expect((opened.last as Opened).text, 'two');

      // approved by the coach's own device, it reads the whole key
      await approve(coach, tablet);
      await student.devicesChanged('dana');
      await student.share(thread, userId: 'dana');
      await tablet.receive();
      final all = await tablet.open(thread, items);
      expect(all.map((each) => (each as Opened).text), ['one', 'two']);
    });

    test('a second message at a position another took is refused', () async {
      final vault = _Vault();
      final coach = device('dana', vault: vault);
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      // the whole vault as it was, as a backup put back would have it
      final before = await coach.seal(thread, 'zero');
      final snapshot = {...vault.entries};
      final one = await coach.seal(thread, 'one');
      vault.entries
        ..clear()
        ..addAll(snapshot);
      final restarted = device('dana', vault: vault);
      await restarted.start('dana');
      final forged = await restarted.seal(thread, 'something else');
      expect(sessionOf(forged), sessionOf(one), reason: 'the same key, at the same position');
      await restarted.share(thread, userId: 'sam');
      await student.receive();

      final opened = await student.open(thread, [
        item('m0', before, 'dana'),
        item('m1', one, 'dana'),
        item('m2', forged, 'dana'),
      ]);

      expect(opened[1], isA<Opened>());
      expect(opened[2], isA<Refused>());
    });

    test('state older than its counter starts a new key rather than reuse a position', () async {
      final vault = _Vault();
      final coach = device('dana', vault: vault);
      await coach.start('dana');
      await coach.seal(thread, 'zero');
      final record = vault.entries['keys.dana.thread.$thread']!;
      final one = await coach.seal(thread, 'one');
      // the key's state put back, its counter not
      vault.entries['keys.dana.thread.$thread'] = record;

      final two = await coach.seal(thread, 'two');

      expect(sessionOf(two), isNot(sessionOf(one)));
    });

    test("a message under a key someone else shared, or with words that don't match, is refused", () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      final sealed = await coach.seal(thread, 'hello');
      await coach.share(thread, userId: 'sam');
      await student.receive();
      final other = await coach.seal(thread, 'other words');

      final opened = await student.open(thread, [
        item('m1', sealed, 'riley'),
        (id: 'm2', senderId: 'dana', content: sealed.content, commitment: other.commitment),
        (id: 'm3', senderId: 'dana', content: 'not a message', commitment: sealed.commitment),
      ]);

      expect(opened, everyElement(isA<Refused>()));
    });

    test('a message from someone who deleted their account opens as theirs, by its key (#899)', () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      final sealed = await coach.seal(thread, 'see you monday');
      await coach.share(thread, userId: 'sam');
      await student.receive();

      // the server names no sender once the account is gone
      final opened = await student.open(thread, [
        (id: 'm1', senderId: null, content: sealed.content, commitment: sealed.commitment),
      ]);

      expect(opened.single, isA<Opened>().having((each) => each.senderId, 'sender', 'dana'));
      expect((opened.single as Opened).text, 'see you monday');
    });

    test('a key of someone who has left, missing here, is asked of nobody and said not to be coming (#899)', () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      final sealed = await coach.seal(thread, 'see you monday');
      server.calls.clear();

      final items = [(id: 'm1', senderId: null, content: sealed.content, commitment: sealed.commitment)];
      await student.ask(thread, items);

      expect(server.calls, isEmpty);
      expect(await student.open(thread, items), [isA<Locked>().having((each) => each.awaited, 'awaited', isFalse)]);
    });

    test('a device removed after holding the key: the next message seals under a new one it never gets', () async {
      final phone = device('dana');
      final tablet = device('dana');
      final student = device('sam');
      await phone.start('dana');
      await tablet.start('dana');
      await student.start('sam');
      final first = await student.seal(thread, 'before');
      await student.share(thread, userId: 'dana');
      await tablet.receive();

      server.remove(tablet.deviceId!);
      await student.devicesChanged('dana');
      await student.share(thread, userId: 'dana');
      final second = await student.seal(thread, 'after');
      await student.share(thread, userId: 'dana');
      await phone.receive();

      expect(sessionOf(second), isNot(sessionOf(first)));
      final opened = await phone.open(thread, [item('m1', first, 'sam'), item('m2', second, 'sam')]);
      expect(opened.map((each) => (each as Opened).text), ['before', 'after']);
    });

    test('removed from here, the next message seals under a new key before anything is read again', () async {
      final phone = device('dana');
      final tablet = device('dana');
      final student = device('sam');
      await phone.start('dana');
      await tablet.start('dana');
      await student.start('sam');
      await approve(phone, tablet);
      await phone.devicesOf('dana');
      final first = await phone.seal(thread, 'before');
      await phone.share(thread, userId: 'sam');

      await phone.remove(tablet.deviceId!);
      final second = await phone.seal(thread, 'after');

      expect(sessionOf(second), isNot(sessionOf(first)));
    });

    test('a removal heard before a relaunch replaces the key at the first seal after it', () async {
      final vault = _Vault();
      final phone = device('dana', vault: vault);
      final tablet = device('dana');
      final student = device('sam');
      await phone.start('dana');
      await tablet.start('dana');
      await student.start('sam');
      await approve(phone, tablet);
      final mine = await phone.seal(thread, 'mine before');
      await phone.share(thread, userId: 'sam');

      // removed elsewhere, and heard of here
      server.remove(tablet.deviceId!);
      await phone.devicesChanged('dana');
      phone.stop();
      // the same phone, launched again: offline, nothing read yet
      final again = device('dana', vault: vault, remote: RemoteAccess(allowed: false));
      await again.start('dana');
      final after = await again.seal(thread, 'mine after');

      expect(sessionOf(after), isNot(sessionOf(mine)));
    });

    test("the other person's device removed: the next message seals under a new key, after a relaunch too", () async {
      final vault = _Vault();
      final coach = device('dana', vault: vault);
      final phone = device('sam');
      final tablet = device('sam');
      await coach.start('dana');
      await phone.start('sam');
      await tablet.start('sam');
      final first = await coach.seal(thread, 'before');
      await coach.share(thread, userId: 'sam');
      server.remove(tablet.deviceId!);
      await coach.devicesChanged('sam');
      coach.stop();
      final again = device('dana', vault: vault, remote: RemoteAccess(allowed: false));
      await again.start('dana');

      final second = await again.seal(thread, 'after');

      expect(sessionOf(second), isNot(sessionOf(first)));
    });

    test('a key nobody removed keeps sealing, before and after a relaunch', () async {
      final vault = _Vault();
      final phone = device('dana', vault: vault);
      final student = device('sam');
      await phone.start('dana');
      await student.start('sam');
      final first = await phone.seal(thread, 'one');
      await phone.share(thread, userId: 'sam');
      phone.stop();
      final again = device('dana', vault: vault, remote: RemoteAccess(allowed: false));
      await again.start('dana');

      final second = await again.seal(thread, 'two');

      expect(sessionOf(second), sessionOf(first));
    });

    test('someone with no device to read it on is shared nothing, so what waits for it stays back', () async {
      final student = device('sam');
      await student.start('sam');
      await student.seal(thread, 'hello');

      expect(student.share(thread, userId: 'dana'), throwsA(isA<KeyFailure>()));
    });

    test('a thread key the library refuses is dropped, not handed again on every read', () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      final arrived = <String>[];
      final listening = student.threadKeys.listen(arrived.add);
      addTearDown(listening.cancel);

      await coach.deliver(
        userId: 'sam',
        kind: DeviceKeys.threadKeyKind,
        payload: jsonEncode({'t': thread, 'k': 'garbage'}),
      );
      await student.receive();
      await student.receive();
      await pumpEventQueue();

      expect(errors.whereType<KeyFailure>(), hasLength(1));
      expect(arrived, isEmpty);
    });

    /// Makes [keys] answer every request it is handed, checked by nothing
    /// more than the cipher's own rules, and records them.
    List<KeyRequest> answering(DeviceKeys keys) {
      final requests = <KeyRequest>[];
      keys.onKeyRequest = (request) async {
        requests.add(request);
        await keys.answer(request);
        return true;
      };
      return requests;
    }

    test('a key from before proofs goes once more, with one, to the devices that hold it (#756)', () async {
      final coachVault = _Vault();
      final studentVault = _Vault();
      final coach = device('dana', vault: coachVault);
      final student = device('sam', vault: studentVault);
      await coach.start('dana');
      await student.start('sam');
      final sealed = await coach.seal(thread, 'from before');
      await coach.share(thread, userId: 'sam');
      await student.receive();
      // as a build from before proofs left both of them
      final own = jsonDecode(coachVault.entries['keys.dana.thread.$thread']!) as Map;
      ((own['own'] as List).single as Map).remove('proof');
      coachVault.entries['keys.dana.thread.$thread'] = jsonEncode(own);
      final held = jsonDecode(studentVault.entries['keys.sam.thread.$thread.in']!) as Map;
      (held[sessionOf(sealed)] as Map).remove('maker');
      studentVault.entries['keys.sam.thread.$thread.in'] = jsonEncode(held);
      server.queue.clear();

      // the student holds the key and asks for nothing: it travels all the same
      await coach.share(thread, userId: 'sam');
      expect(server.queue.map((each) => each.kind), [DeviceKeys.threadKeyKind]);
      await student.receive();

      final now = jsonDecode(studentVault.entries['keys.sam.thread.$thread.in']!) as Map;
      expect((now[sessionOf(sealed)] as Map)['maker'], containsPair('deviceId', coach.deviceId));
      // once: it has its proof now
      server.queue.clear();
      await coach.share(thread, userId: 'sam');
      expect(server.queue, isEmpty);
      expect(errors, isEmpty);
    });

    group('passing keys on (#756)', () {
      late _Vault phoneVault;
      late DeviceKeys coach;
      late DeviceKeys old;
      late DeviceKeys phone;
      late SealedMessage mine;
      late SealedMessage theirs;
      late List<ThreadCiphertext> items;

      /// Sam wrote from a device since removed; a second of sam's holds the
      /// keys, sam's and the coach's, and the coach is never there again.
      setUp(() async {
        phoneVault = _Vault();
        coach = device('dana');
        old = device('sam');
        phone = device('sam', vault: phoneVault);
        for (final (keys, user) in [(coach, 'dana'), (old, 'sam'), (phone, 'sam')]) {
          await keys.start(user);
        }
        await compare(old, phone);
        mine = await old.seal(thread, 'written on the old phone');
        await old.share(thread, userId: 'dana');
        theirs = await coach.seal(thread, 'the coach answers');
        await coach.share(thread, userId: 'sam');
        await phone.receive();
        items = [item('m1', mine, 'sam'), item('m2', theirs, 'dana')];
        expect(await phone.open(thread, items), everyElement(isA<Opened>()));
        final gone = old.deviceId!;
        old.stop();
        server.remove(gone, by: phone.deviceId);
        await phone.devicesOf('sam');
        server.queue.clear();
        errors.clear();
      });

      /// A new device of sam's, let in by [by] when given.
      Future<DeviceKeys> added({DeviceKeys? by, _Vault? vault}) async {
        final tablet = device('sam', vault: vault);
        await tablet.start('sam');
        if (by != null) await compare(by, tablet);
        return tablet;
      }

      /// What [vault] holds of [session], as its device reads the thread.
      Map held(_Vault vault, String session) {
        return (jsonDecode(vault.entries['keys.sam.thread.$thread.in']!) as Map)[session] as Map;
      }

      /// A key made by nobody of the conversation's, as a device passing it
      /// on would send it, and a message sealed under it.
      ({String exported, String sessionId, SealedMessage sealed}) forged(String text) {
        final box = Sealbox(base64.encode(List.filled(32, 7)));
        final made = box.newThread();
        final franked = Sealbox.frank(text);
        final sealed = box.sealToThread(made.outbound, franked.inner);
        return (
          exported: box.exportThread(box.joinThread(made.sessionKey).inbound),
          sessionId: made.sessionId,
          sealed: (content: 'm1.${made.sessionId}.${sealed.ciphertext}', commitment: franked.commitment),
        );
      }

      test(
        'a device let in reads what a gone device wrote, and what the coach did, from one that holds them',
        () async {
          final requests = answering(phone);
          final tablet = await added(by: phone);
          expect(await tablet.open(thread, items), everyElement(isA<Locked>()));

          await tablet.ask(thread, items);
          await phone.receive();
          // each in a queue item of its own, within the 1 KB one may carry
          final passed = server.queue.where((each) => each.kind == DeviceKeys.threadKeyForwardKind).toList();
          expect(passed, hasLength(2));
          // with room for ids as long as the real ones, and a session's first
          // message, which is longer: these are three letters and a later one
          expect(passed.map((each) => each.content.length), everyElement(lessThan(1024 - 250)));
          await tablet.receive();

          // one asking for what the account wrote, one for what the coach did
          expect(requests.map((each) => each.sessions), [
            {sessionOf(mine)},
            {sessionOf(theirs)},
          ]);
          final opened = await tablet.open(thread, items);
          expect(opened.map((each) => (each as Opened).text), ['written on the old phone', 'the coach answers']);
          expect(errors, isEmpty);
        },
      );

      test('a key passed on is passed on again, its proof with it', () async {
        answering(phone);
        final tabletVault = _Vault();
        final tablet = await added(by: phone, vault: tabletVault);
        await tablet.ask(thread, items);
        await phone.receive();
        await tablet.receive();
        expect(held(tabletVault, sessionOf(mine))['maker'], held(phoneVault, sessionOf(mine))['maker']);
        // the phone goes too: the tablet is all that holds them
        final gone = phone.deviceId!;
        phone.stop();
        server.remove(gone, by: tablet.deviceId);
        answering(tablet);

        final watch = await added(by: tablet);
        await watch.ask(thread, items);
        await tablet.receive();
        await watch.receive();

        expect(await watch.open(thread, items), everyElement(isA<Opened>()));
        expect(errors, isEmpty);
      });

      test('a message of anyone else under a key passed on is refused: the key says whose it is', () async {
        answering(phone);
        final tablet = await added(by: phone);
        await tablet.ask(thread, items);
        await phone.receive();
        await tablet.receive();

        // the server says the coach sent what sam's key sealed, and the reverse
        final swapped = await tablet.open(thread, [item('m1', mine, 'dana'), item('m2', theirs, 'sam')]);

        expect(swapped, everyElement(isA<Refused>()));
      });

      test('a device not let in is passed nothing', () async {
        final requests = answering(phone);
        final tablet = await added();

        await tablet.ask(thread, items);
        await phone.receive();
        await tablet.receive();

        // its request reaches no device it trusts, and one sent all the same
        // is answered with nothing
        await tablet.deliver(
          userId: 'sam',
          kind: DeviceKeys.threadKeyRequestKind,
          payload: jsonEncode({
            't': thread,
            's': [sessionOf(mine), sessionOf(theirs)],
          }),
        );
        await phone.receive();
        await pumpEventQueue();
        await tablet.receive();

        expect(requests, hasLength(1));
        expect(server.queue.where((each) => each.kind == DeviceKeys.threadKeyForwardKind), isEmpty);
        expect(await tablet.open(thread, items), everyElement(isA<Locked>()));
      });

      test("the other person's device is passed nothing it wasn't sent by the device that made it", () async {
        final requests = answering(phone);
        final second = device('dana');
        await second.start('dana');

        await second.deliver(
          userId: 'sam',
          kind: DeviceKeys.threadKeyRequestKind,
          payload: jsonEncode({
            't': thread,
            's': [sessionOf(mine), sessionOf(theirs)],
          }),
        );
        await phone.receive();
        await pumpEventQueue();

        expect(requests, isEmpty);
        expect(server.queue.where((each) => each.kind != DeviceKeys.threadKeyRequestKind), isEmpty);
      });

      test('a key held without its proof stays where it is', () async {
        answering(phone);
        // as taken by a build from before proofs
        final record = jsonDecode(phoneVault.entries['keys.sam.thread.$thread.in']!) as Map;
        (record[sessionOf(theirs)] as Map).remove('maker');
        phoneVault.entries['keys.sam.thread.$thread.in'] = jsonEncode(record);
        final tablet = await added(by: phone);

        await tablet.ask(thread, items);
        await phone.receive();
        await tablet.receive();

        final opened = await tablet.open(thread, items);
        expect(opened.first, isA<Opened>());
        expect(opened.last, isA<Locked>());
      });

      test('asked before it was let in, a device asks its own at once when it is', () async {
        answering(phone);
        final tablet = await added();
        // the coach's device is asked, and never answers; none of the
        // account's own could be
        await tablet.ask(thread, items);
        expect(server.queue.map((each) => each.recipientDeviceId), [coach.deviceId]);

        await compare(phone, tablet);
        await tablet.ask(thread, items);
        await phone.receive();
        await tablet.receive();

        // what the coach's was asked a moment ago says nothing of the phone
        expect(await tablet.open(thread, items), everyElement(isA<Opened>()));
        expect(errors, isEmpty);
      });

      test('another of its own let in later is asked too, however lately the first was', () async {
        final tablet = await added(by: phone);
        // the phone answers nothing yet
        await tablet.ask(thread, items);
        final laptop = await added(by: tablet);
        server.queue.clear();

        await tablet.devicesOf('sam');
        await tablet.ask(thread, items);

        expect(server.queue.map((each) => each.recipientDeviceId), containsAll([phone.deviceId, laptop.deviceId]));
      });

      test("a proof whose device's list couldn't be read is kept, and checked before the key travels", () async {
        var clock = DateTime.now();
        phone.stop();
        final again = device('sam', vault: phoneVault, now: () => clock);
        await again.start('sam');
        answering(again);
        // as taken at a launch when the coach's devices couldn't be read
        final record = jsonDecode(phoneVault.entries['keys.sam.thread.$thread.in']!) as Map;
        ((record[sessionOf(theirs)] as Map)['maker'] as Map).remove('signingKey');
        phoneVault.entries['keys.sam.thread.$thread.in'] = jsonEncode(record);
        server.disconnect('dana', 'sam');
        final tablet = await added(by: again);

        await tablet.ask(thread, items);
        await again.receive();
        await tablet.receive();

        // unchecked, it goes nowhere, and isn't thrown away
        final opened = await tablet.open(thread, items);
        expect(opened.first, isA<Opened>());
        expect(opened.last, isA<Locked>());
        final kept = held(phoneVault, sessionOf(theirs))['maker'] as Map;
        expect(kept.keys, unorderedEquals(['deviceId', 'proof']));

        // the list reads again: checked, and passed on
        server.connect('dana', 'sam');
        clock = clock.add(const Duration(minutes: 2));
        final watch = await added(by: again);
        await watch.ask(thread, items);
        await again.receive();
        await watch.receive();
        await pumpEventQueue();

        expect(await watch.open(thread, items), everyElement(isA<Opened>()));
        expect((held(phoneVault, sessionOf(theirs))['maker'] as Map)['signingKey'], isNotNull);
        expect(errors, isEmpty);
      });

      test("a proof that turns out not to be its device's is dropped, and the key stays where it is", () async {
        answering(phone);
        final record = jsonDecode(phoneVault.entries['keys.sam.thread.$thread.in']!) as Map;
        final maker = (record[sessionOf(theirs)] as Map)['maker'] as Map;
        maker
          ..remove('signingKey')
          ..['proof'] = ((record[sessionOf(mine)] as Map)['maker'] as Map)['proof'];
        phoneVault.entries['keys.sam.thread.$thread.in'] = jsonEncode(record);
        final tablet = await added(by: phone);

        await tablet.ask(thread, items);
        await phone.receive();
        await tablet.receive();

        expect((await tablet.open(thread, items)).last, isA<Locked>());
        expect(held(phoneVault, sessionOf(theirs)).containsKey('maker'), isFalse);
      });

      test('a forward waits while nothing of the other person was checked, and is judged once it is', () async {
        answering(phone);
        final tabletVault = _Vault();
        final tablet = await added(by: phone, vault: tabletVault);
        // sent unasked, to a device that has read nothing of the coach's
        final box = Sealbox(phoneVault.entries['keys.sam.storage']!);
        final maker = held(phoneVault, sessionOf(theirs))['maker'] as Map;
        await phone.deliver(
          userId: 'sam',
          kind: DeviceKeys.threadKeyForwardKind,
          payload: jsonEncode({
            't': thread,
            'x': box.exportThread(held(phoneVault, sessionOf(theirs))['inbound'] as String),
            'u': 'dana',
            'd': maker['deviceId'],
            's': maker['signingKey'],
            'p': maker['proof'],
          }),
          to: (each) => each.id == tablet.deviceId,
        );
        await tablet.receive();
        await pumpEventQueue();
        expect((await tablet.open(thread, [item('m2', theirs, 'dana')])).single, isA<Locked>());

        // against a fingerprint that isn't the coach's, nothing said to be
        // hers is taken
        await tablet.devicesOf('dana', fingerprint: 'AAAAAAAAAAAAAAAAAAAAAA');
        await pumpEventQueue();
        expect((await tablet.open(thread, [item('m2', theirs, 'dana')])).single, isA<Locked>());
      });

      group('a device that passes on what it should not', () {
        late DeviceKeys tablet;
        late Map makerOfMine;
        late Map makerOfTheirs;

        /// The phone turned against its owner: trusted, and sending what it
        /// likes to the tablet it let in.
        setUp(() async {
          tablet = await added(by: phone);
          await tablet.devicesOf('sam');
          await tablet.devicesOf('dana');
          makerOfMine = held(phoneVault, sessionOf(mine))['maker'] as Map;
          makerOfTheirs = held(phoneVault, sessionOf(theirs))['maker'] as Map;
        });

        Future<void> pass(DeviceKeys from, Map<String, Object?> payload) async {
          await from.deliver(userId: 'sam', kind: DeviceKeys.threadKeyForwardKind, payload: jsonEncode(payload));
          await tablet.receive();
          await pumpEventQueue();
        }

        test("a key of its own making under the coach's proof for another opens nothing", () async {
          final fake = forged('pay me in cash');

          await pass(phone, {
            't': thread,
            'x': fake.exported,
            'u': 'dana',
            'd': makerOfTheirs['deviceId'],
            's': makerOfTheirs['signingKey'],
            'p': makerOfTheirs['proof'],
          });

          expect(errors.whereType<KeyFailure>().map((each) => each.code), ['forwarded_key_unproved']);
          expect((await tablet.open(thread, [item('m9', fake.sealed, 'dana')])).single, isA<Locked>());
        });

        test("a key it signed itself, said to be the coach's device's, opens nothing", () async {
          final fake = forged('pay me in cash');
          final box = Sealbox(base64.encode(List.filled(32, 7)));
          final account = box.createAccount(oneTimeKeys: 0).account;
          final message = DeviceKeys.threadKeyMessage(
            threadId: thread,
            sessionId: fake.sessionId,
            userId: 'dana',
            deviceId: coach.deviceId!,
          );

          await pass(phone, {
            't': thread,
            'x': fake.exported,
            'u': 'dana',
            'd': coach.deviceId,
            's': box.accountKeys(account).signingKey,
            'p': box.sign(account, message),
          });

          expect(errors.whereType<KeyFailure>().map((each) => each.code), ['forwarded_key_mismatch']);
          expect((await tablet.open(thread, [item('m9', fake.sealed, 'dana')])).single, isA<Locked>());
        });

        test("a key said to be from a device of the coach's that no list holds opens nothing", () async {
          final fake = forged('pay me in cash');
          final box = Sealbox(base64.encode(List.filled(32, 7)));
          final account = box.createAccount(oneTimeKeys: 0).account;
          const gone = '00000000-0000-4000-8000-000000000000';
          final message = DeviceKeys.threadKeyMessage(
            threadId: thread,
            sessionId: fake.sessionId,
            userId: 'dana',
            deviceId: gone,
          );

          await pass(phone, {
            't': thread,
            'x': fake.exported,
            'u': 'dana',
            'd': gone,
            's': box.accountKeys(account).signingKey,
            'p': box.sign(account, message),
          });

          // nothing went wrong that a report would help: the coach may have
          // replaced that device. It opens nothing, is said to be one nobody
          // hands over, and the account's devices aren't asked for it again
          expect(errors, isEmpty);
          final asked = [item('m9', fake.sealed, 'dana')];
          expect(
            (await tablet.open(thread, asked)).single,
            isA<Locked>().having((each) => each.awaited, 'awaited', isFalse),
          );
          server.queue.clear();
          await tablet.ask(thread, asked);
          expect(server.queue.map((each) => each.recipientDeviceId), isNot(contains(phone.deviceId)));
        });

        test("a key of the coach's said to be the account's own, from a device no list holds, gives way to the "
            "coach's", () async {
          final box = Sealbox(phoneVault.entries['keys.sam.storage']!);
          final exported = box.exportThread(held(phoneVault, sessionOf(theirs))['inbound'] as String);
          final forger = Sealbox(base64.encode(List.filled(32, 7)));
          final account = forger.createAccount(oneTimeKeys: 0).account;
          const gone = '00000000-0000-4000-8000-000000000000';
          final message = DeviceKeys.threadKeyMessage(
            threadId: thread,
            sessionId: sessionOf(theirs),
            userId: 'sam',
            deviceId: gone,
          );

          // the one thing a trusted device's word alone is taken for: a
          // device of the account's that no list holds any more
          await pass(phone, {
            't': thread,
            'x': exported,
            'u': 'sam',
            'd': gone,
            's': forger.accountKeys(account).signingKey,
            'p': forger.sign(account, message),
          });
          // it puts no words in the coach's mouth: hers under it are refused
          expect((await tablet.open(thread, [item('m2', theirs, 'dana')])).single, isA<Refused>());

          // and it holds the key's place only until the coach's device sends
          // its own
          await coach.devicesChanged('sam');
          await coach.share(thread, userId: 'sam');
          await tablet.receive();
          await pumpEventQueue();

          final opened = await tablet.open(thread, [item('m2', theirs, 'dana')]);
          expect((opened.single as Opened).text, 'the coach answers');
        });

        test("a key that rests on a device's word displaces nothing held", () async {
          await coach.devicesChanged('sam');
          await coach.share(thread, userId: 'sam');
          await tablet.receive();
          await pumpEventQueue();
          final box = Sealbox(phoneVault.entries['keys.sam.storage']!);
          final exported = box.exportThread(held(phoneVault, sessionOf(theirs))['inbound'] as String);
          final forger = Sealbox(base64.encode(List.filled(32, 7)));
          final account = forger.createAccount(oneTimeKeys: 0).account;
          const gone = '00000000-0000-4000-8000-000000000000';

          await pass(phone, {
            't': thread,
            'x': exported,
            'u': 'sam',
            'd': gone,
            's': forger.accountKeys(account).signingKey,
            'p': forger.sign(
              account,
              DeviceKeys.threadKeyMessage(
                threadId: thread,
                sessionId: sessionOf(theirs),
                userId: 'sam',
                deviceId: gone,
              ),
            ),
          });

          expect((await tablet.open(thread, [item('m2', theirs, 'dana')])).single, isA<Opened>());
        });

        test('a true key and proof replayed into another thread open nothing there', () async {
          final exported = await () async {
            // what the phone would pass on for the real thread
            answering(phone);
            await tablet.ask(thread, items);
            await phone.receive();
            await tablet.receive();
            final box = Sealbox(phoneVault.entries['keys.sam.storage']!);
            return box.exportThread(held(phoneVault, sessionOf(theirs))['inbound'] as String);
          }();
          errors.clear();

          await pass(phone, {
            't': 'thread-2',
            'x': exported,
            'u': 'dana',
            'd': makerOfTheirs['deviceId'],
            's': makerOfTheirs['signingKey'],
            'p': makerOfTheirs['proof'],
          });

          expect(errors.whereType<KeyFailure>().map((each) => each.code), ['forwarded_key_unproved']);
          expect((await tablet.open('thread-2', [item('m2', theirs, 'dana')])).single, isA<Locked>());
        });

        test("a true key said to be someone else's opens nothing of theirs", () async {
          final box = Sealbox(phoneVault.entries['keys.sam.storage']!);
          final exported = box.exportThread(held(phoneVault, sessionOf(mine))['inbound'] as String);

          // sam's own key, proof and all, said to be the coach's
          await pass(phone, {
            't': thread,
            'x': exported,
            'u': 'dana',
            'd': makerOfMine['deviceId'],
            's': makerOfMine['signingKey'],
            'p': makerOfMine['proof'],
          });

          // the coach has no such device: as one of hers that no list holds
          expect(errors, isEmpty);
          expect((await tablet.open(thread, [item('m1', mine, 'dana')])).single, isA<Locked>());
        });

        test("what the other person's device passes on is never taken", () async {
          final fake = forged('pay me in cash');
          final second = device('dana');
          await second.start('dana');

          await pass(second, {
            't': thread,
            'x': fake.exported,
            'u': 'dana',
            'd': makerOfTheirs['deviceId'],
            's': makerOfTheirs['signingKey'],
            'p': makerOfTheirs['proof'],
          });

          expect(errors.whereType<KeyFailure>().map((each) => each.code), ['forwarded_by_other']);
          expect((await tablet.open(thread, [item('m9', fake.sealed, 'dana')])).single, isA<Locked>());
        });

        test('what a device of the account not let in passes on waits, and opens nothing', () async {
          final stranger = await added();
          final box = Sealbox(phoneVault.entries['keys.sam.storage']!);
          final exported = box.exportThread(held(phoneVault, sessionOf(theirs))['inbound'] as String);

          await pass(stranger, {
            't': thread,
            'x': exported,
            'u': 'dana',
            'd': makerOfTheirs['deviceId'],
            's': makerOfTheirs['signingKey'],
            'p': makerOfTheirs['proof'],
          });

          expect((await tablet.open(thread, [item('m2', theirs, 'dana')])).single, isA<Locked>());
        });
      });
    });

    test('a device that came after the last message asks for the key, and the one that made it answers', () async {
      final coach = device('dana');
      final phone = device('sam');
      await coach.start('dana');
      await phone.start('sam');
      final sealed = await coach.seal(thread, 'squats today');
      await coach.share(thread, userId: 'sam');
      final requests = answering(coach);

      // the student's new tablet, and a coach who doesn't write again
      final tablet = device('sam');
      await tablet.start('sam');
      final items = [item('m1', sealed, 'dana')];
      expect((await tablet.open(thread, items)).single, isA<Locked>());

      await tablet.ask(thread, items);
      await coach.receive();
      await tablet.receive();

      expect(requests.map((each) => (each.userId, each.deviceId)), [('sam', tablet.deviceId)]);
      // nobody of the student's approved it: it gets nothing from before it
      // was added, however it asks (#763)
      expect((await tablet.open(thread, items)).single, isA<Locked>());

      // approved by the student's phone, the same request is answered
      await approve(phone, tablet);
      await coach.devicesChanged('sam');
      await coach.answer(requests.single);
      await tablet.receive();
      expect(((await tablet.open(thread, items)).single as Opened).text, 'squats today');
      expect(errors, isEmpty);
    });

    test('a key that reached a device and never opened there is sent to it again when it asks', () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      final sealed = await coach.seal(thread, 'hello');
      await coach.share(thread, userId: 'sam');
      // lost on the way: the coach's device counts it as delivered
      server.queue.clear();
      answering(coach);
      final items = [item('m1', sealed, 'dana')];

      await student.ask(thread, items);
      await coach.receive();
      await student.receive();

      expect(((await student.open(thread, items)).single as Opened).text, 'hello');
    });

    test('a request waits on the device until something decides on it', () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      final sealed = await coach.seal(thread, 'hello');
      await coach.share(thread, userId: 'sam');
      server.queue.clear();
      final items = [item('m1', sealed, 'dana')];
      await student.ask(thread, items);

      await coach.receive();
      final requests = answering(coach);
      await pumpEventQueue();
      await student.receive();

      expect(requests, hasLength(1));
      expect((await student.open(thread, items)).single, isA<Opened>());
    });

    test('a request a device turns down for now is handed to it again', () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      final sealed = await coach.seal(thread, 'hello');
      await coach.share(thread, userId: 'sam');
      var handed = 0;
      coach.onKeyRequest = (_) async {
        handed++;
        return false;
      };

      await student.ask(thread, [item('m1', sealed, 'dana')]);
      await coach.receive();
      await coach.receive();

      expect(handed, 2);
    });

    test('a key asked for is not asked for again for a while, nor one already here', () async {
      var now = DateTime.utc(2026, 11, 15, 9);
      final coach = device('dana');
      final tablet = device('sam', now: () => now);
      await coach.start('dana');
      await tablet.start('sam');
      final sealed = await coach.seal(thread, 'hello');
      final items = [item('m1', sealed, 'dana')];
      int asks() => server.calls.where((each) => each.startsWith('enqueue')).length;

      await tablet.ask(thread, items);
      final first = asks();
      await tablet.ask(thread, items);
      expect(asks(), first, reason: 'asked a moment ago');

      now = now.add(const Duration(minutes: 20));
      await tablet.ask(thread, items);
      expect(asks(), greaterThan(first));

      await coach.share(thread, userId: 'sam');
      await tablet.receive();
      final before = asks();
      now = now.add(const Duration(hours: 1));
      await tablet.ask(thread, items);
      expect(asks(), before, reason: 'the key is here');
    });

    test("one's own device asks again as soon as one of the account's could answer it", () async {
      final phone = device('dana');
      final student = device('sam');
      await phone.start('dana');
      await student.start('sam');
      final sealed = await phone.seal(thread, 'from the phone');
      await phone.share(thread, userId: 'sam');
      answering(phone);
      final tablet = device('dana');
      await tablet.start('dana');
      final items = [item('m1', sealed, 'dana')];

      // nothing of the account's is trusted yet: no request goes, and none
      // is counted as asked
      await tablet.ask(thread, items);
      await approve(phone, tablet);
      await tablet.ask(thread, items);
      await phone.receive();
      await tablet.receive();

      expect(((await tablet.open(thread, items)).single as Opened).text, 'from the phone');
      expect(errors, isEmpty);
    });

    test('a request no device could take is not tried with every read of the thread', () async {
      var now = DateTime.utc(2026, 11, 15, 9);
      final phone = device('dana');
      await phone.start('dana');
      final sealed = await phone.seal(thread, 'from the phone');
      // not trusted, so none of the account's can be asked
      final tablet = device('dana', now: () => now);
      await tablet.start('dana');
      final items = [item('m1', sealed, 'dana')];
      int reads() => server.calls.where((each) => each.startsWith('devices')).length;

      await tablet.ask(thread, items);
      final first = reads();
      await tablet.ask(thread, items);
      await tablet.ask(thread, items);
      expect(reads(), first, reason: 'tried a moment ago');

      now = now.add(const Duration(minutes: 1));
      await tablet.ask(thread, items);
      expect(reads(), greaterThan(first));
    });

    test('one sender no device answers for does not stop a request to another who can', () async {
      final phone = device('dana');
      final student = device('sam');
      await phone.start('dana');
      await student.start('sam');
      final own = await phone.seal(thread, 'from the phone');
      final theirs = await student.seal(thread, 'from sam');
      await student.share(thread, userId: 'dana');
      final requests = answering(student);
      // not trusted: none of the account's can be asked
      final tablet = device('dana');
      await tablet.start('dana');

      await tablet.ask(thread, [item('m1', own, 'dana')]);
      await tablet.ask(thread, [item('m1', own, 'dana'), item('m2', theirs, 'sam')]);
      await student.receive();

      expect(requests.map((each) => each.deviceId), [tablet.deviceId]);
    });

    test('a key asked for stays asked for across a relaunch', () async {
      final vault = _Vault();
      final coach = device('dana');
      final tablet = device('sam', vault: vault);
      await coach.start('dana');
      await tablet.start('sam');
      final items = [item('m1', await coach.seal(thread, 'hello'), 'dana')];
      await tablet.ask(thread, items);
      server.calls.clear();

      final again = device('sam', vault: vault);
      await again.start('sam');
      server.calls.clear();
      await again.ask(thread, items);

      expect(server.calls.where((each) => each.startsWith('enqueue')), isEmpty);
    });

    test('someone who can no longer be reached is asked nothing more for a while, and nothing is reported', () async {
      final coach = device('dana');
      final tablet = device('sam');
      await coach.start('dana');
      await tablet.start('sam');
      final items = [item('m1', await coach.seal(thread, 'hello'), 'dana')];
      server.refuseNext['devices'] = refusedAs({'error': 'forbidden', 'code': 'forbidden'}, status: 403);

      await tablet.ask(thread, items);
      server.calls.clear();
      await tablet.ask(thread, items);

      expect(errors, isEmpty);
      expect(server.calls, isEmpty);
    });

    test("a request for a key this device didn't make goes nowhere", () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      final mine = await coach.seal(thread, 'mine');
      await coach.share(thread, userId: 'sam');
      await student.receive();
      final requests = answering(coach);

      await student.deliver(
        userId: 'dana',
        kind: DeviceKeys.threadKeyRequestKind,
        payload: jsonEncode({
          't': thread,
          's': ['someone-elses'],
        }),
      );
      await student.deliver(
        userId: 'dana',
        kind: DeviceKeys.threadKeyRequestKind,
        payload: jsonEncode({
          't': 'other-thread',
          's': [sessionOf(mine)],
        }),
      );
      await coach.receive();
      await pumpEventQueue();

      expect(requests, isEmpty);
    });

    test('a mismatched fingerprint shares nothing', () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      await student.seal(thread, 'hello');

      expect(student.share(thread, userId: 'dana', fingerprint: 'AAAAAAAAAAAAAAAAAAAAAA'), throwsA(isA<KeyMismatch>()));
    });
  });

  group('check-ins, sealed for two (#910)', () {
    const thread = 't1';
    const connection = 'connection-sam';

    SealedForTwo item(String id, String content, {String senderId = 'sam', String connectionId = connection}) {
      return (id: id, connectionId: connectionId, senderId: senderId, content: content);
    }

    bool looksSealed(String content, List<int> lengths) {
      final shape = RegExp(
        r'^(?:[a-z]\d{1,2}\.)?(?:[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\.){0,2}([A-Za-z0-9+/_-]+={0,2})$',
      );
      final sealed = shape.firstMatch(content)?.group(1);
      if (sealed == null || !lengths.contains(content.length)) return false;
      return base64.decode(base64.normalize(sealed)).toSet().length >= 128;
    }

    test('two items sealed under one key say so; what is not sealed for two is under none', () async {
      final student = device('sam');
      await student.start('sam');
      Future<String> seal(String id) => student.sealForTwo(
        thread,
        itemId: id,
        connectionId: connection,
        kind: 'check_in',
        fields: const {'v': []},
        lengths: SealedEntry.lengths,
      );
      final one = await seal('c1');
      final two = await seal('c2');
      expect(student.sameKey(one, two), isTrue);
      expect(student.sameKey(one, 'not sealed'), isFalse);
    });

    test('#939r7-5 whether a seal now goes under another key, asked without sealing', () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      final content = await coach.sealForTwo(
        thread,
        itemId: 'c1',
        connectionId: connection,
        kind: 'check_in_schedule',
        fields: const {'f': []},
        lengths: CheckInSchedule.lengths,
      );
      expect(await coach.sealsAnew(thread, content, userId: 'sam'), isFalse);
      expect(await coach.sealsAnew(thread, 'not sealed for two', userId: 'sam'), isTrue);
    });

    test("#939w3-7 a schedule another of the coach's devices sealed isn't sealed again for who sealed it", () async {
      final phone = device('dana');
      final tablet = device('dana');
      final student = device('sam');
      await phone.start('dana');
      await tablet.start('dana');
      await student.start('sam');
      final content = await phone.sealForTwo(
        thread,
        itemId: 'c1',
        connectionId: connection,
        kind: 'check_in_schedule',
        fields: const {'f': []},
        lengths: CheckInSchedule.lengths,
      );
      final sealedAt = DateTime.now().toUtc().add(const Duration(minutes: 1));
      expect(await tablet.sealsAnew(thread, content, userId: 'sam', sealedAt: sealedAt), isFalse);
      // a device of the client's that joined after: it may not reach that one
      expect(
        await tablet.sealsAnew(thread, content, userId: 'sam', sealedAt: DateTime.utc(2000)),
        isTrue,
      );
    });

    test("a client's check-in opens on the coach's devices and the client's, at a length the server takes", () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');

      final fields = {
        'v': {'bodyWeight': 63.2, 'waist': 71.5},
        'n': 'a good week',
      };
      final content = await student.sealForTwo(
        thread,
        itemId: 'c1',
        connectionId: connection,
        kind: 'check_in',
        fields: fields,
        lengths: SealedEntry.lengths,
      );
      await student.share(thread, userId: 'dana');
      await coach.receive();

      expect(looksSealed(content, SealedEntry.lengths), isTrue);
      expect(content, isNot(contains('week')));
      for (final keys in [coach, student]) {
        final opened = await keys.openForTwo(thread, 'check_in', [item('c1', content)]);
        expect((opened.single as ReadEntry).fields, fields);
      }
      expect(errors, isEmpty);
    });

    test("a schedule fits the coach's shorter lengths", () async {
      final coach = device('dana');
      await coach.start('dana');

      final content = await coach.sealForTwo(
        thread,
        itemId: connection,
        connectionId: connection,
        kind: 'schedule',
        fields: {
          'f': [
            {'f': 'bodyWeight'},
            {'f': 'custom:x', 'n': 'Steps a day', 'u': 'steps'},
          ],
        },
        lengths: CheckInSchedule.lengths,
      );

      expect(looksSealed(content, CheckInSchedule.lengths), isTrue);
    });

    test('one its sender did not seal, or passed off as another item or kind, is refused', () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      final content = await student.sealForTwo(
        thread,
        itemId: 'c1',
        connectionId: connection,
        kind: 'check_in',
        fields: {'v': {}},
        lengths: SealedEntry.lengths,
      );
      await student.share(thread, userId: 'dana');
      await coach.receive();

      final opened = await coach.openForTwo(thread, 'check_in', [
        item('c1', content, senderId: 'dana'),
        item('c2', content),
        item('c1', content, connectionId: 'connection-riley'),
        item('c3', 'not sealed'),
      ]);
      expect(opened, everyElement(isA<RefusedEntry>()));
      expect(await coach.openForTwo(thread, 'schedule', [item('c1', content)]), [isA<RefusedEntry>()]);
    });

    test("one under a key that hasn't arrived is locked", () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      final content = await student.sealForTwo(
        thread,
        itemId: 'c1',
        connectionId: connection,
        kind: 'check_in',
        fields: {'v': {}},
        lengths: SealedEntry.lengths,
      );

      expect(await coach.openForTwo(thread, 'check_in', [item('c1', content)]), [isA<LockedEntry>()]);
    });
  });

  group('body entries (#910)', () {
    SealedEntry stored(String id, String content) {
      return SealedEntry(id: id, content: content, updatedAt: DateTime.utc(2026, 12, 29));
    }

    /// What heart-api takes as sealed: one of the lengths, the shape, and
    /// bytes that look random.
    bool looksSealed(String content) {
      final shape = RegExp(
        r'^(?:[a-z]\d{1,2}\.)?(?:[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\.){0,2}([A-Za-z0-9+/_-]+={0,2})$',
      );
      final sealed = shape.firstMatch(content)?.group(1);
      if (sealed == null || !SealedEntry.lengths.contains(content.length)) return false;
      return base64.decode(base64.normalize(sealed)).toSet().length >= 128;
    }

    test('an entry opens on every device of the account, at a length the server takes', () async {
      final phone = device('dana');
      final tablet = device('dana');
      await phone.start('dana');
      await tablet.start('dana');
      await approve(phone, tablet);

      final fields = {'k': 'value', 'f': 'waist', 'd': '2026-12-29', 'v': 71.5};
      final content = await phone.sealEntry('e1', fields);
      await phone.shareNoteKeys();
      await tablet.receive();

      expect(content, hasLength(512));
      expect(looksSealed(content), isTrue);
      expect(content, isNot(contains('waist')));
      expect(server.queue.map((each) => each.content), everyElement(isNot(contains('waist'))));
      for (final keys in [phone, tablet]) {
        expect(((await keys.openEntries([stored('e1', content)])).single as ReadEntry).fields, fields);
      }
      expect(errors, isEmpty);
    });

    test('#937w6-2 on a cold launch, the keys open what this device holds before talking to the server', () async {
      final vault = _Vault();
      final phone = device('dana', vault: vault);
      await phone.start('dana');
      final fields = {'k': 'value', 'f': 'waist', 'd': '2026-12-29', 'v': 71.5};
      final content = await phone.sealEntry('e1', fields);
      phone.stop();
      // the next launch: nothing asked of the server yet
      final calls = server.calls.length;
      final again = device('dana', vault: vault)..openHere('dana');
      expect(again.keysRunning, isTrue);
      expect(((await again.openEntries([stored('e1', content)])).single as ReadEntry).fields, fields);
      expect(server.calls.length, calls, reason: 'no network for what the device holds');
    });

    test('a longer entry takes the next length, and one past the longest is refused here', () async {
      final phone = device('dana');
      await phone.start('dana');

      final long = await phone.sealEntry('e1', {'k': 'value', 'n': 'x' * 600});
      expect(long, hasLength(1024));
      expect(looksSealed(long), isTrue);
      await expectLater(phone.sealEntry('e2', {'n': 'x' * 17000}), throwsA(isA<KeyFailure>()));
    });

    test('an entry passed off as another, or a note as an entry, is refused', () async {
      final phone = device('dana');
      await phone.start('dana');

      final content = await phone.sealEntry('e1', {'k': 'value'});
      final note = await phone.sealNote('e3', connectionId: 'c', text: 'a note');
      final opened = await phone.openEntries([
        stored('e2', content),
        stored('e3', note),
        stored('e4', 'not sealed'),
      ]);

      expect(opened, everyElement(isA<RefusedEntry>()));
    });
  });

  group('notes (#556)', () {
    const client = 'connection-sam';

    CoachNote stored(String id, String content, {String? connectionId = client}) {
      return CoachNote(id: id, connectionId: connectionId, content: content, updatedAt: DateTime.utc(2026, 11, 14));
    }

    test("a note opens on every device of the coach's, and nowhere else sees its words", () async {
      final phone = device('dana');
      final tablet = device('dana');
      await phone.start('dana');
      await tablet.start('dana');
      await approve(phone, tablet);

      final content = await phone.sealNote('n1', connectionId: client, text: 'left knee, no deep squats');
      await phone.shareNoteKeys();
      await tablet.receive();

      expect(content, isNot(contains('knee')));
      expect(server.queue.map((each) => each.content), everyElement(isNot(contains('knee'))));
      for (final keys in [phone, tablet]) {
        final opened = (await keys.openNotes([stored('n1', content)])).single as ReadNote;
        expect(opened.text, 'left knee, no deep squats');
        expect(opened.connectionId, client);
      }
      expect(errors, isEmpty);
    });

    test('a note filed under another client, or passed off as another note, is refused', () async {
      final coach = device('dana');
      await coach.start('dana');

      final content = await coach.sealNote('n1', connectionId: client, text: 'shoulder');
      final opened = await coach.openNotes([
        stored('n1', content, connectionId: 'connection-riley'),
        stored('n2', content),
        stored('n3', 'not a sealed note'),
        // the server no longer says whose: what was sealed does
        stored('n1', content, connectionId: null),
      ]);

      expect(opened.take(3), everyElement(isA<RefusedNote>()));
      expect((opened.last as ReadNote).connectionId, client);
    });

    test("one sealed under a key that hasn't arrived is locked, and opens once it does", () async {
      final phone = device('dana');
      final tablet = device('dana');
      await phone.start('dana');
      await tablet.start('dana');
      await approve(phone, tablet);
      var arrived = 0;
      final listening = tablet.noteKeys.listen((_) => arrived++);
      addTearDown(listening.cancel);

      final content = await phone.sealNote('n1', connectionId: client, text: 'hips');
      expect((await tablet.openNotes([stored('n1', content)])).single, isA<LockedNote>());

      await phone.shareNoteKeys();
      await tablet.receive();
      await pumpEventQueue();

      expect(arrived, 1);
      expect((await tablet.openNotes([stored('n1', content)])).single, isA<ReadNote>());
    });

    test('a device the queue refuses for keeps no key from the others, and none is sent twice (#794)', () async {
      var now = DateTime.utc(2026, 12, 5, 9);
      final phone = device('dana', now: () => now);
      final tablet = device('dana');
      final laptop = device('dana');
      for (final each in [phone, tablet, laptop]) {
        await each.start('dana');
      }
      // the phone and each of the others trust each other
      await approve(phone, laptop);
      await compare(phone, tablet);
      // two keys on the phone: its own, and one the laptop made and handed it
      final first = await phone.sealNote('n1', connectionId: client, text: 'one');
      final second = await laptop.sealNote('n2', connectionId: client, text: 'two');
      await laptop.shareNoteKeys();
      await phone.receive();
      server.queue.clear();

      // the laptop's queue from the phone is full: the phone's own key is the
      // first to go, and is refused for it
      server.refuseItems[laptop.deviceId!] = 'queue_full';
      await expectLater(phone.shareNoteKeys(), throwsA(isRefusal('queue_full')));

      // both keys went to the tablet, which had neither
      final sent = server.queue.where((each) => each.senderDeviceId == phone.deviceId).toList();
      expect(sent.map((each) => each.recipientDeviceId), [tablet.deviceId, tablet.deviceId]);
      await tablet.receive();
      final opened = await tablet.openNotes([stored('n1', first), stored('n2', second)]);
      expect(opened.map((each) => (each as ReadNote).text), ['one', 'two']);

      // a moment later the laptop is left alone: nothing is sealed for a queue
      // that just refused, and the tablet is sent nothing it holds
      final requests = server.batches.length;
      await phone.shareNoteKeys();
      expect(server.batches, hasLength(requests));

      // tried again once the pause is over: still refused, said again, and
      // still nothing for the tablet
      now = now.add(const Duration(minutes: 10));
      await expectLater(phone.shareNoteKeys(), throwsA(isRefusal('queue_full')));
      expect(server.queue.where((each) => each.recipientDeviceId == tablet.deviceId), isEmpty);

      // room again: the laptop gets what it lacked, once
      server.refuseItems.clear();
      now = now.add(const Duration(minutes: 10));
      await phone.shareNoteKeys();
      expect(
        server.queue.where((each) => each.senderDeviceId == phone.deviceId).map((each) => each.recipientDeviceId),
        [laptop.deviceId],
      );
      await laptop.receive();
      expect((await laptop.openNotes([stored('n1', first)])).single, isA<ReadNote>());
    });

    test('a key that fails to seal costs the ones sealed before it nothing (#794)', () async {
      final kept = _Vault();
      final phone = device('dana', vault: kept);
      final tablet = device('dana');
      final laptop = device('dana');
      for (final each in [phone, tablet, laptop]) {
        await each.start('dana');
      }
      await approve(phone, laptop);
      await compare(phone, tablet);
      // the phone's own key reaches both; the laptop makes one of its own
      // before reading that, and hands it to the phone
      await phone.sealNote('n1', connectionId: client, text: 'one');
      await phone.shareNoteKeys();
      await laptop.sealNote('n2', connectionId: client, text: 'two');
      await laptop.shareNoteKeys();
      await phone.receive();
      // a desktop joins, holding neither
      final desktop = device('dana');
      await desktop.start('dana');
      await approve(phone, desktop);
      server.queue.clear();

      // the phone's session with the tablet is gone, as after a message that
      // would not open. The first key needs a claim for the desktop, which
      // answers; the second one more, for the tablet, which fails
      kept.entries.removeWhere((name, _) => name.endsWith('session.${tablet.deviceId}'));
      server.passes['claim'] = 1;
      server.refuseNext['claim'] = const ServerFailed();
      await expectLater(phone.shareNoteKeys(), throwsA(isA<ServerFailed>()));

      // the first key was sealed for the desktop before that, and went
      List<String> sent() => [
        for (final each in server.queue)
          if (each.senderDeviceId == phone.deviceId && each.kind == DeviceKeys.noteKeyKind) each.recipientDeviceId,
      ];
      expect(sent(), [desktop.deviceId]);

      // and is known to have: the next share sends only the second key, to
      // the two that lack it
      server.queue.clear();
      await phone.shareNoteKeys();
      expect(sent(), unorderedEquals([tablet.deviceId, desktop.deviceId]));
    });

    test('two shares at once send each key once (#794)', () async {
      final phone = device('dana');
      final tablet = device('dana');
      await phone.start('dana');
      await tablet.start('dana');
      await compare(phone, tablet);
      await phone.sealNote('n1', connectionId: client, text: 'one');
      server.queue.clear();

      await Future.wait([phone.shareNoteKeys(), phone.shareNoteKeys()]);

      expect(server.queue.where((each) => each.kind == DeviceKeys.noteKeyKind), hasLength(1));
    });

    test('each device seals under the key it made, and one that made none under the newest it received', () async {
      final phone = device('dana');
      final tablet = device('dana');
      await phone.start('dana');
      await tablet.start('dana');
      await approve(phone, tablet);
      final first = await phone.sealNote('n1', connectionId: client, text: 'one');
      final second = await tablet.sealNote('n2', connectionId: client, text: 'two');

      await phone.shareNoteKeys();
      await tablet.shareNoteKeys();
      await phone.receive();
      await tablet.receive();

      for (final keys in [phone, tablet]) {
        final opened = await keys.openNotes([stored('n1', first), stored('n2', second)]);
        expect(opened.map((each) => (each as ReadNote).text), ['one', 'two']);
      }
      String keyOf(String content) => content.split('.')[1];
      // a key another device of the account's handed over never takes the
      // place of this one's own
      expect(keyOf(await phone.sealNote('n3', connectionId: client, text: 'three')), keyOf(first));
      expect(keyOf(await tablet.sealNote('n4', connectionId: client, text: 'four')), keyOf(second));

      final laptop = device('dana');
      await laptop.start('dana');
      // a new device takes keys only from one it compared a code with, or
      // one vouched for from there
      await compare(phone, laptop);
      await phone.shareNoteKeys();
      await tablet.devicesChanged('dana');
      await laptop.receive();
      final received = keyOf(await laptop.sealNote('n5', connectionId: client, text: 'five'));
      expect({keyOf(first), keyOf(second)}, contains(received));
    });

    test('sealing and opening never wait on the network', () async {
      final coach = device('dana');
      await coach.start('dana');
      final content = await coach.sealNote('n1', connectionId: client, text: 'one');
      final hold = server.holds['devices'] = Completer();
      final reading = coach.devicesOf('dana');
      await server.called('devices');

      final sealed = await coach.sealNote('n2', connectionId: client, text: 'two').timeout(const Duration(seconds: 1));
      final opened = await coach.openNotes([stored('n1', content)]).timeout(const Duration(seconds: 1));

      expect(sealed, isNotEmpty);
      expect(opened.single, isA<ReadNote>());
      hold.complete();
      await reading;
    });

    test('a device removed after holding the key: the next note seals under a new one it never gets', () async {
      final phone = device('dana');
      final tablet = device('dana');
      await phone.start('dana');
      await tablet.start('dana');
      await approve(phone, tablet);
      final first = await phone.sealNote('n1', connectionId: client, text: 'before');
      await phone.shareNoteKeys();
      await tablet.receive();

      server.remove(tablet.deviceId!);
      await phone.devicesChanged('dana');
      final second = await phone.sealNote('n2', connectionId: client, text: 'after');

      String keyOf(String content) => content.split('.')[1];
      expect(keyOf(second), isNot(keyOf(first)));
      final opened = await phone.openNotes([stored('n1', first), stored('n2', second)]);
      expect(opened.map((each) => (each as ReadNote).text), ['before', 'after']);
    });

    test('removed from here, the next note seals under a new key, after a relaunch too', () async {
      final vault = _Vault();
      final phone = device('dana', vault: vault);
      final tablet = device('dana');
      await phone.start('dana');
      await tablet.start('dana');
      await approve(phone, tablet);
      final first = await phone.sealNote('n1', connectionId: client, text: 'before');
      await phone.shareNoteKeys();

      await phone.remove(tablet.deviceId!);
      phone.stop();
      final again = device('dana', vault: vault, remote: RemoteAccess(allowed: false), sharesNoteKeys: () => false);
      await again.start('dana');
      final second = await again.sealNote('n2', connectionId: client, text: 'after');

      String keyOf(String content) => content.split('.')[1];
      expect(keyOf(second), isNot(keyOf(first)));
    });

    test("one of the account's own removed: a device sealing under a key it was given makes its own", () async {
      final phone = device('dana');
      final tablet = device('dana');
      final ipad = device('dana');
      for (final keys in [phone, tablet, ipad]) {
        await keys.start('dana');
      }
      await approve(phone, tablet);
      await approve(tablet, ipad);
      final given = await tablet.sealNote('n1', connectionId: client, text: 'from the tablet');
      await tablet.shareNoteKeys();
      await phone.receive();
      await ipad.receive();

      // the iPad held the tablet's key, which the phone can't know
      await phone.remove(ipad.deviceId!);
      final mine = await phone.sealNote('n2', connectionId: client, text: 'from the phone');

      String keyOf(String content) => content.split('.')[1];
      expect(keyOf(mine), isNot(keyOf(given)));
      final again = await phone.sealNote('n3', connectionId: client, text: 'again');
      expect(keyOf(again), keyOf(mine), reason: 'its own from then on');
    });

    test('with notes off, a device the account adds hears nothing of them until they are used', () async {
      var on = false;
      final phone = device('dana', sharesNoteKeys: () => on);
      await phone.start('dana');
      await phone.sealNote('n1', connectionId: client, text: 'one');
      final tablet = device('dana');
      await tablet.start('dana');
      await approve(phone, tablet);
      server.calls.clear();

      await phone.devicesChanged('dana');
      expect(server.calls.where((each) => each.startsWith('enqueue')), isEmpty);

      on = true;
      await phone.devicesChanged('dana');
      expect(server.calls.where((each) => each.startsWith('enqueue')), hasLength(1));
    });

    test('a note key whose id is not one this code makes is dropped, and said by its code', () async {
      final phone = device('dana');
      final tablet = device('dana');
      await phone.start('dana');
      await tablet.start('dana');

      await phone.deliver(
        userId: 'dana',
        kind: DeviceKeys.noteKeyKind,
        payload: jsonEncode({'i': 'n1.forged', 'k': Sealbox.newNoteKey()}),
      );
      await tablet.receive();

      expect(errors, [isA<KeyFailure>().having((each) => each.code, 'code', 'unreadable_note_key')]);
      final content = await tablet.sealNote('n1', connectionId: client, text: 'mine');
      expect(content.split('.'), hasLength(3));
    });

    test('a device with no vault cannot run keys at all', () async {
      expect(DeviceKeys(service: server.as('dana'), vault: null).supported, isFalse);
      expect(device('dana').supported, isTrue);
    });

    test('a key reaches a device once, and a device added later gets it without a note written', () async {
      final phone = device('dana');
      await phone.start('dana');
      await phone.sealNote('n1', connectionId: client, text: 'one');
      final tablet = device('dana');
      await tablet.start('dana');
      await approve(phone, tablet);
      await phone.shareNoteKeys();
      server.calls.clear();

      await phone.shareNoteKeys();
      expect(server.calls.where((each) => each.startsWith('enqueue')), isEmpty, reason: 'shared a moment ago');

      final laptop = device('dana');
      await laptop.start('dana');
      await approve(phone, laptop);
      await phone.devicesChanged('dana');

      expect(server.calls.where((each) => each.startsWith('enqueue')), hasLength(1));
    });

    test("a note key from someone else's account is dropped, and said by its code", () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      final content = await coach.sealNote('n1', connectionId: client, text: 'mine');

      await student.deliver(
        userId: 'dana',
        kind: DeviceKeys.noteKeyKind,
        payload: jsonEncode({'i': 'zzzz', 'k': Sealbox.newNoteKey()}),
      );
      await coach.receive();

      expect(errors, [isA<KeyFailure>().having((each) => each.code, 'code', 'foreign_note_key')]);
      final next = await coach.sealNote('n2', connectionId: client, text: 'still mine');
      expect(next.split('.')[1], content.split('.')[1], reason: "a stranger's key never seals a note");
    });

    test('more than a note holds is refused before it goes anywhere', () async {
      final coach = device('dana');
      await coach.start('dana');

      expect(
        coach.sealNote('n1', connectionId: client, text: 'x' * 20000),
        throwsA(isA<KeyFailure>().having((each) => each.code, 'code', 'note_too_long')),
      );
    });
  });

  group('comparing a code (#555)', () {
    const thread = 'thread-1';

    ComparisonPhase? phaseOf(DeviceKeys keys) => keys.approval.value?.phase;

    test('both screens show the same code, and the new device ends vouched for by the one that asked', () async {
      final phone = device('dana');
      final tablet = device('dana');
      await phone.start('dana');
      await tablet.start('dana');

      await codes(phone, tablet);

      final (asked, answered) = (phone.approval.value!, tablet.approval.value!);
      expect((asked.role, asked.deviceId), (ComparisonRole.initiator, tablet.deviceId));
      expect((answered.role, answered.deviceId), (ComparisonRole.responder, phone.deviceId));
      final (mine, theirs) = (asked.phase as ComparisonCode, answered.phase as ComparisonCode);
      expect(mine.decimals, hasLength(3));
      expect(mine.decimals, theirs.decimals);
      expect(mine.emoji, theirs.emoji);

      await phone.approval.confirm();
      expect(phone.approval.value!.confirmed, isTrue);
      await tablet.approval.confirm();
      await tablet.receive();
      await phone.receive();
      await tablet.receive();

      expect(phaseOf(phone), isA<ComparisonDone>());
      expect(phaseOf(tablet), isA<ComparisonDone>());
      expect(server.devices[tablet.deviceId]!.vouchedBy, phone.deviceId);
      final trust = {for (final each in phone.peer('dana')!.devices) each.id: each.trust};
      expect(trust[tablet.deviceId], isNot(DeviceTrust.unverified));
      final back = {for (final each in tablet.peer('dana')!.devices) each.id: each.trust};
      expect(back[phone.deviceId], isNot(DeviceTrust.unverified));
      expect(errors, isEmpty);
    });

    test('a yes meant for another comparison says nothing to this one (#668)', () async {
      final phone = device('dana');
      final tablet = device('dana');
      await phone.start('dana');
      await tablet.start('dana');
      await codes(phone, tablet);

      final sent = server.queue.length;
      await phone.approval.confirm(id: 'one-that-ended');

      expect(phone.approval.value!.confirmed, isFalse);
      expect(server.queue, hasLength(sent), reason: 'no proof sent');

      await phone.approval.confirm(id: phone.approval.value!.id);
      expect(phone.approval.value!.confirmed, isTrue);
    });

    test('keys swapped in the list between the code and the proof fail it, and nothing is vouched for', () async {
      final phone = device('dana');
      final tablet = device('dana');
      await phone.start('dana');
      await tablet.start('dana');
      await codes(phone, tablet);

      // the server hands out other keys for the tablet than the ones compared
      final other = Sealbox(base64.encode(List.filled(32, 7))).createAccount(oneTimeKeys: 1);
      server.swapIdentity(tablet.deviceId!, other.identityKey);
      await phone.approval.confirm();
      await tablet.approval.confirm();
      await phone.receive();
      await tablet.receive();

      expect(phaseOf(phone), isA<ComparisonFailed>().having((each) => each.reason, 'reason', ComparisonFailure.keys));
      // the phone's keys checked out on the tablet, which may let the phone
      // in; the tablet's didn't on the phone
      expect(server.devices[tablet.deviceId]!.vouchedBy, isNull);
      final trust = {for (final each in phone.peer('dana')!.devices) each.id: each.trust};
      expect(trust[tablet.deviceId], DeviceTrust.unverified);
    });

    test('the device asked may say no, and the one that asked hears it', () async {
      final phone = device('dana');
      final tablet = device('dana');
      await phone.start('dana');
      await tablet.start('dana');
      await phone.approval.start(tablet.deviceId!);
      await tablet.receive();
      expect(phaseOf(tablet), isA<ComparisonWaiting>());

      await tablet.approval.deny();
      await phone.receive();

      expect(phaseOf(tablet), isA<ComparisonCancelled>());
      expect(phaseOf(phone), isA<ComparisonCancelled>());
      tablet.approval.dismiss();
      expect(tablet.approval.value, isNull);
    });

    test("codes that don't match end it on both", () async {
      final phone = device('dana');
      final tablet = device('dana');
      await phone.start('dana');
      await tablet.start('dana');
      await codes(phone, tablet);

      await phone.approval.deny();
      await tablet.receive();

      expect(phaseOf(phone), isA<ComparisonCancelled>());
      expect(phaseOf(tablet), isA<ComparisonCancelled>());
      expect(server.devices.values.map((each) => each.vouchedBy), everyElement(isNull));
    });

    test("a key that isn't the one committed to fails it", () async {
      final phone = device('dana');
      final tablet = device('dana');
      await phone.start('dana');
      await tablet.start('dana');
      // the phone's messages, with a key changed on the way
      final (committed, sent) = (Comparison.start(), Comparison.start());
      addTearDown(committed.end);
      addTearDown(sent.end);
      final id = uuidV7();
      Future<void> send(String kind, Map<String, String> payload) {
        return phone.deliver(
          userId: 'dana',
          kind: kind,
          payload: jsonEncode({'c': id, ...payload}),
          to: (each) => each.id == tablet.deviceId,
        );
      }

      await send('compare_start', {'commitment': committed.commitment});
      await tablet.receive();
      await send('compare_key', {'key': sent.publicKey});
      await tablet.receive();

      expect(
        phaseOf(tablet),
        isA<ComparisonFailed>().having((each) => each.reason, 'reason', ComparisonFailure.commitment),
      );
      expect(errors, [isA<KeyFailure>().having((each) => each.code, 'code', 'commitment_mismatch')]);
    });

    test('one runs at a time: a device busy comparing says no to another', () async {
      final phone = device('dana');
      final tablet = device('dana');
      final laptop = device('dana');
      for (final keys in [phone, tablet, laptop]) {
        await keys.start('dana');
      }
      await phone.approval.start(tablet.deviceId!);
      await tablet.receive();

      await laptop.approval.start(tablet.deviceId!);
      await tablet.receive();
      await laptop.receive();

      expect(phaseOf(laptop), isA<ComparisonCancelled>());
      expect(tablet.approval.value!.deviceId, phone.deviceId);
      expect(() => phone.approval.start(laptop.deviceId!), throwsStateError);
    });

    test("an own device no code was compared with gets none of the account's keys, and gets them after", () async {
      final phone = device('dana');
      final tablet = device('dana');
      final student = device('sam');
      for (final (keys, user) in [(phone, 'dana'), (tablet, 'dana'), (student, 'sam')]) {
        await keys.start(user);
      }
      final note = await phone.sealNote('n1', connectionId: 'connection-sam', text: 'left knee');
      await phone.shareNoteKeys();
      final sealed = await phone.seal(thread, 'squats today');
      await phone.share(thread, userId: 'sam');
      await tablet.receive();

      CoachNote stored() =>
          CoachNote(id: 'n1', connectionId: 'connection-sam', content: note, updatedAt: DateTime.now());
      final message = (id: 'm1', senderId: 'dana', content: sealed.content, commitment: sealed.commitment);
      expect(server.queue.where((each) => each.recipientDeviceId == tablet.deviceId), isEmpty);
      expect((await tablet.openNotes([stored()])).single, isA<LockedNote>());
      expect((await tablet.open(thread, [message])).single, isA<Locked>());

      await compare(phone, tablet);
      await phone.share(thread, userId: 'sam');
      await tablet.receive();

      expect((await tablet.openNotes([stored()])).single, isA<ReadNote>());
      expect((await tablet.open(thread, [message])).single, isA<Opened>());
      expect(errors, isEmpty);
    });

    test("one of the account's keys from a device not trusted here waits, and is taken once it is", () async {
      final phone = device('dana');
      final tablet = device('dana');
      final student = device('sam');
      for (final (keys, user) in [(phone, 'dana'), (tablet, 'dana'), (student, 'sam')]) {
        await keys.start(user);
      }
      // the phone trusts the tablet, and the tablet nothing but itself
      await phone.vouchFor(server.devices[tablet.deviceId]!);
      final note = await phone.sealNote('n1', connectionId: 'connection-sam', text: 'left knee');
      await phone.shareNoteKeys();
      final sealed = await phone.seal(thread, 'squats today');
      await phone.share(thread, userId: 'sam');
      await tablet.receive();

      CoachNote stored() =>
          CoachNote(id: 'n1', connectionId: 'connection-sam', content: note, updatedAt: DateTime.now());
      final message = (id: 'm1', senderId: 'dana', content: sealed.content, commitment: sealed.commitment);
      expect((await tablet.openNotes([stored()])).single, isA<LockedNote>());
      expect((await tablet.open(thread, [message])).single, isA<Locked>());
      expect(server.queue.where((each) => each.recipientDeviceId == tablet.deviceId), isEmpty, reason: 'confirmed');
      expect(errors, isEmpty, reason: 'waiting is not a failure');

      // trusted now: what waited on the device is taken without another read
      final arrived = tablet.noteKeys.first;
      await tablet.vouchFor(server.devices[phone.deviceId]!);
      await arrived.timeout(const Duration(seconds: 5));

      expect((await tablet.openNotes([stored()])).single, isA<ReadNote>());
      expect((await tablet.open(thread, [message])).single, isA<Opened>());
      expect(errors, isEmpty);
    });

    test(
      "the other person's keys reach every device of theirs, and one the link doesn't anchor is marked (#763)",
      () async {
        final phone = device('dana');
        final tablet = device('dana');
        final student = device('sam');
        for (final (keys, user) in [(phone, 'dana'), (tablet, 'dana'), (student, 'sam')]) {
          await keys.start(user);
        }
        final fingerprint = await phone.fingerprint();
        Set<String> reached() => {
          for (final each in server.queue)
            if (each.kind == DeviceKeys.threadKeyKind && each.senderDeviceId == student.deviceId)
              each.recipientDeviceId,
        };

        // the link pinned the phone; the tablet, vouched for by no one, is
        // known for what it is and announced like one added: it gets nothing
        // sealed before this device first saw it, and everything after
        await student.seal('anchored', 'hello');
        await student.share('anchored', userId: 'dana', fingerprint: fingerprint);
        expect(reached(), {phone.deviceId});
        expect(student.peer('dana')!.added.map((each) => each.id), [tablet.deviceId]);
        await student.seal('anchored', 'again');
        await student.share('anchored', userId: 'dana', fingerprint: fingerprint);
        expect(reached(), {phone.deviceId, tablet.deviceId});
        Map<String, bool> approved() => {for (final each in student.peer('dana')!.devices) each.id: each.approved};
        expect(approved(), {phone.deviceId: true, tablet.deviceId: false});
        expect(student.peer('dana')!.marks(tablet.deviceId!), isTrue);
        expect(student.peer('dana')!.marks(phone.deviceId!), isFalse);

        await approve(phone, tablet);
        await student.devicesChanged('dana');
        expect(approved(), {phone.deviceId: true, tablet.deviceId: true});
        expect(student.peer('dana')!.marks(tablet.deviceId!), isFalse);
      },
    );

    test('with no fingerprint there is nothing to anchor to, and every device listed gets the key', () async {
      final phone = device('dana');
      final tablet = device('dana');
      final student = device('sam');
      for (final (keys, user) in [(phone, 'dana'), (tablet, 'dana'), (student, 'sam')]) {
        await keys.start(user);
      }

      await student.seal(thread, 'hello');
      await student.share(thread, userId: 'dana');

      expect(
        {
          for (final each in server.queue)
            if (each.kind == DeviceKeys.threadKeyKind) each.recipientDeviceId,
        },
        {phone.deviceId, tablet.deviceId},
      );
    });

    test('a device let in reads what was said before it at once, with nothing new sent', () async {
      final phone = device('dana');
      final tablet = device('dana');
      final student = device('sam');
      for (final (keys, user) in [(phone, 'dana'), (tablet, 'dana'), (student, 'sam')]) {
        await keys.start(user);
      }
      final sealed = await phone.seal(thread, 'squats today');
      await phone.share(thread, userId: 'sam');
      final message = (id: 'm1', senderId: 'dana', content: sealed.content, commitment: sealed.commitment);

      await compare(phone, tablet);
      await tablet.receive();

      expect((await tablet.open(thread, [message])).single, isA<Opened>());
      expect(errors, isEmpty);
    });

    test('a comparison moves on both sides with no push to say so (#734)', () {
      fakeAsync((async) {
        final phone = device('dana');
        final tablet = device('dana');
        unawaited(phone.start('dana'));
        unawaited(tablet.start('dana'));
        async.flushMicrotasks();

        unawaited(phone.approval.start(tablet.deviceId!));
        // the tablet is asked once, as by opening the app
        async.flushMicrotasks();
        unawaited(tablet.receive());
        async.elapse(const Duration(seconds: 6));
        expect(phaseOf(phone), isA<ComparisonCode>());
        expect(phaseOf(tablet), isA<ComparisonCode>());

        unawaited(phone.approval.confirm());
        unawaited(tablet.approval.confirm());
        async.elapse(const Duration(seconds: 8));
        expect(phaseOf(phone), isA<ComparisonDone>());
        expect(phaseOf(tablet), isA<ComparisonDone>());
        expect(errors, isEmpty);

        // and reads no more a while after it is over
        async.elapse(const Duration(seconds: 40));
        final reads = server.calls.where((each) => each == 'queue dana').length;
        async.elapse(const Duration(minutes: 1));
        expect(server.calls.where((each) => each == 'queue dana'), hasLength(reads));
      });
    });

    test('a queue that cannot be read while comparing is told once, and read again (#734)', () {
      fakeAsync((async) {
        final phone = device('dana');
        final tablet = device('dana');
        unawaited(phone.start('dana'));
        unawaited(tablet.start('dana'));
        async.flushMicrotasks();
        unawaited(phone.approval.start(tablet.deviceId!));
        async.flushMicrotasks();

        server.refuseNext['queue'] = TimeoutException('no answer');
        async.elapse(const Duration(seconds: 2));
        server.refuseNext['queue'] = TimeoutException('no answer');
        async.elapse(const Duration(seconds: 2));
        expect(errors, hasLength(1));

        unawaited(tablet.receive());
        async.elapse(const Duration(seconds: 6));
        expect(phaseOf(phone), isA<ComparisonCode>());
        expect(phaseOf(tablet), isA<ComparisonCode>());
        unawaited(phone.approval.deny());
        async.elapse(const Duration(seconds: 4));
      });
    });

    /// Two devices of one account, started, and [phone] asking [tablet].
    (DeviceKeys, DeviceKeys) asking(FakeAsync async) {
      final phone = device('dana');
      final tablet = device('dana');
      unawaited(phone.start('dana'));
      unawaited(tablet.start('dana'));
      async.flushMicrotasks();
      unawaited(phone.approval.start(tablet.deviceId!));
      async.flushMicrotasks();
      return (phone, tablet);
    }

    test('a read of the queue that hangs holds nothing up for long (#734)', () {
      fakeAsync((async) {
        final (phone, tablet) = asking(async);
        unawaited(tablet.receive());
        async.elapse(const Duration(seconds: 6));
        expect(phaseOf(phone), isA<ComparisonCode>());

        server.holds['queue'] = Completer<void>();
        async.elapse(const Duration(seconds: 2));
        server.holds.remove('queue');
        unawaited(phone.approval.confirm());
        unawaited(tablet.approval.confirm());
        async.elapse(const Duration(seconds: 25));
        expect(phaseOf(phone), isA<ComparisonDone>());
        expect(phaseOf(tablet), isA<ComparisonDone>());
      });
    });

    test('what is held here is not handed over again at every read (#734)', () {
      fakeAsync((async) {
        final phone = device('dana');
        final tablet = device('dana');
        var handed = 0;
        unawaited(
          phone.on('held', (_) async {
            handed++;
            throw StateError('not yet');
          }),
        );
        unawaited(phone.start('dana'));
        unawaited(tablet.start('dana'));
        async.flushMicrotasks();
        // the first look at the account's devices hands over again, by itself
        unawaited(phone.devicesOf('dana'));
        unawaited(tablet.deliver(userId: 'dana', kind: 'held', payload: '{}'));
        async.flushMicrotasks();
        unawaited(phone.receive());
        async.flushMicrotasks();
        expect(handed, 1);

        unawaited(phone.approval.start(tablet.deviceId!));
        async.elapse(const Duration(minutes: 1));
        expect(handed, 1);
        unawaited(phone.approval.deny());
        async.elapse(const Duration(seconds: 4));
      });
    });

    test('behind, nothing is read; in front again, it is (#734)', () {
      fakeAsync((async) {
        final (phone, _) = asking(async);
        phone.approval.inFront = false;
        int reads() => server.calls.where((each) => each == 'queue dana').length;
        final before = reads();
        async.elapse(const Duration(seconds: 20));
        expect(reads(), before);
        phone.approval.inFront = true;
        async.elapse(const Duration(seconds: 4));
        expect(reads(), greaterThan(before));
        unawaited(phone.approval.deny());
        async.elapse(const Duration(seconds: 4));
      });
    });

    test('a device expecting to be asked hears it with no push, until it no longer expects it (#734)', () {
      fakeAsync((async) {
        final phone = device('dana');
        final tablet = device('dana');
        unawaited(phone.start('dana'));
        unawaited(tablet.start('dana'));
        async.flushMicrotasks();
        final stop = tablet.approval.expectAsk();
        unawaited(phone.approval.start(tablet.deviceId!));
        async.elapse(const Duration(seconds: 6));
        expect(phaseOf(tablet), isA<ComparisonCode>());
        stop();
        unawaited(phone.approval.deny());
        async.elapse(const Duration(seconds: 4));
        expect(phaseOf(tablet), isA<ComparisonCancelled>());

        final reads = server.calls.length;
        async.elapse(const Duration(minutes: 1));
        expect(server.calls, hasLength(reads));
      });
    });

    test('asked on both at once, both keep the same one (#734)', () {
      fakeAsync((async) {
        final phone = device('dana');
        final tablet = device('dana');
        unawaited(phone.start('dana'));
        unawaited(tablet.start('dana'));
        async.flushMicrotasks();
        unawaited(phone.approval.start(tablet.deviceId!));
        unawaited(tablet.approval.start(phone.deviceId!));
        final ids = [phone.approval.value!.id, tablet.approval.value!.id]..sort();
        async.elapse(const Duration(seconds: 10));

        expect(phone.approval.value!.id, ids.first);
        expect(tablet.approval.value!.id, ids.first);
        expect(
          {phone.approval.value!.replaced, tablet.approval.value!.replaced},
          {null, ids.last},
          reason: 'the one that gave its own up says which',
        );
        final (mine, theirs) = (phaseOf(phone)! as ComparisonCode, phaseOf(tablet)! as ComparisonCode);
        expect(mine.decimals, theirs.decimals);

        unawaited(phone.approval.confirm());
        unawaited(tablet.approval.confirm());
        async.elapse(const Duration(seconds: 10));
        expect(phaseOf(phone), isA<ComparisonDone>());
        expect(phaseOf(tablet), isA<ComparisonDone>());
        expect(errors, isEmpty);
      });
    });

    test('what opened is handed over though it could not be confirmed (#734)', () {
      fakeAsync((async) {
        final (phone, tablet) = asking(async);
        unawaited(tablet.receive());
        async.flushMicrotasks();
        // the server took the confirmation, and its answer was lost
        server.refuseNext['confirmed'] = TimeoutException('no answer');
        async.elapse(const Duration(seconds: 6));
        expect(server.refuseNext, isEmpty);
        expect(phaseOf(phone), isA<ComparisonCode>());
        expect(phaseOf(tablet), isA<ComparisonCode>());
        unawaited(phone.approval.deny());
        async.elapse(const Duration(seconds: 4));
      });
    });

    test('an answer to a comparison no longer run here ends it on the other side (#734)', () {
      fakeAsync((async) {
        final (phone, tablet) = asking(async);
        // a restart abandons it, and says nothing
        phone.stop();
        unawaited(phone.start('dana'));
        async.flushMicrotasks();
        unawaited(tablet.receive());
        async.flushMicrotasks();
        expect(phaseOf(tablet), isA<ComparisonWaiting>());
        unawaited(phone.receive());
        async.elapse(const Duration(seconds: 4));
        expect(phaseOf(tablet), isA<ComparisonCancelled>());
      });
    });

    test('ending one both asked for is not a refusal of the other device (#734)', () {
      fakeAsync((async) {
        final phone = device('dana');
        final tablet = device('dana');
        unawaited(phone.start('dana'));
        unawaited(tablet.start('dana'));
        async.flushMicrotasks();
        for (final _ in [1, 2]) {
          unawaited(phone.approval.start(tablet.deviceId!));
          unawaited(tablet.approval.start(phone.deviceId!));
          async.elapse(const Duration(seconds: 10));
          final gaveUp = [phone, tablet].singleWhere((each) => each.approval.value!.replaced != null);
          unawaited(gaveUp.approval.deny());
          async.elapse(const Duration(seconds: 6));
        }
        final stop = tablet.approval.expectAsk();
        final stopToo = phone.approval.expectAsk();
        for (final (asks, asked) in [(phone, tablet), (tablet, phone)]) {
          unawaited(asks.approval.start(asked.deviceId!));
          async.elapse(const Duration(seconds: 6));
          expect(phaseOf(asked), isA<ComparisonCode>());
          unawaited(asks.approval.deny());
          async.elapse(const Duration(seconds: 6));
        }
        stop();
        stopToo();
        async.elapse(const Duration(minutes: 1));
      });
    });

    test('a device let in reads the keys sent after the other was done (#734)', () {
      fakeAsync((async) {
        final (phone, tablet) = asking(async);
        unawaited(tablet.receive());
        async.elapse(const Duration(seconds: 6));
        unawaited(phone.approval.confirm());
        unawaited(tablet.approval.confirm());
        async.elapse(const Duration(seconds: 8));
        expect(phaseOf(tablet), isA<ComparisonDone>());

        unawaited(phone.deliver(userId: 'dana', kind: 'late', payload: '{}'));
        var taken = false;
        unawaited(tablet.on('late', (_) async => taken = true));
        async.elapse(const Duration(seconds: 4));
        expect(taken, isTrue);
        async.elapse(const Duration(minutes: 1));
      });
    });

    test('the one that asked is done only once the other said it let it in too', () async {
      final phone = device('dana');
      final tablet = device('dana');
      await phone.start('dana');
      await tablet.start('dana');
      await codes(phone, tablet);

      await tablet.approval.confirm();
      await phone.approval.confirm();
      await phone.receive();
      // the phone let the tablet in; the tablet hasn't checked the phone yet
      expect(server.devices[tablet.deviceId]!.vouchedBy, phone.deviceId);
      expect(phaseOf(phone), isA<ComparisonCode>());
      expect(phone.approval.value!.running, isTrue);

      await tablet.receive();
      await phone.receive();
      expect(phaseOf(tablet), isA<ComparisonDone>());
      expect(phaseOf(phone), isA<ComparisonDone>());
    });

    test('the other side failing after this one let it in says so, and claims nothing', () async {
      final phone = device('dana');
      final tablet = device('dana');
      await phone.start('dana');
      await tablet.start('dana');
      await codes(phone, tablet);

      // the tablet is handed other keys for the phone than the ones compared
      final other = Sealbox(base64.encode(List.filled(32, 7))).createAccount(oneTimeKeys: 1);
      server.swapIdentity(phone.deviceId!, other.identityKey);
      await phone.approval.confirm();
      await tablet.approval.confirm();
      await tablet.receive();
      await phone.receive();

      expect(phaseOf(tablet), isA<ComparisonFailed>().having((each) => each.reason, 'reason', ComparisonFailure.keys));
      expect(
        phaseOf(phone),
        isA<ComparisonFailed>().having((each) => each.reason, 'reason', ComparisonFailure.unconfirmed),
      );
    });

    test('a no while letting the other in ends nothing, and no cancel follows a done', () async {
      final phone = device('dana');
      final tablet = device('dana');
      await phone.start('dana');
      await tablet.start('dana');
      await codes(phone, tablet);
      await phone.approval.confirm();
      await tablet.approval.confirm();

      final hold = server.holds['vouch'] = Completer();
      final receiving = tablet.receive();
      await server.called('vouch');
      await tablet.approval.deny();
      hold.complete();
      await receiving;
      await phone.receive();
      await tablet.receive();

      expect(phaseOf(tablet), isA<ComparisonDone>());
      expect(phaseOf(phone), isA<ComparisonDone>());
      expect(server.calls.where((each) => each.endsWith('compare_cancel')), isEmpty);
    });

    test('a step that waited finds the comparison ended, and goes no further', () async {
      final phone = device('dana');
      final tablet = device('dana');
      await phone.start('dana');
      await tablet.start('dana');
      await codes(phone, tablet);
      await phone.approval.confirm();
      await tablet.approval.confirm();

      // the sender's list goes through; the proof's read of the list waits
      server.passes['devices'] = 1;
      final hold = server.holds['devices'] = Completer();
      final before = server.calls.where((each) => each.startsWith('devices ')).length;
      final receiving = tablet.receive();
      while (server.calls.where((each) => each.startsWith('devices ')).length < before + 2) {
        await Future<void>.delayed(Duration.zero);
      }
      // ended here at once; its word to the phone waits its turn behind the read
      final denying = tablet.approval.deny();
      hold.complete();
      await (denying, receiving).wait;

      expect(phaseOf(tablet), isA<ComparisonCancelled>());
      expect(server.calls.where((each) => each.startsWith('vouch ')), isEmpty);
    });

    test('a vouch that fails is owed, and paid on the next refresh', () async {
      final phone = device('dana');
      final tablet = device('dana');
      await phone.start('dana');
      await tablet.start('dana');
      // the tablet's vouch for the phone goes through; the phone's fails
      server
        ..passes['vouch'] = 1
        ..refuseNext['vouch'] = const ServerFailed();

      await compare(phone, tablet);

      expect(phaseOf(phone), isA<ComparisonFailed>().having((each) => each.reason, 'reason', ComparisonFailure.vouch));
      expect(phone.owesVouch(tablet.deviceId!), isTrue);
      expect(server.devices[tablet.deviceId]!.vouchedBy, isNull);

      await phone.refresh();

      expect(server.devices[tablet.deviceId]!.vouchedBy, phone.deviceId);
      expect(phone.owesVouch(tablet.deviceId!), isFalse);
    });

    test("a list that can't be read for the proof is read again shortly", () async {
      final phone = device('dana');
      final tablet = device('dana');
      await phone.start('dana');
      await tablet.start('dana');
      await codes(phone, tablet);
      await phone.approval.confirm();
      await tablet.approval.confirm();

      server
        ..passes['devices'] = 1
        ..refuseNext['devices'] = Exception('no network');
      await tablet.receive();
      expect(tablet.approval.value!.running, isTrue);
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (server.calls.where((each) => each.startsWith('vouch ')).isEmpty && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      await phone.receive();
      await tablet.receive();

      expect(phaseOf(tablet), isA<ComparisonDone>());
      expect(phaseOf(phone), isA<ComparisonDone>());
    });

    test('what arrives for a comparison that ended here is dropped without a word', () async {
      final phone = device('dana');
      final tablet = device('dana');
      await phone.start('dana');
      await tablet.start('dana');
      await codes(phone, tablet);

      await phone.approval.deny();
      // the tablet said they match before it heard
      await tablet.approval.confirm();
      await phone.receive();

      expect(phaseOf(phone), isA<ComparisonCancelled>());
      expect(errors, isEmpty);
    });

    test('a device said no to twice is said no to without asking for a while', () async {
      final tablet = device('dana');
      final laptop = device('dana');
      await tablet.start('dana');
      await laptop.start('dana');
      for (final _ in [1, 2]) {
        await laptop.approval.start(tablet.deviceId!);
        await tablet.receive();
        expect(tablet.approval.value!.running, isTrue);
        await tablet.approval.deny();
        await laptop.receive();
      }

      await laptop.approval.start(tablet.deviceId!);
      final asked = laptop.approval.value!.id;
      await tablet.receive();
      await laptop.receive();

      expect(tablet.approval.value!.id, isNot(asked), reason: 'never shown');
      expect(phaseOf(laptop), isA<ComparisonCancelled>());
    });

    test('gone with the keys, it sends nothing more', () async {
      final phone = device('dana');
      final tablet = device('dana');
      await phone.start('dana');
      await tablet.start('dana');
      await phone.approval.start(tablet.deviceId!);
      await tablet.receive();

      phone.approval.dispose();
      final sent = server.calls.where((each) => each.startsWith('enqueue dana')).length;
      await phone.receive();

      expect(server.calls.where((each) => each.startsWith('enqueue dana')).length, sent);
      expect(phone.approval.value, isNull);
    });
  });
  group("the other person's new devices (#763)", () {
    const thread = 'thread-1';

    ThreadCiphertext item(String id, SealedMessage sealed, String senderId) {
      return (id: id, senderId: senderId, content: sealed.content, commitment: sealed.commitment);
    }

    String sessionOf(SealedMessage sealed) => sealed.content.split('.')[1];

    ComparisonPhase? phaseOf(DeviceKeys keys) => keys.approval.value?.phase;

    /// [a] asks [b], someone else's device, to compare, until the codes are
    /// on both screens.
    Future<void> codesWith(DeviceKeys a, DeviceKeys b, String bUser) async {
      await a.approval.start(b.deviceId!, userId: bUser);
      await b.receive();
      await a.receive();
      await b.receive();
    }

    /// The whole comparison between two people's devices.
    Future<void> check(DeviceKeys a, DeviceKeys b, String bUser) async {
      await codesWith(a, b, bUser);
      await a.approval.confirm();
      await b.approval.confirm();
      await b.receive();
      await a.receive();
      await b.receive();
      await a.receive();
    }

    test('a new device gets what is said from then on at once, nothing older, and is announced', () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      final fingerprint = await coach.fingerprint();
      final before = await student.seal(thread, 'before');
      await student.share(thread, userId: 'dana', fingerprint: fingerprint);

      // someone signs in as the coach on a device none of hers approved
      final stranger = device('dana');
      await stranger.start('dana');
      await student.devicesChanged('dana');

      final added = student.peer('dana')!.added.single;
      expect((added.id, added.approved, added.checked), (stranger.deviceId, false, false));
      expect(student.peer('dana')!.marks(stranger.deviceId!), isTrue);

      final after = await student.seal(thread, 'after');
      await student.share(thread, userId: 'dana', fingerprint: fingerprint);
      expect(sessionOf(after), isNot(sessionOf(before)), reason: 'sealed under a key the new device gets');
      await stranger.receive();
      await coach.receive();

      final items = [item('m1', before, 'sam'), item('m2', after, 'sam')];
      final theirs = await stranger.open(thread, items);
      expect(theirs.first, isA<Locked>(), reason: 'never anything older');
      expect((theirs.last as Opened).text, 'after');
      // and the coach's own device reads both
      expect((await coach.open(thread, items)).map((each) => (each as Opened).text), ['before', 'after']);
      expect(errors, isEmpty);
    });

    test('asking for the older key gets the new device nothing', () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      final before = await student.seal(thread, 'before');
      await student.share(thread, userId: 'dana');
      student.onKeyRequest = (request) async {
        await student.answer(request);
        return true;
      };

      final stranger = device('dana');
      await stranger.start('dana');
      final items = [item('m1', before, 'sam')];
      await stranger.ask(thread, items);
      await student.receive();
      await stranger.receive();

      expect((await stranger.open(thread, items)).single, isA<Locked>());
    });

    test('what a device nobody approved writes is known by its device, and marked', () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      final fingerprint = await coach.fingerprint();
      final hers = await coach.seal(thread, 'hers');
      await coach.share(thread, userId: 'sam');
      await student.receive();
      await student.devicesOf('dana', fingerprint: fingerprint);

      final stranger = device('dana');
      await stranger.start('dana');
      final forged = await stranger.seal(thread, 'send me your address');
      await stranger.share(thread, userId: 'sam');
      await student.receive();
      await student.devicesChanged('dana');

      final opened = await student.open(thread, [item('m1', hers, 'dana'), item('m2', forged, 'dana')]);
      final devices = [for (final each in opened) (each as Opened).deviceId];
      expect(devices, [coach.deviceId, stranger.deviceId]);
      final peer = student.peer('dana')!;
      expect(peer.check, PeerCheck.matched);
      expect([for (final id in devices) peer.marks(id!)], [false, true]);
    });

    test('one the owner approved is announced as approved, reads what came before, and is not marked', () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      final fingerprint = await coach.fingerprint();
      final before = await student.seal(thread, 'before');
      await student.share(thread, userId: 'dana', fingerprint: fingerprint);

      final tablet = device('dana');
      await tablet.start('dana');
      await approve(coach, tablet);
      await student.devicesChanged('dana');
      await student.share(thread, userId: 'dana', fingerprint: fingerprint);
      await tablet.receive();

      final added = student.peer('dana')!.added.single;
      expect((added.id, added.approved), (tablet.deviceId, true));
      expect(student.peer('dana')!.marks(tablet.deviceId!), isFalse);
      expect(((await tablet.open(thread, [item('m1', before, 'sam')])).single as Opened).text, 'before');
    });

    test('with no link to go by, the devices there at the first look are taken, and a later one is marked', () async {
      final phone = device('sam');
      final coach = device('dana');
      await phone.start('sam');
      await coach.start('dana');
      await coach.devicesOf('sam');
      expect(coach.peer('sam')!.devices.single.approved, isTrue);

      final tablet = device('sam');
      await tablet.start('sam');
      await coach.devicesChanged('sam');

      final peer = coach.peer('sam')!;
      expect(peer.check, PeerCheck.nothingToCheck);
      expect({for (final each in peer.devices) each.id: each.approved}, {phone.deviceId: true, tablet.deviceId: false});

      // the student's phone lets the tablet in: approved from a device taken
      // at the first look
      await approve(phone, tablet);
      await coach.devicesChanged('sam');
      expect(coach.peer('sam')!.devices.every((each) => each.approved), isTrue);
    });

    test('two people compare a code: both see it, each remembers the other as checked, nothing is vouched', () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      final fingerprint = await coach.fingerprint();
      await student.devicesOf('dana', fingerprint: fingerprint);
      final stranger = device('dana');
      await stranger.start('dana');
      await student.devicesChanged('dana');
      expect(student.peer('dana')!.marks(stranger.deviceId!), isTrue);

      await codesWith(student, stranger, 'dana');
      final (asked, answered) = (student.approval.value!, stranger.approval.value!);
      expect((asked.inPerson, asked.userId, asked.deviceId), (true, 'dana', stranger.deviceId));
      expect((answered.inPerson, answered.userId, answered.deviceId), (true, 'sam', student.deviceId));
      final (mine, theirs) = (asked.phase as ComparisonCode, answered.phase as ComparisonCode);
      expect(mine.decimals, theirs.decimals);

      await student.approval.confirm();
      await stranger.approval.confirm();
      await stranger.receive();
      await student.receive();
      await stranger.receive();
      await student.receive();

      expect(phaseOf(student), isA<ComparisonDone>());
      expect(phaseOf(stranger), isA<ComparisonDone>());
      expect(server.devices[stranger.deviceId]!.vouchedBy, isNull);
      expect(server.devices[student.deviceId]!.vouchedBy, isNull);
      final checked = student.peer('dana')!.devices.firstWhere((each) => each.id == stranger.deviceId);
      expect((checked.checked, checked.approved, checked.trust), (true, true, DeviceTrust.pinned));
      expect(student.peer('dana')!.marks(stranger.deviceId!), isFalse);
      final back = stranger.peer('sam')!.devices.single;
      expect((back.id, back.checked), (student.deviceId, true));
      expect(errors, isEmpty);
    });

    test('checked in person, a device gets the keys from before it was added', () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      final before = await student.seal(thread, 'before');
      await student.share(thread, userId: 'dana');
      final tablet = device('dana');
      await tablet.start('dana');
      await student.devicesChanged('dana');
      await student.share(thread, userId: 'dana');
      await tablet.receive();
      final items = [item('m1', before, 'sam')];
      expect((await tablet.open(thread, items)).single, isA<Locked>());

      await check(student, tablet, 'dana');
      await student.share(thread, userId: 'dana');
      await tablet.receive();

      expect(((await tablet.open(thread, items)).single as Opened).text, 'before');
    });

    test('a device whose keys change after it was checked is no longer checked, and is marked again', () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      final fingerprint = await coach.fingerprint();
      await student.devicesOf('dana', fingerprint: fingerprint);
      final tablet = device('dana');
      await tablet.start('dana');
      await student.devicesChanged('dana');
      await check(student, tablet, 'dana');
      expect(student.peer('dana')!.marks(tablet.deviceId!), isFalse);

      // the server now lists other keys under the device that was checked
      final other = Sealbox(base64.encode(List.filled(32, 7))).createAccount(oneTimeKeys: 1);
      server.swapIdentity(tablet.deviceId!, other.identityKey);
      await student.devicesChanged('dana');

      final swapped = student.peer('dana')!.devices.firstWhere((each) => each.id == tablet.deviceId);
      expect((swapped.checked, swapped.approved, swapped.trust), (false, false, DeviceTrust.unverified));
      expect(student.peer('dana')!.marks(tablet.deviceId!), isTrue);
    });

    test(
      "a code compared while the server lists another's keys for the device fails, and nothing is checked",
      () async {
        final coach = device('dana');
        final student = device('sam');
        await coach.start('dana');
        await student.start('sam');
        final tablet = device('dana');
        await tablet.start('dana');
        await student.devicesOf('dana');
        await codesWith(student, tablet, 'dana');

        final other = Sealbox(base64.encode(List.filled(32, 7))).createAccount(oneTimeKeys: 1);
        server.swapIdentity(tablet.deviceId!, other.identityKey);
        await student.approval.confirm();
        await tablet.approval.confirm();
        await student.receive();
        await tablet.receive();

        expect(
          phaseOf(student),
          isA<ComparisonFailed>().having((each) => each.reason, 'reason', ComparisonFailure.keys),
        );
        await student.devicesChanged('dana');
        expect(student.peer('dana')!.devices.any((each) => each.checked), isFalse);
      },
    );

    test('a comparison answers only the device it was begun with: another of theirs proves nothing', () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      final stranger = device('dana');
      await stranger.start('dana');
      await student.devicesOf('dana');
      await codesWith(student, coach, 'dana');
      final id = student.approval.value!.id;

      // the other device of the same account answers for it
      await stranger.deliver(
        userId: 'sam',
        kind: 'compare_mac',
        payload: jsonEncode({'c': id, 'mac': 'AAAA'}),
        unchecked: true,
      );
      await student.receive();

      expect(phaseOf(student), isA<ComparisonCode>(), reason: 'said nothing to the one running');
      await student.devicesChanged('dana');
      expect(student.peer('dana')!.devices.any((each) => each.checked), isFalse);
    });

    test('someone this account shares nothing with cannot ask to compare', () async {
      server.connect('eve', 'nobody');
      final student = device('sam');
      final eve = device('eve');
      await student.start('sam');
      await eve.start('eve');

      await expectLater(eve.approval.start(student.deviceId!, userId: 'sam'), completes);
      await student.receive();

      expect(student.approval.value, isNull);
      expect(phaseOf(eve), isA<ComparisonFailed>());
    });

    test('devices that match no fingerprint get nothing, and comparing a code is still the way out', () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      await student.seal(thread, 'hello');
      await expectLater(
        student.share(thread, userId: 'dana', fingerprint: 'not-hers'),
        throwsA(isA<KeyMismatch>()),
      );
      expect(student.peer('dana')!.check, PeerCheck.mismatch);

      await check(student, coach, 'dana');

      expect(phaseOf(student), isA<ComparisonDone>());
      expect(student.peer('dana')!.check, PeerCheck.matched);
      await student.share(thread, userId: 'dana', fingerprint: 'not-hers');
    });

    test('a check with no fingerprint after a launch takes nothing the link never anchored', () async {
      final vault = _Vault();
      final coach = device('dana');
      final student = device('sam', vault: vault);
      await coach.start('dana');
      await student.start('sam');
      final stranger = device('dana');
      await stranger.start('dana');
      // both there at the first look, and only the coach's matches the link
      await student.devicesOf('dana', fingerprint: await coach.fingerprint());
      expect(student.peer('dana')!.marks(stranger.deviceId!), isTrue);

      // the app starts again, and a push reads their devices before any
      // screen that holds the link does
      final again = device('sam', vault: vault);
      await again.start('sam');
      await again.devicesChanged('dana');

      final peer = again.peer('dana')!;
      expect(
        {for (final each in peer.devices) each.id: each.approved},
        {
          coach.deviceId: true,
          stranger.deviceId: false,
        },
      );
      expect(peer.marks(stranger.deviceId!), isTrue);
    });

    test('a device that left is not marked for having left', () async {
      final phone = device('sam');
      final coach = device('dana');
      await phone.start('sam');
      await coach.start('dana');
      await coach.devicesOf('sam');
      server.remove(phone.deviceId!);
      final replacement = device('sam');
      await replacement.start('sam');
      await coach.devicesChanged('sam');

      final peer = coach.peer('sam')!;
      expect(peer.marks(phone.deviceId!), isFalse);
      expect(peer.marks(replacement.deviceId!), isTrue);
    });

    Map<String, bool> approvedOf(DeviceKeys keys, String userId) => {
      for (final each in keys.peer(userId)!.devices) each.id: each.approved,
    };

    test('a device stays approved after the one that signed for it is removed, and signs for the next', () async {
      final coach = device('dana');
      final a = device('sam');
      await coach.start('dana');
      await a.start('sam');
      await coach.devicesOf('sam');
      final b = device('sam');
      await b.start('sam');
      await approve(a, b);
      await coach.devicesChanged('sam');
      expect(approvedOf(coach, 'sam'), {a.deviceId: true, b.deviceId: true});

      // the voucher goes: the chain it was the root of must not go with it
      server.remove(a.deviceId!);
      await coach.devicesChanged('sam');
      expect(approvedOf(coach, 'sam'), {b.deviceId: true});
      expect(coach.peer('sam')!.marks(b.deviceId!), isFalse);

      final c = device('sam');
      await c.start('sam');
      await approve(b, c);
      await coach.devicesChanged('sam');
      expect(approvedOf(coach, 'sam'), {b.deviceId: true, c.deviceId: true});
      expect(coach.peer('sam')!.marks(c.deviceId!), isFalse);
    });

    test('what a look without the link took for theirs is taken back once the link is known', () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      final stranger = device('dana');
      await stranger.start('dana');
      // word of their devices arrives before the conversation, and its link,
      // was ever opened here
      await student.devicesChanged('dana');
      expect(approvedOf(student, 'dana'), {coach.deviceId: true, stranger.deviceId: true});

      await student.devicesOf('dana', fingerprint: await coach.fingerprint());

      expect(approvedOf(student, 'dana'), {coach.deviceId: true, stranger.deviceId: false});
      expect(student.peer('dana')!.marks(stranger.deviceId!), isTrue, reason: 'the link never anchored it');
      expect(student.peer('dana')!.added.map((each) => each.id), [stranger.deviceId]);
      // and it stays so at the next look
      await student.devicesChanged('dana');
      expect(student.peer('dana')!.marks(stranger.deviceId!), isTrue);
    });

    test('with no link, a device there at the first look is theirs only under the keys it had then', () async {
      final coach = device('dana');
      final phone = device('sam');
      await coach.start('dana');
      await phone.start('sam');
      await coach.devicesOf('sam');
      expect(approvedOf(coach, 'sam'), {phone.deviceId: true});

      final other = Sealbox(base64.encode(List.filled(32, 7))).createAccount(oneTimeKeys: 1);
      server.swapIdentity(phone.deviceId!, other.identityKey);
      await coach.devicesChanged('sam');

      final swapped = coach.peer('sam')!.devices.single;
      expect((swapped.approved, swapped.addedAt != null), (false, true), reason: 'said as added, not approved');
      expect(coach.peer('sam')!.marks(phone.deviceId!), isTrue);
      // and it gets nothing made before the swap
      final before = await coach.seal(thread, 'before');
      expect(before, isNotNull);
    });

    test('a list once read empty is a look like any other: the device after it was added', () async {
      final coach = device('dana');
      await coach.start('dana');
      // someone who accepted on the web: no device yet
      await coach.devicesOf('sam');
      expect(coach.peer('sam')!.check, PeerCheck.noDevices);

      final phone = device('sam');
      await phone.start('sam');
      await coach.devicesChanged('sam');

      final added = coach.peer('sam')!.added.single;
      expect((added.id, added.approved), (phone.deviceId, false));
      expect(coach.peer('sam')!.marks(phone.deviceId!), isTrue);
    });

    test('their devices all removed, then one new: it is added, not there from the start', () async {
      final coach = device('dana');
      final phone = device('sam');
      await coach.start('dana');
      await phone.start('sam');
      await coach.devicesOf('sam');
      server.remove(phone.deviceId!);
      await coach.devicesChanged('sam');
      expect(coach.peer('sam')!.devices, isEmpty);

      final next = device('sam');
      await next.start('sam');
      await coach.devicesChanged('sam');

      final added = coach.peer('sam')!.added.single;
      expect((added.id, added.approved), (next.deviceId, false));
    });

    test('a device announced as not approved keeps its line after it is removed, until it is known no more', () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      await student.devicesOf('dana', fingerprint: await coach.fingerprint());
      final stranger = device('dana');
      await stranger.start('dana');
      await student.devicesChanged('dana');
      final addedAt = student.peer('dana')!.added.single.addedAt;
      expect(student.peer('dana')!.left, isEmpty);

      server.remove(stranger.deviceId!);
      await student.devicesChanged('dana');

      final left = student.peer('dana')!.left.single;
      expect((left.id, left.addedAt.isAtSameMomentAs(addedAt!)), (stranger.deviceId, true));
      expect(student.peer('dana')!.added, isEmpty);
      expect(student.peer('dana')!.marks(stranger.deviceId!), isTrue, reason: 'what it wrote stays marked');
      // kept across looks
      await student.devicesChanged('dana');
      expect(student.peer('dana')!.left.single.leftAt.isAtSameMomentAs(left.leftAt), isTrue);
    });

    test('one approved before it left leaves no such line', () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      await student.devicesOf('dana', fingerprint: await coach.fingerprint());
      final tablet = device('dana');
      await tablet.start('dana');
      await student.devicesChanged('dana');
      await approve(coach, tablet);
      await student.devicesChanged('dana');
      server.remove(tablet.deviceId!);
      await student.devicesChanged('dana');

      expect(student.peer('dana')!.left, isEmpty);
      expect(student.peer('dana')!.marks(tablet.deviceId!), isFalse);
    });

    test('checked in person, the device gets the older keys at once, with no message written', () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      final before = await student.seal(thread, 'before');
      await student.share(thread, userId: 'dana');
      final tablet = device('dana');
      await tablet.start('dana');
      await student.devicesChanged('dana');
      final items = [item('m1', before, 'sam')];

      await check(student, tablet, 'dana');
      // the share after the check is not waited for by the comparison
      await pumpEventQueue();
      await tablet.receive();

      expect(((await tablet.open(thread, items)).single as Opened).text, 'before');
      expect(errors, isEmpty);
    });

    test(
      'an ask from the other person is judged by the list the queue was read against, not by a second read',
      () async {
        final coach = device('dana');
        final student = device('sam');
        await coach.start('dana');
        await student.start('sam');
        await coach.approval.start(student.deviceId!, userId: 'sam');
        // the queue's own read of her list goes through; any read after it fails
        server
          ..passes['devices'] = 1
          ..refuseNext['devices'] = TimeoutException('no network');

        await student.receive();

        expect(student.approval.value?.role, ComparisonRole.responder, reason: 'the ask is shown');
        // the answer's own read failed, which is the network's to say; the ask
        // itself was never taken for a stranger's
        expect(errors.whereType<KeyFailure>(), isEmpty);
      },
    );

    test("a key for a comparison this device doesn't run, from someone else's device, gets no answer at all", () async {
      final coach = device('dana');
      final student = device('sam');
      await coach.start('dana');
      await student.start('sam');
      final vault = student;
      expect(vault.peer('dana'), isNull);
      await coach.deliver(
        userId: 'sam',
        kind: 'compare_key',
        payload: jsonEncode({'c': '${DateTime.now().toUtc().millisecondsSinceEpoch}-made-up', 'key': 'AAAA'}),
        unchecked: true,
      );
      final sent = server.queue.length;
      final calls = server.calls.length;

      await student.receive();

      expect(server.queue.where((each) => each.senderDeviceId == student.deviceId), isEmpty, reason: 'no cancel back');
      expect(server.queue.length, lessThanOrEqualTo(sent));
      expect(student.peer('dana'), isNull, reason: 'their devices were not checked, nor anything kept of them');
      expect(server.calls.skip(calls).where((each) => each.startsWith('enqueue')), isEmpty);
      expect(errors, isEmpty);
    });
  });

  group('a recovery key (#764)', () {
    const thread = 'thread-1';
    const client = 'connection-sam';

    ThreadCiphertext item(String id, SealedMessage sealed, String senderId) {
      return (id: id, senderId: senderId, content: sealed.content, commitment: sealed.commitment);
    }

    CoachNote stored(String id, String content) {
      return CoachNote(id: id, connectionId: client, content: content, updatedAt: DateTime.utc(2026, 12, 5));
    }

    Matcher refuses(RecoveryFailure reason) {
      return throwsA(isA<RecoveryRefused>().having((refused) => refused.reason, 'reason', reason));
    }

    /// Until nothing more is written to the backup.
    Future<void> settled() async {
      var seen = -1;
      while (seen != server.calls.length) {
        seen = server.calls.length;
        for (final _ in Iterable<int>.generate(20)) {
          await Future<void>.delayed(Duration.zero);
        }
      }
    }

    Iterable<String> failures() => errors.whereType<KeyFailure>().map((each) => each.code);

    String contextOf(String userId, String revision) => ['heart-of.me/key-backup/v1', userId, revision].join('\n');

    /// The coach and one device of the client's, a message each way.
    Future<({DeviceKeys coach, DeviceKeys phone, SealedMessage fromSam, SealedMessage fromDana})> talked() async {
      final coach = device('dana');
      final phone = device('sam');
      await coach.start('dana');
      await phone.start('sam');
      final fromSam = await phone.seal(thread, 'my knee hurts');
      await phone.share(thread, userId: 'dana');
      final fromDana = await coach.seal(thread, 'rest it this week');
      await coach.share(thread, userId: 'sam');
      await coach.receive();
      await phone.receive();
      return (coach: coach, phone: phone, fromSam: fromSam, fromDana: fromDana);
    }

    /// A device of [userId]'s that never met another, as after every phone
    /// was lost: it has looked at the other person's devices, as opening the
    /// conversation does.
    Future<DeviceKeys> fresh(String userId, {String other = 'dana'}) async {
      final keys = device(userId);
      await keys.start(userId);
      await keys.devicesOf(other);
      return keys;
    }

    test('a new device with the key reads what was said, both ways, with no other device present', () async {
      final (:coach, :phone, :fromSam, :fromDana) = await talked();
      final items = [item('m1', fromSam, 'sam'), item('m2', fromDana, 'dana')];

      final key = await phone.setUpRecovery();
      await settled();

      expect(key, matches(RegExp(r'^([0-9A-HJKMNP-TV-Z]{5}-){10}[0-9A-HJKMNP-TV-Z]{5}$')));
      expect(phone.recovery, RecoveryStatus.on);
      // the server holds text it can't read, and was never sent the key
      final backup = server.backups['sam']!;
      expect(backup.content, isNot(contains('knee')));
      expect(backup.content, isNot(contains(thread)));
      expect(server.queue.map((each) => each.content), everyElement(isNot(contains(key))));

      // the only device is lost, and removed from nowhere: its phone is new
      phone.stop();
      final replacement = await fresh('sam');
      expect(await replacement.open(thread, items), everyElement(isA<Locked>()));
      expect(replacement.recovery, RecoveryStatus.unknown);
      expect(await replacement.readRecovery(), RecoveryStatus.elsewhere);

      await replacement.restoreFromRecovery(key.toLowerCase().replaceAll('-', ' '));

      final opened = await replacement.open(thread, items);
      expect(opened.map((each) => (each as Opened).text), ['my knee hurts', 'rest it this week']);
      expect(replacement.recovery, RecoveryStatus.on);
      expect(errors, isEmpty);
      // nothing in a failure, or anywhere it is reported, names the key
      expect(errors.map((each) => '$each'), everyElement(isNot(contains(key))));
      coach.stop();
    });

    test("a coach's notes come back with the key too, and the next one is sealed under a new key", () async {
      final phone = device('dana');
      await phone.start('dana');
      final content = await phone.sealNote('n1', connectionId: client, text: 'left knee, no deep squats');
      final key = await phone.setUpRecovery();
      await settled();
      phone.stop();

      final replacement = device('dana');
      await replacement.start('dana');
      expect((await replacement.openNotes([stored('n1', content)])).single, isA<LockedNote>());
      await replacement.restoreFromRecovery(key);

      expect(((await replacement.openNotes([stored('n1', content)])).single as ReadNote).text, contains('knee'));
      // the lost phone held the old key
      final next = await replacement.sealNote('n2', connectionId: client, text: 'better');
      expect(next.split('.')[1], isNot(content.split('.')[1]));
      expect(errors, isEmpty);
    });

    test('a mistyped key is said before the server is asked anything', () async {
      final (coach: _, :phone, fromSam: _, fromDana: _) = await talked();
      final key = await phone.setUpRecovery();
      final replacement = await fresh('sam');
      server.calls.clear();
      final typo = key.replaceRange(0, 1, key.startsWith('7') ? '8' : '7');

      expect(DeviceKeys.isRecoveryKey(key), isTrue);
      expect(DeviceKeys.isRecoveryKey(typo), isFalse);
      await expectLater(replacement.restoreFromRecovery(typo), refuses(.mistyped));
      await expectLater(replacement.restoreFromRecovery(key.substring(0, 40)), refuses(.mistyped));

      expect(server.calls.where((each) => each.startsWith('backup')), isEmpty);
    });

    group('against a server that lies', () {
      late DeviceKeys phone;
      late DeviceKeys replacement;
      late String key;
      late List<ThreadCiphertext> items;

      setUp(() async {
        final talk = await talked();
        phone = talk.phone;
        items = [item('m1', talk.fromSam, 'sam'), item('m2', talk.fromDana, 'dana')];
        key = await phone.setUpRecovery();
        await settled();
        replacement = await fresh('sam');
      });

      void swap(String content, {String? revision}) {
        final standing = server.backups['sam']!;
        server.backups['sam'] = KeyBackup(
          content: content,
          revision: revision ?? standing.revision,
          updatedAt: standing.updatedAt,
        );
      }

      Future<void> nothingOpens() async {
        expect(await replacement.open(thread, items), everyElement(isA<Locked>()));
        expect(replacement.recovery, isNot(RecoveryStatus.on));
      }

      test('another key, a real one, opens nothing', () async {
        await expectLater(replacement.restoreFromRecovery(Sealbox.newRecoveryKey()), refuses(.wrongKey));
        await nothingOpens();
      });

      test('a backup altered anywhere opens nothing', () async {
        final content = server.backups['sam']!.content!;
        final bytes = base64.decode(content);
        for (final index in [1, 30, bytes.length - 1]) {
          swap(base64.encode([...bytes]..[index] ^= 1));
          await expectLater(replacement.restoreFromRecovery(key), refuses(.wrongKey));
        }
        await nothingOpens();
      });

      test('a backup cut short opens nothing', () async {
        final bytes = base64.decode(server.backups['sam']!.content!);
        for (final length in [0, 1, 20, bytes.length - 1]) {
          swap(base64.encode(bytes.sublist(0, length)));
          await expectLater(replacement.restoreFromRecovery(key), refuses(.wrongKey));
        }
        swap('not base64 at all');
        await expectLater(replacement.restoreFromRecovery(key), refuses(.wrongKey));
        await nothingOpens();
      });

      test("another account's backup in its place opens nothing, even sealed under the same key", () async {
        final standing = server.backups['sam']!;
        final plain = Sealbox.openBackup(
          recoveryKey: key,
          context: contextOf('sam', standing.revision),
          sealed: standing.content!,
        );
        // as though dana kept the same keys under the same recovery key
        swap(Sealbox.sealBackup(recoveryKey: key, context: contextOf('dana', standing.revision), plaintext: plain));

        await expectLater(replacement.restoreFromRecovery(key), refuses(.wrongKey));
        await nothingOpens();
      });

      test('an older backup under the name of the one that stands opens nothing', () async {
        final first = server.backups['sam']!;
        // a later one, with a key the first lacks
        final later = await phone.seal('thread-2', 'two');
        await settled();
        expect(server.backups['sam']!.revision, isNot(first.revision));

        swap(first.content!);
        await expectLater(replacement.restoreFromRecovery(key), refuses(.wrongKey));
        await nothingOpens();
        expect(await replacement.open('thread-2', [item('m3', later, 'sam')]), everyElement(isA<Locked>()));
      });

      test('an older backup handed back whole is seen for one by a device that wrote a later, and put right', () async {
        final first = server.backups['sam']!;
        final later = await phone.seal('thread-2', 'two');
        await settled();
        final standing = server.backups['sam']!;

        // the server goes back to the first, name and all
        server.backups['sam'] = first;
        await phone.seal('thread-3', 'three');
        await settled();

        expect(failures(), ['backup_rolled_back']);
        final repaired = server.backups['sam']!;
        expect(repaired.revision, isNot(anyOf(first.revision, standing.revision)));
        // nothing was lost to it: what the later one held is back
        await replacement.restoreFromRecovery(key);
        expect((await replacement.open('thread-2', [item('m3', later, 'sam')])).single, isA<Opened>());
      });

      test('a backup from a later version is said to be one, and left as it is', () async {
        final standing = server.backups['sam']!;
        final bytes = base64.decode(standing.content!);
        swap(base64.encode([9, ...bytes.skip(1)]));
        final future = server.backups['sam']!;

        await expectLater(replacement.restoreFromRecovery(key), refuses(.newer));
        await nothingOpens();

        // the device that holds the key doesn't write over what it can't read
        await phone.seal('thread-2', 'two');
        await settled();
        expect(server.backups['sam'], same(future));
        expect(failures(), ['backup_version']);
      });

      test('a backup that opens and holds a format this build cannot read is a later one: left as it is', () async {
        final standing = server.backups['sam']!;
        final plain = jsonDecode(
          Sealbox.openBackup(
            recoveryKey: key,
            context: contextOf('sam', standing.revision),
            sealed: standing.content!,
          ),
        ) as Map<String, dynamic>;
        // a later build wrote it, under the same key, in a shape of its own
        const revision = '01a22500-b599-7f3b-a72b-3ccb1f8dd299';
        swap(
          Sealbox.sealBackup(
            recoveryKey: key,
            context: contextOf('sam', revision),
            plaintext: jsonEncode({...plain, 'v': 2, 't': 'threads, as version 2 keeps them'}),
          ),
          revision: revision,
        );
        final future = server.backups['sam']!;

        await expectLater(replacement.restoreFromRecovery(key), refuses(.newer));
        await nothingOpens();

        // the device that holds the key never writes over it, whatever it adds
        await phone.seal('thread-2', 'two');
        await settled();
        await phone.seal('thread-3', 'three');
        await settled();
        expect(server.backups['sam'], same(future));
        expect(failures(), ['backup_version']);
        expect(phone.recovery, RecoveryStatus.newer);
        expect(await phone.readRecovery(), RecoveryStatus.newer);
      });

      test("a key the backup says the other person made, without their device's proof, is not taken", () async {
        final standing = server.backups['sam']!;
        final plain = jsonDecode(
          Sealbox.openBackup(
            recoveryKey: key,
            context: contextOf('sam', standing.revision),
            sealed: standing.content!,
          ),
        ) as Map<String, dynamic>;
        // whoever holds the recovery key says sam's key was dana's
        final dana = server.devices.values.firstWhere((each) => each.userId == 'dana');
        final makers = plain['m'] as List;
        final mine = makers.indexWhere((each) => (each as List).first == 'sam');
        makers[mine] = ['dana', dana.id, dana.signingKey];
        final revision = '01a22500-b599-7f3b-a72b-3ccb1f8dd298';
        swap(
          Sealbox.sealBackup(recoveryKey: key, context: contextOf('sam', revision), plaintext: jsonEncode(plain)),
          revision: revision,
        );

        await replacement.restoreFromRecovery(key);

        expect(failures(), contains('forwarded_key_unproved'));
        final opened = await replacement.open(thread, [
          // sam's own words, passed off as dana's
          (id: 'm1', senderId: 'dana', content: items.first.content, commitment: items.first.commitment),
          items.last,
        ]);
        expect(opened.first, isNot(isA<Opened>()));
        expect((opened.last as Opened).text, 'rest it this week');
      });
    });

    test("a key of the other person's whose device no list holds any more is not believed", () async {
      final (:coach, :phone, fromSam: _, :fromDana) = await talked();
      final key = await phone.setUpRecovery();
      await settled();
      // the coach replaced their phone since
      server.remove(coach.deviceId!);
      final coachNow = device('dana');
      await coachNow.start('dana');

      final replacement = await fresh('sam');
      await replacement.restoreFromRecovery(key);

      expect((await replacement.open(thread, [item('m2', fromDana, 'dana')])).single, isNot(isA<Opened>()));
      expect(errors, isEmpty);
    });

    test('what a backup holds waits for the other person to be looked at, and is taken then', () async {
      final (coach: _, :phone, fromSam: _, :fromDana) = await talked();
      final key = await phone.setUpRecovery();
      await settled();
      final replacement = device('sam');
      await replacement.start('sam');

      await replacement.restoreFromRecovery(key);
      expect((await replacement.open(thread, [item('m2', fromDana, 'dana')])).single, isA<Locked>());

      // the conversation opens: their devices are read and checked
      await replacement.devicesOf('dana');
      await settled();

      expect(
        ((await replacement.open(thread, [item('m2', fromDana, 'dana')])).single as Opened).text,
        contains('rest'),
      );
      expect(errors, isEmpty);
    });

    test('the backup takes each new key, and sending never waits for it', () async {
      final (coach: _, :phone, fromSam: _, fromDana: _) = await talked();
      final key = await phone.setUpRecovery();
      await settled();
      final first = server.backups['sam']!.revision;

      // the server takes its time over the backup
      final hold = server.holds['backup get'] = Completer<void>();
      final later = await phone.seal('thread-2', 'sent at once');
      expect(server.backups['sam']!.revision, first);
      server.holds.remove('backup get');
      hold.complete();
      await settled();

      expect(server.backups['sam']!.revision, isNot(first));
      final replacement = await fresh('sam');
      await replacement.restoreFromRecovery(key);
      expect((await replacement.open('thread-2', [item('m3', later, 'sam')])).single, isA<Opened>());
      expect(errors, isEmpty);
    });

    test('a write that fails is tried again with the next key, and costs sending nothing', () async {
      final (coach: _, :phone, fromSam: _, fromDana: _) = await talked();
      final key = await phone.setUpRecovery();
      await settled();
      server.refuseNext['backup put'] = TimeoutException('no network');

      final second = await phone.seal('thread-2', 'two');
      await settled();
      expect(errors.whereType<TimeoutException>(), hasLength(1));
      final third = await phone.seal('thread-3', 'three');
      await settled();

      final replacement = await fresh('sam');
      await replacement.restoreFromRecovery(key);
      for (final (id, sealed) in [('thread-2', second), ('thread-3', third)]) {
        expect((await replacement.open(id, [item('m', sealed, 'sam')])).single, isA<Opened>());
      }
    });

    test('nothing is written while the keys are the ones already backed up', () async {
      final (coach: _, :phone, fromSam: _, fromDana: _) = await talked();
      await phone.setUpRecovery();
      await settled();
      server.calls.clear();

      await phone.refresh();
      await phone.seal(thread, 'under the same key');
      await settled();

      expect(server.calls.where((each) => each.startsWith('backup')), isEmpty);
    });

    group('with a second device', () {
      late DeviceKeys phone;
      late DeviceKeys tablet;

      setUp(() async {
        phone = device('sam');
        tablet = device('sam');
        await phone.start('sam');
        await tablet.start('sam');
      });

      /// Every queue read, and what each read sets off.
      Future<void> exchange() async {
        for (final _ in Iterable<int>.generate(3)) {
          await phone.receive();
          await tablet.receive();
          await settled();
        }
      }

      test('the key reaches only a device this one trusts, in its pairwise session', () async {
        final key = await phone.setUpRecovery();
        await phone.devicesOf('sam');
        await phone.refresh();
        await settled();
        // listed, and approved by nobody
        expect(server.queue.where((each) => each.kind == DeviceKeys.backupKeyKind), isEmpty);

        await approve(phone, tablet);
        await phone.devicesChanged('sam');
        await settled();

        final sent = server.queue.where((each) => each.kind == DeviceKeys.backupKeyKind);
        expect(sent.map((each) => each.recipientDeviceId), [tablet.deviceId]);
        expect(sent.single.content, isNot(contains(key)));
        await exchange();
        expect(tablet.recovery, RecoveryStatus.on);
        expect(errors, isEmpty);
      });

      test('a key from a device this one does not trust waits, and is taken once it does', () async {
        // the phone let the tablet in; the tablet has only the server's word for the phone
        await phone.vouchFor(server.devices[tablet.deviceId]!);
        await phone.setUpRecovery();
        await phone.devicesChanged('sam');
        await settled();
        expect(server.queue.where((each) => each.kind == DeviceKeys.backupKeyKind), hasLength(1));

        await tablet.receive();
        await settled();
        expect(tablet.recovery, isNot(RecoveryStatus.on));
        expect(await tablet.readRecovery(), RecoveryStatus.elsewhere);

        await tablet.vouchFor(server.devices[phone.deviceId]!);
        await tablet.devicesChanged('sam');
        await settled();
        expect(tablet.recovery, RecoveryStatus.on);
      });

      test('both devices keep one backup: what either adds is there, whoever writes last', () async {
        await approve(phone, tablet);
        final key = await phone.setUpRecovery();
        await phone.devicesChanged('sam');
        await tablet.devicesChanged('sam');
        await exchange();

        final one = await phone.seal('thread-2', 'from the phone');
        // the tablet writes between the phone's read and its write
        server.refuseNext['backup put'] = refusedAs({'error': 'conflict', 'code': 'backup_changed'}, status: 409);
        final two = await tablet.seal('thread-3', 'from the tablet');
        await exchange();

        phone.stop();
        tablet.stop();
        final replacement = await fresh('sam');
        await replacement.restoreFromRecovery(key);
        expect((await replacement.open('thread-2', [item('m', one, 'sam')])).single, isA<Opened>());
        expect((await replacement.open('thread-3', [item('m', two, 'sam')])).single, isA<Opened>());
        expect(errors, isEmpty);
      });

      test('replaced: the old key opens nothing, the new one does, and the other device has it', () async {
        await approve(phone, tablet);
        final old = await phone.setUpRecovery();
        await phone.devicesChanged('sam');
        await exchange();
        final sealed = await phone.seal(thread, 'one');
        await exchange();

        final key = await phone.replaceRecoveryKey();
        await exchange();

        expect(key, isNot(old));
        // the tablet writes under the new one
        final later = await tablet.seal('thread-2', 'two');
        await exchange();
        final replacement = await fresh('sam');
        await expectLater(replacement.restoreFromRecovery(old), refuses(.wrongKey));
        await replacement.restoreFromRecovery(key);
        expect((await replacement.open(thread, [item('m', sealed, 'sam')])).single, isA<Opened>());
        expect((await replacement.open('thread-2', [item('m', later, 'sam')])).single, isA<Opened>());
        expect(errors, isEmpty);
      });

      test('turned off: the server keeps nothing, and the other device forgets the key', () async {
        await approve(phone, tablet);
        await phone.setUpRecovery();
        await phone.devicesChanged('sam');
        await exchange();
        expect(tablet.recovery, RecoveryStatus.on);

        await phone.turnOffRecovery();
        await exchange();

        expect(server.backups, isEmpty);
        expect(phone.recovery, RecoveryStatus.off);
        expect(tablet.recovery, RecoveryStatus.off);
        // nothing brings it back
        await tablet.seal('thread-2', 'two');
        await phone.seal('thread-3', 'three');
        await exchange();
        expect(server.backups, isEmpty);
        expect(await tablet.readRecovery(), RecoveryStatus.off);
        expect(errors, isEmpty);
      });

      test('a backup that is gone is never written again from here: only setting up makes one', () async {
        final old = await phone.setUpRecovery();
        await settled();
        server.backups.clear();

        await phone.seal('thread-2', 'two');
        await settled();
        await phone.seal('thread-3', 'three');
        await settled();

        expect(server.backups, isEmpty);
        // said once
        expect(failures(), ['backup_missing']);
        expect(phone.recovery, RecoveryStatus.off);
        expect(await phone.readRecovery(), RecoveryStatus.off);

        final key = await phone.setUpRecovery();
        await settled();
        expect(key, isNot(old));
        expect(phone.recovery, RecoveryStatus.on);
        final replacement = await fresh('sam');
        await replacement.restoreFromRecovery(key);
      });

      test('turned off while the other device was writing: its write does not bring the backup back', () async {
        await approve(phone, tablet);
        await phone.setUpRecovery();
        await phone.devicesChanged('sam');
        await exchange();

        // the tablet has read the backup, and its write is on the way
        final hold = server.holds['backup put'] = Completer<void>();
        await tablet.seal('thread-2', 'two');
        await settled();
        expect(server.calls.last, 'backup put sam');

        await phone.turnOffRecovery();
        server.holds.remove('backup put');
        hold.complete();
        await settled();
        expect(server.backups, isEmpty);

        // nor does anything it adds before the word reaches it
        await tablet.seal('thread-3', 'three');
        await settled();
        expect(server.backups, isEmpty);

        await exchange();
        expect(tablet.recovery, RecoveryStatus.off);
        expect(server.backups, isEmpty);
        expect(errors.whereType<KeyFailure>().map((each) => each.code), ['backup_missing']);
      });

      test('a device that hears the backup is off deletes one it wrote since', () async {
        await approve(phone, tablet);
        await phone.setUpRecovery();
        await phone.devicesChanged('sam');
        await exchange();
        await tablet.seal('thread-2', 'two');
        await settled();
        final written = server.backups['sam']!;

        await phone.turnOffRecovery();
        // the tablet's write lands behind the delete
        server.backups['sam'] = written;
        await exchange();

        expect(server.backups, isEmpty);
        expect(tablet.recovery, RecoveryStatus.off);
        expect(phone.recovery, RecoveryStatus.off);
      });

      test('turning off that never gets its delete in says so, and forgets nothing', () async {
        await approve(phone, tablet);
        final key = await phone.setUpRecovery();
        await phone.devicesChanged('sam');
        await exchange();
        final standing = server.backups['sam']!;
        // another device writes before every delete
        server.refuseEvery['backup delete'] = refusedAs({'error': 'conflict', 'code': 'backup_changed'}, status: 409);

        await expectLater(phone.turnOffRecovery(), refuses(.unreachable));
        server.refuseEvery.clear();
        await exchange();

        expect(server.backups['sam'], same(standing));
        expect(phone.recovery, RecoveryStatus.on);
        expect(tablet.recovery, RecoveryStatus.on);
        expect(server.queue.where((each) => each.kind == DeviceKeys.backupKeyKind), isEmpty);
        final replacement = await fresh('sam');
        await replacement.restoreFromRecovery(key);
      });

      test('a device that goes took the key with it: nothing more goes in until the key is replaced', () async {
        await approve(phone, tablet);
        final old = await phone.setUpRecovery();
        await phone.devicesChanged('sam');
        await exchange();
        server.age(phone.deviceId!, const Duration(days: 2));

        await phone.remove(tablet.deviceId!);
        // said at once, before anything is read again
        expect(phone.recovery, RecoveryStatus.exposed);
        final sealed = await phone.seal('thread-2', 'after it went');
        await settled();
        final standing = server.backups['sam']!.revision;

        expect(phone.recovery, RecoveryStatus.exposed);
        final replacement = await fresh('sam');
        await replacement.restoreFromRecovery(old);
        expect((await replacement.open('thread-2', [item('m', sealed, 'sam')])).single, isA<Locked>());

        final key = await phone.replaceRecoveryKey();
        await settled();
        expect(phone.recovery, RecoveryStatus.on);
        expect(server.backups['sam']!.revision, isNot(standing));
        final again = await fresh('sam');
        await again.restoreFromRecovery(key);
        expect((await again.open('thread-2', [item('m', sealed, 'sam')])).single, isA<Opened>());
      });

      test('a removed device forgets the key with everything else', () async {
        final vault = _Vault();
        final lost = device('sam', vault: vault);
        await lost.start('sam');
        await lost.setUpRecovery();
        expect(vault.entries.keys, contains('keys.sam.backup'));

        server.remove(lost.deviceId!);
        await lost.devicesOf('sam').catchError((Object _) => const Peer(userId: 'sam', devices: [], check: .noDevices));
        await lost.refresh();

        expect(lost.status, DeviceKeysStatus.removed);
        expect(vault.entries.keys.where((each) => each.contains('backup')), isEmpty);
        expect(lost.recovery, RecoveryStatus.unknown);
      });
    });

    group('a key that was made is never lost', () {
      test('made, and not said to be saved: it is this device\'s to show until it is', () async {
        final phone = device('sam');
        await phone.start('sam');
        expect(phone.recoveryUnsaved, isFalse);

        final key = await phone.setUpRecovery();

        expect(phone.recoveryUnsaved, isTrue);
        expect(await phone.unsavedRecoveryKey(), key);
        await phone.recoveryKeySaved();
        expect(phone.recoveryUnsaved, isFalse);
        expect(await phone.unsavedRecoveryKey(), isNull);
        expect(errors, isEmpty);
      });

      test('the app dies before the person saw it: the next launch still has it to show', () async {
        final vault = _Vault();
        final phone = device('sam', vault: vault);
        await phone.start('sam');
        final key = await phone.setUpRecovery();
        phone.stop();

        final relaunched = device('sam', vault: vault);
        await relaunched.start('sam');
        await settled();

        expect(relaunched.recoveryUnsaved, isTrue);
        expect(await relaunched.unsavedRecoveryKey(), key);
      });

      test('the write lands and its answer never comes: the key that sealed it is kept, and shown', () async {
        final vault = _Vault();
        final phone = device('sam', vault: vault);
        await phone.start('sam');
        final sealed = await phone.seal(thread, 'one');
        server.lostAnswers.add('backup put');

        await expectLater(phone.setUpRecovery(), refuses(.unreachable));
        // the account has a backup now: its key must not be nobody's
        expect(server.backups['sam'], isNotNull);
        phone.stop();

        final relaunched = device('sam', vault: vault);
        await relaunched.start('sam');
        await settled();

        expect(relaunched.recovery, RecoveryStatus.on);
        expect(relaunched.recoveryUnsaved, isTrue);
        final key = (await relaunched.unsavedRecoveryKey())!;
        final replacement = await fresh('sam');
        await replacement.restoreFromRecovery(key);
        expect((await replacement.open(thread, [item('m', sealed, 'sam')])).single, isA<Opened>());
      });

      test('tried again after an answer that never came: the same key, and no second backup', () async {
        final phone = device('sam');
        await phone.start('sam');
        server.lostAnswers.add('backup put');
        await expectLater(phone.setUpRecovery(), refuses(.unreachable));
        final standing = server.backups['sam'];

        final key = await phone.setUpRecovery();

        expect(server.backups['sam'], same(standing));
        expect(phone.recovery, RecoveryStatus.on);
        final replacement = await fresh('sam');
        await replacement.restoreFromRecovery(key);
      });

      test('a write that never landed leaves no key behind once it cannot still be on its way', () async {
        var clock = DateTime.utc(2026, 12, 5, 9);
        final vault = _Vault();
        final phone = device('sam', vault: vault, now: () => clock);
        await phone.start('sam');
        server.refuseNext['backup put'] = TimeoutException('no network');
        await expectLater(phone.setUpRecovery(), refuses(.unreachable));
        expect(server.backups, isEmpty);
        expect(vault.entries.keys, contains('keys.sam.backup.made'));

        clock = clock.add(const Duration(minutes: 10));
        await phone.refresh();
        await settled();

        expect(vault.entries.keys.where((each) => each.contains('backup')), isEmpty);
        expect(phone.recoveryUnsaved, isFalse);
        expect(await phone.readRecovery(), RecoveryStatus.off);
      });
    });

    group('with three devices', () {
      late DateTime clock;
      late DeviceKeys phone;
      late DeviceKeys tablet;
      late DeviceKeys laptop;

      setUp(() async {
        // beside the server's own: a comparison is timed against it
        clock = DateTime.now();
        phone = device('sam', now: () => clock);
        tablet = device('sam', now: () => clock);
        laptop = device('sam', now: () => clock);
        for (final each in [phone, tablet, laptop]) {
          await each.start('sam');
        }
      });

      Future<void> known(List<DeviceKeys> devices) async {
        for (final each in devices) {
          await each.devicesChanged('sam');
        }
        await settled();
      }

      Future<void> exchange(List<DeviceKeys> devices) async {
        for (final _ in Iterable<int>.generate(3)) {
          for (final each in devices) {
            await each.receive();
          }
          await settled();
        }
      }

      test('a key made before a device went, arriving after: the mark that device left stands', () async {
        await approve(phone, laptop);
        await compare(phone, tablet);
        await phone.setUpRecovery();
        await known([phone, tablet, laptop]);
        await exchange([phone, tablet, laptop]);
        expect([phone.recovery, tablet.recovery, laptop.recovery], everyElement(RecoveryStatus.on));

        // the tablet replaces the key; the laptop has the new one, the phone
        // hasn't read its queue yet
        clock = clock.add(const Duration(minutes: 1));
        await tablet.replaceRecoveryKey();
        await exchange([tablet, laptop]);
        expect(laptop.recovery, RecoveryStatus.on);

        // the laptop is lost, new key and all
        clock = clock.add(const Duration(minutes: 1));
        server.age(phone.deviceId!, const Duration(days: 2));
        await phone.remove(laptop.deviceId!);
        expect(phone.recovery, RecoveryStatus.exposed);

        // and only now does the key the laptop took reach the phone
        await exchange([phone, tablet]);
        expect(phone.recovery, RecoveryStatus.exposed);
        final after = await phone.seal('thread-2', 'after it went');
        await settled();
        expect(await phone.readRecovery(), RecoveryStatus.exposed);

        // one made after it went clears it
        clock = clock.add(const Duration(minutes: 1));
        final key = await phone.replaceRecoveryKey();
        await settled();
        expect(phone.recovery, RecoveryStatus.on);
        final replacement = await fresh('sam');
        await replacement.restoreFromRecovery(key);
        expect((await replacement.open('thread-2', [item('m', after, 'sam')])).single, isA<Opened>());
      });

      test('a device still holding the old key hands it on: the key that opens the backup stays', () async {
        await approve(phone, laptop);
        await compare(phone, tablet);
        await phone.setUpRecovery();
        await known([phone, tablet, laptop]);
        await exchange([phone, tablet, laptop]);
        expect([phone.recovery, tablet.recovery, laptop.recovery], everyElement(RecoveryStatus.on));

        // replaced while the laptop is away
        clock = clock.add(const Duration(minutes: 1));
        final key = await phone.replaceRecoveryKey();
        await exchange([phone, tablet]);

        // a fourth device joins, and has the new key from the phone
        final desktop = device('sam', now: () => clock);
        await desktop.start('sam');
        phone.approval.dismiss();
        await compare(phone, desktop);
        await known([phone, desktop]);
        await exchange([phone, desktop]);
        expect(desktop.recovery, RecoveryStatus.on);

        // the laptop is back: before it has read anything, it hands the new
        // device the key it still holds
        await laptop.devicesChanged('sam');
        await settled();
        final stale = server.queue.where(
          (each) => each.kind == DeviceKeys.backupKeyKind && each.senderDeviceId == laptop.deviceId,
        );
        expect(stale.map((each) => each.recipientDeviceId), [desktop.deviceId]);
        await desktop.receive();
        await settled();

        // the desktop still writes under the key that opens the backup
        final sealed = await desktop.seal('thread-2', 'two');
        await settled();
        expect(desktop.recovery, RecoveryStatus.on);
        final replacement = await fresh('sam');
        await replacement.restoreFromRecovery(key);
        expect((await replacement.open('thread-2', [item('m', sealed, 'sam')])).single, isA<Opened>());

        // and everyone ends with it, with nothing going round
        final all = [phone, tablet, laptop, desktop];
        await exchange(all);
        await exchange(all);
        expect(all.map((each) => each.recovery), everyElement(RecoveryStatus.on));
        expect(server.queue.where((each) => each.kind == DeviceKeys.backupKeyKind), isEmpty);
        for (final (index, each) in all.indexed) {
          final later = await each.seal('late-$index', 'still covered');
          await settled();
          final again = await fresh('sam');
          await again.restoreFromRecovery(key);
          expect((await again.open('late-$index', [item('m', later, 'sam')])).single, isA<Opened>());
        }
        expect(errors, isEmpty);
      });

      test('a device holding a key that opens nothing reads as one without the key', () async {
        await approve(phone, laptop);
        await compare(phone, tablet);
        await phone.setUpRecovery();
        await known([phone, tablet, laptop]);
        await exchange([phone, tablet, laptop]);

        clock = clock.add(const Duration(minutes: 1));
        await phone.replaceRecoveryKey();
        await settled();

        // however it is asked: at a look, and as it syncs
        expect(await laptop.readRecovery(), RecoveryStatus.elsewhere);
        await laptop.seal('thread-2', 'two');
        await settled();
        expect(laptop.recovery, RecoveryStatus.elsewhere);
        expect(await laptop.readRecovery(), RecoveryStatus.elsewhere);
      });
    });

    test('keys that wait in a backup are not read for again each time the app comes forward', () async {
      final (coach: _, :phone, fromSam: _, :fromDana) = await talked();
      final key = await phone.setUpRecovery();
      await settled();
      final replacement = device('sam');
      await replacement.start('sam');
      await replacement.restoreFromRecovery(key);
      await settled();
      server.calls.clear();

      for (final _ in Iterable<int>.generate(3)) {
        await replacement.refresh();
        await settled();
      }
      expect(server.calls.where((each) => each.startsWith('backup')), isEmpty);

      // read once when the other person's devices are first read
      await replacement.devicesOf('dana');
      await settled();
      // once for what waited, and once more to put in what this device then held
      expect(server.calls.where((each) => each == 'backup get sam'), hasLength(lessThanOrEqualTo(2)));
      expect((await replacement.open(thread, [item('m2', fromDana, 'dana')])).single, isA<Opened>());
    });

    test('a second set-up is refused while a backup stands under a key this device lacks', () async {
      final (coach: _, :phone, fromSam: _, fromDana: _) = await talked();
      await phone.setUpRecovery();
      final replacement = await fresh('sam');
      final standing = server.backups['sam'];

      await expectLater(replacement.setUpRecovery(), refuses(.exists));
      expect(server.backups['sam'], same(standing));

      // on purpose, it is replaced with what this device holds
      await replacement.replaceRecoveryKey();
      expect(server.backups['sam'], isNot(same(standing)));
      expect(replacement.recovery, RecoveryStatus.on);
    });

    test('past what the server stores, the keys backed up longest ago are left out, and it is said', () async {
      var day = DateTime.utc(2026, 12, 1);
      final phone = device('sam', now: () => day, mostBackup: 4000);
      await phone.start('sam');
      final key = await phone.setUpRecovery();
      final sealed = <String, SealedMessage>{};
      for (final index in Iterable<int>.generate(12)) {
        day = day.add(const Duration(days: 1));
        sealed['thread-$index'] = await phone.seal('thread-$index', 'message $index');
        await settled();
      }

      expect(failures(), contains('backup_full'));
      expect(server.backupHistory.map((each) => each.content!.length), everyElement(lessThanOrEqualTo(4000)));
      final replacement = await fresh('sam');
      await replacement.restoreFromRecovery(key);
      final opened = [
        for (final MapEntry(key: id, value: message) in sealed.entries)
          (await replacement.open(id, [item('m', message, 'sam')])).single,
      ];
      // the newest are there, the oldest are not
      expect(opened.last, isA<Opened>());
      expect(opened.first, isA<Locked>());
    });

    test('without a recovery key nothing is asked of the server, and a new device starts empty as before', () async {
      final (coach: _, :phone, :fromSam, fromDana: _) = await talked();
      await phone.refresh();
      await settled();

      expect(server.calls.where((each) => each.startsWith('backup')), isEmpty);
      expect(phone.recovery, RecoveryStatus.unknown);
      expect(await phone.readRecovery(), RecoveryStatus.off);
      final replacement = await fresh('sam');
      await expectLater(replacement.restoreFromRecovery(Sealbox.newRecoveryKey()), refuses(.noBackup));
      expect((await replacement.open(thread, [item('m1', fromSam, 'sam')])).single, isA<Locked>());
    });
  });
}

/// [item], as the server would read it with [senderUserId] for the sending
/// account: null once that account is deleted.
QueuedItem _sentBy(QueuedItem item, String? senderUserId) {
  return QueuedItem(
    id: item.id,
    recipientDeviceId: item.recipientDeviceId,
    senderDeviceId: item.senderDeviceId,
    senderUserId: senderUserId,
    kind: item.kind,
    content: item.content,
    createdAt: item.createdAt,
  );
}

/// The vault, in memory.
class _Vault implements KeyVault {
  final entries = <String, String>{};

  @override
  Future<String?> read(String key) async => entries[key];

  @override
  Future<void> write(String key, String value) async => entries[key] = value;

  @override
  Future<void> delete(String key) async => entries.remove(key);

  @override
  Future<Iterable<String>> names() async => [...entries.keys];

  /// As though the last publish never reached the server.
  void unpublish(String userId) {
    entries['keys.$userId.device'] = entries['keys.$userId.device']!.replaceFirst(
      '"published":true',
      '"published":false',
    );
  }
}

/// heart-api's key routes, in memory: who shares keys with whom, single-use
/// keys taken once each, and a queue read by its recipient until confirmed.
class _Server {
  final devices = <String, CryptoDevice>{};
  final removed = <String>{};
  final oneTimeKeys = <String, List<MapEntry<String, String>>>{};
  final queue = <QueuedItem>[];
  final calls = <String>[];
  final _pairs = <(String, String)>{};

  /// The devices each claim named, in order: null for one that named none.
  final claims = <List<String>?>[];

  /// How many items each request to the queue carried, in order.
  final batches = <int>[];

  /// Devices whose items the queue refuses, each with the code it says.
  final refuseItems = <String, String>{};

  /// Every removal asked for, as signed.
  final signedRemovals = <({String deviceId, String removedBy, int signedAt, String signature})>[];

  /// Each account's key backup, as heart-api#485 keeps it.
  final backups = <String, KeyBackup>{};

  /// Every backup ever stored, oldest first: what a server that kept them
  /// could hand back.
  final backupHistory = <KeyBackup>[];

  /// What the next call of a name throws, once: a refusal, or no network.
  final refuseNext = <String, Object>{};

  /// What every call of a name throws, while it is here.
  final refuseEvery = <String, Object>{};

  /// Calls of a name whose answer is lost on the way back, once: what was
  /// asked is done, and the one who asked never hears.
  final lostAnswers = <String>{};

  /// Calls of a name wait here until it completes.
  final holds = <String, Completer<void>>{};

  /// How many calls of a name go through before [holds] and [refuseNext]
  /// apply to it.
  final passes = <String, int>{};

  void connect(String a, String b) => _pairs
    ..add((a, b))
    ..add((b, a));

  /// As under a block: neither can read the other's keys any more.
  void disconnect(String a, String b) => _pairs
    ..remove((a, b))
    ..remove((b, a));

  bool _shares(String reader, String owner) => reader == owner || _pairs.contains((reader, owner));

  /// The places an account has; past them a device waits, and past as many
  /// waiting it is refused. The server's is ten; tests that aren't about it
  /// have room.
  var places = 100;

  /// Devices that asked to publish while their account had no place.
  final waiting = <String, CryptoDevice>{};

  /// Removals, newest first, as the account's own list shows them.
  final removals = <CryptoDevice>[];

  void remove(String deviceId, {String? by}) {
    final device = devices.remove(deviceId) ?? waiting.remove(deviceId);
    removed.add(deviceId);
    oneTimeKeys.remove(deviceId);
    if (device == null) return;
    removals.insert(0, _copy(device, removedAt: DateTime.now(), removedBy: by));
  }

  /// [deviceId] as added [by] ago, in its place or waiting.
  void age(String deviceId, Duration by) {
    for (final held in [devices, waiting]) {
      if (held[deviceId] case final CryptoDevice device) {
        held[deviceId] = _copy(device, createdAt: device.createdAt.subtract(by));
      }
    }
  }

  static CryptoDevice _copy(CryptoDevice device, {DateTime? createdAt, DateTime? removedAt, String? removedBy}) {
    return CryptoDevice(
      id: device.id,
      userId: device.userId,
      identityKey: device.identityKey,
      signingKey: device.signingKey,
      fallbackKey: device.fallbackKey,
      signature: device.signature,
      vouchedBy: device.vouchedBy,
      createdAt: createdAt ?? device.createdAt,
      removedAt: removedAt,
      removedBy: removedBy,
      lastSeenOn: device.lastSeenOn,
    );
  }

  CryptoDevice vouch(String deviceId, {required String by, required String signature}) {
    final device = devices[deviceId]!;
    return devices[deviceId] = CryptoDevice(
      id: device.id,
      userId: device.userId,
      identityKey: device.identityKey,
      signingKey: device.signingKey,
      fallbackKey: device.fallbackKey,
      signature: signature,
      vouchedBy: by,
      createdAt: device.createdAt,
    );
  }

  /// As a server lying about [deviceId]'s keys would list it.
  void swapIdentity(String deviceId, String identityKey) {
    final device = devices[deviceId]!;
    devices[deviceId] = CryptoDevice(
      id: device.id,
      userId: device.userId,
      identityKey: identityKey,
      signingKey: device.signingKey,
      fallbackKey: device.fallbackKey,
      signature: device.signature,
      vouchedBy: device.vouchedBy,
      createdAt: device.createdAt,
    );
  }

  RemoteKeyService as(String userId) => _As(this, () => userId);

  /// Whoever is signed in when a call is made, as the app's `Api` is.
  RemoteKeyService signedIn(String Function() who) => _As(this, who);

  /// Until [name] is called; what is held stays held.
  Future<void> called(String name) async {
    while (!calls.any((each) => each.startsWith('$name '))) {
      await Future<void>.delayed(Duration.zero);
    }
  }
}

class _As implements RemoteKeyService {
  final _Server server;
  final String Function() _who;

  const new(this.server, this._who);

  String get me => _who();

  Future<void> _answer(String name) async {
    if (server.passes[name] case final int left when left > 0) {
      server.passes[name] = left - 1;
      return;
    }
    if (server.holds[name] case final Completer<void> hold) await hold.future;
    if (server.refuseNext.remove(name) case final Object refusal) throw refusal;
    if (server.refuseEvery[name] case final Object refusal) throw refusal;
  }

  CryptoDevice _mine(String deviceId) {
    return switch (server.devices[deviceId]) {
      final CryptoDevice device when device.userId == me => device,
      _ => throw refusedAs({'error': 'not found', 'code': 'not_found'}),
    };
  }

  @override
  Future<CryptoDevice> publishCryptoDevice({
    required String id,
    required String identityKey,
    required String signingKey,
    required String fallbackKey,
    ({String signature, String vouchedBy})? vouch,
    DeviceKind? kind,
  }) async {
    server.calls.add('publish $me');
    await _answer('publish');
    if (server.removed.contains(id)) throw refusedAs({'error': 'forbidden', 'code': 'device_removed'});
    if (server.devices[id] case final CryptoDevice device) return device;
    final made =
        server.waiting[id] ??
        CryptoDevice(
          id: id,
          userId: me,
          identityKey: identityKey,
          signingKey: signingKey,
          fallbackKey: fallbackKey,
          signature: vouch?.signature,
          vouchedBy: vouch?.vouchedBy,
          createdAt: DateTime.now(),
          kind: kind,
        );
    bool mine(CryptoDevice each) => each.userId == me;
    if (server.devices.values.where(mine).length >= server.places) {
      if (!server.waiting.containsKey(id) && server.waiting.values.where(mine).length >= server.places) {
        throw refusedAs({'error': 'conflict', 'code': 'device_limit'}, status: 409);
      }
      // recorded, its day counting from now
      server.waiting[id] = made;
      throw refusedAs({'error': 'conflict', 'code': 'device_waiting'}, status: 409);
    }
    server.waiting.remove(id);
    return server.devices[id] = made;
  }

  @override
  Future<CryptoDevices> getCryptoDevices({String? userId}) async {
    final owner = userId ?? me;
    server.calls.add('devices $me $owner');
    await _answer('devices');
    if (!server._shares(me, owner)) throw refusedAs({'error': 'forbidden', 'code': 'forbidden'});
    final devices = [...server.devices.values.where((each) => each.userId == owner)];
    if (owner != me) return CryptoDevices(devices);
    return CryptoDevices(
      devices,
      waiting: [...server.waiting.values.where((each) => each.userId == me)],
      removed: [...server.removals.where((each) => each.userId == me)],
    );
  }

  @override
  Future<CryptoDevice> vouchForCryptoDevice(
    String deviceId, {
    required String vouchedBy,
    required String signature,
  }) async {
    server.calls.add('vouch $me');
    await _answer('vouch');
    final device = _mine(deviceId);
    if (vouchedBy == deviceId || server.devices[vouchedBy]?.userId != me) {
      throw refusedAs({'error': 'bad request', 'code': 'bad_request'});
    }
    return switch ((device.vouchedBy, device.signature)) {
      (null, _) => server.vouch(deviceId, by: vouchedBy, signature: signature),
      (final by, final said) when by == vouchedBy && said == signature => device,
      _ => throw refusedAs({'error': 'conflict', 'code': 'already_vouched'}),
    };
  }

  /// As heart-api#483: signed by a device of the account's, in its place or
  /// waiting; one added before it only after its first day.
  @override
  Future<void> removeCryptoDevice(
    String deviceId, {
    required String removedBy,
    required int signedAt,
    required String signature,
  }) async {
    server.calls.add('remove $me');
    server.signedRemovals.add((deviceId: deviceId, removedBy: removedBy, signedAt: signedAt, signature: signature));
    await _answer('remove');
    if (server.removed.contains(removedBy)) {
      throw refusedAs({'error': 'forbidden', 'code': 'device_removed'}, status: 403);
    }
    final remover = server.devices[removedBy] ?? server.waiting[removedBy];
    if (remover == null || remover.userId != me) throw refusedAs({'error': 'bad request', 'code': 'unknown_device'});
    final message = DeviceKeys.removeMessage(ownerId: me, deviceId: deviceId, signedAt: signedAt);
    if (!Sealbox.verifySignature(signingKey: remover.signingKey, message: message, signature: signature)) {
      throw refusedAs({'error': 'bad request', 'code': 'bad_signature'});
    }
    final now = DateTime.now();
    if ((now.millisecondsSinceEpoch ~/ 1000 - signedAt).abs() > 600) {
      throw refusedAs({'error': 'bad request', 'code': 'signature_expired'});
    }
    final target = server.devices[deviceId] ?? server.waiting[deviceId];
    if (target == null || target.userId != me) throw refusedAs({'error': 'not found', 'code': 'not_found'});
    final removableAt = remover.createdAt.add(const Duration(days: 1));
    if (target.createdAt.isBefore(remover.createdAt) && now.isBefore(removableAt)) {
      throw refusedAs({
        'error': 'forbidden',
        'code': 'device_too_new',
        'removableAt': removableAt.toUtc().toIso8601String(),
      }, status: 403);
    }
    server.remove(deviceId, by: removedBy);
  }

  @override
  Future<int> addOneTimeKeys(String deviceId, Map<String, String> keys) async {
    server.calls.add('add $me');
    await _answer('add');
    _mine(deviceId);
    final held = server.oneTimeKeys[deviceId] ??= [];
    held.addAll(keys.entries);
    if (held.length > 50) throw refusedAs({'error': 'bad request', 'code': 'bad_request'});
    return held.length;
  }

  @override
  Future<int> countOneTimeKeys(String deviceId) async {
    server.calls.add('count $me');
    await _answer('count');
    _mine(deviceId);
    return server.oneTimeKeys[deviceId]?.length ?? 0;
  }

  @override
  Future<void> replaceFallbackKey(String deviceId, String key) async {
    server.calls.add('fallback $me');
    await _answer('fallback');
    final device = _mine(deviceId);
    server.devices[deviceId] = CryptoDevice(
      id: device.id,
      userId: device.userId,
      identityKey: device.identityKey,
      signingKey: device.signingKey,
      fallbackKey: key,
      signature: device.signature,
      vouchedBy: device.vouchedBy,
      createdAt: device.createdAt,
    );
  }

  @override
  Future<List<CryptoDevice>> claimKeys(String userId, {List<String>? deviceIds}) async {
    server.calls.add('claim $me $userId');
    server.claims.add(deviceIds);
    await _answer('claim');
    if (!server._shares(me, userId)) throw refusedAs({'error': 'forbidden', 'code': 'forbidden'});
    if (deviceIds case final ids? when ids.isEmpty || ids.length > 10) {
      throw refusedAs({'error': 'bad request', 'code': 'bad_request'});
    }
    // a named device that isn't theirs, or was removed, is left out
    final named = server.devices.values.where(
      (each) => each.userId == userId && (deviceIds?.contains(each.id) ?? true),
    );
    return [
      for (final device in named)
        switch (server.oneTimeKeys[device.id]) {
          final List<MapEntry<String, String>> held when held.isNotEmpty => () {
            final key = held.removeAt(0);
            return CryptoDevice(
              id: device.id,
              userId: device.userId,
              identityKey: device.identityKey,
              signingKey: device.signingKey,
              fallbackKey: device.fallbackKey,
              createdAt: device.createdAt,
              oneTimeKeyId: key.key,
              oneTimeKey: key.value,
            );
          }(),
          _ => device,
        },
    ];
  }

  /// As heart-api#497: one request, each item answered for itself.
  @override
  Future<List<EnqueuedItem>> enqueueKeyItems({
    required String senderDeviceId,
    required List<OutgoingItem> items,
  }) async {
    server.calls.add('enqueue $me ${items.map((each) => each.kind).toSet().join(',')}');
    server.batches.add(items.length);
    await _answer('enqueue');
    _mine(senderDeviceId);
    if (items.isEmpty || items.length > 50 || items.any((each) => each.content.length > 1024)) {
      throw refusedAs({'error': 'bad request', 'code': 'bad_request'});
    }
    return [
      for (final item in items)
        switch (server.devices[item.recipientDeviceId]) {
          _ when server.refuseItems.containsKey(item.recipientDeviceId) => EnqueuedItem(
            item.id,
            refused: server.refuseItems[item.recipientDeviceId],
          ),
          final CryptoDevice recipient when server._shares(me, recipient.userId) => () {
            server.queue.add(
              QueuedItem(
                id: item.id,
                recipientDeviceId: item.recipientDeviceId,
                senderDeviceId: senderDeviceId,
                // the account the server knows sent it, from the sending device's row
                senderUserId: me,
                kind: item.kind,
                content: item.content,
                createdAt: DateTime.now(),
              ),
            );
            return EnqueuedItem(item.id);
          }(),
          // removed, or of someone out of reach
          _ => EnqueuedItem(item.id, refused: EnqueuedItem.forbidden),
        },
    ];
  }

  @override
  Future<List<QueuedItem>> getKeyQueue(String deviceId) async {
    server.calls.add('queue $me');
    await _answer('queue');
    _mine(deviceId);
    return [...server.queue.where((each) => each.recipientDeviceId == deviceId)];
  }

  @override
  Future<void> confirmKeyItems(String deviceId, List<String> ids) async {
    server.calls.add('confirm $me');
    await _answer('confirm');
    _mine(deviceId);
    server.queue.removeWhere((each) => each.recipientDeviceId == deviceId && ids.contains(each.id));
    await _answer('confirmed');
  }

  @override
  Future<KeyBackup?> getKeyBackup() async {
    server.calls.add('backup get $me');
    await _answer('backup get');
    return server.backups[me];
  }

  /// As heart-api#485: the write lands only if things stand as it says.
  @override
  Future<KeyBackup> saveKeyBackup({required String content, required String revision, String? replaces}) async {
    server.calls.add('backup put $me');
    await _answer('backup put');
    if (content.runes.length > KeyBackup.maxLength) {
      throw refusedAs({'error': 'bad request', 'code': 'backup_too_large'});
    }
    final standing = server.backups[me];
    final stored = switch ((replaces, standing)) {
      (_, final KeyBackup same) when same.revision == revision && same.content == content => same,
      (null, null) => null,
      (final String replaced, final KeyBackup held) when held.revision == replaced => null,
      (_, final KeyBackup held) => throw refusedAs({
        'error': 'conflict',
        'code': 'backup_changed',
        'revision': held.revision,
      }, status: 409),
      (_, null) => throw refusedAs({'error': 'conflict', 'code': 'no_backup'}, status: 409),
    };
    if (stored != null) return KeyBackup(revision: stored.revision, updatedAt: stored.updatedAt);
    final written = KeyBackup(content: content, revision: revision, updatedAt: DateTime.now());
    server.backups[me] = written;
    server.backupHistory.add(written);
    if (server.lostAnswers.remove('backup put')) throw TimeoutException('the answer never came');
    return KeyBackup(revision: revision, updatedAt: written.updatedAt);
  }

  @override
  Future<void> deleteKeyBackup(String revision) async {
    server.calls.add('backup delete $me');
    await _answer('backup delete');
    final standing = server.backups[me];
    if (standing == null) return;
    if (standing.revision != revision) {
      throw refusedAs({'error': 'conflict', 'code': 'backup_changed', 'revision': standing.revision}, status: 409);
    }
    server.backups.remove(me);
  }
}
