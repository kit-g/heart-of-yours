import 'dart:async';

import 'package:clock/clock.dart';

import 'package:heart/core/env/notifications.dart';
import 'package:heart/core/env/push.dart';
import 'package:heart/core/env/sentry.dart';
import 'package:heart/presentation/navigation/router/router.dart';
import 'package:heart/presentation/routes/messages/messages.dart' show coachNameOf, threadName;
import 'package:heart/presentation/widgets/cheer.dart';
import 'package:heart/presentation/routes/body/body.dart' show bodyRuns;
import 'package:heart/presentation/widgets/in_view.dart';
import 'package:heart/presentation/widgets/push_note.dart';
import 'package:heart_models/heart_models.dart' show Program, Thread, User;
import 'package:heart_language/heart_language.dart';
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';

/// Runs the push client (#567): the app's first, and coaching's.
///
/// Opt-in through the features that push: it starts only with an account and
/// a coaching switch on (Coach people for an account that may coach, or Your
/// coach). Off, nothing reaches FCM or the server, and no channel shows in
/// the system's settings. When a switch goes off, or the person signs out, the
/// server is told to stop sending to this device (heart-api#415) and then the
/// token is dropped, so nothing sent to it arrives any more.
///
/// It never asks for the notification permission itself: silent pushes need
/// none, and the ask comes from the first thing that would push
/// ([askForPushes]).
///
/// Sits below Localizations (MaterialApp's builder): the Android channels are
/// named in the person's language.
class PushPresenter extends StatefulWidget {
  final Widget child;

  /// FCM, or null for a pass-through: web, desktop, tests, a build that never
  /// initialised notifications.
  final PushClient? client;

  const new({super.key, required this.child, required this.client});

  @override
  State<PushPresenter> createState() => _PushPresenterState();
}

/// Whether the push client runs: an account, and a coaching switch on (Coach
/// people counting only for an account that may coach). The one rule the
/// presenter and the Settings row both read.
bool pushesOn(BuildContext context, {bool listen = false}) {
  final preferences = Provider.of<Preferences>(context, listen: listen);
  final auth = Provider.of<Auth>(context, listen: listen);
  return coachingRuns(preferences, auth);
}

/// The rule behind [pushesOn], which device keys (#555) follow too, and
/// widen to body numbers ([keysRun]).
bool coachingRuns(Preferences preferences, Auth auth) {
  final account = auth.user != null && !auth.isAnonymous;
  return account && (coachingSpaceRuns(preferences, auth) || preferences.isOn(.yourCoach));
}

/// Whether the device's keys run here ([keysRun]): what Your devices, the
/// recovery key and the links to them follow, coaching or Body (#910).
bool keysOn(BuildContext context, {bool listen = false}) {
  final preferences = Provider.of<Preferences>(context, listen: listen);
  final auth = Provider.of<Auth>(context, listen: listen);
  return keysRun(preferences, auth);
}

/// Whether the device's keys run (#555): for coaching, as pushes do, and for
/// body numbers (#910), which are sealed under them, with or without a coach.
bool keysRun(Preferences preferences, Auth auth) {
  final account = auth.user != null && !auth.isAnonymous;
  return coachingRuns(preferences, auth) || (account && preferences.isOn(.body));
}

/// Whether the Coaching space is there at all: Coach people is on, for an
/// account that may coach. The one rule the space's ways in, the presenter
/// and [coachingRuns] all read.
bool coachingSpaceRuns(Preferences preferences, Auth auth) {
  if (!preferences.isOn(.coachPeople)) return false;
  return switch ((auth.user, auth.entitlementsKnown)) {
    (final User user, true) => user.mayCoach,
    // until the server's copy arrives, what it said last time (#918)
    (final User user, false) when !auth.isAnonymous => preferences.lastMayCoach(user.id),
    _ => false,
  };
}

/// Whether [coachingRuns]'s answer can be acted on. Until the server's copy
/// of the account arrives, a coach with only Coach people on reads as what
/// the server last said (#918), which may be no word at all on a new device,
/// and that is no reason to drop the token: the answer waits for the
/// entitlements.
bool _pushesDecided(Preferences preferences, Auth auth) {
  final account = auth.user != null && !auth.isAnonymous;
  return !account || auth.entitlementsKnown || !preferences.isOn(.coachPeople) || preferences.isOn(.yourCoach);
}

/// Waits until [pushesOn] answers for the session there is, rather than for
/// one not read yet, or for a coach whose entitlements haven't arrived. Not
/// for longer than [_settlesWithin]: offline, they may never arrive.
Future<void> pushesSettled(BuildContext context) =>
    _settledWhen(context, (preferences, auth) => _pushesDecided(preferences, auth));

/// Waits until the preferences and the session are read: what this device
/// alone says, never the server, so offline it is no wait at all.
Future<void> sessionSettled(BuildContext context) => _settledWhen(context, (_, _) => true);

Future<void> _settledWhen(BuildContext context, bool Function(Preferences preferences, Auth auth) decided) async {
  final preferences = Preferences.of(context);
  final auth = Auth.of(context);
  bool settled() {
    // no user yet, before Firebase's first answer: not the same as none
    final session = auth.user != null || auth.isInitialized;
    return preferences.isInitialized && session && decided(preferences, auth);
  }

  if (settled()) return;
  final answered = Completer<void>();
  void look() {
    if (settled() && !answered.isCompleted) answered.complete();
  }

  auth.addListener(look);
  preferences.addListener(look);
  try {
    await answered.future.timeout(_settlesWithin, onTimeout: () {});
  } finally {
    auth.removeListener(look);
    preferences.removeListener(look);
  }
}

const _settlesWithin = Duration(seconds: 5);

/// Whether this install has asked for the notification permission for
/// pushes, whatever the answer was.
const _askedForPushes = 'push.asked';

/// Asks for the notification permission, in context: from the first thing
/// that would push, after the person's own yes to the feature, never at
/// launch (`docs/opt-in.md`). Once per install, whichever place asks first:
/// Android would show its dialog again after a no. Does nothing where the
/// push client cannot run, or on a platform no push reaches.
Future<void> askForPushes(BuildContext context) async {
  final client = context.findAncestorStateOfType<_PushPresenterState>()?.widget.client;
  if (client == null || pushPlatform(Theme.of(context).platform) == null) return;
  final analytics = Analytics.of(context);
  try {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(_askedForPushes) ?? false) return;
    await prefs.setBool(_askedForPushes, true);
    await client.askPermission(analytics: analytics);
  } catch (error, stacktrace) {
    // an ask that could not be made is not the caller's to handle
    reportToSentry(error, stacktrace: stacktrace);
  }
}

class _PushPresenterState extends State<PushPresenter> {
  Preferences? _preferences;
  Auth? _auth;

  /// A sign-in from an anonymous session keeps the server closed until its
  /// store is replayed: a token that came meanwhile registers once it opens
  /// (#734). Only its opening is listened to: it also speaks at a sign-out,
  /// while the account is still there to register for.
  Upsync? _upsync;
  late final AppLifecycleListener _lifecycle;

  /// Whether the client should be running: null before the first look.
  bool? _live;

  /// Whether the client was last started (true) or stopped (false): null
  /// before either. Trails [_live] while a start or stop is on its way.
  bool? _running;

  /// The starts and stops, one at a time and in order: a stop that came while
  /// a start was still awaiting the platform would otherwise cancel nothing
  /// and leave a token made.
  Future<void> _settling = Future.value();

  /// This device's token, once FCM gave one.
  String? _token;

  final _subscriptions = <StreamSubscription<Object>>[];

  /// What a push with the app in front shows (#724).
  final _note = ValueNotifier<PushNote?>(null);
  Timer? _noteTimer;

  /// Counts arrivals, in the order they came: a note is never replaced by
  /// one for an older push whose fetch took longer.
  var _arrivals = 0;

  /// The arrival the latest note was for.
  var _latest = 0;

  /// Counts starts and stops: a push whose fetch outlived the client that
  /// heard it, a sign-out's say, shows nothing.
  var _session = 0;

  /// A push that came while the app was in front but not active (iOS's
  /// Control Centre over it), which the system was told not to show: the
  /// note waits for the app's return.
  ({int order, Push push, String? title})? _held;

  /// How long the note stays: a line or two, read at a glance.
  static const _noteFor = Duration(seconds: 5);

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _onResume);
    pushTaps.addListener(_onTap);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final preferences = Preferences.of(context);
    if (!identical(preferences, _preferences)) {
      _preferences?.removeListener(_sync);
      _preferences = preferences..addListener(_sync);
    }
    final auth = Auth.of(context);
    if (!identical(auth, _auth)) {
      _auth?.removeListener(_sync);
      _auth = auth..addListener(_sync);
    }
    final upsync = Upsync.of(context);
    if (!identical(upsync, _upsync)) {
      _upsync?.opened.removeListener(_sync);
      _upsync = upsync;
      upsync.opened.addListener(_sync);
    }
    _sync();
  }

  @override
  void dispose() {
    _preferences?.removeListener(_sync);
    _auth?.removeListener(_sync);
    _upsync?.opened.removeListener(_sync);
    pushTaps.removeListener(_onTap);
    _lifecycle.dispose();
    _cancel();
    _noteTimer?.cancel();
    _note.dispose();
    super.dispose();
  }

  void _sync() {
    final (preferences, auth, client) = (_preferences, _auth, widget.client);
    if (client == null || preferences == null || auth == null || !preferences.isInitialized) return;
    // before Firebase's first answer there is no user at all, which is not
    // the same as a session without an account: nothing is decided yet
    if (auth.user == null && _live == null) return;
    if (!_pushesDecided(preferences, auth)) return;
    final live = coachingRuns(preferences, auth);
    if (live != _live) {
      _live = live;
      _settle(client);
    } else if (live) {
      // the token may have come before the account's: Auth tells again once
      // the server's copy of the account arrives, and Pushes registers once
      _register();
    }
  }

  /// Queues a step towards [_live]. Each step reads [_live] when its turn
  /// comes, so a quick on and off ends where the switches are, whatever was
  /// asked of the platform on the way.
  void _settle(PushClient client) {
    _settling = _settling
        .then((_) {
          if (!mounted) return null;
          return switch ((_live, _running)) {
            (true, false || null) => _start(client),
            (false, true || null) => _stop(client),
            _ => null,
          };
        })
        .catchError((Object error, StackTrace stacktrace) {
          FlutterError.reportError(FlutterErrorDetails(exception: error, stack: stacktrace, library: 'push'));
        });
  }

  /// Starts the client, giving up between each wait the moment the switches
  /// are off again: the stop queued behind it takes down what was made.
  Future<void> _start(PushClient client) async {
    _running = true;
    _session++;
    final L(:pushKindComments, :pushKindReactions, :pushKindMessages, :pushKindCoaching) = L.of(context);
    await client.createChannels(
      comments: pushKindComments,
      reactions: pushKindReactions,
      messages: pushKindMessages,
      coaching: pushKindCoaching,
    );
    if (!mounted || _live != true) return;
    _subscriptions.addAll([
      client.tokens.listen((token) {
        _token = token;
        _register();
      }),
      client.arrived.listen((arrival) => _arrived(arrival.push, title: arrival.title)),
      client.opened.listen(_open),
    ]);
    _token = await client.start();
    if (!mounted || _live != true) return;
    _register();
    if (await client.launchedBy() case final Push push when mounted) await _open(push);
    await _drain();
    // a tap on one the app showed itself, from before this was listening
    _onTap();
  }

  Future<void> _stop(PushClient client) async {
    // a start given up after its channels were made has no token to drop,
    // and its channels still go
    final started = _running == true;
    _running = false;
    _session++;
    _cancel();
    _checkInReads.clear();
    _held = null;
    _withdraw();
    _token = null;
    // the server lets go of the token while it is still the one it knows; a
    // sign-out has already done so, while its session could
    await Pushes.of(context).unregister();
    if (await client.stop() || started) await client.deleteChannels();
  }

  void _cancel() {
    for (final subscription in _subscriptions) {
      subscription.cancel();
    }
    _subscriptions.clear();
  }

  void _register() {
    if (!mounted) return;
    final (token, platform) = (_token, pushPlatform(Theme.of(context).platform));
    if (token == null || platform == null) return;
    Pushes.of(context).register(
      platform: platform,
      token: token,
      // the server places the person's evening by it, for the daily pushes
      utcOffsetMinutes: DateTime.now().timeZoneOffset.inMinutes,
    );
  }

  /// Back in front: what arrived in the background meanwhile is fetched,
  /// shown or not, whichever way the app was opened, and a phone that crossed
  /// a time zone tells the server its new evening.
  void _onResume() {
    if (_live != true) return;
    _register();
    _drain();
    if (_held case (:final order, :final push, :final title)) {
      _held = null;
      _offer(order, push, title: title);
    }
  }

  Future<void> _drain() async {
    final client = widget.client;
    if (client == null) return;
    for (final push in await client.takePending()) {
      if (!mounted) return;
      await _fetch(push);
    }
  }

  void _onTap() {
    final push = pushTaps.value;
    if (push == null || _live != true) return;
    pushTaps.value = null;
    _open(push);
  }

  /// A push with the app in front (#724): what it names is fetched now, so a
  /// tap finds it there, and then it shows as the app's own note, in the
  /// app's words, where the system would have drawn a banner. The system
  /// draws none: iOS is told so in [PushClient.start], and Android never does.
  ///
  /// In front is not always active: Android's shade pulled over the app, or
  /// a split screen's other half in use, still counts, and so does iOS's
  /// Control Centre. A note there would go unseen, so Android posts the
  /// system's notification instead, and iOS, which cannot, keeps the note
  /// for the app's return.
  Future<void> _arrived(Push push, {String? title}) async {
    final (order, session) = (++_arrivals, _session);
    try {
      await _fetch(push);
    } finally {
      if (mounted && session == _session && _running == true) {
        switch (WidgetsBinding.instance.lifecycleState) {
          case .resumed || null:
            await _offer(order, push, title: title);
          case .inactive || .hidden || .paused || .detached:
            // what the app wouldn't say in front, it doesn't post either; but
            // behind the shade nothing is on screen, so nothing is in view
            final said = _said(push, title: title, inFront: false);
            final shown = switch ((title, widget.client, said)) {
              (final String title, final PushClient client, _?) => await client.show(push, title: title),
              _ => false,
            };
            // held for the app's return only what it would say then: one it
            // wouldn't leaves the one held before
            if (!shown && mounted && session == _session && said != null) {
              _held = (order: order, push: push, title: title);
            }
        }
      }
    }
  }

  Future<void> _offer(int order, Push push, {String? title}) async {
    // a newer push's note stands
    if (order < _latest) return;
    // what the person turned off for the app, or for this kind, stays off
    if (!(await widget.client?.allows(push) ?? true) || !mounted) return;
    if (order < _latest) return;
    final said = _said(push, title: title);
    if (said == null) return;
    final (icon, text, line) = said;
    _latest = order;
    _note.value = (serial: order, push: push, icon: icon, title: text, line: line);
    _noteTimer?.cancel();
    // a screen reader's person reaches it in their own time, and puts it
    // away themselves, as a snack bar with an action waits for them
    _noteTimer = switch (MediaQuery.accessibleNavigationOf(context)) {
      true => null,
      false => Timer(_noteFor, _withdraw),
    };
  }

  /// What the note says about [push]: its glyph, its words and a line under
  /// them. The app's words wherever it can name what arrived, the server's
  /// [title] where it can't, and nothing for a push that shows nothing (one
  /// without a title, one silent by its topic), for what is already on
  /// screen, or for a program the switches hide.
  (IconData, String, String?)? _said(Push push, {String? title, bool inFront = true}) {
    bool onScreen(Shown subject) => inFront && inView(subject);
    final l = L.of(context);
    (IconData, String, String?)? titled(IconData icon) {
      return switch (title) {
        final String title => (icon, title, null),
        null => null,
      };
    }

    switch (push.known) {
      case .coachingMessage:
        final thread = switch (push.threadId) {
          final String id => Messages.of(context).lookup(id),
          null => null,
        };
        // the conversation open in front of them shows the message itself
        if (title == null) return null;
        if (thread?.connectionId case final String id when onScreen((.thread, id))) return null;
        return switch (thread) {
          final Thread thread => (Icons.forum_outlined, l.pushNoteMessage(threadName(context, thread)), null),
          null => titled(Icons.forum_outlined),
        };
      case .programReceived || .programChanged:
        final preferences = Preferences.of(context);
        final id = push.programId;
        if (id == null || onScreen((.program, id))) return null;
        final program = Programs.of(context).lookup(id);
        // a program the switches hide is as if never sent; one that didn't
        // arrive is judged by whether any program could show
        final shown = switch (program) {
          final Program program => preferences.programShown(program),
          null => preferences.programsReach,
        };
        if (!shown) return null;
        return switch ((push.known, program)) {
          (.programReceived, final Program program) when title != null => (
            Icons.event_repeat_rounded,
            l.pushNoteProgramReceived(_coachOf(program)),
            program.name,
          ),
          (.programReceived, _) => titled(Icons.event_repeat_rounded),
          // silent by the server's word, since it says nothing: the app can,
          // for a student whose coach changed what they follow
          (_, final Program program) when _fromCoach(program) => (
            Icons.edit_note_rounded,
            l.pushNoteProgramChanged(_coachOf(program), program.name),
            null,
          ),
          _ => null,
        };
      case .invitationAccepted:
        // it carries no id: who accepted is in the server's words alone
        return titled(Icons.person_add_alt_rounded);
      case .workoutDigest:
        return titled(Icons.fitness_center_rounded);
      case .commentCreated:
        return titled(Icons.chat_bubble_outline_rounded);
      case .reactionCreated:
        // who reacted is in the server's words alone
        return titled(cheerIcon);
      // read in the Coaching space, opened with this device's keys
      case .checkInReceived when !_space() || !DeviceKeys.of(context).supported:
        return null;
      // the coach is reading that client's check-ins already
      case .checkInReceived when onScreen((.client, push.connectionId ?? '')):
        return null;
      case .checkInReceived:
        return titled(Icons.assignment_turned_in_outlined);
      // a reminder of something this device doesn't show is a nag
      case .checkInDue when !_reminds():
        return null;
      case .checkInDue:
        return titled(Icons.assignment_outlined);
      case null:
        // one this build has never heard of: the server words it
        return titled(Icons.notifications_none_rounded);
      case .threadCleared || .devicesChanged || .queueWaiting:
        return null;
    }
  }

  /// Whether [program] is a coach's copy of this person's, under Your coach:
  /// a change to it came from the coach. A coach's own device hears of a
  /// student's change too, with no name to put to it.
  bool _fromCoach(Program program) {
    final coach = program.coachId;
    return coach != null && coach != Auth.of(context).user?.id && Preferences.of(context).isOn(.yourCoach);
  }

  String _coachOf(Program program) {
    // as their connection names them now, over the name the copy came with
    return coachNameOf(context, program.coachId, held: program.coachName) ?? L.of(context).yourCoach;
  }

  void _withdraw() {
    _noteTimer?.cancel();
    _noteTimer = null;
    _note.value = null;
  }

  /// [note] put away: the one showing, not whichever came after it.
  void _dismiss(PushNote note) {
    if (_note.value?.serial == note.serial) _withdraw();
  }

  void _tapNote(PushNote note) {
    _dismiss(note);
    _open(note.push);
  }

  /// Fetches what [push] names, and nothing else.
  Future<void> _fetch(Push push) async {
    switch (push.known) {
      case .programChanged || .programReceived:
        if (push.programId case final String programId) {
          final templates = Templates.of(context);
          final program = await Programs.of(context).pull(programId);
          if (program != null) await templates.pull(program.sessions);
        }
      case .invitationAccepted:
        // the new connection arrives on the next read of them
        await Coaching.of(context).load();
      case .devicesChanged:
        // someone this device shares keys with added, removed or vouched for
        // one (#555)
        if (push.userId case final String userId) await DeviceKeys.of(context).devicesChanged(userId);
      case .queueWaiting:
        // every app of the account's hears it: the one whose device it names reads
        if (push.deviceId case final String deviceId) await DeviceKeys.of(context).queueWaiting(deviceId);
      case .coachingMessage:
        // the inbox again, and the thread when it is open (#556)
        if (push.threadId case final String threadId) await Messages.of(context).arrived(threadId);
      case .threadCleared:
        if (push.threadId case final String threadId) await Messages.of(context).cleared(threadId);
      case .reactionCreated:
        // the workout's reactions again, where History shows them (#580):
        // one on an exercise, a set or a photo has nowhere in this build
        if ((push.targetType, push.targetId) case ('workout', final String workoutId)) {
          await WorkoutReactions.of(context).load(workoutId, again: true);
        }
      // read behind the note, never waited on, and only for what the app
      // would say; again, as a read on its way may be past it already
      // the named client's check-ins alone; all of them where it names none
      case .checkInReceived when _space() && DeviceKeys.of(context).supported:
        _readCheckIns(push);
      case .checkInDue when _reminds():
        _readCheckIns(push, all: true);
      case .checkInReceived || .checkInDue:
        break;
      // nothing to fetch: the tap opens where the news is read
      case .workoutDigest || .commentCreated || null:
        break;
    }
  }

  /// Reads what a check-in's push is news of: its client's check-ins, or all
  /// of them when it names none, or [all]. Once a push: its arrival, its tap
  /// and its drain come together, and the first one reads for them all.
  void _readCheckIns(Push push, {bool all = false}) {
    // a push of its own for each check-in; the same one heard again within
    // the minute (its arrival, tap and drain) is the same news
    final key = '${push.topic} ${push.connectionId} ${push.data['checkInId']}';
    final now = clock.now();
    if (_checkInReads[key] case final DateTime at when now.difference(at) < const Duration(minutes: 1)) return;
    final checkIns = CheckIns.of(context);
    // marked while it is on its way, and kept only once it got through: one
    // that failed leaves the next its read
    _checkInReads[key] = now;
    final connectionId = push.connectionId;
    final feed = connectionId != null && !all && checkIns.requestOf(connectionId) != null;
    final read = switch ((connectionId, feed)) {
      // the client's check-ins alone, where their schedule is held here; with
      // none held, the schedules too, or Ask would show over one set elsewhere
      (final String connectionId, true) => checkIns.readFeed(connectionId),
      _ => checkIns.load(again: true),
    };
    unawaited(
      read.whenComplete(() {
        final through = switch ((connectionId, feed)) {
          (final String connectionId, true) => checkIns.feedRead(connectionId) && !checkIns.feedFailed(connectionId),
          _ => checkIns.status == .loaded,
        };
        if (!through && _checkInReads[key] == now) _checkInReads.remove(key);
      }),
    );
  }

  /// When each check-in push was last read for.
  final _checkInReads = <String, DateTime>{};

  /// A tap on a push: where its news is read. One with nowhere in this build
  /// opens the app where it was.
  Future<void> _open(Push push) async {
    final router = HeartRouter.of(context);
    final preferences = Preferences.of(context);
    final space = _space();
    switch (push.known) {
      // a push about a client opens Coaching (the design's rule)
      case .invitationAccepted || .workoutDigest when space:
        router.goToCoachingClients();
      case .coachingMessage:
        // the thread itself, wherever it lives: a coach's in Coaching, a
        // student's over the app (#556)
        final messages = Messages.of(context);
        if (push.threadId case final String threadId) {
          if (messages.lookup(threadId) == null) await messages.load();
          final connectionId = messages.lookup(threadId)?.connectionId;
          if (!mounted) return;
          switch ((connectionId, space && _coaches(connectionId))) {
            case (final String id, true):
              router.goToCoachingThread(id);
            case (final String id, false):
              router.openThread(id);
            case (null, true):
              router.goToCoachingMessages();
            case (null, false):
              break;
          }
        }
      // a coach's program is shown under Your coach alone (#593)
      case .programReceived || .programChanged when preferences.programsReach:
        if (push.programId case final String programId) {
          // fetched first: a tap that launched the app arrives before the
          // program is anywhere on the device
          if (Programs.of(context).lookup(programId) == null) await _fetch(push);
          if (!mounted) return;
          if (Programs.of(context).lookup(programId) case final Program program
              when preferences.programShown(program)) {
            router.goToProgram(programId);
          }
        }
      // a check-in is read on the client's page (#910)
      case .checkInReceived when space:
        // read only where keys run, joined by the arrival's own read when it
        // is still waiting; the page is where it is said either way
        if (DeviceKeys.of(context).supported) _readCheckIns(push);
        // the client's page, or the clients when the push names none
        switch (push.connectionId) {
          case final String connectionId:
            router.goToCoachingClient(connectionId);
          case null:
            router.goToCoachingClients();
        }
      // and filled in on Body, which is the client's to have on
      case .checkInDue when _reminds():
        // read again after one already on its way, which may predate the push
        _readCheckIns(push, all: true);
        router.goToBody();
      // a reaction is read on its workout, in History, with Your coach on
      case .reactionCreated when preferences.isOn(.yourCoach):
        router.goToHistory();
      case .invitationAccepted ||
          .workoutDigest ||
          .programReceived ||
          .programChanged ||
          .reactionCreated ||
          .checkInReceived ||
          .checkInDue:
      // nowhere to read these yet: comments have no screen in the app
      case .commentCreated || .threadCleared || .devicesChanged || .queueWaiting || null:
        break;
    }
  }

  /// Whether a check-in due is this person's to hear of: Body and Your coach
  /// both on, as the server's reminders are (#910).
  bool _reminds() => bodyRuns(context) && Preferences.of(context).isOn(.yourCoach);

  /// Whether the Coaching space is there: as [coachingSpaceRuns] says, so a
  /// cold launch, before the server's copy of the account, goes by what it
  /// said last time.
  bool _space() => coachingSpaceRuns(Preferences.of(context), Auth.of(context));

  /// Whether [connectionId] is one where this person coaches: its thread
  /// lives in Coaching.
  bool _coaches(String? connectionId) {
    return Coaching.of(context).clients.any((each) => each.connectionId == connectionId);
  }

  @override
  Widget build(BuildContext context) {
    return PushNoteHost(note: _note, onTap: _tapNote, onDismiss: _dismiss, child: widget.child);
  }
}
