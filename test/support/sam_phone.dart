import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:mockito/mockito.dart';

import '../mocks.mocks.dart';
import 'harness.dart' show MemoryKeyVault;

/// Sam's phone, for real: keys of their own, that seal a client's check-ins
/// and hand their thread's key to a coach's device, so a coach-side test
/// opens what the client sent (#940).
class SamPhone {
  final _service = SamKeys();
  late final keys = DeviceKeys(
    service: _service,
    vault: MemoryKeyVault(),
    remote: RemoteAccess(hasToken: () => true)..account = true,
  );

  /// Sam's device, once [start] published it.
  CryptoDevice get device => _service.published!;

  /// What Sam's phone handed over, for the devices it went to.
  List<OutgoingItem> get sent => _service.sent;

  Future<void> start() => keys.start('sam');

  /// [values], sealed as the check-in [id] in thread [threadId], as the
  /// server lists it.
  Future<CheckIn> seal(
    String id, {
    required Map<BodyField, double> values,
    required DateTime sentAt,
    String threadId = 't1',
    String connectionId = 'c-sam',
  }) async {
    final content = await keys.sealForTwo(
      threadId,
      itemId: id,
      connectionId: connectionId,
      kind: CheckIns.checkInKind,
      fields: {
        'v': [
          for (final MapEntry(key: field, :value) in values.entries) {...field.toFields(), 'v': value},
        ],
      },
      lengths: SealedEntry.lengths,
    );
    return CheckIn(
      id: id,
      connectionId: connectionId,
      clientId: 'sam',
      content: content,
      sentAt: sentAt.toUtc(),
      updatedAt: sentAt.toUtc(),
    );
  }

  /// Hands [threadId]'s key to [coach]'s devices, and makes [api] deliver it
  /// to them as the server would.
  Future<void> shareWith(
    MockApi api, {
    required String coach,
    required List<CryptoDevice> devices,
    String threadId = 't1',
  }) async {
    _service.others[coach] = devices;
    await keys.share(threadId, userId: coach);
    when(api.getKeyQueue(any)).thenAnswer(
      (invocation) async => [
        for (final each in sent)
          if (each.recipientDeviceId == invocation.positionalArguments.single)
            QueuedItem(
              id: each.id,
              recipientDeviceId: each.recipientDeviceId,
              senderDeviceId: device.id,
              senderUserId: 'sam',
              kind: each.kind,
              content: each.content,
              createdAt: DateTime.utc(2026, 12, 1),
            ),
      ],
    );
    when(api.claimKeys('sam', deviceIds: anyNamed('deviceIds'))).thenAnswer((_) async => [device]);
  }

  void dispose() => keys.dispose();
}

/// Sam's phone's server, as far as their keys go: what they publish, kept,
/// and what they hand over, for the devices it is for.
class SamKeys implements RemoteKeyService {
  CryptoDevice? published;

  /// Other people's devices, as Sam's phone is told of them.
  final others = <String, List<CryptoDevice>>{};

  /// What Sam's phone handed over.
  final sent = <OutgoingItem>[];

  @override
  Future<CryptoDevice> publishCryptoDevice({
    required String id,
    required String identityKey,
    required String signingKey,
    required String fallbackKey,
    ({String signature, String vouchedBy})? vouch,
    DeviceKind? kind,
  }) async {
    return published = CryptoDevice(
      id: id,
      userId: 'sam',
      identityKey: identityKey,
      signingKey: signingKey,
      fallbackKey: fallbackKey,
      createdAt: DateTime.utc(2026, 12, 1),
    );
  }

  @override
  Future<int> addOneTimeKeys(String deviceId, Map<String, String> keys) async => keys.length;

  @override
  Future<int> countOneTimeKeys(String deviceId) async => 50;

  @override
  Future<List<QueuedItem>> getKeyQueue(String deviceId) async => [];

  @override
  Future<CryptoDevices> getCryptoDevices({String? userId}) async => switch (userId) {
    null || 'sam' => CryptoDevices([?published]),
    final String other => CryptoDevices(others[other] ?? const []),
  };

  @override
  Future<List<CryptoDevice>> claimKeys(String userId, {List<String>? deviceIds}) async => [
    for (final each in others[userId] ?? const <CryptoDevice>[])
      if (deviceIds == null || deviceIds.contains(each.id)) each,
  ];

  @override
  Future<List<EnqueuedItem>> enqueueKeyItems({
    required String senderDeviceId,
    required List<OutgoingItem> items,
  }) async {
    sent.addAll(items);
    return [for (final each in items) EnqueuedItem(each.id)];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
