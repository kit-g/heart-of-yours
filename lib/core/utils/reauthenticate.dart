import 'dart:async';

/// How long a 401's fresh sign-in token may take: as long as a request may
/// (network_utils' `requestTimeout`). Firebase's own fetch has no bound a
/// trickle of a network ever reaches.
const tokenTimeout = Duration(seconds: 60);

/// A 401 mended (#917): [fetch] asks for a fresh token, and [take] hands it
/// to the API. Answers whether there was one to take. Bounded by [limit]:
/// past it, a [TimeoutException], read as every request's timeout is (the
/// row stays owed, tried again later), so nothing a person waits on waits
/// on the token for good.
Future<bool> reauthenticate(
  Future<String?> Function() fetch, {
  required void Function(String token) take,
  Duration limit = tokenTimeout,
}) async {
  final token = await fetch().timeout(limit);
  if (token != null) take(token);
  return token != null;
}
