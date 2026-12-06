import 'package:flutter_test/flutter_test.dart';
import 'package:heart/core/utils/visual.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('a header whose text cap alone changed is drawn again', () {
    const child = SizedBox.shrink();
    const before = FixedHeightHeaderDelegate(height: 40, maxTextScale: 2, child: child);
    const after = FixedHeightHeaderDelegate(height: 40, maxTextScale: 1.5, child: child);
    const same = FixedHeightHeaderDelegate(height: 40, maxTextScale: 2, child: child);
    expect(after.shouldRebuild(before), isTrue);
    expect(same.shouldRebuild(before), isFalse);
  });
}
