import 'package:flutter_test/flutter_test.dart';
import 'package:sample_app/cart.dart';

// Deliberate gaps for the end-to-end test: the discount boundary (exactly
// 100), zero prices and clear() are never checked.
void main() {
  test('sums prices', () {
    final cart = Cart()
      ..add(30)
      ..add(20);

    expect(cart.total, 50);
    expect(cart.itemCount, 2);
    expect(cart.isEmpty, isFalse);
  });

  test('gives 10% off large orders', () {
    final cart = Cart()..add(150);

    expect(cart.totalWithDiscount, 135);
  });

  test('no discount on small orders', () {
    final cart = Cart()..add(50);

    expect(cart.totalWithDiscount, 50);
  });

  test('rejects negative prices', () {
    expect(() => Cart().add(-1), throwsArgumentError);
  });
}
