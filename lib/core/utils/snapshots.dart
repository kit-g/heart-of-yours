import 'package:heart_db/heart_db.dart';
import 'package:heart_state/heart_state.dart';

/// Presents [LocalDatabase] as where the server-only lists keep their last
/// copy (#918): the connections, the roster, a coach's library, the push
/// settings. Pure delegation, as `LocalMirror` is.
class LocalSnapshots implements LocalSnapshotService {
  final LocalDatabase _db;

  const new(this._db);

  @override
  Future<String?> getSnapshot(String userId, String kind) => _db.getSnapshot(userId, kind);

  @override
  Future<void> storeSnapshot(String userId, String kind, String json) => _db.storeSnapshot(userId, kind, json);

  @override
  Future<void> forgetSnapshots(String userId) => _db.forgetSnapshots(userId);
}
