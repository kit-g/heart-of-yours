/// Whether this run's clock is behind UTC, where an evening's UTC start is
/// already the next day. A test of a date shown on the user's clock skips
/// elsewhere: the zone is the process's, and `make test-zones` sets it.
final behindUtc = DateTime.now().timeZoneOffset.isNegative;
