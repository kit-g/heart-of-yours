import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/src/remote.dart';
import 'package:heart_state/src/template_drafting.dart';
import 'package:heart_state/src/templates.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mockito/mockito.dart';
import 'package:provider/provider.dart';

import 'mocks.mocks.dart';
import 'test_utils.dart';

void main() {
  group('Templates (unit)', () {
    final local = MockTemplateService();
    final remote = MockRemoteTemplateService();
    final config = MockRemoteConfigService();
    final localFolders = MockLocalTemplateFolderService();
    final remoteFolders = MockApiTemplateFolderService();
    final filing = MockRemoteTemplateFilingService();
    late Templates templates;
    late ListenerProbe probe;

    setUp(() {
      templates = Templates(
        remoteService: remote,
        service: local,
        configService: config,
        folderService: localFolders,
        remoteFolderService: remoteFolders,
        filingService: filing,
      );
      probe = ListenerProbe()..attach(templates);

      // most tests are not about folders; an empty world keeps them quiet
      when(localFolders.getFolders(any)).thenAnswer((_) async => []);
      when(remoteFolders.getFolders(userId: anyNamed('userId'))).thenAnswer((_) async => []);
    });

    group("a session of a coach's copy (#558)", () {
      Template day(String name) => Template.fromJson({'id': 'c1', 'name': name, 'order': 0, 'programId': 'mine'});

      setUp(() {
        templates.userId = 'u1';
        clearInteractions(filing);
        clearInteractions(remote);
        when(local.updateTemplate(any)).thenAnswer((_) async {});
        when(local.storeTemplates(any, userId: anyNamed('userId'))).thenAnswer((_) async {});
      });

      // the mocks are the file's: later tests count calls from the start
      tearDown(() {
        clearInteractions(local);
        clearInteractions(remote);
        clearInteractions(filing);
      });

      test('goes from the revision it was read at, under a name of its own', () async {
        templates.shared = _Shared(revision: 4);
        when(
          filing.editSharedTemplate(any, baseRevision: anyNamed('baseRevision'), changeId: anyNamed('changeId')),
        ).thenAnswer((invocation) async => invocation.positionalArguments.first as Template);

        templates.editable = day('Day A (mine)');
        await templates.saveEditable();

        final [base, changeId] = verify(
          filing.editSharedTemplate(
            any,
            baseRevision: captureAnyNamed('baseRevision'),
            changeId: captureAnyNamed('changeId'),
          ),
        ).captured;
        expect(base, 4);
        expect(changeId, isA<String>());
        verifyNever(remote.editTemplate(any));
      });

      test("one the coach changed first brings theirs back, and the user's waits", () async {
        final shared = _Shared(revision: 4);
        templates.shared = shared;
        when(
          filing.editSharedTemplate(any, baseRevision: anyNamed('baseRevision'), changeId: anyNamed('changeId')),
        ).thenThrow(refusedAs({'code': 'program_changed', 'revision': 5}));
        when(filing.getTemplate('c1')).thenAnswer((_) async => day('Day A (coach)'));

        templates.editable = day('Day A (mine)');
        await templates.saveEditable();

        expect(shared.lost.single.name, 'Day A (mine)');
        expect(templates.lookup('c1')?.name, 'Day A (coach)');
      });
    });

    group('pull, the sessions of a program a push named (#567)', () {
      test('reads only those templates, keeps them, and one that fails keeps what was held', () async {
        templates.userId = 'u1';
        clearInteractions(filing);
        when(filing.getTemplate('s1')).thenAnswer((_) async => tmpl(id: 's1', order: 0, name: 'Day 1'));
        when(filing.getTemplate('s2')).thenThrow({'error': 'not found'});
        when(local.storeTemplates(any, userId: anyNamed('userId'))).thenAnswer((_) async {});

        await templates.pull(['s1', 's2']);

        expect(templates.lookup('s1')?.name, 'Day 1');
        expect(templates.lookup('s2'), isNull);
        verify(filing.getTemplate('s1')).called(1);
        verify(filing.getTemplate('s2')).called(1);
        verifyNoMoreInteractions(filing);
        final stored = verify(local.storeTemplates(captureAny, userId: 'u1')).captured.single as Iterable<Template>;
        expect(stored.map((each) => each.id), ['s1']);
      });

      test('one the server has none of is answered gone, and is no failure to report (#878)', () async {
        Object? reported;
        templates = Templates(
          remoteService: remote,
          service: local,
          configService: config,
          folderService: localFolders,
          remoteFolderService: remoteFolders,
          filingService: filing,
          onError: (e, {stacktrace}) => reported = e,
        )..userId = 'u1';
        when(filing.getTemplate('s2')).thenThrow(refusedAs({'code': 'not_found'}));

        final gone = await templates.pull(['s2']);

        expect(gone, {'s2'});
        expect(reported, isNull);
        expect(templates.lookup('s2'), isNull);
      });

      test('with no server to ask, nothing is asked and the answer says so (#878)', () async {
        templates = Templates(
          remoteService: remote,
          service: local,
          configService: config,
          folderService: localFolders,
          remoteFolderService: remoteFolders,
          filingService: filing,
          remote: RemoteAccess(allowed: false),
        )..userId = 'u1';
        clearInteractions(filing);

        expect(await templates.pull(['s1']), isNull);
        verifyZeroInteractions(filing);
      });
    });

    group('init', () {
      test('populates samples from local when available, and repaints once they land', () async {
        final sampleLocal = [tmpl(id: 's1', order: 0, name: 'Sample')];
        when(local.getTemplates(null)).thenAnswer((_) async => sampleLocal);

        await templates.init();

        expect(templates.samples.length, sampleLocal.length);
        expect(templates.samples.first.id, sampleLocal.first.id);
        // the samples init is un-awaited; let it land. With no user there is
        // nothing else to notify — an anonymous session's page relies on this.
        await pumpEventQueue();
        expect(probe.notifications, 1);
      });

      test('a locale change re-fetches the samples and notifies', () async {
        // sample names are picked per language at fetch time; a mid-session
        // language change must swap the batch in place, visibly
        when(local.getTemplates(null)).thenAnswer((_) async => <Template>[]);
        when(config.getSampleTemplates()).thenAnswer((_) async => [tmpl(id: 's1', order: 0, name: 'Push Day')]);

        await templates.init();
        // the samples init is deliberately un-awaited; let it land
        await pumpEventQueue();
        expect(templates.samples.single.name, 'Push Day');
        final before = probe.notifications;

        when(config.getSampleTemplates()).thenAnswer((_) async => [tmpl(id: 's1', order: 0, name: 'Día de empuje')]);

        await templates.onLocaleChanged();

        expect(templates.samples.single.name, 'Día de empuje');
        expect(probe.notifications, before + 1);
      });

      test('a failing samples fetch is routed to onError and costs only the samples', () async {
        // static content ships on its own schedule and can lag the models —
        // nobody awaits the samples init, so an escaping error would surface
        // as an unhandled async exception on every launch
        Object? reported;
        templates = Templates(
          remoteService: remote,
          service: local,
          configService: config,
          folderService: localFolders,
          remoteFolderService: remoteFolders,
          filingService: filing,
          onError: (e, {stacktrace}) => reported = e,
        )..userId = 'u1';

        final localTemplates = [tmpl(id: 't1', order: 1, name: 'L1')];
        when(local.getTemplates(null)).thenAnswer((_) async => <Template>[]);
        when(config.getSampleTemplates()).thenThrow(ArgumentError('an exercise payload must carry its id'));
        when(local.getTemplates('u1')).thenAnswer((_) async => localTemplates);

        await templates.init();
        await pumpEventQueue();

        expect(reported, isA<ArgumentError>());
        expect(templates.samples, isEmpty);
        // the user's own templates are untouched by the samples failing
        expect(templates.toList(), localTemplates);
      });

      test('with userId: loads local templates and notifies when non-empty', () async {
        templates.userId = 'u1';
        final localTemplates = [tmpl(id: 't1', order: 1, name: 'L1')];
        when(local.getTemplates(null)).thenAnswer((_) async => <Template>[]); // samples path irrelevant
        when(config.getSampleTemplates()).thenAnswer((_) async => []);
        when(local.getTemplates('u1')).thenAnswer((_) async => localTemplates);

        await templates.init();

        // iterator should contain localTemplates
        expect(templates.toList(), localTemplates);
        expect(probe.notifications, 2); // their templates, then the samples settling
      });

      test('with userId: falls back to remote templates, notifies and stores locally', () async {
        templates.userId = 'u1';
        when(local.getTemplates(null)).thenAnswer((_) async => []);
        when(config.getSampleTemplates()).thenAnswer((_) async => []);
        when(local.getTemplates('u1')).thenAnswer((_) async => []);
        final remoteTemplates = [tmpl(id: 'rt1', order: 1, name: 'R1')];
        when(remote.getTemplates()).thenAnswer((_) async => remoteTemplates);

        await templates.init();

        expect(templates.toList(), remoteTemplates);
        expect(probe.notifications, 2); // their templates, then the samples settling
        verify(local.storeTemplates(remoteTemplates, userId: 'u1')).called(1);
      });

      test('with userId: nothing of their own -> only the samples notify', () async {
        templates.userId = 'u1';
        when(local.getTemplates(null)).thenAnswer((_) async => []);
        when(config.getSampleTemplates()).thenAnswer((_) async => []);
        when(local.getTemplates('u1')).thenAnswer((_) async => []);
        when(remote.getTemplates()).thenAnswer((_) async => []);

        await templates.init();
        expect(templates.length, 0);
        expect(probe.notifications, 1); // only the samples settling
      });
    });

    group('loaded (#284)', () {
      test('reports the device read, and finds own templates and samples by id', () async {
        templates.userId = 'u1';
        when(local.getTemplates('u1')).thenAnswer((_) async => [tmpl(id: 'own', name: 'Push')]);
        when(local.getTemplates(null)).thenAnswer((_) async => [tmpl(id: 'sample', name: 'Sample')]);
        when(config.getSampleTemplates()).thenAnswer((_) async => <Template>[]);
        when(remote.getTemplates()).thenAnswer((_) async => null);

        expect(templates.hasLoaded, isFalse);
        await templates.init();
        await pumpEventQueue();

        expect(templates.hasLoaded, isTrue);
        expect(templates.lookup('own')?.name, 'Push');
        expect(templates.lookup('sample')?.name, 'Sample');
        expect(templates.lookup('nope'), isNull);
      });

      test('a failed read still counts as read: nothing more is coming from this device', () async {
        templates.userId = 'u1';
        when(local.getTemplates('u1')).thenThrow(StateError('database is locked'));
        when(local.getTemplates(null)).thenAnswer((_) async => <Template>[]);
        when(config.getSampleTemplates()).thenAnswer((_) async => <Template>[]);
        when(remote.getTemplates()).thenAnswer((_) async => null);

        await templates.init();
        await pumpEventQueue();

        expect(templates.hasLoaded, isTrue);
      });

      test('with no user there is nothing of its own to wait for', () async {
        when(local.getTemplates(null)).thenAnswer((_) async => <Template>[]);
        when(config.getSampleTemplates()).thenAnswer((_) async => <Template>[]);

        await templates.init();
        await pumpEventQueue();

        expect(templates.hasLoaded, isTrue);
      });

      test('signing out forgets the user\'s templates were read; the samples stay', () async {
        templates.userId = 'u1';
        when(local.getTemplates(any)).thenAnswer((_) async => <Template>[]);
        when(config.getSampleTemplates()).thenAnswer((_) async => <Template>[]);
        when(remote.getTemplates()).thenAnswer((_) async => null);
        await templates.init();
        await pumpEventQueue();
        expect(templates.hasLoaded, isTrue);

        templates.onSignOut();

        expect(templates.hasLoaded, isFalse);
      });
    });

    group('editing and CRUD', () {
      test('add starts a new template with correct order and adds exercise, notifies', () async {
        templates.userId = 'u1';
        when(local.startTemplate(order: 1, userId: 'u1')).thenAnswer((_) async => Template.empty(id: 'new', order: 1));

        await templates.add(ex('Push Up'));

        expect(templates.editable, isNotNull);
        expect(templates.editable!.length, 1);
        verify(local.startTemplate(order: 1, userId: 'u1')).called(1);
        expect(probe.notifications, 1);
      });

      test('remove does not notify (by design)', () async {
        when(
          local.startTemplate(order: anyNamed('order'), userId: anyNamed('userId')),
        ).thenAnswer((_) async => Template.empty(id: 'e1', order: 1));
        await templates.add(ex('Push Up'));
        probe.notifications = 0;

        final exercise = templates.editable!.first;
        templates.remove(exercise);
        expect(templates.editable!.length, 0);
        expect(probe.notifications, 0);
      });

      test('addSet and removeSet notify and mutate sets', () async {
        when(
          local.startTemplate(order: anyNamed('order'), userId: anyNamed('userId')),
        ).thenAnswer((_) async => Template.empty(id: 'e1', order: 1));
        await templates.add(ex('Push Up'));
        final exercise = templates.editable!.first;
        probe.notifications = 0;

        templates.addSet(exercise);
        expect(exercise.length, 2);
        expect(probe.notifications, 1);

        final set = exercise.last;
        templates.removeSet(exercise, set);
        expect(exercise.length, 1);
        expect(probe.notifications, 2);
      });

      test('setSides plans a set for one side, and the save sends it (#624)', () async {
        when(
          local.startTemplate(order: anyNamed('order'), userId: anyNamed('userId')),
        ).thenAnswer((_) async => Template.empty(id: 'e1', order: 1));
        await templates.add(ex('Push Up'));
        final set = templates.editable!.first.first;
        probe.notifications = 0;

        templates.setSides(set, .right);
        expect(set.sides, SetSides.right);
        expect(probe.notifications, 1);
        expect(
          templates.editable!.first.toMap(),
          containsPair('sets', [containsPair('sides', 'right')]),
          reason: 'what the save sends',
        );
      });

      test('setSetType retypes a set and notifies (#151)', () async {
        when(
          local.startTemplate(order: anyNamed('order'), userId: anyNamed('userId')),
        ).thenAnswer((_) async => Template.empty(id: 'e1', order: 1));
        await templates.add(ex('Push Up'));
        final set = templates.editable!.first.first;
        probe.notifications = 0;

        templates.setSetType(set, .warmup);
        expect(set.setType, SetType.warmup);
        expect(probe.notifications, 1);
        expect(
          templates.editable!.first.toMap(),
          containsPair('sets', [containsPair('set_type', 'warmup')]),
          reason: 'what the save sends',
        );
      });

      test('setSetTarget aims a set, clears it on the wire, and a new set copies it (#173)', () async {
        when(
          local.startTemplate(order: anyNamed('order'), userId: anyNamed('userId')),
        ).thenAnswer((_) async => Template.empty(id: 'e1', order: 1));
        await templates.add(ex('Push Up'));
        final exercise = templates.editable!.first;
        final set = exercise.first;
        probe.notifications = 0;

        final range = SetTarget({.reps: const TargetRange(min: 6, max: 10)});
        templates.setSetTarget(set, range);
        expect(set.target?[.reps], const TargetRange(min: 6, max: 10));
        expect(probe.notifications, 1);

        templates.addSet(exercise);
        expect(exercise.last.target?[.reps], const TargetRange(min: 6, max: 10), reason: 'the next set aims the same');

        templates.setSetTarget(set, null);
        expect(set.target, isNull);
        expect(
          set.toMap(),
          containsPair('target', null),
          reason: 'a cleared target says so, or the server keeps the old one',
        );
      });

      test('a target takes the place of the fixed value it aims at, under the same id (#173)', () async {
        when(
          local.startTemplate(order: anyNamed('order'), userId: anyNamed('userId')),
        ).thenAnswer((_) async => Template.empty(id: 'e1', order: 1));
        await templates.add(Exercise(name: 'Bench', category: .barbell, target: .chest));
        final exercise = templates.editable!.first;
        templates.addSet(exercise);
        final [first, second] = exercise.toList();
        first.setMeasurements(weight: 60, reps: 5);

        templates.setSetTarget(first, SetTarget({.reps: const TargetRange(min: 6, max: 10)}));

        final [rebuilt, kept] = exercise.toList();
        expect(rebuilt.id, first.id);
        expect(rebuilt.reps, isNull, reason: 'the range is what the sheet shows now');
        expect(rebuilt.weight, 60, reason: 'a measure the target does not name keeps its value');
        expect(rebuilt.target?[.reps], const TargetRange(min: 6, max: 10));
        expect(kept, same(second), reason: 'the rest stay, in order');
      });

      test("a range set beside a program's share keeps the share (#173)", () async {
        when(
          local.startTemplate(order: anyNamed('order'), userId: anyNamed('userId')),
        ).thenAnswer((_) async => Template.empty(id: 'e1', order: 1));
        await templates.add(Exercise(name: 'Bench', category: .barbell, target: .chest));
        final set = templates.editable!.first.first..target = SetTarget(const {}, share: .85);

        // what the target dialog hands back: the set's own target, one range changed
        templates.setSetTarget(set, set.target!.withRange(.reps, const TargetRange(min: 5)));

        final aimed = templates.editable!.first.first;
        expect(aimed.target?.share, .85, reason: 'this build neither shows nor edits a share');
        expect(aimed.target?[.reps], const TargetRange(min: 5));
        expect(aimed.toMap()['target'], {
          'reps': {'min': 5},
          'share': .85,
        });
      });

      test('removeExercise notifies', () async {
        when(
          local.startTemplate(order: anyNamed('order'), userId: anyNamed('userId')),
        ).thenAnswer((_) async => Template.empty(id: 'e1', order: 1));
        await templates.add(ex('Push Up'));
        probe.notifications = 0;

        final exercise = templates.editable!.first;
        templates.removeExercise(exercise);
        expect(templates.editable!.length, 0);
        expect(probe.notifications, 1);
      });

      test('a superset is made and left in the editor, and goes out with the save (#159)', () async {
        when(
          local.startTemplate(order: anyNamed('order'), userId: anyNamed('userId')),
        ).thenAnswer((_) async => Template.empty(id: 'e1', order: 1));
        await templates.add(ex('Push Up'));
        await templates.add(ex('Row'));
        probe.notifications = 0;

        final [push, row] = templates.editable!.toList();
        templates.group(push, row);
        expect((push.superset, row.superset), (1, 1));
        expect(row.toMap()['superset'], 1);

        templates.leaveGroup(push);
        expect((push.superset, row.superset), (null, null));
        expect(row.toMap(), containsPair('superset', null), reason: 'a save clears it on the server');
        expect(probe.notifications, 2);
      });

      test('swap and append notify', () async {
        when(
          local.startTemplate(order: anyNamed('order'), userId: anyNamed('userId')),
        ).thenAnswer((_) async => Template.empty(id: 'e1', order: 1));
        await templates.add(ex('Push Up'));
        await templates.add(ex('Squat'));
        final e1 = templates.editable!.first;
        final e2 = templates.editable!.last;
        probe.notifications = 0;

        templates.swap(e2, e1);
        expect(templates.editable!.first, e2);
        expect(probe.notifications, 1);

        templates.append(e1);
        expect(templates.editable!.last, e1);
        expect(probe.notifications, 2);
      });

      test('saveEditable adds to collection, persists local and remote, clears editable, and notifies', () async {
        when(
          local.startTemplate(order: anyNamed('order'), userId: anyNamed('userId')),
        ).thenAnswer((_) async => Template.empty(id: 'e1', order: 1));
        when(remote.saveTemplate(any)).thenAnswer((inv) async => inv.positionalArguments.first as Template);
        await templates.add(ex('Push Up'));
        probe.notifications = 0;

        await templates.saveEditable();

        expect(templates.editable, isNull);
        expect(templates.length, 1);
        verify(local.updateTemplate(any)).called(1);
        verify(remote.saveTemplate(any)).called(1);
        expect(probe.notifications, 1);
      });

      test('discardEditable deletes the draft row a discarded editor left behind', () async {
        // the row exists from the first dropped exercise, so walking away
        // without saving used to leave a nameless card in the list forever
        when(
          local.startTemplate(order: anyNamed('order'), userId: anyNamed('userId')),
        ).thenAnswer((_) async => Template.empty(id: 'draft-1', order: 1));
        when(local.deleteTemplate('draft-1')).thenAnswer((_) async {});
        await templates.add(ex('Push Up'));
        probe.notifications = 0;

        await templates.discardEditable();

        expect(templates.editable, isNull);
        expect(templates.length, 0);
        expect(probe.notifications, 1);
        verify(local.deleteTemplate('draft-1')).called(1);
      });

      test('a reread leaves a draft out of the list, and its row is still deleted on discard (#616)', () async {
        templates.userId = 'u1';
        addTearDown(() => templates.userId = null);
        when(
          local.startTemplate(order: anyNamed('order'), userId: anyNamed('userId')),
        ).thenAnswer((_) async => Template.empty(id: 'draft-2', order: 1));
        when(local.deleteTemplate('draft-2')).thenAnswer((_) async {});
        await templates.add(ex('Push Up'));
        final draft = templates.editable!;
        // the mirror has the draft's bare row from its first exercise
        when(local.getTemplates(any)).thenAnswer((_) async => [Template.empty(id: 'draft-2', order: 1)]);
        addTearDown(() => when(local.getTemplates(any)).thenAnswer((_) async => []));

        await templates.reread();

        expect(templates.length, 0);
        expect(templates.editable, same(draft));
        await templates.discardEditable();
        verify(local.deleteTemplate('draft-2')).called(1);
      });

      test(
        'a reread takes the mirror\'s copy of a template open in the editor, and saving puts the edit back (#616)',
        () async {
          templates.userId = 'u1';
          addTearDown(() => templates.userId = null);
          when(
            local.startTemplate(order: anyNamed('order'), userId: anyNamed('userId')),
          ).thenAnswer((_) async => Template.empty(id: 'kept-2', order: 1));
          when(remote.saveTemplate(any)).thenAnswer((inv) async => inv.positionalArguments.first as Template);
          when(remote.editTemplate(any)).thenThrow(Exception('Connection failed'));
          await templates.add(ex('Push Up'));
          await templates.saveEditable();
          final editing = templates.editable = templates.first;
          final mirrored = Template.empty(id: 'kept-2', order: 1);
          when(local.getTemplates(any)).thenAnswer((_) async => [mirrored]);
          addTearDown(() => when(local.getTemplates(any)).thenAnswer((_) async => []));

          await templates.reread();
          // re-keyed rows (a history move, #338) must reach the list
          expect(templates.single, same(mirrored));
          expect(templates.editable, same(editing));

          // saved with the server out of reach: the edit, not the mirror's copy
          await templates.saveEditable();
          expect(templates.single, same(editing));
        },
      );

      test('a save that lands while the mirror is read is not wiped by the read (#616)', () async {
        templates.userId = 'u1';
        addTearDown(() => templates.userId = null);
        when(
          local.startTemplate(order: anyNamed('order'), userId: anyNamed('userId')),
        ).thenAnswer((_) async => Template.empty(id: 'draft-3', order: 1));
        when(remote.saveTemplate(any)).thenAnswer((inv) async => inv.positionalArguments.first as Template);
        await templates.add(ex('Push Up'));
        final draft = templates.editable!;
        final reads = <Completer<Iterable<Template>>>[];
        when(local.getTemplates(any)).thenAnswer((_) {
          reads.add(Completer());
          return reads.last.future;
        });
        addTearDown(() => when(local.getTemplates(any)).thenAnswer((_) async => []));

        final rereading = templates.reread();
        await templates.saveEditable();
        // read before the save: the draft's bare row, which the list must not lose the save to
        reads.first.complete([Template.empty(id: 'draft-3', order: 1)]);
        await pumpEventQueue();
        reads.last.complete([draft]);
        await rereading;

        expect(reads, hasLength(2));
        expect(templates.map((each) => each.id), ['draft-3']);
      });

      test('discardEditable keeps a saved template it was only editing', () async {
        when(
          local.startTemplate(order: anyNamed('order'), userId: anyNamed('userId')),
        ).thenAnswer((_) async => Template.empty(id: 'kept-1', order: 1));
        when(remote.saveTemplate(any)).thenAnswer((inv) async => inv.positionalArguments.first as Template);
        await templates.add(ex('Push Up'));
        await templates.saveEditable();

        // quitting an edit throws away the edits, not the template
        templates.editable = templates.first;
        await templates.discardEditable();

        expect(templates.editable, isNull);
        expect(templates.length, 1);
        verifyNever(local.deleteTemplate('kept-1'));
      });

      test('delete removes from collection, notifies, and deletes locally and remotely', () async {
        // Prepare one in collection by saving editable
        when(
          local.startTemplate(order: anyNamed('order'), userId: anyNamed('userId')),
        ).thenAnswer((_) async => Template.empty(id: 'e1', order: 1));
        when(remote.saveTemplate(any)).thenAnswer((inv) async => inv.positionalArguments.first as Template);
        await templates.add(ex('Push Up'));
        await templates.saveEditable();
        expect(templates.length, 1);
        probe.notifications = 0;

        final t = templates.first;
        when(local.deleteTemplate(t.id)).thenAnswer((_) async {});
        when(remote.deleteTemplate(t.id)).thenAnswer((_) async => true);

        await templates.delete(t);

        expect(templates.length, 0);
        expect(probe.notifications, 1);
        verify(local.deleteTemplate(t.id)).called(1);
        verify(remote.deleteTemplate(t.id)).called(1);
      });

      test('allowsNewTemplate is false when 6 or more templates exist', () async {
        // Add 6 templates by saving multiple editables
        var orderCounter = 0;
        when(local.startTemplate(order: anyNamed('order'), userId: anyNamed('userId'))).thenAnswer((inv) async {
          orderCounter += 1;
          return Template.empty(id: UniqueKey().toString(), order: orderCounter);
        });
        when(remote.saveTemplate(any)).thenAnswer((inv) async => inv.positionalArguments.first as Template);
        for (var i = 0; i < 6; i++) {
          await templates.add(ex('Push Up'));
          await templates.saveEditable();
        }
        expect(templates.length, 6);
        expect(templates.allowsNewTemplate, isFalse);
      });

      test("allowsNewTemplates counts a ready-made program's sessions against the allowance (#352)", () async {
        when(local.startTemplate(order: anyNamed('order'), userId: anyNamed('userId'))).thenAnswer((inv) async {
          return Template.empty(id: UniqueKey().toString(), order: 1);
        });
        when(remote.saveTemplate(any)).thenAnswer((inv) async => inv.positionalArguments.first as Template);
        for (var i = 0; i < 4; i++) {
          await templates.add(ex('Push Up'));
          await templates.saveEditable();
        }
        expect(templates.allowsNewTemplates(2), isTrue);
        expect(templates.allowsNewTemplates(3), isFalse);
      });

      test('workoutToTemplate uses startTemplate for raw and creates editable from workout, notifying', () async {
        final workout = Workout(name: 'Morning')..append(WorkoutExercise(starter: ExerciseSet(ex('Push Up'))));
        when(
          local.startTemplate(userId: anyNamed('userId')),
        ).thenAnswer((_) async => Template.empty(id: 'raw-id', order: 3));

        await templates.workoutToTemplate(workout);

        expect(templates.editable, isNotNull);
        expect(templates.editable!.name, 'Morning');
        expect(probe.notifications, 1);
      });
    });

    test("a ladder's step swaps the exercise in the sessions holding it, plan and sets kept (#350)", () async {
      templates.userId = 'u1';
      const wall = {'id': 'wall', 'name': 'Wall push-up', 'category': 'Reps Only', 'target': 'Chest'};
      final session = Template.fromJson({
        'id': 'climb',
        'name': 'Day A',
        'order': 0,
        'exercises': [
          {
            'id': 'te1',
            'exercise': wall,
            'rest': 90,
            'sets': [
              {
                'id': 'x1',
                'set_type': 'normal',
                'target': {
                  'reps': {'min': 8, 'max': 12},
                },
              },
            ],
          },
        ],
      });
      when(local.getTemplates('u1')).thenAnswer((_) async => [session]);
      when(local.getTemplates(null)).thenAnswer((_) async => <Template>[]);
      when(config.getSampleTemplates()).thenAnswer((_) async => <Template>[]);
      when(remote.getTemplates()).thenAnswer((_) async => null);
      when(local.updateTemplate(any)).thenAnswer((_) async {});
      when(remote.editTemplate(any)).thenAnswer((invocation) async => invocation.positionalArguments.first as Template);
      await templates.init();
      await pumpEventQueue();

      final incline = Exercise.fromJson(const {
        'id': 'incline',
        'name': 'Incline push-up',
        'category': 'Reps Only',
        'target': 'Chest',
      });
      await templates.replaceExercise(['climb', 'elsewhere'], from: 'wall', to: incline);

      final [exercise] = templates.lookup('climb')!.toList();
      expect(exercise.exercise.id, 'incline');
      expect(exercise.rest, 90);
      expect(exercise.single.target?[.reps], const TargetRange(min: 8, max: 12));
      verify(local.updateTemplate(argThat(predicate<Template>((each) => each.id == 'climb')))).called(1);

      // a side planned goes with the set where the next step has sides (#624)
      templates.lookup('climb')!.first.single.sides = .left;
      final oneArm = Exercise.fromJson(const {
        'id': 'one-arm',
        'name': 'One-arm push-up',
        'category': 'Reps Only',
        'target': 'Chest',
        'oneSided': true,
      });
      await templates.replaceExercise(['climb'], from: 'incline', to: oneArm);
      expect(templates.lookup('climb')!.first.single.sides, SetSides.left);
    });

    group('duplicate (#262)', () {
      late Template original;

      setUp(() {
        clearInteractions(local);
        clearInteractions(remote);
        final bench = wEx(ex('Bench Press'), sets: 2)
          ..note = 'pause at the chest'
          ..rest = 120;
        bench.first
          ..setMeasurements(weight: 60, reps: 8)
          ..setType = .warmup;
        original = tmpl(id: 'orig', order: 2, name: 'Push', exercises: [bench, wEx(ex('Dip'))], folder: fldr());
        templates.userId = 'u1';
        when(
          local.startTemplate(order: anyNamed('order'), userId: anyNamed('userId')),
        ).thenAnswer((_) async => Template.empty(id: 'copy-1', order: 3));
        when(local.updateTemplate(any)).thenAnswer((_) async {});
        when(local.deleteTemplate(any)).thenAnswer((_) async {});
        when(local.storeTemplates(any, userId: anyNamed('userId'))).thenAnswer((_) async {});
        when(remote.saveTemplate(any)).thenAnswer((inv) async => inv.positionalArguments.first as Template);
      });

      test('the copy carries every exercise, set and note under fresh ids, filed with the original', () async {
        final copy = await templates.duplicate(original, name: 'Push (copy)');

        expect(copy.name, 'Push (copy)');
        expect(copy.folderId, 'f1');
        expect(copy.order, 3, reason: 'last, like any new template');
        expect(copy.map((e) => e.exercise.id), original.map((e) => e.exercise.id));
        expect(copy.map((e) => e.length), [2, 1]);
        // Template.toWorkout drops the note; a copy must not
        expect(copy.first.note, 'pause at the chest');
        expect(copy.first.rest, 120, reason: 'the plan around the sets comes too');
        final ExerciseSet(:weight, :reps, :setType) = copy.first.first;
        expect((weight, reps, setType), (60.0, 8, SetType.warmup));
        expect(copy.first.id, isNot(original.first.id));
        expect(copy.first.first.id, isNot(original.first.first.id));
        expect(templates.single, copy);
        verify(local.updateTemplate(copy)).called(1);
        verify(remote.saveTemplate(copy)).called(1);
        expect(probe.notifications, 2, reason: 'once with the copy in the list, once with the server\'s row');
      });

      test("a share of one occurrence's base follows it to the copy, or falls back when it isn't carried", () {
        final squat = wEx(ex('Squat'));
        final volume = wEx(ex('Squat'));
        final front = wEx(ex('Front Squat'));
        final empty = wEx(ex('Leg Press'));
        empty.remove(empty.first);
        volume.first.target = SetTarget(const {}, share: 0.9, of: 'id-squat', ofSlot: squat.id);
        front.first.target = SetTarget(const {}, share: 0.6, of: 'id-leg-press', ofSlot: empty.id);
        final legs = tmpl(id: 'legs', name: 'Legs', exercises: [squat, volume, front, empty]);

        final [first, second, third] = copiedExercises(legs);

        expect(second.first.target?.ofSlot, first.id, reason: "the copy's own squat, not the template's");
        expect(second.first.target?.ofSlot, isNot(squat.id));
        expect((second.first.target?.share, second.first.target?.of), (0.9, 'id-squat'));
        expect(third.first.target?.ofSlot, isNull, reason: 'its occurrence has no sets, and is not carried');
        expect((third.first.target?.share, third.first.target?.of), (0.6, 'id-leg-press'));
        expect(volume.first.target?.ofSlot, squat.id, reason: 'the template keeps its own');
      });

      test('edits to the copy leave the original alone', () async {
        final copy = await templates.duplicate(original, name: 'Push (copy)');

        templates.addSet(copy.first);
        copy.first.first.setMeasurements(weight: 100, reps: 3);
        copy.first.note = null;
        copy.remove(copy.last);

        expect(original.map((e) => e.length), [2, 1]);
        expect(original.first.first.weight, 60);
        expect(original.first.note, 'pause at the chest');
      });

      test('shows the copy before the server answers, then keeps the server\'s row', () async {
        final answer = Completer<Template>();
        when(remote.saveTemplate(any)).thenAnswer((_) => answer.future);

        final pending = templates.duplicate(original, name: 'Push (copy)');
        await pumpEventQueue();

        expect(templates.single.id, 'copy-1');
        expect(probe.notifications, 1);

        answer.complete(tmpl(id: 'server-1', order: 3, name: 'Push (copy)', folder: fldr()));
        final saved = await pending;

        expect(saved.id, 'server-1');
        expect(templates.single.id, 'server-1');
        verify(local.deleteTemplate('copy-1')).called(1);
        verify(local.storeTemplates(any, userId: 'u1')).called(1);
        expect(probe.notifications, 2);
      });

      test('a sample\'s copy is the user\'s own, unfiled', () async {
        final sample = tmpl(id: 's1', name: 'Push Day', exercises: [wEx(ex('Push Up'))]);

        final copy = await templates.duplicate(sample, name: 'Push Day (copy)');

        expect(copy.folder, isNull);
        expect(copy.single.exercise.id, 'id-push-up');
        expect(templates.single, copy);
        verify(remote.saveTemplate(copy)).called(1);
      });

      test('without the remote leg the copy stays local, under its own id', () async {
        templates = Templates(
          remoteService: remote,
          service: local,
          configService: config,
          folderService: localFolders,
          remoteFolderService: remoteFolders,
          filingService: filing,
          remote: RemoteAccess(allowed: false),
        )..userId = 'u1';

        final copy = await templates.duplicate(original, name: 'Push (copy)');

        expect(copy.id, 'copy-1');
        expect(copy.local, isTrue);
        expect(templates.single, copy);
        verify(local.updateTemplate(copy)).called(1);
        verifyNever(remote.saveTemplate(any));
      });
    });

    test('onSignOut clears editable, userId and templates, and says so', () {
      templates.userId = 'u1';
      // put one into collection
      templates.onSignOut();
      expect(templates.userId, isNull);
      expect(templates.editable, isNull);
      expect(templates.length, 0);
      expect(probe.notifications, 1);
    });

    group('folders', () {
      setUp(() {
        // the mocks are shared across the whole file; these tests verify
        // calls and captures, which stale interactions would pollute
        for (final mock in [local, remote, config, localFolders, remoteFolders, filing]) {
          reset(mock);
        }
        templates.userId = 'u1';
        when(local.getTemplates(null)).thenAnswer((_) async => []);
        when(config.getSampleTemplates()).thenAnswer((_) async => []);
        when(local.getTemplates('u1')).thenAnswer((_) async => []);
        when(remote.getTemplates()).thenAnswer((_) async => []);
        when(localFolders.getFolders(any)).thenAnswer((_) async => []);
        when(remoteFolders.getFolders(userId: anyNamed('userId'))).thenAnswer((_) async => []);
        // the server's latest copy, which a move is sent from (#917)
        when(filing.getTemplate(any)).thenAnswer((i) async => tmpl(id: i.positionalArguments.first as String));
      });

      test('init loads the local mirror first, then replaces it with the server\'s list', () async {
        final cached = fldr(id: 'f1', name: 'Cached');
        final fresh = [fldr(id: 'f1', name: 'Renamed'), fldr(id: 'f2', name: 'New', order: 1)];
        when(localFolders.getFolders('u1')).thenAnswer((_) async => [cached]);
        when(remoteFolders.getFolders(userId: 'u1')).thenAnswer((_) async => fresh);

        await templates.init();

        expect(templates.folders.map((f) => f.name), ['Renamed', 'New']);
        // and the confirmed list is what lands in the mirror
        verify(localFolders.storeFolders(argThat(equals(fresh)), 'u1')).called(1);
      });

      test('createFolder shows a folder of its own at once, and the server has it behind (#917)', () async {
        when(remoteFolders.createFolder(userId: 'u1', folder: anyNamed('folder'))).thenAnswer(
          (inv) async => inv.namedArguments[#folder] as TemplateFolder,
        );

        final created = await templates.createFolder('Push');

        expect(created.id, isNotNull, reason: 'minted on the device');
        expect(templates.folders, [created]);
        expect(probe.notifications, 1);
        verify(localFolders.owe(created, 'u1', OwedFolder.created)).called(1);

        await templates.sendingFolders;
        verify(remoteFolders.createFolder(userId: 'u1', folder: created)).called(1);
        verify(localFolders.settle(created.id, 'u1')).called(1);
      });

      test('createFolder hands the next position to the server', () async {
        when(remoteFolders.getFolders(userId: 'u1')).thenAnswer((_) async => [fldr(id: 'f1', order: 3)]);
        await templates.init();
        when(remoteFolders.createFolder(userId: 'u1', folder: anyNamed('folder'))).thenAnswer(
          (inv) async => inv.namedArguments[#folder] as TemplateFolder,
        );

        await templates.createFolder('Pull');
        await templates.sendingFolders;

        final sent =
            verify(
                  remoteFolders.createFolder(userId: 'u1', folder: captureAnyNamed('folder')),
                ).captured.single
                as TemplateFolder;
        expect(sent.order, 4);
      });

      test('a folder made offline is kept and owed, and the next read sends it before it lists (#917)', () async {
        await templates.init();
        when(remoteFolders.createFolder(userId: 'u1', folder: anyNamed('folder'))).thenThrow(Exception('offline'));

        final created = await templates.createFolder('Push');
        await templates.sendingFolders;

        expect(templates.folders, [created]);
        verifyNever(localFolders.settle(any, any));

        when(remoteFolders.createFolder(userId: 'u1', folder: anyNamed('folder'))).thenAnswer(
          (inv) async => inv.namedArguments[#folder] as TemplateFolder,
        );
        when(remoteFolders.getFolders(userId: 'u1')).thenAnswer((_) async => [created]);
        await templates.refresh();

        expect(templates.folders.map((each) => each.id), [created.id]);
        verify(localFolders.settle(created.id, 'u1')).called(1);
      });

      test('one the account already had by its name becomes that one, what is filed in it with it (#917)', () async {
        final theirs = fldr(id: 'theirs', name: 'Push');
        when(remoteFolders.createFolder(userId: 'u1', folder: anyNamed('folder'))).thenThrow(Exception('offline'));
        when(local.getTemplates('u1')).thenAnswer((_) async => [tmpl(id: 't1')]);
        await templates.init();
        final mine = await templates.createFolder('Push');
        await templates.moveToFolder(templates.single, mine);
        await templates.sendingFolders;

        when(remoteFolders.createFolder(userId: 'u1', folder: anyNamed('folder'))).thenAnswer((_) async => theirs);
        when(remoteFolders.getFolders(userId: 'u1')).thenAnswer((_) async => [theirs]);
        when(filing.moveTemplate(any, folderId: anyNamed('folderId'))).thenAnswer(
          (inv) async => (inv.positionalArguments.first as Template).copyWith(
            folder: fldr(id: inv.namedArguments[#folderId] as String, name: 'Push'),
          ),
        );
        await templates.refresh();

        expect(templates.folders.map((each) => each.id), ['theirs']);
        expect(templates.single.folderId, 'theirs');
        verify(localFolders.adopt(mine.id, theirs, 'u1')).called(1);
        verify(filing.moveTemplate(any, folderId: 'theirs')).called(1);
      });

      test(
        'a folder deleted offline and one made by its name: the delete goes first, nothing is adopted (#917)',
        () async {
          final old = fldr(id: 'old', name: 'Push');
          when(remoteFolders.getFolders(userId: 'u1')).thenAnswer((_) async => [old]);
          await templates.init();
          when(remoteFolders.deleteFolder(userId: 'u1', folderId: 'old')).thenThrow(Exception('offline'));
          when(remoteFolders.createFolder(userId: 'u1', folder: anyNamed('folder'))).thenThrow(Exception('offline'));
          await templates.deleteFolder(old);
          final made = await templates.createFolder('Push');
          await templates.sendingFolders;
          clearInteractions(remoteFolders);

          final calls = <String>[];
          when(remoteFolders.deleteFolder(userId: 'u1', folderId: 'old')).thenAnswer((_) async => calls.add('delete'));
          when(remoteFolders.createFolder(userId: 'u1', folder: anyNamed('folder'))).thenAnswer((inv) async {
            calls.add('create');
            return inv.namedArguments[#folder] as TemplateFolder;
          });
          when(remoteFolders.getFolders(userId: 'u1')).thenAnswer((_) async => [made]);
          await templates.refresh();

          expect(calls, ['delete', 'create']);
          expect(templates.folders.map((each) => each.id), [made.id]);
          verifyNever(localFolders.adopt(any, any, any));
        },
      );

      test('a folder deleted offline unfiles what was in it through a read of the server (#917)', () async {
        final folder = fldr(id: 'f1');
        when(remoteFolders.getFolders(userId: 'u1')).thenAnswer((_) async => [folder]);
        when(local.getTemplates('u1')).thenAnswer((_) async => [tmpl(id: 't1', folder: folder)]);
        await templates.init();
        when(remoteFolders.deleteFolder(userId: 'u1', folderId: 'f1')).thenThrow(Exception('offline'));

        await templates.deleteFolder(folder);
        await templates.sendingFolders;
        verifyNever(localFolders.oweFiling(any, any));

        // the server's copy is still filed: the read lists it so
        when(remote.getTemplates()).thenAnswer((_) async => [tmpl(id: 't1', name: 'Elsewhere', folder: folder)]);
        await templates.refresh();

        expect(templates.single.folderId, isNull);
      });

      test('a template filed in a folder made offline waits for the folder (#917)', () async {
        await templates.init();
        when(remoteFolders.createFolder(userId: 'u1', folder: anyNamed('folder'))).thenThrow(Exception('offline'));
        final folder = await templates.createFolder('Push');
        await templates.sendingFolders;

        final saved = await templates.keep(tmpl(id: 't1', folder: folder));

        expect(saved.folderId, folder.id);
        verifyNever(remote.saveTemplate(any));
        verifyNever(remote.editTemplate(any));
      });

      test(
        'renamed while its create was out and the account had one by its name, theirs stays as it is (#917)',
        () async {
          await templates.init();
          final gate = Completer<TemplateFolder>();
          when(remoteFolders.createFolder(userId: 'u1', folder: anyNamed('folder'))).thenAnswer((_) => gate.future);
          when(remoteFolders.updateFolder(userId: 'u1', folderId: 'theirs', folder: anyNamed('folder'))).thenAnswer(
            (inv) async => inv.namedArguments[#folder] as TemplateFolder,
          );
          final made = await templates.createFolder('Push');
          await pumpEventQueue();

          await templates.renameFolder(made, 'Pull');
          gate.complete(fldr(id: 'theirs', name: 'Push'));
          await templates.sendingFolders;

          expect(templates.folders.map((each) => (each.id, each.name)), [('theirs', 'Push')]);
          verifyNever(remoteFolders.updateFolder(userId: 'u1', folderId: 'theirs', folder: anyNamed('folder')));
        },
      );

      test("a filing's answer is kept, filed where the device has it (#917)", () async {
        final folder = fldr(id: 'f1');
        when(localFolders.getFolders('u1')).thenAnswer((_) async => [folder]);
        when(local.getTemplates('u1')).thenAnswer((_) async => [tmpl(id: 't1', name: 'Mine')]);
        await templates.init();
        when(filing.moveTemplate(any, folderId: 'f1')).thenAnswer(
          (_) async => tmpl(id: 't1', name: 'Renamed elsewhere', folder: folder),
        );

        await templates.moveToFolder(templates.single, folder);
        await templates.sendingFolders;

        expect((templates.single.name, templates.single.folderId), ('Renamed elsewhere', 'f1'));
      });

      test("a filing's answer is not kept over a change of the template the server has yet to have (#917)", () async {
        final pending = _Owed()..owed['t1'] = tmpl(id: 't1', name: 'Before');
        final folder = fldr(id: 'f1');
        templates = Templates(
          remoteService: remote,
          service: local,
          configService: config,
          folderService: localFolders,
          remoteFolderService: remoteFolders,
          filingService: filing,
          pending: pending,
        )..userId = 'u1';
        when(localFolders.getFolders('u1')).thenAnswer((_) async => [folder]);
        when(local.getTemplates('u1')).thenAnswer((_) async => [tmpl(id: 't1', name: 'Edited here')]);
        await templates.init();
        when(filing.moveTemplate(any, folderId: 'f1')).thenAnswer(
          (_) async => tmpl(id: 't1', name: 'Before', folder: folder),
        );

        await templates.moveToFolder(templates.single, folder);
        await templates.sendingFolders;

        expect((templates.single.name, templates.single.folderId), ('Edited here', 'f1'));
      });

      test('a filing of a template made here and never sent waits for its create (#917)', () async {
        final folder = fldr(id: 'f1');
        when(localFolders.getFolders('u1')).thenAnswer((_) async => [folder]);
        when(local.getTemplates('u1')).thenAnswer((_) async => [tmpl(id: 't1')]);
        await templates.init();
        final errors = <Object>[];
        templates = Templates(
          remoteService: remote,
          service: local,
          configService: config,
          folderService: localFolders,
          remoteFolderService: remoteFolders,
          filingService: filing,
          onError: (e, {stacktrace}) => errors.add(e as Object),
        )..userId = 'u1';
        await templates.init();
        when(filing.getTemplate('t1')).thenThrow(refusedAs({'code': 'not_found'}));

        await templates.moveToFolder(templates.single, folder);
        await templates.sendingFolders;

        expect(errors, isEmpty);
        verifyNever(localFolders.settleFiling('t1'));
      });

      test('a folder deleted here unfiles, and owes unfiled, what was filed in it here and not sent (#917)', () async {
        final folder = fldr(id: 'f1');
        when(remoteFolders.getFolders(userId: 'u1')).thenAnswer((_) async => [folder]);
        when(local.getTemplates('u1')).thenAnswer((_) async => [tmpl(id: 't1')]);
        await templates.init();
        when(filing.moveTemplate(any, folderId: anyNamed('folderId'))).thenThrow(Exception('offline'));
        when(remoteFolders.deleteFolder(userId: 'u1', folderId: 'f1')).thenThrow(Exception('offline'));
        await templates.moveToFolder(templates.single, folder);
        await templates.sendingFolders;

        await templates.deleteFolder(folder);

        verify(localFolders.oweFiling('t1', null)).called(1);
        expect(templates.lookup('t1')?.folderId, isNull);
      });

      test("a filing owed after a folder's delete is where the template goes (#917)", () async {
        final gone = fldr(id: 'f1');
        final legs = fldr(id: 'f2', name: 'Legs', order: 1);
        when(remoteFolders.getFolders(userId: 'u1')).thenAnswer((_) async => [gone, legs]);
        when(local.getTemplates('u1')).thenAnswer((_) async => [tmpl(id: 't1', folder: gone)]);
        await templates.init();
        when(remoteFolders.deleteFolder(userId: 'u1', folderId: anyNamed('folderId'))).thenThrow(Exception('offline'));
        when(filing.moveTemplate(any, folderId: anyNamed('folderId'))).thenThrow(Exception('offline'));
        await templates.deleteFolder(gone);
        await templates.moveToFolder(templates.single, legs);
        await templates.sendingFolders;
        // the server's copy, still in the folder its delete has yet to reach
        when(remote.getTemplates()).thenAnswer((_) async => [tmpl(id: 't1', folder: gone)]);

        await templates.refresh();

        expect(templates.lookup('t1')?.folderId, 'f2');
      });

      test('a folder delete the gateway answers, not the API, stays owed (#917)', () async {
        final folder = fldr(id: 'f1');
        when(remoteFolders.getFolders(userId: 'u1')).thenAnswer((_) async => [folder]);
        await templates.init();
        when(remoteFolders.deleteFolder(userId: 'u1', folderId: 'f1')).thenThrow(
          refusedAs({'code': 'route_not_found'}, status: 404),
        );
        clearInteractions(localFolders);

        await templates.deleteFolder(folder);
        await templates.sendingFolders;

        verifyNever(localFolders.settle('f1', 'u1'));
      });

      test('a folder this build cannot send is skipped, and the next goes (#917)', () async {
        await templates.init();
        when(remoteFolders.createFolder(userId: 'u1', folder: anyNamed('folder'))).thenAnswer((inv) async {
          final folder = inv.namedArguments[#folder] as TemplateFolder;
          if (folder.name == 'Push') throw TypeError();
          return folder;
        });
        await templates.createFolder('Push');
        await templates.createFolder('Legs');
        await templates.sendingFolders;

        final made = verify(remoteFolders.createFolder(userId: 'u1', folder: captureAnyNamed('folder'))).captured;
        expect([for (final each in made.cast<TemplateFolder>()) each.name], containsAll(['Push', 'Legs']));
      });

      test('a folder landing tells what waited on it, and only then (#917)', () async {
        await templates.init();
        var told = 0;
        templates.onFoldersLanded = () => told++;
        when(remoteFolders.createFolder(userId: 'u1', folder: anyNamed('folder'))).thenThrow(Exception('offline'));
        final waited = await templates.createFolder('Push');
        await templates.sendingFolders;
        expect(await templates.sendOwedFolders([waited.id!]), isFalse, reason: 'a session filed in it waits');
        when(remoteFolders.createFolder(userId: 'u1', folder: anyNamed('folder'))).thenAnswer(
          (inv) async => inv.namedArguments[#folder] as TemplateFolder,
        );
        await templates.createFolder('Legs');
        await templates.sendingFolders;

        expect(told, 1, reason: 'Push landed with Legs: Push was waited on, Legs was not');
        await templates.createFolder('Arms');
        await templates.sendingFolders;
        expect(told, 1, reason: 'nothing waited on Arms');
      });

      test(
        'a folder the server refuses is taken off the device, its templates unfiled, and told once (#917)',
        () async {
          when(local.getTemplates('u1')).thenAnswer((_) async => [tmpl(id: 't1')]);
          await templates.init();
          when(remoteFolders.createFolder(userId: 'u1', folder: anyNamed('folder'))).thenThrow(
            refusedAs({'code': 'bad_request', 'reason': 'name too long'}),
          );
          when(filing.moveTemplate(any, folderId: anyNamed('folderId'))).thenAnswer(
            (inv) async => inv.positionalArguments.first as Template,
          );
          final told = <String>[];
          templates.onFolderRefused = (folder) => told.add(folder.name);

          final made = await templates.createFolder('Push');
          await templates.moveToFolder(templates.single, made);
          await templates.sendingFolders;
          await templates.sendingFolders;

          expect(templates.folders, isEmpty);
          expect(templates.single.folderId, isNull);
          expect(told, ['Push']);
          verifyNever(filing.moveTemplate(any, folderId: made.id));
        },
      );

      test('a folder owed as made that the device could not read is kept owed, not settled (#917)', () async {
        final mine = fldr(id: 'f-mine', name: 'Push');
        when(localFolders.getFolders('u1')).thenThrow(StateError('unreadable'));
        when(localFolders.owed('u1')).thenAnswer((_) async => [(mine, OwedFolder.created)]);
        await templates.init();

        await templates.sendingFolders;

        verifyNever(localFolders.settle('f-mine', any));
        verifyNever(remoteFolders.createFolder(userId: anyNamed('userId'), folder: anyNamed('folder')));
      });

      test('a read that adopts a folder still takes the rest of the server\'s list (#917)', () async {
        await templates.init();
        when(remoteFolders.createFolder(userId: 'u1', folder: anyNamed('folder'))).thenThrow(Exception('offline'));
        await templates.createFolder('Push');
        await templates.sendingFolders;
        final theirs = fldr(id: 'theirs', name: 'Push');
        when(remoteFolders.createFolder(userId: 'u1', folder: anyNamed('folder'))).thenAnswer((_) async => theirs);
        when(remoteFolders.getFolders(userId: 'u1'))
            .thenAnswer((_) async => [theirs, fldr(id: 'legs', name: 'Legs', order: 1)]);

        await templates.refresh();

        expect(templates.folders.map((each) => each.id), containsAll(['theirs', 'legs']));
      });

      for (final (shape, error, refused) in [
        ('with no answer', Exception('Connection failed'), false),
        ('a 401 a reauth could not mend', refusedAs({'code': 'unauthorized'}, status: 401), false),
        ('a timeout', TimeoutException('slow'), false),
        ('a 400', refusedAs({'code': 'bad_request'}), true),
        ('a 404', refusedAs({'code': 'not_found'}), true),
        ('a 413', refusedAs({'code': 'too_large'}, status: 413), true),
      ]) {
        test('a folder made offline and answered $shape is ${refused ? 'taken off' : 'kept owed'} (#917)', () async {
          await templates.init();
          when(remoteFolders.createFolder(userId: 'u1', folder: anyNamed('folder'))).thenThrow(error);

          final made = await templates.createFolder('Push');
          await templates.sendingFolders;

          expect(templates.folders.map((each) => each.id), refused ? isEmpty : [made.id]);
        });
      }

      test('a folder deleted sends only the delete: the server unfiles what was in it (#917)', () async {
        final folder = fldr(id: 'f1');
        when(remoteFolders.getFolders(userId: 'u1')).thenAnswer((_) async => [folder]);
        when(local.getTemplates('u1')).thenAnswer((_) async => [tmpl(id: 't1', folder: folder)]);
        await templates.init();
        when(remoteFolders.deleteFolder(userId: 'u1', folderId: 'f1')).thenAnswer((_) async {});

        await templates.deleteFolder(folder);
        await templates.sendingFolders;

        verify(remoteFolders.deleteFolder(userId: 'u1', folderId: 'f1')).called(1);
        verifyNever(filing.moveTemplate(any, folderId: anyNamed('folderId')));
        expect(templates.single.folderId, isNull);
      });

      test("a move made offline goes from the server's latest copy, not the device's (#917)", () async {
        final folder = fldr(id: 'f1');
        when(localFolders.getFolders('u1')).thenAnswer((_) async => [folder]);
        when(local.getTemplates('u1')).thenAnswer((_) async => [tmpl(id: 't1', name: 'Mine')]);
        await templates.init();
        when(filing.moveTemplate(any, folderId: anyNamed('folderId'))).thenThrow(Exception('offline'));
        await templates.moveToFolder(templates.single, folder);
        await templates.sendingFolders;
        when(filing.getTemplate('t1')).thenAnswer((_) async => tmpl(id: 't1', name: 'Edited elsewhere'));
        when(filing.moveTemplate(any, folderId: anyNamed('folderId'))).thenAnswer(
          (inv) async => (inv.positionalArguments.first as Template).copyWith(
            folder: fldr(id: inv.namedArguments[#folderId] as String, name: 'Push'),
          ),
        );

        await templates.refresh();

        final sent = verify(filing.moveTemplate(captureAny, folderId: 'f1')).captured.last as Template;
        expect(sent.name, 'Edited elsewhere');
      });

      test(
        'renamed while its create was owed, the server having made it already, the rename goes after (#917)',
        () async {
          await templates.init();
          // the server made it, the answer never came
          when(remoteFolders.createFolder(userId: 'u1', folder: anyNamed('folder'))).thenThrow(Exception('offline'));
          final made = await templates.createFolder('Push');
          await templates.sendingFolders;
          await templates.renameFolder(made, 'Pull');
          await templates.sendingFolders;
          // asked again under the new name, it answers what it has: the old one
          when(remoteFolders.createFolder(userId: 'u1', folder: anyNamed('folder'))).thenAnswer((_) async => made);
          when(remoteFolders.updateFolder(userId: 'u1', folderId: anyNamed('folderId'), folder: anyNamed('folder')))
              .thenAnswer(
                (inv) async => inv.namedArguments[#folder] as TemplateFolder,
              );

          await templates.refresh();
          await templates.sendingFolders;

          final renamed =
              verify(
                    remoteFolders.updateFolder(userId: 'u1', folderId: made.id, folder: captureAnyNamed('folder')),
                  ).captured.last
                  as TemplateFolder;
          expect(renamed.name, 'Pull');
        },
      );

      test('a folder the mirror would not take is not made in memory either (#917)', () async {
        await templates.init();
        when(localFolders.owe(any, any, any)).thenThrow(StateError('disk full'));

        await expectLater(templates.createFolder('Push'), throwsStateError);

        expect(templates.folders, isEmpty);
      });

      test('a rename the server refuses for its name is told (#917)', () async {
        final folder = fldr(id: 'f1', name: 'Push');
        final legs = fldr(id: 'f2', name: 'Legs', order: 1);
        when(remoteFolders.getFolders(userId: 'u1')).thenAnswer((_) async => [folder, legs]);
        await templates.init();
        // heart-api's answer for a name another folder has: a plain 400
        when(remoteFolders.updateFolder(userId: 'u1', folderId: 'f1', folder: anyNamed('folder'))).thenThrow(
          refusedAs({'code': 'bad_request', 'reason': 'you already have a folder called "legs"'}),
        );
        final told = <String>[];
        templates.onFolderRenameRefused = (folder) => told.add(folder.name);

        await templates.renameFolder(folder, 'legs');
        await templates.sendingFolders;

        expect(told, ['legs']);
      });

      test('a rename refused for anything else is not told as a name taken (#917)', () async {
        final folder = fldr(id: 'f1', name: 'Push');
        when(remoteFolders.getFolders(userId: 'u1')).thenAnswer((_) async => [folder]);
        await templates.init();
        when(remoteFolders.updateFolder(userId: 'u1', folderId: 'f1', folder: anyNamed('folder'))).thenThrow(
          refusedAs({'code': 'bad_request', 'reason': 'name too long'}),
        );
        final told = <String>[];
        templates.onFolderRenameRefused = (folder) => told.add(folder.name);

        await templates.renameFolder(folder, 'Legs');
        await templates.sendingFolders;

        expect(told, isEmpty);
      });

      test(
        'a rename of a folder the account no longer has takes it off the device, its templates unfiled (#917)',
        () async {
          final folder = fldr(id: 'f1', name: 'Push');
          when(remoteFolders.getFolders(userId: 'u1')).thenAnswer((_) async => [folder]);
          when(local.getTemplates('u1')).thenAnswer((_) async => [tmpl(id: 't1', folder: folder)]);
          await templates.init();
          when(remoteFolders.updateFolder(userId: 'u1', folderId: 'f1', folder: anyNamed('folder'))).thenThrow(
            refusedAs({'code': 'not_found'}),
          );
          final told = <String>[];
          templates.onFolderRefused = (folder) => told.add(folder.name);

          await templates.renameFolder(folder, 'Legs');
          await templates.sendingFolders;

          expect(templates.folders, isEmpty);
          expect(templates.lookup('t1')?.folderId, isNull);
          expect(told, isEmpty, reason: 'gone elsewhere: nothing of the device was refused');
        },
      );

      test('once gone, the templates tell nobody (#917)', () async {
        final gone = Templates(
          remoteService: remote,
          service: local,
          configService: config,
          folderService: localFolders,
          remoteFolderService: remoteFolders,
          filingService: filing,
        )..dispose();

        expect(gone.notifyListeners, returnsNormally);
      });

      test('what waits on folders waits only on its own (#917)', () async {
        await templates.init();
        when(remoteFolders.createFolder(userId: 'u1', folder: anyNamed('folder'))).thenThrow(Exception('offline'));
        final made = await templates.createFolder('Push');
        await templates.sendingFolders;

        expect(await templates.sendOwedFolders(['elsewhere']), isTrue);
        expect(await templates.sendOwedFolders([made.id!]), isFalse);
      });

      test('a template naming an exercise the server has yet to have waits, owed (#917)', () async {
        templates.namedFirst = (_) async => false;
        await templates.init();

        await templates.keep(tmpl(id: 't1'));

        verifyNever(remote.saveTemplate(any));
        verifyNever(remote.editTemplate(any));
      });

      test('deleted while its create was out and the account had one by its name, theirs stays (#917)', () async {
        when(local.getTemplates('u1')).thenAnswer((_) async => [tmpl(id: 't1')]);
        when(filing.moveTemplate(any, folderId: anyNamed('folderId'))).thenAnswer(
          (inv) async => (inv.positionalArguments.first as Template).copyWith(
            folder: fldr(id: inv.namedArguments[#folderId] as String, name: 'Push'),
          ),
        );
        await templates.init();
        final gate = Completer<TemplateFolder>();
        when(remoteFolders.createFolder(userId: 'u1', folder: anyNamed('folder'))).thenAnswer((_) => gate.future);
        when(remoteFolders.deleteFolder(userId: 'u1', folderId: anyNamed('folderId'))).thenAnswer((_) async {});
        final made = await templates.createFolder('Push');
        await templates.moveToFolder(templates.single, made);
        await pumpEventQueue();

        await templates.deleteFolder(made);
        gate.complete(fldr(id: 'theirs', name: 'Push'));
        await templates.sendingFolders;

        expect(templates.folders.map((each) => each.id), ['theirs']);
        expect(templates.single.folderId, 'theirs', reason: 'what the device filed is filed in theirs');
        verifyNever(remoteFolders.deleteFolder(userId: 'u1', folderId: 'theirs'));
      });

      test('renameFolder refreshes the copy every filed template nests, and is sent behind', () async {
        final folder = fldr(id: 'f1', name: 'Push');
        when(remoteFolders.getFolders(userId: 'u1')).thenAnswer((_) async => [folder]);
        when(local.getTemplates('u1')).thenAnswer((_) async => [tmpl(id: 't1', folder: folder)]);
        await templates.init();
        when(
          remoteFolders.updateFolder(userId: 'u1', folderId: 'f1', folder: anyNamed('folder')),
        ).thenAnswer((inv) async => inv.namedArguments[#folder] as TemplateFolder);

        final renamed = await templates.renameFolder(folder, 'Legs');

        expect(templates.folders.single.name, 'Legs');
        expect(templates.single.folder?.name, 'Legs');
        verify(localFolders.owe(renamed, 'u1', OwedFolder.edited)).called(1);
        await templates.sendingFolders;
        verify(remoteFolders.updateFolder(userId: 'u1', folderId: 'f1', folder: renamed)).called(1);
        verify(localFolders.settle('f1', 'u1')).called(1);
      });

      test('deleteFolder unfiles its templates at once, and tells the server behind', () async {
        final folder = fldr(id: 'f1');
        when(remoteFolders.getFolders(userId: 'u1')).thenAnswer((_) async => [folder]);
        when(local.getTemplates('u1')).thenAnswer((_) async => [tmpl(id: 't1', folder: folder)]);
        await templates.init();

        when(remoteFolders.deleteFolder(userId: 'u1', folderId: 'f1')).thenAnswer((_) async {});

        await templates.deleteFolder(folder);

        expect(templates.folders, isEmpty);
        expect(templates.single.folder, isNull);
        verify(localFolders.owe(folder, 'u1', OwedFolder.deleted)).called(1);
        await templates.sendingFolders;
        verify(remoteFolders.deleteFolder(userId: 'u1', folderId: 'f1')).called(1);
        verify(localFolders.settle('f1', 'u1')).called(1);
      });

      test('moveToFolder files at once, and the server has it behind', () async {
        final folder = fldr(id: 'f1');
        final template = tmpl(id: 't1', name: 'Push day');
        when(localFolders.getFolders('u1')).thenAnswer((_) async => [folder]);
        when(local.getTemplates('u1')).thenAnswer((_) async => [template]);
        await templates.init();
        when(filing.moveTemplate(any, folderId: 'f1')).thenAnswer(
          (_) async => tmpl(id: 't1', name: 'Push day', folder: folder),
        );

        await templates.moveToFolder(template, folder);

        expect(templates.single.folderId, 'f1');
        verify(localFolders.oweFiling('t1', 'f1')).called(1);
        await templates.sendingFolders;
        verify(filing.moveTemplate(any, folderId: 'f1')).called(1);
        verify(localFolders.settleFiling('t1')).called(1);
      });

      test('a move made offline stays where the device put it through a read of the server (#917)', () async {
        final folder = fldr(id: 'f1');
        final template = tmpl(id: 't1');
        when(localFolders.getFolders('u1')).thenAnswer((_) async => [folder]);
        when(remoteFolders.getFolders(userId: 'u1')).thenAnswer((_) async => [folder]);
        when(local.getTemplates('u1')).thenAnswer((_) async => [template]);
        await templates.init();
        when(filing.moveTemplate(any, folderId: 'f1')).thenThrow(Exception('offline'));

        await templates.moveToFolder(template, folder);
        await templates.sendingFolders;
        // the server's copy is unfiled still
        when(remote.getTemplates()).thenAnswer((_) async => [tmpl(id: 't1', name: 'Changed elsewhere')]);
        await templates.refresh();

        expect(templates.single.folderId, 'f1');
        verifyNever(localFolders.settleFiling(any));
      });

      test('moving a template to where it already is does nothing', () async {
        final folder = fldr(id: 'f1');
        final template = tmpl(id: 't1', folder: folder);
        when(localFolders.getFolders('u1')).thenAnswer((_) async => [folder]);
        when(local.getTemplates('u1')).thenAnswer((_) async => [template]);
        await templates.init();

        await templates.moveToFolder(template, folder);

        verifyNever(filing.moveTemplate(any, folderId: anyNamed('folderId')));
      });

      test('templatesIn groups by folder, null meaning unfiled', () async {
        final folder = fldr(id: 'f1');
        final filed = tmpl(id: 't1', folder: folder);
        final unfiled = tmpl(id: 't2', order: 1);
        when(localFolders.getFolders('u1')).thenAnswer((_) async => [folder]);
        when(local.getTemplates('u1')).thenAnswer((_) async => [filed, unfiled]);
        await templates.init();

        expect(templates.templatesIn(folder), [filed]);
        expect(templates.templatesIn(null), [unfiled]);
      });

      test('onSignOut clears the folders too', () async {
        when(remoteFolders.getFolders(userId: 'u1')).thenAnswer((_) async => [fldr()]);
        await templates.init();
        expect(templates.folders, isNotEmpty);

        templates.onSignOut();

        expect(templates.folders, isEmpty);
      });
    });
  });

  group('Templates with Provider (widget)', () {
    testWidgets('of(context) returns the same instance as provided', (tester) async {
      final provided = Templates(
        remoteService: MockRemoteTemplateService(),
        service: MockTemplateService(),
        configService: MockRemoteConfigService(),
        folderService: MockLocalTemplateFolderService(),
        remoteFolderService: MockApiTemplateFolderService(),
        filingService: MockRemoteTemplateFilingService(),
      );
      late Templates fromOf;

      await tester.pumpWidget(
        ChangeNotifierProvider<Templates>.value(
          value: provided,
          child: Builder(
            builder: (context) {
              fromOf = Templates.of(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      expect(identical(fromOf, provided), isTrue);
    });

    testWidgets('watch(context) rebuilds on notifyListeners for save/delete', (tester) async {
      final remote = MockRemoteTemplateService();
      final local = MockTemplateService();
      final provided = Templates(
        remoteService: remote,
        service: local,
        configService: MockRemoteConfigService(),
        folderService: MockLocalTemplateFolderService(),
        remoteFolderService: MockApiTemplateFolderService(),
        filingService: MockRemoteTemplateFilingService(),
      );
      when(
        local.startTemplate(order: anyNamed('order'), userId: anyNamed('userId')),
      ).thenAnswer((_) async => Template.empty(id: 'e1', order: 1));
      when(remote.saveTemplate(any)).thenAnswer((inv) async => inv.positionalArguments.first as Template);

      var builds = 0;
      Widget consumer() {
        return Builder(
          builder: (context) {
            // Subscribe
            final len = Templates.watch(context).length;
            builds++;
            return Text('len=$len', textDirection: TextDirection.ltr);
          },
        );
      }

      await tester.pumpWidget(
        ChangeNotifierProvider<Templates>.value(
          value: provided,
          child: consumer(),
        ),
      );

      final initialBuilds = builds;
      expect(initialBuilds, 1);

      // saveEditable notifies
      await provided.add(ex('Push Up'));
      await provided.saveEditable();
      await tester.pump();
      expect(builds, initialBuilds + 1);

      // delete notifies
      final t = provided.first;
      when(local.deleteTemplate(t.id)).thenAnswer((_) async {});
      when(remote.deleteTemplate(t.id)).thenAnswer((_) async => true);
      await provided.delete(t);
      await tester.pump();
      expect(builds, initialBuilds + 2);

      expect(find.byType(Text), findsOneWidget);
    });
  });
}

class _Shared implements SharedSessions {
  final int revision;
  final lost = <Template>[];

  new({required this.revision});

  @override
  int? baseRevisionOf(Template session) {
    return switch (session.programId) {
      String() => revision,
      null => null,
    };
  }

  @override
  Future<void> beaten(Template mine) async => lost.add(mine);
}

/// The templates whose change the server has yet to have (#917).
class _Owed implements PendingTemplateService {
  final owed = <String, Template?>{};

  @override
  Future<Map<String, Template?>> getPending(String userId) async => Map.of(owed);

  @override
  Future<void> markPending(String templateId, Template base) async => owed.putIfAbsent(templateId, () => base);

  @override
  Future<void> clearPending(String templateId) async => owed.remove(templateId);
}
