import 'dart:io';

/// Whether this run's clock is behind UTC, where an evening's UTC start is
/// already the next day. A test of a date shown on the user's clock skips
/// elsewhere: the zone is the process's, and `make test-zones` sets it.
///
/// That target also sets HEART_ZONE_TESTS: there a zone that did not take
/// fails the test rather than skipping it, which would pass green.
final behindUtc = switch ((DateTime.now().timeZoneOffset.isNegative, Platform.environment['HEART_ZONE_TESTS'])) {
  (true, _) => true,
  (false, '1') => throw StateError('make test-zones ran in a zone not behind UTC: TZ did not take'),
  (false, _) => false,
};
