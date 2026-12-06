import 'package:heart_models/heart_models.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'analytics.dart';
import 'remote.dart';

/// A history page the server could not hand over. The fetch has reported its
/// own failure by the time this is thrown; this only stops the run.
class const HistoryUnavailable() implements Exception;

/// The account's own totals, collection by collection.
///
/// Defined here rather than added to `AccountService`: that interface is the
/// contract heart-api implements, and the app has no server-side counting to
/// implement (the API takes the same view — see its `ApiProfileService`). The
/// app adapts `Api` onto this, the way `RemoteExercisePreferenceService` is
/// adapted.
abstract interface class RemoteAccountSummaryService {
  Future<AccountSummary> getAccountSummary();
}

/// The same shape, from the store, plus the mark that says the store is whole.
///
/// Only the collections a mirror can honestly count appear in [mirrorSummary]
/// — the database decides which.
abstract interface class LocalMirrorService {
  Future<AccountSummary> mirrorSummary(String userId);

  /// Whether [userId]'s history has been paged down in full on this device.
  Future<bool> isHistoryBackfilled(String userId);

  /// Records that it has. Cleared by an erase, and never written on a run that
  /// could not confirm the count.
  Future<void> markHistoryBackfilled(String userId);

  /// Takes the mark back — see [Backfill.resync].
  Future<void> clearHistoryBackfilled(String userId);
}

/// One page of older history, stored and absorbed: how many rows it carried,
/// and whether the server has more behind it.
typedef BackfillPage = ({int stored, bool more});

enum BackfillStatus {
  /// Nothing to show: never run, already whole, or finished.
  idle,

  running,

  /// A page could not be fetched. The run stopped where it stood and the mark
  /// was not written, so the next launch — or [retry] — picks it up.
  failed,
}

/// Fills in the history the mirror does not hold, once per account per device.
///
/// The pull counterpart of [Upsync]. The account's workouts are paged, and
/// `initHistory` only ever asks for the newest page, so a device that has not
/// been scrolled through History holds a *prefix* — and every number the app
/// computes locally is computed off that prefix: the per-week chart
/// (`Stats.getWorkoutSummary`), a workouts goal (`getMonthlyWorkoutCount`),
/// the exercise charts, the records, the export. None of them are wrong about
/// the rows they see; they are seeing the wrong rows.
///
/// So the fix is not to warn the user, it is to stop being a prefix.
///
/// **The mark, not the endpoint, decides whether to work.** `GET
/// /accounts/summary` is not polled: a launch under a marked uid makes no
/// request at all, and an unmarked one makes exactly one — which answers both
/// questions at once, "is this device short?" and "short of what?", the second
/// being the total the row counts towards. A device that is already whole
/// settles on that one call without paging.
class Backfill with ChangeNotifier implements SignOutStateSentry {
  final LocalMirrorService _local;
  final RemoteAccountSummaryService _remote;
  final RemoteAccess _access;

  /// Fetches, stores and absorbs the next older page — `Workouts`' own paging,
  /// minus the flag that puts a spinner on History's tail. This is background
  /// work and must not look like the user asked for a page.
  final Future<BackfillPage> Function() _nextPage;

  /// Starts `Workouts`' paging over from the newest page, for [recheck]: a
  /// walk that reached the end has no page left to hand over.
  final VoidCallback? _rewind;

  final void Function(dynamic error, {dynamic stacktrace})? onError;

  new({
    required this._local,
    required this._remote,
    required this._nextPage,
    this._rewind,
    RemoteAccess? access,
    this.analytics,
    this.onError,
  }) : _access = access ?? RemoteAccess();

  /// The account's true workout count passes through here — the server's own,
  /// not the page the mirror happens to hold — which makes this the only
  /// honest place to say how far along a user is. Absent in tests.
  final Analytics? analytics;

  static Backfill of(BuildContext context) => Provider.of<Backfill>(context, listen: false);

  static Backfill watch(BuildContext context) => Provider.of<Backfill>(context, listen: true);

  BackfillStatus _status = .idle;

  BackfillStatus get status => _status;

  /// The uid the current or last run was for.
  String? userId;

  int _done = 0;

  int _total = 0;

  /// Workouts the mirror holds, and the account's own count. [total] is `0`
  /// when the summary could not be read — the run goes ahead on the server's
  /// `hasMore` alone, and the row shows an indeterminate bar.
  int get done => _done;

  int get total => _total;

  Future<void>? _running;

  /// Whether this device is known to hold [userId]'s whole history: the mark
  /// was found, or written by a run. What History's filter (#610) searches
  /// is then all of it, though `Workouts.hasMoreHistory` — the server's word
  /// about its own pages — still says there is more to page.
  bool get isWhole => _whole;
  bool _whole = false;

  @override
  void onSignOut() {
    // a run still going is the old account's; it checks at every page
    userId = null;
    _running = null;
    _whole = false;
    _status = .idle;
    _done = 0;
    _total = 0;
    _recheckedAt = null;
    _catchingUp = false;
    notifyListeners();
  }

  /// Runs the backfill from wherever the mirror stands. Shares one run between
  /// concurrent callers.
  Future<void> run(String uid) {
    return _running ??= _run(uid).whenComplete(() => _running = null);
  }

  /// The account gained rows this device did not put there: a Strong import,
  /// which is written server-side and lands whole (heart-api#44). The mark was
  /// earned against the account as it stood *before* that, so it is now a claim
  /// this device cannot make — it goes, and the run starts over.
  ///
  /// Without this the newest page is all an import ever brings down. A brand
  /// new account is marked the moment it signs in, seconds before the import
  /// fills it, and 21 imported workouts arrive as the 20 the first page holds.
  Future<void> resync(String uid) async {
    await _local.clearHistoryBackfilled(uid);
    _whole = false;
    return run(uid);
  }

  /// Back in the app: the account may hold a workout this device did not write
  /// and the newest page does not carry, one an assistant logged for a day
  /// long past (#801). Nothing tells the device of it, so the account's count
  /// is asked for, at most once every ten minutes, and only by a device that
  /// believes itself whole: an unmarked one is [run]'s. An account that holds
  /// more than the mirror is paged again from the top, quietly, and only as
  /// far down as it takes for the two counts to meet.
  ///
  /// Answers whether it paged. The count is a safe thing to decide this by
  /// (see docs/2026-09-07.history-backfill.md): it only decides whether to do
  /// more work. It cannot see a workout added while another was deleted.
  Future<bool> recheck(String uid, {DateTime? now}) async {
    final at = now ?? DateTime.now();
    final last = _recheckedAt;
    if (last != null && at.difference(last) < const Duration(minutes: 10)) return false;
    if (_running != null || !_access.allowed) return false;
    // taken now, so a second return meanwhile does not ask again
    _recheckedAt = at;
    if (!await _local.isHistoryBackfilled(uid)) return false;

    final target = await _accountWorkouts();
    if (target == null) {
      // not read: the next time back asks again
      _recheckedAt = last;
      return false;
    }
    final held = await _heldWorkouts(uid);
    // a run started meanwhile, or the session ended: theirs now
    if (held >= target || _running != null || !_access.allowed) return false;
    if (userId case String current when current != uid) return false;

    await _local.clearHistoryBackfilled(uid);
    _whole = false;
    _rewind?.call();
    _catchingUp = true;
    await run(uid).whenComplete(() => _catchingUp = false);
    return true;
  }

  DateTime? _recheckedAt;

  /// A run [recheck] started: no row for it, and it stops at the page that
  /// makes the mirror as long as the account.
  bool _catchingUp = false;

  /// Retries a run that stopped on an unreachable server.
  Future<void> retry() {
    return switch (userId) {
      String uid => run(uid),
      null => Future.value(),
    };
  }

  Future<void> _run(String uid) async {
    userId = uid;
    // no account, or an upsync still replaying into one: the replay owns the
    // wire until it is done, and re-pulls afterwards
    if (!_access.allowed) return;
    if (await _local.isHistoryBackfilled(uid)) return _markedWhole();

    final held = await _heldWorkouts(uid);
    final target = await _accountWorkouts();
    // The server's count where it answered, the mirror's otherwise. Set on
    // every launch, because the bucket someone is in is the thing that moves.
    analytics?.setWorkoutsBucket(target ?? held);

    // Already whole — the common case for an install upgrading into this,
    // and the whole point of asking before paging. One request, no row.
    if (target case int count when held >= count) {
      await _local.markHistoryBackfilled(uid);
      return _markedWhole();
    }

    _done = held;
    _total = target ?? 0;
    // nobody asked for a catch-up and nobody waits on it: it shows no row
    final quiet = _catchingUp;
    if (!quiet) _status = .running;
    notifyListeners();

    var pages = 0;
    while (true) {
      // signed out mid-run: the pages that follow would be someone else's
      if (userId != uid) return;
      pages++;

      final BackfillPage(:stored, :more) = switch (await _page()) {
        BackfillPage page => page,
        null => (stored: 0, more: false),
      };

      if (_status == .failed) {
        // a quiet run has no Retry to offer: the mark is off, so the next
        // launch runs it in the open
        if (quiet) _status = .idle;
        notifyListeners();
        return;
      }

      _done += stored;
      notifyListeners();
      if (!more) break;
      // the workout it came for may sit on the first page of many
      if (quiet && _total > 0 && await _heldWorkouts(uid) >= _total) break;
    }

    if (userId != uid) return;

    // `hasMore: false` says paging finished, not that every row landed — a
    // page that failed to store, a row deleted between pages. The mark is a
    // claim that the mirror is whole, so it waits on a count that says so.
    final settled = await _heldWorkouts(uid);
    if (_total == 0 || settled >= _total) {
      await _local.markHistoryBackfilled(uid);
      _whole = true;
    }

    _done = settled;
    _status = .idle;
    // Only a run that actually paged. Reaching here having fetched nothing is
    // the already-whole case, which is not a backfill.
    if (pages > 0) analytics?.historyBackfilled(pages: pages);
    notifyListeners();
  }

  void _markedWhole() {
    _whole = true;
    notifyListeners();
  }

  /// A page, or `null` when the server could not be reached — which stops the
  /// run rather than ending it, leaving the mark unwritten.
  Future<BackfillPage?> _page() async {
    try {
      return await _nextPage();
    } on HistoryUnavailable {
      // already reported, with its cause, where the fetch failed
      _status = .failed;
      return null;
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
      _status = .failed;
      return null;
    }
  }

  Future<int> _heldWorkouts(String uid) async {
    final summary = await _local.mirrorSummary(uid);
    return summary[.workouts].count;
  }

  /// The account's workout count, or `null` when it could not be read. A
  /// failed summary is not a reason to skip the backfill — it only costs the
  /// row its numbers.
  Future<int?> _accountWorkouts() async {
    try {
      final summary = await _remote.getAccountSummary();
      return summary[.workouts].count;
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
      return null;
    }
  }
}
