// The SQLite the app ships is the one sqlite3's build hook bundles, and the
// queries lean on its JSON functions. This is also the test `make warm-sqlite`
// runs to have the hook fetch that binary ahead of a CI suite (#823): it
// imports nothing of ours, so only the hook can fail it.
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  test('the bundled SQLite opens, and reads JSON', () {
    final db = sqlite3.openInMemory();
    addTearDown(db.close);

    expect(db.select("SELECT json_extract('{\"a\": 1}', '\$.a') AS a").single['a'], 1);
  });
}
