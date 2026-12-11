part of '../api.dart';

/// A reported message: its words in the clear, the reporter's franking key
/// for them, and what the server answered when it was sent.
typedef ReportedWords = ({
  String words,
  String key,
  String commitment,
  String tag,
  String tagKey,
  String senderId,
  String recipientId,
  DateTime createdAt,
});

/// Coaching messages (heart-of-yours#556): one thread per connection, whose
/// items are ciphertext the server never reads.
///
/// A refusal is a [ServerRefusal], as everywhere, so a caller branches on its
/// `code` (`thread_closed`, `rate_limited` with `retryAfter`, `stale_cursor`).
mixin _ThreadRoutes on Requests {
  /// The one thread of [connectionId], opened the first time it is asked for.
  Future<Thread> openThread(String connectionId) async {
    final (json, _) = await post(Router.connectionThread(connectionId));
    return Thread.fromJson(json);
  }

  /// The inbox: every thread, last arrival first. Read whole or not at all:
  /// it replaces the device's inbox, where a thread skipped would be deleted.
  Future<List<Thread>> getThreads() async {
    final (threads, _) = _listIn(await get(Router.threads), 'threads', from: Router.threads);
    return [for (final each in threads) Thread.fromJson(each as Map)];
  }

  /// Stores one item. [id] is the device's, so a retry answers the stored item
  /// rather than storing it twice. [content] is ciphertext; [commitment] the
  /// franking commitment beside it. The answer carries what a report needs
  /// later: the server's `tag`, `tagKey` and `createdAt`.
  ///
  /// [kind] is `message`, or `reaction` for a reaction to a message (#580),
  /// which names it as its subject.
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
    final (json, _) = await post(
      Router.threadItems(threadId),
      body: {
        'id': id,
        'kind': kind,
        'content': content,
        'commitment': commitment,
        'at': at.toUtc().toIso8601String(),
        'subjectType': ?subjectType,
        'subjectId': ?subjectId,
      },
    );
    return ThreadItem.fromJson(json);
  }

  /// A page of [threadId]'s items: after [since] in stored order, or before
  /// [before] newest first, or the newest when neither is given. `cursor` is
  /// there only when more follow in the same direction.
  ///
  /// [kinds] are the kinds of item asked for (heart-api#549): by default every
  /// kind this build shows, which is to say every kind `Messages` in
  /// heart_state reads; a kind added there is added here. The server sends a read that names none messages
  /// alone, which is what keeps a reaction from reaching a 1.18 build as a
  /// bubble. Cursors are the same whichever kinds are asked for.
  Future<({List<ThreadItem> items, String? cursor})> getThreadItems(
    String threadId, {
    String? since,
    String? before,
    int? limit,
    Iterable<String> kinds = const ['message', 'reaction'],
  }) async {
    // none named is messages alone to the server, never "everything"
    assert(kinds.isNotEmpty, 'name at least one kind');
    final path = Router.threadItems(threadId);
    final response = await get(
      path,
      query: {'since': ?since, 'before': ?before, 'limit': ?limit?.toString(), 'kinds': kinds.join(',')},
    );
    final (items, page) = _listIn(response, 'items', from: path);
    return (
      items: [
        for (final each in items)
          if (each is Map) ThreadItem.fromJson(each),
      ],
      cursor: page['cursor'] as String?,
    );
  }

  /// Deletes every message of [threadId] for both people. The thread stays,
  /// with when and by whom.
  Future<void> clearThread(String threadId) => delete(Router.threadItems(threadId));

  /// Reports [reportedId], with [messages] they sent: each the words in the
  /// clear, the reporter's key for them, and what the server answered when it
  /// was sent, so the server can check it was really said. The server answers
  /// the same whether or not they check out, and a retry files it twice.
  Future<void> fileReport({
    required String reportedId,
    String? connectionId,
    required String reason,
    List<ReportedWords> messages = const [],
  }) {
    return post(
      Router.reports,
      body: {
        'reportedId': reportedId,
        'connectionId': ?connectionId,
        'reason': reason,
        'messages': [
          for (final each in messages)
            {
              'words': each.words,
              'key': each.key,
              'commitment': each.commitment,
              'tag': each.tag,
              'tagKey': each.tagKey,
              'senderId': each.senderId,
              'recipientId': each.recipientId,
              'createdAt': each.createdAt.toUtc().toIso8601String(),
            },
        ],
      },
    );
  }

  /// Moves this person's read position in [threadId] to [cursor].
  Future<void> markThreadRead(String threadId, String cursor) {
    return put(Router.threadRead(threadId), body: {'cursor': cursor});
  }
}
