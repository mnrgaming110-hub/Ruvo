import 'package:black_delivery_app/ruvo_theme.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('cleanRuvoDishName strips duplicate prefixes, mojibake, and noise', () {
    expect(
      cleanRuvoDishName(
        'Dolphin Kottu · Dolphin Kottu · Beef Dolphin Kotthu · Full · Single serving',
      ),
      'Beef Dolphin Kotthu (Full)',
    );
    expect(
      cleanRuvoDishName('Hoppers · Hoppers · Egg Hopper · Standard'),
      'Egg Hopper',
    );
    expect(
      cleanRuvoDishName('Kotthu Â· Chicken Â· Normal'),
      'Chicken Kotthu (Normal)',
    );
    expect(
      cleanRuvoDishName('Parotta and curry · 2 Parotta · Single serving'),
      '2 Parotta',
    );
  });
}
