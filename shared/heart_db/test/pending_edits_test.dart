import 'package:flutter_test/flutter_test.dart';
import 'package:heart_db/heart_db.dart';
import 'package:heart_models/heart_models.dart';

import 'real_database.dart';

void main() {
  Exercise own(String name) {
    return Exercise(name: name, category: .barbell, target: .chest, isMine: true);
  }

  test('an unsent edit is marked, survives the row being stored again, and clears (#616)', () async {
    final db = await openTestDatabase();
    addTearDown(db.close);
    final local = await LocalDatabase.init(other: db);
    final (mine, other) = (own('Landmine press'), own('Sled push'));
    await local.storeExercises([mine, other], userId: 'u1');
    expect(await local.getPendingExerciseEdits('u1'), isEmpty);

    await local.setExerciseEditPending(mine.id, 'u1', .edited);
    expect(await local.getPendingExerciseEdits('u1'), {mine.id: OwedExercise.edited});
    await local.setExerciseEditPending(mine.id, 'u1', .renamed);
    expect(await local.getPendingExerciseEdits('u1'), {mine.id: OwedExercise.renamed});
    await local.setExerciseEditPending(other.id, 'u1', .created);
    expect((await local.getPendingExerciseEdits('u1'))[other.id], OwedExercise.created, reason: 'made offline (#917)');
    await local.setExerciseEditPending(other.id, 'u1', null);

    // the store writes the model's keys only, so the mark stays through it
    await local.storeExercises([mine.copyWith(target: .back)], userId: 'u1');
    final reopened = await LocalDatabase.init(other: db);
    expect(await reopened.getPendingExerciseEdits('u1'), {mine.id: OwedExercise.renamed});
    final (_, stored) = await reopened.getExercises(userId: 'u1');
    expect(stored.firstWhere((each) => each.id == mine.id).target, Target.back);

    await reopened.setExerciseEditPending(mine.id, 'u1', null);
    expect(await reopened.getPendingExerciseEdits('u1'), isEmpty);
  });

  test('a renamed exercise is read under its new name by the workouts and templates holding it (#616)', () async {
    final db = await openTestDatabase();
    addTearDown(db.close);
    final local = await LocalDatabase.init(other: db);
    final mine = own('Landmine press');
    await local.storeExercises([mine], userId: 'u1');
    final done = Workout(name: 'Done')..add(mine);
    done.first.first.isCompleted = true;
    await local.startWorkout(done, 'u1');
    done.finish(DateTime.now());
    await local.finishWorkout(done, 'u1');
    final active = Workout(name: 'Now')..add(mine);
    await local.startWorkout(active, 'u1');
    final template = Template.empty(id: 'template-1', order: 0)
      ..name = 'Push'
      ..add(mine);
    await local.storeTemplates([template], userId: 'u1');

    final renamed = Exercise.fromJson({...mine.toMap(), 'name': 'Half-kneeling press'});
    await local.storeExercises([renamed], userId: 'u1');

    expect((await local.getWorkout('u1', done.id))!.single.exercise.name, 'Half-kneeling press');
    expect((await local.getActiveWorkout('u1'))!.single.exercise.name, 'Half-kneeling press');
    expect((await local.getTemplates('u1')).single.single.exercise.name, 'Half-kneeling press');
  });

  test("another account's exercise is never marked", () async {
    final db = await openTestDatabase();
    addTearDown(db.close);
    final local = await LocalDatabase.init(other: db);
    final mine = own('Landmine press');
    await local.storeExercises([mine], userId: 'u1');
    await local.setExerciseEditPending(mine.id, 'u2', .edited);
    expect(await local.getPendingExerciseEdits('u1'), isEmpty);
    expect(await local.getPendingExerciseEdits('u2'), isEmpty);
  });

  test('a pin changed here is owed, a pin taken off too, and each settles', () async {
    final db = await openTestDatabase();
    addTearDown(db.close);
    final local = await LocalDatabase.init(other: db);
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

  test('a unit owed is kept across a reopen, and settles (#917)', () async {
    final db = await openTestDatabase();
    addTearDown(db.close);
    final local = await LocalDatabase.init(other: db);
    final mine = own('Landmine press');
    await local.storeExercises([mine], userId: 'u1');
    await local.setExerciseUnit(exerciseName: mine.id, userId: 'u1', unit: .imperial);

    await local.setExerciseUnitOwed(mine.id, 'u1', owed: true);
    final reopened = await LocalDatabase.init(other: db);
    expect(await reopened.getOwedExerciseUnits('u1'), {mine.id});
    expect(await reopened.getOwedExerciseUnits('u2'), isEmpty);
    expect(await reopened.getExerciseUnits('u1'), {mine.id: MeasurementUnit.imperial});

    await reopened.setExerciseUnitOwed(mine.id, 'u1', owed: false);
    expect(await reopened.getOwedExerciseUnits('u1'), isEmpty);
  });

  test('an exercise made here is kept with its mark in one write, and its numbering read back (#917)', () async {
    final db = await openTestDatabase();
    addTearDown(db.close);
    final local = await LocalDatabase.init(other: db);
    final mine = own('Landmine press');

    await local.storeMadeExercise(mine, 'u1');
    expect(await local.getPendingExerciseEdits('u1'), {mine.id: OwedExercise.created});
    final (_, stored) = await local.getExercises(userId: 'u1');
    expect(stored.where((each) => each.id == mine.id), hasLength(1));

    await local.setExerciseNumberedFrom(mine.id, 'u1', 'Landmine press');
    final reopened = await LocalDatabase.init(other: db);
    expect(await reopened.getNumberedExercises('u1'), {mine.id: 'Landmine press'});
    await reopened.setExerciseNumberedFrom(mine.id, 'u1', null);
    expect(await reopened.getNumberedExercises('u1'), isEmpty);
  });

  test('a numbered exercise is kept with the name it was numbered from in one write (#917)', () async {
    final db = await openTestDatabase();
    addTearDown(db.close);
    final local = await LocalDatabase.init(other: db);
    final mine = own('Landmine press');
    await local.storeMadeExercise(mine, 'u1');

    await local.storeNumberedExercise(
      Exercise.fromJson({...mine.toMap(), 'name': 'Landmine press (2)'}),
      'u1',
      'Landmine press',
    );

    final (_, stored) = await local.getExercises(userId: 'u1');
    expect(stored.singleWhere((each) => each.id == mine.id).name, 'Landmine press (2)');
    expect(await local.getNumberedExercises('u1'), {mine.id: 'Landmine press'});
    expect(await local.getPendingExerciseEdits('u1'), {mine.id: OwedExercise.created}, reason: 'its mark kept');
  });
}
