// One turn at a time for each row (#917): see docs/owed-writes.md.
import 'package:flutter_test/flutter_test.dart';
import 'package:heart_state/heart_state.dart';

void main() {
  test('a turn of the same row asked for from inside one goes after it, never beside it', () async {
    final turns = RowTurns();
    final order = <String>[];
    late Future<void> inner;

    await turns.run('w1', () async {
      order.add('outer starts');
      // asked synchronously, not waited for: it is the next in line
      inner = turns.run('w1', () => order.add('inner'));
      await Future<void>.delayed(Duration.zero);
      order.add('outer ends');
    });
    await inner;

    expect(order, ['outer starts', 'outer ends', 'inner']);
  });
}
