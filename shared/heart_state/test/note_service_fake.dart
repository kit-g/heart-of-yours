import 'dart:async';

import 'package:heart_state/heart_state.dart';

class NoteStore implements ExerciseNoteService {
  final values = <String, String>{};
  final sent = <(String, String?)>[];
  bool fails = false;

  /// What the next sends throw, an answer of the server's (#917).
  Object? failure;

  /// Sends that never answer (#917).
  bool hangs = false;

  /// The mirror's own write failing (#917).
  bool settleFails = false;

  /// The pins' read failing (#917).
  bool readFails = false;

  @override
  Future<Map<String, String>> read(String userId) async {
    if (readFails) throw StateError('unreadable');
    return Map.of(values);
  }

  /// The pins owed to the account, by exercise (#917).
  final owing = <String, String?>{};

  /// Holds the next store open, its row written, until it completes (#917).
  Completer<void>? storeGate;

  /// The mirror's write of a pin failing (#917).
  bool storeFails = false;

  @override
  Future<void> store(String exerciseId, String userId, String? note, {bool pending = false, bool owed = false}) async {
    if (storeFails) throw StateError('locked');
    if (owed) {
      owing[exerciseId] = note;
    } else {
      // stored as the account's: nothing of it owed
      owing.remove(exerciseId);
    }
    if (storeGate case final held?) {
      storeGate = null;
      await held.future;
    }
    switch (note) {
      case String text:
        values[exerciseId] = text;
      case null:
        values.remove(exerciseId);
    }
  }

  /// Holds the next send open until it completes (#917).
  Completer<void>? gate;

  /// Every send asked of it, answered or not.
  int tried = 0;

  @override
  Future<void> sync(String exerciseId, String? note) async {
    tried++;
    // no answer: offline, as the network failing reads
    if (fails) throw Exception('offline');
    if (failure case final Object error) throw error;
    if (hangs) await Completer<void>().future;
    if (gate case final held?) {
      gate = null;
      await held.future;
    }
    sent.add((exerciseId, note));
  }

  @override
  Future<Map<String, String?>> owed(String userId) async {
    if (owedFails) throw StateError('unreadable');
    return Map.of(owing);
  }

  /// The owed pins' read failing (#917).
  bool owedFails = false;

  @override
  Future<void> settle(String exerciseId, String userId) async {
    if (settleFails) throw StateError('locked');
    owing.remove(exerciseId);
  }
}
