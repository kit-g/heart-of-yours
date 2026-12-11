part of '../../heart_db.dart';

/// What each thread held from the server, dropped once so it is read again
/// (heart-of-yours#880). A thread read now names the kinds it shows
/// (heart-api#549), and a build from before that, 1.18 among them, read
/// without: the server stopped sending it reactions, and its cursors sit past
/// the ones it was never sent. Read again, each thread comes with them, in
/// the server's order. Only what the server placed goes: what waits to be
/// sent stays, and the inbox stays. The rows are ciphertext as the server
/// holds it and open from the keys this device keeps, so nothing is lost.
const forgetPlacedThreadItems = 'DELETE FROM thread_items WHERE pending = 0';
