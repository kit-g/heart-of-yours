import 'package:flutter_test/flutter_test.dart';
import 'package:heart_db/heart_db.dart';
import 'package:heart_models/heart_models.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'real_database.dart';

/// Against a real in-memory SQLite: what a template owes the server, and who
/// assigned it, are columns a stub cannot hold (#448).
void main() {
  late Database db;
  late LocalDatabase local;

  const userId = 'user-1';

  Template template({String id = 't1', String name = 'Push', Map? assignedBy}) {
    return Template.fromJson({
      'id': id,
      'name': name,
      'order': 0,
      'exercises': [],
      'assignedBy': ?assignedBy,
      if (assignedBy != null) 'sourceTemplateId': 'master-1',
      if (assignedBy != null) 'syncEnabled': true,
    });
  }

  setUp(() async {
    db = await openTestDatabase();
    local = await LocalDatabase.init(other: db);
  });

  tearDown(() => db.close());

  group('who assigned a template', () {
    test('an assigned template read back from the mirror is still assigned', () async {
      await local.storeTemplates(
        [
          template(assignedBy: {'id': 'coach-1', 'username': 'Muffin', 'avatar': 'https://example.com/m.png'}),
        ],
        userId: userId,
      );

      final [read] = (await local.getTemplates(userId)).toList();

      expect(read.isAssigned, isTrue);
      expect(read.assignedBy?.id, 'coach-1');
      expect(read.assignedBy?.name, 'Muffin');
      expect(read.assignedBy?.avatar, 'https://example.com/m.png');
      expect(read.sourceTemplateId, 'master-1');
      expect(read.syncEnabled, isTrue);
    });

    test("the owner's own template reads as nobody's", () async {
      await local.storeTemplates([template()], userId: userId);

      final [read] = (await local.getTemplates(userId)).toList();

      expect(read.isAssigned, isFalse);
      expect(read.sourceTemplateId, isNull);
      expect(read.syncEnabled, isNull);
    });

    test('an edit on the device leaves who assigned it', () async {
      await local.storeTemplates(
        [
          template(assignedBy: {'id': 'coach-1', 'username': 'Muffin'}),
        ],
        userId: userId,
      );

      await local.updateTemplate(template(name: 'Push, heavier'));

      final [read] = (await local.getTemplates(userId)).toList();
      expect(read.name, 'Push, heavier');
      expect(read.assignedBy?.id, 'coach-1');
    });
  });

  // An exercise's note had no place in the mirror: a template read back from
  // it had lost them, and a change to one could not be told from no change.
  group("an exercise's note", () {
    Template noted(String? note) {
      return Template.fromJson({
        'id': 't1',
        'name': 'Push',
        'order': 0,
        'exercises': [
          {
            'id': 't1-0',
            'exercise': {'id': 'ex-bench', 'name': 'Bench Press', 'category': 'Barbell', 'target': 'Chest'},
            'note': ?note,
            'rest': 90,
            'sets': [
              {'id': 't1-0-0', 'reps': 5, 'weight': 60.0},
            ],
          },
        ],
      });
    }

    test('is read back with the template', () async {
      await local.storeTemplates([noted('Elbows in')], userId: userId);

      final [read] = (await local.getTemplates(userId)).toList();

      expect(read.single.note, 'Elbows in');
      expect(read.single.rest, 90);
    });

    test('follows an edit on the device, and goes when it is cleared', () async {
      await local.storeTemplates([noted('Elbows in')], userId: userId);

      await local.updateTemplate(noted('Elbows out'));
      expect((await local.getTemplates(userId)).single.single.note, 'Elbows out');

      await local.updateTemplate(noted(null));
      expect((await local.getTemplates(userId)).single.single.note, isNull);
    });
  });

  group('a change the server has not had', () {
    test('no template owes anything until one is marked', () async {
      await local.storeTemplates([template()], userId: userId);

      expect(await local.getPendingTemplates(userId), isEmpty);
    });

    test('a marked template comes back with the copy its change started from', () async {
      await local.storeTemplates([template(), template(id: 't2', name: 'Pull')], userId: userId);

      await local.markTemplatePending('t1', template());

      final pending = await local.getPendingTemplates(userId);
      expect(pending.keys, ['t1']);
      expect(pending['t1']?.name, 'Push');
    });

    test('a second change keeps the first base: the server never saw what came between', () async {
      await local.storeTemplates([template()], userId: userId);

      await local.markTemplatePending('t1', template());
      await local.markTemplatePending('t1', template(name: 'Push, edited once'));

      expect((await local.getPendingTemplates(userId))['t1']?.name, 'Push');
    });

    test('an edit on the device keeps the mark', () async {
      await local.storeTemplates([template()], userId: userId);
      await local.markTemplatePending('t1', template());

      await local.updateTemplate(template(name: 'Push, edited'));

      expect((await local.getPendingTemplates(userId)).keys, ['t1']);
    });

    test('a store of the row keeps the mark: not every store is the server\'s copy', () async {
      await local.storeTemplates([template(), template(id: 't2', name: 'Pull')], userId: userId);
      await local.markTemplatePending('t1', template());

      await local.storeTemplates(
        [template(name: 'Push, filed in a program'), template(id: 't2', name: 'Pull, again')],
        userId: userId,
      );

      final pending = await local.getPendingTemplates(userId);
      expect(pending.keys, ['t1']);
      expect(pending['t1']?.name, 'Push');
    });

    test('clearing lets it go', () async {
      await local.storeTemplates([template()], userId: userId);
      await local.markTemplatePending('t1', template());

      await local.clearTemplatePending('t1');

      expect(await local.getPendingTemplates(userId), isEmpty);
    });

    test('a base that cannot be read is still owed, as null', () async {
      await local.storeTemplates([template()], userId: userId);
      await db.update('templates', {'pending_base': 'not json'}, where: 'id = ?', whereArgs: ['t1']);

      expect(await local.getPendingTemplates(userId), {'t1': null});
    });

    test("another account's marks stay its own", () async {
      await local.storeTemplates([template()], userId: 'user-2');
      await local.markTemplatePending('t1', template());

      expect(await local.getPendingTemplates(userId), isEmpty);
    });
  });
}
