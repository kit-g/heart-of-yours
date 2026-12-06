part of '../device_keys.dart';

/// What the server does with device keys (heart-of-yours#555).
///
/// Defined here, like `RemotePushService`: the app's view of a few routes,
/// which it adapts `Api` onto.
abstract interface class RemoteKeyService {
  /// [kind] is what the device says it is (#785). The server keeps it from
  /// the publish that adds the device, and never changes it after.
  Future<CryptoDevice> publishCryptoDevice({
    required String id,
    required String identityKey,
    required String signingKey,
    required String fallbackKey,
    ({String signature, String vouchedBy})? vouch,
    DeviceKind? kind,
  });

  /// [userId]'s devices, or the account's own: then also the ones waiting
  /// for a place, the ones removed lately and the day each was last seen.
  Future<CryptoDevices> getCryptoDevices({String? userId});

  Future<CryptoDevice> vouchForCryptoDevice(String deviceId, {required String vouchedBy, required String signature});

  /// Removes one of the account's devices for good: it can't come back under
  /// its id, and nothing more is sent to it. [removedBy], this device, signed
  /// [DeviceKeys.removeMessage] at [signedAt], in seconds ([signature]).
  Future<void> removeCryptoDevice(
    String deviceId, {
    required String removedBy,
    required int signedAt,
    required String signature,
  });

  Future<int> addOneTimeKeys(String deviceId, Map<String, String> keys);

  Future<int> countOneTimeKeys(String deviceId);

  Future<void> replaceFallbackKey(String deviceId, String key);

  /// One key from each of [userId]'s devices, or from only those [deviceIds]
  /// names, one to ten of them. A named device that isn't theirs, or was
  /// removed, is left out of the answer.
  Future<List<CryptoDevice>> claimKeys(String userId, {List<String>? deviceIds});

  /// Sends [items] from [senderDeviceId], each to its own device, in one
  /// request (heart-api#497). Answers what became of each, in their order:
  /// one the server didn't take says why, and costs the others nothing.
  Future<List<EnqueuedItem>> enqueueKeyItems({required String senderDeviceId, required List<OutgoingItem> items});

  Future<List<QueuedItem>> getKeyQueue(String deviceId);

  Future<void> confirmKeyItems(String deviceId, List<String> ids);

  /// The account's key backup (#764), or null when it keeps none. What the
  /// server holds is text it can't open.
  Future<KeyBackup?> getKeyBackup();

  /// Stores [content] as [revision] in the place of [replaces], or as the
  /// first. Refused (`backup_changed`, with the `revision` that stands;
  /// `no_backup`; `backup_too_large`) as a [ServerRefusal].
  Future<KeyBackup> saveKeyBackup({required String content, required String revision, String? replaces});

  /// Turns the backup off. `backup_changed` when [revision] isn't the one
  /// that stands.
  Future<void> deleteKeyBackup(String revision);
}

/// Where a device keeps its keys: on this device only, out of every backup
/// and every transfer to a new phone (the Keychain's this-device-only class,
/// Android's Keystore). A phone restored from a backup would reuse keys it had
/// already used, so a restored phone has to start as a new device.
abstract interface class KeyVault {
  Future<String?> read(String key);

  Future<void> write(String key, String value);

  Future<void> delete(String key);

  /// The name of everything kept: what a removed device goes through to
  /// forget it all.
  Future<Iterable<String>> names();
}
