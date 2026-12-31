part of '../device_keys.dart';

/// What became of opening one sealed body entry.
sealed class OpenedEntry {
  const new();
}

/// Opened: what was sealed, as the map it was sealed from.
final class ReadEntry extends OpenedEntry {
  final Map<String, dynamic> fields;

  const new(this.fields);
}

/// Sealed under a key that hasn't reached this device yet: it opens once it
/// arrives.
final class LockedEntry extends OpenedEntry {
  const new();
}

/// Never opens here: not a sealed entry, sealed for another entry or another
/// account, or under a key that doesn't open it.
final class RefusedEntry extends OpenedEntry {
  const new();
}

/// What body entries want of encryption (heart-of-yours#910): sealing for the
/// account alone, keys on every device of its this one trusts, and opening
/// what is stored. The same keys as a coach's notes (#556), under a context of
/// their own, so a note never opens as an entry or the other way round.
abstract interface class EntryCipher {
  /// Seals [fields] as the entry [entryId], padded to one of
  /// [SealedEntry.lengths] so its length says little. Needs no network.
  /// Throws [KeyFailure] `entry_too_long` past the longest.
  Future<String> sealEntry(String entryId, Map<String, dynamic> fields);

  /// Opens each of [entries].
  Future<List<OpenedEntry>> openEntries(List<SealedEntry> entries);

  /// Whether the device's keys run: what opens can open.
  bool get keysRunning;

  /// How many note keys this device made since it started: one more after a
  /// seal says the account's other devices don't hold its key yet.
  int get noteKeysMade;

  /// Hands the account's keys to each of its devices this one trusts that
  /// doesn't hold them yet.
  Future<void> shareNoteKeys();

  /// Reads what waits for this device, keys among it.
  Future<void> receive();

  /// A key just arrived, so what was [LockedEntry] can open.
  Stream<void> get noteKeys;
}

/// Body entries (heart-of-yours#910), sealed as a coach's notes are: under
/// the account's note keys, bound to the account, the entry's own id and the
/// key, so the server can't pass one entry off as another. The plaintext is
/// padded inside the seal to land the whole text on one of
/// [SealedEntry.lengths]: filler added after sealing would read as filler,
/// and the server refuses it.
extension _Entries on DeviceKeys {
  static const _context = 'heart-of.me/body-entry/v1';

  static String _contextOf(String userId, String entryId, String keyId) {
    return [_context, userId, entryId, keyId].join('\n');
  }

  /// What a seal adds to the plaintext: the nonce and the tag.
  static const _overhead = 24 + 16;

  /// The plaintext of [fields], padded with spaces, which JSON ignores, to
  /// the bytes that make the whole text [length] characters long under a
  /// header of [header] characters. Null when it doesn't fit.
  static List<int>? _padded(String json, {required int header, required int length}) {
    // base64 with no `=` at the end: a multiple of three bytes
    final body = length - header;
    if (body % 4 != 0) return null;
    final plain = body ~/ 4 * 3 - _overhead;
    final bytes = utf8.encode(json);
    if (bytes.length > plain) return null;
    return [...bytes, ...List.filled(plain - bytes.length, 0x20)];
  }

  Future<String> _sealEntry(String entryId, Map<String, dynamic> fields) async {
    final run = _run;
    if (run == null) throw StateError('device keys are off');
    return _notesSerial(run, () async {
      final record = await _NoteKeys.read(run);
      final current = switch (record.current) {
        (final String id, _) && final current when !await _noteKeyGone(run, record, id) => current,
        _ => null,
      };
      final (keyId, key) = current ?? await _newNoteKey(run, record);
      final header = '${_NoteEnvelope._version}.$keyId.'.length;
      final json = jsonEncode(fields);
      for (final length in SealedEntry.lengths) {
        final padded = _padded(json, header: header, length: length);
        if (padded == null) continue;
        final sealed = _guard(
          () => Sealbox.sealNote(
            key: key,
            context: _contextOf(run.userId, entryId, keyId),
            plaintext: utf8.decode(padded),
          ),
        );
        final content = _NoteEnvelope(keyId: keyId, sealed: sealed).encode();
        // the arithmetic above is the library's: one that changed is caught here
        if (content.length != length) throw const KeyFailure('entry_length');
        return content;
      }
      throw const KeyFailure('entry_too_long');
    });
  }

  Future<List<OpenedEntry>> _openEntries(List<SealedEntry> entries) async {
    final run = _run;
    if (run == null) return [for (final _ in entries) const LockedEntry()];
    final _NoteKeys record;
    try {
      record = await _notesSerial(run, () => _NoteKeys.read(run));
    } on _Stopped {
      return [for (final _ in entries) const LockedEntry()];
    }
    return [for (final entry in entries) _openEntry(run, record, entry)];
  }

  OpenedEntry _openEntry(_Run run, _NoteKeys record, SealedEntry entry) {
    final envelope = _NoteEnvelope.decode(entry.content);
    if (envelope == null) return const RefusedEntry();
    final key = record.keys[envelope.keyId];
    if (key == null) return const LockedEntry();
    try {
      final opened = Sealbox.openNote(
        key: key,
        context: _contextOf(run.userId, entry.id, envelope.keyId),
        sealed: envelope.sealed,
      );
      return switch (_decodeMap(opened)) {
        final Map<String, dynamic> fields => ReadEntry(fields),
        _ => const RefusedEntry(),
      };
    } on SealboxException {
      return const RefusedEntry();
    }
  }
}
