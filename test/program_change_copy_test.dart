import 'dart:ui' show Locale;

import 'package:flutter_test/flutter_test.dart';
import 'package:heart/presentation/widgets/shared_program.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart';

void main() {
  late L l;

  setUpAll(() async => l = await L.delegate.load(const Locale('en')));

  final base = <String, dynamic>{
    'id': 'p1',
    'name': 'Split',
    'perWeek': 3,
    'rules': <String, dynamic>{},
    'archived': false,
    'sessions': ['s1'],
    'revision': 1,
  };

  String told(Map<String, dynamic> after) {
    final change = ProgramChange(
      id: 'c1',
      programId: 'p1',
      kind: 'edit',
      revision: 2,
      before: base,
      after: {...base, 'revision': 2, ...after},
      at: DateTime.utc(2026, 11, 28),
    );
    return describeProgramChange(l, change, who: 'Dana');
  }

  test('one kind of thing changed is named', () {
    expect(told({'name': 'Strength'}), 'Dana renamed the program to Strength');
    expect(told({'note': 'Easy on the knees'}), "Dana changed the program's note");
    expect(
      told({
        'perWeek': 4,
        'days': [1, 3],
      }),
      "Dana changed the program's days",
    );
    expect(
      told({
        'weeks': 8,
        'deload': {'when': 'everyN'},
      }),
      'Dana changed how the program grows',
    );
    expect(told({'constraint': 'lower_back'}), 'Dana changed what the program goes easy on');
  });

  test('a line of a dated history is in the past in Russian, and takes "you" in Spanish and French', () async {
    final ru = await L.delegate.load(const Locale('ru'));
    final es = await L.delegate.load(const Locale('es'));
    final fr = await L.delegate.load(const Locale('fr'));
    expect(ru.coachingCopyRenamedProgram('Вы', 'Сила'), 'Вы: программа переименована в «Сила»');
    expect(es.coachingCopyChangedNote('Tú'), 'Tú: se cambió la nota del programa');
    expect(fr.coachingCopyChangedNote('Vous'), 'Vous : note du programme modifiée');
  });

  test('several, or one this build cannot name, are its details', () {
    expect(told({'name': 'Strength', 'note': 'New'}), "Dana changed the program's details");
    expect(told({'archived': true}), "Dana changed the program's details");
    expect(told({'later': 1}), "Dana changed the program's details");
    // only the bookkeeping moved
    expect(
      told({
        'sessions': ['s1', 's2'],
      }),
      "Dana changed the program's details",
    );
  });
}
