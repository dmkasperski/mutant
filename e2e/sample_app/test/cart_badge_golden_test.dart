import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sample_app/cart_badge.dart';

void main() {
  testWidgets('CartBadge with items', (tester) async {
    await tester.pumpWidget(
      const Center(child: RepaintBoundary(child: CartBadge(count: 3))),
    );

    await expectLater(
      find.byType(CartBadge),
      matchesGoldenFile('goldens/cart_badge_3.png'),
    );
  });

  testWidgets('CartBadge is empty without items', (tester) async {
    await tester.pumpWidget(const CartBadge(count: 0));

    expect(find.byType(Text), findsNothing);
  });
}
