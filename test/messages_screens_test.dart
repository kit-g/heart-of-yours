import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:feedback/feedback.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart/core/env/config.dart';
import 'package:heart/presentation/widgets/message_text.dart';
import 'package:heart/presentation/routes/coaching/coaching.dart';
import 'package:heart/presentation/routes/messages/messages.dart';
import 'package:heart/presentation/widgets/buttons.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart/presentation/widgets/responsive/responsive_builder.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import 'support/harness.dart';

/// Coaching messages on screen (#556): a conversation in the server's order,
/// writing in it, and a coach's inbox beside the open one on a wide pane.
void main() {
  late _Server server;
  late _Store store;
  late _Cipher cipher;
  late Messages messages;
  late Preferences preferences;
  late _Connections connections;
  late Coaching coaching;
  late RecordedAnalytics recorded;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    preferences = Preferences();
    await preferences.init();
    server = _Server();
    store = _Store();
    cipher = _Cipher();
    connections = _Connections();
    coaching = Coaching(
      service: connections,
      remote: RemoteAccess(hasToken: () => true)..account = true,
    );
    await coaching.load();
    recorded = RecordedAnalytics();
    messages = Messages(
      service: server,
      local: store,
      cipher: cipher,
      remote: RemoteAccess(hasToken: () => true)..account = true,
      analytics: Analytics(service: recorded),
      roleFor: (thread) => coaching.all.where((each) => each.connectionId == thread.connectionId).firstOrNull?.role,
    )..userId = 'whiskers';
  });

  Future<void> pump(WidgetTester tester, Widget child, {Size size = const Size(400, 800)}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<Messages>.value(value: messages),
          ChangeNotifierProvider<Preferences>.value(value: preferences),
          ChangeNotifierProvider<Coaching>.value(value: coaching),
          // app-wide in the app; never read here, so it asks its service nothing
          ChangeNotifierProvider<Roster>(create: (_) => Roster(service: _NoRoster())),
          Provider<Analytics>.value(value: Analytics(service: recorded)),
          Provider<AppConfig>.value(value: AppConfig.test()),
        ],
        child: MaterialApp(
          localizationsDelegates: localizationsDelegates,
          supportedLocales: L.supportedLocales,
          home: LayoutProvider(currentStack: 0, builder: (_, _, _) => child),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('a conversation says beta beside the name, and feedback never pictures what was said', (tester) async {
    server.items = [_item('i1', 'Between the two of us', sender: 'muffin', cursor: 'c1')];
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<Messages>.value(value: messages),
          ChangeNotifierProvider<Preferences>.value(value: preferences),
          ChangeNotifierProvider<Coaching>.value(value: coaching),
          // app-wide in the app; never read here, so it asks its service nothing
          ChangeNotifierProvider<Roster>(create: (_) => Roster(service: _NoRoster())),
          ChangeNotifierProvider<Auth>.value(value: _Auth()),
          Provider<Analytics>.value(value: Analytics(service: recorded)),
          Provider<AppConfig>.value(value: AppConfig.test(allowsFeedbackFeature: true)),
        ],
        child: BetterFeedback(
          child: MaterialApp(
            localizationsDelegates: localizationsDelegates,
            supportedLocales: L.supportedLocales,
            home: LayoutProvider(currentStack: 0, builder: (_, _, _) => const ThreadPage(connectionId: 'c-muffin')),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(AppKeys.betaTag), findsOneWidget);
    final words = find.byKey(AppKeys.message('i1'));
    expect(words, findsOneWidget);
    bool hidden() => tester
        .widgetList<Opacity>(find.descendant(of: words, matching: find.byType(Opacity)))
        .any((each) => each.opacity == 0);
    expect(hidden(), isFalse);

    BetterFeedback.of(tester.element(words)).show((_) {});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(hidden(), isTrue, reason: 'the capture goes to the server, which never reads a message');
  });

  testWidgets('a message about something this device doesn\'t hold says what kind, and opens nothing', (tester) async {
    server.items = [
      _item('i1', 'That third set?', sender: 'whiskers', cursor: 'c1', subjectType: 'exercise_set', subjectId: 's3'),
      _item('i2', 'Ok', sender: 'muffin', cursor: 'c2', subjectType: 'workout', subjectId: 'w9'),
      _item('i3', 'Later kinds', sender: 'muffin', cursor: 'c3', subjectType: 'skip', subjectId: 'k1'),
    ];
    var opened = 0;

    await pump(
      tester,
      ThreadPage(connectionId: 'c-muffin', onOpenWorkout: (client: (_) => opened++, own: (_) => opened++)),
    );

    expect(find.text('About a set'), findsOneWidget);
    expect(find.text('About a workout'), findsOneWidget);
    expect(find.byKey(AppKeys.messageSubject), findsNWidgets(2), reason: "a kind this build doesn't know shows none");
    // quoted inside its bubble, which keeps its round corners: one shape,
    // not a tab on top of another box
    for (final id in ['i1', 'i2']) {
      final bubble = find.descendant(
        of: find.byKey(AppKeys.message(id)),
        matching: find.ancestor(of: find.byType(MessageText), matching: find.byType(DecoratedBox)),
      );
      expect(find.descendant(of: bubble.first, matching: find.byKey(AppKeys.messageSubject)), findsOneWidget);
      final radius = (tester.widget<DecoratedBox>(bubble.first).decoration as BoxDecoration).borderRadius!.resolve(
        .ltr,
      );
      expect([radius.topLeft, radius.topRight], everyElement(isNot(Radius.zero)));
    }
    // short words under a longer quote: the bubble is the quote's width, and
    // the words are given all of it, so their time ends at the far edge
    final short = find.descendant(
      of: find.byKey(AppKeys.message('i2')),
      matching: find.ancestor(of: find.byType(MessageText), matching: find.byType(DecoratedBox)),
    );
    final box = tester.getRect(short.first);
    final quote = tester.getRect(find.descendant(of: short.first, matching: find.byKey(AppKeys.messageSubject)));
    final text = tester.getRect(find.descendant(of: short.first, matching: find.byType(MessageText)));
    expect(quote.width, box.width);
    expect(text.right, box.right - 12);
    expect(text.left, box.left + 14);
    expect(
      find.descendant(of: find.byKey(AppKeys.messageSubject), matching: find.byType(QuietButton), matchRoot: true),
      findsNothing,
    );
    expect(opened, 0);
  });

  testWidgets('what the next message is about sits over the box, goes with it, and can be let go', (tester) async {
    messages.writeAbout('c-muffin', const MessageSubject(.workout, 'w1'));
    await pump(tester, const ThreadPage(connectionId: 'c-muffin'));

    expect(find.byKey(AppKeys.messageAbout), findsOneWidget);
    expect(find.text('About a workout'), findsOneWidget);
    await tester.enterText(find.byKey(AppKeys.messageBox), 'Felt heavy');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(AppKeys.messageSend));
    await tester.pumpAndSettle();

    expect(server.subjects, ['workout w1']);
    expect(find.byKey(AppKeys.messageAbout), findsNothing, reason: 'said: the next is about nothing in particular');

    messages.writeAbout('c-muffin', const MessageSubject(.exerciseSet, 's1'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Not about this'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(AppKeys.messageBox), 'Anyway');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(AppKeys.messageSend));
    await tester.pumpAndSettle();

    expect(server.subjects, ['workout w1'], reason: 'let go before it was said');
  });

  testWidgets("a conversation reads oldest to newest, and says what couldn't be opened", (tester) async {
    server.items = [
      _item('i1', 'Squats?', sender: 'whiskers', cursor: 'c1'),
      _item('i2', 'Heavy, but good', sender: 'muffin', cursor: 'c2'),
      _item('i3', 'locked', sender: 'muffin', cursor: 'c3'),
    ];

    await pump(tester, const ThreadPage(connectionId: 'c-muffin'));

    expect(find.text('Muffin'), findsOneWidget, reason: "the page is titled with who it's with");
    final first = tester.getTopLeft(_message('Squats?'));
    final second = tester.getTopLeft(_message('Heavy, but good'));
    expect(first.dy, lessThan(second.dy));
    // under the test font each letter is as wide as it is tall: short words keep the bubbles apart
    expect(second.dx, lessThan(first.dx), reason: "theirs sit left, the coach's own right");
    expect(_message('Locked message'), findsOneWidget);
    expect(server.calls, contains('read t1 c3'));
  });

  group('locked messages', () {
    late _Keys keys;
    late _Auth auth;

    setUp(() {
      keys = _Keys();
      auth = _Auth();
      preferences.setFeature(.yourCoach, on: true);
    });

    Future<void> open(
      WidgetTester tester, {
      List<String> from = const ['muffin'],
      String words = 'locked',
      Size size = const Size(400, 800),
      double textScale = 1,
      EdgeInsets insets = .zero,
    }) async {
      server.items = [
        for (final (index, sender) in from.indexed) _item('i$index', words, sender: sender, cursor: 'c$index'),
      ];
      await pump(
        tester,
        MultiProvider(
          providers: [
            ChangeNotifierProvider<DeviceKeys>.value(value: keys),
            ChangeNotifierProvider<Auth>.value(value: auth),
            Provider<AppConfig>.value(value: AppConfig.test(appLink: 'heart-of.me')),
          ],
          child: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: .linear(textScale), viewInsets: insets),
              child: const ThreadPage(connectionId: 'c-muffin'),
            ),
          ),
        ),
        size: size,
      );
    }

    final line = find.byKey(AppKeys.messagesLockedLine);
    final copy = find.byKey(AppKeys.messagesCopyDevicesLink);

    void expectSaid(String words, {bool buttons = false}) {
      expect(find.descendant(of: line, matching: find.text(words)), findsOneWidget);
      expect(copy, buttons ? findsOneWidget : findsNothing);
    }

    testWidgets('say once what opens them, with the way there, where another device has to approve', (tester) async {
      keys.others = {'tablet': .unverified};
      await open(tester, from: ['muffin', 'muffin', 'whiskers']);

      expect(_message('Locked message'), findsNWidgets(3));
      expectSaid(
        "This device can't open some messages yet. Approve it from another device where you use Heart.",
        buttons: true,
      );
      final newest = tester.getBottomLeft(_message('Locked message').first).dy;
      expect(tester.getTopLeft(line).dy, greaterThanOrEqualTo(newest), reason: 'after the newest of them');
      expect(
        find.descendant(of: find.byKey(AppKeys.thread), matching: line),
        findsOneWidget,
        reason: 'and scrolls away',
      );
    });

    testWidgets('on an approved device open when their writer is there', (tester) async {
      keys.others = {'tablet': .pinned};
      await open(tester);
      expectSaid('Some messages will open when Muffin next opens Heart.');
    });

    testWidgets("with no other device open when their writer is there, and one's own never", (tester) async {
      await open(tester);
      expectSaid('Some messages will open when Muffin next opens Heart.');

      await tester.pumpWidget(const SizedBox());
      store.items.clear();
      await open(tester, from: ['whiskers']);
      // nothing left that held them: not shown, and nothing said (#756)
      expect(line, findsNothing);
      expect(_message('Locked message'), findsNothing);
    });

    testWidgets("one's own with no device left are left out, and the other person's stay with their line (#756)", (
      tester,
    ) async {
      await open(tester, from: ['whiskers', 'muffin', 'whiskers']);

      expect(_message('Locked message'), findsOneWidget);
      expectSaid('Some messages will open when Muffin next opens Heart.');
    });

    testWidgets("one's own that will never open aren't drawn for a moment while keys are looked for (#756)", (
      tester,
    ) async {
      cipher.holdReceive = Completer();
      await open(tester, from: ['whiskers', 'muffin', 'whiskers']);
      // before anything was looked for: only the other person's
      expect(_message('Locked message'), findsOneWidget);

      cipher.holdReceive!.complete();
      await tester.pumpAndSettle();
      expect(_message('Locked message'), findsOneWidget);
    });

    testWidgets("one's own wait, undrawn, until the account's devices are known (#756)", (tester) async {
      keys
        ..read = false
        ..fails = true
        ..others = {'tablet': .pinned};
      await open(tester, from: ['whiskers', 'muffin']);
      expect(_message('Locked message'), findsOneWidget);

      keys.fails = false;
      await keys.devicesOf('whiskers');
      await tester.pumpAndSettle();
      // another device holds them: shown, with what opens them
      expect(_message('Locked message'), findsNWidgets(2));
    });

    testWidgets('a page of nothing but messages left out still leads to the earlier ones, and says nothing of an '
        'empty conversation (#756)', (tester) async {
      server.more = 'c0';
      await open(tester, from: ['whiskers', 'whiskers']);

      expect(_message('Locked message'), findsNothing);
      expect(find.text('No messages yet'), findsNothing);
      expect(find.text('Earlier messages'), findsOneWidget);
    });

    testWidgets("over, a key no device of the account's can pass on is said to be gone, whoever else is there "
        '(#756)', (tester) async {
      connections.status = .severed;
      await coaching.load();
      keys.others = {'tablet': .pinned};
      await open(tester, words: 'unpassable');
      expectSaid("Some messages can't be opened any more.");
    });

    testWidgets("of one's own wait for the other device once it let this one in", (tester) async {
      keys.others = {'tablet': .pinned};
      await open(tester, from: ['whiskers']);
      expectSaid('Some messages will open when your other device is next online.');
    });

    testWidgets('of a person with no name are said without one', (tester) async {
      server.name = null;
      keys.others = {'tablet': .pinned};
      await open(tester);
      expectSaid('Some messages will open when the other person next opens Heart.');
    });

    testWidgets("need nothing approved on a student's side", (tester) async {
      connections.role = .student;
      await coaching.load();
      keys.others = {'tablet': .unverified};
      await open(tester);
      expectSaid('Some messages will open when Muffin next opens Heart.');
    });

    testWidgets("a student's own name for their coach is who the conversation is with (#753)", (tester) async {
      connections
        ..role = .student
        ..given = 'Whiskers';
      await coaching.load();
      keys.others = {'tablet': .unverified};
      await open(tester);
      expectSaid('Some messages will open when Whiskers next opens Heart.');
    });

    testWidgets('a name taken back is gone from the conversation, though its thread still holds it (#753)', (
      tester,
    ) async {
      // the thread was read while the name stood; the connection is what
      // the take-back changed
      server.name = 'Coach W';
      connections
        ..role = .student
        ..goesBy = 'Whiskers';
      await coaching.load();
      keys.others = {'tablet': .unverified};
      await open(tester);
      expectSaid('Some messages will open when Whiskers next opens Heart.');
    });

    testWidgets("a coach with no name anywhere is theirs since when, in the conversation's title (#753)", (
      tester,
    ) async {
      server.name = null;
      connections.role = .student;
      await coaching.load();
      await open(tester);
      final since = DateFormat.yMMMd('en').format(DateTime.utc(2026, 11, 7).toLocal());
      expect(find.text('Coach since $since'), findsWidgets);
    });

    testWidgets("in a conversation that is over open from the account's own device, and never with none (#756)", (
      tester,
    ) async {
      connections.status = .severed;
      await coaching.load();
      keys.others = {'tablet': .pinned};
      await open(tester);
      expectSaid('Some messages will open when your other device is next online.');

      await tester.pumpWidget(const SizedBox());
      store.items.clear();
      keys.others = {};
      await open(tester);
      expectSaid("Some messages can't be opened any more.");
    });

    /// What stands where the box would be on a device with no place among
    /// the account's, said once: not also beside the locked messages.
    void expectNoPlace(String words, {bool link = false}) {
      final notice = find.byKey(AppKeys.messagesNoPlace);
      expect(find.descendant(of: notice, matching: find.text(words)), findsOneWidget);
      expect(find.byKey(AppKeys.messageBox), findsNothing, reason: 'what it wrote would only wait');
      expect(line, findsNothing, reason: 'said once');
      expect(copy, link ? findsOneWidget : findsNothing);
    }

    testWidgets('on a device waiting for a place the box gives way to why, and no link is offered: it removes one '
        'itself (#750)', (tester) async {
      keys
        ..status = .waiting
        ..others = {'tablet': .pinned};
      await open(tester, from: ['muffin', 'whiskers']);
      expectNoPlace(
        "This device can't send or open messages yet: your account has as many devices as it can hold. "
        'Remove one you no longer use in Your devices.',
      );
    });

    testWidgets('with nowhere even to wait, send the person to another device, with the link for it (#750)', (
      tester,
    ) async {
      keys
        ..status = .full
        ..others = {'tablet': .pinned};
      await open(tester, from: ['muffin', 'whiskers']);
      expectNoPlace(
        "This device can't send or open messages yet: your account has as many devices as it can hold. "
        'Remove one you no longer use from another of your devices.',
        link: true,
      );
    });

    testWidgets('on a device the account removed say so, with no link (#750)', (tester) async {
      keys.status = .removed;
      await open(tester, from: ['muffin', 'whiskers']);
      expectNoPlace(
        "This device was removed from your account and can't send or open messages. Use it again from Your devices.",
      );
    });

    testWidgets('at the largest text on a small phone it scrolls, and leaves the messages their room', (
      tester,
    ) async {
      keys
        ..status = .full
        ..others = {'tablet': .pinned};
      await open(tester, from: ['muffin', 'whiskers'], size: const Size(360, 640), textScale: 2);

      expect(tester.takeException(), isNull, reason: 'nothing overflows');
      final notice = tester.getSize(find.byKey(AppKeys.messagesNoPlace));
      expect(notice.height, lessThanOrEqualTo(220));
      expect(tester.getSize(find.byKey(AppKeys.thread)).height, greaterThan(100));
      await tester.ensureVisible(copy);
      expect(copy.hitTestable(), findsOneWidget, reason: 'the link is reached by scrolling the notice');
    });

    testWidgets('with nothing locked to say it beside, a device with no place still has no box', (tester) async {
      // a message written here was sealed for nobody and hung as "Not sent
      // yet", with no word of why
      keys.status = .waiting;
      store.items.clear();
      await open(tester, from: []);
      expectNoPlace(
        "This device can't send or open messages yet: your account has as many devices as it can hold. "
        'Remove one you no longer use in Your devices.',
      );
    });

    testWidgets("over, with only the other person's locked, a place still opens them (#750, #756)", (tester) async {
      connections.status = .severed;
      await coaching.load();
      keys
        ..status = .full
        ..others = {'tablet': .pinned};
      await open(tester);
      expect(
        find.textContaining("This device can't send or open messages yet: your account has as many devices"),
        findsOneWidget,
      );
    });

    testWidgets('where no keys are kept open on a phone', (tester) async {
      keys.supported = false;
      keys.others = {'tablet': .unverified};
      await open(tester);
      expectSaid('Messages open on your phone, in the Heart app.');
    });

    testWidgets('read the devices once, and say nothing until that is done, or where it fails', (tester) async {
      keys
        ..read = false
        ..fails = true
        ..others = {'tablet': .unverified};
      await open(tester);
      expect(line, findsNothing);
      expect(keys.reads, 1);
      await messages.refresh('t1');
      await tester.pumpAndSettle();
      expect(keys.reads, 1, reason: 'not again for each read of the conversation');

      await tester.pumpWidget(const SizedBox());
      keys.fails = false;
      await open(tester);
      expect(keys.reads, 2);
      expect(line, findsOneWidget);
    });

    testWidgets('are read for only once the keys run', (tester) async {
      keys
        ..read = false
        ..status = .off
        ..others = {'tablet': .unverified};
      await open(tester);
      expect(keys.reads, 0);

      keys.running();
      await tester.pumpAndSettle();
      expect(keys.reads, 1);
      expect(line, findsOneWidget);
    });

    testWidgets('say nothing while their keys are still looked for', (tester) async {
      keys.others = {'tablet': .pinned};
      cipher.holdReceive = Completer();
      await open(tester);
      expect(_message('Locked message'), findsOneWidget);
      expect(line, findsNothing);

      cipher.holdReceive!.complete();
      await tester.pumpAndSettle();
      expect(line, findsOneWidget);
    });

    testWidgets('leave the box in reach at large text over the keyboard', (tester) async {
      keys.others = {'tablet': .unverified};
      await open(
        tester,
        size: const Size(320, 640),
        textScale: 2,
        insets: const EdgeInsets.only(bottom: 300),
      );
      expect(tester.takeException(), isNull);
      expect(tester.getBottomLeft(find.byKey(AppKeys.messageSend)).dy, lessThanOrEqualTo(340));
      expect(find.byKey(AppKeys.messageBox).hitTestable(), findsOneWidget);
    });

    testWidgets('give the link to Your devices, for the other device', (tester) async {
      keys.others = {'tablet': .unverified};
      final copied = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String);
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await open(tester);
      await tester.tap(copy);
      await tester.pumpAndSettle();
      expect(copied, ['https://heart-of.me/profile/settings/devices']);
    });

    testWidgets('are not spoken of where everything opens', (tester) async {
      server.items = [_item('i1', 'Squats?', sender: 'whiskers', cursor: 'c1')];
      await open(tester, from: []);
      expect(line, findsNothing);
    });
  });

  testWidgets('a long press copies what was said; one that never opened offers nothing', (tester) async {
    server.items = [
      _item('i1', 'Squats?', sender: 'whiskers', cursor: 'c1'),
      _item('i2', 'locked', sender: 'muffin', cursor: 'c2'),
    ];
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await pump(tester, const ThreadPage(connectionId: 'c-muffin'));

    await tester.longPress(_message('Locked message'));
    await tester.pumpAndSettle();
    expect(find.text('Copy'), findsNothing);

    await tester.longPress(_message('Squats?'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Copy'));
    await tester.pumpAndSettle();

    expect(copied, ['Squats?']);
    expect(find.text('Copied to clipboard'), findsOneWidget);
  });

  group('reactions (#580)', () {
    testWidgets('a long press cheers what the other person wrote, beside the bubble, and takes it back', (
      tester,
    ) async {
      server.items = [
        _item('i1', 'Did all five', sender: 'muffin', cursor: 'c1'),
        _item('i2', 'Mine', sender: 'whiskers', cursor: 'c2'),
      ];
      await pump(tester, const ThreadPage(connectionId: 'c-muffin'));
      final before = tester.getRect(_message('Did all five'));
      final next = tester.getRect(_message('Mine'));

      // one's own words are not one's to cheer
      await tester.longPress(_message('Mine'));
      await tester.pumpAndSettle();
      expect(find.byKey(AppKeys.messageCheer), findsNothing);
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();

      await tester.longPress(_message('Did all five'));
      await tester.pumpAndSettle();
      expect(find.text('Cheer'), findsOneWidget);
      await tester.tap(find.byKey(AppKeys.messageCheer));
      await tester.pumpAndSettle();

      expect(server.posted, ['sealed:cheer']);
      expect(server.subjects, ['message i1']);
      expect(find.byKey(AppKeys.messageCheered('i1')), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('You cheered this')), findsOneWidget);
      expect(tester.getRect(_message('Did all five')), before, reason: 'the mark takes the room beside the bubble');
      expect(tester.getRect(_message('Mine')), next);
      expect(recorded.of('reaction_left').single, {'target': 'message'});

      await tester.longPress(_message('Did all five'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Take back your cheer'));
      await tester.pumpAndSettle();

      expect(server.posted.last, 'sealed:');
      expect(find.byKey(AppKeys.messageCheered('i1')), findsNothing);
    });

    testWidgets('one the other person left shows on the message, named, and is no message itself', (tester) async {
      server.items = [
        _item('i1', 'Skip the warm-up', sender: 'whiskers', cursor: 'c1'),
        _item('r1', 'cheer', sender: 'muffin', cursor: 'c2', kind: 'reaction', subjectType: 'message', subjectId: 'i1'),
      ];
      await pump(tester, const ThreadPage(connectionId: 'c-muffin'));

      expect(_message('cheer'), findsNothing);
      expect(find.byKey(AppKeys.messageCheered('i1')), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('Muffin cheered this')), findsOneWidget);
    });

    testWidgets('a conversation that takes nothing more offers no cheer', (tester) async {
      server.items = [_item('i1', 'Did all five', sender: 'muffin', cursor: 'c1')];
      connections.status = .severed;
      await coaching.load();
      await pump(tester, const ThreadPage(connectionId: 'c-muffin'));

      await tester.longPress(_message('Did all five'));
      await tester.pumpAndSettle();

      expect(find.text('Copy'), findsOneWidget);
      expect(find.byKey(AppKeys.messageCheer), findsNothing);
    });
  });

  testWidgets('a day of messages opens under its heading', (tester) async {
    final now = DateTime.now();
    server.items = [
      _item('i1', 'Squats?', sender: 'whiskers', cursor: 'c1', at: now.subtract(const Duration(days: 1))),
      _item('i2', 'Heavy', sender: 'muffin', cursor: 'c2', at: now),
    ];

    await pump(tester, const ThreadPage(connectionId: 'c-muffin'));

    expect(find.text('Yesterday'), findsOneWidget);
    expect(find.text('Today'), findsOneWidget);
  });

  testWidgets('a message written goes out, and the box empties', (tester) async {
    await pump(tester, const ThreadPage(connectionId: 'c-muffin'));
    expect(find.text('No messages yet'), findsOneWidget);

    await tester.enterText(find.byKey(AppKeys.messageBox), 'Deload this week');
    await tester.pump();
    await tester.tap(find.byKey(AppKeys.messageSend));
    await tester.pumpAndSettle();

    expect(server.posted, ['sealed:Deload this week']);
    expect(_message('Deload this week'), findsOneWidget);
    expect(recorded.of('message_sent'), [
      {'role': 'coach'},
    ], reason: "the writer's side, never the words");
    expect(tester.widget<TextField>(find.byKey(AppKeys.messageBox)).controller!.text, isEmpty);
  });

  testWidgets("one that can't be sealed stays in the box, and says so", (tester) async {
    cipher.sealFails = true;
    await pump(tester, const ThreadPage(connectionId: 'c-muffin'));

    await tester.enterText(find.byKey(AppKeys.messageBox), 'Hello');
    await tester.pump();
    await tester.tap(find.byKey(AppKeys.messageSend));
    await tester.pumpAndSettle();

    expect(tester.widget<TextField>(find.byKey(AppKeys.messageBox)).controller!.text, 'Hello');
    expect(find.text("Couldn't send that. Your words are still here."), findsOneWidget);
    expect(recorded.of('message_sent'), isEmpty, reason: 'nothing was kept, so nothing was sent');
  });

  testWidgets('what was being written survives the screen closing', (tester) async {
    await pump(tester, const ThreadPage(connectionId: 'c-muffin'));
    await tester.enterText(find.byKey(AppKeys.messageBox), 'half a tho');
    await tester.pump();

    await pump(tester, const SizedBox());
    await pump(tester, const ThreadPage(connectionId: 'c-muffin'));

    expect(tester.widget<TextField>(find.byKey(AppKeys.messageBox)).controller!.text, 'half a tho');
  });

  testWidgets('a closed conversation has no box, and says why', (tester) async {
    server.closed = true;
    await pump(tester, const ThreadPage(connectionId: 'c-muffin'));
    await tester.enterText(find.byKey(AppKeys.messageBox), 'Still there?');
    await tester.pump();

    await tester.tap(find.byKey(AppKeys.messageSend));
    await tester.pumpAndSettle();

    expect(find.byKey(AppKeys.messageBox), findsNothing);
    expect(find.text('This conversation takes no new messages.'), findsOneWidget);
    expect(find.text('Not sent'), findsOneWidget);
  });

  testWidgets('a wide inbox opens the conversation beside the list', (tester) async {
    server.items = [_item('i1', 'Morning!', sender: 'muffin', cursor: 'c1')];
    final opened = <String>[];

    await pump(
      tester,
      CoachMessagesPage(onYourTraining: () {}, onOpen: opened.add),
      size: const Size(1000, 800),
    );
    expect(find.text('Pick a conversation'), findsOneWidget);
    expect(find.text('2'), findsOneWidget, reason: 'the unread count');

    await tester.tap(find.byKey(AppKeys.inboxThread('t1')));
    await tester.pumpAndSettle();

    expect(opened, isEmpty, reason: 'no page of its own');
    expect(_message('Morning!'), findsOneWidget);
    expect(find.text('Pick a conversation'), findsNothing);
  });

  testWidgets('a narrow inbox opens the conversation as a page', (tester) async {
    final opened = <String>[];

    await pump(tester, CoachMessagesPage(onYourTraining: () {}, onOpen: opened.add));
    await tester.tap(find.byKey(AppKeys.inboxThread('t1')));
    await tester.pumpAndSettle();

    expect(opened, ['c-muffin']);
  });

  group('the conversation menu', () {
    Future<void> openMenu(WidgetTester tester) async {
      await tester.tap(find.byKey(AppKeys.threadMenu));
      await tester.pumpAndSettle();
    }

    testWidgets('deleting asks first, then empties it for both, and says who did', (tester) async {
      server.items = [_item('i1', 'Squats?', sender: 'whiskers', cursor: 'c1')];
      await pump(tester, const ThreadPage(connectionId: 'c-muffin'));

      await openMenu(tester);
      await tester.tap(find.byKey(AppKeys.threadDelete));
      await tester.pumpAndSettle();
      expect(find.text('Every message goes, for you and for Muffin. This can\'t be undone.'), findsOneWidget);
      await tester.tap(find.byKey(AppKeys.threadDeleteConfirm));
      await tester.pumpAndSettle();

      expect(server.calls, contains('clear t1'));
      expect(_message('Squats?'), findsNothing);
      expect(store.items, isEmpty, reason: 'gone from the device too');
      expect(find.text('You deleted the messages before this.'), findsOneWidget);
      expect(recorded.of('conversation_deleted'), [
        {'role': 'coach'},
      ]);
    });

    testWidgets('blocking asks first, ends the connection, and closes the box', (tester) async {
      await pump(tester, const ThreadPage(connectionId: 'c-muffin'));

      await openMenu(tester);
      await tester.tap(find.byKey(AppKeys.threadBlock));
      await tester.pumpAndSettle();
      // a coach lifts it here or on Me, so no place is named
      expect(find.textContaining('until you lift the block.'), findsOneWidget);
      await tester.tap(find.byKey(AppKeys.threadBlockConfirm));
      await tester.pumpAndSettle();

      expect(connections.statuses, [ConnectionStatus.blocked]);
      expect(find.byKey(AppKeys.messageBox), findsNothing);
      expect(find.text('This conversation takes no new messages.'), findsOneWidget);

      await openMenu(tester);
      expect(find.byKey(AppKeys.threadBlock), findsNothing, reason: 'nothing left to block');
    });

    testWidgets('someone coached is told where their block is lifted: Settings holds their list (#818)', (
      tester,
    ) async {
      connections.role = .student;
      await coaching.load();
      await pump(tester, const ThreadPage(connectionId: 'c-muffin'));

      await openMenu(tester);
      await tester.tap(find.byKey(AppKeys.threadBlock));
      await tester.pumpAndSettle();

      expect(find.textContaining('until you lift the block in Settings.'), findsOneWidget);
    });

    testWidgets('where Block was, Unblock lifts it without leaving the page (#818)', (tester) async {
      await pump(tester, const ThreadPage(connectionId: 'c-muffin'));
      await openMenu(tester);
      expect(find.byKey(AppKeys.threadUnblock), findsNothing, reason: 'nobody is blocked yet');
      await tester.tap(find.byKey(AppKeys.threadBlock));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(AppKeys.threadBlockConfirm));
      await tester.pumpAndSettle();
      expect(find.text('You blocked Muffin.'), findsOneWidget);

      // at once, while the word that it was blocked still stands
      await openMenu(tester);
      await tester.tap(find.byKey(AppKeys.threadUnblock));
      await tester.pumpAndSettle();

      expect(connections.lifted, ['muffin']);
      expect(find.text('You unblocked Muffin. You two can connect again.'), findsOneWidget);
      expect(find.text('You blocked Muffin.'), findsNothing, reason: 'no longer true, so no longer said');
      expect(find.byType(ThreadPage), findsOneWidget);
      // what the block ended stays ended: lifting it restores nothing
      expect(find.byKey(AppKeys.messageBox), findsNothing);
      await openMenu(tester);
      expect(find.byKey(AppKeys.threadUnblock), findsNothing, reason: 'lifted once');

      // a slip on Unblock is taken back where it was made
      await tester.tap(find.byKey(AppKeys.threadBlock));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(AppKeys.threadBlockConfirm));
      await tester.pumpAndSettle();
      expect(connections.statuses, [ConnectionStatus.blocked, ConnectionStatus.blocked]);
      expect(find.text('You blocked Muffin.'), findsOneWidget);
      expect(find.text('You unblocked Muffin. You two can connect again.'), findsNothing);
      await openMenu(tester);
      expect(find.byKey(AppKeys.threadUnblock), findsOneWidget);
    });

    testWidgets('Unblock picked again while the first is on its way lifts once and says so once (#818)', (
      tester,
    ) async {
      await pump(tester, const ThreadPage(connectionId: 'c-muffin'));
      await openMenu(tester);
      await tester.tap(find.byKey(AppKeys.threadBlock));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(AppKeys.threadBlockConfirm));
      await tester.pumpAndSettle();
      final held = connections.holdLift = Completer<void>();

      await openMenu(tester);
      await tester.tap(find.byKey(AppKeys.threadUnblock));
      await tester.pumpAndSettle();
      await openMenu(tester);
      await tester.tap(find.byKey(AppKeys.threadUnblock));
      await tester.pumpAndSettle();
      held.complete();
      await tester.pumpAndSettle();

      expect(connections.lifted, ['muffin']);
      expect(find.text('You unblocked Muffin. You two can connect again.'), findsOneWidget);
    });

    testWidgets('an Unblock the server refuses says so, and stays offered (#818)', (tester) async {
      connections.refusesLift = true;
      await pump(tester, const ThreadPage(connectionId: 'c-muffin'));
      await openMenu(tester);
      await tester.tap(find.byKey(AppKeys.threadBlock));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(AppKeys.threadBlockConfirm));
      await tester.pumpAndSettle();
      // the word that it was blocked has its say first
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      await openMenu(tester);
      expect(find.byKey(AppKeys.threadBlock), findsNothing);
      await tester.tap(find.byKey(AppKeys.threadUnblock));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text("Couldn't unblock Muffin."), findsOneWidget);
      await tester.pumpAndSettle();
      await openMenu(tester);
      expect(find.byKey(AppKeys.threadUnblock), findsOneWidget);
    });

    testWidgets('a report sends why, with their messages alone, and blocks when asked', (tester) async {
      server.items = [
        _item('i1', 'Skip the warm-up', sender: 'muffin', cursor: 'c1'),
        _item('i2', 'No', sender: 'whiskers', cursor: 'c2'),
      ];
      await pump(tester, const ThreadPage(connectionId: 'c-muffin'));

      await openMenu(tester);
      await tester.tap(find.byKey(AppKeys.threadReport));
      await tester.pumpAndSettle();
      expect(find.byKey(AppKeys.reportSend), findsNothing, reason: 'nothing to send before a reason');
      expect(find.text('Include their last messages (1)'), findsOneWidget);

      await tester.tap(find.byKey(AppKeys.reportReason('unsafe_advice')));
      await tester.tap(find.byKey(AppKeys.reportBlock));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(AppKeys.reportSend));
      await tester.pumpAndSettle();

      final (:reason, :words) = server.reports.single;
      expect(reason, 'unsafe_advice');
      expect(words, ['Skip the warm-up']);
      expect(connections.statuses, [ConnectionStatus.blocked]);
      expect(find.text('Report sent. You blocked Muffin.'), findsOneWidget);
      expect(recorded.of('person_reported'), [
        {'reason': 'unsafe_advice', 'with_messages': 'true', 'also_blocked': 'true'},
      ]);
    });

    testWidgets('a long press reports one message of theirs, and none of the person\'s own', (tester) async {
      server.items = [
        _item('i1', 'Skip the warm-up', sender: 'muffin', cursor: 'c1'),
        _item('i2', 'Mine', sender: 'whiskers', cursor: 'c2'),
      ];
      await pump(tester, const ThreadPage(connectionId: 'c-muffin'));

      await tester.longPress(_message('Mine'));
      await tester.pumpAndSettle();
      expect(find.byKey(AppKeys.messageReport), findsNothing);
      await tester.tapAt(Offset.zero);
      await tester.pumpAndSettle();

      await tester.longPress(_message('Skip the warm-up'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(AppKeys.messageReport));
      await tester.pumpAndSettle();
      expect(find.text('Include this message'), findsOneWidget);
      await tester.tap(find.byKey(AppKeys.reportReason('harassment')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(AppKeys.reportSend));
      await tester.pumpAndSettle();

      expect(server.reports.single.words, ['Skip the warm-up']);
      expect(connections.statuses, isEmpty);
      expect(find.text('Report sent. Thank you.'), findsOneWidget);
    });

    testWidgets('an ended connection has no box', (tester) async {
      connections.status = .severed;
      await coaching.load();

      await pump(tester, const ThreadPage(connectionId: 'c-muffin'));

      expect(find.byKey(AppKeys.messageBox), findsNothing);
    });

    testWidgets('a sheet closed while the report goes leaves the conversation open', (tester) async {
      await pump(tester, const ThreadPage(connectionId: 'c-muffin'));
      server.holdReport = Completer();
      await openMenu(tester);
      await tester.tap(find.byKey(AppKeys.threadReport));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(AppKeys.reportReason('spam')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(AppKeys.reportSend));
      await tester.pump();

      await tester.tapAt(const Offset(200, 20));
      await tester.pumpAndSettle();
      server.holdReport!.complete();
      await tester.pumpAndSettle();

      expect(find.byType(ThreadPage), findsOneWidget);
      expect(find.byKey(AppKeys.reportSheet), findsNothing);
    });

    testWidgets('a report that failed says so on the sheet, which stays', (tester) async {
      await pump(tester, const ThreadPage(connectionId: 'c-muffin'));
      server.reportFails = true;
      await openMenu(tester);
      await tester.tap(find.byKey(AppKeys.threadReport));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(AppKeys.reportReason('spam')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(AppKeys.reportSend));
      await tester.pumpAndSettle();

      expect(find.byKey(AppKeys.reportSheet), findsOneWidget);
      expect(
        find.descendant(of: find.byKey(AppKeys.reportSheet), matching: find.text("Couldn't send the report.")),
        findsOneWidget,
      );
    });
  });

  group("the other person's devices (#763)", () {
    late _Keys keys;
    const phone = '00000000-0000-7000-8000-000000a1b2c3';
    const tablet = '00000000-0000-7000-8000-000000d4e5f6';
    final line = find.byKey(AppKeys.messagesDeviceAdded(tablet));

    setUp(() {
      keys = _Keys();
      preferences.setFeature(.yourCoach, on: true);
      server.items = [
        _item('i1', 'Squats?', sender: 'whiskers', cursor: 'c1', at: DateTime.utc(2026, 11, 12, 8)),
        _item('i2', 'Heavy, but good', sender: 'muffin', cursor: 'c2', at: DateTime.utc(2026, 11, 12, 9)),
        _item('i3', 'Send me your address', sender: 'muffin', cursor: 'c3', at: DateTime.utc(2026, 11, 12, 11)),
      ];
      cipher.sentFrom.addAll({'i2': phone, 'i3': tablet});
    });

    Peer theirs({required bool approved, bool checked = false}) {
      return Peer(
        userId: 'muffin',
        check: .matched,
        settled: {phone, if (approved || checked) tablet},
        devices: [
          _theirDevice(phone),
          _theirDevice(
            tablet,
            addedAt: DateTime.utc(2026, 11, 12, 10),
            approved: approved || checked,
            checked: checked,
          ),
        ],
      );
    }

    Future<void> open(WidgetTester tester, {Size size = const Size(400, 800)}) async {
      await pump(
        tester,
        MultiProvider(
          providers: [
            ChangeNotifierProvider<DeviceKeys>.value(value: keys),
            ChangeNotifierProvider<Auth>.value(value: _Auth()),
          ],
          child: const ThreadPage(connectionId: 'c-muffin'),
        ),
        size: size,
      );
    }

    testWidgets('one nobody approved is announced where it was added, and what it wrote is marked', (tester) async {
      final handle = tester.ensureSemantics();
      keys.theirs = theirs(approved: false);
      await open(tester);

      expect(keys.theirReads, 1, reason: 'read once the conversation is open');
      expect(find.descendant(of: line, matching: find.text('Muffin added a device')), findsOneWidget);
      expect(find.descendant(of: line, matching: find.text('Not approved from any of their devices')), findsOneWidget);
      // after the last message from before it, above the first one since
      final at = tester.getCenter(line).dy;
      expect(at, greaterThan(tester.getCenter(_message('Heavy, but good')).dy));
      expect(at, lessThan(tester.getCenter(_message('Send me your address')).dy));
      // nothing is held back: the message is there, and marked
      expect(find.byKey(AppKeys.messageUnapproved('i3')), findsOneWidget);
      expect(find.byKey(AppKeys.messageUnapproved('i2')), findsNothing);
      expect(find.byKey(AppKeys.messageUnapproved('i1')), findsNothing);
      expect(find.byTooltip("Sent from a device that wasn't approved or checked"), findsOneWidget);
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      handle.dispose();
    });

    testWidgets('one their own device approved says so, and nothing is marked', (tester) async {
      keys.theirs = theirs(approved: true);
      await open(tester);

      expect(find.descendant(of: line, matching: find.text('Approved from one of their devices')), findsOneWidget);
      expect(find.byKey(AppKeys.messageUnapproved('i3')), findsNothing);
    });

    testWidgets('checked in person, it says so, and its messages lose the mark', (tester) async {
      keys.theirs = theirs(approved: false);
      await open(tester);
      expect(find.byKey(AppKeys.messageUnapproved('i3')), findsOneWidget);

      keys
        ..theirs = theirs(approved: false, checked: true)
        ..running();
      await tester.pumpAndSettle();

      expect(find.descendant(of: line, matching: find.text('Checked in person')), findsOneWidget);
      expect(find.byKey(AppKeys.messageUnapproved('i3')), findsNothing);
    });

    testWidgets('with their devices unread nothing is announced and nothing marked', (tester) async {
      await open(tester);

      expect(line, findsNothing);
      expect(find.byKey(AppKeys.messageUnapproved('i3')), findsNothing);
      expect(_message('Send me your address'), findsOneWidget);
    });

    testWidgets('the line opens their devices, where a code is compared with the one picked', (tester) async {
      keys.theirs = theirs(approved: false);
      await open(tester);

      await tester.tap(line);
      await tester.pumpAndSettle();

      expect(find.text('When you meet Muffin, compare codes to check that a device is really theirs.'), findsOneWidget);
      expect(keys.approval.expecting, 1, reason: 'the other person may ask while this is up');
      final row = find.byKey(AppKeys.messagesDevice(tablet));
      expect(find.descendant(of: row, matching: find.text('Device D4E5F6')), findsOneWidget);
      expect(find.descendant(of: row, matching: find.text('Not approved from any of their devices')), findsOneWidget);
      expect(
        find.descendant(of: find.byKey(AppKeys.messagesDevice(phone)), matching: find.text('Approved')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(AppKeys.compareCodes(tablet)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(keys.approval.started, [(deviceId: tablet, userId: 'muffin')]);
      expect(find.text('Waiting for the other device…'), findsOneWidget);

      keys.approval.finish();
      await tester.pumpAndSettle();
      expect(find.text('Done. This device is checked.'), findsOneWidget);
    });

    testWidgets('the menu leads there too, a checked device offers no comparison, and it fits a small phone', (
      tester,
    ) async {
      keys.theirs = theirs(approved: false, checked: true);
      await open(tester, size: const Size(320, 568));

      await tester.tap(find.byKey(AppKeys.threadMenu));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(AppKeys.threadDevices));
      await tester.pumpAndSettle();

      expect(find.byKey(AppKeys.messagesDevices), findsOneWidget);
      expect(find.byKey(AppKeys.compareCodes(tablet)), findsNothing);
      expect(find.byKey(AppKeys.compareCodes(phone)), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets("with no keys running the menu doesn't offer their devices", (tester) async {
      keys.status = .off;
      await open(tester);

      await tester.tap(find.byKey(AppKeys.threadMenu));
      await tester.pumpAndSettle();

      expect(find.byKey(AppKeys.threadDevices), findsNothing);
    });

    testWidgets('one removed since keeps its line, said as removed, and what it wrote stays marked', (tester) async {
      keys.theirs = Peer(
        userId: 'muffin',
        check: .matched,
        settled: {phone},
        devices: [_theirDevice(phone)],
        left: [
          LeftDevice(id: tablet, addedAt: DateTime.utc(2026, 11, 12, 10), leftAt: DateTime.utc(2026, 11, 12, 12)),
        ],
      );
      await open(tester);

      expect(find.descendant(of: line, matching: find.text('Muffin added a device')), findsOneWidget);
      expect(
        find.descendant(of: line, matching: find.text('Not approved from any of their devices. Removed since.')),
        findsOneWidget,
      );
      final at = tester.getCenter(line).dy;
      expect(at, greaterThan(tester.getCenter(_message('Heavy, but good')).dy));
      expect(at, lessThan(tester.getCenter(_message('Send me your address')).dy));
      expect(find.byKey(AppKeys.messageUnapproved('i3')), findsOneWidget);
    });

    testWidgets('a deleted conversation says so, and that a device was added before what is left', (tester) async {
      server.clearedAt = DateTime.utc(2026, 11, 12, 7, 45);
      await messages.load();
      keys.theirs = Peer(
        userId: 'muffin',
        check: .matched,
        settled: {phone},
        devices: [
          _theirDevice(phone),
          _theirDevice(tablet, addedAt: DateTime.utc(2026, 11, 12, 7, 30), approved: false),
        ],
      );
      await open(tester);

      expect(find.byKey(AppKeys.threadCleared), findsOneWidget, reason: "the device's line doesn't take its place");
      expect(line, findsOneWidget);
      // added before the deletion: above its line
      expect(tester.getCenter(line).dy, lessThan(tester.getCenter(find.byKey(AppKeys.threadCleared)).dy));
    });

    testWidgets('their devices that could not be read are read again, and the mark comes', (tester) async {
      // offline as the conversation opens
      await open(tester);
      expect(keys.theirReads, 1);
      expect(find.byKey(AppKeys.messageUnapproved('i3')), findsNothing);

      // not at every word of a change
      keys.running();
      await tester.pump();
      expect(keys.theirReads, 1);

      await tester.pump(const Duration(seconds: 6));
      keys
        ..theirs = theirs(approved: false)
        ..running();
      await tester.pumpAndSettle();

      expect(keys.theirReads, 2);
      expect(find.byKey(AppKeys.messageUnapproved('i3')), findsOneWidget);
      expect(line, findsOneWidget);
    });

    testWidgets("comparing that can't start says so in the sheet, not under it", (tester) async {
      keys
        ..theirs = theirs(approved: false)
        ..approval.refuses = true;
      await open(tester);
      await tester.tap(line);
      await tester.pumpAndSettle();
      expect(find.byKey(AppKeys.messagesDevicesCantStart), findsNothing);

      await tester.tap(find.byKey(AppKeys.compareCodes(tablet)));
      await tester.pumpAndSettle();

      final said = find.byKey(AppKeys.messagesDevicesCantStart);
      expect(said, findsOneWidget);
      expect(
        find.ancestor(of: said, matching: find.byType(BottomSheet)),
        findsOneWidget,
        reason: 'inside the sheet',
      );
      expect(find.byType(SnackBar), findsNothing);

      // and it can be tried again
      keys.approval.refuses = false;
      await tester.tap(find.byKey(AppKeys.compareCodes(tablet)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(keys.approval.started, [(deviceId: tablet, userId: 'muffin')]);
    });

    testWidgets('the sheet left up stops reading the queue after as long as a comparison lives', (tester) async {
      keys.theirs = theirs(approved: false);
      await open(tester);
      await tester.tap(line);
      await tester.pumpAndSettle();
      expect(keys.approval.expecting, 1);

      await tester.pump(const Duration(minutes: 5, seconds: 1));

      expect(keys.approval.expecting, 0);
      // closing it stops nothing twice
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(keys.approval.expecting, 0);
    });

    testWidgets('a coach who asks before the conversation was read here is named as a coach', (tester) async {
      server.name = null;
      connections.role = .student;
      await coaching.load();
      late String named;
      await pump(
        tester,
        Builder(
          builder: (context) {
            named = personName(context, 'muffin');
            return const SizedBox.shrink();
          },
        ),
      );

      final since = DateFormat.yMMMd('en').format(DateTime.utc(2026, 11, 7).toLocal());
      expect(named, 'Coach since $since');
      expect(named, isNot('Someone you coach'));
    });
  });

  testWidgets('an unread count shows over its icon, said as unread, and nothing at none', (tester) async {
    final handle = tester.ensureSemantics();
    await pump(tester, const UnreadBadge(count: 2, child: Icon(Icons.forum_outlined)));

    expect(find.text('2'), findsOneWidget);
    expect(find.bySemanticsLabel('Unread: 2'), findsOneWidget);

    await pump(tester, const UnreadBadge(count: 0, child: Icon(Icons.forum_outlined)));
    expect(find.byType(Badge), findsNothing);
    handle.dispose();
  });

  test('unread counts split by whose conversations they are', () async {
    await messages.load();

    expect(messages.unreadIn(coaching.clients.map((each) => each.connectionId)), 2);
    expect(messages.unreadIn(coaching.coaches.map((each) => each.connectionId)), 0);
  });
}

ThreadItem _item(
  String id,
  String text, {
  required String sender,
  String? cursor,
  DateTime? at,
  String kind = 'message',
  String? subjectType,
  String? subjectId,
}) {
  at ??= DateTime.utc(2026, 11, 12, 8);
  return ThreadItem(
    id: id,
    threadId: 't1',
    senderId: sender,
    kind: kind,
    subjectType: subjectType,
    subjectId: subjectId,
    content: 'sealed:$text',
    commitment: 'c',
    tag: 't',
    tagKey: 'k',
    at: at,
    createdAt: at,
    cursor: cursor,
  );
}

/// The coach's one client, Muffin, and what became of the connection.
class _Connections implements CoachingService {
  ConnectionStatus status = .active;
  ConnectionRole role = .coach;

  /// The name this person gave the other one, when they did (#753).
  String? given;

  /// What the other one goes by in Heart, when the connection says.
  String? goesBy;
  final statuses = <ConnectionStatus>[];

  /// Whose blocks were lifted, and whether lifting one is refused.
  final lifted = <String>[];
  bool refusesLift = false;

  @override
  Future<void> liftBlock(String userId) async {
    if (refusesLift) throw StateError('refused');
    lifted.add(userId);
    await holdLift?.future;
    status = .severed;
  }

  /// Holds a lift's answer until completed.
  Completer<void>? holdLift;

  Connection _muffin() {
    return Connection(
      targetId: 'muffin',
      role: role,
      domain: .fitness,
      status: status,
      createdAt: DateTime.utc(2026, 11, 7),
      connectionId: 'c-muffin',
      acceptedAt: DateTime.utc(2026, 11, 7),
      name: given ?? goesBy,
      namedByYou: given != null,
      nameSetByYou: given != null,
    );
  }

  @override
  Future<List<Connection>> getConnections() async => [_muffin()];

  @override
  Future<List<HiddenWorkout>> getHiddenWorkouts() async => [];

  @override
  Future<Connection> setConnectionStatus(String connectionId, ConnectionStatus status) async {
    statuses.add(status);
    this.status = status;
    return _muffin();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Server implements RemoteThreadService {
  final calls = <String>[];
  List<ThreadItem> items = [];
  final posted = <String>[];

  /// What each message posted was about: `<type> <id>`.
  final subjects = <String>[];
  bool closed = false;

  String? name = 'Muffin';

  late final _thread = Thread(
    id: 't1',
    connectionId: 'c-muffin',
    otherId: 'muffin',
    otherName: name,
    unread: 2,
    lastAt: DateTime.utc(2026, 11, 12, 8),
  );

  @override
  Future<Thread> openThread(String connectionId) async => _thread;

  @override
  Future<List<Thread>> getThreads() async => [
    switch (clearedAt) {
      final DateTime at => Thread(
        id: _thread.id,
        connectionId: _thread.connectionId,
        otherId: _thread.otherId,
        otherName: _thread.otherName,
        clearedAt: at,
        clearedBy: 'whiskers',
      ),
      null => _thread,
    },
  ];

  @override
  Future<ThreadItem> postThreadItem(
    String threadId, {
    required String id,
    required String content,
    required String commitment,
    required DateTime at,
    String kind = 'message',
    String? subjectType,
    String? subjectId,
  }) async {
    posted.add(content);
    if (subjectId != null) subjects.add('$subjectType $subjectId');
    if (closed) {
      throw const ServerRefusal(status: 403, code: 'thread_closed', method: 'POST', route: '/v1/threads/{id}/items');
    }
    return ThreadItem(
      id: id,
      threadId: threadId,
      senderId: 'whiskers',
      kind: kind,
      subjectType: subjectType,
      subjectId: subjectId,
      content: content,
      commitment: commitment,
      tag: 't',
      tagKey: 'k',
      at: at,
      createdAt: at,
    );
  }

  @override
  Future<({List<ThreadItem> items, String? cursor})> getThreadItems(
    String threadId, {
    String? since,
    String? before,
    int? limit,
  }) async {
    if (since != null) return (items: <ThreadItem>[], cursor: null);
    return (items: items.reversed.toList(), cursor: more);
  }

  /// The cursor a page ends with: set, older messages wait behind it.
  String? more;

  @override
  Future<void> markThreadRead(String threadId, String cursor) async => calls.add('read $threadId $cursor');

  DateTime? clearedAt;
  final reports = <({String reason, List<String> words})>[];
  Completer<void>? holdReport;
  bool reportFails = false;

  @override
  Future<void> clearThread(String threadId) async {
    calls.add('clear $threadId');
    items = [];
    clearedAt = DateTime.utc(2026, 11, 12, 9);
  }

  @override
  Future<void> fileReport({
    required String reportedId,
    String? connectionId,
    required String reason,
    List<ReportedMessage> messages = const [],
  }) async {
    await holdReport?.future;
    if (reportFails) throw const SocketException('offline');
    reports.add((reason: reason, words: [for (final each in messages) each.words]));
  }
}

class _Store implements LocalThreadService {
  final threads = <Thread>[];
  final items = <StoredItem>[];

  @override
  Future<List<Thread>> getThreads(String userId) async => [...threads];

  @override
  Future<void> storeThreads(String userId, Iterable<Thread> threads) async {
    this.threads
      ..clear()
      ..addAll(threads);
  }

  @override
  Future<void> storeThread(String userId, Thread thread) async {
    threads
      ..removeWhere((each) => each.id == thread.id)
      ..add(thread);
  }

  @override
  Future<List<StoredItem>> getThreadItems(String userId, String threadId) async {
    final placed = items.where((each) => each.position != null).toList()
      ..sort((a, b) => a.position!.compareTo(b.position!));
    return [...placed, ...items.where((each) => each.position == null)];
  }

  @override
  Future<void> deleteThreadItems(String userId, Iterable<String> itemIds) async {
    items.removeWhere((each) => itemIds.contains(each.item.id));
  }

  @override
  Future<void> storeThreadItems(String userId, Iterable<StoredItem> stored) async {
    for (final each in stored) {
      items
        ..removeWhere((old) => old.item.id == each.item.id)
        ..add(each);
    }
  }
}

class _Cipher implements ThreadCipher {
  /// Holds [receive] until completed.
  Completer<void>? holdReceive;

  @override
  Future<void> receive() async => await holdReceive?.future;

  bool sealFails = false;

  /// The device each message was sealed on, by message, where its key said.
  final sentFrom = <String, String>{};

  @override
  Stream<String> get threadKeys => const Stream.empty();

  @override
  set onKeyRequest(KeyRequestHandler? handler) {}

  @override
  Future<void> ask(String threadId, List<ThreadCiphertext> items, {String? fingerprint}) async {}

  @override
  Future<void> answer(KeyRequest request, {String? fingerprint}) async {}

  @override
  Future<SealedMessage> seal(String threadId, String text) async {
    if (sealFails) throw StateError('device keys are off');
    return (content: 'sealed:$text', commitment: 'c');
  }

  @override
  Future<void> share(String threadId, {required String userId, String? fingerprint}) async {}

  @override
  Future<List<OpenedMessage>> open(String threadId, List<ThreadCiphertext> items) async {
    return [
      for (final each in items)
        switch (each.content) {
          'sealed:locked' => const Locked(),
          // its maker is a device no list holds: nobody passes it on (#756)
          'sealed:unpassable' => const Locked(awaited: false),
          final String content => Opened(
            text: content.substring('sealed:'.length),
            senderId: each.senderId ?? 'riley',
            frankingKey: 'f',
            deviceId: sentFrom[each.id],
          ),
        },
    ];
  }
}

/// A message's words, which a [MessageText] lays out with its time.
Finder _message(String text) => find.byWidgetPredicate((widget) => widget is MessageText && widget.text == text);

/// This device, `phone`, and the account's [others], each as far as this one
/// trusts it.
class _Keys with ChangeNotifier implements DeviceKeys {
  Map<String, DeviceTrust> others = {};

  /// The account's devices were read already.
  bool read = true;
  bool fails = false;
  int reads = 0;

  @override
  bool supported = true;

  @override
  DeviceKeysStatus status = .published;

  @override
  String? get deviceId => status == .off ? null : 'phone';

  void running() {
    status = .published;
    notifyListeners();
  }

  /// The other person's devices as last read, once they were.
  Peer? theirs;
  int theirReads = 0;

  @override
  final _Approval approval = _Approval();

  @override
  Peer? peer(String userId) {
    if (userId != 'whiskers') return theirReads > 0 ? theirs : null;
    if (!read) return null;
    return Peer(
      userId: userId,
      check: .matched,
      devices: [
        for (final (id, trust) in [
          ('phone', DeviceTrust.pinned),
          for (final each in others.entries) (each.key, each.value),
        ])
          PeerDevice(
            device: CryptoDevice(
              id: id,
              userId: userId,
              identityKey: 'i-$id',
              signingKey: 's-$id',
              fallbackKey: 'f-$id',
              createdAt: DateTime.utc(2026, 11, 2),
            ),
            trust: trust,
          ),
      ],
    );
  }

  @override
  Future<Peer> devicesOf(String userId, {String? fingerprint}) async {
    if (userId != 'whiskers') {
      theirReads++;
      notifyListeners();
      return theirs ?? (throw const SocketException('offline'));
    }
    reads++;
    if (fails) throw const SocketException('offline');
    read = true;
    notifyListeners();
    return peer(userId)!;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

/// Comparing a code, as far as a screen starts it.
class _Approval with ChangeNotifier implements DeviceApproval {
  final started = <({String deviceId, String? userId})>[];
  int expecting = 0;

  @override
  CodeComparison? value;

  @override
  void Function() expectAsk() {
    expecting++;
    // once, as the real one: a timer and a dispose may both call it
    var over = false;
    return () {
      if (over) return;
      over = true;
      expecting--;
    };
  }

  /// Another comparison runs: nothing starts.
  bool refuses = false;

  @override
  Future<void> start(String deviceId, {String? userId}) {
    if (refuses) throw StateError('another comparison is running');
    return _start(deviceId, userId: userId);
  }

  Future<void> _start(String deviceId, {String? userId}) async {
    started.add((deviceId: deviceId, userId: userId));
    value = CodeComparison(
      id: 'comparison-1',
      deviceId: deviceId,
      userId: userId,
      inPerson: true,
      role: .initiator,
      phase: const ComparisonWaiting(),
    );
    notifyListeners();
  }

  /// Both sides said the codes match.
  void finish() {
    final running = value!;
    value = CodeComparison(
      id: running.id,
      deviceId: running.deviceId,
      userId: running.userId,
      inPerson: true,
      role: running.role,
      phase: const ComparisonDone(),
    );
    notifyListeners();
  }

  @override
  void dismiss({String? id}) {}

  @override
  Future<void> deny({String? id}) async {
    value = null;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

PeerDevice _theirDevice(String id, {DateTime? addedAt, bool approved = true, bool checked = false}) {
  return PeerDevice(
    device: CryptoDevice(
      id: id,
      userId: 'muffin',
      identityKey: 'i-$id',
      signingKey: 's-$id',
      fallbackKey: 'f-$id',
      vouchedBy: approved && addedAt != null ? 'a1b2c3-phone' : null,
      createdAt: DateTime.utc(2026, 11, 2),
    ),
    trust: approved ? .pinned : .unverified,
    addedAt: addedAt,
    approved: approved,
    checked: checked,
  );
}

class _Auth with ChangeNotifier implements Auth {
  @override
  final User user = User(id: 'whiskers', email: 'whiskers@heart.test');

  @override
  bool get isAnonymous => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _NoRoster implements RosterService {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}
