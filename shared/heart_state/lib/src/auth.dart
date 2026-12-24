import 'dart:async';
import 'dart:typed_data';

import 'package:firebase_auth/firebase_auth.dart' as fb;
import 'package:google_sign_in/google_sign_in.dart';
import 'package:heart_models/heart_models.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart';

import 'analytics.dart';
import 'settings_sync.dart';
import 'password.dart';
import 'remote.dart';

class Auth with ChangeNotifier implements SignOutStateSentry, SettingsAccount {
  final GoogleSignIn _googleSignIn;
  final fb.FirebaseAuth _firebase;
  final void Function(User?)? onUserChange;
  final AccountService _service;

  /// Called with the session token and uid once a user is in. The token is
  /// null for an anonymous session: nothing of it may reach the server. Null
  /// for an account too when it can't be had within [tokenWait] (#915):
  /// offline, or on a slow network, with a token over an hour old. The app
  /// starts on what the device holds, and [onConnected] follows once the
  /// token arrives.
  final Future<void> Function(String?, String?)? onEnter;

  /// The account [uid]'s token arrived after [onEnter] went ahead without
  /// one (#915). It is on the client by now, through [onToken]: what start-up
  /// would have read from the server is read now.
  final void Function(String uid)? onConnected;

  /// How long start-up waits for the account's token before it goes ahead on
  /// the device's data alone. A token still valid is answered from Firebase's
  /// cache, at once; one over an hour old is a round trip.
  final Duration tokenWait;

  /// The first wait before asking for a token again, after one that didn't
  /// come; each wait after doubles, up to [_longestTokenRetry]. Coming back
  /// to the app asks at once ([registerAgain]).
  final Duration tokenRetry;

  static const _longestTokenRetry = Duration(minutes: 5);

  /// Called with the session's token when Firebase refreshes it under a
  /// session already entered: the client's copy is replaced, and nothing is
  /// started up again (#676).
  final void Function(String token)? onToken;

  /// Wipes everything the device store holds under a uid — what
  /// [eraseSession] calls before signing the anonymous session out. Null
  /// where there is nothing local to wipe.
  final Future<void> Function(String userId)? onErase;

  /// An anonymous session became an account: [fromUid] is the session's uid,
  /// [toUid] the account's — the same one when the credential was linked onto
  /// the session, another when it already had an account and the session
  /// signed into it. Called before the new user is adopted, so the store can
  /// be moved and the replay owed before anything reads under the new uid.
  final Future<void> Function(String fromUid, String toUid)? onLink;
  final void Function(dynamic error, {dynamic stacktrace})? onError;

  /// The ladder funnel is reported from here because this is the only place
  /// that can tell a link from a takeover, or a new account from a returning
  /// one. Absent in tests and in any run that must not report.
  final Analytics? analytics;

  final bool isWeb;
  final String? appleServiceId;
  final String? appleSignInRedirect;

  /// Apple's sheet: a credential for the signed-in Apple ID. The plugin's
  /// static call in the app; a fake in tests, which the plugin leaves no
  /// other way to reach.
  final AppleCredentials _appleCredentials;

  /// The remote leg's gate, shared with every state class. This is where it is
  /// decided — see [_adopt].
  final RemoteAccess remote;

  User? _user;

  @override
  User? get user => _user;

  /// The account whose copy from the server [user] carries, if any.
  String? _known;

  /// Whether [user]'s entitlements are the server's word. False from a
  /// sign-in until the server's copy of the account arrives, and with none
  /// at all: until then the account reads as one granted nothing, which a
  /// rule that turns something off on a missing entitlement must not take
  /// for an answer. A later change Firebase reports for the same account
  /// keeps what the server granted (see [_adopt]).
  bool get entitlementsKnown => _known != null && _user?.id == _known;

  /// The server's copy of the account carries both.
  @override
  bool get settingsKnown => entitlementsKnown;

  /// True for an anonymous session too: the rest of the app keys everything on
  /// a uid and an anonymous one is a uid like any other.
  bool get isLoggedIn => _user != null;

  bool _isAnonymous = false;

  /// Whether the session is Firebase's anonymous kind — a uid with no account
  /// behind it. What an account adds (sync, socials, a coach) is off, and so is
  /// the remote leg, see [RemoteAccess].
  @override
  bool get isAnonymous => _isAnonymous;

  bool _sessionUnavailable = false;

  /// There is no user and the device could not mint an anonymous one — a
  /// first launch offline, or a Firebase project without the anonymous
  /// provider enabled. The router falls back to the sign-in gate on this: a
  /// login page beats a spinner nobody can dismiss. Cleared the moment any
  /// user arrives (see [ensureSession], retried on resume).
  bool get sessionUnavailable => _sessionUnavailable;

  /// The Apple client a native sign-in is issued against — this build's bundle
  /// id, `me.heart-of.ios` or `me.heart-of.ios.dev`.
  ///
  /// Needed because revoking a Sign in with Apple grant is per-client: the
  /// server signs Apple's client secret for one client at a time, and the web
  /// flow runs against [appleServiceId] instead. Whoever obtained the code
  /// names the client rather than letting the server guess.
  ///
  /// A callback rather than a value: the bundle id comes from `AppInfo`, whose
  /// lookup is asynchronous and has usually not finished when this is built.
  /// Read on use, it is always the real one.
  final String? Function()? appleBundleId;

  /// Whether the signed-in account can prove itself with a password.
  ///
  /// False for Apple and Google accounts, which never had one — asking them
  /// for it is how account deletion came to be impossible for them.
  bool get hasPassword {
    return _firebase.currentUser?.providerData.any(
          (each) => each.providerId == 'password',
        ) ??
        false;
  }

  bool _isInitialized = false;

  bool get isInitialized => _isInitialized;

  set isInitialized(bool value) {
    _isInitialized = value;
    notifyListeners();
  }

  new({
    required this._service,
    this.onUserChange,
    this.onError,
    this.onEnter,
    this.onConnected,
    this.tokenWait = const Duration(seconds: 2),
    this.tokenRetry = const Duration(seconds: 15),
    this.onToken,
    this.onErase,
    this.onLink,
    this.analytics,
    this.isWeb = false,
    this.appleServiceId,
    this.appleSignInRedirect,
    this.appleBundleId,
    fb.FirebaseAuth? firebase,
    GoogleSignIn? googleSignIn,
    AppleCredentials? appleCredentials,
    RemoteAccess? remote,
  }) : _firebase = firebase ?? fb.FirebaseAuth.instance,
       _googleSignIn = googleSignIn ?? GoogleSignIn.instance,
       _appleCredentials = appleCredentials ?? SignInWithApple.getAppleIDCredential,
       remote = remote ?? RemoteAccess() {
    // such is the way with Google sign-in
    // on the web - Firebase does not pick it up
    if (isWeb) {
      _googleSignIn.authenticationEvents.listen((event) async {
        switch (event) {
          case GoogleSignInAuthenticationEventSignIn(
            user: GoogleSignInAccount account,
          ):
            await _loginWithGoogle(account);
            if (_enter(user?.id)) await onEnter?.call(account.authentication.idToken, user?.id);
          case GoogleSignInAuthenticationEventSignOut():
            // the session ended: the app is told like any other way out, so
            // what it held of the account goes with it (#671)
            _adopt(null);
            onUserChange?.call(null);
            notifyListeners();
        }
      });
    }

    _users = _firebase.userChanges().listen(
      // An async listener's throw is nobody's to catch: it lands as an
      // unhandled, fatal error. So every failure of a run is caught here, in
      // one place, and the subscription's own onError below only ever sees the
      // stream's.
      (user) => _onUserChanged(user).catchError(_userChangeFailed),
      onError: (error, stacktrace) {
        onError?.call(error, stacktrace: stacktrace);
      },
    );
  }

  Future<void> _onUserChanged(fb.User? user) async {
    final session = _sessionOf(user);
    // The same session again: a token refresh — which the token read below
    // sets off on most cold starts — a new name, a reload. Once the run that
    // started it is through, only what changed is done: starting it up again
    // is every launch read and the account's write twice over (#676). A run
    // that failed is no start, and this one starts it instead.
    if (session != null && session == _entered) {
      await _starting;
      if (_disposed) return;
      if (session == _entered) return _refresh(user!);
    }

    final starting = Completer<void>();
    // a token owed to the session this one replaces is owed to nobody
    if (_tokenOwed != session) _forgetToken();
    _entered = session;
    _starting = starting.future;
    // whether the app was started up for it; a registration that fails after
    // is tried again on its own, not by starting up again
    var started = false;
    try {
      // the account an anonymous session just became: its store moves and
      // its replay is owed before the uid is keyed in anywhere
      if (_linking case String from when user != null && !user.isAnonymous) {
        _linking = null;
        await onLink?.call(from, user.uid);
        if (_disposed) return;
      }
      _adopt(user);
      onUserChange?.call(_user);
      notifyListeners();
      switch (user) {
        case fb.User(isAnonymous: true, :final uid):
          // no token handed over — the anonymous leg never reaches the
          // server, and registering an account is what an account is for
          await onEnter?.call(null, uid);
          started = true;
        case fb.User user:
          // the device's data needn't wait for the server's word on the
          // session (#915): past [tokenWait], start-up goes ahead without it
          final asked = user.getIdToken();
          final token = await _within(asked);
          await onEnter?.call(token, user.uid);
          started = true;
          if (_disposed) return;
          switch (token) {
            case String():
              await _register(user.uid);
            case null:
              _oweToken(session, user, asked);
          }
        case null:
          await ensureSession();
          // the gate is decided on this answer (see the router), and the
          // router re-reads it on a user change — which this is: there is
          // still no user, and now that is settled rather than pending
          if (_sessionUnavailable) onUserChange?.call(null);
      }
      // app startup is awaited above and can outlive a torn-down tree (a
      // test's, mid-session); there is nobody left to tell
      if (_disposed) return;
      isInitialized = true;
    } catch (_) {
      // started up again on Firebase's next word — unless another session
      // has taken over since, whose run this never was
      if (!started && _entered == session) _entered = null;
      rethrow;
    } finally {
      starting.complete();
    }
  }

  static ({String uid, bool anonymous})? _sessionOf(fb.User? user) {
    return switch (user) {
      fb.User(:final uid, :final isAnonymous) => (uid: uid, anonymous: isAnonymous),
      null => null,
    };
  }

  /// A sign-in's own start-up, beside the stream's: true where the stream
  /// has not started [uid]'s session, which is then this one's to start.
  bool _enter(String? uid) {
    if (uid == null || _entered == (uid: uid, anonymous: false)) return false;
    _entered = (uid: uid, anonymous: false);
    return true;
  }

  /// The session [_onUserChanged] already started, reported again: the app
  /// hears of it only where something it shows changed, the client takes the
  /// refreshed token, and the server hears of it where it hasn't yet, or a
  /// name, address or photo changed.
  Future<void> _refresh(fb.User user) async {
    final before = _reported;
    _adopt(user);
    final changed = before != _reported;
    if (changed) {
      onUserChange?.call(_user);
      notifyListeners();
    }
    if (user.isAnonymous) return;
    if (await user.getIdToken() case final String token) {
      // Firebase brought the token a start-up went ahead without
      if (_tokenOwed == _sessionOf(user)) return _connected(user, token);
      onToken?.call(token);
    }
    if (_disposed) return;
    final out = _registering?.$1 == user.uid;
    if (changed || (!entitlementsKnown && !out)) await _register(user.uid);
  }

  /// A run of [_onUserChanged] that failed: a request that never reached the
  /// server (offline, or a socket iOS closed under a backgrounded app,
  /// HEART-OF-YOURS-2S), a token that could not refresh. None of it is a
  /// crash. The error handler decides what deserves reporting, and the app is
  /// still told the session is settled. Without a handler (a test) the error
  /// is thrown on, as loudly as it always was.
  void _userChangeFailed(Object error, StackTrace stacktrace) {
    if (!_disposed) isInitialized = true;
    switch (onError) {
      case final report?:
        report(error, stacktrace: stacktrace);
      case null:
        Error.throwWithStackTrace(error, stacktrace);
    }
  }

  /// Registers the signed-in account [uid] with the server and keeps its
  /// answer — the account's settings and entitlements — unless the session
  /// changed hands while the request was out: a late answer for an account
  /// signed out of must not bring it back.
  ///
  /// A build the server no longer serves (426) keeps the session as it is —
  /// signed in, as Firebase has it, with whatever the server last said of it.
  /// It used to be dropped to no user while Firebase still had one, and a
  /// later registration could sign them back in under the upgrade gate
  /// (#683). The gate is the client's 426 hook's to raise, and it closes the
  /// remote leg ([RemoteAccess.outdated]) until an update relaunches the app,
  /// whose first registration, on Firebase's replay of the same user, lands.
  Future<void> _register(String uid) {
    final running = _registerOnce(uid);
    _registering = (uid, running);
    return running.whenComplete(() {
      if (_registering?.$2 == running) _registering = null;
    });
  }

  /// The registration out, and for whom: a late token's (#915), which
  /// Firebase's report of the same refresh needn't send again.
  (String, Future<void>)? _registering;

  Future<void> _registerOnce(String uid) async {
    final user = _user;
    if (user == null || !_mayRegister) return;
    try {
      final saved = await _service.registerAccount(user);
      if (_disposed || _user?.id != uid) return;
      _user = saved;
      _known = uid;
      // what the server holds for the account — its settings among it
      // — has only now arrived; listeners reading those need telling
      notifyListeners();
    } on AccountDeleted {
      await _logout();
    } on UpgradeRequired catch (e) {
      onError?.call(e);
    }
  }

  /// Whether the account may be written to the server: there is one, the
  /// client has its token, and the server still serves this build.
  bool get _mayRegister => !_isAnonymous && _service.isAuthenticated && !remote.outdated();

  /// Coming back to the app: an account whose registration never reached the
  /// server — the launch was offline — tries again, rather than wait for
  /// Firebase's next word about the user, up to an hour away. Its entitlements
  /// (coaching among them) are unknown until it does.
  Future<void> registerAgain() async {
    // the token a start-up went without, perhaps to be had now: asked at
    // once rather than at the next retry, and its arrival registers
    if (_tokenOwed != null) return _askToken();
    if (entitlementsKnown) return;
    if (_user?.id case final String uid) {
      try {
        await _register(uid);
      } catch (error, stacktrace) {
        onError?.call(error, stacktrace: stacktrace);
      }
    }
  }

  /// The session [_onUserChanged] last started up: a uid, and whether it was
  /// still anonymous — the same uid as an account is a sign-in to start.
  ({String uid, bool anonymous})? _entered;

  /// The name, address and photo Firebase last reported: what the server
  /// is told again when one changes.
  (String?, String?, String?)? _reported;

  /// The run starting [_entered] up, while it is out.
  Future<void>? _starting;

  /// The session whose start-up went ahead without its token (#915), while
  /// the token is still owed: asked again until it comes, the session
  /// changes, or Firebase brings it ([_refresh]).
  ({String uid, bool anonymous})? _tokenOwed;

  /// The next ask for an owed token, and how long the one after waits.
  Timer? _tokenTimer;
  Duration? _tokenBackoff;

  /// The session an ask for the owed token is out for.
  ({String uid, bool anonymous})? _askingFor;

  /// [asked], waited for no longer than [tokenWait]: null past it, or when it
  /// fails. A late answer or failure is taken by [_oweToken].
  Future<String?> _within(Future<String?> asked) async {
    try {
      return await asked.timeout(tokenWait);
    } catch (_) {
      // offline, or a refresh that failed: the session starts without it
      return null;
    }
  }

  /// [session] started up without its token: [asked] may still bring it, and
  /// failing that it is asked again, later and later.
  void _oweToken(({String uid, bool anonymous})? session, fb.User user, Future<String?> asked) {
    if (session == null || _entered != session) return;
    _tokenOwed = session;
    _tokenBackoff = tokenRetry;
    unawaited(_takeToken(session, user, asked));
  }

  /// Asks for the owed token now, if no ask is out for it.
  Future<void> _askToken() async {
    final (session, user) = (_tokenOwed, _firebase.currentUser);
    if (session == null || user == null || _sessionOf(user) != session) return;
    if (_askingFor == session) return;
    _tokenTimer?.cancel();
    _tokenTimer = null;
    await _takeToken(session, user, user.getIdToken());
  }

  /// Takes what [asked] brings for [session]: the token is handed over,
  /// or, failing that, asked for again after the next wait. Nothing it runs
  /// into is thrown: nobody awaits it but a timer or a return to the app.
  Future<void> _takeToken(({String uid, bool anonymous}) session, fb.User user, Future<String?> asked) async {
    _askingFor = session;
    String? token;
    try {
      token = await asked;
    } catch (_) {
      // still unreachable; the next ask follows
    } finally {
      if (_askingFor == session) _askingFor = null;
    }
    if (_disposed || _tokenOwed != session || _entered != session) return;
    if (token != null) {
      try {
        await _connected(user, token);
      } catch (error, stacktrace) {
        // the token is in; a registration that failed is tried again on
        // coming back ([registerAgain])
        onError?.call(error, stacktrace: stacktrace);
      }
      return;
    }
    final wait = _tokenBackoff ?? tokenRetry;
    _tokenBackoff = switch (wait * 2) {
      final next when next > _longestTokenRetry => _longestTokenRetry,
      final next => next,
    };
    _tokenTimer?.cancel();
    _tokenTimer = Timer(wait, () {
      _tokenTimer = null;
      unawaited(_askToken());
    });
  }

  /// The owed token is in: the client takes it, the app reads what it would
  /// have at start-up, and the account is registered.
  Future<void> _connected(fb.User user, String token) async {
    _forgetToken();
    onToken?.call(token);
    onConnected?.call(user.uid);
    if (_disposed) return;
    // the remote leg is open: whoever waits on it reads now, whatever the
    // registration below makes of it
    notifyListeners();
    await _register(user.uid);
  }

  /// No token is owed any more: it came, or the session it was owed to ended.
  void _forgetToken() {
    _tokenOwed = null;
    _askingFor = null;
    _tokenBackoff = null;
    _tokenTimer?.cancel();
    _tokenTimer = null;
  }

  /// The Firebase subscription, held so [dispose] can end it.
  StreamSubscription<fb.User?>? _users;

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    _forgetToken();
    _users?.cancel();
    super.dispose();
  }

  static Auth of(BuildContext context) {
    return Provider.of<Auth>(context, listen: false);
  }

  static Auth watch(BuildContext context) {
    return Provider.of<Auth>(context, listen: true);
  }

  Future<void> initGoogleSignIn() {
    return _googleSignIn.initialize();
  }

  /// Makes sure there is a uid to key the local store on.
  ///
  /// On mobile the app works without an account, so a missing Firebase user —
  /// first launch, a sign-out, an anonymous uid Firebase has purged — is
  /// replaced by an anonymous one on the spot, and [fb.FirebaseAuth.userChanges]
  /// delivers it like any sign-in. A purged uid means a fresh, empty store;
  /// rows under the old one are keyed away from it and simply never read.
  ///
  /// The web keeps its sign-in gate (see the router), so there this is a no-op.
  /// Minting an anonymous user needs the network: a first launch offline
  /// reports the failure and is retried when the app next resumes.
  ///
  /// One attempt at a time: a sign-out is reported on more than one Firebase
  /// stream event, and a second anonymous sign-in racing the first is refused
  /// by the SDK (`admin-restricted-operation`) — which would read as the
  /// session being unavailable when it is a moment from arriving.
  Future<void> ensureSession() {
    if (isWeb || _firebase.currentUser != null) return Future.value();
    return _minting ??= _mintAnonymous().whenComplete(() => _minting = null);
  }

  Future<void>? _minting;

  Future<void> _mintAnonymous() async {
    try {
      await _firebase.signInAnonymously();
      analytics?.anonymousSessionMinted();
    } catch (error, stacktrace) {
      _sessionUnavailable = true;
      onError?.call(error, stacktrace: stacktrace);
    }
  }

  /// Takes [user] as the session: the model the app reads, whether it is an
  /// anonymous one, and — the consequence — whether the remote leg is open.
  ///
  /// Firebase knows nothing of what the server granted, and reports every
  /// change to the account (a new name, a new photo, a token refresh): the
  /// same account keeps its entitlements and settings through those, or a
  /// coach would read as one who may not coach until the server answered
  /// again, and every opt-in answer as newer than the account's.
  void _adopt(fb.User? user) {
    final previous = _user;
    // another account, or none: what the server said was about the last one
    if (previous?.id != user?.uid) _known = null;
    _user = switch ((user, previous)) {
      // the same account re-reported — a token refresh, a profile edit:
      // Firebase's name, address and photo over what the server said of it
      (final fb.User user, final User previous) when previous.id == user.uid => User(
        id: previous.id,
        displayName: user.displayName,
        email: user.email,
        avatar: user.photoURL,
        createdAt: previous.createdAt ?? user.metadata.creationTime,
        scheduledForDeletionAt: previous.scheduledForDeletionAt,
        settings: previous.settings,
        entitlements: previous.entitlements,
      )..localAvatar = previous.localAvatar,
      _ => _cast(user),
    };
    _reported = (user?.displayName, user?.email, user?.photoURL);
    _isAnonymous = user?.isAnonymous ?? false;
    remote.account = user != null && !_isAnonymous;
    if (user != null) _sessionUnavailable = false;
    analytics
      ?..setAccountState(switch (user) {
        fb.User(isAnonymous: false) => .account,
        fb.User() => .anonymous,
        null => null,
      })
      ..setAuthProvider(_providerOf(user));
  }

  /// The account's sign-in, as the reports name it.
  ///
  /// Firebase lists every provider on the user; the first is the one the
  /// account was made with, which is the one worth segmenting by — a second
  /// linked later is a different question and not one this property answers.
  /// Null for an anonymous session, which has no provider at all.
  AuthProvider? _providerOf(fb.User? user) {
    return switch (user?.providerData.firstOrNull?.providerId) {
      String id => _providerFor(id),
      null => null,
    };
  }

  static AuthProvider? _providerFor(String providerId) {
    return switch (providerId) {
      'google.com' => .google,
      'apple.com' => .apple,
      'password' => .password,
      _ => null,
    };
  }

  /// The sign-ins on the account, as Firebase lists them (#323). Empty for an
  /// anonymous session.
  Set<AuthProvider> get providers {
    return {
      for (final info in _firebase.currentUser?.providerData ?? const <fb.UserInfo>[]) ?_providerFor(info.providerId),
    };
  }

  /// The address [provider] knows the account by, when it said one.
  String? providerEmail(AuthProvider provider) {
    return _firebase.currentUser?.providerData
        .where((info) => info.providerId == provider.firebaseId)
        .firstOrNull
        ?.email;
  }

  /// Connects [provider] to the signed-in account (#323): the provider's
  /// sheet, then a link onto the same uid, so nothing moves on the server and
  /// either sheet opens this account from now on. A password is not connected
  /// here: the reset email sets one.
  ///
  /// Throws [AuthException] for a refusal the page can word — the one that
  /// matters is the provider's account already being its own Heart account —
  /// and nothing for a sheet the user backed out of.
  Future<void> connect(AuthProvider provider) async {
    final user = _firebase.currentUser;
    if (user == null || user.isAnonymous) return;
    try {
      final credential = switch (provider) {
        .google => await _googleCredential(),
        .apple => (await _askApple()).token,
        .password => throw ArgumentError.value(
          provider,
          'provider',
          'a password is set through the reset email',
        ),
      };
      if (credential == null) return;
      await user.linkWithCredential(credential);
      analytics?.signInConnected(provider: provider);
      notifyListeners();
    } on fb.FirebaseAuthException catch (e, s) {
      // already there: the row was stale, not the request wrong
      if (e.code == 'provider-already-linked') return notifyListeners();
      onError?.call(e, stacktrace: s);
      throw AuthException(.fromCode(e.code));
    } catch (e, s) {
      if (_isCancellation(e)) return;
      onError?.call(e, stacktrace: s);
      rethrow;
    }
  }

  /// Disconnects [provider] from the account — never the last one, which
  /// would leave an account nobody can open.
  Future<void> disconnect(AuthProvider provider) async {
    final user = _firebase.currentUser;
    if (user == null || providers.length < 2 || !providers.contains(provider)) return;
    try {
      await user.unlink(provider.firebaseId);
      analytics?.signInDisconnected(provider: provider);
      notifyListeners();
    } on fb.FirebaseAuthException catch (e, s) {
      onError?.call(e, stacktrace: s);
      throw AuthException(.fromCode(e.code));
    }
  }

  /// A credential the sign-in refused because its address belongs to an
  /// account under a sign-in Firebase trusts more. Kept until the person is in
  /// that way, then connected — Firebase's own recipe for the refusal.
  ({fb.AuthCredential credential, String? email})? _pending;

  Future<void> _connectPending() async {
    final user = _firebase.currentUser;
    if ((_pending, user) case ((:final credential, :final email), fb.User(email: final mine?)) when email == mine) {
      _pending = null;
      try {
        await user!.linkWithCredential(credential);
        analytics?.signInConnected(
          provider: _providerFor(credential.providerId) ?? .password,
        );
        notifyListeners();
      } on fb.FirebaseAuthException catch (e, s) {
        // the account is in either way; the connect can be made from Settings
        onError?.call(e, stacktrace: s);
      }
    }
  }

  /// The anonymous uid a sign-in is under way from, until the stream delivers
  /// the account that replaces it — see [onLink].
  String? _linking;

  /// Runs [signIn] as a sign-in *from* the anonymous session, when there is
  /// one: the remote leg is held closed from this moment — the account will
  /// arrive before its store has been replayed, and the sweeps must not run
  /// ahead of the replay (see [RemoteAccess.replaying]) — and the stream
  /// handler is told which uid the account is taking over from. A sign-in
  /// that fails or is abandoned puts both back.
  ///
  /// Signed in to already, or not at all (the web's gate): a plain sign-in.
  Future<T> _fromAnonymous<T>(Future<T> Function() signIn) async {
    if (_firebase.currentUser case fb.User(isAnonymous: true, :final uid)) {
      _linking = uid;
      remote.replaying = true;
      try {
        return await signIn();
      } catch (_) {
        _linking = null;
        remote.replaying = false;
        rethrow;
      }
    }
    return signIn();
  }

  /// Links [credential] onto the anonymous session where there is one — the
  /// uid survives, the account is new — and signs in with it instead where it
  /// already has an account, which is the one case linking refuses. Without
  /// an anonymous session it is a sign-in like any other.
  /// The [AccountArrival] beside the credential is this method's alone to
  /// report: it is the only place that knows which of the three branches
  /// below ran, and the caller cannot tell them apart afterwards.
  ///
  /// Google's alone since Apple signs in directly ([_signInFromAnonymous]):
  /// its credential survives a second use, which the refusal below needs.
  Future<(fb.UserCredential, AccountArrival)> _linkOrSignIn(fb.AuthCredential credential) {
    return _fromAnonymous(() async {
      final anonymous = _firebase.currentUser;
      if (anonymous == null || !anonymous.isAnonymous) {
        return (
          await _firebase.signInWithCredential(credential),
          AccountArrival.direct,
        );
      }
      try {
        return (
          await anonymous.linkWithCredential(credential),
          AccountArrival.linked,
        );
      } on fb.FirebaseAuthException catch (e) {
        // `email-already-in-use` is the same refusal one step removed: the
        // credential is new, but its email already belongs to an account
        // under another provider. A sign-in with it lands on that account
        // wherever Firebase trusts this provider for the address — Google
        // for its own mail — and fails as an ordinary sign-in error
        // everywhere else, which is what the link already did.
        if (e.code case != 'credential-already-in-use' && != 'email-already-in-use') rethrow;
        // Firebase hands back a credential for this handover with
        // `credential-already-in-use`; Google's own survives a second use, so
        // it is the fallback.
        final next = e.credential ?? credential;
        try {
          return (
            await _firebase.signInWithCredential(next),
            AccountArrival.takeover,
          );
        } on fb.FirebaseAuthException catch (refusal) {
          if (refusal.code == 'account-exists-with-different-credential') {
            _pending = (credential: next, email: refusal.email);
          }
          rethrow;
        }
      }
    });
  }

  /// Signs in with [credential] outright, never linking it first — Apple's
  /// path. An Apple identity token is redeemed by Firebase exactly once, and a
  /// link that is refused (the Apple ID already has an account, the usual case
  /// for anyone signing back in) spends it: the sign-in after it then needed
  /// the sheet a second time, and the credential Firebase hands back for the
  /// handover failed on a real phone with "accessToken or refreshToken is nil"
  /// (HEART-OF-YOURS-DEV-6K). One sheet, one sign-in.
  ///
  /// From the anonymous session the uid changes even for a new account, and
  /// the session's store follows it the way a takeover's does ([onLink]); the
  /// anonymous user is left behind, empty and unreachable.
  Future<(fb.UserCredential, AccountArrival)> _signInFromAnonymous(fb.AuthCredential credential) {
    return _fromAnonymous(() async {
      final fromAnonymous = _firebase.currentUser?.isAnonymous ?? false;
      try {
        final signedIn = await _firebase.signInWithCredential(credential);
        return (
          signedIn,
          switch ((fromAnonymous, _isNewAccount(signedIn))) {
            (false, _) => AccountArrival.direct,
            (true, true) => AccountArrival.moved,
            (true, false) => AccountArrival.takeover,
          },
        );
      } on fb.FirebaseAuthException catch (refusal) {
        // the address has an account under a sign-in Firebase trusts more:
        // kept, to be connected once the person is in that way
        if (refusal.code == 'account-exists-with-different-credential') {
          _pending = (credential: refusal.credential ?? credential, email: refusal.email);
        }
        rethrow;
      }
    });
  }

  Future<void> _loginWithGoogle(GoogleSignInAccount user) async {
    if (user.authentication case GoogleSignInAuthentication(:String? idToken)) {
      final cred = fb.GoogleAuthProvider.credential(idToken: idToken);
      return _loginWithCredential(cred, provider: .google);
    }
  }

  Future<PasswordValidationStatus> validatePassword(String password) {
    return _firebase.validatePassword(_firebase, password);
  }

  /// Google's sheet: a Firebase credential for the account picked, or null
  /// when Google answered without an id token.
  Future<fb.OAuthCredential?> _googleCredential() async {
    await _googleSignIn.initialize();
    final account = await _googleSignIn.authenticate(
      scopeHint: ['profile', 'email'],
    );
    return switch (account.authentication.idToken) {
      String idToken => fb.GoogleAuthProvider.credential(idToken: idToken),
      null => null,
    };
  }

  Future<void> loginWithGoogle() async {
    analytics?.signupStarted(provider: .google, fromAnonymous: _isAnonymous);
    try {
      if (await _googleCredential() case final cred?) {
        return await _loginWithCredential(cred, provider: .google);
      }
    } on fb.FirebaseAuthException catch (e, s) {
      _reportFailure(e, provider: .google);
      onError?.call(e, stacktrace: s);
      throw AuthException(.fromCode(e.code));
    } catch (e, s) {
      _reportFailure(e, provider: .google);
      if (!_isCancellation(e)) onError?.call(e, stacktrace: s);
    }
  }

  /// One pass through Apple's sheet: the identity token as a Firebase
  /// credential, with the name and email Apple says once, on the first
  /// authorization, and never again.
  ///
  /// The identity token alone. The authorization code beside it is what a
  /// server exchanges with Apple, and Apple honours it exactly once — so
  /// handing it to Firebase here spends it for nothing, and leaves account
  /// deletion with no grant to revoke. Firebase needs only the id token.
  Future<({fb.OAuthCredential token, String? email, String? name})> _askApple() async {
    final credential = await _appleCredentials(
      scopes: [.email, .fullName],
      webAuthenticationOptions: switch ((appleServiceId, appleSignInRedirect)) {
        (String clientId, String redirect) => WebAuthenticationOptions(
          clientId: clientId,
          redirectUri: Uri.parse(redirect),
        ),
        _ => null,
      },
    );
    final name = switch ((credential.givenName, credential.familyName)) {
      (String first, String last) when first.isNotEmpty && last.isNotEmpty => '$first $last',
      (String first, _) when first.isNotEmpty => first,
      (_, String last) when last.isNotEmpty => last,
      _ => null,
    };
    return (
      token: fb.OAuthProvider('apple.com').credential(idToken: credential.identityToken),
      email: credential.email,
      name: name,
    );
  }

  Future<void> loginWithApple() async {
    analytics?.signupStarted(provider: .apple, fromAnonymous: _isAnonymous);
    try {
      final apple = await _askApple();
      return await _loginWithCredential(
        apple.token,
        provider: .apple,
        appleEmail: apple.email,
        appleName: apple.name,
        // a token Firebase redeems once is never spent on a link first
        signIn: _signInFromAnonymous,
      );
    } on SignInWithAppleCredentialsException catch (e) {
      if (e.message.contains('popup_closed_by_user')) {
        return;
      }
      _reportFailure(e, provider: .apple);
    } on fb.FirebaseAuthException catch (e, s) {
      // the page shows this one as words; silently stopping the spinner is
      // how "couldn't log in with Apple" had no message behind it
      _reportFailure(e, provider: .apple);
      onError?.call(e, stacktrace: s);
      throw AuthException(.fromCode(e.code));
    } catch (e, s) {
      _reportFailure(e, provider: .apple);
      if (_isCancellation(e)) return;
      return onError?.call(e, stacktrace: s);
    }
  }

  Future<void> _loginWithCredential(
    fb.OAuthCredential credential, {
    required AuthProvider provider,
    String? appleName,
    String? appleEmail,
    Future<(fb.UserCredential, AccountArrival)> Function(fb.AuthCredential)? signIn,
  }) {
    return (signIn ?? _linkOrSignIn)(credential).then<void>((result) async {
      final (cred, arrival) = result;
      // Apple says the name once, on the first authorization, and Firebase
      // does not keep it: written only to memory, it was gone the moment the
      // user stream re-read the account — which registered it nameless, and
      // the server stores the name it is sent, null included. So it goes to
      // Firebase first, as the email sign-up's does, and every later read
      // of the account carries it.
      if ((appleName, cred.user) case (String name, fb.User user) when (user.displayName ?? '').isEmpty) {
        await user.updateDisplayName(name);
      }
      _adopt(_firebase.currentUser ?? cred.user);
      _user = _user?.copyWith(displayName: appleName, email: appleEmail);
      _reportArrival(cred, provider: provider, arrival: arrival);

      if (_user?.id case final String uid) await _register(uid);
      notifyListeners();
      await _connectPending();
    });
  }

  /// A new account or a returning one, as Firebase saw it rather than as the
  /// method that was called would guess — a social sign-in is both doors.
  /// `isNewUser` is absent on a credential that came from somewhere other than
  /// a sign-in, and "returning" is the safer reading of that silence.
  void _reportArrival(
    fb.UserCredential cred, {
    required AuthProvider provider,
    required AccountArrival arrival,
  }) {
    switch (_isNewAccount(cred)) {
      case true:
        analytics?.signupCompleted(provider: provider, arrival: arrival);
      case false:
        analytics?.loginCompleted(provider: provider, arrival: arrival);
    }
  }

  bool _isNewAccount(fb.UserCredential cred) {
    try {
      return cred.additionalUserInfo?.isNewUser ?? false;
    } catch (_) {
      // Not every `UserCredential` implementation answers this — the test
      // double throws on it. A sign-in that worked must not fail because the
      // line about it could not be written, and "returning" is the safer
      // reading of an answer nobody gave.
      return false;
    }
  }

  /// Counts a sign-in that did not happen, by *code* — a
  /// `FirebaseAuthException`'s message is copy, and an Apple one is localized
  /// before it ever reaches here. An error with no code of its own reports its
  /// type, which is an identifier too.
  void _reportFailure(Object error, {required AuthProvider provider}) {
    if (_isCancellation(error)) return;
    analytics?.signupFailed(
      provider: provider,
      reason: switch (error) {
        AuthException(:final reason) => reason.name,
        fb.FirebaseAuthException(:final code) => code,
        GoogleSignInException(:final code) => code.name,
        SignInWithAppleAuthorizationException(:final code) => code.name,
        _ => error.runtimeType.toString(),
      },
    );
  }

  /// Backing out of a sign-in sheet is not a failure — not for analytics, and
  /// not for Sentry.
  ///
  /// It is the most common way any of these ends, and counting it would bury
  /// the errors the metric exists to find under a number that only says how
  /// often people change their mind.
  bool _isCancellation(Object error) {
    return switch (error) {
      GoogleSignInException(:final code) => code == GoogleSignInExceptionCode.canceled,
      SignInWithAppleAuthorizationException(:final code) => code == AuthorizationErrorCode.canceled,
      SignInWithAppleCredentialsException(:final message) => message.contains(
        'popup_closed_by_user',
      ),
      _ => false,
    };
  }

  /// Logging in is signing into an account that exists, so from an anonymous
  /// session this is always the uid-changing case: the session's store moves
  /// onto the account (see [onLink]), never the other way round.
  Future<void> logInWithEmailAndPassword({
    required String email,
    required String password,
  }) {
    final wasAnonymous = _isAnonymous;
    return _toFirebase<fb.UserCredential>(
          _fromAnonymous(
            () => _firebase.signInWithEmailAndPassword(
              email: email,
              password: password,
            ),
          ),
        )
        .onError<Object>((error, stacktrace) {
          _reportFailure(error, provider: .password);
          // Reported, not handled: the presentation layer still has to see this
          // exactly as it did before, stack trace included.
          Error.throwWithStackTrace(error, stacktrace);
        })
        .then((cred) async {
          // Signing in with a password never links: an anonymous session that
          // does it is always the takeover path, and `onLink` moves its rows.
          analytics?.loginCompleted(
            provider: .password,
            arrival: wasAnonymous ? .takeover : .direct,
          );
          // the stream usually got here first; adopting again is harmless and
          // makes sure an anonymous session does not read as one past this point
          _adopt(cred?.user);
          // from an anonymous session the stream handler owns the rest: it moves
          // the store first, and only then keys the new uid in — starting the
          // app up here as well would read the store while the rows are moving
          await _connectPending();
          if (wasAnonymous || !_enter(cred?.user?.uid)) return;
          onEnter?.call(await cred?.user?.getIdToken(), cred?.user?.uid);
          if (cred?.user?.uid case final String uid) await _register(uid);
        });
  }

  /// From an anonymous session the account is made *on* the session — the
  /// email credential is linked onto it and the uid survives, so everything
  /// the device holds is already the account's; only the replay is owed. An
  /// email that already has an account is the same refusal it always was.
  Future<void> signUpWithEmailAndPassword({
    required String email,
    required String password,
    String? name,
  }) async {
    analytics?.signupStarted(provider: .password, fromAnonymous: _isAnonymous);

    final status = await validatePassword(password);
    if (!status.isValid) {
      final refusal = PasswordRequirementsNotMet(status: status);
      // A refused password is a sign-up that did not happen, and the only one
      // of these the app decides on its own — worth telling from Firebase's.
      _reportFailure(refusal, provider: .password);
      throw refusal;
    }

    final wasAnonymous = _isAnonymous;
    final cred =
        await _toFirebase<fb.UserCredential>(
          _fromAnonymous(
            () => switch (_firebase.currentUser) {
              fb.User(isAnonymous: true) && final session => session.linkWithCredential(
                fb.EmailAuthProvider.credential(
                  email: email,
                  password: password,
                ),
              ),
              _ => _firebase.createUserWithEmailAndPassword(
                email: email,
                password: password,
              ),
            },
          ),
        ).onError<Object>((error, stacktrace) {
          _reportFailure(error, provider: .password);
          Error.throwWithStackTrace(error, stacktrace);
        });

    // An anonymous session links the credential on, so the uid it already had
    // survives; anything else creates the account outright.
    analytics?.signupCompleted(
      provider: .password,
      arrival: wasAnonymous ? .linked : .direct,
    );

    if (name case String name) {
      if (cred?.user case fb.User user) {
        await user.updateDisplayName(name);
        _adopt(user);

        updateName(name);
        notifyListeners();
      }
    }

    if (!(cred?.user?.emailVerified ?? false)) {
      cred?.user?.sendEmailVerification();
    }

    // the stream handler starts the app up for a session that just linked —
    // see logInWithEmailAndPassword
    if (wasAnonymous || !_enter(cred?.user?.uid)) return;
    return onEnter?.call(await cred?.user?.getIdToken(), cred?.user?.uid);
  }

  Future<void> updateName(String? name) async {
    _firebase.currentUser?.updateDisplayName(name);
  }

  Future<void> sendPasswordRecoveryEmail(String email) {
    return _toFirebase<void>(_firebase.sendPasswordResetEmail(email: email));
  }

  Future<T?> _toFirebase<T>(Future<T?> action) async {
    try {
      return await action;
    } on fb.FirebaseAuthException catch (error) {
      throw AuthException(AuthExceptionReason.fromCode(error.code));
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
      return Future.error(error);
    }
  }

  static Future<bool> isAppleSignInAvailable() {
    return SignInWithApple.isAvailable();
  }

  Future<void> _logout() async {
    _pending = null;
    await _googleSignIn.initialize();
    await _googleSignIn.signOut();
    await _firebase.signOut();
  }

  static User? _cast(fb.User? user, {List<String> entitlements = const []}) {
    if (user == null) return null;
    return User(
      email: user.email,
      id: user.uid,
      displayName: user.displayName,
      avatar: user.photoURL,
      createdAt: user.metadata.creationTime,
      entitlements: entitlements,
    );
  }

  @override
  FutureOr<void> onSignOut() {
    return _logout();
  }

  /// Writes [settings] to the account and keeps what the server returns — it
  /// merges into what it holds (heart-api#89), so the answer is the account's
  /// settings as a whole. Null for a session with no account behind it, or no
  /// token yet: those have nowhere to write to, and a later sign-in carries
  /// the change instead.
  @override
  Future<Settings?> saveSettings(Settings settings) async {
    final user = _user;
    if (user == null || !_mayRegister) return null;
    final saved = await _service.registerAccount(
      user.copyWith(settings: settings),
    );
    // the session may have changed hands while the write was out
    if (_user?.id != saved.id) return null;
    _user = saved;
    _known = saved.id;
    notifyListeners();
    return saved.settings;
  }

  Future<String?>? get sessionToken => _firebase.currentUser?.getIdToken();

  /// Re-authenticates the way the account was actually created, then schedules
  /// it for deletion.
  ///
  /// [password] is only read for an account that has one. Apple and Google
  /// accounts never did, and asking them for it is how deletion came to be
  /// impossible for them: they were shown a prompt they could not answer and
  /// told their credentials were invalid.
  ///
  /// An Apple re-authentication yields one more thing than proof — the
  /// authorization code the server needs to revoke the Sign in with Apple
  /// grant when the deletion eventually runs. It is taken from *this*
  /// re-authentication rather than from sign-in because Apple honours a code
  /// once and expires it in minutes, and this is the only moment close enough
  /// to the deletion to matter.
  ///
  /// [onScheduled] runs once the server has accepted the deletion and before
  /// the session ends — where the caller forgets what the session held, so
  /// nothing of the deleted account lingers into the anonymous session that
  /// replaces it. The same order as a sign-out: memory first, then Auth.
  Future<void> scheduleAccountForDeletion({
    String? password,
    required void Function(String?) onAuthenticate,
    VoidCallback? onScheduled,
  }) async {
    Future<void> callback() async {
      if (_user?.id case String accountId) {
        final (credential, appleGrant) = await _reauthentication(password);
        final authenticated = await _firebase.currentUser?.reauthenticateWithCredential(credential);
        onAuthenticate(await authenticated?.user?.getIdToken());
        try {
          await _service.deleteAccount(
            accountId: accountId,
            appleGrant: appleGrant,
          );
          analytics?.accountDeletionScheduled();
          onScheduled?.call();
          await _logout();
        } on UpgradeRequired catch (e) {
          onError?.call(e);
        }
      }
    }

    return _toFirebase(callback());
  }

  /// A fresh credential for the provider this account signs in with, plus the
  /// Apple grant where there is one.
  ///
  /// Apple's credential is built from the identity token **only**. The
  /// authorization code beside it is single-use, and spending it on Firebase
  /// here would leave nothing for the server to exchange — the revocation
  /// would fail silently weeks later, which is the failure this whole path
  /// exists to avoid.
  Future<(fb.AuthCredential, AppleDeletionGrant?)> _reauthentication(
    String? password,
  ) async {
    final providers = _firebase.currentUser?.providerData.map((each) => each.providerId).toSet() ?? {};

    if (providers.contains('apple.com')) {
      final apple = await SignInWithApple.getAppleIDCredential(
        scopes: [.email, .fullName],
        webAuthenticationOptions: switch ((
          appleServiceId,
          appleSignInRedirect,
        )) {
          (String clientId, String redirect) => WebAuthenticationOptions(
            clientId: clientId,
            redirectUri: Uri.parse(redirect),
          ),
          _ => null,
        },
      );
      final credential = fb.OAuthProvider('apple.com').credential(idToken: apple.identityToken);
      // The web flow is issued against the Services ID, a native one against
      // the bundle id. Without a client there is nothing the server could sign
      // for, so the deletion goes ahead unrevoked rather than not at all.
      final client = isWeb ? appleServiceId : appleBundleId?.call();
      return (
        credential,
        switch ((apple.authorizationCode, client)) {
          (String code, String id) when code.isNotEmpty => AppleDeletionGrant(
            authorizationCode: code,
            clientId: id,
          ),
          _ => null,
        },
      );
    }

    if (providers.contains('google.com')) {
      await _googleSignIn.initialize();
      final account = await _googleSignIn.authenticate(
        scopeHint: ['profile', 'email'],
      );
      return (
        fb.GoogleAuthProvider.credential(
          idToken: account.authentication.idToken,
        ),
        null,
      );
    }

    return (
      fb.EmailAuthProvider.credential(
        email: _user?.email ?? '',
        password: password ?? '',
      ),
      null,
    );
  }

  /// "Erase my data", the anonymous session's counterpart to account deletion.
  ///
  /// There is no account to delete and nothing on a server, so what the user
  /// holds is the device store under their uid — [onErase] wipes it — and the
  /// session itself, which is signed out. On mobile a missing user is replaced
  /// by a fresh anonymous one at once (see [ensureSession]), so the app comes
  /// back under a new uid with nothing keyed to it: a first launch, minus the
  /// onboarding, whose flag is the device's and not touched here.
  ///
  /// The in-memory state is the caller's to clear — see `eraseState`, which
  /// pairs this with the same fan-out a sign-out gets. Refused for a session
  /// with an account behind it: that one deletes its account instead, and
  /// its local mirror is a copy of what the server keeps.
  Future<void> eraseSession() async {
    if (!_isAnonymous) return;
    if (_user?.id case String uid) {
      await onErase?.call(uid);
      // Firebase alone, not [_logout]: an anonymous session was never signed
      // into Google, and there is nothing to gain from initialising that
      // plugin only to sign out of it.
      await _firebase.signOut();
    }
  }

  Future<void> deleteAccountDeletionSchedule() async {
    switch (_user) {
      case User(
        :final id,
        :final displayName,
        :final email,
        :final avatar,
        :final createdAt,
        :final settings,
        :final entitlements,
      ):
        await _service.undoAccountDeletion();
        analytics?.accountDeletionCancelled();
        // Rebuilt rather than copied, because clearing the schedule is the
        // whole point and `copyWith` cannot express it: it carries
        // `scheduledForDeletionAt` over from `this` and takes no parameter for
        // it. This used to be `copyWith()` and worked only because that field
        // was once a parameter there, so omitting it nulled the value — a
        // dependency bump changed that quietly, the timestamp survived the
        // undo, and the router sent the user straight back to the goodbye
        // page. Naming every field keeps the omission deliberate and visible.
        _user = User(
          id: id,
          displayName: displayName,
          email: email,
          avatar: avatar,
          createdAt: createdAt,
          settings: settings,
          entitlements: entitlements,
        );
        notifyListeners();
    }
  }

  Future<({String url, Map<String, String> fields})?> getAvatarUploadLink({
    String? imageMimeType,
  }) async {
    if (user?.id case String userId) {
      return _service.getAvatarUploadLink(userId, imageMimeType: imageMimeType);
    }
    return null;
  }

  /// Reported on the way in rather than on success: the 404 that broke avatar
  /// upload on prod was invisible precisely because nothing counted attempts.
  Future<bool> updateAvatar(
    (Uint8List, {String? mimeType, String? name}) localImage,
    String avatarStorage, {
    void Function(int bytes, int totalBytes)? onProgress,
    void Function(String url)? onDone,
  }) async {
    if (user case User user) {
      analytics?.avatarUpdated();
      // update local image and notify the UI
      user.localAvatar = localImage.$1;
      notifyListeners();
      try {
        // get pre-signed URL for the upload
        final uploadLink = await _service.getAvatarUploadLink(
          user.id,
          imageMimeType: localImage.mimeType,
        );
        if (uploadLink != null) {
          // push the image to the bucket
          final avatar = (
            'file',
            localImage.$1,
            contentType: localImage.mimeType,
            filename: localImage.name,
          );
          final success = await _service.uploadFile(
            uploadLink,
            avatar,
            onProgress: onProgress,
          );
          if (success) {
            // if it succeeds, store the URL in the database
            // and notify Firebase about it
            await Future.delayed(const Duration(seconds: 5));
            final resultingUrl = '$avatarStorage/${user.id}?v=${DateTime.now().millisecondsSinceEpoch}';
            _firebase.currentUser?.updatePhotoURL(resultingUrl);
            onDone?.call(resultingUrl);
          }
          return success;
        }
      } catch (e, s) {
        onError?.call(e, stacktrace: s);
        return false;
      }
    }
    return false;
  }

  Future<bool> removeAvatar() async {
    user
      ?..localAvatar = null
      ..remoteAvatar = null;
    _firebase.currentUser?.updateProfile(photoURL: null);

    if (user?.id case String userId) {
      // not waited on, so a failure is reported here rather than left loose
      unawaited(
        _service
            .removeAvatar(userId)
            .then<void>(
              (_) {},
              onError: (Object error, StackTrace stacktrace) => onError?.call(error, stacktrace: stacktrace),
            ),
      );
    }

    notifyListeners();
    return true;
  }
}

enum AuthExceptionReason {
  invalidEmail,
  wrongPassword,
  userDisabled,
  userNotFound,
  emailInUse,

  /// The email already has an account under another sign-in, and Firebase
  /// will not hand it to this one.
  accountUnderOtherProvider,

  /// The provider's account is already a Heart account of its own, so it
  /// cannot be connected to this one (#323).
  providerInUse,
  weakPassword,
  networkRequestFailed,
  unknown;

  factory fromCode(String code) {
    return switch (code) {
      'wrong-password' => wrongPassword,
      'invalid-credential' => wrongPassword,
      'invalid-email' => invalidEmail,
      'user-disabled' => userDisabled,
      'user-not-found' => userNotFound,
      'email-already-in-use' => emailInUse,
      'account-exists-with-different-credential' => accountUnderOtherProvider,
      'credential-already-in-use' => providerInUse,
      'weak-password' => weakPassword,
      'network-request-failed' => networkRequestFailed,
      _ => unknown,
    };
  }
}

class AuthException implements Exception {
  final AuthExceptionReason reason;

  new(this.reason);

  @override
  String toString() {
    return reason.toString();
  }
}

/// The shape of `SignInWithApple.getAppleIDCredential`, so a test can stand
/// in for the sheet.
typedef AppleCredentials = Future<AuthorizationCredentialAppleID> Function({
  required List<AppleIDAuthorizationScopes> scopes,
  WebAuthenticationOptions? webAuthenticationOptions,
});

extension AuthProviderFirebase on AuthProvider {
  /// Firebase's name for the provider, as `providerData` lists it.
  String get firebaseId => switch (this) {
    .google => 'google.com',
    .apple => 'apple.com',
    .password => 'password',
  };
}
