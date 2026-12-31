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

  /// Whether this is still the worker's session: read before applying
  /// anything of an answer.
  bool get current => _worker._generation == _generation && !_worker._disposed;
}

/// One area's worker (#917): every server call of the area goes through it,
/// and it runs one job at a time. A job reads what the device holds when it
/// starts, makes its request, and applies the answer before the next starts:
/// no answer of the area lands while another job of it is out.
///
/// Jobs are queued by key: one queued under a key is the one job however
/// many ask, and runs once. One asked for while its key is out goes after it.
class SyncWorker {
  new({this.backoff = defaultBackoff});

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
  final _settled = <Completer<void>>[];

  /// Whether the worker is stopped on an *offline* answer, waiting for
  /// [wake].
  bool get stopped => _stopped;

  /// The session jobs queued now run for.
  SyncSession get session => SyncSession._(this, _generation);

  /// Whether nothing is out, and nothing queued that could run now.
  bool get idle => !_running && !_queue.values.any(_runnable);

  /// Whether a job is queued, or out, under [key].
  bool has(String key) => _queue.containsKey(key) || _out == key;

  String? _out;
  _Job? _outJob;

  /// The session the job out started in: one of an older session is never
  /// joined.
  int _outGeneration = 0;

  /// Queues [body] under [key], for [row]'s backoff. Answers once the job
  /// has had its attempt, whatever it came to, or was let go ([drain],
  /// [remove]). [fresh]: the row was written again, and its backoff starts
  /// over. [read]: a read, which still goes while the worker is stopped: a
  /// caller is waiting on it, and a server truly out of reach answers it
  /// with its own failure.
  Future<void> enqueue(
    String key,
    Future<JobOutcome> Function(SyncSession session) body, {
    String? row,
    bool fresh = false,
    bool read = false,
  }) {
    if (_disposed) return Future.value();
    if (fresh && row != null) _tries.remove(row);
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
    final waits = !fresh && !read && (_stopped || (queued != null && !queued.isDue));
    if (queued != null) {
      if (!waits) queued.attempts.add(attempt);
      queued.body = body;
      if (fresh) queued.due = null;
    } else {
      final job = _Job(key, row, body, read: read);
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
  /// worker goes again, and no row waits out an old backoff.
  void wake() {
    // a wake while a job is out outlives that job's answer: one that comes
    // back offline was asked before the server was back
    if (_running) _woken = true;
    _stopped = false;
    _tries.clear();
    for (final job in _queue.values) {
      job.due = null;
    }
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
    final next = _queue.values.where(_runnable).firstOrNull;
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
  bool _runnable(_Job job) => job.isDue && (!_stopped || job.read);

  /// A timer for the soonest job waiting out its backoff that could go once
  /// it is due. None for one a stopped worker holds (a wake pumps it), nor
  /// for a due already passed: a timer for that fires at once, finds the
  /// job still unable to go, and arms again, for good.
  void _arm() {
    _timer?.cancel();
    _timer = null;
    final now = DateTime.now();
    final dues = [
      for (final job in _queue.values)
        if (job.due case final DateTime due when due.isAfter(now) && (!_stopped || job.read)) due,
    ];
    if (dues.isEmpty) return;
    final soonest = dues.reduce((a, b) => a.isBefore(b) ? a : b);
    _timer = Timer(soonest.difference(now), _pump);
  }

  Future<void> _run(_Job job) async {
    final session = this.session;
    JobOutcome outcome;
    try {
      outcome = await job.body(session);
    } catch (_) {
      // the job's own to report: let go, as done
      outcome = .done;
    }
    _running = false;
    _out = null;
    _outJob = null;
    if (!session.current) {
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
        if (row != null) _tries.remove(row);
        _requeue(job, front: false, due: null);
      case .done || .parked:
        if (row != null) _tries.remove(row);
      case .again:
        _requeue(job, front: false, due: null);
      case .offline when _woken:
        // asked before the wake: tried again first, the worker going on, and
        // whoever waits on it waits for that try
        _requeue(job, front: true, due: null, attempts: [...job.attempts]);
        job.attempts.clear();
      case .offline:
        _stopped = true;
        if (!job.read) _requeue(job, front: true, due: null);
        // the writes queued behind it would fare the same: their attempt is
        // had (whoever waits on it goes on); they stay queued for the wake
        for (final each in _queue.values.where((each) => !each.read)) {
          for (final attempt in each.attempts) {
            attempt.complete();
          }
          each.attempts.clear();
        }
      case .later:
        final tries = row == null ? 0 : (_tries[row] = (_tries[row] ?? 0) + 1);
        final wait = backoff.isEmpty ? Duration.zero : backoff[(tries - 1).clamp(0, backoff.length - 1)];
        _requeue(job, front: false, due: DateTime.now().add(wait));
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
    required DateTime? due,
    List<Completer<void>> attempts = const [],
  }) {
    if (_queue[job.key] case final queued?) {
      queued.attempts.addAll(attempts);
      return;
    }
    final again = _Job(job.key, job.row, job.body, read: job.read)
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
  new(this.key, this.row, this.body, {this.read = false});

  final String key;
  final bool read;
  final String? row;
  Future<JobOutcome> Function(SyncSession session) body;
  final attempts = <Completer<void>>[];

  /// Asked for again while it was out ([SyncWorker.enqueue] joined it).
  bool joined = false;

  /// Not before: a *later* answer's backoff.
  DateTime? due;

  bool get isDue => switch (due) {
    null => true,
    final DateTime due => !due.isAfter(DateTime.now()),
  };
}
