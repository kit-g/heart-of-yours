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
  new({this.backoff = defaultBackoff, this.deadline = defaultDeadline, this.onError, Duration Function()? clock})
    : _now = clock ?? _monotonic();

  /// How long a job may take before the worker goes on without it.
  static const defaultDeadline = Duration(seconds: 30);

  /// How long each job may take (#917): one whose request never answers (a
  /// half-open socket) would hold every job of the area behind it. Run out,
  /// it counts as *later*, backing its row off: a timeout proves nothing of
  /// the network. Its answer, should it come after, is applied to nothing
  /// ([SyncSession.current]); a write it made may have landed all the same,
  /// so what it sent must be safe to send again.
  final Duration deadline;

  /// Time since the worker was made, on a clock that only goes forward: a
  /// wall clock set back would leave a row waiting out a day's backoff.
  static Duration Function() _monotonic() {
    final watch = Stopwatch()..start();
    return () => watch.elapsed;
  }

  /// Told what a job's body threw: a job never fails silently.
  final void Function(dynamic error, {dynamic stacktrace})? onError;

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

  /// Woken while the job out was out ([wake]): its *offline* answer stops
  /// nothing.
  bool _woken = false;
  Timer? _timer;

  /// The deadline of the job out ([deadline]).
  Timer? _deadline;
  final _settled = <Completer<void>>[];

  /// Whether the worker is stopped on an *offline* answer, waiting for
  /// [wake].
  bool get stopped => _stopped;

  /// The session jobs queued now run for.
  SyncSession get session => SyncSession._(this, _generation);

  /// Whether a job is queued, or out, under [key].
  bool has(String key) => _queue.containsKey(key) || _out == key;

  String? _out;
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
      final job = _Job(key, backsOff, body, read: read, background: background);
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
    if (_running) _woken = true;
    _stopped = false;
    _pump();
  }

  /// The session ended: every queued job is let go (what is owed stays owed
  /// in the mirror), and the answer to the one out is applied to nothing.
  void drain() {
    _generation++;
    _stopped = false;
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
    // what someone waits on first, then the walks behind it
    final runnable = _queue.values.where(_runnable);
    final next = runnable.where((each) => !each.background).firstOrNull ?? runnable.firstOrNull;
    if (next == null) {
      _arm();
      return _settle();
    }
    _queue.remove(next.key);
    _running = true;
    _woken = false;
    _outGeneration = _generation;
    _out = next.key;
    _outJob = next;
    unawaited(_run(next));
  }

  /// Whether [job] can go now: due, and the worker going, or a read.
  bool _runnable(_Job job) => _due(job) && _goes(job);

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
        if (job.due case final Duration due when _goes(job)) due,
    ];
    if (dues.isEmpty) return;
    final soonest = dues.reduce((a, b) => a < b ? a : b);
    final wait = soonest - _now();
    _timer = Timer(wait.isNegative ? Duration.zero : wait, _pump);
  }

  Future<void> _run(_Job job) async {
    final session = this.session;
    JobOutcome outcome;
    // a timer of the worker's own, let go as the job ends or the worker
    // goes, never left running behind either
    final expired = Completer<JobOutcome>();
    _deadline = Timer(deadline, () {
      // out of time: the worker goes on, and the job waits its backoff
      session._expired = true;
      expired.complete(.later);
    });
    try {
      outcome = await Future.any([job.body(session), expired.future]);
    } catch (error, stacktrace) {
      // let go, as done, and said: a job never fails silently
      onError?.call(error, stacktrace: stacktrace);
      outcome = .done;
    }
    _deadline?.cancel();
    _deadline = null;
    _running = false;
    _out = null;
    _outJob = null;
    if (session._generation != _generation || _disposed) {
      for (final each in job.attempts) {
        each.complete();
      }
      return _pump();
    }
    final row = job.row;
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
      case .offline when _woken:
        // asked before the wake: tried again first, the worker going on, and
        // whoever waits on it waits for that try
        _requeue(job, front: true, attempts: [...job.attempts]);
        job.attempts.clear();
      case .offline:
        _stopped = true;
        if (!job.read) _requeue(job, front: true);
        // the writes queued behind it would fare the same: their attempt is
        // had (whoever waits on it goes on); they stay queued for the wake
        for (final each in _queue.values.where((each) => !each.read)) {
          for (final attempt in each.attempts) {
            attempt.complete();
          }
          each.attempts.clear();
        }
      case .later:
        final tries = _tries[row] = (_tries[row] ?? 0) + 1;
        final wait = switch (backoff) {
          [] => Duration.zero,
          _ => backoff[(tries - 1).clamp(0, backoff.length - 1)],
        };
        _requeue(job, front: false, due: _now() + wait);
    }
    for (final each in job.attempts) {
      each.complete();
    }
    job.attempts.clear();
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
    final again = _Job(job.key, job.row, job.body, read: job.read, background: job.background)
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
  new(this.key, this.row, this.body, {this.read = false, this.background = false});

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
}
