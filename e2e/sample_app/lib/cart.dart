/// A shopping cart holding prices in cents.
class Cart {
  final List<int> _prices = [];

  /// Adds an item. Negative prices are rejected.
  void add(int price) {
    if (price < 0) {
      throw ArgumentError.value(price, 'price', 'must not be negative');
    }
    _prices.add(price);
  }

  /// Removes every item.
  void clear() => _prices.clear();

  int get itemCount => _prices.length;

  bool get isEmpty => _prices.isEmpty;

  int get total => _prices.fold(0, (sum, price) => sum + price);

  /// 10% off orders of 100 or more.
  int get totalWithDiscount => total >= 100 ? total - total ~/ 10 : total;
}
