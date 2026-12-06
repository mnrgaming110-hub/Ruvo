import 'ruvo_menu_photo.dart';

import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';

import 'ruvo_firebase.dart';
import 'ruvo_theme.dart';

class SavedComboItem {
  const SavedComboItem({
    required this.itemId,
    required this.name,
    required this.quantity,
    required this.lastPrice,
  });

  final int itemId;
  final String name;
  final int quantity;
  final int lastPrice;

  Map<String, dynamic> toJson() => {
    'id': itemId,
    'name': name,
    'quantity': quantity,
    'price': lastPrice,
  };

  static SavedComboItem? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final qty = raw['quantity'];
    if (id is! int || qty is! int || qty <= 0) return null;
    final price = raw['price'];
    return SavedComboItem(
      itemId: id,
      name: (raw['name'] ?? '').toString(),
      quantity: qty,
      lastPrice: price is int ? price : 0,
    );
  }
}

class SavedFoodCombo {
  const SavedFoodCombo({
    required this.id,
    required this.name,
    required this.items,
    this.driverId,
    this.driverName,
    this.sellerId,
    this.note = '',
    this.address,
    this.latitude,
    this.longitude,
  });

  final String id;
  final String name;
  final List<SavedComboItem> items;
  final int? driverId;
  final String? driverName;
  final int? sellerId;
  final String note;
  final String? address;
  final double? latitude;
  final double? longitude;

  String get foodSummary => items
      .map((it) => '${it.quantity}× ${cleanRuvoDishName(it.name)}')
      .join(' + ');

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'driver_id': driverId,
    'driver_name': driverName,
    'seller_id': sellerId,
    'note': note,
    'address': address,
    'latitude': latitude,
    'longitude': longitude,
    'items': [for (final it in items) it.toJson()],
  };

  static SavedFoodCombo? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id']?.toString();
    final name = raw['name']?.toString().trim();
    if (id == null || id.isEmpty || name == null || name.isEmpty) return null;
    final rawItems = raw['items'];
    if (rawItems is! List) return null;
    final parsedItems = [
      for (final entry in rawItems) ?SavedComboItem.fromJson(entry),
    ];
    if (parsedItems.isEmpty) return null;
    final lat = raw['latitude'];
    final lng = raw['longitude'];
    return SavedFoodCombo(
      id: id,
      name: name,
      items: parsedItems,
      driverId: raw['driver_id'] is int ? raw['driver_id'] as int : null,
      driverName: raw['driver_name'] is String
          ? raw['driver_name'] as String
          : null,
      sellerId: raw['seller_id'] is int ? raw['seller_id'] as int : null,
      note: (raw['note'] ?? '').toString().trim(),
      address: raw['address'] is String ? raw['address'] as String : null,
      latitude: lat is num ? lat.toDouble() : null,
      longitude: lng is num ? lng.toDouble() : null,
    );
  }
}

class SavedComboStore {
  static const _storage = FlutterSecureStorage();
  static final Map<String, List<SavedFoodCombo>> _memoryCache = {};

  static String _keyForToken(String token) {
    final uid = extractJwtUserId(token);
    return uid != null ? 'ruvo_saved_combos_v1_$uid' : 'ruvo_saved_combos_v1';
  }

  static Future<List<SavedFoodCombo>> load(String token) async {
    final key = _keyForToken(token);
    try {
      final raw = await _storage.read(key: key);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          final list = [
            for (final e in decoded) ?SavedFoodCombo.fromJson(e),
          ];
          _memoryCache[key] = list;
          return list;
        }
      }
    } catch (_) {
      // Fall back to in-memory cache in tests or restricted environments.
    }
    return List<SavedFoodCombo>.of(_memoryCache[key] ?? const []);
  }

  static Future<void> save(String token, List<SavedFoodCombo> combos) async {
    final key = _keyForToken(token);
    _memoryCache[key] = List<SavedFoodCombo>.of(combos);
    try {
      await _storage.write(
        key: key,
        value: jsonEncode([for (final c in combos) c.toJson()]),
      );
    } catch (_) {
      // Non-fatal in test environments.
    }
  }
}

String _defaultResolvePhoto(String path) => path;

/// Full-screen modal editor to create or edit a per-rider Saved Food Combination
/// with categorized menu pills, exact dish photos, and grouped portions.
class SavedComboEditorScreen extends StatefulWidget {
  const SavedComboEditorScreen({
    super.key,
    required this.menu,
    required this.drivers,
    this.resolvePhotoPath = _defaultResolvePhoto,
    this.initialDriverId,
    this.existing,
    this.defaultAddress,
    this.defaultLat,
    this.defaultLng,
  });

  final List<Map<String, dynamic>> menu;
  final List<Map<String, dynamic>> drivers;
  final String Function(String) resolvePhotoPath;
  final int? initialDriverId;
  final SavedFoodCombo? existing;
  final String? defaultAddress;
  final double? defaultLat;
  final double? defaultLng;

  @override
  State<SavedComboEditorScreen> createState() => _SavedComboEditorScreenState();
}

class _ComboDishPhoto extends StatelessWidget {
  const _ComboDishPhoto(this.photo, this.resolvePhotoPath);

  final String? photo;
  final String Function(String) resolvePhotoPath;

  @override
  Widget build(BuildContext context) {
    Widget placeholder() => const ColoredBox(
      color: RuvoColors.surfaceTint,
      child: Center(
        child: Icon(Icons.restaurant_rounded, size: 22, color: RuvoColors.muted),
      ),
    );
    Widget pic = placeholder();
    final raw = photo;
    if (raw != null && raw.startsWith('data:')) {
      try {
        pic = Image.memory(
          UriData.parse(raw).contentAsBytes(),
          fit: BoxFit.cover,
          cacheWidth: 160,
          errorBuilder: (_, _, _) => placeholder(),
        );
      } on FormatException {
        pic = placeholder();
      }
    } else if (raw != null && (raw.startsWith('/') || raw.startsWith('http'))) {
      pic = ruvoMenuPhoto(
        resolvePhotoPath(raw),
        fit: BoxFit.cover,
        cacheWidth: 160,
        errorBuilder: (_, _, _) => placeholder(),
      );
    }
    return SizedBox(
      width: 58,
      height: 58,
      child: ClipRRect(borderRadius: BorderRadius.circular(12), child: pic),
    );
  }
}

class _SavedComboEditorScreenState extends State<SavedComboEditorScreen> {
  final _form = GlobalKey<FormState>();
  late final _nameCtrl = TextEditingController(
    text: widget.existing?.name ?? '',
  );
  late final _noteCtrl = TextEditingController(
    text: widget.existing?.note ?? '1 parcel',
  );
  late final _addressCtrl = TextEditingController(
    text: widget.existing?.address ?? widget.defaultAddress ?? '',
  );
  late int? _driverId =
      widget.existing?.driverId ??
      widget.initialDriverId ??
      (widget.drivers.length == 1 ? widget.drivers.first['id'] as int? : null);
  late final Map<int, int> _quantities = {
    for (final it in widget.existing?.items ?? const <SavedComboItem>[])
      it.itemId: it.quantity,
  };
  String _search = '';
  String? _selectedCategory;

  @override
  void dispose() {
    _nameCtrl.dispose();
    _noteCtrl.dispose();
    _addressCtrl.dispose();
    super.dispose();
  }

  Map<String, dynamic>? get _selectedDriver {
    if (_driverId == null) return null;
    for (final d in widget.drivers) {
      if (d['id'] == _driverId) return d;
    }
    return null;
  }

  String _categoryOf(Map<String, dynamic> item) {
    final cat = item['category'];
    if (cat is String && cat.trim().isNotEmpty) return cat.trim();
    final name = (item['name'] ?? '').toString();
    final parts = name.split(' · ');
    if (parts.length == 3 && parts[0].trim().isNotEmpty) {
      return parts[0].trim();
    }
    return 'Other food';
  }

  String _portionOf(Map<String, dynamic> item) {
    final p = item['portion'];
    if (p is String && p.trim().isNotEmpty) return p.trim();
    final name = (item['name'] ?? '').toString();
    final parts = name.split(' · ');
    if (parts.length == 3 && parts[2].trim().isNotEmpty) {
      return parts[2].trim();
    }
    return 'Single serving';
  }

  String _baseDishTitle(Map<String, dynamic> item) {
    final cat = _categoryOf(item);
    final rawDish = item['dish'] is String && (item['dish'] as String).isNotEmpty
        ? item['dish'] as String
        : (item['name'] ?? '').toString();
    if (rawDish.contains(' · ')) {
      return cleanRuvoDishName(rawDish);
    }
    return cleanRuvoDishName('$cat · $rawDish · Single serving');
  }

  List<Map<String, dynamic>> get _driverMenu {
    final driver = _selectedDriver;
    final allowedSellers = driver != null
        ? (driver['seller_ids'] as List? ?? const []).toSet()
        : null;
    return [
      for (final item in widget.menu)
        if (allowedSellers == null || allowedSellers.contains(item['seller_id']))
          item,
    ];
  }

  List<String> get _categories {
    final set = <String>{for (final item in _driverMenu) _categoryOf(item)};
    return set.toList()..sort();
  }

  Map<(Object?, String, String), List<Map<String, dynamic>>> get _groupedVisible {
    final groups = <(Object?, String, String), List<Map<String, dynamic>>>{};
    for (final item in _driverMenu) {
      final cat = _categoryOf(item);
      if (_selectedCategory != null && cat != _selectedCategory) continue;
      final title = _baseDishTitle(item);
      if (_search.isNotEmpty &&
          !title.toLowerCase().contains(_search) &&
          !cat.toLowerCase().contains(_search) &&
          !(item['name'] ?? '').toString().toLowerCase().contains(_search)) {
        continue;
      }
      groups.putIfAbsent((item['seller_id'], cat, title), () => []).add(item);
    }
    return groups;
  }

  void _changeQty(Map<String, dynamic> item, int delta) {
    final id = item['id'] as int;
    final next = (_quantities[id] ?? 0) + delta;
    if (delta > 0 && _quantities.isNotEmpty) {
      final firstId = _quantities.keys.first;
      Map<String, dynamic>? firstItem;
      for (final m in widget.menu) {
        if (m['id'] == firstId) {
          firstItem = m;
          break;
        }
      }
      if (firstItem != null &&
          (firstItem['seller_id'] != item['seller_id'] ||
              firstItem['pickup_group'] != item['pickup_group'])) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Keep all dishes in one combo from the same rider.'),
          ),
        );
        return;
      }
      if (!_quantities.containsKey(id) && _quantities.length >= 20) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('A combo can have at most 20 dishes.')),
        );
        return;
      }
    }
    setState(() {
      if (next <= 0) {
        _quantities.remove(id);
      } else if (next <= 20) {
        _quantities[id] = next;
      }
    });
  }

  void _save() {
    if (!_form.currentState!.validate()) return;
    if (_quantities.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Select at least one dish for this combo.')),
      );
      return;
    }
    final chosenItems = <SavedComboItem>[];
    int? sellerId;
    for (final entry in _quantities.entries) {
      Map<String, dynamic>? match;
      for (final m in widget.menu) {
        if (m['id'] == entry.key) {
          match = m;
          break;
        }
      }
      if (match != null) {
        sellerId ??= match['seller_id'] is int
            ? match['seller_id'] as int
            : null;
        chosenItems.add(
          SavedComboItem(
            itemId: entry.key,
            name: (match['name'] ?? '').toString(),
            quantity: entry.value,
            lastPrice: match['price'] is int ? match['price'] as int : 0,
          ),
        );
      } else if (widget.existing != null) {
        for (final prev in widget.existing!.items) {
          if (prev.itemId == entry.key) {
            chosenItems.add(
              SavedComboItem(
                itemId: prev.itemId,
                name: prev.name,
                quantity: entry.value,
                lastPrice: prev.lastPrice,
              ),
            );
            break;
          }
        }
      }
    }
    if (chosenItems.isEmpty) return;

    int? resolvedDriverId = _driverId;
    String? resolvedDriverName = _selectedDriver?['name'] as String?;
    if (resolvedDriverId == null && sellerId != null) {
      for (final d in widget.drivers) {
        if ((d['seller_ids'] as List?)?.contains(sellerId) == true &&
            d['id'] is int) {
          resolvedDriverId = d['id'] as int;
          resolvedDriverName = d['name'] as String?;
          break;
        }
      }
    }

    final addr = _addressCtrl.text.trim();
    final combo = SavedFoodCombo(
      id:
          widget.existing?.id ??
          'combo_${DateTime.now().millisecondsSinceEpoch}',
      name: _nameCtrl.text.trim(),
      items: chosenItems,
      driverId: resolvedDriverId,
      driverName: resolvedDriverName ?? widget.existing?.driverName,
      sellerId: sellerId,
      note: _noteCtrl.text.trim(),
      address: addr.length >= 3 ? addr : null,
      latitude: addr == (widget.existing?.address ?? widget.defaultAddress)
          ? (widget.existing?.latitude ?? widget.defaultLat)
          : null,
      longitude: addr == (widget.existing?.address ?? widget.defaultAddress)
          ? (widget.existing?.longitude ?? widget.defaultLng)
          : null,
    );
    Navigator.of(context).pop(combo);
  }

  @override
  Widget build(BuildContext context) {
    final categories = _categories;
    if (_selectedCategory != null && !categories.contains(_selectedCategory)) {
      _selectedCategory = null;
    }
    final groups = _groupedVisible;
    final selectedCount = _quantities.values.fold<int>(0, (a, b) => a + b);
    final total = _quantities.entries.fold<int>(0, (sum, entry) {
      for (final m in widget.menu) {
        if (m['id'] == entry.key && m['price'] is int) {
          return sum + (m['price'] as int) * entry.value;
        }
      }
      return sum;
    });

    return Scaffold(
      backgroundColor: RuvoColors.background,
      appBar: AppBar(
        title: Text(
          widget.existing == null ? 'Create food combo' : 'Edit food combo',
        ),
      ),
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        child: SizedBox(
          height: 52,
          child: FilledButton.icon(
            onPressed: _save,
            icon: const Icon(Icons.favorite_rounded, size: 19),
            label: Text(
              selectedCount == 0
                  ? 'Save combo'
                  : 'Save combo · $selectedCount items · Rs. $total',
            ),
          ),
        ),
      ),
      body: Form(
        key: _form,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
          children: [
            if (widget.drivers.isNotEmpty) ...[
              const Text(
                'Rider menu',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: RuvoColors.muted,
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final d in widget.drivers)
                    ChoiceChip(
                      label: Text(d['name'] as String? ?? 'Rider'),
                      selected: _driverId == d['id'],
                      onSelected: (_) {
                        final nextId = d['id'] as int?;
                        if (nextId == _driverId) return;
                        setState(() {
                          _driverId = nextId;
                          _selectedCategory = null;
                          final allowed =
                              (d['seller_ids'] as List? ?? const []).toSet();
                          final allowedItemIds = {
                            for (final m in widget.menu)
                              if (allowed.contains(m['seller_id'])) m['id'],
                          };
                          _quantities.removeWhere(
                            (id, _) => !allowedItemIds.contains(id),
                          );
                        });
                      },
                    ),
                ],
              ),
              const SizedBox(height: 12),
            ],
            TextFormField(
              controller: _nameCtrl,
              maxLength: 50,
              decoration: const InputDecoration(
                labelText: 'Combo name',
                hintText: 'e.g. My Usual Dinner, Family Pack',
                prefixIcon: Icon(Icons.bookmark_outline_rounded),
              ),
              validator: (v) => (v?.trim().length ?? 0) < 2
                  ? 'Enter a short name for this combo.'
                  : null,
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _noteCtrl,
              maxLength: 160,
              decoration: const InputDecoration(
                labelText: 'Parcel / cooking note',
                hintText: 'e.g. 1 parcel, extra spicy, no onions',
                prefixIcon: Icon(Icons.edit_note_rounded),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _addressCtrl,
              maxLength: 300,
              decoration: const InputDecoration(
                labelText: 'Delivery address for 1-tap order (optional)',
                hintText: 'Uses your saved address if left blank',
                prefixIcon: Icon(Icons.location_on_outlined),
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search_rounded),
                labelText: 'Search dishes to add',
              ),
              onChanged: (v) =>
                  setState(() => _search = v.trim().toLowerCase()),
            ),
            if (categories.length > 1) ...[
              const SizedBox(height: 10),
              SizedBox(
                height: 38,
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final cat in <String?>[null, ...categories])
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: ChoiceChip(
                            label: Text(cat ?? 'All'),
                            selected: _selectedCategory == cat,
                            selectedColor: RuvoColors.orange,
                            labelStyle: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: _selectedCategory == cat
                                  ? Colors.white
                                  : RuvoColors.text,
                            ),
                            onSelected: (_) =>
                                setState(() => _selectedCategory = cat),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
            const SizedBox(height: 10),
            if (groups.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Text('No dishes found for this rider.'),
              )
            else
              for (final entry in groups.entries)
                Builder(
                  builder: (_) {
                    final title = entry.key.$3;
                    final cat = entry.key.$2;
                    final variants = entry.value;
                    String? photo;
                    for (final v in variants) {
                      final p = v['photo'];
                      if (p is String && p.isNotEmpty) {
                        photo = p;
                        break;
                      }
                    }
                    final hasSelected = variants.any(
                      (v) => (_quantities[v['id']] ?? 0) > 0,
                    );
                    return Card(
                      margin: const EdgeInsets.only(bottom: 10),
                      color: hasSelected
                          ? RuvoColors.orangeSoft
                          : RuvoColors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                        side: BorderSide(
                          color: hasSelected
                              ? RuvoColors.orangeBorder
                              : RuvoColors.cardBorder,
                        ),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                _ComboDishPhoto(photo, widget.resolvePhotoPath),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        title,
                                        style: const TextStyle(
                                          fontSize: 15,
                                          fontWeight: FontWeight.w800,
                                          color: RuvoColors.text,
                                        ),
                                      ),
                                      Text(
                                        cat,
                                        style: const TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                          color: RuvoColors.muted,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            for (final item in variants)
                              Builder(
                                builder: (_) {
                                  final id = item['id'] as int;
                                  final qty = _quantities[id] ?? 0;
                                  final available = item['available'] == true;
                                  final portion = _portionOf(item);
                                  final showPortion =
                                      portion.toLowerCase() != 'single serving';
                                  return Container(
                                    margin: const EdgeInsets.only(top: 4),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 4,
                                    ),
                                    decoration: BoxDecoration(
                                      color: qty > 0
                                          ? RuvoColors.white
                                          : RuvoColors.surfaceTint,
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(
                                        color: qty > 0
                                            ? RuvoColors.orangeBorder
                                            : RuvoColors.cardBorder,
                                      ),
                                    ),
                                    child: Row(
                                      children: [
                                        if (showPortion) ...[
                                          Text(
                                            portion,
                                            style: const TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w700,
                                              color: RuvoColors.text,
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                        ],
                                        Expanded(
                                          child: Text(
                                            available
                                                ? 'Rs. ${item['price']}'
                                                : 'Rs. ${item['price']} · Sold out',
                                            style: TextStyle(
                                              fontSize: 13,
                                              fontWeight: FontWeight.w800,
                                              color: available
                                                  ? RuvoColors.orangeDark
                                                  : RuvoColors.muted,
                                            ),
                                          ),
                                        ),
                                        if (qty > 0) ...[
                                          IconButton(
                                            tooltip: 'Decrease',
                                            visualDensity:
                                                VisualDensity.compact,
                                            onPressed: () =>
                                                _changeQty(item, -1),
                                            icon: const Icon(
                                              Icons.remove_circle_outline,
                                              size: 20,
                                            ),
                                          ),
                                          Text(
                                            '$qty',
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w800,
                                            ),
                                          ),
                                        ],
                                        IconButton(
                                          tooltip: item['available'] == false
                                              ? 'Sold out'
                                              : 'Add to combo',
                                          visualDensity: VisualDensity.compact,
                                          color: item['available'] == false
                                              ? RuvoColors.muted
                                              : RuvoColors.orange,
                                          onPressed: item['available'] == false
                                              ? null
                                              : () => _changeQty(item, 1),
                                          icon: const Icon(
                                            Icons.add_circle_rounded,
                                            size: 22,
                                          ),
                                        ),
                                      ],
                                    ),
                                  );
                                },
                              ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
          ],
        ),
      ),
    );
  }
}
