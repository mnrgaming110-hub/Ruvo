import 'package:black_delivery_app/marketplace_device.dart';
import 'package:black_delivery_app/ruvo_config.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _item(String name, int price, String category) => {
  'name': name,
  'price': price,
  'category': category,
  'available': true,
};

void main() {
  test('WhatsApp share spreads dishes across categories, one link, one emoji', () {
    final text = buildRuvoWhatsAppMenuShareText([
      _item('Kotthu · Veg Kotthu · Normal', 350, 'Kotthu'),
      _item('Kotthu · Egg Kotthu · Normal', 450, 'Kotthu'),
      _item('Kotthu · Chicken Kotthu · Full', 950, 'Kotthu'),
      _item('Kotthu · Chicken Kottu · Normal', 700, 'Kotthu'),
      _item('Curries · Chicken Curry · Half', 170, 'Curries'),
      _item('Fried Rice · Egg Fried Rice · Full', 600, 'Fried Rice'),
      _item('Short Eats · Samosa · Portion', 60, 'Short Eats'),
    ], driverId: 13);

    final bullets = text.split('\n').where((l) => l.startsWith('• ')).toList();
    expect(bullets.length, 4);
    expect(bullets.where((l) => l.toLowerCase().contains('kotthu')).length, 1);
    expect(text, contains('Chicken Curry'));
    expect(text, contains('Samosa'));
    // Kottu/Kotthu spelling variants of one dish never appear twice.
    expect(RegExp('Chicken Kot').allMatches(text).length, lessThanOrEqualTo(1));
    expect(text, contains(
      '$kRuvoDefaultOrderUrl?driver_id=13',
    ));
    expect('https://'.allMatches(text).length, 1);
    expect(text, isNot(contains('🍛')));
    expect(text.length, lessThan(600));
  });
}
