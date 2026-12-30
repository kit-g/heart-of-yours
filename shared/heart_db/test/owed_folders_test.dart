import 'package:flutter_test/flutter_test.dart';
import 'package:heart_db/heart_db.dart';
import 'package:heart_models/heart_models.dart';

import 'real_database.dart';

/// What folders, filings and pins made on the device owe the account until
/// the server has them (heart-of-yours#917).
void main() {
  late LocalDatabase local;

  setUp(() async {
    final db = await openTestDatabase();
    addTearDown(db.close);
    local = await LocalDatabase.init(other: db);
  });

  Template template(String id, {TemplateFolder? folder}) {
    return Template.empty(id: id, order: 0).copyWith(folder: folder)..name = id;
  }

  test("a folder made here is listed and owed, and the server's list leaves it alone until it is settled", () async {
    final mine = TemplateFolder(id: 'f-mine', name: 'Push');
    await local.oweTemplateFolder(mine, userId: 'u1', owed: .created);

    await local.storeTemplateFolders([TemplateFolder(id: 'f-theirs', name: 'Legs')], userId: 'u1');

    expect((await local.getTemplateFolders('u1')).map((each) => each.id), containsAll(['f-mine', 'f-theirs']));
    expect(
      [for (final (folder, owed) in await local.getOwedTemplateFolders('u1')) (folder.id, owed)],
      [
        ('f-mine', OwedFolderChange.created),
      ],
    );

    await local.settleTemplateFolder('f-mine', userId: 'u1');
    expect(await local.getOwedTemplateFolders('u1'), isEmpty);
    expect((await local.getTemplateFolders('u1')).map((each) => each.id), contains('f-mine'));
  });

  test('a folder deleted here is out of every read, its templates unfiled, and gone once settled', () async {
    final folder = TemplateFolder(id: 'f1', name: 'Push');
    await local.storeTemplateFolder(folder, userId: 'u1');
    await local.storeTemplates([template('t1', folder: folder)], userId: 'u1');

    await local.oweTemplateFolder(folder, userId: 'u1', owed: .deleted);

    expect(await local.getTemplateFolders('u1'), isEmpty);
    expect((await local.getTemplates('u1')).single.folderId, isNull);
    expect((await local.getOwedTemplateFolders('u1')).single.$2, OwedFolderChange.deleted);

    await local.settleTemplateFolder('f1', userId: 'u1');
    expect(await local.getOwedTemplateFolders('u1'), isEmpty);
    await local.storeTemplateFolders([], userId: 'u1');
    expect(await local.getTemplateFolders('u1'), isEmpty);
  });

  test('a filing made here is owed through a store of the template, and settles', () async {
    final folder = TemplateFolder(id: 'f1', name: 'Push');
    await local.storeTemplateFolder(folder, userId: 'u1');
    await local.storeTemplates([template('t1')], userId: 'u1');

    await local.oweTemplateFiling('t1', folderId: 'f1');
    await local.storeTemplates([template('t1', folder: folder)], userId: 'u1');

    expect(await local.getOwedTemplateFilings('u1'), {'t1': 'f1'});
    await local.settleTemplateFiling('t1');
    expect(await local.getOwedTemplateFilings('u1'), isEmpty);
  });

  test("a folder the account already had by its name takes the templates filed in the device's", () async {
    final mine = TemplateFolder(id: 'f-mine', name: 'Push');
    await local.oweTemplateFolder(mine, userId: 'u1', owed: .created);
    await local.storeTemplates([template('t1', folder: mine)], userId: 'u1');

    await local.adoptTemplateFolder(
      'f-mine',
      TemplateFolder(id: 'f-theirs', name: 'Push'),
      userId: 'u1',
    );

    expect((await local.getTemplateFolders('u1')).map((each) => each.id), ['f-theirs']);
    expect((await local.getTemplates('u1')).single.folderId, 'f-theirs');
    expect(await local.getOwedTemplateFilings('u1'), {'t1': 'f-theirs'});
    expect(await local.getOwedTemplateFolders('u1'), isEmpty);
  });

  test('a pin changed here is owed, a pin taken off too, and each settles', () async {
    final bench = Exercise(name: 'Bench', category: .barbell, target: .chest, isMine: true);
    await local.storeExercises([bench], userId: 'u1');

    await local.setExerciseNote(bench.id, 'u1', 'Pause', owed: true);
    expect(await local.getOwedExerciseNotes('u1'), {bench.id: 'Pause'});
    await local.setExerciseNote(bench.id, 'u1', null, owed: true);
    expect(await local.getOwedExerciseNotes('u1'), {bench.id: null});

    await local.settleExerciseNote(bench.id, 'u1');
    expect(await local.getOwedExerciseNotes('u1'), isEmpty);
    await local.setExerciseNote(bench.id, 'u1', 'Sent');
    expect(await local.getOwedExerciseNotes('u1'), isEmpty);
  });

  test("a template stored with its folder's older copy leaves the folder's owed rename and deletion alone", () async {
    final folder = TemplateFolder(id: 'f1', name: 'Push');
    await local.storeTemplateFolder(folder, userId: 'u1');
    await local.oweTemplateFolder(
      folder.copyWith(name: 'Legs'),
      userId: 'u1',
      owed: .edited,
    );

    await local.storeTemplates([template('t1', folder: folder)], userId: 'u1');

    expect((await local.getTemplateFolders('u1')).single.name, 'Legs');
    expect((await local.getOwedTemplateFolders('u1')).single.$2, OwedFolderChange.edited);

    await local.oweTemplateFolder(folder, userId: 'u1', owed: .deleted);
    await local.storeTemplates([template('t2', folder: folder)], userId: 'u1');
    expect(await local.getTemplateFolders('u1'), isEmpty, reason: 'a folder deleted here stays gone');
  });

  test("a server copy stored over a template with an owed move keeps the device's folder (r2 #3)", () async {
    final folder = TemplateFolder(id: 'f1', name: 'Push');
    await local.storeTemplateFolder(folder, userId: 'u1');
    await local.storeTemplates([template('t1')], userId: 'u1');
    await local.oweTemplateFiling('t1', folderId: 'f1');

    // the server's copy, from before the move
    await local.storeTemplates([template('t1')], userId: 'u1');

    expect((await local.getTemplates('u1')).single.folderId, 'f1');
    expect(await local.getOwedTemplateFilings('u1'), {'t1': 'f1'});
  });
}
