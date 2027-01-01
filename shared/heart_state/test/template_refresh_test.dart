import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/src/remote.dart';
import 'package:heart_state/src/templates.dart';

import 'test_utils.dart';

/// Templates made or replaced elsewhere, by an assistant or another device,
/// read again without a relaunch, and what happens to a change this device
/// still owed the server when they are (#448).
///
/// Hand-made fakes, not the file-wide mocks: the mirror has to remember what
/// it was given for the base of a change to mean anything.
void main() {
  const uid = 'u1';

  late _Mirror mirror;
  late _Server server;
  late _Folders folders;
  late _Pending pending;
  late List<Object> errors;

  Templates build({RemoteAccess? remote, bool keepsPending = true, int? maxTemplates}) {
    return Templates(
      maxTemplates: maxTemplates,
      service: mirror,
      remoteService: server,
      configService: _NoSamples(),
      folderService: _LocalFolders(folders),
      remoteFolderService: _RemoteFolders(folders),
      filingService: server,
      pending: keepsPending ? pending : null,
      remote: remote,
      onError: (error, {stacktrace}) => errors.add(error as Object),
    )..keptName = (name) => 'Your changes: $name';
  }

  /// A signed-in launch whose server holds [onServer].
  Future<Templates> launched(List<Template> onServer, {bool keepsPending = true, int? maxTemplates}) async {
    server.rows
      ..clear()
      ..addAll({for (final each in onServer) each.id: each});
    final templates = build(keepsPending: keepsPending, maxTemplates: maxTemplates)..userId = uid;
    await templates.init();
    return templates;
  }

  /// The user changes [id]'s name to [name] in the editor and saves.
  Future<void> rename(Templates templates, String id, String name) async {
    templates.editable = templates.lookup(id)!..name = name;
    await templates.saveEditable();
  }

  setUp(() {
    mirror = _Mirror();
    server = _Server();
    folders = _Folders();
    pending = _Pending(mirror);
    errors = [];
  });

  group('refresh', () {
    test('a template made elsewhere shows without a relaunch, and reaches the mirror', () async {
      final templates = await launched([_template('t1', 'Push')]);
      final probe = ListenerProbe()..attach(templates);
      server.rows['t2'] = _template('t2', 'From the assistant', order: 1);

      await templates.refresh();

      expect(templates.map((each) => each.name), ['Push', 'From the assistant']);
      expect(probe.notifications, greaterThan(0));
      expect(mirror.rows.keys, containsAll(['t1', 't2']));
    });

    test('a template replaced elsewhere reads as the server has it', () async {
      final templates = await launched([_template('t1', 'Push')]);
      server.rows['t1'] = _template('t1', 'Push, by the assistant');

      await templates.refresh();

      expect(templates.lookup('t1')?.name, 'Push, by the assistant');
      expect(mirror.rows['t1']?.name, 'Push, by the assistant');
      expect(templates, hasLength(1));
    });

    test('a folder made elsewhere shows, and one removed there goes', () async {
      folders.onServer.add(fldr(id: 'f1', name: 'Old'));
      final templates = await launched([]);
      expect(templates.folders.map((each) => each.name), ['Old']);

      folders.onServer
        ..clear()
        ..add(fldr(id: 'f2', name: 'From the assistant'));
      await templates.refresh();

      expect(templates.folders.map((each) => each.name), ['From the assistant']);
      expect(folders.mirrored.map((each) => each.id), ['f2']);
    });

    test('an assigned template is still assigned after it was replaced', () async {
      const coach = {'id': 'coach-1', 'username': 'Muffin'};
      final templates = await launched([_template('t1', 'Push', assignedBy: coach)]);
      server.rows['t1'] = _template('t1', 'Push, by the assistant', assignedBy: coach);

      await templates.refresh();

      final replaced = templates.lookup('t1')!;
      expect(replaced.name, 'Push, by the assistant');
      expect(replaced.isAssigned, isTrue);
      expect(replaced.assignedBy?.id, 'coach-1');
      expect(mirror.rows['t1']?.isAssigned, isTrue);
    });

    test('reads nothing for an anonymous session', () async {
      final templates = build(remote: RemoteAccess(allowed: false))..userId = uid;
      await templates.init();
      server.reads = 0;

      await templates.refresh();

      expect(server.reads, 0);
    });

    test('reads nothing before the launch has read the device', () async {
      final templates = build()..userId = uid;

      await templates.refresh();

      expect(server.reads, 0);
    });

    test('a second asker joins the read in flight', () async {
      final templates = await launched([_template('t1', 'Push')]);
      server.reads = 0;
      final gate = Completer<void>();
      server.gate = gate.future;

      final first = templates.refresh();
      final second = templates.refresh();
      gate.complete();
      await (first, second).wait;

      expect(server.reads, 1);
    });

    test('a read that fails is reported and leaves what is held', () async {
      final templates = await launched([_template('t1', 'Push')]);
      server.down = true;

      await templates.refresh();

      expect(templates.lookup('t1')?.name, 'Push');
      expect(errors, isNotEmpty);
    });

    test("the last session's read does not stand in for the next one's", () async {
      final templates = await launched([_template('t1', 'Push')]);
      final gate = Completer<void>();
      server.gate = gate.future;
      final stale = templates.refresh();

      templates.onSignOut();
      // the fake mirror holds one account's rows
      mirror.rows.clear();
      templates.userId = 'u2';
      server.rows
        ..clear()
        ..['n1'] = _template('n1', 'Theirs');
      final launch = templates.init();
      gate.complete();
      await (stale, launch).wait;

      expect(templates.map((each) => each.name), ['Theirs']);
    });
  });

  group('a change made with the server out of reach', () {
    test('stays on the device and is marked as owed, from the copy it started from', () async {
      final templates = await launched([_template('t1', 'Push')]);
      server.down = true;

      await rename(templates, 't1', 'Push, heavier');

      expect(templates.lookup('t1')?.name, 'Push, heavier');
      expect(mirror.rows['t1']?.name, 'Push, heavier');
      expect(pending.bases['t1']?.name, 'Push');
    });

    test('a second change keeps the first base', () async {
      final templates = await launched([_template('t1', 'Push')]);
      server.down = true;

      await rename(templates, 't1', 'Push, heavier');
      await rename(templates, 't1', 'Push, heavier still');

      expect(pending.bases['t1']?.name, 'Push');
    });

    test('one the server refuses is owed too: the next read would take the server\'s copy over it unseen', () async {
      final templates = await launched([_template('t1', 'Push')]);
      server.refusal = refusedAs({'code': 'invalid'});

      await rename(templates, 't1', 'Push, heavier');

      expect(pending.bases['t1']?.name, 'Push');
    });

    test('one the server no longer has is not owed: there is nothing there to change', () async {
      final templates = await launched([_template('t1', 'Push')]);
      server.refusal = refusedAs({'code': 'not_found'});

      await rename(templates, 't1', 'Push, heavier');

      expect(pending.bases, isEmpty);
    });

    test('a template the server never had is not marked: there is nothing it started from', () async {
      final templates = await launched([]);
      server.down = true;

      await templates.duplicate(
        tmpl(id: 's1', name: 'Sample'),
        name: 'Mine',
      );

      expect(pending.bases, isEmpty);
    });

    test('an anonymous session marks nothing: its whole store goes up with the account', () async {
      mirror.rows['t1'] = _template('t1', 'Push');
      final templates = build(remote: RemoteAccess(allowed: false))..userId = uid;
      await templates.init();

      await rename(templates, 't1', 'Push, heavier');

      expect(pending.bases, isEmpty);
    });

    test("a change edited in place, the mirror's copy unread, is owed all the same: never dropped (#917)", () async {
      final templates = await launched([_template('t1', 'Push')]);
      server.down = true;
      mirror.readFails = true;

      await rename(templates, 't1', 'Push, heavier');

      expect(pending.bases.keys, contains('t1'));
    });

    test("closed for now, the mirror's copy unread, a change is owed from the copy held before it (#917)", () async {
      final access = RemoteAccess();
      server.rows['t1'] = _template('t1', 'Push');
      final templates = build(remote: access)..userId = uid;
      await templates.init();
      access.replaying = true;
      mirror.readFails = true;

      // edited on a copy, as the editor does, not on the one held
      final copy = Template.fromJson(templates.lookup('t1')!.toMap())..name = 'Push, heavier';
      templates.editable = copy;
      await templates.saveEditable();

      expect(pending.bases['t1']?.name, 'Push', reason: 'owed from what it started from, never from itself');
    });

    test('an account whose server is closed for now owes it', () async {
      final access = RemoteAccess();
      server.rows['t1'] = _template('t1', 'Push');
      final templates = build(remote: access)..userId = uid;
      await templates.init();
      access.replaying = true;

      await rename(templates, 't1', 'Push, heavier');

      expect(pending.bases['t1']?.name, 'Push');
    });

    test('is sent by the next read when nobody else touched the template', () async {
      final templates = await launched([_template('t1', 'Push')]);
      server.down = true;
      await rename(templates, 't1', 'Push, heavier');
      server.down = false;

      await templates.refresh();

      expect(server.rows['t1']?.name, 'Push, heavier');
      expect(templates.lookup('t1')?.name, 'Push, heavier');
      expect(templates, hasLength(1));
      expect(pending.bases, isEmpty);
    });

    test('is sent by the next launch too', () async {
      final first = await launched([_template('t1', 'Push')]);
      server.down = true;
      await rename(first, 't1', 'Push, heavier');
      server.down = false;

      final relaunched = build()..userId = uid;
      await relaunched.init();

      expect(server.rows['t1']?.name, 'Push, heavier');
      expect(relaunched.lookup('t1')?.name, 'Push, heavier');
      expect(pending.bases, isEmpty);
    });

    test('replaced on the server meanwhile: both are kept, the device\'s beside it under its own name', () async {
      final templates = await launched([_template('t1', 'Push')]);
      server.down = true;
      await rename(templates, 't1', 'Push, heavier');
      server.down = false;
      server.rows['t1'] = _template('t1', 'Push, by the assistant');

      await templates.refresh();

      expect(templates.lookup('t1')?.name, 'Push, by the assistant');
      final kept = templates.where((each) => each.id != 't1').single;
      expect(kept.name, 'Your changes: Push, heavier');
      // the copy went up as a template of its own
      expect(server.rows.values.map((each) => each.name), containsAll(['Push, by the assistant', kept.name]));
      expect(pending.bases, isEmpty);
    });

    test("the kept copy carries the device's exercises and sets", () async {
      final bench = ex('Bench press');
      final templates = await launched([_template('t1', 'Push')]);
      server.down = true;
      templates.editable = templates.lookup('t1')!..append(wEx(bench, sets: 3));
      await templates.saveEditable();
      server.down = false;
      server.rows['t1'] = _template('t1', 'Push, by the assistant');

      await templates.refresh();

      final kept = templates.where((each) => each.id != 't1').single;
      expect(kept.single.exercise.id, bench.id);
      expect(kept.single, hasLength(3));
      expect(templates.lookup('t1'), isEmpty);
    });

    test("the kept copy is the user's own, whoever assigned the one it was made from", () async {
      const coach = {'id': 'coach-1', 'username': 'Muffin'};
      final templates = await launched([_template('t1', 'Push', assignedBy: coach)]);
      server.down = true;
      await rename(templates, 't1', 'Push, heavier');
      server.down = false;
      server.rows['t1'] = _template('t1', 'Push, by the assistant', assignedBy: coach);

      await templates.refresh();

      expect(templates.lookup('t1')?.isAssigned, isTrue);
      expect(templates.where((each) => each.id != 't1').single.isAssigned, isFalse);
    });

    test('a copy the server will not take still stays on the device', () async {
      final templates = await launched([_template('t1', 'Push')]);
      server.down = true;
      await rename(templates, 't1', 'Push, heavier');
      server.down = false;
      server.rows['t1'] = _template('t1', 'Push, by the assistant');
      server.createRefusal = refusedAs({'code': 'limit_reached'});

      await templates.refresh();

      expect(
        templates.map((each) => each.name),
        containsAll(['Push, by the assistant', 'Your changes: Push, heavier']),
      );
      expect(mirror.rows.values.map((each) => each.name), contains('Your changes: Push, heavier'));
    });

    test('the server already has the change (only its answer was lost): nothing is copied', () async {
      final templates = await launched([_template('t1', 'Push')]);
      server.down = true;
      await rename(templates, 't1', 'Push, heavier');
      server.down = false;
      server.rows['t1'] = _template('t1', 'Push, heavier');

      await templates.refresh();

      expect(templates.map((each) => each.name), ['Push, heavier']);
      expect(server.writes, 0);
      expect(pending.bases, isEmpty);
    });

    test('with a base that cannot be read, both are kept', () async {
      final templates = await launched([_template('t1', 'Push')]);
      server.down = true;
      await rename(templates, 't1', 'Push, heavier');
      server.down = false;
      pending.unreadable.add('t1');

      await templates.refresh();

      expect(templates.map((each) => each.name), containsAll(['Push', 'Your changes: Push, heavier']));
    });

    test('waits as it is until the app has said what to call the copy', () async {
      final templates = await launched([_template('t1', 'Push')]);
      server.down = true;
      await rename(templates, 't1', 'Push, heavier');
      server.down = false;
      server.rows['t1'] = _template('t1', 'Push, by the assistant');
      templates.keptName = null;

      await templates.refresh();

      expect(templates.map((each) => each.name), ['Push, heavier']);
      expect(pending.bases.keys, ['t1']);

      templates.keptName = (name) => 'Your changes: $name';
      await templates.refresh();

      expect(
        templates.map((each) => each.name),
        containsAll(['Push, by the assistant', 'Your changes: Push, heavier']),
      );
    });

    test('still out of reach at the next read: nothing changes, and it is still owed', () async {
      final templates = await launched([_template('t1', 'Push')]);
      server.down = true;
      await rename(templates, 't1', 'Push, heavier');

      await templates.refresh();

      expect(templates.lookup('t1')?.name, 'Push, heavier');
      expect(pending.bases['t1']?.name, 'Push');
    });

    test('the other templates are read as usual beside one that is owed', () async {
      final templates = await launched([_template('t1', 'Push'), _template('t2', 'Pull', order: 1)]);
      server.down = true;
      await rename(templates, 't1', 'Push, heavier');
      server.down = false;
      server.rows['t2'] = _template('t2', 'Pull, by the assistant', order: 1);

      await templates.refresh();

      expect(templates.lookup('t1')?.name, 'Push, heavier');
      expect(templates.lookup('t2')?.name, 'Pull, by the assistant');
    });

    test("a session of a coach's copy replaced meanwhile waits to be chosen, by that rule", () async {
      final shared = _Shared();
      final templates = await launched([_template('t1', 'Day A', programId: 'p1')]);
      templates.shared = shared;
      server.down = true;
      await rename(templates, 't1', 'Day A (mine)');
      server.down = false;
      server.rows['t1'] = _template('t1', 'Day A (coach)', programId: 'p1');

      await templates.refresh();

      expect(shared.lost.single.name, 'Day A (mine)');
      expect(templates.map((each) => each.name), ['Day A (coach)']);
    });

    test('the kept copy is the whole template: plans, notes, and nothing of where it came from', () async {
      final bench = ex('Bench press');
      final planned = wEx(bench, sets: 2)
        ..rest = 90
        ..note = 'Elbows in';
      final templates = await launched([_template('t1', 'Push', programId: 'p1', note: 'Big lifts')]);
      server.down = true;
      templates.editable = templates.lookup('t1')!..append(planned);
      await templates.saveEditable();
      server.down = false;
      server.rows['t1'] = _template('t1', 'Push, by the assistant', programId: 'p1');

      await templates.refresh();

      final kept = templates.where((each) => each.id != 't1').single;
      expect(kept.note, 'Big lifts');
      expect(kept.single.rest, 90);
      expect(kept.single.note, 'Elbows in');
      expect(kept.single, hasLength(2));
      expect(kept.programId, isNull);
      // under ids of its own, so the server takes it as a new template
      expect(kept.single.id, isNot(planned.id));
      expect(kept.single.map((set) => set.id), isNot(containsAll(planned.map((set) => set.id))));
    });

    test('a read cut short after the copy was made makes no second copy', () async {
      final templates = await launched([_template('t1', 'Push')]);
      server.down = true;
      await rename(templates, 't1', 'Push, heavier');
      server.down = false;
      server.rows['t1'] = _template('t1', 'Push, by the assistant');
      // the copy reaches the device and not the server
      server.createDown = true;

      await templates.refresh();
      // the original owes nothing more; the copy is owed, the server not having it
      expect(pending.bases.keys, isNot(contains('t1')));
      expect(pending.bases, hasLength(1));
      server.createDown = false;
      final relaunched = build()..userId = uid;
      await relaunched.init();

      expect(relaunched.where((each) => each.name == 'Your changes: Push, heavier'), hasLength(1));
      expect(relaunched.lookup('t1')?.name, 'Push, by the assistant');
    });

    test('a change the server refuses when it is sent is kept as a copy, and not sent again', () async {
      final templates = await launched([_template('t1', 'Push')]);
      server.down = true;
      await rename(templates, 't1', 'Push, heavier');
      server.down = false;
      server.refusal = refusedAs({'code': 'invalid'});

      await templates.refresh();

      expect(templates.lookup('t1')?.name, 'Push');
      expect(templates.map((each) => each.name), contains('Your changes: Push, heavier'));
      expect(pending.bases, isEmpty);

      final edits = server.editAttempts;
      await templates.refresh();
      expect(server.editAttempts, edits);
    });

    test('a pull of named sessions settles what one of them owes first', () async {
      final shared = _Shared();
      final templates = await launched([_template('t1', 'Day A', programId: 'p1')]);
      templates.shared = shared;
      server.down = true;
      await rename(templates, 't1', 'Day A (mine)');
      server.down = false;
      server.rows['t1'] = _template('t1', 'Day A (coach)', programId: 'p1');

      await templates.pull(['t1']);

      expect(shared.lost.single.name, 'Day A (mine)');
      expect(templates.lookup('t1')?.name, 'Day A (coach)');
      expect(pending.bases, isEmpty);
    });

    test('a store of the row from elsewhere does not let go of what it owes', () async {
      final templates = await launched([_template('t1', 'Push')]);
      server.down = true;
      await rename(templates, 't1', 'Push, heavier');

      // as a program does when it files its sessions
      await mirror.storeTemplates([templates.lookup('t1')!], userId: uid);

      expect(pending.bases['t1']?.name, 'Push');
    });
  });

  group('a read that lands on something done meanwhile', () {
    test('a template deleted while the read was on its way stays deleted', () async {
      final templates = await launched([_template('t1', 'Push'), _template('t2', 'Pull', order: 1)]);
      final gate = Completer<void>();
      server.gate = gate.future;

      final read = templates.refresh();
      await templates.delete(templates.lookup('t2')!);
      gate.complete();
      await read;

      expect(templates.map((each) => each.name), ['Push']);
      expect(mirror.rows.keys, ['t1']);
    });

    test('a template saved while the read was on its way keeps what was saved', () async {
      final templates = await launched([_template('t1', 'Push')]);
      final gate = Completer<void>();
      server.gate = gate.future;
      server.snapshotAtRead = true;

      final read = templates.refresh();
      await rename(templates, 't1', 'Push, heavier');
      gate.complete();
      await read;

      expect(templates.lookup('t1')?.name, 'Push, heavier');
      expect(mirror.rows['t1']?.name, 'Push, heavier');
    });

    test('the template open in the editor keeps the copy the editor is changing', () async {
      final templates = await launched([_template('t1', 'Push')]);
      final editing = templates.editable = templates.lookup('t1')!;
      server.rows['t1'] = _template('t1', 'Push, by the assistant');

      await templates.refresh();

      expect(identical(templates.lookup('t1'), editing), isTrue);

      // and a save that cannot reach the server shows, and is owed
      editing.name = 'Push, heavier';
      server.down = true;
      await templates.saveEditable();
      expect(templates.lookup('t1')?.name, 'Push, heavier');
      expect(pending.bases.keys, ['t1']);
    });

    test('a save replaces the copy held, whichever object that is', () async {
      final templates = await launched([_template('t1', 'Push')]);
      final editing = _template('t1', 'Push, heavier');
      server.down = true;

      templates.editable = editing;
      await templates.saveEditable();

      expect(identical(templates.lookup('t1'), editing), isTrue);
      expect(templates, hasLength(1));
    });

    test('a session filed in a program here keeps its program until the launch read', () async {
      mirror.rows['t1'] = _template('t1', 'Push', programId: 'p1');
      final templates = await launched([_template('t1', 'Push', programId: 'p1')]);
      // the server has not had the filing yet
      server.rows['t1'] = _template('t1', 'Push');

      await templates.refresh();

      expect(templates.lookup('t1')?.programId, 'p1');
    });
  });

  group('without anything keeping what is owed', () {
    test('a read takes the server\'s copy as before', () async {
      final templates = await launched([_template('t1', 'Push')], keepsPending: false);
      server.down = true;
      await rename(templates, 't1', 'Push, heavier');
      server.down = false;

      await templates.refresh();

      expect(templates.map((each) => each.name), ['Push']);
    });
  });

  // What a review of the first build found (#771).
  group('found in review', () {
    test('a refresh and a pull that overlap send what is owed once', () async {
      final templates = await launched([_template('t1', 'Push')]);
      server.down = true;
      await rename(templates, 't1', 'Push, heavier');
      server.down = false;
      server.editAttempts = 0;

      await Future.wait([
        templates.refresh(),
        templates.pull(['t1']),
      ]);

      expect(server.editAttempts, 1);
      expect(templates.map((each) => each.name), ['Push, heavier']);
      expect(pending.bases, isEmpty);
    });

    test('a kept copy whose create got no answer goes up with the next read', () async {
      final templates = await launched([_template('t1', 'Push')]);
      server.down = true;
      await rename(templates, 't1', 'Push, heavier');
      server.down = false;
      server.rows['t1'] = _template('t1', 'Push, by the assistant');
      server.createDown = true;
      await templates.refresh();
      expect(server.rows.values.map((each) => each.name), ['Push, by the assistant']);

      server.createDown = false;
      await templates.refresh();

      expect(server.rows.values.map((each) => each.name), contains('Your changes: Push, heavier'));
      expect(templates.where((each) => each.name == 'Your changes: Push, heavier'), hasLength(1));
      expect(mirror.rows.values.where((each) => each.name == 'Your changes: Push, heavier'), hasLength(1));
      expect(pending.bases, isEmpty);

      final writes = server.writes;
      await templates.refresh();
      expect(server.writes, writes, reason: 'and is not created twice');
    });

    test('a kept copy the server refuses is not asked about again', () async {
      final templates = await launched([_template('t1', 'Push')]);
      server.down = true;
      await rename(templates, 't1', 'Push, heavier');
      server.down = false;
      server.rows['t1'] = _template('t1', 'Push, by the assistant');
      server.createRefusal = refusedAs({'code': 'limit_reached'});

      await templates.refresh();

      expect(pending.bases, isEmpty);
    });

    test('signing out while the kept copy is on its way leaves the next session empty', () async {
      final templates = await launched([_template('t1', 'Push')]);
      server.down = true;
      await rename(templates, 't1', 'Push, heavier');
      server.down = false;
      server.rows['t1'] = _template('t1', 'Push, by the assistant');
      final gate = Completer<void>();
      server.createGate = gate.future;

      final reading = templates.refresh();
      await pumpEventQueue();
      templates.onSignOut();
      gate.complete();
      await reading;

      expect(templates, isEmpty);
    });

    test('the kept copy is kept over the allowance: nothing made on the device is dropped for it', () async {
      final templates = await launched([_template('t1', 'Push')], maxTemplates: 1);
      server.down = true;
      await rename(templates, 't1', 'Push, heavier');
      server.down = false;
      server.rows['t1'] = _template('t1', 'Push, by the assistant');

      await templates.refresh();

      expect(templates, hasLength(2));
      expect(templates.allowsNewTemplate, isFalse);
    });

    test('a change to an exercise\'s note alone is a change: it is sent, not taken for the server\'s', () async {
      final templates = await launched([
        _template('t1', 'Push', exercises: [wEx(ex('Bench press'))]),
      ]);
      server.down = true;
      templates.editable = templates.lookup('t1')!..first.note = 'Elbows in';
      await templates.saveEditable();
      server.down = false;

      await templates.refresh();

      expect(server.rows['t1']?.first.note, 'Elbows in');
      expect(templates.lookup('t1')?.first.note, 'Elbows in');
      expect(pending.bases, isEmpty);
    });

    test('a note the other side wrote on an exercise is a replacement, not nothing', () async {
      final bench = ex('Bench press');
      final templates = await launched([
        _template('t1', 'Push', exercises: [wEx(bench)]),
      ]);
      server.down = true;
      await rename(templates, 't1', 'Push, heavier');
      server.down = false;
      server.rows['t1'] = _template('t1', 'Push', exercises: [wEx(bench)..note = 'From the coach']);

      await templates.refresh();

      expect(templates.lookup('t1')?.first.note, 'From the coach');
      expect(templates.map((each) => each.name), contains('Your changes: Push, heavier'));
    });

    test('a change the server refused outright is not written over by the next read', () async {
      final templates = await launched([_template('t1', 'Push')]);
      server.refusal = refusedAs({'code': 'invalid'});
      await rename(templates, 't1', 'Push, heavier');

      await templates.refresh();

      expect(templates.lookup('t1')?.name, 'Push');
      expect(templates.map((each) => each.name), contains('Your changes: Push, heavier'));
      expect(pending.bases, isEmpty);
    });

    test('a share of another slot follows that slot into the kept copy', () async {
      final squat = ex('Squat');
      final top = wEx(squat);
      final backOff = wEx(squat);
      backOff.first.target = SetTarget.fromJson({'share': .9, 'of': squat.id, 'ofSlot': top.id});
      final templates = await launched([
        _template('t1', 'Legs', exercises: [top, backOff]),
      ]);
      server.down = true;
      await rename(templates, 't1', 'Legs, heavier');
      server.down = false;
      server.rows['t1'] = _template('t1', 'Legs, by the assistant');

      await templates.refresh();

      final kept = templates.where((each) => each.id != 't1').single;
      expect(kept.last.first.target?.ofSlot, kept.first.id);
      expect(kept.first.id, isNot(top.id));
    });

    test('a coach\'s change found while settling is asked about once, and nothing is sent twice', () async {
      final shared = _Shared();
      final templates = await launched([_template('t1', 'Day A', programId: 'p1')]);
      templates.shared = shared;
      server.down = true;
      await rename(templates, 't1', 'Day A (mine)');
      server.down = false;
      // the coach changed something the copy read here does not show
      server.refusal = refusedAs({'code': 'program_changed'}, status: 409);
      server.editAttempts = 0;

      await templates.refresh().timeout(const Duration(seconds: 5));

      expect(server.editAttempts, 1);
      expect(shared.lost.map((each) => each.name), ['Day A (mine)']);
      expect(templates.lookup('t1')?.name, 'Day A');
      expect(pending.bases, isEmpty);
    });

    test('a save made while the mirror is read again is not undone by that read', () async {
      final templates = await launched([_template('t1', 'Push')]);
      server.down = true;

      templates.editable = templates.lookup('t1')!..name = 'Push, heavier';
      final saving = templates.saveEditable();
      final rereading = templates.reread();
      await Future.wait([saving, rereading]);

      expect(templates.lookup('t1')?.name, 'Push, heavier');
      expect(mirror.rows['t1']?.name, 'Push, heavier');
    });

    test('renaming a folder leaves who assigned the templates in it', () async {
      final folder = fldr(id: 'f1', name: 'Old');
      folders.onServer.add(folder);
      final templates = await launched([
        _template('t1', 'Push', assignedBy: const {'id': 'coach-1', 'username': 'Muffin'}, folder: folder),
      ]);

      await templates.renameFolder(templates.folders.single, 'New');

      expect(templates.lookup('t1')?.folder?.name, 'New');
      expect(templates.lookup('t1')?.assignedBy?.name, 'Muffin');
    });

    test('coming back within the minute reads nothing again; asked for, it does', () async {
      final at = DateTime(2026, 12, 5, 9);
      final templates = await launched([_template('t1', 'Push')]);
      await templates.refresh(now: at);
      server.reads = 0;

      await templates.refresh(freshFor: const Duration(minutes: 1), now: at.add(const Duration(seconds: 30)));
      expect(server.reads, 0);

      await templates.refresh(freshFor: const Duration(minutes: 1), now: at.add(const Duration(minutes: 2)));
      expect(server.reads, 1);

      await templates.refresh(now: at.add(const Duration(minutes: 2, seconds: 1)));
      expect(server.reads, 2);
    });

    test('a read that finds nothing changed swaps no template, stores none and wakes nobody', () async {
      folders.onServer.add(fldr(id: 'f1', name: 'Old'));
      final templates = await launched([
        _template('t1', 'Push', exercises: [wEx(ex('Bench press'))]),
      ]);
      final held = templates.lookup('t1');
      final probe = ListenerProbe()..attach(templates);
      final stored = mirror.stores;

      await templates.refresh();

      expect(identical(templates.lookup('t1'), held), isTrue);
      expect(mirror.stores, stored);
      expect(probe.notifications, 0);
    });

    test('a launch read that meets a refresh in flight still takes everything', () async {
      final templates = await launched([_template('t1', 'Day A')]);
      server.rows['t1'] = _template('t1', 'Day A', programId: 'p1');
      final gate = Completer<void>();
      server.gate = gate.future;

      final refreshing = templates.refresh();
      final launching = templates.init();
      gate.complete();
      await Future.wait([refreshing, launching]);

      expect(templates.lookup('t1')?.programId, 'p1');
    });

    test('a folder made while a read was on its way is still there after it', () async {
      final templates = await launched([]);
      final gate = Completer<void>();
      folders.gate = gate.future;

      final reading = templates.refresh();
      await pumpEventQueue();
      await templates.createFolder('Made meanwhile');
      gate.complete();
      await reading;

      expect(templates.folders.map((each) => each.name), ['Made meanwhile']);
      expect(folders.mirrored.map((each) => each.name), ['Made meanwhile']);
    });
  });

  test('a duplicate carries what each exercise plans beyond its sets', () async {
    final templates = await launched([]);
    final planned = wEx(ex('Bench press'), sets: 2)..rest = 120;

    final copy = await templates.duplicate(
      tmpl(id: 's1', name: 'Sample', exercises: [planned]),
      name: 'Mine',
    );

    expect(copy.single.rest, 120);
  });
}

Template _template(
  String id,
  String name, {
  int order = 0,
  Map? assignedBy,
  String? programId,
  String? note,
  TemplateFolder? folder,
  List<WorkoutExercise> exercises = const [],
}) {
  return Template.fromJson({
    'id': id,
    'name': name,
    'order': order,
    'folder': ?folder?.toMap(),
    'exercises': [for (final each in exercises) each.toMap()],
    'assignedBy': ?assignedBy,
    'programId': ?programId,
    'note': ?note,
  });
}

/// A copy as a store would hand it back: nothing shared with the original.
/// Through the row shape, not the wire's: a profile's `toMap` and `fromJson`
/// do not agree on the name's key.
Template _copy(Template template) {
  return Template.fromJson({
    ...template.toMap(),
    'assignedBy': switch (template.assignedBy) {
      final Profile profile => {'id': profile.id, 'username': profile.name, 'avatar': profile.avatar},
      null => null,
    },
  });
}

class _Mirror implements TemplateService {
  final rows = <String, Template>{};

  /// What each row owes the server: the copy its change started from. It
  /// outlives a store of the row, as in the real store, until it is cleared.
  final owed = <String, Template>{};
  var _minted = 0;

  /// How many times templates were stored whole.
  var stores = 0;

  /// Whether the next reads fail: the store busy.
  bool readFails = false;

  @override
  Future<Iterable<Template>> getTemplates(String? userId) async {
    if (readFails) throw StateError('locked');
    return switch (userId) {
      null => const [],
      _ => rows.values.map(_copy).toList(),
    };
  }

  @override
  Future<Template> startTemplate({int? order, String? userId}) async {
    return Template.empty(id: 'local-${_minted++}', order: order ?? 0);
  }

  @override
  Future<void> updateTemplate(Template template) async => rows[template.id] = _copy(template);

  @override
  Future<void> deleteTemplate(String templateId) async => rows.remove(templateId);

  @override
  Future<void> storeTemplates(Iterable<Template> templates, {String? userId}) async {
    if (userId == null) return;
    stores++;
    for (final template in templates) {
      rows[template.id] = _copy(template);
    }
  }
}

/// The marks, kept where the real store keeps them: on the mirror's rows.
class _Pending implements PendingTemplateService {
  final _Mirror _mirror;
  final unreadable = <String>{};

  new(this._mirror);

  Map<String, Template> get bases => _mirror.owed;

  @override
  Future<Map<String, Template?>> getPending(String userId) async {
    return {
      for (final MapEntry(key: id, value: base) in bases.entries) id: unreadable.contains(id) ? null : base,
    };
  }

  @override
  Future<void> markPending(String templateId, Template base) async => bases.putIfAbsent(templateId, () => base);

  @override
  Future<void> clearPending(String templateId) async => bases.remove(templateId);
}

class _Server implements RemoteTemplateService, RemoteTemplateFilingService {
  final rows = <String, Template>{};
  var down = false;

  /// Creates alone cannot reach the server.
  var createDown = false;

  /// The list answers as it stood when asked, not when the gate opened.
  var snapshotAtRead = false;
  var editAttempts = 0;
  ServerRefusal? refusal;
  ServerRefusal? createRefusal;
  Future<void>? gate;

  /// Holds a create back after the request left.
  Future<void>? createGate;
  var reads = 0;
  var writes = 0;
  var _minted = 0;

  void _reach() {
    if (down) throw const SocketException('no route to host');
  }

  @override
  Future<Iterable<Template>?> getTemplates() async {
    reads++;
    final asked = rows.values.map(_copy).toList();
    await gate;
    _reach();
    return snapshotAtRead ? asked : rows.values.map(_copy).toList();
  }

  @override
  Future<Template> saveTemplate(Template template) async {
    _reach();
    if (createDown) throw const SocketException('no route to host');
    if (createRefusal case final ServerRefusal refused) throw refused;
    await createGate;
    writes++;
    final saved = Template.fromJson({...template.toMap(), 'id': 'server-${_minted++}'});
    rows[saved.id] = saved;
    return _copy(saved);
  }

  @override
  Future<Template> editTemplate(Template template) async {
    editAttempts++;
    _reach();
    if (refusal case final ServerRefusal refused) throw refused;
    writes++;
    rows[template.id] = _copy(template);
    return _copy(template);
  }

  @override
  Future<Template> editSharedTemplate(Template template, {required int baseRevision, required String changeId}) {
    return editTemplate(template);
  }

  @override
  Future<bool> deleteTemplate(String templateId) async => rows.remove(templateId) != null;

  @override
  Future<Template> getTemplate(String templateId) async => _copy(rows[templateId]!);

  @override
  Future<Template> moveTemplate(Template template, {required String? folderId}) async => template;
}

/// The folders, on the server and in the mirror.
class _Folders {
  final onServer = <TemplateFolder>[];
  final mirrored = <TemplateFolder>[];

  /// Holds the list's answer back, as it stood when asked.
  Future<void>? gate;
}

class _LocalFolders implements LocalTemplateFolderService {
  final _Folders _folders;

  new(this._folders);

  @override
  Future<Iterable<TemplateFolder>> getFolders(String userId) async => _folders.mirrored.toList();

  @override
  Future<void> storeFolders(Iterable<TemplateFolder> folders, String userId) async {
    _folders.mirrored
      ..clear()
      ..addAll(folders);
  }

  @override
  Future<void> storeFolder(TemplateFolder folder, String userId) async => _folders.mirrored.add(folder);

  @override
  Future<void> deleteFolder(String folderId, String userId) async {
    _folders.mirrored.removeWhere((each) => each.id == folderId);
  }
}

class _RemoteFolders implements ApiTemplateFolderService {
  final _Folders _folders;

  new(this._folders);

  @override
  Future<Iterable<TemplateFolder>> getFolders({required String userId}) async {
    final asked = _folders.onServer.toList();
    await _folders.gate;
    return asked;
  }

  @override
  Future<TemplateFolder> createFolder({required String userId, required TemplateFolder folder}) async {
    final created = TemplateFolder(id: 'f-${_folders.onServer.length}', name: folder.name, order: folder.order);
    _folders.onServer.add(created);
    return created;
  }

  @override
  Future<TemplateFolder> updateFolder({
    required String userId,
    required String folderId,
    required TemplateFolder folder,
  }) async {
    _folders.onServer
      ..removeWhere((each) => each.id == folderId)
      ..add(folder);
    return folder;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoSamples implements RemoteConfigService {
  @override
  Future<Map> getRemoteConfig() async => const {};

  @override
  Future<Iterable<Template>> getSampleTemplates() async => const [];
}

class _Shared implements SharedSessions {
  final lost = <Template>[];

  @override
  int? baseRevisionOf(Template session) {
    return switch (session.programId) {
      String() => 1,
      null => null,
    };
  }

  @override
  Future<void> beaten(Template mine) async => lost.add(mine);
}
