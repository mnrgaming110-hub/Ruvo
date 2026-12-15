import 'package:material_ui/material_ui.dart';

/// RUVO Brand Design System — Style A (Photo-Grid + Stories), Plus Jakarta Sans & RUVO Orange.
class RuvoColors {
  static const orange = Color(0xFFFF6900);
  static const orangeDark = Color(0xFFE55300);
  static const orangeSoft = Color(0xFFFFF3E8);
  static const orangeBorder = Color(0xFFFFD8BA);
  static const green = Color(0xFF159B60);
  static const greenSoft = Color(0xFFE7F7EF);
  static const background = Color(0xFFF8F6F3);
  static const surfaceTint = Color(0xFFF5F1EC);
  static const cardBorder = Color(0xFFEAE2D9);
  static const darkDock = Color(0xFF141417);
  static const text = Color(0xFF141417);
  static const muted = Color(0xFF746C63);
  static const white = Colors.white;
}

const String ruvoFontFamily = 'Plus Jakarta Sans';

const _bareDishModifiers = {
  'veg',
  'vegetable',
  'egg',
  'chicken',
  'beef',
  'fish',
  'prawn',
  'prawns',
  'squid',
  'seafood',
  'mix',
  'mixed',
  'cheese',
  'mutton',
  'pork',
  'plain',
  'milk',
  'special',
};

String _stripDishIndex(String text) =>
    text.replaceFirst(RegExp(r'^\d{1,3}\s*[\.\)]\s+'), '').trim();

/// Formats stored menu names like `"Parotta and curry · 2 Parotta · Single serving"`,
/// `"Kotthu · Chicken · Normal"`, `"Dolphin Kottu · Dolphin Kottu · Beef · Full"`,
/// or `"Pittu · 11. Pittu · Single serving"` into clean, unmistakable dish names:
/// `"2 Parotta"`, `"Chicken Kotthu (Normal)"`, `"Beef Dolphin Kottu (Full)"`, `"Pittu"`.
String cleanRuvoDishName(Object? rawName) {
  final raw = (rawName ?? '').toString().trim();
  if (raw.isEmpty) return '';
  final normalized = raw.replaceAll('Â·', '·');
  final rawParts = normalized
      .split(RegExp(r'\s*·\s*'))
      .map((p) => p.trim())
      .where((p) => p.isNotEmpty)
      .toList();
  // Deduplicate consecutive identical segments (e.g. "Hoppers · Hoppers · Egg Hopper")
  final parts = <String>[];
  for (final p in rawParts) {
    if (parts.isEmpty || parts.last.toLowerCase() != p.toLowerCase()) {
      parts.add(p);
    }
  }
  const genericPortions = {'single serving', 'single', 'standard'};
  while (parts.length > 1 && genericPortions.contains(parts.last.toLowerCase())) {
    parts.removeLast();
  }
  if (parts.length >= 3) {
    final category = parts.first;
    final portion = parts.last;
    var dish = _stripDishIndex(parts.sublist(1, parts.length - 1).join(' '));
    if (_bareDishModifiers.contains(dish.toLowerCase()) &&
        category.toLowerCase() != 'other food' &&
        category.toLowerCase() != 'bundy packs') {
      dish = '$dish $category';
    }
    return '$dish ($portion)';
  }
  if (parts.length == 2) {
    final first = _stripDishIndex(parts[0]);
    final second = _stripDishIndex(parts[1]);
    final lower = second.toLowerCase();
    if (const {
      'normal',
      'full',
      'half',
      'large',
      'regular',
      'small',
      'family',
      'per person',
      'per piece',
      'combo',
    }.contains(lower)) {
      return '$first ($second)';
    }
    if (_bareDishModifiers.contains(lower) &&
        first.toLowerCase() != 'other food') {
      return '$second $first';
    }
    return second;
  }
  return _stripDishIndex(parts.isNotEmpty ? parts.first : raw);
}

ThemeData buildRuvoTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: RuvoColors.orange,
    primary: RuvoColors.orange,
    onPrimary: Colors.white,
    secondary: RuvoColors.orangeDark,
    surface: RuvoColors.white,
  );
  return ThemeData(
    useMaterial3: true,
    fontFamily: ruvoFontFamily,
    scaffoldBackgroundColor: RuvoColors.background,
    colorScheme: scheme,
    textTheme: const TextTheme(
      headlineLarge: TextStyle(
        fontFamily: ruvoFontFamily,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.6,
        color: RuvoColors.text,
      ),
      headlineMedium: TextStyle(
        fontFamily: ruvoFontFamily,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.4,
        color: RuvoColors.text,
      ),
      headlineSmall: TextStyle(
        fontFamily: ruvoFontFamily,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.3,
        color: RuvoColors.text,
      ),
      titleLarge: TextStyle(
        fontFamily: ruvoFontFamily,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.2,
        color: RuvoColors.text,
      ),
      titleMedium: TextStyle(
        fontFamily: ruvoFontFamily,
        fontWeight: FontWeight.w700,
        color: RuvoColors.text,
      ),
      bodyLarge: TextStyle(
        fontFamily: ruvoFontFamily,
        fontWeight: FontWeight.w500,
        color: RuvoColors.text,
      ),
      bodyMedium: TextStyle(
        fontFamily: ruvoFontFamily,
        fontWeight: FontWeight.w400,
        color: RuvoColors.text,
      ),
      bodySmall: TextStyle(
        fontFamily: ruvoFontFamily,
        fontWeight: FontWeight.w500,
        color: RuvoColors.muted,
      ),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: RuvoColors.white,
      foregroundColor: RuvoColors.text,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0.5,
      centerTitle: false,
      titleTextStyle: TextStyle(
        fontFamily: ruvoFontFamily,
        color: RuvoColors.text,
        fontSize: 20,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.3,
      ),
    ),
    cardTheme: CardThemeData(
      color: RuvoColors.white,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: const BorderSide(color: RuvoColors.cardBorder),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: RuvoColors.orange,
        foregroundColor: Colors.white,
        minimumSize: const Size(0, 48),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
        ),
        textStyle: const TextStyle(
          fontFamily: ruvoFontFamily,
          fontSize: 15,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.1,
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: RuvoColors.orangeDark,
        side: const BorderSide(color: RuvoColors.orangeBorder, width: 1.3),
        minimumSize: const Size(0, 44),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
        ),
        textStyle: const TextStyle(
          fontFamily: ruvoFontFamily,
          fontSize: 14,
          fontWeight: FontWeight.w700,
        ),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: RuvoColors.white,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      labelStyle: const TextStyle(
        fontFamily: ruvoFontFamily,
        fontSize: 14,
        height: 1.35,
        color: RuvoColors.muted,
        fontWeight: FontWeight.w500,
      ),
      floatingLabelStyle: const TextStyle(
        fontFamily: ruvoFontFamily,
        fontSize: 13,
        height: 1.25,
        color: RuvoColors.orangeDark,
        fontWeight: FontWeight.w700,
      ),
      hintStyle: const TextStyle(
        fontFamily: ruvoFontFamily,
        fontSize: 14,
        height: 1.35,
        color: RuvoColors.muted,
        fontWeight: FontWeight.w500,
      ),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: const BorderSide(color: RuvoColors.cardBorder),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: const BorderSide(color: RuvoColors.cardBorder),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: const BorderSide(color: RuvoColors.orange, width: 1.8),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: const BorderSide(color: Colors.redAccent),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: RuvoColors.white,
      selectedColor: RuvoColors.orange,
      secondarySelectedColor: RuvoColors.orange,
      labelStyle: const TextStyle(
        fontFamily: ruvoFontFamily,
        color: RuvoColors.text,
        fontWeight: FontWeight.w600,
      ),
      secondaryLabelStyle: const TextStyle(
        fontFamily: ruvoFontFamily,
        color: Colors.white,
        fontWeight: FontWeight.w700,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: const BorderSide(color: RuvoColors.cardBorder),
      ),
    ),
  );
}

/// Compact 4-step visual delivery progress bar for active orders.
class RuvoOrderStepper extends StatelessWidget {
  const RuvoOrderStepper({super.key, required this.status});

  final String status;

  static const _steps = ['Placed', 'Preparing', 'On the way', 'Delivered'];

  int get _activeIndex => switch (status) {
    'pending' => 0,
    'accepted' || 'ready' => 1,
    'picked_up' || 'on_the_way' => 2,
    'delivered' => 3,
    _ => -1,
  };

  @override
  Widget build(BuildContext context) {
    final active = _activeIndex;
    if (active < 0) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          for (var i = 0; i < _steps.length; i++) ...[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Container(
                    height: 6,
                    decoration: BoxDecoration(
                      color: i <= active
                          ? RuvoColors.orange
                          : RuvoColors.cardBorder,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    _steps[i],
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: ruvoFontFamily,
                      fontSize: 11,
                      fontWeight: i <= active
                          ? FontWeight.w700
                          : FontWeight.w500,
                      color: i <= active
                          ? RuvoColors.orangeDark
                          : RuvoColors.muted,
                    ),
                  ),
                ],
              ),
            ),
            if (i < _steps.length - 1) const SizedBox(width: 6),
          ],
        ],
      ),
    );
  }
}
