part of '../../heart_db.dart';

/// What each thread held from the server, dropped once so it is read again
/// (heart-of-yours#880). A thread read now names the kinds it shows
/// (heart-api#549), and a build from before that, 1.18 among them, read
/// without: the server stopped sending it reactions, and its cursors sit past
/// the ones it was never sent. Read again, each thread comes with them, in
/// the server's order. Only what the server placed goes: what waits to be
/// sent stays, and the inbox stays. The rows are ciphertext as the server
/// holds it and open from the keys this device keeps.
///
/// Except a thread whose other person deleted their account: the server reads
/// those items back with no sender, and the keys of theirs this device lacks
/// can no longer reach it, since no device of theirs is listed to vouch for
/// one. What this device holds is the only copy that still names who wrote
/// it, so it stays.
const forgetPlacedThreadItems = '''
DELETE FROM thread_items
WHERE pending = 0
  AND NOT EXISTS (SELECT 1
                  FROM threads
                  WHERE threads.user_id = thread_items.user_id
                    AND threads.id = thread_items.thread_id
                    AND threads.other_id IS NULL)
''';
