import 'dart:async';

/// What one attempt at a job came to (#917): see [SyncWorker] and
/// docs/owed-writes.md.
enum JobOutcome {
  /// Done: its answer is applied, and nothing more of it is owed.
  done,

  /// Run again at once, behind what is queued: a write made while it was
  /// out, which the answer it got is older than.
  again,

  /// Nothing reached the server: back at the front, and the worker stops
  /// until it is woken ([SyncWorker.wake]).
  offline,

  /// An answer that may differ next time: to the back, after its row's
  /// backoff.
  later,

  /// It can't go yet (what it names isn't on the server): off the queue,
  /// never counted as an attempt, until something queues it again.
  parked,
}

/// What a job's deadline does to it ([SyncWorker.deadline]) (#917).
enum OnDeadline {
  /// A write: the worker goes on with other rows, and no job of its row
  /// runs until its request settles, its answer then deciding as ever. Order
  /// per row is kept: nothing of the row overtakes a request still out.
  waits,

  /// A read: its callers are answered "not answered" (they fall back on
  /// what is held), and it is done; its late answer applies to nothing.
  /// Never backed off.
  gives,

  /// A job its caller waits on (a move of history): the caller is told it
  /// is still going ([JobStillGoing]), never asked again, and the answer is
  /// applied as it settles.
  carriesOn,
}

/// Thrown to whoever waits on a job that ran out its deadline still going
/// (#917): its request is out yet, and what it does is applied as it lands.
final class JobStillGoing implements Exception {
  const new();

  @override
  String toString() => 'JobStillGoing: still out at its deadline, applied as it lands';
}

/// The session a job runs for: a worker drained since ([SyncWorker.drain])
/// is another's, and the job applies nothing of its answer.
final class SyncSession {
  new _(this._worker, this._generation);

  final SyncWorker _worker;
  final int _generation;

  /// The job ran out its deadline ([SyncWorker.deadline]): the worker went
  /// on, and an answer that comes after is applied to nothing.
  bool _expired = false;

  /// Whether this is still the worker's session, and the job's time not out:
  /// read before applying anything of an answer.
  bool get current => !_expired && _worker._generation == _generation && !_worker._disposed;
}

/// One area's worker (#917): every server call of the area goes through it,
/// and it runs one job at a time. A job reads what the device holds when it
/// starts, makes its request, and applies the answer before the next starts:
/// no answer of the area lands while another job of it is out.
///
/// Jobs are queued by key: one queued under a key is the one job however
/// many ask, and runs once. One asked for while its key is out goes after it.
class SyncWorker {
  new({
    this.backoff = defaultBackoff,
    this.deadline = defaultDeadline,
    this.offlineRetry = defaultOfflineRetry,
    this.onError,
    Duration Function()? clock,
    NetworkSignal? network,
  }) : _now = clock ?? _monotonic(),
       network = network ?? NetworkSignal.shared {
    this.network._subscribe(_heardBack);
  }

  /// The signal every area's worker shares (#917): one that hears the
  /// server again tells the rest, so each stopped offline goes now rather
  /// than at its own next try.
  final NetworkSignal network;

  /// Another worker heard the server: a stopped one goes again.
  void _heardBack() {
    if (_disposed || !_stopped) return;
    wake();
  }

  /// How long a worker stopped offline waits before it tries again on its
  /// own, each time it is still offline (#917).
  static const defaultOfflineRetry = [Duration(seconds: 15), Duration(minutes: 1), Duration(minutes: 5)];

  /// A worker stopped offline tries again after each of these, the last
  /// over and over, until something answers: the network back with the app
  /// open says nothing else. Nothing for none: it waits for a [wake].
  final List<Duration> offlineRetry;

  /// The offline stops in a row, for [offlineRetry].
  int _offlineStops = 0;

  /// Stopped offline since the server last answered: its next answer is
  /// the network back, for every worker ([network]).
  bool _offline = false;
  Timer? _offlineTimer;

  /// Stopped offline with writes owed: tried again after the next wait.
  void _retryOffline() {
    _offlineTimer?.cancel();
    _offlineTimer = null;
    if (offlineRetry.isEmpty || _disposed || !_queue.values.any((each) => !each.read)) return;
    final wait = offlineRetry[_offlineStops.clamp(0, offlineRetry.length - 1)];
    _offlineStops++;
    _offlineTimer = Timer(wait, () {
      _offlineTimer = null;
      if (_disposed || !_stopped) return;
      _wakes++;
      _stopped = false;
      _pump();
    });
  }

  /// How long a job may take before the worker goes on without it.
  static const defaultDeadline = Duration(seconds: 30);

  /// How long the worker waits on a job before it goes on to other rows
  /// (#917): one whose request is slow would hold every job of the area
  /// behind it. What becomes of the job is its [OnDeadline]; the request
  /// itself ends at the HTTP layer's own timeout, so every body settles.
  final Duration deadline;

  /// Time since the worker was made, on a clock that only goes forward: a
  /// wall clock set back would leave a row waiting out a day's backoff.
  static Duration Function() _monotonic() {
    final watch = Stopwatch()..start();
    return () => watch.elapsed;
  }

  /// Told what a job's body threw: a job never fails silently.
  void Function(dynamic error, {dynamic stacktrace})? onError;

  /// Now, for the backoffs.
  final Duration Function() _now;

  /// The backoff after each *later* of a row, the last repeated: capped.
  static const defaultBackoff = [
    Duration(seconds: 1),
    Duration(seconds: 5),
    Duration(seconds: 30),
    Duration(minutes: 5),
  ];

  /// The waits after a row's *later* answers, one more each time.
  final List<Duration> backoff;

  // insertion-ordered: the queue's order
  final _queue = <String, _Job>{};

  /// Each row's run of *later* answers, for its backoff.
  final _tries = <String, int>{};

  int _generation = 0;
  bool _disposed = false;
  bool _running = false;
  bool _stopped = false;

  /// How many times the worker was woken ([wake]): a job woken over while
  /// out, past its deadline too, stops nothing with an *offline* answer.
  int _wakes = 0;
  Timer? _timer;

  /// The deadline of the job out ([deadline]).
  Timer? _deadline;
  final _settled = <Completer<void>>[];

  /// Whether the worker is stopped on an *offline* answer, waiting for
  /// [wake].
  bool get stopped => _stopped;

  /// The session jobs queued now run for.
  SyncSession get session => SyncSession._(this, _generation);

  _Job? _outJob;

  /// The session the job out started in: one of an older session is never
  /// joined.
  int _outGeneration = 0;

  /// Queues [body] under [key], for [row]'s backoff: the key's own, with no
  /// row given, so a job that keeps failing backs off further each time,
  /// whatever it is. Answers once the job
  /// has had its attempt, whatever it came to, or was let go ([drain],
  /// [remove]). [fresh]: the row was written again, and its backoff starts
  /// over. [read]: a read, which still goes while the worker is stopped: a
  /// caller is waiting on it, and a server truly out of reach answers it
  /// with its own failure. [background]: a walk of the server no one waits
  /// on (docs/owed-writes.md, rule 3), which goes after every other job
  /// queued.
  Future<void> enqueue(
    String key,
    Future<JobOutcome> Function(SyncSession session) body, {
    String? row,
    bool fresh = false,
    bool read = false,
    bool background = false,
    OnDeadline? onDeadline,
  }) {
    if (_disposed) return Future.value();
    final backsOff = row ?? key;
    if (fresh) _tries.remove(backsOff);
    final queued = _queue[key];
    final attempt = Completer<void>();
    // asked again while it is out, with nothing new: the one out answers
    if (_outJob case final out? when !fresh && queued == null && out.key == key && _outGeneration == _generation) {
      out.attempts.add(attempt);
      // asked for while out: one that comes back parked goes again
      out
        ..joined = true
        ..body = body;
      return attempt.future;
    }
    // asked again with nothing new while the worker can't run it (stopped,
    // or the job waiting out its backoff): answered by its last attempt, at
    // once, never kept waiting for a wake
    final waits = !fresh && !read && (_stopped || (queued != null && !_due(queued)));
    if (queued != null) {
      if (!waits) queued.attempts.add(attempt);
      queued.body = body;
      if (fresh) queued.due = null;
    } else {
      final job = _Job(
        key,
        backsOff,
        body,
        read: read,
        background: background,
        onDeadline: onDeadline ?? (read ? OnDeadline.gives : OnDeadline.waits),
      );
      if (!waits) job.attempts.add(attempt);
      _queue[key] = job;
    }
    if (waits) attempt.complete();
    _pump();
    return attempt.future;
  }

  /// Takes [key]'s queued job off the queue: a delete, in place of a send.
  void remove(String key) {
    final job = _queue.remove(key);
    if (job == null) return;
    for (final each in job.attempts) {
      each.complete();
    }
    _pump();
  }

  /// Something says the server may be back, or the user acted: a stopped
  /// worker goes again. A row's backoff stands: only a write of the row
  /// starts it over ([enqueue]'s fresh), so a row the server keeps failing
  /// never goes ahead of what was written since at each wake.
  void wake() {
    // a wake while a job is out outlives that job's answer: one that comes
    // back offline was asked before the server was back
    _wakes++;
    _stopped = false;
    // asked by someone: the waits after an offline stop start over
    _offlineStops = 0;
    _offlineTimer?.cancel();
    _offlineTimer = null;
    _pump();
  }

  /// The session ended: every queued job is let go (what is owed stays owed
  /// in the mirror), and the answer to the one out is applied to nothing.
  void drain() {
    _generation++;
    _stopped = false;
    _offlineStops = 0;
    _offlineTimer?.cancel();
    _offlineTimer = null;
    _tries.clear();
    _timer?.cancel();
    _timer = null;
    final dropped = [..._queue.values];
    _queue.clear();
    for (final job in dropped) {
      for (final each in job.attempts) {
        each.complete();
      }
    }
    _settle();
  }

  /// Completes once nothing queued can run now: the queue empty, stopped
  /// offline, or each job left waiting out its backoff.
  Future<void> get settled {
    if (_disposed) return Future.value();
    final waiting = Completer<void>();
    _settled.add(waiting);
    _settle();
    return waiting.future;
  }

  void dispose() {
    _disposed = true;
    network._unsubscribe(_heardBack);
    _deadline?.cancel();
    _deadline = null;
    drain();
    // nothing more will run: whoever waits for the worker to settle goes on,
    // a job out or not
    final waiting = [..._settled];
    _settled.clear();
    for (final each in waiting) {
      each.complete();
    }
  }

  void _settle() {
    if (_running) return;
    final runnable = _queue.values.any(_runnable);
    if (runnable) return;
    final waiting = [..._settled];
    _settled.clear();
    for (final each in waiting) {
      each.complete();
    }
  }

  void _pump() {
    if (_running || _disposed) return;
    // what someone waits on first (a read a screen shows, then the sends
    // owed), then the walks behind it: a page scrolled to never waits out
    // every slow send queued before it
    final runnable = _queue.values.where(_runnable);
    final next =
        runnable.where((each) => each.read && !each.background).firstOrNull ??
        runnable.where((each) => !each.background).firstOrNull ??
        runnable.firstOrNull;
    if (next == null) {
      _arm();
      return _settle();
    }
    _queue.remove(next.key);
    _running = true;
    // a try of its own: heard or not as it goes, and what an earlier try
    // held is let go by then
    next
      ..wakesAt = _wakes
      ..heard = false
      ..ranOut = false
      ..held.clear();
    _outGeneration = _generation;
    _outJob = next;
    unawaited(_run(next));
  }

  /// Whether a job is queued, out, or still settling past its deadline,
  /// under [key].
  bool has(String key) => _queue.containsKey(key) || _outJob?.key == key || _busy.containsKey(key);

  /// Whether [job] can go now: due, the worker going (or a read), and no
  /// request of its row or key still out past its deadline.
  bool _runnable(_Job job) => _due(job) && _goes(job) && !_isBusy(job);

  /// Whether another job than the one asking has a request of [row] out:
  /// the job running now, or one still settling past its deadline. What
  /// sends the row from a job of many rows (a resend) leaves it for later
  /// rather than overtake that request on the wire.
  bool busy(String row) {
    final self = Zone.current[_jobOf];
    final mine = switch (self) {
      final _Job job when job.ranOut && job.busy.contains(row) => 1,
      _ => 0,
    };
    if ((_busy[row] ?? 0) > mine) return true;
    return switch (_outJob) {
      final _Job out when !identical(out, self) => out.busy.contains(row),
      _ => false,
    };
  }

  /// Whether a request of [job]'s row or key is still out past its deadline.
  bool _isBusy(_Job job) => _busy.containsKey(job.row) || _busy.containsKey(job.key);

  /// The rows and keys whose job ran out its deadline with its request still
  /// out: none of theirs runs until it settles.
  final _busy = <String, int>{};

  /// [rows] busy for one more job out past its deadline.
  void _hold(Iterable<String> rows) {
    for (final row in rows) {
      _busy[row] = (_busy[row] ?? 0) + 1;
    }
  }

  /// [rows] let go by one job: busy still while another holds them.
  void _release(Iterable<String> rows) {
    for (final row in rows) {
      switch (_busy[row]) {
        case final int count when count > 1:
          _busy[row] = count - 1;
        case _:
          _busy.remove(row);
      }
    }
  }

  /// Whether [job] goes once it is due: the worker going, or a read.
  bool _goes(_Job job) => !_stopped || job.read;

  bool _due(_Job job) => switch (job.due) {
    final Duration due => due <= _now(),
    null => true,
  };

  /// A timer for the soonest job waiting out its backoff that goes once it
  /// is due: at once for one whose due passed since it was looked at, so
  /// none is left stranded. None for one a stopped worker holds: a wake
  /// pumps it, and a timer would fire, find it unable to go, and arm again,
  /// for good.
  void _arm() {
    _timer?.cancel();
    _timer = null;
    final dues = [
      for (final job in _queue.values)
        // a row still busy past its deadline is pumped as it settles
        if (job.due case final Duration due when _goes(job) && !_isBusy(job)) due,
    ];
    if (dues.isEmpty) return;
    final soonest = dues.reduce((a, b) => a < b ? a : b);
    final wait = soonest - _now();
    _timer = Timer(wait.isNegative ? Duration.zero : wait, _pump);
  }

  Future<void> _run(_Job job) async {
    final session = this.session;
    // the body's answer, its error caught: a job never fails silently
    final settling = _settled_(job, session);
    // a timer of the worker's own, let go as the job ends or the worker
    // goes, never left running behind either
    final expired = Completer<JobOutcome?>();
    _deadline = Timer(deadline, () => expired.complete(null));
    final outcome = await Future.any([settling, expired.future]);
    _deadline?.cancel();
    _deadline = null;
    _running = false;
    _outJob = null;
    if (outcome == null) return _ranOut(job, session, settling);
    _apply(job, session, outcome);
  }

  /// The server answered the job running this: the network is there. Only
  /// an answer says so, never an outcome (a read that swallowed its failure
  /// answers done): a job that reached nothing announces nothing
  /// ([NetworkSignal]), and leaves the offline waits where they are.
  void heard() {
    if (Zone.current[_jobOf] case final _Job job) job.heard = true;
  }

  /// The zone value naming the job a body runs for.
  static final _jobOf = Object();

  /// [job]'s body, its answer, or done when it throws, reported.
  Future<JobOutcome> _settled_(_Job job, SyncSession session) async {
    try {
      // run in a zone that knows its job: a row it sends is held ([hold]),
      // an answer it got heard ([heard])
      return await runZoned(() => job.body(session), zoneValues: {_jobOf: job});
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
      return .done;
    }
  }

  /// [job] out past its deadline, its request still out: the worker goes on
  /// with what else it can run, and the job's [OnDeadline] says the rest.
  void _ranOut(_Job job, SyncSession session, Future<JobOutcome> settling) {
    job.ranOut = true;
    _hold(job.busy);
    switch (job.onDeadline) {
      case .waits:
        // its row waits: the answer decides as it settles
        unawaited(
          settling.then((outcome) {
            _release(job.busy);
            if (_disposed) return;
            _apply(job, session, outcome);
          }),
        );
      case .gives:
        // a read: answered "not answered", and done
        session._expired = true;
        _answer(job);
        unawaited(_free(job, settling));
      case .carriesOn:
        // its caller told it is still going; the answer applies as it lands
        for (final each in job.attempts) {
          each.completeError(const JobStillGoing());
        }
        job.attempts.clear();
        unawaited(_free(job, settling));
    }
    _pump();
  }

  /// [job]'s rows let go once [settling] has.
  Future<void> _free(_Job job, Future<JobOutcome> settling) async {
    await settling;
    _release(job.busy);
    if (!_disposed) _pump();
  }

  /// [row], sent by the job running this: held with the job's own as busy
  /// should the job outrun its deadline. A job that sends several rows
  /// (a resend, a pass over what is owed) holds each it sends, so no job
  /// of one of them goes while its request is still out. Outside a job,
  /// nothing.
  void hold(String row) {
    if (Zone.current[_jobOf] case final _Job job) {
      // busy once per job: its row or key, or one it held before, is already
      final already = job.busy.contains(row);
      job.held.add(row);
      if (job.ranOut && !already) _hold([row]);
    }
  }

  /// Whoever waits on [job] has had its attempt.
  void _answer(_Job job) {
    for (final each in job.attempts) {
      each.complete();
    }
    job.attempts.clear();
  }

  /// [outcome], [job]'s answer, moving the queue.
  void _apply(_Job job, SyncSession session, JobOutcome outcome) {
    if (session._generation != _generation || _disposed) {
      _answer(job);
      return _pump();
    }
    final row = job.row;
    // an answer: the network is there, and every worker stopped offline
    // hears of it
    if (job.heard) {
      _offlineStops = 0;
      if (_offline) {
        _offline = false;
        network.back(from: _heardBack);
      }
    }
    switch (outcome) {
      case .parked when job.joined:
        // asked for again while it was out (what it waited on may have
        // landed meanwhile): queued again, not let go
        _tries.remove(row);
        _requeue(job, front: false);
      case .done || .parked:
        _tries.remove(row);
      case .again:
        _requeue(job, front: false);
      case .offline when job.wakesAt != _wakes:
        // asked before the wake: tried again first, the worker going on, and
        // whoever waits on it waits for that try
        _requeue(job, front: true, attempts: [...job.attempts]);
        job.attempts.clear();
      case .offline:
        _stopped = true;
        _offline = true;
        if (!job.read) _requeue(job, front: true);
        // the writes queued behind it would fare the same: their attempt is
        // had (whoever waits on it goes on); they stay queued for the wake,
        // or for the worker's own try after its wait
        for (final each in _queue.values.where((each) => !each.read)) {
          _answer(each);
        }
        _retryOffline();
      case .later:
        final tries = _tries[row] = (_tries[row] ?? 0) + 1;
        final wait = switch (backoff) {
          [] => Duration.zero,
          _ => backoff[(tries - 1).clamp(0, backoff.length - 1)],
        };
        _requeue(job, front: false, due: _now() + wait);
    }
    _answer(job);
    _pump();
  }

  /// [job] queued again, unless one was queued under its key meanwhile,
  /// which is the newer and goes as it is.
  void _requeue(
    _Job job, {
    required bool front,
    Duration? due,
    List<Completer<void>> attempts = const [],
  }) {
    if (_queue[job.key] case final queued?) {
      queued.attempts.addAll(attempts);
      return;
    }
    final again =
        _Job(
            job.key,
            job.row,
            job.body,
            read: job.read,
            background: job.background,
            onDeadline: job.onDeadline,
          )
          ..due = due
          ..attempts.addAll(attempts);
    if (!front) {
      _queue[job.key] = again;
      return;
    }
    final rest = [..._queue.values];
    _queue
      ..clear()
      ..[job.key] = again;
    for (final each in rest) {
      _queue[each.key] = each;
    }
  }
}

final class _Job {
  new(this.key, this.row, this.body, {this.read = false, this.background = false, this.onDeadline = .waits});

  /// What its deadline does to it.
  final OnDeadline onDeadline;

  final String key;
  final bool read;

  /// A walk no one waits on: behind every other job ([SyncWorker.enqueue]).
  final bool background;

  /// What its backoff is counted under: its row, or its key.
  final String row;
  Future<JobOutcome> Function(SyncSession session) body;
  final attempts = <Completer<void>>[];

  /// Asked for again while it was out ([SyncWorker.enqueue] joined it).
  bool joined = false;

  /// Not before: a *later* answer's backoff.
  Duration? due;

  /// The worker's wakes as it went out ([SyncWorker._wakes]).
  int wakesAt = 0;

  /// The server answered its body ([SyncWorker.heard]).
  bool heard = false;

  /// The rows its body sent ([SyncWorker.hold]).
  final held = <String>{};

  /// Out past its deadline, its body still out.
  bool ranOut = false;

  /// What it holds busy past its deadline.
  Set<String> get busy => {row, key, ...held};
}

/// The network back, as any one area heard it (#917): every worker
/// subscribed (each [SyncWorker], by default on [shared]) that is stopped
/// offline goes again at once. An area with no [SyncWorker] subscribes its
/// own wake with [listen]; anything that hears the server (a request that
/// answered, a resume) may say so with [back].
final class NetworkSignal {
  new();

  /// The one the app's areas share.
  static final shared = NetworkSignal();

  final _listeners = <void Function()>[];

  void _subscribe(void Function() listener) => _listeners.add(listener);

  void _unsubscribe(void Function() listener) => _listeners.remove(listener);

  /// [onBack] told whenever the network is heard back; the answer stops it.
  void Function() listen(void Function() onBack) {
    _subscribe(onBack);
    return () => _unsubscribe(onBack);
  }

  /// The server answered again: every subscriber but [from] hears it.
  void back({void Function()? from}) {
    for (final each in [..._listeners]) {
      if (each != from) each();
    }
  }
}
