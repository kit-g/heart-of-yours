import 'dart:async';

import 'package:heart_models/heart_models.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'analytics.dart';
import 'coaching.dart' show CoachingStatus;
import 'device_keys.dart';
import 'refusals.dart';
import 'remote.dart';

/// What the server does with threads (heart-of-yours#556). Like
/// [RemoteKeyService], the app's view of a few routes, which the app adapts
/// `Api` onto.
abstract interface class RemoteThreadService {
  Future<Thread> openThread(String connectionId);

  Future<List<Thread>> getThreads();

  Future<ThreadItem> postThreadItem(
    String threadId, {
    required String id,
    required String content,
    required String commitment,
    required DateTime at,
    String kind = 'message',
    String? subjectType,
    String? subjectId,
  });

  /// [kinds] narrows the read to those kinds of item; null asks for every
  /// kind this build shows.
  Future<({List<ThreadItem> items, String? cursor})> getThreadItems(
    String threadId, {
    String? since,
    String? before,
    int? limit,
    Iterable<String>? kinds,
  });

  Future<void> markThreadRead(String threadId, String cursor);

  /// Deletes every message of [threadId], for both people.
  Future<void> clearThread(String threadId);

  Future<void> fileReport({
    required String reportedId,
    String? connectionId,
    required String reason,
    List<ReportedMessage> messages,
  });
}

/// A message put in a report: its words in the clear, this person's franking
/// key for them, and what the server answered when it was sent, which lets
/// the server check it was really said.
typedef ReportedMessage = ({
  String words,
  String key,
  String commitment,
  String tag,
  String tagKey,
  String senderId,
  String recipientId,
  DateTime createdAt,
});

/// Why someone is reported.
enum ReportReason {
  harassment,
  spam,
  inappropriate,

  /// Training advice that could hurt: a coaching app's own reason.
  unsafeAdvice,
  other;

  /// What the server stores: one snake_case word.
  String get wire => switch (this) {
    harassment => 'harassment',
    spam => 'spam',
    inappropriate => 'inappropriate',
    unsafeAdvice => 'unsafe_advice',
    other => 'other',
  };
}

/// One stored item and where it sits: [position] is the server's order as this
/// device met it, null for one written here the server hasn't placed yet;
/// [pending] for one it hasn't taken.
typedef StoredItem = ({ThreadItem item, int? position, bool pending});

/// Where a device keeps threads, so one opens offline: ciphertext only, as
/// the server holds it.
abstract interface class LocalThreadService {
  Future<List<Thread>> getThreads(String userId);

  /// Makes [threads] the whole inbox.
  Future<void> storeThreads(String userId, Iterable<Thread> threads);

  Future<void> storeThread(String userId, Thread thread);

  /// In the server's order, then those it hasn't placed.
  Future<List<StoredItem>> getThreadItems(String userId, String threadId);

  /// Adds, or replaces by id.
  Future<void> storeThreadItems(String userId, Iterable<StoredItem> items);

  Future<void> deleteThreadItems(String userId, Iterable<String> itemIds);
}

/// Where a message of this device's stands with the server.
enum MessageDelivery {
  /// The server took it.
  sent,

  /// Not yet: no network, the thread's keys not shared yet, or too many at
  /// once. Tried again on its own.
  waiting,

  /// The thread takes nothing more from this person: the connection ended, or
  /// a block stands. Kept here, never sent.
  closed,
}

/// What a message can be about (#556): the server keeps these beside the
/// sealed words, in the clear, and checks neither.
enum MessageSubjectType {
  workout('workout'),
  exerciseSet('exercise_set');

  /// The server's word for it.
  final String wire;

  new(this.wire);

  static MessageSubjectType? of(String? wire) => values.where((each) => each.wire == wire).firstOrNull;
}

/// What one message is about: a workout, or one set of one. A reference,
/// never content: what's said about it is in the sealed words alone.
final class MessageSubject {
  final MessageSubjectType type;
  final String id;

  const new(this.type, this.id);

  /// One the server holds, when this build knows its kind.
  static MessageSubject? of(String? type, String? id) {
    return switch ((MessageSubjectType.of(type), id)) {
      (final MessageSubjectType type, final String id) when id.isNotEmpty => MessageSubject(type, id),
      _ => null,
    };
  }

  @override
  bool operator ==(Object other) => other is MessageSubject && other.type == type && other.id == id;

  @override
  int get hashCode => Object.hash(type, id);
}

/// What a thread holds besides messages (#580): a reaction to one of them,
/// an item of its own, sealed like a message, that names the message as its
/// subject. Its sealed words are the reaction's word, or nothing for one
/// taken back.
const _messageKind = 'message';
const _reactionKind = 'reaction';
const _messageSubject = 'message';

/// The reactions one message has: the word each person left last, if any,
/// and whether this person's is still to reach the server.
/// One per person per message is this device's to keep (the server can't read
/// a sealed word), so the latest of each person's stands. The vocabulary is
/// open: a word this build has never heard of is a reaction all the same.
typedef MessageReactions = ({String? mine, String? theirs, bool waiting});

const _noReactions = (mine: null, theirs: null, waiting: false);

/// One message as the app shows it.
class Message {
  final ThreadItem item;

  /// Opened, still waiting for its key, or never to open.
  final OpenedMessage opened;

  final bool mine;

  final MessageDelivery delivery;

  final MessageReactions reactions;

  const new({
    required this.item,
    required this.opened,
    required this.mine,
    required this.delivery,
    this.reactions = _noReactions,
  });

  String get id => item.id;

  /// When its writer wrote it, by their device: what to show. The order is the
  /// server's.
  DateTime get at => item.at;

  String? get text => switch (opened) {
    Opened(:final text) => text,
    Locked() || Refused() => null,
  };

  /// The device that sealed it, where its key said: what a message from a
  /// device nobody approved is marked by (#763).
  String? get deviceId => switch (opened) {
    Opened(:final deviceId) => deviceId,
    Locked() || Refused() => null,
  };

  /// What it's about, when it's about something this build knows.
  MessageSubject? get subject => MessageSubject.of(item.subjectType, item.subjectId);
}

/// One thread as this device has read it.
class MessageThread {
  final String threadId;
  final List<Message> messages;
  final CoachingStatus status;

  /// Older messages wait on the server.
  final bool hasOlder;

  /// The server refused a message here: the thread takes nothing more from
  /// this person.
  final bool closed;

  /// The locked messages whose keys were looked for, by id: any other may be
  /// open in a moment.
  final Set<String> lookedFor;

  const new({
    required this.threadId,
    this.messages = const [],
    this.status = .idle,
    this.hasOlder = false,
    this.closed = false,
    this.lookedFor = const {},
  });

  /// The messages that stay locked: their keys were looked for, and none came.
  Iterable<Message> get locked => messages.where((each) => each.opened is Locked && lookedFor.contains(each.id));
}

/// Coaching messages (heart-of-yours#556): the inbox, each thread, and sending.
///
/// Every message is sealed on this device before it goes anywhere, and what
/// is kept here is what the server keeps: ciphertext. The words are opened in
/// memory, each time a thread is read.
///
/// A message is written here first, then sent: one written offline waits on
/// the device, sealed, and goes when the server can be reached, under the id
/// it was written with, so a retry is never a second message. The order is
/// the server's, never the device's clock.
///
/// Server-backed and opt-in through coaching: nothing here is read or sent
/// unless a screen of a coaching feature asks, and those exist only with a
/// switch on.
class Messages with ChangeNotifier implements SignOutStateSentry {
  final RemoteThreadService _service;
  final LocalThreadService _local;
  final ThreadCipher _cipher;
  final RemoteAccess _remote;
  final void Function(dynamic error, {dynamic stacktrace})? onError;
  final String Function() _newId;
  final DateTime Function() _now;

  /// The fingerprint an invitation link carried for the other person of
  /// [thread], to check their devices against before a key reaches them.
  final String? Function(Thread thread)? fingerprintFor;

  /// Told of a message written and a conversation deleted, by this person.
  final Analytics? analytics;

  /// This person's side of [thread]'s connection, for [analytics]: null while
  /// the connections are not read.
  final ConnectionRole? Function(Thread thread)? roleFor;

  new({
    required this._service,
    required this._local,
    required this._cipher,
    RemoteAccess? remote,
    this.onError,
    this.fingerprintFor,
    this.analytics,
    this.roleFor,
    String Function()? newId,
    DateTime Function()? now,
  }) : _remote = remote ?? RemoteAccess(),
       _newId = newId ?? uuidV7,
       _now = now ?? DateTime.now {
    _keys = _cipher.threadKeys.listen(_keyArrived);
    _cipher.onKeyRequest = _keysAsked;
  }

  static Messages of(BuildContext context) => Provider.of<Messages>(context, listen: false);

  static Messages watch(BuildContext context) => Provider.of<Messages>(context, listen: true);

  /// How many items one read asks for.
  static const _page = 50;

  late final StreamSubscription<String> _keys;

  /// How long one device's request for a thread's keys holds before another
  /// of its is answered: each answer reads its person's devices afresh.
  static const _answerAgain = Duration(minutes: 1);

  /// When each `<thread> <device>` was last answered.
  final _answered = <String, DateTime>{};

  String? _userId;

  String? get userId => _userId;

  set userId(String? value) {
    if (value == _userId) return;
    _forget();
    _userId = value;
  }

  final _threads = <Thread>[];
  final _views = <String, MessageThread>{};
  final _drafts = <String, String>{};

  /// What the next message to each connection's person is about, by
  /// connection: set where the conversation is opened from.
  final _about = <String, MessageSubject>{};
  final _pulls = _OneAtATime();
  final _flushes = _OneAtATime();
  final _writes = _InTurn();
  final _retries = <String, Timer>{};

  /// How many screens show each thread: a thread nobody shows is neither read
  /// on a push nor marked read.
  final _following = <String, int>{};

  /// The time each thread read before a message written here, not yet taken
  /// by the server, moved it up.
  final _before = <String, DateTime?>{};

  /// Threads whose last read found the server no longer knew their cursor.
  final _stale = <String>{};

  /// Threads whose past reactions this run has read (heart-api#549).
  final _reactionsSought = <String>{};

  /// Whether older messages wait on the server, by thread, once known: kept
  /// when a screen closes, so a thread opened again offers them still.
  final _older = <String, bool>{};

  /// The deletion each thread was last cleaned up to on this device.
  final _forgotten = <String, DateTime>{};

  /// The cursor each thread was last marked read at.
  final _marked = <String, String>{};
  CoachingStatus _status = .idle;

  CoachingStatus get status => _status;

  /// The inbox, last arrival first.
  List<Thread> get threads => List.unmodifiable(_threads);

  /// The conversations that still hold something the other person keeps:
  /// one with a message since it was last deleted, and a connection to keep
  /// it under. A deletion takes the time of the last message with it.
  Iterable<Thread> get holding => _threads.where((each) => each.lastAt != null && each.connectionId != null);

  /// Unread across the inbox.
  int get unread => _threads.fold(0, (sum, thread) => sum + thread.unread);

  /// Unread in the conversations of [connectionIds]: a coach's clients, or a
  /// student's coaches.
  int unreadIn(Iterable<String?> connectionIds) {
    final ids = connectionIds.nonNulls.toSet();
    return _threads.where((each) => ids.contains(each.connectionId)).fold(0, (sum, each) => sum + each.unread);
  }

  Thread? lookup(String threadId) => _threads.where((each) => each.id == threadId).firstOrNull;

  ConnectionRole? _roleOf(String threadId) {
    return switch (lookup(threadId)) {
      final Thread thread => roleFor?.call(thread),
      null => null,
    };
  }

  Thread? threadOf(String connectionId) => _threads.where((each) => each.connectionId == connectionId).firstOrNull;

  MessageThread thread(String threadId) => _views[threadId] ?? MessageThread(threadId: threadId);

  /// What was being written in [threadId] and not sent: kept across a fold,
  /// a rotation, and the screen closing.
  String draft(String threadId) => _drafts[threadId] ?? '';

  void keepDraft(String threadId, String text) {
    switch (text.isEmpty) {
      case true:
        _drafts.remove(threadId);
      case false:
        _drafts[threadId] = text;
    }
  }

  /// What the next message written to [connectionId]'s person is about.
  MessageSubject? about(String connectionId) => _about[connectionId];

  /// Makes the next message to [connectionId]'s person about [subject], or
  /// about nothing in particular.
  void writeAbout(String connectionId, MessageSubject? subject) {
    if (_about[connectionId] == subject) return;
    switch (subject) {
      case final MessageSubject subject:
        _about[connectionId] = subject;
      case null:
        _about.remove(connectionId);
    }
    notifyListeners();
  }

  /// Reads the inbox: what this device holds first, then the server's.
  Future<void> load() async {
    final userId = _userId;
    if (userId == null) return;
    await _loadHeld(userId);
    if (!_remote.allowed) return;
    _status = .loading;
    notifyListeners();
    try {
      final read = await _service.getThreads();
      if (userId != _userId) return;
      final threads = [for (final each in read) _stillWritten(each)];
      await _local.storeThreads(userId, threads);
      _setThreads(threads);
      await _forgetCleared(userId, threads);
      _status = .loaded;
    } catch (error, stacktrace) {
      if (userId != _userId) return;
      _status = .failed;
      onError?.call(error, stacktrace: stacktrace);
    }
    notifyListeners();
  }

  /// [read] with the time of a message written here that the server has not
  /// taken yet: one waiting to be sent after a deletion still counts as the
  /// conversation's last, until the server has a time of its own.
  Thread _stillWritten(Thread read) {
    if (read.lastAt != null) return read;
    return switch ((lookup(read.id)?.lastAt, read.clearedAt)) {
      (final DateTime written, null) => _copy(read, lastAt: written),
      (final DateTime written, final DateTime cleared) when written.isAfter(cleared) => _copy(read, lastAt: written),
      _ => read,
    };
  }

  /// The inbox as this device holds it, when nothing was read yet.
  Future<void> _loadHeld(String userId) async {
    if (_threads.isNotEmpty) return;
    try {
      final held = await _local.getThreads(userId);
      if (userId == _userId && _threads.isEmpty) _setThreads(held);
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
    }
  }

  /// What came before a deletion of the conversation, by either person, goes
  /// from this device too: ciphertext whose keys are here is words still.
  Future<void> _forgetCleared(String userId, List<Thread> threads) async {
    await Future.wait([
      for (final thread in threads)
        if (thread.clearedAt case final DateTime cleared when _forgotten[thread.id] != cleared)
          _forgetBefore(userId, thread.id, cleared),
    ]);
  }

  /// Drops what [threadId] held from before [cleared], or all the server
  /// placed when [cleared] is null: what waits to be sent stays.
  Future<void> _forgetBefore(String userId, String threadId, DateTime? cleared) async {
    await _writes(threadId, () async {
      final stored = await _local.getThreadItems(userId, threadId);
      final gone = [
        for (final (:item, position: _, :pending) in stored)
          if (!pending && (cleared == null || !item.createdAt.isAfter(cleared))) item.id,
      ];
      if (gone.isNotEmpty) await _local.deleteThreadItems(userId, gone);
    });
    if (cleared != null) _forgotten[threadId] = cleared;
    // what is left starts afresh: whether more wait is asked again
    _older.remove(threadId);
    if (_views.containsKey(threadId)) await _show(threadId);
  }

  /// Stores what a read brought, less what a deletion this device knows of
  /// has taken: a read under way when the conversation was deleted would
  /// bring it back.
  Future<void> _storeRead(String userId, String threadId, List<StoredItem> items) {
    return _writes(threadId, () async {
      final cleared = lookup(threadId)?.clearedAt;
      final kept = [
        for (final each in items)
          if (cleared == null || each.pending || each.item.createdAt.isAfter(cleared)) each,
      ];
      if (kept.isNotEmpty) await _local.storeThreadItems(userId, kept);
    });
  }

  /// Deletes [threadId]'s messages for both people: on the server, which
  /// tells the other person, and here at once, whatever the inbox read after
  /// it says. Throws what the server threw. Done once the deletion is: the
  /// inbox is read after it, and nobody waits for that.
  Future<void> clear(String threadId) async {
    await _clear(threadId);
    unawaited(load());
  }

  /// Deletes every conversation in [holding], all at once, then reads the
  /// inbox once. Each failure goes to [onError]; answers how many failed.
  Future<int> clearAll() async {
    final failures = await Future.wait([for (final each in holding) _clearOrFail(each.id)]);
    await load();
    return failures.where((failed) => failed).length;
  }

  /// [_clear], answering whether it failed.
  Future<bool> _clearOrFail(String threadId) async {
    try {
      await _clear(threadId);
      return false;
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
      return true;
    }
  }

  /// Every deletion goes through here, one conversation at a time, the
  /// account's own deletion's among them: each is counted once the server
  /// took it.
  Future<void> _clear(String threadId) async {
    final userId = _userId;
    if (userId == null) throw StateError('no account');
    await _service.clearThread(threadId);
    analytics?.conversationDeleted(role: _roleOf(threadId));
    if (userId != _userId) return;
    // deleted, whatever happens to this device's copy after: a failure here
    // is not the deletion's
    try {
      if (lookup(threadId) case final Thread thread) {
        // the server drops the time of the last message with them: so does
        // this device, rather than weighing its clock against the server's
        final cleared = _copy(thread, unread: 0, clearedAt: _now().toUtc(), clearedBy: userId, emptied: true);
        _setThreads([for (final each in _threads) each.id == threadId ? cleared : each]);
        notifyListeners();
        await _local.storeThread(userId, cleared);
      }
      // everything the server held went: by its clock, which this one may
      // not match, so not by time
      await _forgetBefore(userId, threadId, null);
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
    }
  }

  /// A copy of [thread] with what is given; [emptied] for one that no longer
  /// holds a message.
  static Thread _copy(
    Thread thread, {
    int? unread,
    DateTime? lastAt,
    DateTime? clearedAt,
    String? clearedBy,
    bool emptied = false,
  }) {
    return Thread(
      id: thread.id,
      connectionId: thread.connectionId,
      otherId: thread.otherId,
      otherName: thread.otherName,
      otherAvatar: thread.otherAvatar,
      unread: unread ?? thread.unread,
      lastAt: emptied ? null : lastAt ?? thread.lastAt,
      clearedAt: clearedAt ?? thread.clearedAt,
      clearedBy: clearedBy ?? thread.clearedBy,
      otherNamedByYou: thread.otherNamedByYou,
    );
  }

  /// Reports the other person of [thread], with [messages] of theirs this
  /// device opened, which the server can check they really sent. Answers how
  /// many went with it: one not theirs, or not opened, is left out. Throws
  /// what the server threw.
  Future<int> report(Thread thread, ReportReason reason, {Iterable<Message> messages = const []}) async {
    final (userId, otherId) = (_userId, thread.otherId);
    if (userId == null || otherId == null) throw StateError('nobody to report');
    final attached = [
      for (final each in messages)
        if ((each.opened, each.item.senderId) case (Opened(:final text, :final frankingKey), final String sender)
            when sender == otherId)
          (
            words: text,
            key: frankingKey,
            commitment: each.item.commitment,
            tag: each.item.tag,
            tagKey: each.item.tagKey,
            senderId: sender,
            recipientId: userId,
            createdAt: each.item.createdAt,
          ),
    ];
    await _service.fileReport(
      reportedId: otherId,
      connectionId: thread.connectionId,
      reason: reason.wire,
      messages: attached,
    );
    return attached.length;
  }

  /// The app came back to the front, where a push may never have reached it:
  /// the inbox again, once something read it, and each thread on screen, with
  /// what waits there sent.
  Future<void> resume() async {
    await Future.wait([
      if (_status != .idle) load(),
      for (final threadId in _following.keys.toList()) _catchUp(threadId),
    ]);
  }

  Future<void> _catchUp(String threadId) async {
    await pull(threadId);
    await flush(threadId);
  }

  /// The thread of [connectionId]: the one this device holds, else opened on
  /// the server, the first time it is asked for.
  Future<Thread> threadFor(String connectionId) async {
    if (threadOf(connectionId) case final Thread thread) return thread;
    final userId = _userId;
    if (userId == null) throw StateError('no account');
    await _loadHeld(userId);
    if (threadOf(connectionId) case final Thread thread) return thread;
    final thread = await _service.openThread(connectionId);
    if (userId != _userId) throw StateError('signed out');
    await _local.storeThread(userId, thread);
    _setThreads([..._threads.where((each) => each.id != thread.id), thread]);
    notifyListeners();
    return thread;
  }

  /// A screen shows [threadId], until it calls [close]: what this device
  /// holds at once, then what arrived, then sends what waits and marks it
  /// read.
  Future<void> open(String threadId) {
    _following.update(threadId, (count) => count + 1, ifAbsent: () => 1);
    return refresh(threadId);
  }

  /// Reads [threadId] again, as [open] does, for a screen already showing it.
  Future<void> refresh(String threadId) async {
    await _show(threadId);
    await pull(threadId, asked: true);
    await flush(threadId);
    await markRead(threadId);
  }

  /// Reads what arrived in [threadId] since the newest this device holds, or
  /// the newest page when it holds none. One read at a time per thread; a
  /// call during one gets another after it.
  ///
  /// [asked] is a read the user asked for, by pulling or with Retry: it reads
  /// the key queue for what is locked however lately that was done.
  Future<void> pull(String threadId, {bool asked = false}) {
    return _pulls(threadId, () => _pull(threadId, asked: asked));
  }

  Future<void> _pull(String threadId, {bool asked = false}) async {
    final userId = _userId;
    if (userId == null) return;
    // nothing can be asked: what is locked stays so
    if (!_remote.allowed) return _lookedFor(threadId);
    _view(threadId, status: .loading);
    try {
      final stored = await _local.getThreadItems(userId, threadId);
      final placed = stored.where((each) => each.position != null).toList();
      final newest = placed.lastOrNull;
      final known = {for (final each in stored) each.item.id: each};
      final arrived = <StoredItem>[];
      switch (newest?.item.cursor) {
        case final String cursor:
          // opened again since the app started: whether more wait before what
          // is held is not known yet, and the newest page says that and what
          // arrived, in one read
          final read = !_older.containsKey(threadId) && await _reopen(threadId, placed, known, arrived);
          if (!read) {
            var since = cursor;
            var next = newest!.position! + 1;
            while (true) {
              final page = await _readSince(threadId, since);
              for (final item in page.items) {
                arrived.add((item: item, position: known[item.id]?.position ?? next++, pending: false));
              }
              if (page.cursor case final String more when page.items.isNotEmpty) {
                since = more;
              } else {
                break;
              }
            }
          }
          // a device that held this thread before it asked for reactions, as
          // 1.18 and the builds before heart-api#549 didn't, read past ones it
          // was never sent: its cursor is beyond them. Holding none, it reads
          // them once
          if (!_reactionsSought.contains(threadId) && !stored.any((each) => each.item.kind == _reactionKind)) {
            await _pastReactions(threadId, known, arrived);
            _reactionsSought.add(threadId);
          }
          // one item asks whether more wait, where the newest page couldn't say
          if (!_older.containsKey(threadId)) {
            _older[threadId] = switch (placed.map((each) => each.item.cursor).nonNulls.firstOrNull) {
              final String oldest => (await _service.getThreadItems(
                threadId,
                before: oldest,
                limit: 1,
              )).items.isNotEmpty,
              null => false,
            };
          }
        case null:
          final page = await _service.getThreadItems(threadId, limit: _page);
          // newest first: the newest takes the highest place
          final items = page.items;
          arrived.addAll([
            for (final (index, item) in items.indexed) (item: item, position: items.length - 1 - index, pending: false),
          ]);
          _older[threadId] = page.cursor != null;
      }
      if (userId != _userId) return;
      if (arrived.isNotEmpty) await _storeRead(userId, threadId, arrived);
      await _show(threadId, status: .loaded);
      // the server forgot the place this device read from, as it does once
      // the conversation was deleted: the inbox says when, and what went
      if (_stale.remove(threadId)) {
        await load();
        if (userId != _userId) return;
      }
      // what the other person wrote meanwhile is on a screen showing the
      // thread: read, so the next inbox read doesn't count it
      final theirs = arrived.any((each) => each.item.senderId != userId && !known.containsKey(each.item.id));
      if (theirs && _following.containsKey(threadId)) {
        await markRead(threadId);
        if (userId != _userId) return;
      }
      // a key may wait in the queue with no push to say so: what it opens
      // shows once it is taken. One not there either is asked for, from the
      // device that made it, which may not write again for a while
      // a reaction locked is asked for as a message is: it may be all a new
      // session of theirs has said
      final locked = [
        for (final item in [
          for (final each in thread(threadId).messages)
            if (each.opened is Locked) each.item,
          ...?_lockedReactions[threadId],
        ])
          (id: item.id, senderId: item.senderId, content: item.content, commitment: item.commitment),
      ];
      if (locked.isNotEmpty) {
        // once in a while for the same locked messages, not with every read
        // of their thread: a key that comes says so with a push, and this
        // is for the push that didn't. One locked since is read for at once
        final ids = {for (final each in locked) each.id};
        final lately = switch (_queueRead[threadId]) {
          (:final at, ids: final read) => _within(at, _queueAgain) && read.containsAll(ids),
          null => false,
        };
        if (asked || !lately) {
          await _cipher.receive();
          if (userId != _userId) return;
          // counted only once it answered: one that failed is read again
          _queueRead[threadId] = (at: _now(), ids: ids);
          // what it opened is shown before the rest counts as locked
          await _show(threadId);
          if (userId != _userId) return;
        }
        _lookedFor(threadId);
        // nothing here waits on it: the answer comes as a key, whenever it does
        if (lookup(threadId) case final Thread thread) {
          unawaited(_cipher.ask(threadId, locked, fingerprint: fingerprintFor?.call(thread)));
        }
      }
    } catch (error, stacktrace) {
      if (userId != _userId) return;
      _view(threadId, status: .failed);
      _lookedFor(threadId);
      onError?.call(error, stacktrace: stacktrace);
    }
  }

  /// Reads the newest page of [threadId] for a device that holds [placed] of
  /// it, in order, and hasn't asked this run whether older messages wait:
  /// one read for both (#778).
  ///
  /// Answers whether the page reaches back to the newest held: what came
  /// after it then goes into [arrived]. Not when more than a page arrived
  /// since, which is read from the newest held on, as ever. [_older] is set
  /// when the page holds the oldest held too, and so says what waits before
  /// it; a device that holds further back than a page still has to ask.
  Future<bool> _reopen(
    String threadId,
    List<StoredItem> placed,
    Map<String, StoredItem> known,
    List<StoredItem> arrived,
  ) async {
    final page = await _service.getThreadItems(threadId, limit: _page);
    // newest first, as read
    final ids = [for (final item in page.items) item.id];
    final (newest, oldest) = (ids.indexOf(placed.last.item.id), ids.indexOf(placed.first.item.id));
    if (oldest >= 0) _older[threadId] = oldest < ids.length - 1 || page.cursor != null;
    if (newest < 0) return false;
    final after = placed.last.position! + 1;
    arrived.addAll([
      for (final (index, item) in page.items.take(newest).toList().reversed.indexed)
        (item: item, position: known[item.id]?.position ?? after + index, pending: false),
    ]);
    return true;
  }

  /// Every reaction in [threadId] this device doesn't hold, newest first,
  /// into [arrived] unplaced: they come before its cursor, where nothing more
  /// is read, and a reaction's place is only among reactions, which go by
  /// the server's time ([_show]).
  Future<void> _pastReactions(String threadId, Map<String, StoredItem> known, List<StoredItem> arrived) async {
    final taken = {for (final each in arrived) each.item.id};
    String? before;
    do {
      final page = await _service.getThreadItems(threadId, before: before, limit: _page, kinds: const [_reactionKind]);
      for (final item in page.items) {
        if (item.kind != _reactionKind || known.containsKey(item.id) || !taken.add(item.id)) continue;
        arrived.add((item: item, position: null, pending: false));
      }
      before = switch (page.items) {
        [_, ...] when page.cursor != null => page.items.last.cursor,
        _ => null,
      };
    } while (before != null);
  }

  /// A page after [since], or, when the server no longer knows that cursor,
  /// the newest page: what this device holds of it keeps its place.
  Future<({List<ThreadItem> items, String? cursor})> _readSince(String threadId, String since) async {
    try {
      return await _service.getThreadItems(threadId, since: since, limit: _page);
    } on ServerRefusal catch (refusal) {
      if (refusal.code != 'stale_cursor') rethrow;
      _stale.add(threadId);
      final page = await _service.getThreadItems(threadId, limit: _page);
      return (items: page.items.reversed.toList(), cursor: null);
    }
  }

  /// Reads a page older than the oldest this device holds.
  Future<void> older(String threadId) async {
    final userId = _userId;
    if (userId == null || !_remote.allowed) return;
    try {
      final stored = await _local.getThreadItems(userId, threadId);
      final oldest = stored.where((each) => each.position != null).firstOrNull;
      final cursor = oldest?.item.cursor;
      if (oldest == null || cursor == null) {
        _older[threadId] = false;
        return await _show(threadId);
      }
      final page = await _service.getThreadItems(threadId, before: cursor, limit: _page);
      if (userId != _userId) return;
      await _storeRead(userId, threadId, [
        for (final (index, item) in page.items.indexed)
          (item: item, position: oldest.position! - 1 - index, pending: false),
      ]);
      _older[threadId] = page.cursor != null;
      await _show(threadId);
      // asked for with the rest, at the next read
      _lookedFor(threadId);
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
    }
  }

  /// Writes [text] to [threadId]: sealed and kept here at once, then sent,
  /// about what [about] holds for its person, which it takes: the next one
  /// is about nothing in particular. Throws when it can't be sealed, as with
  /// keys not running: nothing is kept then, and the words and what they
  /// were about stay.
  Future<void> send(String threadId, String text) async {
    final userId = _userId;
    if (userId == null) throw StateError('no account');
    // taken before anything waits: a second message sent meanwhile is
    // about nothing in particular
    final connectionId = lookup(threadId)?.connectionId;
    final about = switch (connectionId) {
      final String id => _about.remove(id),
      null => null,
    };
    if (about != null) notifyListeners();
    final SealedMessage sealed;
    try {
      sealed = await _cipher.seal(threadId, text);
    } catch (_) {
      if ((connectionId, about) case (final String id, final MessageSubject about) when userId == _userId) {
        _about.putIfAbsent(id, () => about);
        notifyListeners();
      }
      rethrow;
    }
    final at = _now().toUtc();
    final item = ThreadItem(
      id: _newId(),
      threadId: threadId,
      senderId: userId,
      kind: _messageKind,
      subjectType: about?.type.wire,
      subjectId: about?.id,
      content: sealed.content,
      commitment: sealed.commitment,
      tag: '',
      tagKey: '',
      at: at,
      createdAt: at,
    );
    await _local.storeThreadItems(userId, [(item: item, position: null, pending: true)]);
    // sealed and kept, on its way: one written offline waits here and still
    // counts, so this is the intent to send, never held up by the network
    analytics?.messageSent(role: _roleOf(threadId));
    if (userId != _userId) return;
    // the thread holds a message again, before the server says so
    if (lookup(threadId) case final Thread thread) {
      // what it read before the first message still waiting, to go back to
      // should the server take none of them
      _before.putIfAbsent(threadId, () => thread.lastAt);
      await _timed(userId, threadId, at);
    }
    _drafts.remove(threadId);
    await _show(threadId);
    await flush(threadId);
  }

  /// Leaves [word] as this person's reaction to [messageId] of [threadId],
  /// over one they left before, or takes it back with null (#580). Sealed
  /// and kept here at once like a message, then sent: one left offline waits
  /// on the device. Throws when it can't be sealed, and nothing is kept then.
  Future<void> react(String threadId, String messageId, String? word) async {
    final userId = _userId;
    if (userId == null) throw StateError('no account');
    final sealed = await _cipher.seal(threadId, word ?? '');
    final at = _now().toUtc();
    final item = ThreadItem(
      id: _newId(),
      threadId: threadId,
      senderId: userId,
      kind: _reactionKind,
      subjectType: _messageSubject,
      subjectId: messageId,
      content: sealed.content,
      commitment: sealed.commitment,
      tag: '',
      tagKey: '',
      at: at,
      createdAt: at,
    );
    await _local.storeThreadItems(userId, [(item: item, position: null, pending: true)]);
    if (word != null) analytics?.reactionLeft(on: .message);
    if (userId != _userId) return;
    await _show(threadId);
    await flush(threadId);
  }

  /// Sends what waits in [threadId], oldest first, once its keys reached the
  /// other person's devices. One run at a time per thread; a call during one
  /// gets another after it, so a message written meanwhile goes too.
  Future<void> flush(String threadId) => _flushes(threadId, () => _flush(threadId));

  Future<void> _flush(String threadId) async {
    final userId = _userId;
    final thread = lookup(threadId);
    if (userId == null || thread == null || !_remote.allowed || this.thread(threadId).closed) return;
    if (_retries[threadId]?.isActive ?? false) return;
    final waiting = [
      for (final each in await _local.getThreadItems(userId, threadId))
        if (each.pending) each,
    ];
    if (waiting.isEmpty) return;
    // when the server took the last message of them, by its own clock
    DateTime? taken;
    // what is on its way, for a refusal to name
    ThreadItem? sending;
    try {
      // the key first: a message nobody can open is no message
      if (thread.otherId case final String otherId) {
        await _cipher.share(threadId, userId: otherId, fingerprint: fingerprintFor?.call(thread));
      }
      for (final (:item, position: _, pending: _) in waiting) {
        sending = item;
        final sent = await _service.postThreadItem(
          threadId,
          id: item.id,
          content: item.content,
          commitment: item.commitment,
          at: item.at,
          kind: item.kind,
          subjectType: item.subjectType,
          subjectId: item.subjectId,
        );
        if (userId != _userId) return;
        // a reaction moves nothing in the inbox by this device's doing
        if (sent.kind == _messageKind) taken = sent.createdAt;
        await _writes(threadId, () async {
          final held = (await _local.getThreadItems(userId, threadId)).where((each) => each.item.id == item.id);
          // a read placed it while it travelled: that place and cursor stand
          if (held.firstOrNull case (item: _, position: _, pending: false)) return;
          await _local.storeThreadItems(userId, [(item: sent, position: held.firstOrNull?.position, pending: false)]);
        });
      }
    } on ServerRefusal catch (refusal, stacktrace) {
      switch (refusal) {
        case ServerRefusal(code: 'thread_closed'):
          _view(threadId, closed: true);
          // nothing went: the thread reads the time it had before the
          // writing, not that of a message nobody got
          if (taken == null && _before.containsKey(threadId)) {
            await _timed(userId, threadId, _before.remove(threadId));
          }
        case ServerRefusal(:final isThrottle) when isThrottle:
          _retries[threadId]?.cancel();
          _retries[threadId] = Timer(
            refusal.retryAfter ?? const Duration(minutes: 1),
            () => unawaited(flush(threadId)),
          );
        // a reaction the server won't take is dropped, never left at the
        // head of the queue for every message after it to wait behind
        case _ when sending?.kind == _reactionKind:
          await _local.deleteThreadItems(userId, [sending!.id]);
          onError?.call(refusal, stacktrace: stacktrace);
          if (userId == _userId) unawaited(flush(threadId));
        default:
          onError?.call(refusal, stacktrace: stacktrace);
      }
    } on KeysNotPublished catch (unpublished, stacktrace) {
      // with no place among the account's yet, or having lost it, the
      // message waits for one and the conversation says so where the box
      // was. Unpublished for any other reason is said nowhere: reported
      if (!unpublished.status.hasNoPlace) onError?.call(unpublished, stacktrace: stacktrace);
    } catch (error, stacktrace) {
      // no network, or keys that couldn't be shared: tried again on the next open
      onError?.call(error, stacktrace: stacktrace);
    }
    if (userId != _userId) return;
    // the thread moved up the inbox as [send] wrote on the device. Once the
    // server has a message its time is the server's: an inbox read while it
    // waited put the older time back, and this device's clock may be off.
    // The rest of the server's view comes with the next inbox read (#817)
    if (taken != null) {
      _before.remove(threadId);
      await _timed(userId, threadId, taken);
    }
    await _show(threadId);
    // what went out places itself
    await pull(threadId);
  }

  /// [threadId] reads [at] as the time of its last message, here and in what
  /// this device keeps, and takes its place in the inbox by it. Null for one
  /// that holds no message.
  Future<void> _timed(String userId, String threadId, DateTime? at) async {
    final thread = lookup(threadId);
    if (thread == null || thread.lastAt == at) return;
    final timed = _copy(thread, lastAt: at, emptied: at == null);
    await _local.storeThread(userId, timed);
    if (userId != _userId) return;
    _setThreads([for (final each in _threads) each.id == threadId ? timed : each]);
    notifyListeners();
  }

  /// Marks [threadId] read to the newest this device holds.
  Future<void> markRead(String threadId) async {
    final userId = _userId;
    if (userId == null || !_remote.allowed) return;
    try {
      final stored = await _local.getThreadItems(userId, threadId);
      final cursor = stored.map((each) => each.item.cursor).nonNulls.lastOrNull;
      final thread = lookup(threadId);
      if (cursor == null || cursor == _marked[threadId] || thread == null) return;
      await _service.markThreadRead(threadId, cursor);
      _marked[threadId] = cursor;
      if (userId != _userId || thread.unread == 0) return;
      final read = _copy(thread, unread: 0);
      await _local.storeThread(userId, read);
      _setThreads([
        for (final each in _threads) each.id == threadId ? read : each,
      ]);
      notifyListeners();
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
    }
  }

  /// A message arrived in [threadId] (`coaching.message`): the inbox again,
  /// and the thread when it is open.
  Future<void> arrived(String threadId) async {
    await load();
    if (_following.containsKey(threadId)) {
      await pull(threadId);
      await markRead(threadId);
    }
  }

  /// The other person deleted [threadId] (`coaching.thread_cleared`): the
  /// inbox again, which says when, and the thread read again.
  Future<void> cleared(String threadId) async {
    await load();
    if (_following.containsKey(threadId)) await pull(threadId);
  }

  /// A screen that called [open] no longer shows [threadId]: once none does,
  /// it is read afresh on the next open.
  void close(String threadId) {
    switch (_following[threadId]) {
      case final int count when count > 1:
        _following[threadId] = count - 1;
      case _:
        _following.remove(threadId);
        _views.remove(threadId);
        _lockedReactions.remove(threadId);
    }
  }

  Future<void> _keyArrived(String threadId) async {
    final view = _views[threadId];
    if (view == null) return;
    final locked =
        view.messages.any((each) => each.opened is Locked) || (_lockedReactions[threadId]?.isNotEmpty ?? false);
    if (!locked) return;
    await _show(threadId);
  }

  /// A device asked for keys this device holds for a thread: answered when
  /// the thread is this account's and the device is the account's own, or
  /// its other person's while the thread still takes messages. Whether that device gets
  /// them is the cipher's to decide, as for any share. Answers false to keep
  /// the request for later: no account yet, or the answer failed.
  Future<bool> _keysAsked(KeyRequest request) async {
    final userId = _userId;
    if (userId == null) return false;
    final thread = lookup(request.threadId) ?? await _heldThread(userId, request.threadId);
    if (userId != _userId) return false;
    final otherId = thread?.otherId;
    // not a thread of this account's: nothing goes
    if (thread == null || otherId == null) return true;
    if (!{userId, otherId}.contains(request.userId)) return true;
    // one whose connection ended, or that takes nothing more, answers the
    // other person nothing. The account's own devices still get what was
    // said there: it is theirs to read, whatever became of it (#756)
    final over = thread.connectionId == null || this.thread(thread.id).closed;
    if (over && request.userId != userId) return true;
    // by what was asked for: a device asks for a thread's keys a few at a
    // time, and each asking names others
    final answered = [thread.id, request.deviceId, ...request.sessions.toList()..sort()].join(' ');
    if (_answered[answered] case final DateTime at when _now().difference(at) < _answerAgain) return true;
    try {
      await _cipher.answer(
        request,
        fingerprint: switch (request.userId == otherId) {
          true => fingerprintFor?.call(thread),
          false => null,
        },
      );
      _answered[answered] = _now();
      return true;
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
      return false;
    }
  }

  /// [threadId] as this device holds it, for a request that came before the
  /// inbox was read.
  Future<Thread?> _heldThread(String userId, String threadId) async {
    try {
      return (await _local.getThreads(userId)).where((each) => each.id == threadId).firstOrNull;
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
      return null;
    }
  }

  /// Opens what this device holds of [threadId] and shows it.
  Future<void> _show(String threadId, {CoachingStatus? status}) async {
    final userId = _userId;
    if (userId == null) return;
    try {
      final cleared = lookup(threadId)?.clearedAt;
      // all of it opened, what a deletion hid too: a message replayed at a
      // position one of those took is refused
      final stored = await _local.getThreadItems(userId, threadId);
      final opened = await _cipher.open(threadId, [
        for (final (:item, position: _, pending: _) in stored)
          (id: item.id, senderId: item.senderId, content: item.content, commitment: item.commitment),
      ]);
      if (userId != _userId) return;
      final closed = thread(threadId).closed;
      // what came before a deletion is gone for both
      bool kept(({ThreadItem item, int? position, bool pending}) each) =>
          cleared == null || each.pending || each.item.createdAt.isAfter(cleared);
      // a reaction shows on its message, never as one: in stored order, so
      // each person's latest word for a message stands. One that didn't open
      // says nothing either way, and is asked for with the locked messages
      // by the server's time, not the stored place: a reaction read late,
      // from before the cursor, holds none. Unsent ones last, as written
      final shownReactions =
          [
            for (final (index, each) in stored.indexed)
              if (each.item.kind == _reactionKind && kept(each)) (each: each, opened: opened[index], index: index),
          ]..sort(
            (a, b) => switch ((a.each.pending, b.each.pending)) {
              (false, false) => switch (a.each.item.createdAt.compareTo(b.each.item.createdAt)) {
                0 => a.index.compareTo(b.index),
                final order => order,
              },
              (true, true) => a.index.compareTo(b.index),
              (true, false) => 1,
              (false, true) => -1,
            },
          );
      _lockedReactions[threadId] = [
        for (final (:each, :opened, index: _) in shownReactions)
          if (opened is Locked) each.item,
      ];
      final reactions = shownReactions.fold(<String, MessageReactions>{}, (reactions, reaction) {
        final (each: (:item, position: _, :pending), :opened, index: _) = reaction;
        if ((item.subjectId, opened) case (final String messageId, Opened(:final text))) {
          final word = text.isEmpty ? null : text;
          final (:mine, :theirs, :waiting) = reactions[messageId] ?? _noReactions;
          reactions[messageId] = switch (item.senderId == userId) {
            true => (mine: word, theirs: theirs, waiting: pending),
            false => (mine: mine, theirs: word, waiting: waiting),
          };
        }
        return reactions;
      });
      final messages = [
        for (final (index, each && (:item, position: _, :pending)) in stored.indexed)
          // only messages: a kind this build doesn't know shows nowhere
          if (item.kind == _messageKind && kept(each))
            Message(
              item: item,
              opened: opened[index],
              mine: item.senderId == userId,
              delivery: switch ((pending, closed)) {
                (false, _) => .sent,
                (true, true) => .closed,
                (true, false) => .waiting,
              },
              reactions: reactions[item.id] ?? _noReactions,
            ),
      ];
      _view(threadId, messages: messages, status: status);
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
    }
  }

  /// The reactions in each thread this device could not open yet: asked for
  /// with the locked messages, and opened when a key comes.
  final _lockedReactions = <String, List<ThreadItem>>{};

  /// When the queue was last read for a thread with something locked, and
  /// for which messages.
  final _queueRead = <String, ({DateTime at, Set<String> ids})>{};

  /// Whether [at] is less than [span] ago. A time ahead of the clock, which
  /// a clock set back leaves behind, is not.
  bool _within(DateTime at, Duration span) {
    final since = _now().difference(at);
    return !since.isNegative && since < span;
  }

  /// How long before a thread still locked reads the queue again.
  static const _queueAgain = Duration(minutes: 1);

  /// Every message locked in [threadId] now is one whose key was looked for.
  void _lookedFor(String threadId) {
    if (!_views.containsKey(threadId)) return;
    _view(
      threadId,
      lookedFor: {
        for (final each in thread(threadId).messages)
          if (each.opened is Locked) each.id,
      },
    );
  }

  void _view(
    String threadId, {
    List<Message>? messages,
    CoachingStatus? status,
    bool? closed,
    Set<String>? lookedFor,
  }) {
    final was = thread(threadId);
    _views[threadId] = MessageThread(
      threadId: threadId,
      messages: messages ?? was.messages,
      status: status ?? was.status,
      hasOlder: _older[threadId] ?? false,
      closed: closed ?? was.closed,
      lookedFor: lookedFor ?? was.lookedFor,
    );
    notifyListeners();
  }

  void _setThreads(Iterable<Thread> threads) {
    _threads
      ..clear()
      ..addAll(threads)
      ..sort((a, b) => (b.lastAt ?? DateTime(0)).compareTo(a.lastAt ?? DateTime(0)));
  }

  void _forget() {
    _queueRead.clear();
    for (final timer in _retries.values) {
      timer.cancel();
    }
    _retries.clear();
    _threads.clear();
    _views.clear();
    _lockedReactions.clear();
    _following.clear();
    _before.clear();
    _stale.clear();
    _reactionsSought.clear();
    _older.clear();
    _forgotten.clear();
    _drafts.clear();
    _about.clear();
    _marked.clear();
    _answered.clear();
    _status = .idle;
  }

  @override
  void onSignOut() {
    _forget();
    _userId = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _keys.cancel();
    _cipher.onKeyRequest = null;
    _forget();
    super.dispose();
  }
}

/// One run at a time per thread. A call during a run gets a run of its own
/// after it, which every call made meanwhile shares: what changed after the
/// running one started is never left out.
class _OneAtATime {
  final _running = <String, Future<void>>{};
  final _queued = <String, Future<void>>{};

  Future<void> call(String threadId, Future<void> Function() run) {
    if (_queued[threadId] case final Future<void> queued) return queued;
    return switch (_running[threadId]) {
      final Future<void> running => _queued[threadId] = running.then((_) {}, onError: (_) {}).then((_) {
        _queued.remove(threadId);
        return _start(threadId, run);
      }),
      null => _start(threadId, run),
    };
  }

  Future<void> _start(String threadId, Future<void> Function() run) {
    late final Future<void> started;
    started = run().whenComplete(() {
      if (identical(_running[threadId], started)) _running.remove(threadId);
    });
    return _running[threadId] = started;
  }
}

/// Calls on one thread's stored items, each after the one before: a read and
/// the write it decides on see nobody else's write between them.
class _InTurn {
  final _last = <String, Future<void>>{};

  Future<void> call(String threadId, Future<void> Function() run) {
    final turn = (_last[threadId] ?? Future<void>.value()).then((_) => run());
    _last[threadId] = turn.then((_) {}, onError: (_) {});
    return turn;
  }
}
