part of '../device_keys.dart';

/// One item sealed for a thread's two people, as opening it needs it:
/// [senderId] is who has to have sealed it.
typedef SealedForTwo = ({String id, String connectionId, String senderId, String content});

/// What a coach's check-in schedule and a client's check-ins want of
/// encryption (heart-of-yours#910): sealing for both people's devices, under
/// the keys of their conversation's thread, as messages are, so the same
/// devices, approvals and announcements apply; and opening what is stored.
abstract interface class CheckInCipher {
  /// Whether the device's keys run: sealing and asking need them.
  bool get keysRunning;

  /// Seals [fields] as the item [itemId] of [kind] on [connectionId], for the
  /// two people of [threadId], to land on one of [lengths]. Needs no network.
  /// Throws [KeyFailure] `check_in_too_long` past the longest.
  Future<String> sealForTwo(
    String threadId, {
    required String itemId,
    required String connectionId,
    required String kind,
    required Map<String, dynamic> fields,
    required List<int> lengths,
  });

  /// Opens each of [items] of [kind], sealed in [threadId]. One that its
  /// sender didn't seal, or sealed as another item, is [RefusedEntry].
  Future<List<OpenedEntry>> openForTwo(String threadId, String kind, List<SealedForTwo> items);

  /// Asks whoever sealed [items] for the keys this device lacks.
  Future<void> askForTwo(String threadId, List<SealedForTwo> items, {String? fingerprint});

  /// Hands this device's keys for [threadId] to [userId]'s devices and the
  /// account's own: what is sealed goes up only once they can open it.
  Future<void> share(String threadId, {required String userId, String? fingerprint});

  /// Whether [a] and [b] are sealed under the same thread key: a device that
  /// can open one can open the other.
  bool sameKey(String a, String b);

  /// Whether a seal of [threadId] now would go under another key than
  /// [content]'s: the key in use replaced, due, or one of [userId]'s devices
  /// added since that must not get it. Seals nothing.
  ///
  /// [content] sealed by another of this account's devices, under a key this
  /// one never held: anew only once one of [userId]'s devices joined after
  /// [sealedAt], which that key may not reach. Who sealed it last is no reason:
  /// two of the account's devices would seal it again by turns.
  Future<bool> sealsAnew(
    String threadId,
    String content, {
    required String userId,
    String? fingerprint,
    DateTime? sealedAt,
  });

  /// The thread whose key just arrived.
  Stream<String> get threadKeys;
}

/// Sealed for two (heart-of-yours#910): a fresh key seals the item's body,
/// bound to its id, its kind and its connection; that key, with the same
/// binding, is sealed into the thread under this device's current key for it.
/// The wire text is base64 of one run of bytes, nothing readable in front of
/// it:
///
///     version (1) | thread key's session (32) | thread part's length (2) |
///     thread part | sealed body
///
/// The body is padded inside its seal to land the whole text on one of the
/// lengths the server takes.
extension _ForTwo on DeviceKeys {
  static const _context = 'heart-of.me/for-two/v1';
  static const _version = 1;
  static const _session = 32;

  static String _contextOf(String kind, String connectionId, String itemId) {
    return [_context, kind, connectionId, itemId].join('\n');
  }

  /// What a body seal adds: the nonce and the tag.
  static const _overhead = 24 + 16;

  static List<int> _bytesOf(String unpadded) => base64.decode(base64.normalize(unpadded));

  static String _unpadded(List<int> bytes) => base64.encode(bytes).replaceAll('=', '');

  Future<String> _sealForTwo(
    String threadId, {
    required String itemId,
    required String connectionId,
    required String kind,
    required Map<String, dynamic> fields,
    required List<int> lengths,
  }) async {
    final run = _run;
    if (run == null) throw StateError('device keys are off');
    await _local(run);
    final key = _guard(Sealbox.newNoteKey);
    final inner = jsonEncode({'k': key, 'i': itemId, 'c': connectionId, 't': kind});
    final (sessionId, threadPart) = await _serial(run, () async {
      final record = await _ThreadRecord.read(run, threadId);
      if (record.held(record.current) case final Map<String, String> held when await run.heldByGone(held)) {
        record.current = null;
      }
      if (record.current case final _Outbound out when await _joinedSince(run, record, out)) {
        record.current = null;
      }
      final sealed =
          await _sealOnce(run, threadId, record, inner) ??
          await _sealOnce(run, threadId, record, inner) ??
          (throw const KeyFailure('stale_thread_key'));
      final envelope = _ThreadEnvelope.decode(sealed)!;
      return (envelope.sessionId, _bytesOf(envelope.ciphertext));
    });
    final session = _bytesOf(sessionId);
    if (session.length != _session || threadPart.length > 0xffff) throw const KeyFailure('thread_part');
    final head = [_version, ...session, threadPart.length >> 8, threadPart.length & 0xff, ...threadPart];
    final json = utf8.encode(jsonEncode(fields));
    for (final length in lengths) {
      // base64 with no `=`: a multiple of three bytes
      if (length % 4 != 0) continue;
      final plain = length ~/ 4 * 3 - head.length - _overhead;
      if (plain < json.length) continue;
      final padded = [...json, ...List.filled(plain - json.length, 0x20)];
      final body = _guard(
        () => Sealbox.sealNote(
          key: key,
          context: _contextOf(kind, connectionId, itemId),
          plaintext: utf8.decode(padded),
        ),
      );
      final content = base64.encode([...head, ...base64.decode(body)]);
      if (content.length != length) throw const KeyFailure('check_in_length');
      return content;
    }
    throw const KeyFailure('check_in_too_long');
  }

  Future<bool> _sealsAnew(
    String threadId,
    String content,
    String userId,
    String? fingerprint,
    DateTime? sealedAt,
  ) async {
    final run = _run;
    if (run == null) return false;
    await _local(run);
    // the devices as they stand: one added since is what moves the key on
    final peer = await devicesOf(userId, fingerprint: fingerprint);
    final parts = _partsOf(content);
    if (parts == null) return true;
    return _serial(run, () async {
      final record = await _ThreadRecord.read(run, threadId);
      final out = record.current;
      // sealed by another device of the account's, under a key this one never
      // held: anew only for a device of theirs that joined after it was sealed
      if (!record.own.any((each) => each.sessionId == parts.sessionId)) {
        return switch (sealedAt) {
          final DateTime at => peer.devices.any((each) => each.device.createdAt.isAfter(at)),
          null => false,
        };
      }
      // this device's own key, moved on since
      if (out == null || out.sessionId != parts.sessionId) return true;
      if (record.held(out) case final Map<String, String> held when await run.heldByGone(held)) return true;
      if (await _joinedSince(run, record, out)) return true;
      return out.due(_now(), _Threads._messagesPerKey, _Threads._keyLife);
    });
  }

  static bool sameKey(String a, String b) {
    return switch ((_partsOf(a), _partsOf(b))) {
      (
        (sessionId: final String one, threadPart: _, body: _),
        (sessionId: final String other, threadPart: _, body: _),
      ) =>
        one == other,
      _ => false,
    };
  }

  /// [content]'s parts, or null when it isn't sealed for two.
  static ({String sessionId, String threadPart, String body})? _partsOf(String content) {
    final List<int> bytes;
    try {
      bytes = base64.decode(content);
    } on FormatException {
      return null;
    }
    if (bytes.length < 1 + _session + 2 || bytes.first != _version) return null;
    final length = bytes[1 + _session] << 8 | bytes[2 + _session];
    final start = 3 + _session;
    if (bytes.length < start + length + _overhead) return null;
    return (
      sessionId: _unpadded(bytes.sublist(1, 1 + _session)),
      threadPart: _unpadded(bytes.sublist(start, start + length)),
      body: base64.encode(bytes.sublist(start + length)),
    );
  }

  Future<List<OpenedEntry>> _openForTwo(String threadId, String kind, List<SealedForTwo> items) async {
    final run = _run;
    if (run == null) return [for (final _ in items) const LockedEntry()];
    final _InboundKeys inbound;
    try {
      await _local(run);
      inbound = await _serial(run, () => _InboundKeys.read(run, threadId));
    } on _Stopped {
      return [for (final _ in items) const LockedEntry()];
    }
    return [for (final item in items) _openOneForTwo(run, inbound, kind, item)];
  }

  OpenedEntry _openOneForTwo(_Run run, _InboundKeys inbound, String kind, SealedForTwo item) {
    final parts = _partsOf(item.content);
    if (parts == null) return const RefusedEntry();
    final threadKey = inbound.keys[parts.sessionId];
    if (threadKey == null) return const LockedEntry();
    // sealed under a key someone else shared: not who it says sent it
    if (threadKey.from != item.senderId) return const RefusedEntry();
    try {
      final opened = run.sealbox.openFromThread(threadKey.inbound, parts.threadPart);
      final key = switch (_decodeMap(opened.plaintext)) {
        {'k': final String key, 'i': final String id, 'c': final String connectionId, 't': final String sealedKind}
            when id == item.id && connectionId == item.connectionId && sealedKind == kind =>
          key,
        _ => null,
      };
      if (key == null) return const RefusedEntry();
      final body = Sealbox.openNote(
        key: key,
        context: _contextOf(kind, item.connectionId, item.id),
        sealed: parts.body,
      );
      return switch (_decodeMap(body)) {
        final Map<String, dynamic> fields => ReadEntry(fields),
        _ => const RefusedEntry(),
      };
    } on SealboxException catch (error) {
      return switch (error.code) {
        // a key that starts past this one: an earlier one may still come
        'not_known' => const LockedEntry(),
        _ => const RefusedEntry(),
      };
    }
  }

  /// Asks for the keys of [items] as a thread's messages would: each by its
  /// session and its sender.
  Future<void> _askForTwo(String threadId, List<SealedForTwo> items, String? fingerprint) {
    return _ask(threadId, [
      for (final item in items)
        if (_partsOf(item.content) case (:final sessionId, :final threadPart, body: _))
          (
            id: item.id,
            senderId: item.senderId,
            content: _ThreadEnvelope(sessionId: sessionId, ciphertext: threadPart).encode(),
            commitment: '',
          ),
    ], fingerprint);
  }
}
