import 'ruvo_menu_photo.dart';

import 'dart:async';
import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'dart:math';

import 'package:material_ui/material_ui.dart';

import 'marketplace_device.dart';
import 'ruvo_firebase.dart';
import 'ruvo_ring.dart';
import 'ruvo_theme.dart';
import 'driver_marketplace.dart';
import 'saved_combos.dart';

typedef FoodRequest = Future<Map<String, dynamic>> Function(
  String path, {
  Map<String, Object?>? body,
  String? token,
});

typedef FoodLocation = Future<Map<String, Object?>> Function();
typedef FoodMapPicker = Future<Map<String, Object?>?> Function(
  BuildContext context,
  double? latitude,
  double? longitude,
);
typedef FoodPhotoPicker = Future<String?> Function();

String _price(Object? value) {
  final display = value.toString().replaceAllMapped(
    RegExp(r'\B(?=(\d{3})+(?!\d))'),
    (_) => ',',
  );
  return 'Rs. $display';
}

List<Map<String, dynamic>> _rows(Object? value) =>
    (value as List<dynamic>).cast<Map<String, dynamic>>();

void _notice(BuildContext context, String message) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(behavior: SnackBarBehavior.floating, duration: const Duration(seconds: 2), content: Text(message)));
}

class _DishPhoto extends StatelessWidget {
  const _DishPhoto(this.photo, {this.size = 96});

  final String? photo;
  final double size;

  @override
  Widget build(BuildContext context) {
    Widget placeholder() => ColoredBox(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: const Center(child: Icon(Icons.restaurant)),
    );
    Widget picture = placeholder();
    if (photo case final String data when data.startsWith('data:')) {
      try {
        picture = Image.memory(
          UriData.parse(data).contentAsBytes(),
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) => placeholder(),
        );
      } on FormatException {
        picture = placeholder();
      }
    } else if (photo case final String url when url.startsWith('http')) {
      picture = ruvoMenuPhoto(
        url,
        fit: BoxFit.cover,
        cacheWidth: 220,
        errorBuilder: (_, _, _) => placeholder(),
      );
    }
    return SizedBox(
      width: size,
      height: size,
      child: ClipRRect(borderRadius: BorderRadius.circular(12), child: picture),
    );
  }
}

String? _photoUrl(Map<String, dynamic> item, String Function(String) resolve) {
  final photo = item['photo'];
  if (photo is! String || photo.isEmpty) return null;
  if (photo.startsWith('/') || photo.startsWith('https://')) {
    return resolve(photo);
  }
  return photo;
}

String _unchangedPhotoPath(String path) => path;

/// Normalizes Sri Lankan food spelling variants ('kottu'/'kotthu'/'kothu',
/// 'roti'/'rotti', 'parota'/'parotta'/'paratha') for case-insensitive search.
String normalizeRuvoMenuSearch(String input) {
  var s = input.toLowerCase().trim().replaceAll(RegExp(r'\s+'), ' ');
  if (s.isEmpty) return '';
  s = s
      .replaceAll(RegExp(r'\bkot+h*u\b'), 'kottu')
      .replaceAll(RegExp(r'\bkot+h$'), 'kott')
      .replaceAll(RegExp(r'\brot+i\b'), 'roti')
      .replaceAll(RegExp(r'\brot+$'), 'rot')
      .replaceAll(RegExp(r'\bp[ao]r[ao]t+h?a\b'), 'parota');
  return s;
}

typedef _DinnerDetails = ({String category, String dish, String portion});

_DinnerDetails? _dinnerDetails(Map<String, dynamic> item) {
  if (item['preview_dinner'] != true) return null;
  if (item case {
    'category': final String category,
    'dish': final String dish,
    'portion': final String portion,
  }) {
    return (category: category, dish: dish, portion: portion);
  }
  final name = item['name'] as String;
  final parts = name.split(' · ');
  if (parts.length != 3) return null;
  return (category: parts[0], dish: parts[1], portion: parts[2]);
}

class _MenuDish {
  _MenuDish(Map<String, dynamic> first, {this.dinner}) : variants = [first];

  final _DinnerDetails? dinner;
  final List<Map<String, dynamic>> variants;
  String get name => dinner != null
      ? cleanRuvoDishName('${dinner!.category} · ${dinner!.dish} · Single serving')
      : cleanRuvoDishName(variants.first['name']);
  int get sold => variants.fold(
    0,
    (total, item) => total + (item['sold'] as num? ?? 0).round(),
  );

  bool matches(String query) {
    final trimmed = query.trim().toLowerCase();
    if (trimmed.isEmpty) return true;
    final rawHaystack = [
      name,
      dinner?.category ?? '',
      for (final item in variants) (item['name'] as String? ?? ''),
    ].join(' ').toLowerCase();
    if (rawHaystack.contains(trimmed)) return true;
    final normQuery = normalizeRuvoMenuSearch(trimmed);
    if (normQuery.isEmpty) return true;
    final normHaystack = normalizeRuvoMenuSearch(rawHaystack);
    if (normHaystack.contains(normQuery)) return true;
    final tokens = normQuery.split(' ').where((t) => t.isNotEmpty);
    return tokens.every(normHaystack.contains);
  }
}

class FoodBuyerScreen extends StatefulWidget {
  const FoodBuyerScreen({
    super.key,
    required this.token,
    this.customerName,
    this.customerPhone,
    this.customerEmail,
    this.deliveryStorageKey,
    required this.request,
    required this.locate,
    this.pickLocation,
    required this.resolvePhotoPath,
    this.onSignOut,
    this.onSignInRequested,
    this.lockedDriverId,
    this.initialDriverId,
  });

  final String? customerName;
  final String? customerPhone;
  final String? customerEmail;
  final String? deliveryStorageKey;

  final String token;
  final FoodRequest request;
  final FoodLocation locate;
  final FoodMapPicker? pickLocation;
  final String Function(String) resolvePhotoPath;
  final VoidCallback? onSignOut;
  final VoidCallback? onSignInRequested;
  final int? lockedDriverId;
  final int? initialDriverId;

  static final Map<int, int> _handoffGuestCart = {};
  static int? _handoffGuestDriverId;

  @override
  State<FoodBuyerScreen> createState() => _FoodBuyerScreenState();
}

class _FoodBuyerScreenState extends State<FoodBuyerScreen>
    with WidgetsBindingObserver {
  final _quantities = <int, int>{};
  List<Map<String, dynamic>> _menu = [];
  List<Map<String, dynamic>> _drivers = [];
  int? _driverId;

  Set<Object?>? get _selectedSellerIds {
    if (_driverId == null) return null;
    for (final driver in _drivers) {
      if (driver['id'] == _driverId) {
        return (driver['seller_ids'] as List).toSet();
      }
    }
    return {};
  }

  void _selectDriver(int? id) {
    int removedCount = 0;
    setState(() {
      _driverId = id;
      _category = null;
      final sellerIds = _selectedSellerIds;
      if (sellerIds != null) {
        final visibleIds = {
          for (final item in _menu)
            if (sellerIds.contains(item['seller_id'])) item['id'],
        };
        final before = _quantities.length;
        _quantities.removeWhere((id, _) => !visibleIds.contains(id));
        removedCount = before - _quantities.length;
      }
    });
    if (removedCount > 0 && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(behavior: SnackBarBehavior.floating, duration: const Duration(seconds: 2), content: Text(
            'Cleared $removedCount cart item${removedCount == 1 ? '' : 's'} from previous rider.',
          ),
        ),
      );
    }
  }

  String _search = '';
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  bool _searchFocused = false;
  String? _category;
  bool _loading = true;
  bool _failed = false;
  bool _bestSellers = false;
  bool _showingCombos = false;
  int _bottomTab = 0; // 0 = Menu, 1 = Combos, 2 = Orders, 3 = Me
  bool _visitedOrdersTab = true;
  bool _fetching = false;
  bool _checkoutOpen = false;
  String? _orderingComboId;
  final Map<String, String> _pendingComboRequestKeys = {};
  List<SavedFoodCombo> _combos = [];
  Timer? _menuPoll;
  StreamSubscription<Map<int, Map<String, dynamic>>>? _liveRidersSub;
  Map<int, Map<String, dynamic>> _liveRiderOverrides = const {};
  final Map<int, Object?> _liveRiderUpdatedMarkers = {};
  bool _hasInitialLiveRiders = false;

  DateTime? _parseLiveDateTime(Object? raw) {
    if (raw is DateTime) return raw.toUtc();
    if (raw is String && raw.isNotEmpty) return DateTime.tryParse(raw)?.toUtc();
    try {
      final dynamic dyn = raw;
      final dt = dyn?.toDate();
      if (dt is DateTime) return dt.toUtc();
    } catch (_) {}
    return null;
  }

  String _resolveEffectiveLiveStatus(
    Map<String, dynamic> live, {
    String? backendStatus,
    String? orderCutoffAt,
    String? backendUpdatedAt,
  }) {
    final nowUtc = DateTime.now().toUtc();
    final cutoffUtc = _parseLiveDateTime(orderCutoffAt);
    if (cutoffUtc != null && !cutoffUtc.isAfter(nowUtc)) {
      return 'unavailable';
    }
    final liveUpdatedUtc = _parseLiveDateTime(live['updated_at']);
    final backendUpdatedUtc = _parseLiveDateTime(backendUpdatedAt);
    if (backendStatus != null &&
        liveUpdatedUtc != null &&
        backendUpdatedUtc != null &&
        liveUpdatedUtc.isBefore(backendUpdatedUtc)) {
      return backendStatus;
    }
    var status = (live['status'] as String?) ?? backendStatus ?? 'available';
    if (status == 'break_time' || status == 'unavailable') {
      final returnUtc = _parseLiveDateTime(live['return_at']);
      if (returnUtc != null && !returnUtc.isAfter(nowUtc)) {
        status = 'available';
      }
    }
    return status;
  }

  List<Map<String, dynamic>> _mergeLiveRiders(
    List<Map<String, dynamic>> base,
  ) {
    if (_liveRiderOverrides.isEmpty) return base;
    return [
      for (final driver in base)
        if (_liveRiderOverrides[driver['id']] case final live?)
          {
            ...driver,
            'availability': _resolveEffectiveLiveStatus(
              live,
              backendStatus: driver['availability'] as String?,
              orderCutoffAt: driver['order_cutoff_at'] as String?,
              backendUpdatedAt: driver['availability_updated_at'] as String?,
            ),
          }
        else
          driver,
    ];
  }

  bool get _isGuest => widget.token.trim().isEmpty;
  int? get _lockedGuestDriverId => _isGuest ? widget.lockedDriverId : null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _searchFocusNode.addListener(_onSearchFocusChanged);
    final webQueryDriverId = kIsWeb
        ? int.tryParse(
            Uri.base.queryParameters['driver_id'] ??
                Uri.base.queryParameters['rider'] ??
                '',
          )
        : null;
    if (_lockedGuestDriverId case final lockedId?) {
      _driverId = lockedId;
    } else if (!_isGuest) {
      if (FoodBuyerScreen._handoffGuestCart.isNotEmpty) {
        _quantities.addAll(FoodBuyerScreen._handoffGuestCart);
        FoodBuyerScreen._handoffGuestCart.clear();
      }
      _driverId =
          FoodBuyerScreen._handoffGuestDriverId ??
          widget.initialDriverId ??
          webQueryDriverId;
      FoodBuyerScreen._handoffGuestDriverId = null;
    } else if ((widget.initialDriverId ?? webQueryDriverId) case final initId?) {
      _driverId = initId;
    }
    _load();
    if (!_isGuest) {
      unawaited(_loadCombos());
      unawaited(
        RuvoFirebase.registerSession(
          role: 'customer',
          authToken: widget.token,
          request: widget.request,
        ),
      );
    }
    _liveRidersSub = RuvoFirebase.streamLiveRiders().listen((liveMap) {
      if (!mounted) return;
      var shouldReloadMenu = false;
      final knownDriverIds = {for (final d in _drivers) d['id']};
      for (final entry in liveMap.entries) {
        final marker = entry.value['updated_at'];
        final prev = _liveRiderUpdatedMarkers[entry.key];
        final prevMap = _liveRiderOverrides[entry.key];
        if (_hasInitialLiveRiders &&
            (!knownDriverIds.contains(entry.key) || prev != marker)) {
          shouldReloadMenu = true;
          // Notify customer immediately if they are viewing this specific rider
          if (_driverId == entry.key) {
            final riderName =
                (entry.value['name'] as String?) ??
                (_selectedDriver?['name'] as String?) ??
                'Your rider';
            final newStatus = entry.value['status'] as String?;
            final oldStatus = prevMap?['status'] as String?;
            if (newStatus != null && newStatus != oldStatus) {
              final (_, label) = _riderStatusBadge(newStatus);
              unawaited(
                RuvoFirebase.showLocalAlert(
                  id: 70000 + entry.key,
                  title: '$riderName is now $label',
                  body: newStatus == 'available'
                      ? 'Menu is open — you can order now.'
                      : 'Ordering is paused while $riderName is $label.',
                ),
              );
            } else if (prev != null && marker != null && prev != marker) {
              unawaited(
                RuvoFirebase.showLocalAlert(
                  id: 71000 + entry.key,
                  title: '$riderName updated their menu',
                  body: 'Fresh dishes & stock updated live.',
                ),
              );
            }
          }
        }
        _liveRiderUpdatedMarkers[entry.key] = marker;
      }
      _hasInitialLiveRiders = true;
      _liveRiderOverrides = liveMap;
      if (_drivers.isNotEmpty) {
        setState(() {
          _drivers = _mergeLiveRiders(_drivers);
        });
      }
      if (shouldReloadMenu && _menuVisible) {
        unawaited(_load(silent: true));
      }
    });
    int menuPollTick = 0;
    _menuPoll = Timer.periodic(const Duration(seconds: 15), (_) {
      menuPollTick++;
      if (RuvoFirebase.canUseFirestore && menuPollTick % 4 != 0) return;
      if (_menuVisible && _bottomTab <= 1) unawaited(_load(silent: true));
    });
  }

  bool get _menuVisible {
    final state = WidgetsBinding.instance.lifecycleState;
    return state != AppLifecycleState.hidden &&
        state != AppLifecycleState.paused &&
        state != AppLifecycleState.detached &&
        ModalRoute.of(context)?.isCurrent == true;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _menuVisible) {
      unawaited(_load(silent: true));
    }
  }

  void _onSearchFocusChanged() {
    final hasFocus = _searchFocusNode.hasFocus;
    if (_searchFocused != hasFocus && mounted) {
      setState(() => _searchFocused = hasFocus);
    }
  }

  void _clearSearch() {
    _searchController.clear();
    if (_search.isNotEmpty) {
      setState(() => _search = '');
    }
  }

  @override
  void dispose() {
    if (_isGuest && (_quantities.isNotEmpty || _driverId != null)) {
      FoodBuyerScreen._handoffGuestCart
        ..clear()
        ..addAll(_quantities);
      FoodBuyerScreen._handoffGuestDriverId = _driverId;
    }
    WidgetsBinding.instance.removeObserver(this);
    _searchFocusNode
      ..removeListener(_onSearchFocusChanged)
      ..dispose();
    _searchController.dispose();
    _menuPoll?.cancel();
    unawaited(_liveRidersSub?.cancel());
    super.dispose();
  }

  Future<void> _load({bool silent = false}) async {
    if (_fetching) return;
    _fetching = true;
    if (!silent) {
      setState(() {
        _loading = true;
        _failed = false;
      });
    }
    try {
      final response = await widget.request(
        '/api/food/menu',
        token: _isGuest ? null : widget.token,
      );
      final items = _rows(response['items']);
      if (!mounted) return;
      final drivers = _mergeLiveRiders(
        _rows(response['drivers'] ?? [])
            .where(
              (d) => !(d['name']?.toString().trim().toLowerCase().startsWith('qa ') ?? false),
            )
            .toList(),
      );
      const equality = DeepCollectionEquality();
      if (silent &&
          !_failed &&
          equality.equals(items, _menu) &&
          equality.equals(drivers, _drivers)) {
        return;
      }
      final available = items
          .where((item) => item['available'] == true)
          .map((item) => item['id'])
          .toSet();
      final removedItems = _quantities.keys.any(
        (id) => !available.contains(id),
      );
      setState(() {
        _menu = items;
        _drivers = drivers;
        if (_lockedGuestDriverId case final lockedId?) {
          _driverId = lockedId;
        }
        if (_driverId != null) {
          final sellerIds = _selectedSellerIds!;
          final allowed = {
            for (final item in items)
              if (sellerIds.contains(item['seller_id'])) item['id'],
          };
          _quantities.removeWhere((id, _) => !allowed.contains(id));
        }
        _failed = false;
        _quantities.removeWhere((id, _) => !available.contains(id));
        if (_category != null &&
            _category != '__offers__' &&
            !items.any((item) => _dinnerDetails(item)?.category == _category)) {
          _category = null;
        }
        if (_category == '__offers__' && !items.any(_itemHasLiveOffer)) {
          _category = null;
        }
      });
      if (removedItems && _menuVisible) {
        _notice(context, 'Unavailable items were removed from your cart.');
      }
    } catch (_) {
      if (mounted && !silent) setState(() => _failed = true);
    } finally {
      _fetching = false;
      if (mounted && !silent) setState(() => _loading = false);
    }
  }

  bool _isDriverAvailable(Map<String, dynamic> driver) {
    final status = driver['availability'];
    return status == null || status == 'available';
  }

  Map<String, dynamic>? get _selectedDriver {
    if (_driverId == null) return null;
    for (final driver in _drivers) {
      if (driver['id'] == _driverId) return driver;
    }
    return null;
  }

  String _unavailableDriverMessage(Map<String, dynamic> driver) {
    final name = driver['name'] as String? ?? 'This rider';
    final (_, statusText) = _riderStatusBadge(driver['availability']);
    return '$name is currently $statusText and cannot accept orders.';
  }

  String? _blockedReasonForSeller(Object? sellerId) {
    final chosen = _selectedDriver;
    if (chosen != null) {
      return _isDriverAvailable(chosen)
          ? null
          : _unavailableDriverMessage(chosen);
    }
    if (sellerId != null && _drivers.isNotEmpty) {
      final assigned = [
        for (final driver in _drivers)
          if ((driver['seller_ids'] as List?)?.contains(sellerId) == true)
            driver,
      ];
      if (assigned.isNotEmpty && !assigned.any(_isDriverAvailable)) {
        return 'All riders for this kitchen are currently unavailable.';
      }
    }
    return null;
  }

  void _changeQuantity(int id, int change) {
    final next = (_quantities[id] ?? 0) + change;
    if (change > 0) {
      final dish = _menu.firstWhereOrNull((item) => item['id'] == id);
      if (dish == null) {
        _notice(context, 'This dish is no longer available.');
        return;
      }
      final blocked = _blockedReasonForSeller(dish['seller_id']);
      if (blocked != null) {
        _notice(context, blocked);
        return;
      }
    }
    if (change > 0 &&
        !_quantities.containsKey(id) &&
        _quantities.length == 20) {
      _notice(context, 'Add up to 20 different dishes per order.');
      return;
    }
    if (next > 20) {
      _notice(context, 'You can order up to 20 of each dish.');
      return;
    }
    if (change > 0 && _quantities.isNotEmpty) {
      final dish = _menu.firstWhereOrNull((item) => item['id'] == id);
      final cartSeller = _menu.firstWhereOrNull(
        (item) => item['id'] == _quantities.keys.first,
      );
      if (dish == null) {
        _notice(context, 'This dish is no longer available.');
        return;
      }
      if (cartSeller != null) {
        if (dish['seller_id'] != cartSeller['seller_id']) {
          _notice(
            context,
            'Order from one seller at a time. Remove the other dishes first.',
          );
          return;
        }
        if (dish['pickup_group'] != cartSeller['pickup_group']) {
          _notice(context, 'Order from one pickup location at a time.');
          return;
        }
      }
    }
    setState(() {
      if (next <= 0) {
        _quantities.remove(id);
      } else {
        _quantities[id] = next;
      }
    });
  }

  Future<void> _checkout() async {
    if (_checkoutOpen) return;
    _checkoutOpen = true;
    try {
      await _openCheckout();
    } finally {
      _checkoutOpen = false;
    }
  }

  Future<void> _openCheckout() async {
    Map<String, dynamic>? savedDelivery;
    final key = widget.deliveryStorageKey;
    if (key != null) {
      try {
        final saved = await const FlutterSecureStorage().read(key: key);
        if (saved != null) {
          final decoded = jsonDecode(saved);
          if (decoded is Map<String, dynamic>) savedDelivery = decoded;
        }
      } on Exception {
        // Checkout remains available if local storage cannot be read.
      }
    }
    if (!mounted || !_menuVisible || _quantities.isEmpty) return;
    final driverId = _driverId;
    final items = _menu
        .where((item) => _quantities.containsKey(item['id']))
        .toList();
    if (items.isEmpty) return;
    final blocked = _blockedReasonForSeller(items.first['seller_id']);
    if (blocked != null) {
      _notice(context, blocked);
      return;
    }
    final chosenDriver = _selectedDriver;
    final sellerId = items.first['seller_id'];
    final sellerDriverIds = [
      for (final d in _drivers)
        if ((d['seller_ids'] as List?)?.contains(sellerId) == true &&
            d['id'] is int)
          d['id'] as int,
    ];
    final quantities = Map<int, int>.of(_quantities);
    if (_isGuest) {
      widget.onSignInRequested?.call();
      return;
    }
    final ordered = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => _FoodCheckout(
          request: widget.request,
          token: widget.token,
          locate: widget.locate,
          pickLocation: widget.pickLocation,
          items: items,
          allMenuItems: _menu,
          resolvePhotoPath: widget.resolvePhotoPath,
          quantities: quantities,
          driverId: driverId,
          deliveryFee: (chosenDriver?['delivery_fee'] as int?) ?? 250,
          driverName: chosenDriver?['name'] as String?,
          initialDriverStatus: chosenDriver?['availability'] as String?,
          driverOrderCutoffAt: chosenDriver?['order_cutoff_at'] as String?,
          driverAvailabilityUpdatedAt:
              chosenDriver?['availability_updated_at'] as String?,
          sellerDriverIds: sellerDriverIds,
          sellerDriversMeta: {
            for (final d in _drivers)
              if (d['id'] is int) d['id'] as int: d,
          },
          savedDelivery: savedDelivery,
          deliveryStorageKey: key,
          onSaveCombo: _saveComboToStore,
        ),
      ),
    );
    quantities.removeWhere((_, quantity) => quantity <= 0);
    if (!mounted) return;
    if (ordered != true) {
      final liveIds = {for (final item in _menu) item['id']};
      quantities.removeWhere((id, _) => !liveIds.contains(id));
      setState(() {
        _quantities
          ..clear()
          ..addAll(quantities);
      });
      return;
    }
    setState(_quantities.clear);
    await _load();
    if (mounted) _showOrders();
  }

  final GlobalKey<_OrderListState> _orderListKey = GlobalKey<_OrderListState>();

  void _showOrders() {
    setState(() {
      _visitedOrdersTab = true;
      _bottomTab = 2;
      _showingCombos = false;
    });
    _orderListKey.currentState?._refresh();
  }

  String _canonicalGroupToken(String raw) {
    final cleaned = raw.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    return cleaned
        .replaceAll(RegExp(r'\bkotht?hu\b|\bkottu\b'), 'kotthu')
        .replaceAll(RegExp(r'\broti\b'), 'rotti')
        .replaceAll(RegExp(r'\b(?:parota|parata|paratha|paratta|porotta)\b'), 'parotta');
  }

  String _canonicalPortionKey(String raw) {
    final p = raw.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    if (p == 'regular' || p == 'norm') return 'normal';
    if (p == 'single serving' || p == 'single' || p == 'standard') return 'single';
    return p;
  }

  int _portionOrder(String raw) {
    return switch (_canonicalPortionKey(raw)) {
      'half' => 0,
      'small' => 1,
      'normal' => 2,
      'medium' => 3,
      'full' => 4,
      'large' => 5,
      'family' => 6,
      'jumbo' => 7,
      _ => 10,
    };
  }

  bool _isBetterVariant(Map<String, dynamic> candidate, Map<String, dynamic> current) {
    final candAvail = candidate['available'] == true;
    final currAvail = current['available'] == true;
    if (candAvail != currAvail) return candAvail;
    final candOffer = _itemHasLiveOffer(candidate);
    final currOffer = _itemHasLiveOffer(current);
    if (candOffer != currOffer) return candOffer;
    final candPrice = (candidate['price'] as num?)?.toInt() ?? 1 << 30;
    final currPrice = (current['price'] as num?)?.toInt() ?? 1 << 30;
    if (candPrice != currPrice) return candPrice < currPrice;
    final candId = (candidate['id'] as num?)?.toInt() ?? 0;
    final currId = (current['id'] as num?)?.toInt() ?? 0;
    return candId > currId;
  }

  List<_MenuDish> _groupMenu() {
    final dishes = <_MenuDish>[];
    final dinnerDishes = <(Object?, Object?, String, String), _MenuDish>{};
    final sellerIds = _selectedSellerIds;
    for (final item in _menu) {
      if (sellerIds != null && !sellerIds.contains(item['seller_id'])) continue;
      final dinner = _dinnerDetails(item);
      if (dinner == null) {
        dishes.add(_MenuDish(item));
        continue;
      }
      final key = (
        item['seller_id'],
        item['pickup_group'],
        _canonicalGroupToken(dinner.category),
        _canonicalGroupToken(dinner.dish),
      );
      final existing = dinnerDishes[key];
      if (existing != null) {
        existing.variants.add(item);
      } else {
        final dish = _MenuDish(item, dinner: dinner);
        dinnerDishes[key] = dish;
        dishes.add(dish);
      }
    }
    for (final dish in dinnerDishes.values) {
      final byPortion = <String, Map<String, dynamic>>{};
      for (final variant in dish.variants) {
        final pKey = _canonicalPortionKey(_dinnerDetails(variant)?.portion ?? '');
        final prev = byPortion[pKey];
        if (prev == null || _isBetterVariant(variant, prev)) {
          byPortion[pKey] = variant;
        }
      }
      final deduped = byPortion.values.toList()
        ..sort((a, b) {
          final pa = _portionOrder(_dinnerDetails(a)?.portion ?? '');
          final pb = _portionOrder(_dinnerDetails(b)?.portion ?? '');
          if (pa != pb) return pa.compareTo(pb);
          final priceA = (a['price'] as num?)?.toInt() ?? 0;
          final priceB = (b['price'] as num?)?.toInt() ?? 0;
          if (priceA != priceB) return priceA.compareTo(priceB);
          return ((a['id'] as num?)?.toInt() ?? 0).compareTo(
            (b['id'] as num?)?.toInt() ?? 0,
          );
        });
      dish.variants
        ..clear()
        ..addAll(deduped);
    }
    return dishes;
  }

  void _selectCategory(
    String? category, {
    bool bestSellers = false,
    bool combos = false,
  }) {
    _searchFocusNode.unfocus();
    setState(() {
      if (_search.isNotEmpty) {
        _searchController.clear();
        _search = '';
      }
      _showingCombos = combos;
      _category = combos ? null : category;
      _bestSellers = combos ? false : bestSellers;
    });
  }

  Future<void> _loadCombos() async {
    final loaded = await SavedComboStore.load(widget.token);
    if (mounted) setState(() => _combos = loaded);
  }

  Future<void> _saveComboToStore(SavedFoodCombo combo) async {
    final updated = [
      combo,
      for (final c in _combos)
        if (c.id != combo.id) c,
    ];
    setState(() => _combos = updated);
    await SavedComboStore.save(widget.token, updated);
  }

  Future<Map<String, dynamic>?> _readSavedDelivery() async {
    final key = widget.deliveryStorageKey;
    if (key == null) return null;
    try {
      final saved = await const FlutterSecureStorage().read(key: key);
      if (saved != null) {
        final decoded = jsonDecode(saved);
        if (decoded is Map<String, dynamic>) return decoded;
      }
    } catch (_) {}
    return null;
  }

  List<SavedFoodCombo> get _visibleCombos {
    final selectedId = _driverId;
    if (selectedId == null) return _combos;
    final selectedSellers = _selectedSellerIds ?? const {};
    return [
      for (final c in _combos)
        if (c.driverId == selectedId ||
            (c.driverId == null &&
                c.sellerId != null &&
                selectedSellers.contains(c.sellerId)))
          c,
    ];
  }

  Map<String, dynamic>? _driverById(int? id) {
    if (id == null) return null;
    for (final d in _drivers) {
      if (d['id'] == id) return d;
    }
    return null;
  }

  ({
    List<Map<String, dynamic>> liveItems,
    int total,
    int unavailableCount,
    String? riderBlockedReason,
    String? riderName,
  })
  _evaluateCombo(SavedFoodCombo combo) {
    final liveItems = <Map<String, dynamic>>[];
    var total = 0;
    var unavailableCount = 0;
    Object? sellerId = combo.sellerId;
    for (final ci in combo.items) {
      Map<String, dynamic>? match;
      for (final m in _menu) {
        if (m['id'] == ci.itemId) {
          match = m;
          break;
        }
      }
      if (match == null || match['available'] != true) {
        unavailableCount++;
      } else {
        sellerId ??= match['seller_id'];
        final price = match['price'] is int ? match['price'] as int : ci.lastPrice;
        total += price * ci.quantity;
        liveItems.add({
          'id': ci.itemId,
          'quantity': ci.quantity,
          'price': price,
        });
      }
    }
    if (liveItems.isEmpty) {
      total = combo.items.fold(0, (s, it) => s + it.lastPrice * it.quantity);
    }
    final driver = _driverById(combo.driverId);
    String? blocked;
    if (driver != null) {
      if (!_isDriverAvailable(driver)) {
        blocked = _unavailableDriverMessage(driver);
      }
    } else if (sellerId != null) {
      blocked = _blockedReasonForSeller(sellerId);
    }
    return (
      liveItems: liveItems,
      total: total,
      unavailableCount: unavailableCount,
      riderBlockedReason: blocked,
      riderName: driver?['name'] as String? ?? combo.driverName,
    );
  }

  Future<void> _openComboEditor({SavedFoodCombo? existing}) async {
    final savedDelivery = await _readSavedDelivery();
    if (!mounted) return;
    final edited = await Navigator.of(context).push<SavedFoodCombo>(
      MaterialPageRoute(
        builder: (_) => SavedComboEditorScreen(
          menu: _menu,
          drivers: _drivers,
          resolvePhotoPath: widget.resolvePhotoPath,
          initialDriverId: _driverId,
          existing: existing,
          defaultAddress: savedDelivery?['address'] as String?,
          defaultLat: (savedDelivery?['latitude'] as num?)?.toDouble(),
          defaultLng: (savedDelivery?['longitude'] as num?)?.toDouble(),
        ),
      ),
    );
    if (!mounted || edited == null) return;
    await _saveComboToStore(edited);
    if (mounted) {
      _notice(
        context,
        existing == null
            ? 'Saved "${edited.name}" to My Combos!'
            : 'Updated "${edited.name}".',
      );
    }
  }

  Future<void> _deleteCombo(SavedFoodCombo combo) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Delete "${combo.name}"?'),
        content: Text(combo.foodSummary),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    final updated = [
      for (final c in _combos)
        if (c.id != combo.id) c,
    ];
    setState(() => _combos = updated);
    await SavedComboStore.save(widget.token, updated);
    if (mounted) _notice(context, 'Deleted "${combo.name}".');
  }

  Future<void> _orderComboDirectly(SavedFoodCombo combo) async {
    if (_orderingComboId != null) return;
    final eval = _evaluateCombo(combo);
    if (eval.riderBlockedReason != null) {
      _notice(context, eval.riderBlockedReason!);
      return;
    }
    if (eval.unavailableCount > 0 || eval.liveItems.isEmpty) {
      _notice(
        context,
        'Some dishes in "${combo.name}" are sold out. Tap Edit to update.',
      );
      return;
    }
    // Lock immediately before async storage read to prevent double-tap duplicate orders.
    setState(() => _orderingComboId = combo.id);
    final savedDelivery = await _readSavedDelivery();
    if (!mounted) return;
    final address = (combo.address != null && combo.address!.trim().length >= 3)
        ? combo.address!.trim()
        : (savedDelivery?['address'] as String?)?.trim();
    final lat = combo.latitude ?? (savedDelivery?['latitude'] as num?)?.toDouble();
    final lng =
        combo.longitude ?? (savedDelivery?['longitude'] as num?)?.toDouble();

    // If customer has never saved a delivery address yet, open checkout once pre-filled.
    if (address == null || address.length < 3) {
      setState(() => _orderingComboId = null);
      final menuById = {for (final m in _menu) m['id']: m};
      final checkoutItems = [
        for (final ci in combo.items) ?menuById[ci.itemId],
      ];
      final checkoutQty = {
        for (final ci in combo.items) ci.itemId: ci.quantity,
      };
      final driver = _driverById(combo.driverId);
      final sellerDriverIds = [
        for (final d in _drivers)
          if (combo.sellerId != null &&
              (d['seller_ids'] as List? ?? const []).contains(combo.sellerId) &&
              d['id'] is int)
            d['id'] as int,
      ];
      final ordered = await Navigator.of(context).push<bool>(
        MaterialPageRoute(
          builder: (_) => _FoodCheckout(
            request: widget.request,
            token: widget.token,
            locate: widget.locate,
            pickLocation: widget.pickLocation,
            items: checkoutItems,
            allMenuItems: _menu,
            resolvePhotoPath: widget.resolvePhotoPath,
            quantities: checkoutQty,
            driverId: combo.driverId,
            deliveryFee: (driver?['delivery_fee'] as int?) ?? 250,
            driverName: eval.riderName,
            initialDriverStatus: driver?['availability'] as String?,
            driverOrderCutoffAt: driver?['order_cutoff_at'] as String?,
            driverAvailabilityUpdatedAt:
                driver?['availability_updated_at'] as String?,
            sellerDriverIds: sellerDriverIds,
            sellerDriversMeta: {
              for (final d in _drivers)
                if (d['id'] is int) d['id'] as int: d,
            },
            initialNote: combo.note,
            savedDelivery: savedDelivery,
            deliveryStorageKey: widget.deliveryStorageKey,
            onSaveCombo: _saveComboToStore,
          ),
        ),
      );
      if (mounted && ordered == true) {
        final updatedDelivery = await _readSavedDelivery();
        if (updatedDelivery?['address'] case final String newAddr
            when newAddr.trim().length >= 3) {
          await _saveComboToStore(
            SavedFoodCombo(
              id: combo.id,
              name: combo.name,
              items: combo.items,
              driverId: combo.driverId,
              driverName: combo.driverName,
              sellerId: combo.sellerId,
              note: combo.note,
              address: newAddr.trim(),
              latitude: (updatedDelivery?['latitude'] as num?)?.toDouble(),
              longitude: (updatedDelivery?['longitude'] as num?)?.toDouble(),
            ),
          );
        }
        if (mounted) _showOrders();
      }
      return;
    }

    // TRUE 1-TAP DIRECT ORDER — nothing in between!
    try {
      final random = Random.secure();
      final reqKey = _pendingComboRequestKeys.putIfAbsent(
        combo.id,
        () => List.generate(
          24,
          (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
        ).join(),
      );
      final response = await widget.request(
        '/api/food/orders',
        token: widget.token,
        body: {
          'request_key': reqKey,
          'driver_id': ?combo.driverId,
          'quoted_delivery_fee': (_driverById(combo.driverId)?['delivery_fee'] as int?) ?? 250,
          'items': eval.liveItems,
          'address': address,
          if (combo.note.trim().isNotEmpty) 'note': combo.note.trim(),
          if (lat != null && lng != null) ...{
            'latitude': lat,
            'longitude': lng,
          },
        },
      );
      _pendingComboRequestKeys.remove(combo.id);
      final orderMap = response['order'] is Map<String, dynamic>
          ? response['order'] as Map<String, dynamic>
          : response;
      final createdId = orderMap['id'];
      final rawAssignedDriver = combo.driverId ?? orderMap['driver_id'];
      final assignedDriver = rawAssignedDriver is num
          ? rawAssignedDriver.toInt()
          : null;
      if (createdId is int) {
        unawaited(
          RuvoFirebase.publishOrderLive(
            orderId: createdId,
            status: 'pending',
            driverId: assignedDriver,
          ),
        );
      }
      if (assignedDriver != null) {
        unawaited(
          RuvoFirebase.pingRiderNewOrder(
            driverId: assignedDriver,
            driverName: eval.riderName ?? 'Rider',
          ),
        );
      }
      unawaited(RuvoFirebase.logEvent('ruvo_combo_direct_order'));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(behavior: SnackBarBehavior.floating, duration: const Duration(seconds: 2), content: Text(
            createdId is int
                ? 'Ordered "${combo.name}"! Order #$createdId sent.'
                : 'Ordered "${combo.name}"!',
          ),
          action: SnackBarAction(label: 'Track', onPressed: _showOrders),
        ),
      );
    } catch (error) {
      if (mounted) _notice(context, 'Could not place combo order. $error');
    } finally {
      if (mounted) setState(() => _orderingComboId = null);
    }
  }

  Future<void> _confirmSignOut(VoidCallback signOut) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Sign out of RUVO?'),
        content: const Text(
          'You will need a 6-digit email OTP code to sign back in.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Sign out'),
          ),
        ],
      ),
    );
    if (confirmed == true) signOut();
  }

  (Color, String) _riderStatusBadge(Object? raw) => switch (raw) {
    'unavailable' || 'emergency_off' => (Colors.red, 'Offline'),
    'break_time' => (Colors.orange, 'On break'),
    'busy' => (Colors.blue, 'Busy'),
    _ => (RuvoColors.green, 'Available'),
  };

  @override
  Widget build(BuildContext context) {
    final dishes = _groupMenu();
    final categories = {
      for (final dish in dishes)
        if (dish.dinner case final _DinnerDetails dinner) dinner.category,
    }.toList()..sort();
    final hasSearch = _search.isNotEmpty;
    final matches = dishes
        .where(
          (dish) =>
              (hasSearch ||
                  _category == null ||
                  (_category == '__offers__'
                      ? dish.variants.any(_itemHasLiveOffer)
                      : dish.dinner?.category == _category)) &&
              dish.matches(_search),
        )
        .toList();
    matches.sort((a, b) {
      final aOffline =
          _blockedReasonForSeller(a.variants.first['seller_id']) != null;
      final bOffline =
          _blockedReasonForSeller(b.variants.first['seller_id']) != null;
      if (aOffline != bOffline) return aOffline ? 1 : -1;
      if (_bestSellers) {
        final bySales = b.sold.compareTo(a.sold);
        if (bySales != 0) return bySales;
      }
      return a.name.compareTo(b.name);
    });
    final count = _quantities.values.fold(0, (sum, count) => sum + count);
    final total = _menu.fold<int>(0, (sum, item) {
      return sum + (item['price'] as int) * (_quantities[item['id']] ?? 0);
    });
    final keyboardOpen =
        MediaQuery.viewInsetsOf(context).bottom > 0 ||
        (_searchFocused && MediaQuery.sizeOf(context).width < 768);
    return Scaffold(
      backgroundColor: RuvoColors.background,
      resizeToAvoidBottomInset: true,
      appBar: AppBar(
        backgroundColor: RuvoColors.background,
        foregroundColor: RuvoColors.text,
        elevation: 0,
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: RuvoColors.orange,
                borderRadius: BorderRadius.circular(11),
              ),
              child: const Icon(
                Icons.bolt_rounded,
                color: Colors.white,
                size: 21,
              ),
            ),
            const SizedBox(width: 8),
            const Flexible(
              child: Text(
                'RUVO Order',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: ruvoFontFamily,
                  fontWeight: FontWeight.w800,
                  fontSize: 19,
                  letterSpacing: -0.4,
                  color: RuvoColors.text,
                ),
              ),
            ),
          ],
        ),
        actions: [
          if (_isGuest && widget.onSignInRequested != null)
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: FilledButton(
                onPressed: widget.onSignInRequested,
                style: FilledButton.styleFrom(
                  backgroundColor: RuvoColors.orange,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  minimumSize: const Size(0, 34),
                  visualDensity: VisualDensity.compact,
                ),
                child: const Text(
                  'Sign In',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
                ),
              ),
            ),
          PopupMenuButton<VoidCallback>(
            tooltip: 'More options',
            iconColor: RuvoColors.muted,
            onSelected: (action) => action(),
            itemBuilder: (_) => [
              PopupMenuItem(
                value: _loading ? null : () => _load(),
                enabled: !_loading,
                child: const Text('Refresh menu'),
              ),
              if (widget.onSignOut case final VoidCallback signOut)
                PopupMenuItem(
                  value: () => _confirmSignOut(signOut),
                  child: const Row(
                    children: [
                      Icon(
                        Icons.logout_rounded,
                        size: 18,
                        color: Colors.redAccent,
                      ),
                      SizedBox(width: 8),
                      Text(
                        'Sign out',
                        style: TextStyle(color: Colors.redAccent),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ],
      ),
      bottomNavigationBar: keyboardOpen
          ? null
          : SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 4, 14, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (count > 0 && _bottomTab == 0)
                Builder(
                  builder: (_) {
                    Object? cartSellerId;
                    for (final item in _menu) {
                      if (_quantities.containsKey(item['id'])) {
                        cartSellerId = item['seller_id'];
                        break;
                      }
                    }
                    final blockedReason = _blockedReasonForSeller(cartSellerId);
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: SizedBox(
                        width: double.infinity,
                        height: 48,
                        child: FilledButton(
                          onPressed: blockedReason != null ? null : _checkout,
                          style: FilledButton.styleFrom(
                            backgroundColor: RuvoColors.orange,
                            foregroundColor: Colors.white,
                            elevation: 4,
                            shadowColor:
                                RuvoColors.orange.withValues(alpha: 0.35),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(999),
                            ),
                            padding: const EdgeInsets.symmetric(horizontal: 18),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                blockedReason != null
                                    ? Icons.block_rounded
                                    : Icons.shopping_bag_rounded,
                                size: 18,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  blockedReason ??
                                      'View cart · $count  •  ${_price(total)}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w800,
                                    fontSize: 13,
                                  ),
                                ),
                              ),
                              const Icon(Icons.arrow_forward_rounded, size: 18),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
                decoration: BoxDecoration(
                  color: RuvoColors.darkDock,
                  borderRadius: BorderRadius.circular(999),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.22),
                      blurRadius: 18,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: Row(
                  children: [
                    for (final tab in [
                      (id: 0, label: 'Menu', icon: Icons.restaurant_rounded),
                      (id: 1, label: 'Combos', icon: Icons.favorite_rounded),
                      (
                        id: 2,
                        label: 'Orders',
                        icon: Icons.receipt_long_rounded,
                      ),
                      (id: 3, label: 'Me', icon: Icons.person_rounded),
                    ])
                      Expanded(
                        child: InkWell(
                          borderRadius: BorderRadius.circular(999),
                          onTap: () {
                            setState(() {
                              if (tab.id == 2) _visitedOrdersTab = true;
                              _bottomTab = tab.id;
                              _showingCombos = tab.id == 1;
                            });
                          },
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 180),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: _bottomTab == tab.id
                                  ? RuvoColors.orange
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  tab.icon,
                                  size: 16,
                                  color: _bottomTab == tab.id
                                      ? Colors.white
                                      : Colors.white70,
                                ),
                                const SizedBox(width: 4),
                                Flexible(
                                  child: Text(
                                    tab.label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w800,
                                      color: _bottomTab == tab.id
                                          ? Colors.white
                                          : Colors.white70,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      body: IndexedStack(
        index: _bottomTab == 2
            ? 1
            : _bottomTab == 3
            ? 2
            : 0,
        children: [
          RefreshIndicator(
            onRefresh: () => _load(silent: false),
            child: CustomScrollView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                  sliver: SliverList.list(
                    children: [
                  if (_drivers.isNotEmpty || _driverId != null) ...[
                    if (_drivers.isNotEmpty && _lockedGuestDriverId == null)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: SizedBox(
                          height: 92,
                        child: ListView(
                          scrollDirection: Axis.horizontal,
                          children: [
                      for (final driver in _drivers)
                        Builder(
                          builder: (_) {
                            final (dotColor, statusText) = _riderStatusBadge(
                              driver['availability'],
                            );
                            final isSelected = _driverId == driver['id'];
                            final rawName =
                                (driver['name'] as String? ?? 'R').trim();
                            final initials = rawName.length >= 2
                                ? rawName.substring(0, 2).toUpperCase()
                                : rawName.toUpperCase();
                            final avail = _isDriverAvailable(driver);
                            return Padding(
                              padding: const EdgeInsets.only(right: 12),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(16),
                                onTap: () => _selectDriver(
                                  isSelected ? null : driver['id'] as int,
                                ),
                                child: Opacity(
                                  opacity: avail ? 1.0 : 0.65,
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Container(
                                        width: 48,
                                        height: 48,
                                        padding: const EdgeInsets.all(2.5),
                                        decoration: BoxDecoration(
                                          shape: BoxShape.circle,
                                          gradient: isSelected
                                              ? const LinearGradient(
                                                  colors: [
                                                    RuvoColors.orange,
                                                    Color(0xFFFBBF24),
                                                  ],
                                                )
                                              : LinearGradient(
                                                  colors: [
                                                    dotColor,
                                                    dotColor.withValues(
                                                      alpha: 0.7,
                                                    ),
                                                  ],
                                                ),
                                        ),
                                        child: Stack(
                                          children: [
                                            Container(
                                              decoration: const BoxDecoration(
                                                color: RuvoColors.white,
                                                shape: BoxShape.circle,
                                              ),
                                              alignment: Alignment.center,
                                              child: Text(
                                                initials,
                                                style: TextStyle(
                                                  fontSize: 13,
                                                  fontWeight: FontWeight.w900,
                                                  color: isSelected
                                                      ? RuvoColors.orangeDark
                                                      : RuvoColors.text,
                                                ),
                                              ),
                                            ),
                                            Positioned(
                                              right: 0,
                                              bottom: 0,
                                              child: Container(
                                                width: 12,
                                                height: 12,
                                                decoration: BoxDecoration(
                                                  color: dotColor,
                                                  shape: BoxShape.circle,
                                                  border: Border.all(
                                                    color: RuvoColors.white,
                                                    width: 2,
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(height: 5),
                                      Text(
                                        '$rawName · $statusText',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                          fontSize: 10,
                                          fontWeight: FontWeight.w800,
                                          color: isSelected
                                              ? RuvoColors.orangeDark
                                              : RuvoColors.text,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      if (_visibleCombos.isNotEmpty)
                        Builder(
                          builder: (_) {
                            final topCombo = _visibleCombos.first;
                            final eval = _evaluateCombo(topCombo);
                            return Padding(
                              padding: const EdgeInsets.only(
                                left: 2,
                                top: 2,
                                bottom: 10,
                              ),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(18),
                                onTap: _orderingComboId != null
                                    ? null
                                    : () => _orderComboDirectly(topCombo),
                                child: Container(
                                  width: 196,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 8,
                                  ),
                                  decoration: BoxDecoration(
                                    color: RuvoColors.white,
                                    borderRadius: BorderRadius.circular(18),
                                    border: Border.all(
                                      color: RuvoColors.cardBorder,
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          children: [
                                            const Text(
                                              '⚡ 1-TAP COMBO', maxLines: 1, overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 9,
                                                fontWeight: FontWeight.w900,
                                                color: RuvoColors.orange,
                                              ),
                                            ),
                                            Text(
                                              topCombo.name,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w800,
                                                color: RuvoColors.text,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 4,
                                        ),
                                        decoration: BoxDecoration(
                                          color: RuvoColors.orange,
                                          borderRadius: BorderRadius.circular(
                                            999,
                                          ),
                                        ),
                                        child: Text(
                                          _price(eval.total),
                                          style: const TextStyle(
                                            fontSize: 10,
                                            fontWeight: FontWeight.w900,
                                            color: Colors.white,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                    ],
                  ),
                ),
              ),
            if (_selectedDriver case final chosen?
                when !_isDriverAvailable(chosen))
              Container(
                margin: const EdgeInsets.only(top: 10),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFFEF2F2),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: const Color(0xFFFECACA)),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.block_rounded,
                      color: Color(0xFFDC2626),
                      size: 18,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _unavailableDriverMessage(chosen),
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF991B1B),
                        ),
                      ),
                    ),
                    if (_lockedGuestDriverId == null)
                      TextButton(
                        onPressed: () => _selectDriver(null),
                        child: const Text('Switch'),
                      ),
                  ],
                ),
              ),
            if (_driverId != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final seller in {
                      for (final item in _menu)
                        if (_selectedSellerIds!.contains(item['seller_id']))
                          ((item['seller_name'] as String) == 'RUVO Dinner Kitchen' &&
                                  (_selectedDriver?['name'] as String?)
                                          ?.trim()
                                          .isNotEmpty ==
                                      true)
                              ? "${(_selectedDriver!['name'] as String).trim()}'s Menu"
                              : item['seller_name'] as String,
                    })
                      Text(
                        seller,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                  ],
                ),
              ),
            if (_selectedDriver case final chosen?)
              (() {
                final rawCutoff = chosen['order_cutoff_at'];
                final cutoffAt = rawCutoff is String
                    ? DateTime.tryParse(rawCutoff)
                    : null;
                if (cutoffAt == null) return const SizedBox.shrink();
                final now = DateTime.now();
                final diff = cutoffAt.difference(now);
                final label =
                    (chosen['order_cutoff_label'] as String?)?.trim().isNotEmpty ==
                        true
                    ? (chosen['order_cutoff_label'] as String).trim()
                    : 'Meal';
                final open = diff.inSeconds > 0;
                final mins = diff.inMinutes;
                final remText = mins >= 60
                    ? '${mins ~/ 60}h ${mins % 60}m left'
                    : '${mins < 1 ? 1 : mins}m left';
                return Container(
                  margin: const EdgeInsets.only(top: 8),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: open
                        ? const Color(0xFF141417)
                        : const Color(0xFFFEF2F2),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: open
                          ? const Color(0xFFF59E0B)
                          : const Color(0xFFFECACA),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        open
                            ? Icons.schedule_rounded
                            : Icons.lock_clock_rounded,
                        size: 18,
                        color: open
                            ? const Color(0xFFF59E0B)
                            : const Color(0xFFDC2626),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          open
                              ? '$label Open · Order before ${formatRuvoCutoffClock(cutoffAt)} ($remText)'
                              : '$label orders closed at ${formatRuvoCutoffClock(cutoffAt)}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w800,
                            color: open
                                ? Colors.white
                                : const Color(0xFF991B1B),
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              })(),
            const SizedBox(height: 12),
          ],
          if (!_showingCombos)
            TextField(
              controller: _searchController,
              focusNode: _searchFocusNode,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _searchFocusNode.unfocus(),
              decoration: InputDecoration(
                hintText: 'Search kottu, rice, curry…',
                prefixIcon: const Icon(
                  Icons.search_rounded,
                  color: RuvoColors.orange,
                ),
                suffixIcon: _search.isNotEmpty
                    ? IconButton(
                        tooltip: 'Clear search',
                        icon: const Icon(
                          Icons.close_rounded,
                          size: 18,
                          color: RuvoColors.muted,
                        ),
                        onPressed: _clearSearch,
                      )
                    : null,
                filled: true,
                fillColor: RuvoColors.white,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 14,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(18),
                  borderSide: const BorderSide(color: RuvoColors.cardBorder),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(18),
                  borderSide: const BorderSide(color: RuvoColors.cardBorder),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(18),
                  borderSide: const BorderSide(
                    color: RuvoColors.orange,
                    width: 1.6,
                  ),
                ),
              ),
              onChanged: (value) =>
                  setState(() => _search = value.trim().toLowerCase()),
            ),
          const SizedBox(height: 10),
          if (!_showingCombos) ...[
            (() {
              final offerItems = _menu
                  .where((item) =>
                      item['available'] == true &&
                      _itemHasLiveOffer(item) &&
                      (_selectedDriver == null ||
                          (_selectedDriver!['seller_ids'] as List?)
                                  ?.contains(item['seller_id']) !=
                              false))
                  .toList();
              if (offerItems.isEmpty || _search.isNotEmpty) {
                return const SizedBox.shrink();
              }
              return Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: _RuvoHotDealsCarousel(
                  items: offerItems,
                  quantities: _quantities,
                  riderOffline:
                      _selectedDriver != null &&
                      _blockedReasonForSeller(offerItems.first['seller_id']) !=
                          null,
                  resolvePhotoPath: widget.resolvePhotoPath,
                  onChangeQuantity: _changeQuantity,
                  onSeeAll: () =>
                      _selectCategory('__offers__', bestSellers: false),
                ),
              );
            })(),
          ],
          if (!_showingCombos && (categories.isNotEmpty || dishes.isNotEmpty)) ...[
            SizedBox(
              height: 38,
              child: SingleChildScrollView(
                key: const PageStorageKey<String>('ruvo_cat_bar'),
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    _CategoryPill(
                      label: 'All',
                      selected: hasSearch || (!_bestSellers && _category == null),
                      onTap: () => _selectCategory(null, bestSellers: false),
                    ),
                    if (_menu.any(_itemHasLiveOffer))
                      _CategoryPill(
                        label:
                            '🔥 Offers (${_menu.where(_itemHasLiveOffer).length})',
                        selected: !hasSearch && _category == '__offers__',
                        onTap: () =>
                            _selectCategory('__offers__', bestSellers: false),
                      ),
                    _CategoryPill(
                      label: '★ Best sellers',
                      selected: !hasSearch && _bestSellers && _category == null,
                      onTap: () => _selectCategory(null, bestSellers: true),
                    ),
                    for (final category in categories)
                      _CategoryPill(
                        label: category,
                        selected: !hasSearch && _category == category,
                        onTap: () =>
                            _selectCategory(category, bestSellers: false),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
          ],
          if (_showingCombos && _isGuest) ...[
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: RuvoColors.white,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: RuvoColors.cardBorder),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Sign in to save & order combos',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      color: RuvoColors.text,
                    ),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'Save your favorite meal mixes for 1-tap ordering anytime.',
                    style: TextStyle(fontSize: 13, color: RuvoColors.muted),
                  ),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: () {
                      FoodBuyerScreen._handoffGuestCart
                        ..clear()
                        ..addAll(_quantities);
                      FoodBuyerScreen._handoffGuestDriverId = _driverId;
                      widget.onSignInRequested?.call();
                    },
                    icon: const Icon(Icons.login_rounded, size: 18),
                    label: const Text('Sign in'),
                  ),
                ],
              ),
            ),
          ] else if (_showingCombos) ...[
            Row(
              children: [
                Expanded(
                  child: Text(
                    _selectedDriver != null
                        ? "${_selectedDriver!['name']}'s Combos"
                        : 'My Saved Combos',
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: RuvoColors.text,
                    ),
                  ),
                ),
                FilledButton.tonalIcon(
                  onPressed: _menu.isEmpty ? null : () => _openComboEditor(),
                  style: FilledButton.styleFrom(
                    backgroundColor: RuvoColors.orangeSoft,
                    foregroundColor: RuvoColors.orangeDark,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                  ),
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text('New combo'),
                ),
              ],
            ),
            const SizedBox(height: 10),
            if (_visibleCombos.isEmpty)
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: RuvoColors.white,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: RuvoColors.cardBorder),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'No saved combos yet',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: RuvoColors.text,
                      ),
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      'Save your favorite mix (like 2 Parotta + 1 Beef Rotti, 1 parcel) for each rider and order directly in 1 tap.',
                      style: TextStyle(
                        fontSize: 13,
                        color: RuvoColors.muted,
                      ),
                    ),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: _menu.isEmpty
                          ? null
                          : () => _openComboEditor(),
                      icon: const Icon(Icons.favorite_rounded, size: 18),
                      label: const Text('Create your first combo'),
                    ),
                  ],
                ),
              )
            else
              for (final combo in _visibleCombos)
                Builder(
                  builder: (_) {
                    final eval = _evaluateCombo(combo);
                    final isOrdering = _orderingComboId == combo.id;
                    final isBlocked =
                        eval.riderBlockedReason != null ||
                        eval.unavailableCount > 0 ||
                        eval.liveItems.isEmpty;
                    final barColor = eval.riderBlockedReason != null
                        ? const Color(0xFFDC2626)
                        : eval.unavailableCount > 0
                        ? const Color(0xFFD97706)
                        : RuvoColors.orange;
                    return Card(
                      key: ValueKey('combo-${combo.id}'),
                      margin: const EdgeInsets.only(bottom: 10),
                      color: RuvoColors.white,
                      clipBehavior: Clip.antiAlias,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18),
                        side: const BorderSide(color: RuvoColors.cardBorder),
                      ),
                      child: IntrinsicHeight(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Container(width: 6, color: barColor),
                            Expanded(
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  12,
                                  12,
                                  10,
                                  12,
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                combo.foodSummary,
                                                style: const TextStyle(
                                                  fontSize: 15,
                                                  fontWeight: FontWeight.w800,
                                                  color: RuvoColors.text,
                                                  height: 1.25,
                                                ),
                                              ),
                                              const SizedBox(height: 4),
                                              Wrap(
                                                spacing: 6,
                                                runSpacing: 2,
                                                crossAxisAlignment:
                                                    WrapCrossAlignment.center,
                                                children: [
                                                  Text(
                                                    combo.name,
                                                    style: const TextStyle(
                                                      fontSize: 12,
                                                      fontWeight:
                                                          FontWeight.w800,
                                                      color:
                                                          RuvoColors.orangeDark,
                                                    ),
                                                  ),
                                                  if (eval.riderName != null &&
                                                      eval.riderName!
                                                          .isNotEmpty)
                                                    Text(
                                                      '· ${eval.riderName}',
                                                      style: const TextStyle(
                                                        fontSize: 12,
                                                        fontWeight:
                                                            FontWeight.w600,
                                                        color: RuvoColors.muted,
                                                      ),
                                                    ),
                                                  if (combo.note.isNotEmpty)
                                                    Text(
                                                      '· ${combo.note}',
                                                      style: const TextStyle(
                                                        fontSize: 12,
                                                        fontWeight:
                                                            FontWeight.w600,
                                                        color: RuvoColors.muted,
                                                      ),
                                                    ),
                                                ],
                                              ),
                                            ],
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        Text(
                                          _price(eval.total),
                                          style: const TextStyle(
                                            fontSize: 15,
                                            fontWeight: FontWeight.w800,
                                            color: RuvoColors.text,
                                          ),
                                        ),
                                      ],
                                    ),
                                    if (eval.riderBlockedReason != null ||
                                        eval.unavailableCount > 0) ...[
                                      const SizedBox(height: 6),
                                      Text(
                                        eval.riderBlockedReason ??
                                            '${eval.unavailableCount} dish sold out — tap Edit to update',
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                          color: barColor,
                                        ),
                                      ),
                                    ],
                                    const SizedBox(height: 10),
                                    Row(
                                      children: [
                                        Expanded(
                                          child: FilledButton.icon(
                                            style: FilledButton.styleFrom(
                                              backgroundColor: RuvoColors.orange,
                                              foregroundColor: Colors.white,
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 14,
                                                    vertical: 8,
                                                  ),
                                            ),
                                            onPressed:
                                                isBlocked ||
                                                    _orderingComboId != null
                                                ? null
                                                : () => _orderComboDirectly(
                                                    combo,
                                                  ),
                                            icon: isOrdering
                                                ? const SizedBox(
                                                    width: 14,
                                                    height: 14,
                                                    child:
                                                        CircularProgressIndicator(
                                                          strokeWidth: 2,
                                                          color: Colors.white,
                                                        ),
                                                  )
                                                : const Icon(
                                                    Icons.bolt_rounded,
                                                    size: 18,
                                                  ),
                                            label: Text(
                                              isOrdering
                                                  ? 'Ordering…'
                                                  : 'Order now',
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 6),
                                        IconButton(
                                          tooltip: 'Edit combo',
                                          visualDensity: VisualDensity.compact,
                                          color: RuvoColors.orangeDark,
                                          icon: const Icon(
                                            Icons.edit_outlined,
                                            size: 20,
                                          ),
                                          onPressed: _orderingComboId != null
                                              ? null
                                              : () => _openComboEditor(
                                                  existing: combo,
                                                ),
                                        ),
                                        IconButton(
                                          tooltip: 'Delete combo',
                                          visualDensity: VisualDensity.compact,
                                          color: Colors.redAccent,
                                          icon: const Icon(
                                            Icons.delete_outline_rounded,
                                            size: 20,
                                          ),
                                          onPressed: _orderingComboId != null
                                              ? null
                                              : () => _deleteCombo(combo),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
          ] else if (_loading)
            const Center(child: CircularProgressIndicator())
          else if (_failed)
            TextButton(
              onPressed: _load,
              child: const Text('Could not load the menu. Retry'),
            )
          else if (matches.isEmpty)
            Text(
              _search.isNotEmpty
                  ? 'No dishes match your search.'
                  : _driverId != null
                  ? 'This rider has no listed menu yet.'
                  : 'No dishes have been listed yet.',
            ),
                  ],
                ),
              ),
              if (!_showingCombos &&
                  !_loading &&
                  !_failed &&
                  matches.isNotEmpty)
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                  sliver: SliverGrid.builder(
                    itemCount: matches.length,
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 2,
                          crossAxisSpacing: 10,
                          mainAxisSpacing: 10,
                          childAspectRatio: 0.71,
                        ),
                    itemBuilder: (_, index) {
                      final dish = matches[index];
                      final sellerId = dish.variants.first['seller_id'];
                      String? riderBadge;
                      if (_driverId == null && _drivers.length > 1) {
                        for (final d in _drivers) {
                          final sids = d['seller_ids'];
                          if (sids is List && sids.contains(sellerId)) {
                            final nm = (d['name'] as String?)?.trim();
                            if (nm != null && nm.isNotEmpty) {
                              riderBadge = nm;
                            }
                            break;
                          }
                        }
                      }
                      return RepaintBoundary(
                        child: _StyleADishGridTile(
                          key: ValueKey(dish.variants.first['id']),
                          dish: dish,
                          resolvePhotoPath: widget.resolvePhotoPath,
                          quantities: _quantities,
                          changeQuantity: _changeQuantity,
                          riderBadge: riderBadge,
                          riderOffline:
                              _blockedReasonForSeller(sellerId) != null,
                          cartSummary: () {
                            var count = 0;
                            var total = 0;
                            for (final m in _menu) {
                              final q = _quantities[m['id']] ?? 0;
                              if (q > 0) {
                                count += q;
                                total += ((m['price'] as num?)?.round() ?? 0) * q;
                              }
                            }
                            return (count: count, total: total);
                          },
                          isGuest: _isGuest,
                          onOpenCheckout: _checkout,
                        ),
                      );
                    },
                  ),
                )
              else
                const SliverToBoxAdapter(child: SizedBox(height: 24)),
            ],
          ),
          ),
          _isGuest
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.receipt_long_rounded,
                          size: 46,
                          color: RuvoColors.orange,
                        ),
                        const SizedBox(height: 12),
                        const Text(
                          'Sign in to track live orders',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                            color: RuvoColors.text,
                          ),
                        ),
                        const SizedBox(height: 6),
                        const Text(
                          'Browse the full menu freely. Sign in once when you are ready to place or track orders.',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 13, color: RuvoColors.muted),
                        ),
                        if (widget.onSignInRequested != null) ...[
                          const SizedBox(height: 16),
                          FilledButton(
                            onPressed: widget.onSignInRequested,
                            child: const Text('Sign In / Create Account'),
                          ),
                        ],
                      ],
                    ),
                  ),
                )
              : (_visitedOrdersTab
                    ? _OrderList(
                        key: _orderListKey,
                        token: widget.token,
                        request: widget.request,
                      )
                    : const SizedBox.shrink()),
          ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
            children: [
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: RuvoColors.white,
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(color: RuvoColors.cardBorder),
                ),
                child: Column(
                  children: [
                    Container(
                      width: 58,
                      height: 58,
                      decoration: const BoxDecoration(
                        color: RuvoColors.orange,
                        shape: BoxShape.circle,
                      ),
                      alignment: Alignment.center,
                      child: const Icon(
                        Icons.person_rounded,
                        size: 28,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      (widget.customerName != null &&
                              widget.customerName!.trim().isNotEmpty)
                          ? widget.customerName!.trim()
                          : 'RUVO Account',
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w900,
                        color: RuvoColors.text,
                      ),
                    ),
                    const SizedBox(height: 2),
                    if (widget.customerPhone != null &&
                        widget.customerPhone!.trim().isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          widget.customerPhone!.trim().startsWith('+')
                              ? widget.customerPhone!.trim()
                              : '+${widget.customerPhone!.trim()}',
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: RuvoColors.text,
                          ),
                        ),
                      ),
                    if (widget.customerEmail != null &&
                        widget.customerEmail!.trim().isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          widget.customerEmail!.trim(),
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: RuvoColors.muted,
                          ),
                        ),
                      ),
                    const SizedBox(height: 4),
                    Text(
                      _isGuest
                          ? 'Browsing as Guest · Sign in to order'
                          : 'Verified Customer · Instant 1-Tap Ordering',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: RuvoColors.muted,
                      ),
                    ),
                    if (_isGuest && widget.onSignInRequested != null) ...[
                      const SizedBox(height: 14),
                      FilledButton(
                        onPressed: widget.onSignInRequested,
                        child: const Text('Sign In / Create Account'),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 12),
              const RuvoRingSettingsCard(role: 'customer'),
              if (widget.onSignOut case final VoidCallback signOut) ...[
                const SizedBox(height: 12),
                Material(
                  color: RuvoColors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20),
                    side: const BorderSide(color: RuvoColors.cardBorder),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: ListTile(
                    leading: const Icon(
                      Icons.logout_rounded,
                      color: Colors.redAccent,
                    ),
                    title: const Text(
                      'Sign out',
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        color: Colors.redAccent,
                      ),
                    ),
                    onTap: () => _confirmSignOut(signOut),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

class _StyleADishGridTile extends StatefulWidget {
  const _StyleADishGridTile({
    super.key,
    required this.dish,
    required this.resolvePhotoPath,
    required this.quantities,
    required this.changeQuantity,
    this.riderOffline = false,
    this.riderBadge,
    this.cartSummary,
    this.isGuest = false,
    this.onOpenCheckout,
  });

  final _MenuDish dish;
  final String Function(String) resolvePhotoPath;
  final Map<int, int> quantities;
  final void Function(int, int) changeQuantity;
  final bool riderOffline;
  final String? riderBadge;
  final ({int count, int total}) Function()? cartSummary;
  final bool isGuest;
  final VoidCallback? onOpenCheckout;

  @override
  State<_StyleADishGridTile> createState() => _StyleADishGridTileState();
}

class _StyleADishGridTileState extends State<_StyleADishGridTile> {
  int _selectedIdx = 0;

  @override
  Widget build(BuildContext context) {
    final variants = widget.dish.variants;
    final safeIdx = _selectedIdx < variants.length ? _selectedIdx : 0;
    final active = variants[safeIdx];
    final activeId = active['id'] as int;
    final activeQty = widget.quantities[activeId] ?? 0;
    final available = active['available'] == true;
    final blocked = widget.riderOffline || !available;

    String? photo = _photoUrl(active, widget.resolvePhotoPath);
    if (photo == null) {
      for (final v in variants) {
        photo = _photoUrl(v, widget.resolvePhotoPath);
        if (photo != null) break;
      }
    }

    Widget fallbackArt() => Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFFFF3E8), Color(0xFFFFE4CC)],
        ),
      ),
      alignment: Alignment.center,
      child: const Icon(
        Icons.restaurant_rounded,
        size: 32,
        color: RuvoColors.orangeDark,
      ),
    );

    void openDetails() {
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        backgroundColor: RuvoColors.white,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setSheetState) {
            final cur = variants[_selectedIdx < variants.length ? _selectedIdx : 0];
            final curId = cur['id'] as int;
            final curQty = widget.quantities[curId] ?? 0;
            final curPrice = (cur['price'] as num?)?.round() ?? 0;
            final curBlocked = widget.riderOffline || cur['available'] != true;
            final summary = widget.cartSummary?.call() ??
                (count: curQty, total: curPrice * curQty);
            final showCheckoutCta =
                !curBlocked && summary.count > 0 && widget.onOpenCheckout != null;
            return SafeArea(
              top: false,
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(18, 4, 18, 28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(18),
                      child: SizedBox(
                        height: 190,
                        child: photo != null
                            ? ruvoMenuPhoto(
                                photo,
                                fit: BoxFit.cover,
                                cacheWidth: 420,
                                errorBuilder: (_, _, _) => fallbackArt(),
                              )
                            : fallbackArt(),
                      ),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      widget.dish.name,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w900,
                        color: RuvoColors.text,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      [
                        ?widget.dish.dinner?.category,
                        ?widget.riderBadge,
                      ].join(' · '),
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: RuvoColors.muted,
                      ),
                    ),
                    if (variants.length > 1) ...[
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (var i = 0; i < variants.length; i++)
                            ChoiceChip(
                              label: Text(
                                '${_dinnerDetails(variants[i])?.portion ?? 'Option ${i + 1}'} · Rs. ${(variants[i]['price'] as num?)?.round() ?? 0}',
                              ),
                              selected: i == _selectedIdx,
                              onSelected: (_) {
                                setState(() => _selectedIdx = i);
                                setSheetState(() {});
                              },
                            ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 16),
                    Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 12,
                      runSpacing: 10,
                      children: [
                        Text(
                          'Rs. $curPrice',
                          style: const TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w900,
                            color: RuvoColors.text,
                          ),
                        ),
                        if (curBlocked)
                          const Text(
                            'Unavailable',
                            style: TextStyle(
                              fontWeight: FontWeight.w800,
                              color: RuvoColors.muted,
                            ),
                          )
                        else if (curQty <= 0)
                          FilledButton.icon(
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(0, 44),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 10,
                              ),
                            ),
                            onPressed: () {
                              widget.changeQuantity(curId, 1);
                              setSheetState(() {});
                            },
                            icon: const Icon(Icons.add_rounded, size: 18),
                            label: const Text('Add to cart'),
                          )
                        else
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton.filledTonal(
                                onPressed: () {
                                  widget.changeQuantity(curId, -1);
                                  setSheetState(() {});
                                },
                                icon: const Icon(Icons.remove_rounded),
                              ),
                              Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 12),
                                child: Text(
                                  '$curQty',
                                  style: const TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                              ),
                              IconButton.filled(
                                onPressed: () {
                                  widget.changeQuantity(curId, 1);
                                  setSheetState(() {});
                                },
                                icon: const Icon(Icons.add_rounded),
                              ),
                            ],
                          ),
                      ],
                    ),
                    if (showCheckoutCta) ...[
                      const SizedBox(height: 16),
                      SizedBox(
                        height: 50,
                        child: FilledButton(
                          style: FilledButton.styleFrom(
                            backgroundColor: RuvoColors.orange,
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          onPressed: () {
                            Navigator.of(ctx).pop();
                            widget.onOpenCheckout?.call();
                          },
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              const Icon(Icons.shopping_bag_rounded, size: 18),
                              const SizedBox(width: 8),
                              Flexible(
                                child: Text(
                                  widget.isGuest
                                      ? 'Sign in to Checkout · ${summary.count} · ${_price(summary.total)}'
                                      : 'View Cart & Checkout · ${summary.count} · ${_price(summary.total)}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w800,
                                    fontSize: 14,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              const Icon(Icons.arrow_forward_rounded, size: 18),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        ),
      );
    }

    return Opacity(
      opacity: blocked ? 0.65 : 1.0,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: openDetails,
        child: Container(
          decoration: BoxDecoration(
            color: RuvoColors.white,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: RuvoColors.cardBorder),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.04),
                blurRadius: 8,
                offset: const Offset(0, 3),
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (photo != null)
                      ruvoMenuPhoto(
                        photo,
                        fit: BoxFit.cover,
                        cacheWidth: 260,
                        gaplessPlayback: true,
                        filterQuality: FilterQuality.low,
                        loadingBuilder: (context, child, progress) {
                          if (progress == null) return child;
                          return fallbackArt();
                        },
                        errorBuilder: (_, _, _) => fallbackArt(),
                      )
                    else
                      fallbackArt(),
                  // Floating price pill (top-left, with strikethrough original price on offers)
                  Positioned(
                    top: 8,
                    left: 8,
                    child: (() {
                      final activePrice = (active['price'] as num?)?.round() ?? 0;
                      final origPrice =
                          (active['original_price'] as num?)?.round();
                      final hasDiscount =
                          origPrice != null && origPrice > activePrice;
                      return Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: hasDiscount
                              ? RuvoColors.orangeDark.withValues(alpha: 0.94)
                              : RuvoColors.darkDock.withValues(alpha: 0.84),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _price(active['price']),
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                            if (hasDiscount) ...[
                              const SizedBox(width: 4),
                              Text(
                                'Rs. $origPrice',
                                style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.78),
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w700,
                                  decoration: TextDecoration.lineThrough,
                                  decorationColor: Colors.white,
                                ),
                              ),
                            ],
                          ],
                        ),
                      );
                    })(),
                  ),
                  if (available &&
                      (((active['offer_label'] as String?)?.trim().isNotEmpty ??
                              false) ||
                          ((active['original_price'] is num) &&
                              (active['original_price'] as num) >
                                  ((active['price'] as num?) ?? 0))))
                    Positioned(
                      bottom: 8,
                      left: 8,
                      child: (() {
                        final activePrice =
                            (active['price'] as num?)?.round() ?? 0;
                        final origPrice =
                            (active['original_price'] as num?)?.round();
                        final customLabel =
                            (active['offer_label'] as String?)?.trim() ?? '';
                        final pct = (origPrice != null && origPrice > activePrice)
                            ? (((origPrice - activePrice) * 100) / origPrice)
                                .round()
                            : 0;
                        final badgeText = customLabel.isNotEmpty
                            ? (pct > 0 ? '$customLabel · $pct% OFF' : customLabel)
                            : '$pct% OFF';
                        return Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFFFEF3C7),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: const Color(0xFFF59E0B)),
                          ),
                          child: Text(
                            badgeText,
                            style: const TextStyle(
                              color: Color(0xFF92400E),
                              fontSize: 9.5,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                        );
                      })(),
                    ),
                  if (available && !widget.riderOffline && widget.dish.sold > 0)
                    Positioned(
                      top: 8,
                      right: 8,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.92),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          '🔥 ${widget.dish.sold} sold',
                          style: const TextStyle(
                            color: RuvoColors.orangeDark,
                            fontSize: 9,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                    ),
                  if (!available)
                    Container(
                      color: Colors.black.withValues(alpha: 0.62),
                      alignment: Alignment.center,
                      child: const Text(
                        'SOLD OUT',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 0.6,
                        ),
                      ),
                    )
                  else if (widget.riderOffline)
                    Positioned(
                      top: 8,
                      right: 8,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFFDC2626),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: const Text(
                          'Offline',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 9,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                    )
                  else
                    Positioned(
                      bottom: 8,
                      right: 8,
                      child: activeQty == 0
                          ? Material(
                              color: Colors.white,
                              shape: const CircleBorder(),
                              elevation: 3,
                              child: InkWell(
                                customBorder: const CircleBorder(),
                                onTap: () => widget.changeQuantity(activeId, 1),
                                child: const SizedBox(
                                  width: 34,
                                  height: 34,
                                  child: Tooltip(
                                    message: 'Add',
                                    child: Icon(
                                      Icons.add_rounded,
                                      size: 20,
                                      color: RuvoColors.orange,
                                    ),
                                  ),
                                ),
                              ),
                            )
                          : Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: RuvoColors.orange,
                                borderRadius: BorderRadius.circular(999),
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withValues(alpha: 0.2),
                                    blurRadius: 6,
                                    offset: const Offset(0, 2),
                                  ),
                                ],
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  InkWell(
                                    onTap: () =>
                                        widget.changeQuantity(activeId, -1),
                                    child: const Padding(
                                      padding: EdgeInsets.symmetric(
                                        horizontal: 4,
                                        vertical: 2,
                                      ),
                                      child: Icon(
                                        Icons.remove_rounded,
                                        size: 16,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ),
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 4,
                                    ),
                                    child: Text(
                                      '$activeQty',
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w900,
                                      ),
                                    ),
                                  ),
                                  InkWell(
                                    onTap: () =>
                                        widget.changeQuantity(activeId, 1),
                                    child: const Padding(
                                      padding: EdgeInsets.symmetric(
                                        horizontal: 4,
                                        vertical: 2,
                                      ),
                                      child: Icon(
                                        Icons.add_rounded,
                                        size: 16,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                    ),
                  if (widget.riderBadge != null)
                    Positioned(
                      left: 6,
                      bottom: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.72),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          widget.riderBadge!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 10,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(9, 8, 9, 9),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    height: 32,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        widget.dish.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12.5,
                          height: 1.2,
                          fontWeight: FontWeight.w800,
                          color: RuvoColors.text,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  if (variants.length > 1)
                    SizedBox(
                      height: 24,
                      child: Row(
                        children: [
                          for (var i = 0; i < variants.length; i++) ...[
                            if (i > 0) const SizedBox(width: 5),
                            Expanded(
                              child: InkWell(
                                borderRadius: BorderRadius.circular(8),
                                onTap: () => setState(() => _selectedIdx = i),
                                child: Container(
                                  height: 24,
                                  decoration: BoxDecoration(
                                    color: i == safeIdx
                                        ? RuvoColors.orangeSoft
                                        : RuvoColors.surfaceTint,
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(
                                      color: i == safeIdx
                                          ? RuvoColors.orange
                                          : Colors.transparent,
                                    ),
                                  ),
                                  alignment: Alignment.center,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 4,
                                  ),
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Text(
                                      _dinnerDetails(variants[i])?.portion ??
                                          'Option ${i + 1}',
                                      maxLines: 1,
                                      softWrap: false,
                                      style: TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w800,
                                        color: i == safeIdx
                                            ? RuvoColors.orangeDark
                                            : RuvoColors.muted,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    )
                  else
                    Container(
                      height: 24,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      decoration: BoxDecoration(
                        color: RuvoColors.surfaceTint,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      alignment: Alignment.centerLeft,
                      child: Text(
                        widget.dish.dinner?.category ??
                            (active['seller_name'] as String? ?? 'Fresh dish'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: RuvoColors.muted,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
      ),
    );
  }
}

bool _itemHasLiveOffer(Map<String, dynamic> item) {
  final nowUtc = DateTime.now().toUtc();
  final rawStart = item['offer_starts_at'];
  if (rawStart is String && rawStart.isNotEmpty) {
    final start = DateTime.tryParse(rawStart);
    if (start != null && start.isAfter(nowUtc)) return false;
  }
  final rawExp = item['offer_expires_at'];
  if (rawExp is String && rawExp.isNotEmpty) {
    final exp = DateTime.tryParse(rawExp);
    if (exp != null && exp.isBefore(nowUtc)) return false;
  }
  final price = (item['price'] as num?)?.round() ?? 0;
  final orig = (item['original_price'] as num?)?.round();
  final label = (item['offer_label'] as String?)?.trim() ?? '';
  return (orig != null && orig > price) || label.isNotEmpty;
}

class _RuvoHotDealsCarousel extends StatefulWidget {
  const _RuvoHotDealsCarousel({
    required this.items,
    required this.quantities,
    required this.riderOffline,
    required this.resolvePhotoPath,
    required this.onChangeQuantity,
    required this.onSeeAll,
  });

  final List<Map<String, dynamic>> items;
  final Map<int, int> quantities;
  final bool riderOffline;
  final String Function(String) resolvePhotoPath;
  final void Function(int id, int delta) onChangeQuantity;
  final VoidCallback onSeeAll;

  @override
  State<_RuvoHotDealsCarousel> createState() => _RuvoHotDealsCarouselState();
}

class _RuvoHotDealsCarouselState extends State<_RuvoHotDealsCarousel> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  String? _countdownText(Object? rawIso) {
    if (rawIso is! String || rawIso.isEmpty) return null;
    final exp = DateTime.tryParse(rawIso)?.toLocal();
    if (exp == null) return null;
    final diff = exp.difference(DateTime.now());
    if (diff.isNegative) return null;
    if (diff.inDays >= 1) {
      final h = diff.inHours % 24;
      return '${diff.inDays}d ${h}h left';
    }
    final h = diff.inHours.toString().padLeft(2, '0');
    final m = (diff.inMinutes % 60).toString().padLeft(2, '0');
    final s = (diff.inSeconds % 60).toString().padLeft(2, '0');
    return '$h:$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final live = widget.items.where(_itemHasLiveOffer).toList();
    if (live.isEmpty) return const SizedBox.shrink();

    DateTime? soonest;
    String? soonestIso;
    for (final item in live) {
      final iso = item['offer_expires_at'];
      if (iso is String && iso.isNotEmpty) {
        final dt = DateTime.tryParse(iso);
        if (dt != null && (soonest == null || dt.isBefore(soonest))) {
          soonest = dt;
          soonestIso = iso;
        }
      }
    }
    final headerTimer = _countdownText(soonestIso);

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 12, 0, 12),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF141419), Color(0xFF28160E)],
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: RuvoColors.orange.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Row(
              children: [
                const Icon(
                  Icons.local_fire_department_rounded,
                  color: Color(0xFFF59E0B),
                  size: 18,
                ),
                const SizedBox(width: 5),
                const Expanded(
                  child: Text(
                    'Hot Deals',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.w900,
                      letterSpacing: -0.2,
                    ),
                  ),
                ),
                if (headerTimer != null)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: RuvoColors.orange.withValues(alpha: 0.22),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: RuvoColors.orange.withValues(alpha: 0.6),
                      ),
                    ),
                    child: Text(
                      '⏱ $headerTimer',
                      style: const TextStyle(
                        color: Color(0xFFFDE68A),
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                const SizedBox(width: 6),
                InkWell(
                  onTap: widget.onSeeAll,
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                    child: Text(
                      'See all →',
                      style: TextStyle(
                        color: RuvoColors.orange,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 124,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(right: 12),
              itemCount: live.length,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (context, index) {
                final item = live[index];
                final id = item['id'] as int;
                final qty = widget.quantities[id] ?? 0;
                final price = (item['price'] as num?)?.round() ?? 0;
                final orig = (item['original_price'] as num?)?.round();
                final hasDisc = orig != null && orig > price;
                final savings = hasDisc ? orig - price : 0;
                final badge = (item['offer_label'] as String?)?.trim() ?? '';
                final details = _dinnerDetails(item);
                final title = details?.dish ?? cleanRuvoDishName(item['name']);
                final portion = details?.portion;
                final photo = item['photo'] as String? ?? '';
                final itemTimer = _countdownText(item['offer_expires_at']);
                return Container(
                  width: 290,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1F1F27),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.1),
                    ),
                  ),
                  child: Row(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: SizedBox(
                          width: 92,
                          height: 92,
                          child: photo.startsWith('data:image/')
                              ? (() {
                                  try {
                                    final comma = photo.indexOf(',');
                                    if (comma > 0) {
                                      return Image.memory(
                                        base64Decode(
                                          photo.substring(comma + 1),
                                        ),
                                        fit: BoxFit.cover,
                                        cacheWidth: 220,
                                        errorBuilder: (_, _, _) => Container(
                                          color: const Color(0xFF2B2B36),
                                          alignment: Alignment.center,
                                          child: const Icon(
                                            Icons.restaurant_rounded,
                                            color: Colors.white54,
                                          ),
                                        ),
                                      );
                                    }
                                  } catch (_) {}
                                  return Container(
                                    color: const Color(0xFF2B2B36),
                                    alignment: Alignment.center,
                                    child: const Icon(
                                      Icons.restaurant_rounded,
                                      color: Colors.white54,
                                    ),
                                  );
                                })()
                              : photo.isNotEmpty
                                  ? ruvoMenuPhoto(
                                      widget.resolvePhotoPath(photo),
                                      fit: BoxFit.cover,
                                      cacheWidth: 220,
                                      errorBuilder: (_, _, _) => Container(
                                        color: const Color(0xFF2B2B36),
                                        alignment: Alignment.center,
                                        child: const Icon(
                                          Icons.restaurant_rounded,
                                          color: Colors.white54,
                                        ),
                                      ),
                                    )
                                  : Container(
                                      color: const Color(0xFF2B2B36),
                                      alignment: Alignment.center,
                                      child: const Icon(
                                        Icons.restaurant_rounded,
                                        color: Colors.white54,
                                      ),
                                    ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFFFEF3C7),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      hasDisc
                                          ? 'SAVE Rs. $savings'
                                          : (badge.isNotEmpty
                                              ? badge
                                              : "Today's Offer"),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Color(0xFF92400E),
                                        fontSize: 9.5,
                                        fontWeight: FontWeight.w900,
                                      ),
                                    ),
                                  ),
                                ),
                                if (itemTimer != null) ...[
                                  const SizedBox(width: 4),
                                  Text(
                                    itemTimer,
                                    style: TextStyle(
                                      color: Colors.white.withValues(
                                        alpha: 0.65,
                                      ),
                                      fontSize: 9.5,
                                      fontWeight: FontWeight.w700,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            if (portion != null &&
                                portion != 'Single serving')
                              Text(
                                portion,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.62),
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            const Spacer(),
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (hasDisc)
                                        Text(
                                          'Rs. $orig',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: Colors.white.withValues(
                                              alpha: 0.5,
                                            ),
                                            fontSize: 10,
                                            fontWeight: FontWeight.w700,
                                            decoration:
                                                TextDecoration.lineThrough,
                                            decorationColor: Colors.white54,
                                          ),
                                        ),
                                      Text(
                                        'Rs. $price',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          color: Color(0xFFFF8533),
                                          fontSize: 14,
                                          fontWeight: FontWeight.w900,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 6),
                                if (!widget.riderOffline)
                                  qty == 0
                                      ? InkWell(
                                          onTap: () =>
                                              widget.onChangeQuantity(id, 1),
                                          borderRadius: BorderRadius.circular(
                                            999,
                                          ),
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 10,
                                              vertical: 4,
                                            ),
                                            decoration: BoxDecoration(
                                              color: RuvoColors.orange,
                                              borderRadius:
                                                  BorderRadius.circular(999),
                                            ),
                                            child: const Text(
                                              'Grab +',
                                              style: TextStyle(
                                                color: Colors.white,
                                                fontSize: 11,
                                                fontWeight: FontWeight.w900,
                                              ),
                                            ),
                                          ),
                                        )
                                      : Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 5,
                                            vertical: 2,
                                          ),
                                          decoration: BoxDecoration(
                                            color: RuvoColors.orange,
                                            borderRadius: BorderRadius.circular(
                                              999,
                                            ),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              InkWell(
                                                onTap: () => widget
                                                    .onChangeQuantity(id, -1),
                                                child: const Icon(
                                                  Icons.remove_rounded,
                                                  size: 14,
                                                  color: Colors.white,
                                                ),
                                              ),
                                              Padding(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                      horizontal: 5,
                                                    ),
                                                child: Text(
                                                  '$qty',
                                                  style: const TextStyle(
                                                    color: Colors.white,
                                                    fontSize: 11,
                                                    fontWeight: FontWeight.w900,
                                                  ),
                                                ),
                                              ),
                                              InkWell(
                                                onTap: () => widget
                                                    .onChangeQuantity(id, 1),
                                                child: const Icon(
                                                  Icons.add_rounded,
                                                  size: 14,
                                                  color: Colors.white,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _CategoryPill extends StatelessWidget {
  const _CategoryPill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Material(
        color: selected ? RuvoColors.darkDock : RuvoColors.white,
        borderRadius: BorderRadius.circular(24),
        child: InkWell(
          borderRadius: BorderRadius.circular(24),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(24),
              border: Border.all(
                color: selected ? RuvoColors.darkDock : RuvoColors.cardBorder,
              ),
            ),
            child: Center(
              child: Text(
                label,
                style: TextStyle(
                  fontFamily: ruvoFontFamily,
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: selected ? Colors.white : RuvoColors.text,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _FoodCheckout extends StatefulWidget {
  const _FoodCheckout({
    required this.request,
    required this.token,
    required this.locate,
    required this.pickLocation,
    required this.items,
    required this.quantities,
    this.allMenuItems = const [],
    this.resolvePhotoPath,
    this.driverId,
    this.driverName,
    this.initialDriverStatus,
    this.driverOrderCutoffAt,
    this.driverAvailabilityUpdatedAt,
    required this.deliveryFee,
    this.initialNote,
    this.sellerDriverIds = const [],
    this.sellerDriversMeta = const {},
    this.savedDelivery,
    this.deliveryStorageKey,
    this.onSaveCombo,
  });

  final FoodRequest request;
  final String token;
  final FoodLocation locate;
  final FoodMapPicker? pickLocation;
  final List<Map<String, dynamic>> items;
  final List<Map<String, dynamic>> allMenuItems;
  final String Function(String)? resolvePhotoPath;
  final Map<String, dynamic>? savedDelivery;
  final String? deliveryStorageKey;
  final Map<int, int> quantities;
  final int? driverId;
  final String? driverName;
  final String? initialDriverStatus;
  final String? driverOrderCutoffAt;
  final String? driverAvailabilityUpdatedAt;
  final int deliveryFee;
  final String? initialNote;
  final List<int> sellerDriverIds;
  final Map<int, Map<String, dynamic>> sellerDriversMeta;
  final Future<void> Function(SavedFoodCombo combo)? onSaveCombo;

  @override
  State<_FoodCheckout> createState() => _FoodCheckoutState();
}

class _FoodCheckoutState extends State<_FoodCheckout> {
  final _form = GlobalKey<FormState>();
  late final _address = TextEditingController(
    text: widget.savedDelivery?['address'] as String?,
  );
  late final _note = TextEditingController(text: widget.initialNote ?? '');
  late double? _latitude = (widget.savedDelivery?['latitude'] as num?)
      ?.toDouble();
  late double? _longitude = (widget.savedDelivery?['longitude'] as num?)
      ?.toDouble();
  late bool _usingSavedPin = _latitude != null && _longitude != null;
  bool _locating = false;
  bool _ordering = false;
  String? _requestKey;
  late String? _liveDriverStatus = widget.initialDriverStatus;
  bool _allSellerDriversUnavailable = false;
  StreamSubscription<Map<int, Map<String, dynamic>>>? _ridersLiveSub;

  String? get _checkoutBlockedReason {
    if (widget.driverId != null &&
        _liveDriverStatus != null &&
        _liveDriverStatus != 'available') {
      final name = widget.driverName ?? 'This rider';
      final label = switch (_liveDriverStatus) {
        'busy' => 'Busy',
        'break_time' => 'On break',
        _ => 'Offline',
      };
      return '$name is currently $label and cannot accept orders right now.';
    }
    if (widget.driverId == null && _allSellerDriversUnavailable) {
      return 'All riders for this kitchen are currently unavailable.';
    }
    return null;
  }

  DateTime? _parseTs(Object? raw) {
    if (raw is DateTime) return raw.toUtc();
    if (raw is String && raw.isNotEmpty) return DateTime.tryParse(raw)?.toUtc();
    try {
      final dynamic dyn = raw;
      final dt = dyn?.toDate();
      if (dt is DateTime) return dt.toUtc();
    } catch (_) {}
    return null;
  }

  String _resolveCheckoutLiveStatus(
    Map<String, dynamic> live, {
    String? backendStatus,
    String? orderCutoffAt,
    String? backendUpdatedAt,
  }) {
    final nowUtc = DateTime.now().toUtc();
    final cutoffUtc = _parseTs(orderCutoffAt);
    if (cutoffUtc != null && !cutoffUtc.isAfter(nowUtc)) {
      return 'unavailable';
    }
    final liveUpdatedUtc = _parseTs(live['updated_at']);
    final backendUpdatedUtc = _parseTs(backendUpdatedAt);
    if (backendStatus != null &&
        liveUpdatedUtc != null &&
        backendUpdatedUtc != null &&
        liveUpdatedUtc.isBefore(backendUpdatedUtc)) {
      return backendStatus;
    }
    var status = (live['status'] as String?) ?? backendStatus ?? 'available';
    if (status == 'break_time' || status == 'unavailable') {
      final returnUtc = _parseTs(live['return_at']);
      if (returnUtc != null && !returnUtc.isAfter(nowUtc)) {
        status = 'available';
      }
    }
    return status;
  }

  @override
  void initState() {
    super.initState();
    _ridersLiveSub = RuvoFirebase.streamLiveRiders().listen((liveMap) {
      if (!mounted) return;
      if (widget.driverId case final did?) {
        final live = liveMap[did];
        if (live != null && live['status'] is String) {
          final resolved = _resolveCheckoutLiveStatus(
            live,
            backendStatus: widget.initialDriverStatus,
            orderCutoffAt: widget.driverOrderCutoffAt,
            backendUpdatedAt: widget.driverAvailabilityUpdatedAt,
          );
          setState(() => _liveDriverStatus = resolved);
        }
      } else if (widget.sellerDriverIds.isNotEmpty) {
        final tracked = <String?>[];
        for (final did in widget.sellerDriverIds) {
          final live = liveMap[did];
          if (live != null) {
            final meta = widget.sellerDriversMeta[did];
            tracked.add(
              _resolveCheckoutLiveStatus(
                live,
                backendStatus: meta?['availability'] as String?,
                orderCutoffAt: meta?['order_cutoff_at'] as String?,
                backendUpdatedAt: meta?['availability_updated_at'] as String?,
              ),
            );
          }
        }
        if (tracked.length == widget.sellerDriverIds.length) {
          final anyFree = tracked.any((s) => s == null || s == 'available');
          setState(() => _allSellerDriversUnavailable = !anyFree);
        }
      }
    });
  }

  @override
  void dispose() {
    unawaited(_ridersLiveSub?.cancel());
    _address.dispose();
    _note.dispose();
    super.dispose();
  }

  int _locationRequest = 0;
  String? _locationMessage;

  void _cancelLocation() {
    _locationRequest++;
    _locating = false;
    _locationMessage = null;
  }

  Future<void> _applyLocation(
    Future<Map<String, Object?>?> Function() locate,
  ) async {
    final request = ++_locationRequest;
    final previousAddress = _address.text;
    setState(() {
      _locating = true;
      _locationMessage = null;
    });
    try {
      final location = await locate();
      if (!mounted ||
          request != _locationRequest ||
          location == null ||
          _address.text != previousAddress) {
        return;
      }
      final address = location['address'];
      _usingSavedPin = false;
      _latitude = (location['latitude'] as num?)?.toDouble();
      _longitude = (location['longitude'] as num?)?.toDouble();
      _requestKey = null;
      if (address is String && address.trim().isNotEmpty) {
        _address.text = address;
        _locationMessage = locationAddressHint(location);
      } else if (_latitude != null && _longitude != null) {
        if (canFillPinCoordinates(previousAddress)) {
          _address.text = '${_latitude!.toStringAsFixed(6)}, ${_longitude!.toStringAsFixed(6)}';
        }
        _locationMessage = 'Delivery pin selected. You can add a landmark.';
      } else {
        _locationMessage =
            'Location unavailable. Enter your address or choose a map pin.';
      }
    } on FormatException catch (error) {
      if (mounted && request == _locationRequest) {
        _locationMessage =
            '${error.message} Enter your address or choose a map pin.';
      }
    } catch (_) {
      if (mounted && request == _locationRequest) {
        _locationMessage =
            'Location unavailable. Enter your address or choose a map pin.';
      }
    } finally {
      if (mounted && request == _locationRequest) {
        setState(() => _locating = false);
      }
    }
  }

  bool get _hasItems =>
      widget.quantities.values.any((quantity) => quantity > 0);

  List<Map<String, dynamic>> get _activeCatalog {
    final byId = <int, Map<String, dynamic>>{};
    for (final item in widget.items) {
      if (item['id'] case final int id) byId[id] = item;
    }
    for (final item in widget.allMenuItems) {
      if (item['id'] case final int id) byId.putIfAbsent(id, () => item);
    }
    return [
      for (final entry in widget.quantities.entries)
        if (entry.value >= 0 && byId[entry.key] != null) byId[entry.key]!,
    ];
  }

  String _canonCheckoutDish(String raw) => raw
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceAll(RegExp(r'\bkotht?hu\b|\bkottu\b'), 'kotthu')
      .replaceAll(RegExp(r'\broti\b'), 'rotti')
      .replaceAll(RegExp(r'\b(?:parota|parata|paratha|paratta|porotta)\b'), 'parotta');

  List<Map<String, dynamic>> _siblingPortions(Map<String, dynamic> item) {
    final details = _dinnerDetails(item);
    if (details == null || widget.allMenuItems.isEmpty) return const [];
    final sellerId = item['seller_id'];
    final targetDish = _canonCheckoutDish(details.dish);
    final targetCat = _canonCheckoutDish(details.category);
    final byPortion = <String, Map<String, dynamic>>{};
    for (final other in widget.allMenuItems) {
      if (other['seller_id'] != sellerId || other['available'] != true) {
        continue;
      }
      final od = _dinnerDetails(other);
      if (od == null) continue;
      if (_canonCheckoutDish(od.dish) != targetDish ||
          _canonCheckoutDish(od.category) != targetCat) {
        continue;
      }
      final pKey = od.portion.trim().toLowerCase();
      final prev = byPortion[pKey];
      if (prev == null ||
          ((other['price'] as num?)?.toInt() ?? 1 << 30) <
              ((prev['price'] as num?)?.toInt() ?? 1 << 30)) {
        byPortion[pKey] = other;
      }
    }
    final siblings = byPortion.values.toList();
    return siblings.length > 1 ? siblings : const [];
  }

  void _changeQuantity(int id, int quantity) {
    if (quantity > 20) {
      _notice(context, 'You can order up to 20 of each dish.');
      return;
    }
    setState(() {
      _requestKey = null;
      widget.quantities[id] = quantity.clamp(0, 20);
    });
  }

  void _removeItem(int id) {
    setState(() {
      _requestKey = null;
      widget.quantities.remove(id);
    });
  }

  void _switchPortion(int oldId, int newId) {
    if (oldId == newId) return;
    setState(() {
      _requestKey = null;
      final qty = widget.quantities.remove(oldId) ?? 0;
      if (qty > 0) {
        widget.quantities[newId] =
            ((widget.quantities[newId] ?? 0) + qty).clamp(1, 20);
      }
    });
  }

  void _clearCart() {
    setState(() {
      _requestKey = null;
      widget.quantities.clear();
    });
  }

  Future<void> _order() async {
    if (_checkoutBlockedReason case final blocked?) {
      _notice(context, blocked);
      return;
    }
    if (_ordering || !_hasItems || !_form.currentState!.validate()) {
      return;
    }
    final random = Random.secure();
    _requestKey ??= List.generate(
      24,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    setState(() {
      _cancelLocation();
      _ordering = true;
    });
    try {
      final response = await widget.request(
        '/api/food/orders',
        token: widget.token,
        body: {
          'request_key': _requestKey,
          'driver_id': ?widget.driverId,
          'quoted_delivery_fee': widget.deliveryFee,
          'items': [
            for (final item in _activeCatalog)
              if ((widget.quantities[item['id']] ?? 0) > 0)
                {
                  'id': item['id'],
                  'quantity': widget.quantities[item['id']],
                  'price': item['price'],
                },
          ],
          'address': _address.text.trim(),
          if (_note.text.trim().isNotEmpty) 'note': _note.text.trim(),
          if (_latitude != null && _longitude != null) ...{
            'latitude': _latitude,
            'longitude': _longitude,
          },
        },
      );
      final orderMap = response['order'] is Map<String, dynamic>
          ? response['order'] as Map<String, dynamic>
          : response;
      final createdId = orderMap['id'];
      final rawAssignedDriver = widget.driverId ?? orderMap['driver_id'];
      final assignedDriver = rawAssignedDriver is num
          ? rawAssignedDriver.toInt()
          : null;
      if (createdId is int) {
        unawaited(
          RuvoFirebase.publishOrderLive(
            orderId: createdId,
            status: 'pending',
            driverId: assignedDriver,
          ),
        );
      }
      if (assignedDriver != null) {
        unawaited(
          RuvoFirebase.pingRiderNewOrder(
            driverId: assignedDriver,
            driverName: widget.driverName ?? 'Rider',
          ),
        );
      } else {
        for (final did in widget.sellerDriverIds) {
          unawaited(
            RuvoFirebase.pingRiderNewOrder(
              driverId: did,
              driverName: widget.driverName ?? 'Rider',
            ),
          );
        }
      }
      unawaited(RuvoFirebase.logEvent('ruvo_place_order'));
      if (widget.deliveryStorageKey case final key?) {
        try {
          await const FlutterSecureStorage().write(
            key: key,
            value: jsonEncode({
              'address': _address.text.trim(),
              'latitude': _latitude,
              'longitude': _longitude,
            }),
          );
        } on Exception {
          // An order that reached the server remains successful.
        }
      }
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted) _notice(context, 'Could not confirm the order. $error');
    } finally {
      if (mounted) setState(() => _ordering = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final activeItems = _activeCatalog;
    final total = activeItems.fold<int>(0, (sum, item) {
      return sum +
          ((item['price'] as num?)?.round() ?? 0) *
              (widget.quantities[item['id']] ?? 0);
    });
    final totalQty = widget.quantities.values.fold<int>(0, (a, b) => a + b);
    return PopScope(
      canPop: !_ordering,
      child: Scaffold(
        backgroundColor: RuvoColors.background,
        appBar: AppBar(
          title: const Text('Your cart'),
          actions: [
            if (!_ordering && activeItems.isNotEmpty)
              TextButton.icon(
                onPressed: _clearCart,
                icon: const Icon(
                  Icons.delete_sweep_outlined,
                  size: 18,
                  color: Color(0xFFDC2626),
                ),
                label: const Text(
                  'Clear',
                  style: TextStyle(
                    color: Color(0xFFDC2626),
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
          ],
        ),
        body: Form(
          key: _form,
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      totalQty > 0
                          ? '$totalQty item${totalQty == 1 ? '' : 's'} in cart'
                          : 'Your cart is empty.',
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: RuvoColors.muted,
                      ),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: _ordering
                        ? null
                        : () => Navigator.of(context).pop(false),
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: const Text('Add more'),
                  ),
                ],
              ),
              if (activeItems.isEmpty)
                Container(
                  margin: const EdgeInsets.only(top: 6, bottom: 12),
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: RuvoColors.white,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: RuvoColors.cardBorder),
                  ),
                  child: Column(
                    children: [
                      const Icon(
                        Icons.shopping_bag_outlined,
                        size: 32,
                        color: RuvoColors.muted,
                      ),
                      const SizedBox(height: 8),
                      const Text(
                        'Your cart is empty.',
                        style: TextStyle(fontWeight: FontWeight.w800),
                      ),
                      const SizedBox(height: 8),
                      FilledButton(
                        onPressed: () => Navigator.of(context).pop(false),
                        child: const Text('Browse menu'),
                      ),
                    ],
                  ),
                ),
              for (final item in activeItems)
                if (widget.quantities[item['id']] case final int quantity
                    when quantity >= 0)
                  Builder(
                    builder: (_) {
                      final id = item['id'] as int;
                      final photo = widget.resolvePhotoPath != null
                          ? _photoUrl(item, widget.resolvePhotoPath!)
                          : null;
                      final siblings = _siblingPortions(item);
                      return Container(
                        margin: const EdgeInsets.only(bottom: 10),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: RuvoColors.white,
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(color: RuvoColors.cardBorder),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                if (photo != null) ...[
                                  _DishPhoto(photo, size: 58),
                                  const SizedBox(width: 10),
                                ],
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        cleanRuvoDishName(item['name']),
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w800,
                                          fontSize: 14,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        '${_price(item['price'])} each  •  ${_price(((item['price'] as num?)?.round() ?? 0) * quantity)}',
                                        style: const TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                          color: RuvoColors.orangeDark,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                IconButton(
                                  tooltip: 'Remove item',
                                  onPressed: _ordering
                                      ? null
                                      : () => _removeItem(id),
                                  icon: const Icon(
                                    Icons.delete_outline_rounded,
                                    size: 20,
                                    color: Color(0xFFDC2626),
                                  ),
                                ),
                              ],
                            ),
                            if (siblings.isNotEmpty) ...[
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                children: [
                                  for (final sib in siblings)
                                    ChoiceChip(
                                      label: Text(
                                        '${_dinnerDetails(sib)?.portion ?? ''} · ${_price(sib['price'])}',
                                        style: const TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      selected: sib['id'] == id,
                                      onSelected: _ordering
                                          ? null
                                          : (_) => _switchPortion(
                                              id,
                                              sib['id'] as int,
                                            ),
                                    ),
                                ],
                              ),
                            ],
                            const SizedBox(height: 6),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                Container(
                                  decoration: BoxDecoration(
                                    color: RuvoColors.background,
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(
                                      color: RuvoColors.cardBorder,
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      IconButton(
                                        tooltip: 'Decrease quantity',
                                        visualDensity: VisualDensity.compact,
                                        onPressed: _ordering || quantity <= 0
                                            ? null
                                            : () => _changeQuantity(
                                                id,
                                                quantity - 1,
                                              ),
                                        icon: Icon(
                                          Icons.remove_rounded,
                                          size: 18,
                                          color: quantity <= 0
                                              ? RuvoColors.muted
                                              : RuvoColors.text,
                                        ),
                                      ),
                                      SizedBox(
                                        width: 24,
                                        child: Text(
                                          '$quantity',
                                          textAlign: TextAlign.center,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w900,
                                            fontSize: 14,
                                          ),
                                        ),
                                      ),
                                      IconButton(
                                        tooltip: 'Increase quantity',
                                        visualDensity: VisualDensity.compact,
                                        onPressed: _ordering || quantity >= 20
                                            ? null
                                            : () => _changeQuantity(
                                                id,
                                                quantity + 1,
                                              ),
                                        icon: const Icon(
                                          Icons.add_rounded,
                                          size: 18,
                                          color: RuvoColors.orange,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      );
                    },
                  ),
              const Divider(),
              if (total > 0) ...[
                Text(
                  'Total  ${_price(total + widget.deliveryFee)}',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 4),
                Text(
                  widget.deliveryFee == 0
                      ? 'Delivery included'
                      : 'Includes ${_price(widget.deliveryFee)} delivery fee',
                  style: const TextStyle(
                    color: RuvoColors.muted,
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
              ] else
                const Text(
                  'Your cart is empty. Tap "+ Add more" to add dishes.',
                  style: TextStyle(
                    color: RuvoColors.muted,
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
              const SizedBox(height: 14),
              TextField(
                controller: _note,
                onChanged: (_) => _requestKey = null,
                enabled: !_ordering,
                maxLength: 200,
                minLines: 1,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: 'Order note (optional)',
                  hintText: 'Extra spicy, no onions, call at gate',
                  counterText: '',
                  prefixIcon: Icon(Icons.edit_note_rounded),
                ),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _address,
                onChanged: (_) {
                  setState(() {
                    _requestKey = null;
                    if (_usingSavedPin) {
                      _usingSavedPin = false;
                      _latitude = null;
                      _longitude = null;
                    }
                  });
                },
                enabled: !_ordering,
                minLines: 1,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: 'Delivery address',
                  counterText: '',
                ),
                maxLength: 500,
                validator: (value) => (value?.trim().length ?? 0) < 3
                    ? 'Enter a delivery address.'
                    : null,
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: _locating || _ordering
                      ? null
                      : () => _applyLocation(widget.locate),
                  icon: const Icon(Icons.my_location),
                  label: Text(
                    _locating ? 'Finding location…' : 'Use current location',
                  ),
                ),
              ),
              if (_locationMessage case final String message)
                Semantics(liveRegion: true, child: Text(message)),
              if (_latitude != null && _longitude != null)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: () =>
                        showFoodLocation(context, _latitude!, _longitude!),
                    icon: const Icon(Icons.location_on_outlined),
                    label: const Text('View your delivery pin'),
                  ),
                ),
              if (widget.pickLocation case final FoodMapPicker pickLocation)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: _ordering
                        ? null
                        : () => _applyLocation(
                            () => pickLocation(context, _latitude, _longitude),
                          ),
                    icon: const Icon(Icons.place_outlined),
                    label: Text(
                      _latitude == null ? 'Choose map pin' : 'Adjust map pin',
                    ),
                  ),
                ),
              if (_checkoutBlockedReason case final blocked?)
                Container(
                  margin: const EdgeInsets.only(bottom: 12),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFEF2F2),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: const Color(0xFFFECACA)),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.block_rounded,
                        color: Color(0xFFDC2626),
                        size: 18,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          blocked,
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF991B1B),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              Row(
                children: [
                  if (widget.onSaveCombo != null) ...[
                    OutlinedButton.icon(
                      onPressed: _ordering || !_hasItems
                          ? null
                          : () async {
                              final defaultName = widget.items.isNotEmpty
                                  ? cleanRuvoDishName(
                                      widget.items.first['name'],
                                    )
                                  : 'My Combo';
                              final nameCtrl = TextEditingController(
                                text: defaultName,
                              );
                              final confirmed = await showDialog<String>(
                                context: context,
                                builder: (ctx) => AlertDialog(
                                  title: const Text('Save as food combo'),
                                  content: TextField(
                                    controller: nameCtrl,
                                    maxLength: 50,
                                    decoration: const InputDecoration(
                                      labelText: 'Combo name',
                                      hintText: 'e.g. My Usual Dinner',
                                    ),
                                  ),
                                  actions: [
                                    TextButton(
                                      onPressed: () => Navigator.pop(ctx),
                                      child: const Text('Cancel'),
                                    ),
                                    FilledButton(
                                      onPressed: () => Navigator.pop(
                                        ctx,
                                        nameCtrl.text.trim(),
                                      ),
                                      child: const Text('Save'),
                                    ),
                                  ],
                                ),
                              );
                              nameCtrl.dispose();
                              if (!mounted ||
                                  confirmed == null ||
                                  confirmed.isEmpty) {
                                return;
                              }
                              final comboItems = [
                                for (final it in _activeCatalog)
                                  if ((widget.quantities[it['id']] ?? 0) > 0)
                                    SavedComboItem(
                                      itemId: it['id'] as int,
                                      name: (it['name'] ?? '').toString(),
                                      quantity: widget.quantities[it['id']]!,
                                      lastPrice: it['price'] is int
                                          ? it['price'] as int
                                          : 0,
                                    ),
                              ];
                              if (comboItems.isEmpty) return;
                              final sellerId =
                                  _activeCatalog.first['seller_id'] is int
                                  ? _activeCatalog.first['seller_id'] as int
                                  : null;
                              final addr = _address.text.trim();
                              await widget.onSaveCombo!(
                                SavedFoodCombo(
                                  id: 'combo_${DateTime.now().millisecondsSinceEpoch}',
                                  name: confirmed,
                                  items: comboItems,
                                  driverId: widget.driverId,
                                  driverName: widget.driverName,
                                  sellerId: sellerId,
                                  note: _note.text.trim(),
                                  address: addr.length >= 3 ? addr : null,
                                  latitude: _latitude,
                                  longitude: _longitude,
                                ),
                              );
                              if (context.mounted) {
                                _notice(
                                  context,
                                  'Saved "$confirmed" to My Combos!',
                                );
                              }
                            },
                      icon: const Icon(Icons.favorite_border_rounded, size: 18),
                      label: const Text('Save combo'),
                    ),
                    const SizedBox(width: 10),
                  ],
                  Expanded(
                    child: FilledButton(
                      onPressed:
                          _ordering ||
                              !_hasItems ||
                              _checkoutBlockedReason != null
                          ? null
                          : _order,
                      child: Text(
                        _ordering ? 'Placing order…' : 'Place order',
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class FoodSellerScreen extends StatelessWidget {
  const FoodSellerScreen({
    super.key,
    required this.token,
    required this.request,
    required this.pickPhoto,
    this.resolvePhotoPath = _unchangedPhotoPath,
    this.onManageDrivers,
    this.onSignOut,
  });

  final String token;
  final FoodRequest request;
  final FoodPhotoPicker pickPhoto;
  final String Function(String) resolvePhotoPath;
  final VoidCallback? onManageDrivers;
  final VoidCallback? onSignOut;

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('RUVO Seller'),
          actions: [
            if (onManageDrivers != null)
              IconButton(
                tooltip: 'Manage rider access',
                icon: const Icon(Icons.group_outlined),
                onPressed: onManageDrivers,
              ),
            if (onSignOut != null)
              IconButton(
                tooltip: 'Sign out',
                icon: const Icon(Icons.logout),
                onPressed: onSignOut,
              ),
          ],
          bottom: const TabBar(
            tabs: [
              Tab(text: 'Orders'),
              Tab(text: 'Menu'),
              Tab(text: 'Sales'),
            ],
          ),
        ),
        body: TabBarView(
          children: [
            _OrderList(token: token, request: request, seller: true),
            _SellerMenu(
              token: token,
              request: request,
              pickPhoto: pickPhoto,
              resolvePhotoPath: resolvePhotoPath,
            ),
            _SellerMenu(
              token: token,
              request: request,
              pickPhoto: pickPhoto,
              resolvePhotoPath: resolvePhotoPath,
              sales: true,
            ),
          ],
        ),
      ),
    );
  }
}

class _SellerMenu extends StatefulWidget {
  const _SellerMenu({
    required this.token,
    required this.request,
    required this.pickPhoto,
    required this.resolvePhotoPath,
    this.sales = false,
  });

  final String token;
  final FoodRequest request;
  final FoodPhotoPicker pickPhoto;
  final String Function(String) resolvePhotoPath;
  final bool sales;

  @override
  State<_SellerMenu> createState() => _SellerMenuState();
}

class _SellerMenuState extends State<_SellerMenu> {
  late Future<List<Map<String, dynamic>>> _items = _load();

  Future<List<Map<String, dynamic>>> _load() async {
    final response = await widget.request(
      '/api/food/seller/menu',
      token: widget.token,
    );
    final items = _rows(response['items']);
    if (widget.sales) {
      return [...items]
        ..sort((a, b) => (b['sold'] as int).compareTo(a['sold'] as int));
    }
    return items;
  }

  void _refresh() {
    setState(() {
      _items = _load();
    });
  }

  Future<void> _edit([Map<String, dynamic>? item]) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => _DishEditor(
          token: widget.token,
          request: widget.request,
          pickPhoto: widget.pickPhoto,
          resolvePhotoPath: widget.resolvePhotoPath,
          item: item,
        ),
      ),
    );
    if (mounted && saved == true) _refresh();
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder(
      future: _items,
      builder: (context, snapshot) {
        final items = snapshot.data ?? [];
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    widget.sales ? 'Dishes sold' : 'Your menu',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                IconButton(
                  onPressed: _refresh,
                  tooltip: 'Refresh',
                  icon: const Icon(Icons.refresh),
                ),
                if (!widget.sales)
                  FilledButton.icon(
                    onPressed: _edit,
                    icon: const Icon(Icons.add),
                    label: const Text('Add item'),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            if (snapshot.connectionState != ConnectionState.done)
              const Center(child: CircularProgressIndicator())
            else if (snapshot.hasError)
              TextButton(
                onPressed: _refresh,
                child: const Text('Could not load your menu. Retry'),
              )
            else if (items.isEmpty)
              Text(
                widget.sales
                    ? 'No dish sales to show yet.'
                    : 'Add your first dish with its photo and price.',
              )
            else
              for (final item in items)
                Card(
                  child: ListTile(
                    leading: _DishPhoto(
                      _photoUrl(item, widget.resolvePhotoPath),
                      size: 52,
                    ),
                    title: Text(cleanRuvoDishName(item['name'])),
                    subtitle: Text(
                      widget.sales
                          ? '${item['sold']} sold'
                          : '${_price(item['price'])} · ${item['available'] == true ? 'Available' : 'Sold out'}',
                    ),
                    trailing: widget.sales
                        ? null
                        : const Icon(Icons.edit_outlined),
                    onTap: widget.sales ? null : () => _edit(item),
                  ),
                ),
          ],
        );
      },
    );
  }
}

class _DishEditor extends StatefulWidget {
  const _DishEditor({
    required this.token,
    required this.request,
    required this.pickPhoto,
    required this.resolvePhotoPath,
    required this.item,
  });

  final String token;
  final FoodRequest request;
  final FoodPhotoPicker pickPhoto;
  final String Function(String) resolvePhotoPath;
  final Map<String, dynamic>? item;

  @override
  State<_DishEditor> createState() => _DishEditorState();
}

class _DishEditorState extends State<_DishEditor> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(
    text: widget.item?['name'] as String?,
  );
  late final _amount = TextEditingController(
    text: widget.item?['price']?.toString(),
  );
  late final _pickupAddress = TextEditingController(
    text: widget.item?['pickup_address'] as String?,
  );
  String? _newPhoto;
  late bool _available = widget.item?['available'] != false;
  bool _picking = false;
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    _amount.dispose();
    _pickupAddress.dispose();
    super.dispose();
  }

  Future<void> _choosePhoto() async {
    setState(() => _picking = true);
    try {
      final selected = await widget.pickPhoto();
      if (mounted && selected != null) setState(() => _newPhoto = selected);
    } catch (error) {
      if (mounted) _notice(context, 'Could not open the photo. $error');
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _save() async {
    if (_saving || !_form.currentState!.validate()) {
      return;
    }
    if (widget.item == null && _newPhoto == null) {
      _notice(context, 'Choose a photo of the dish.');
      return;
    }
    setState(() => _saving = true);
    try {
      await widget.request(
        '/api/food/seller/menu',
        token: widget.token,
        body: {
          if (widget.item != null) 'id': widget.item!['id'],
          'name': _name.text.trim(),
          'price': int.parse(_amount.text.trim()),
          'pickup_address': _pickupAddress.text.trim(),
          'photo': _newPhoto,
          'available': _available,
        },
      );
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted) _notice(context, 'Could not save the dish. $error');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final savedPhoto = widget.item;
    final photo =
        _newPhoto ??
        (savedPhoto == null
            ? null
            : _photoUrl(savedPhoto, widget.resolvePhotoPath));
    return PopScope(
      canPop: !_saving,
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.item == null ? 'Add dish' : 'Edit dish'),
        ),
        body: Form(
          key: _form,
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Center(child: _DishPhoto(photo, size: 128)),
              TextButton.icon(
                onPressed: _picking || _saving ? null : _choosePhoto,
                icon: const Icon(Icons.add_a_photo_outlined),
                label: Text(
                  photo == null ? 'Choose food photo' : 'Change food photo',
                ),
              ),
              TextFormField(
                controller: _name,
                enabled: !_saving,
                maxLength: 120,
                decoration: const InputDecoration(labelText: 'Dish name'),
                validator: (value) => (value?.trim().length ?? 0) < 2
                    ? 'Enter the dish name.'
                    : null,
              ),
              TextFormField(
                controller: _amount,
                enabled: !_saving,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'Price in whole rupees',
                  prefixText: 'Rs. ',
                ),
                validator: (value) {
                  final price = int.tryParse(value?.trim() ?? '');
                  return price == null || price < 1 || price > 1000000
                      ? 'Enter a price from Rs. 1 to Rs. 1,000,000.'
                      : null;
                },
              ),
              UseCurrentPickupLocation(
                controller: _pickupAddress,
                enabled: !_saving,
              ),
              TextFormField(
                controller: _pickupAddress,
                enabled: !_saving,
                maxLength: 500,
                decoration: const InputDecoration(
                  labelText: 'Restaurant pickup address',
                ),
                validator: (value) => (value?.trim().length ?? 0) < 3
                    ? 'Enter the address riders should collect from.'
                    : null,
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(_available ? 'Available' : 'Sold out'),
                value: _available,
                onChanged: _saving
                    ? null
                    : (value) => setState(() => _available = value),
              ),
              FilledButton(
                onPressed: _saving || _picking ? null : _save,
                child: Text(_saving ? 'Saving…' : 'Save dish'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _OrderList extends StatefulWidget {
  const _OrderList({
    super.key,
    required this.token,
    required this.request,
    this.seller = false,
  });

  final String token;
  final FoodRequest request;
  final bool seller;

  @override
  State<_OrderList> createState() => _OrderListState();
}

class _OrderListState extends State<_OrderList> with WidgetsBindingObserver {
  late Future<List<Map<String, dynamic>>?> _orders = _load();
  Timer? _poll;
  bool _updating = false;
  int _requests = 0;
  List<Map<String, dynamic>>? _lastOrders;
  bool _past = false;
  bool _selecting = false;
  final Set<int> _selectedIds = <int>{};
  final Set<int> _locallyHiddenIds = <int>{};
  static const _hiddenStorage = FlutterSecureStorage();
  String get _hiddenKey {
    final uid = extractJwtUserId(widget.token);
    return uid != null
        ? 'ruvo_hidden_customer_orders_v1_$uid'
        : 'ruvo_hidden_customer_orders_v1';
  }
  String _stage = 'all';
  static const _stages = {
    'all': 'All',
    'pending': 'New',
    'accepted': 'Preparing',
    'ready': 'Ready',
  };

  final Map<int, StreamSubscription<Map<String, dynamic>?>> _liveOrderSubs = {};
  final Map<int, String> _knownOrderStatuses = {};
  final Map<int, String> _knownOrderAlerts = {};
  StreamSubscription<Object?>? _fcmSub;

  void _syncLiveOrderListeners(List<Map<String, dynamic>> orders) {
    if (!RuvoFirebase.isReady) return;
    final activeIds = <int>{};
    for (final order in orders) {
      final id = order['id'];
      final status = order['status']?.toString();
      final riderAlert = order['rider_alert']?.toString();
      if (id is int && status != null) {
        final prevAlert = _knownOrderAlerts[id];
        final hasNewAlert =
            riderAlert != null && riderAlert.isNotEmpty && prevAlert != riderAlert;
        if (riderAlert != null && riderAlert.isNotEmpty) {
          _knownOrderAlerts[id] = riderAlert;
        }
        final prev = _knownOrderStatuses[id];
        if (!widget.seller && hasNewAlert && prev != null) {
          unawaited(
            RuvoFirebase.showLocalAlert(
              id: id + 50000,
              title: status == 'cancelled'
                  ? 'Order #$id Cancelled'
                  : 'Update on Order #$id',
              body: riderAlert,
            ),
          );
        } else if (prev != null && prev != status && !widget.seller) {
          final alertBody = switch (status) {
            'accepted' => 'Kitchen & rider accepted Order #$id!',
            'ready' => 'Order #$id is ready for pickup!',
            'picked_up' => 'Your rider picked up Order #$id — on the way!',
            'delivered' => 'Order #$id has been delivered. Enjoy!',
            'cancelled' =>
                riderAlert != null && riderAlert.isNotEmpty
                    ? riderAlert
                    : 'Order #$id was cancelled.',
            _ => null,
          };
          if (alertBody != null) {
            final isRingStatus = status == 'picked_up' || status == 'delivered';
            if (isRingStatus) {
              unawaited(
                RuvoRing.playIfEnabled(
                  'customer',
                  dedupKey: 'customer_${id}_$status',
                ),
              );
            }
            // On Android, RuvoRingService posts the native ring notification for
            // ring-worthy statuses; avoid posting a second overlapping alert.
            final skipAndroidRingAlert =
                !kIsWeb &&
                defaultTargetPlatform == TargetPlatform.android &&
                isRingStatus;
            if (!skipAndroidRingAlert) {
              unawaited(
                RuvoFirebase.showLocalAlert(
                  id: id,
                  title: 'RUVO Order #$id',
                  body: alertBody,
                ),
              );
            }
          }
        }
        _knownOrderStatuses[id] = status;
        if (!const {'delivered', 'cancelled'}.contains(status)) {
          activeIds.add(id);
        }
      }
    }
    for (final staleId in _liveOrderSubs.keys.toList()) {
      if (!activeIds.contains(staleId)) {
        unawaited(_liveOrderSubs.remove(staleId)?.cancel());
      }
    }
    for (final id in activeIds) {
      _liveOrderSubs.putIfAbsent(
        id,
        () => RuvoFirebase.streamOrderLive(id).listen((data) {
          if (!mounted || data == null) return;
          final liveStatus = data['status'] as String?;
          if (liveStatus != null &&
              liveStatus != 'updated' &&
              _lastOrders != null) {
            var changed = false;
            final updated = [
              for (final o in _lastOrders!)
                if (o['id'] == id && o['status'] != liveStatus)
                  (() {
                    changed = true;
                    return {...o, 'status': liveStatus};
                  })()
                else
                  o,
            ];
            if (changed) {
              setState(() => _lastOrders = updated);
            }
          }
          _refresh();
        }),
      );
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_loadLocallyHidden());
    _fcmSub = RuvoFirebase.incomingMessages.listen((_) {
      if (mounted) _refresh();
    });
    int orderPollTick = 0;
    _poll = Timer.periodic(const Duration(seconds: 2), (_) {
      orderPollTick++;
      if (RuvoFirebase.canUseFirestore && orderPollTick % 5 != 0) return;
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      final foreground =
          lifecycle == null || lifecycle == AppLifecycleState.resumed;
      if (ModalRoute.of(context)?.isCurrent == true &&
          foreground &&
          !_updating) {
        _refresh();
      }
    });
  }

  Future<void> _loadLocallyHidden() async {
    try {
      final raw = await _hiddenStorage.read(key: _hiddenKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is List && mounted) {
        setState(() {
          _locallyHiddenIds.addAll(decoded.whereType<int>());
        });
      }
    } catch (_) {
      // Ignore storage read issues.
    }
  }

  Future<void> _saveLocallyHidden(Iterable<int> ids) async {
    _locallyHiddenIds.addAll(ids);
    try {
      await _hiddenStorage.write(
        key: _hiddenKey,
        value: jsonEncode(_locallyHiddenIds.toList()),
      );
    } catch (_) {
      // Non-fatal.
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      _refresh();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _poll?.cancel();
    unawaited(_fcmSub?.cancel());
    for (final sub in _liveOrderSubs.values) {
      unawaited(sub.cancel());
    }
    _liveOrderSubs.clear();
    super.dispose();
  }

  Future<List<Map<String, dynamic>>?> _load() async {
    _requests++;
    try {
      final response = await widget.request(
        '/api/food/orders',
        token: widget.token,
      );
      final rows = _rows(response['orders']);
      if (!mounted) return null;
      _syncLiveOrderListeners(rows);
      return rows;
    } catch (_) {
      return null;
    } finally {
      _requests--;
    }
  }

  void _refresh() {
    if (_requests == 0 && !_updating) {
      setState(() {
        _orders = _load();
      });
    }
  }

  Future<void> _changeStatus(Object? id, String status) async {
    if (_updating) return;
    setState(() => _updating = true);
    try {
      await widget.request(
        '/api/food/orders/$id/status',
        token: widget.token,
        body: {'status': status},
      );
      if (id is int) {
        unawaited(
          RuvoFirebase.publishOrderLive(orderId: id, status: status),
        );
      }
      if (mounted) {
        setState(() {
          _orders = _load();
        });
      }
    } catch (error) {
      if (mounted) _notice(context, 'Could not update the order. $error');
    } finally {
      if (mounted) setState(() => _updating = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder(
      future: _orders,
      builder: (context, snapshot) {
        if (snapshot.hasData) _lastOrders = snapshot.data;
        final orders = _lastOrders ?? [];
        if (!widget.seller) return _customerOrders(snapshot, orders);
        final visibleOrders = !widget.seller || _stage == 'all'
            ? orders
            : orders.where((order) => order['status'] == _stage).toList();
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    widget.seller ? 'Food orders' : 'Order status',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                IconButton(
                  onPressed: _refresh,
                  tooltip: 'Refresh orders',
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
            if (widget.seller && snapshot.hasData) ...[
              Container(
                padding: const EdgeInsets.all(18),
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [Color(0xFF2E1A12), Color(0xFF8B3016)],
                  ),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.restaurant_menu, color: Color(0xFFFFB087)),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        '${orders.where((order) => order['status'] == 'pending').length} awaiting acceptance',
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(color: Colors.white),
                      ),
                    ),
                  ],
                ),
              ),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final stage in _stages.entries)
                    ChoiceChip(
                      label: Text(
                        '${stage.value} · ${stage.key == 'all' ? orders.length : orders.where((order) => order['status'] == stage.key).length}',
                      ),
                      selected: _stage == stage.key,
                      onSelected: (_) => setState(() => _stage = stage.key),
                    ),
                ],
              ),
              const SizedBox(height: 12),
            ],
            if (snapshot.connectionState != ConnectionState.done &&
                _lastOrders == null)
              const Center(child: CircularProgressIndicator()),
            if (snapshot.connectionState == ConnectionState.done &&
                !snapshot.hasData)
              TextButton(
                onPressed: _refresh,
                child: Text(
                  _lastOrders == null
                      ? 'Could not load orders. Retry'
                      : 'Could not refresh. Showing last loaded orders.',
                ),
              ),
            if (_lastOrders != null && visibleOrders.isEmpty)
              Text(
                orders.isEmpty ? 'No orders yet.' : 'No orders at this stage.',
              )
            else if (_lastOrders != null)
              for (final order in visibleOrders) _orderCard(order),
          ],
        );
      },
    );
  }

  Future<void> _deletePastOrders({
    List<int>? ids,
    bool deleteAll = false,
  }) async {
    if (_updating) return;
    final targetIds = ids ?? const <int>[];
    if (!deleteAll && targetIds.isEmpty) return;
    final count = targetIds.length;
    final title = deleteAll
        ? 'Delete all past orders?'
        : count == 1
        ? 'Delete order #${targetIds.first}?'
        : 'Delete $count marked orders?';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: const Text(
          'These orders will be removed from your order history.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true || _updating) return;
    setState(() => _updating = true);
    try {
      try {
        await widget.request(
          '/api/food/orders/delete',
          token: widget.token,
          body: deleteAll ? {'delete_all': true} : {'order_ids': targetIds},
        );
      } catch (error) {
        final msg = '$error'.toLowerCase();
        if (!msg.contains('not found') && !msg.contains('404')) rethrow;
      }
      final idsToHide = deleteAll
          ? [
              for (final o in _lastOrders ?? const <Map<String, dynamic>>[])
                if (const {'delivered', 'cancelled'}.contains(o['status']) &&
                    o['id'] is int)
                  o['id'] as int,
            ]
          : targetIds;
      await _saveLocallyHidden(idsToHide);
      if (mounted) {
        setState(() {
          _selecting = false;
          _selectedIds.clear();
          _lastOrders = _lastOrders
              ?.where(
                (o) => deleteAll
                    ? !const {'delivered', 'cancelled'}.contains(o['status'])
                    : !targetIds.contains(o['id']),
              )
              .toList();
          _orders = _load();
        });
        _notice(
          context,
          deleteAll
              ? 'Deleted all past orders.'
              : count == 1
              ? 'Deleted order #${targetIds.first}.'
              : 'Deleted $count orders.',
        );
      }
    } catch (error) {
      if (mounted) _notice(context, 'Could not delete orders. $error');
    } finally {
      if (mounted) setState(() => _updating = false);
    }
  }

  Widget _customerOrders(
    AsyncSnapshot<List<Map<String, dynamic>>?> snapshot,
    List<Map<String, dynamic>> orders,
  ) {
    final visible = orders.where((order) {
      final past = const {'delivered', 'cancelled'}.contains(order['status']);
      if (past && order['id'] is int && _locallyHiddenIds.contains(order['id'])) {
        return false;
      }
      return past == _past;
    }).toList();
    final visibleIds = [
      for (final o in visible)
        if (o['id'] is int) o['id'] as int,
    ];
    final allMarked =
        visibleIds.isNotEmpty && visibleIds.every(_selectedIds.contains);
    final activeCount = orders
        .where((o) => !const {'delivered', 'cancelled'}.contains(o['status']))
        .length;
    final pastCount = orders.where((o) {
      final isPast = const {'delivered', 'cancelled'}.contains(o['status']);
      if (!isPast) return false;
      return !(o['id'] is int && _locallyHiddenIds.contains(o['id']));
    }).length;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'My food orders',
                      style: TextStyle(
                        color: RuvoColors.text,
                        fontSize: 20,
                        fontFamily: ruvoFontFamily,
                        fontWeight: FontWeight.w900,
                        letterSpacing: -0.4,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: _refresh,
                    tooltip: 'Refresh orders',
                    style: IconButton.styleFrom(
                      backgroundColor: RuvoColors.white,
                      foregroundColor: RuvoColors.text,
                      side: const BorderSide(color: RuvoColors.cardBorder),
                    ),
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: GestureDetector(
                      onTap: () => setState(() {
                        _past = false;
                        _selecting = false;
                        _selectedIds.clear();
                      }),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 160),
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        decoration: BoxDecoration(
                          color: !_past
                              ? RuvoColors.darkDock
                              : RuvoColors.white,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: !_past
                                ? RuvoColors.darkDock
                                : RuvoColors.cardBorder,
                          ),
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          'Active ($activeCount)',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                            color: !_past ? Colors.white : RuvoColors.text,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: GestureDetector(
                      onTap: () => setState(() {
                        _past = true;
                        _selecting = false;
                        _selectedIds.clear();
                      }),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 160),
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        decoration: BoxDecoration(
                          color: _past ? RuvoColors.darkDock : RuvoColors.white,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: _past
                                ? RuvoColors.darkDock
                                : RuvoColors.cardBorder,
                          ),
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          'Past ($pastCount)',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                            color: _past ? Colors.white : RuvoColors.text,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        if (_past && visibleIds.isNotEmpty)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: const BoxDecoration(
              color: RuvoColors.white,
              border: Border(bottom: BorderSide(color: RuvoColors.cardBorder)),
            ),
            child: Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              alignment: WrapAlignment.spaceBetween,
              children: [
                if (!_selecting) ...[
                  OutlinedButton.icon(
                    onPressed: _updating
                        ? null
                        : () => setState(() {
                            _selecting = true;
                            _selectedIds.clear();
                          }),
                    icon: const Icon(Icons.check_box_outlined, size: 17),
                    label: const Text('Select'),
                  ),
                  TextButton.icon(
                    onPressed: _updating
                        ? null
                        : () => setState(() {
                            _selecting = true;
                            _selectedIds
                              ..clear()
                              ..addAll(visibleIds);
                          }),
                    icon: const Icon(Icons.done_all_rounded, size: 17),
                    label: const Text('Mark all'),
                  ),
                ] else ...[
                  OutlinedButton.icon(
                    onPressed: _updating
                        ? null
                        : () => setState(() {
                            if (allMarked) {
                              _selectedIds.clear();
                            } else {
                              _selectedIds
                                ..clear()
                                ..addAll(visibleIds);
                            }
                          }),
                    icon: Icon(
                      allMarked
                          ? Icons.remove_done_rounded
                          : Icons.done_all_rounded,
                      size: 17,
                    ),
                    label: Text(allMarked ? 'Unmark all' : 'Mark all'),
                  ),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.redAccent,
                    ),
                    onPressed: _updating || _selectedIds.isEmpty
                        ? null
                        : () => _deletePastOrders(
                            ids: _selectedIds.toList(),
                            deleteAll: allMarked,
                          ),
                    icon: const Icon(Icons.delete_outline_rounded, size: 17),
                    label: Text('Delete (${_selectedIds.length})'),
                  ),
                  TextButton(
                    onPressed: _updating
                        ? null
                        : () => setState(() {
                            _selecting = false;
                            _selectedIds.clear();
                          }),
                    child: const Text('Cancel'),
                  ),
                ],
              ],
            ),
          ),
        Expanded(
          child: ListView(
            key: PageStorageKey(_past ? 'past-orders' : 'active-orders'),
            padding: const EdgeInsets.all(16),
            children: [
              if (snapshot.connectionState != ConnectionState.done &&
                  _lastOrders == null)
                const Center(child: CircularProgressIndicator()),
              if (snapshot.connectionState == ConnectionState.done &&
                  !snapshot.hasData)
                TextButton(
                  onPressed: _refresh,
                  child: Text(
                    _lastOrders == null
                        ? 'Could not load orders. Retry'
                        : 'Could not refresh. Showing last loaded orders.',
                  ),
                ),
              if (_lastOrders != null && visible.isEmpty)
                Text(
                  _past ? 'No past orders yet.' : 'No active orders right now.',
                )
              else if (_lastOrders != null)
                for (final order in visible)
                  if (_past)
                    Builder(
                      builder: (context) {
                        final id = order['id'] as int?;
                        final isMarked =
                            id != null && _selectedIds.contains(id);
                        final isDelivered = order['status'] == 'delivered';
                        final barColor = isDelivered
                            ? RuvoColors.green
                            : Colors.redAccent;
                        final items = _rows(order['items']);
                        final foodSummary = items.isEmpty
                            ? 'Food order'
                            : items
                                  .map(
                                    (it) =>
                                        '${it['quantity']}× ${cleanRuvoDishName(it['name'])}',
                                  )
                                  .join(', ');
                        final rating = order['rating'] as int?;

                        // Style 2 Color-Bar Ticket for Past Orders (food ALWAYS visible!)
                        return Card(
                          key: ValueKey('past-ticket-$id'),
                          margin: const EdgeInsets.only(bottom: 10),
                          color: RuvoColors.white,
                          clipBehavior: Clip.antiAlias,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(18),
                            side: BorderSide(
                              color: isMarked
                                  ? RuvoColors.orange
                                  : RuvoColors.cardBorder,
                              width: isMarked ? 1.6 : 1.0,
                            ),
                          ),
                          child: InkWell(
                            onTap: _selecting && id != null
                                ? () => setState(() {
                                    if (_selectedIds.contains(id)) {
                                      _selectedIds.remove(id);
                                    } else {
                                      _selectedIds.add(id);
                                    }
                                  })
                                : null,
                            child: IntrinsicHeight(
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Container(width: 6, color: barColor),
                                  if (_selecting && id != null)
                                    Checkbox(
                                      value: isMarked,
                                      activeColor: RuvoColors.orange,
                                      onChanged: _updating
                                          ? null
                                          : (checked) => setState(() {
                                              if (checked == true) {
                                                _selectedIds.add(id);
                                              } else {
                                                _selectedIds.remove(id);
                                              }
                                            }),
                                    ),
                                  Expanded(
                                    child: Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        12,
                                        11,
                                        10,
                                        11,
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          Row(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Expanded(
                                                child: Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    Text(
                                                      foodSummary,
                                                      style: const TextStyle(
                                                        fontSize: 15,
                                                        fontWeight:
                                                            FontWeight.w800,
                                                        color: RuvoColors.text,
                                                        height: 1.25,
                                                      ),
                                                    ),
                                                    const SizedBox(height: 3),
                                                    Wrap(
                                                      spacing: 6,
                                                      runSpacing: 2,
                                                      crossAxisAlignment:
                                                          WrapCrossAlignment
                                                              .center,
                                                      children: [
                                                        Text(
                                                          isDelivered
                                                              ? 'Delivered'
                                                              : 'Cancelled',
                                                          style: TextStyle(
                                                            fontSize: 12,
                                                            fontWeight:
                                                                FontWeight.w800,
                                                            color: barColor,
                                                          ),
                                                        ),
                                                        Text(
                                                          'Order #${order['id']}',
                                                          style:
                                                              const TextStyle(
                                                                fontSize: 12,
                                                                fontWeight:
                                                                    FontWeight
                                                                        .w600,
                                                                color:
                                                                    RuvoColors
                                                                        .muted,
                                                              ),
                                                        ),
                                                        if (_formatOrderTime(order) case final String orderTime)
                                                          Text(
                                                            '? $orderTime',
                                                            style:
                                                                const TextStyle(
                                                                  fontSize: 11,
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .w600,
                                                                  color:
                                                                      RuvoColors
                                                                          .muted,
                                                                ),
                                                          ),
                                                      ],
                                                    ),
                                                  ],
                                                ),
                                              ),
                                              const SizedBox(width: 8),
                                              Text(
                                                _price(order['total']),
                                                style: const TextStyle(
                                                  fontWeight: FontWeight.w800,
                                                  fontSize: 14,
                                                  color: RuvoColors.text,
                                                ),
                                              ),
                                              if (!_selecting && id != null)
                                                IconButton(
                                                  tooltip: 'Delete order',
                                                  visualDensity:
                                                      VisualDensity.compact,
                                                  color: Colors.redAccent,
                                                  icon: const Icon(
                                                    Icons
                                                        .delete_outline_rounded,
                                                    size: 20,
                                                  ),
                                                  onPressed: _updating
                                                      ? null
                                                      : () => _deletePastOrders(
                                                          ids: [id],
                                                        ),
                                                ),
                                            ],
                                          ),
                                          if (order['rider_alert']
                                              case final String alert
                                              when alert.isNotEmpty) ...[
                                            const SizedBox(height: 6),
                                            Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 10,
                                                    vertical: 6,
                                                  ),
                                              decoration: BoxDecoration(
                                                color: const Color(0xFFFEF2F2),
                                                borderRadius:
                                                    BorderRadius.circular(10),
                                                border: Border.all(
                                                  color: const Color(
                                                    0xFFFECACA,
                                                  ),
                                                ),
                                              ),
                                              child: Text(
                                                alert,
                                                style: const TextStyle(
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.w700,
                                                  color: Color(0xFF991B1B),
                                                ),
                                              ),
                                            ),
                                          ],
                                          if (isDelivered &&
                                              !_selecting &&
                                              id != null) ...[
                                            const SizedBox(height: 6),
                                            Row(
                                              children: [
                                                Text(
                                                  rating != null
                                                      ? 'Rated:'
                                                      : 'Rate:',
                                                  style: const TextStyle(
                                                    fontSize: 11,
                                                    fontWeight: FontWeight.w700,
                                                    color: RuvoColors.muted,
                                                  ),
                                                ),
                                                const SizedBox(width: 4),
                                                for (
                                                  var star = 1;
                                                  star <= 5;
                                                  star++
                                                )
                                                  InkWell(
                                                    onTap: _updating
                                                        ? null
                                                        : () => _rateOrder(
                                                            id,
                                                            star,
                                                          ),
                                                    child: Padding(
                                                      padding:
                                                          const EdgeInsets.symmetric(
                                                            horizontal: 2,
                                                          ),
                                                      child: Icon(
                                                        (rating ?? 0) >= star
                                                            ? Icons.star_rounded
                                                            : Icons
                                                                  .star_border_rounded,
                                                        color:
                                                            RuvoColors.orange,
                                                        size: 20,
                                                      ),
                                                    ),
                                                  ),
                                              ],
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    )
                  else
                    _orderCard(order),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _changePending(
    Map<String, dynamic> order, {
    required bool cancel,
  }) async {
    if (_updating) return;
    final items = _rows(order['items']);
    final quantities = {
      for (final item in items) item['id'] as int: item['quantity'] as int,
    };
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: Text(cancel ? 'Cancel order?' : 'Edit quantities'),
          content: cancel
              ? const Text(
                  'The kitchen will no longer see this as a new order.',
                )
              : SizedBox(
                  width: 400,
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final item in items)
                          ListTile(
                            title: Text(cleanRuvoDishName(item['name'])),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  tooltip: 'Decrease quantity',
                                  onPressed: quantities[item['id']] == 0
                                      ? null
                                      : () => update(
                                          () => quantities.update(
                                            item['id'] as int,
                                            (value) => value - 1,
                                          ),
                                        ),
                                  icon: const Icon(Icons.remove),
                                ),
                                Text('${quantities[item['id']]}'),
                                IconButton(
                                  tooltip: 'Increase quantity',
                                  onPressed: (quantities[item['id']] ?? 0) >= 20
                                      ? null
                                      : () => update(
                                          () => quantities.update(
                                            item['id'] as int,
                                            (value) => value + 1,
                                          ),
                                        ),
                                  icon: const Icon(Icons.add),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Back'),
            ),
            FilledButton(
              onPressed: cancel || quantities.values.any((value) => value > 0)
                  ? () => Navigator.pop(context, true)
                  : null,
              child: Text(cancel ? 'Cancel order' : 'Save changes'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || confirmed != true || _updating) return;
    setState(() => _updating = true);
    try {
      final response = await widget.request(
        '/api/food/orders/${order['id']}/change',
        token: widget.token,
        body: cancel
            ? {'cancel': true}
            : {
                'quantities': {
                  for (final entry in quantities.entries)
                    '${entry.key}': entry.value,
                },
              },
      );
      final updatedOrder = response['order'] is Map<String, dynamic>
          ? response['order'] as Map<String, dynamic>
          : null;
      final orderId = order['id'];
      final rawDriverId = updatedOrder?['driver_id'] ?? order['driver_id'];
      final driverId = rawDriverId is num ? rawDriverId.toInt() : null;
      if (orderId is int && cancel) {
        _knownOrderStatuses[orderId] = 'cancelled';
      }
      if (orderId is int) {
        unawaited(
          RuvoFirebase.publishOrderLive(
            orderId: orderId,
            status: cancel ? 'cancelled' : 'pending',
            driverId: driverId,
          ),
        );
      }
      if (driverId != null) {
        unawaited(
          RuvoFirebase.pingRiderNewOrder(
            driverId: driverId,
            driverName: (order['driver_name'] as String?) ?? 'Rider',
          ),
        );
      }
    } catch (error) {
      if (mounted) _notice(context, 'Could not change this order. $error');
    } finally {
      if (mounted) {
        setState(() {
          _updating = false;
          _orders = _load();
        });
      }
    }
  }

  Future<void> _rateOrder(int orderId, int stars) async {
    if (_updating) return;
    setState(() => _updating = true);
    try {
      await widget.request(
        '/api/food/orders/$orderId/rate',
        token: widget.token,
        body: {'rating': stars},
      );
      if (mounted) _notice(context, 'Thanks for rating $stars ★!');
    } catch (error) {
      if (mounted) _notice(context, 'Could not submit rating. $error');
    } finally {
      if (mounted) {
        setState(() {
          _updating = false;
          _orders = _load();
        });
      }
    }
  }

  String? _formatOrderTime(Map<String, dynamic> order) {
    final raw = order['created_at'] ?? order['updated_at'] ?? order['ordered_at'];
    if (raw is! String || raw.trim().isEmpty) return null;
    final parsed = DateTime.tryParse(raw.trim())?.toLocal();
    if (parsed == null) return null;
    final hour24 = parsed.hour;
    final period = hour24 >= 12 ? 'PM' : 'AM';
    final hour12 = hour24 % 12 == 0 ? 12 : hour24 % 12;
    final minute = parsed.minute.toString().padLeft(2, '0');
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    final monthLabel = months[parsed.month - 1];
    return '${parsed.day} $monthLabel ? $hour12:$minute $period';
  }

  Widget _customerActiveHeroCard(Map<String, dynamic> order) {
    final status = '${order['status']}';
    final statusLabel = switch (status) {
      'pending' => 'Waiting for rider',
      'accepted' => 'Preparing',
      'ready' => 'Ready for pickup',
      'picked_up' => 'On the way',
      _ => 'Active',
    };
    final accentColor = switch (status) {
      'picked_up' => RuvoColors.green,
      'accepted' || 'ready' => const Color(0xFFD97706),
      _ => RuvoColors.orange,
    };
    final stepIndex = switch (status) {
      'pending' => 0,
      'accepted' => 1,
      'ready' => 1,
      'picked_up' => 2,
      _ => 0,
    };
    final items = _rows(order['items']);
    final foodSummary = items.isEmpty
        ? 'Food order'
        : items
              .map((it) => '${it['quantity']}× ${cleanRuvoDishName(it['name'])}')
              .join('\n');
    final driverName = order['driver_name'] as String?;
    final driverPhone = order['driver_phone'] as String?;
    final address = order['address'] as String?;
    final note = order['note'] as String?;

    // Style 2: Color-Bar Ticket — 1 single clean card = 1 order, food always visible!
    return Card(
      key: ValueKey('active-ticket-${order['id']}'),
      margin: const EdgeInsets.only(bottom: 12),
      color: RuvoColors.white,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: const BorderSide(color: RuvoColors.cardBorder),
      ),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(width: 6, color: accentColor),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 13, 14, 13),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                foodSummary,
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w800,
                                  color: RuvoColors.text,
                                  height: 1.25,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Wrap(
                                spacing: 6,
                                runSpacing: 2,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Text(
                                    statusLabel,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w800,
                                      color: accentColor,
                                    ),
                                  ),
                                  Text(
                                    'Order #${order['id']}',
                                    style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: RuvoColors.muted,
                                    ),
                                  ),
                                  if (_formatOrderTime(order) case final String orderTime)
                                    Text(
                                      '? $orderTime',
                                      style: const TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                        color: RuvoColors.muted,
                                      ),
                                    ),
                                  if (driverName != null &&
                                      driverName.isNotEmpty)
                                    Text(
                                      '· $driverName',
                                      style: const TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        color: RuvoColors.text,
                                      ),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 10),
                        Text(
                          _price(order['total']),
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                            color: RuvoColors.orangeDark,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        for (var i = 0; i < 4; i++) ...[
                          Expanded(
                            child: Container(
                              height: 4,
                              decoration: BoxDecoration(
                                color: i <= stepIndex
                                    ? accentColor
                                    : RuvoColors.cardBorder,
                                borderRadius: BorderRadius.circular(3),
                              ),
                            ),
                          ),
                          if (i < 3) const SizedBox(width: 5),
                        ],
                      ],
                    ),
                    if (address != null && address.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text(
                        address,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          color: RuvoColors.muted,
                        ),
                      ),
                    ],
                    if (note != null && note.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        'Note: $note',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: RuvoColors.orangeDark,
                        ),
                      ),
                    ],
                    if (order['rider_alert'] case final String alert
                        when alert.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFFFBEB),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: const Color(0xFFFDE68A)),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Icon(
                              Icons.info_outline_rounded,
                              size: 16,
                              color: Color(0xFFD97706),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                alert,
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: Color(0xFF92400E),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        if (status == 'picked_up' && order['id'] is int) ...[
                          Expanded(
                            child: FilledButton.icon(
                              onPressed: () => Navigator.of(context).push<void>(
                                MaterialPageRoute(
                                  builder: (_) => BuyerDriverLocationScreen(
                                    token: widget.token,
                                    request: widget.request,
                                    orderId: order['id'] as int,
                                    customerLat: (order['latitude'] as num?)
                                        ?.toDouble(),
                                    customerLng: (order['longitude'] as num?)
                                        ?.toDouble(),
                                    driverName: driverName,
                                    driverPhone: driverPhone,
                                  ),
                                ),
                              ),
                              style: FilledButton.styleFrom(
                                minimumSize: const Size(0, 40),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                ),
                              ),
                              icon: const Icon(Icons.map_rounded, size: 17),
                              label: const Text('Track live'),
                            ),
                          ),
                          const SizedBox(width: 6),
                        ] else if (status == 'pending') ...[
                          if (items.every((item) => item['id'] is int)) ...[
                            OutlinedButton(
                              onPressed: _updating
                                  ? null
                                  : () => _changePending(order, cancel: false),
                              style: OutlinedButton.styleFrom(
                                minimumSize: const Size(0, 36),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                ),
                              ),
                              child: const Text('Edit'),
                            ),
                            const SizedBox(width: 6),
                          ],
                          TextButton(
                            onPressed: _updating
                                ? null
                                : () => _changePending(order, cancel: true),
                            style: TextButton.styleFrom(
                              foregroundColor: Colors.redAccent,
                              minimumSize: const Size(0, 36),
                            ),
                            child: const Text('Cancel'),
                          ),
                          const Spacer(),
                        ] else
                          const Spacer(),
                        if (order['latitude'] case final num latitude)
                          if (order['longitude'] case final num longitude)
                            IconButton.filledTonal(
                              tooltip: 'View delivery pin',
                              style: IconButton.styleFrom(
                                backgroundColor: RuvoColors.surfaceTint,
                                foregroundColor: RuvoColors.muted,
                              ),
                              onPressed: () => showFoodLocation(
                                context,
                                latitude.toDouble(),
                                longitude.toDouble(),
                              ),
                              icon: const Icon(Icons.place_outlined, size: 19),
                            ),
                        if (driverPhone != null && driverPhone.isNotEmpty) ...[
                          const SizedBox(width: 6),
                          IconButton.filledTonal(
                            tooltip: 'Call rider',
                            style: IconButton.styleFrom(
                              backgroundColor: RuvoColors.orangeSoft,
                              foregroundColor: RuvoColors.orangeDark,
                            ),
                            onPressed: () =>
                                callRuvoPhone(context, driverPhone),
                            icon: const Icon(Icons.call_rounded, size: 19),
                          ),
                          const SizedBox(width: 6),
                          IconButton.filledTonal(
                            tooltip: 'WhatsApp rider',
                            style: IconButton.styleFrom(
                              backgroundColor: RuvoColors.greenSoft,
                              foregroundColor: RuvoColors.green,
                            ),
                            onPressed: () =>
                                openRuvoWhatsApp(
                                  context,
                                  driverPhone,
                                  message:
                                      'Hi, regarding my RUVO Order #${order['id']}.',
                                ),
                            icon: const Icon(Icons.chat_rounded, size: 19),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _orderCard(Map<String, dynamic> order) {
    final status = order['status'];
    if (!widget.seller &&
        const {'pending', 'accepted', 'ready', 'picked_up'}.contains(status)) {
      return _customerActiveHeroCard(order);
    }
    final label = switch (status) {
      'pending' => 'Awaiting acceptance',
      'accepted' => 'Preparing',
      'ready' => 'Ready for pickup',
      'picked_up' => 'On the way',
      'delivered' => 'Delivered',
      'cancelled' => 'Cancelled',
      _ => '$status',
    };
    final next = switch (status) {
      'pending' => 'accepted',
      'accepted' => 'ready',
      _ => null,
    };
    final (background, foreground) = switch (status) {
      'pending' => (const Color(0xFFFFE5D8), const Color(0xFF8E2C0D)),
      'accepted' => (const Color(0xFFFFF0C8), const Color(0xFF6E4B00)),
      'ready' => (const Color(0xFFDBF3E8), const Color(0xFF14563C)),
      _ => (const Color(0xFFF0E9E3), const Color(0xFF57483F)),
    };
    return Card(
      color: widget.seller ? null : Colors.white,
      margin: widget.seller ? null : const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 10,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  'Order #${order['id']}',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontFamily: ruvoFontFamily,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                if (_formatOrderTime(order) case final String orderTime)
                  Text(
                    orderTime,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: RuvoColors.muted,
                    ),
                  ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: background,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(label, style: TextStyle(color: foreground)),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (!widget.seller && status != 'cancelled')
              RuvoOrderStepper(status: '$status'),
            for (final item in _rows(order['items']))
              Text('${item['quantity']} × ${cleanRuvoDishName(item['name'])}'),
            Text(_price(order['total'])),
            if (order['note'] case final String note when note.isNotEmpty)
              Container(
                margin: const EdgeInsets.only(top: 6),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: RuvoColors.orangeSoft,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: RuvoColors.orangeBorder),
                ),
                child: Text(
                  'Note: $note',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: RuvoColors.orangeDark,
                  ),
                ),
              ),
            if (!widget.seller && status == 'delivered') ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  Text(
                    order['rating'] != null
                        ? 'Your rating:'
                        : 'Rate delivery:',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: RuvoColors.muted,
                    ),
                  ),
                  const SizedBox(width: 6),
                  for (var star = 1; star <= 5; star++)
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(
                        minWidth: 30,
                        minHeight: 30,
                      ),
                      onPressed: _updating
                          ? null
                          : () => _rateOrder(order['id'] as int, star),
                      icon: Icon(
                        (order['rating'] as int? ?? 0) >= star
                            ? Icons.star_rounded
                            : Icons.star_border_rounded,
                        color: RuvoColors.orange,
                        size: 22,
                      ),
                    ),
                ],
              ),
            ],
            if (!widget.seller && order['address'] is String)
              Text(order['address'] as String),
            if (!widget.seller && order['driver_phone'] is String) ...[
              const SizedBox(height: 8),
              if (order['driver_name'] case final String driverName)
                Text(
                  'Rider: $driverName',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  OutlinedButton.icon(
                    onPressed: () => callRuvoPhone(
                      context,
                      order['driver_phone'] as String,
                    ),
                    icon: const Icon(Icons.call_outlined, size: 18),
                    label: const Text('Call rider'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => openRuvoWhatsApp(
                      context,
                      order['driver_phone'] as String,
                      message: 'Hi, regarding my RUVO Order #${order['id']}.',
                    ),
                    icon: const Icon(Icons.chat_outlined, size: 18),
                    label: const Text('WhatsApp rider'),
                  ),
                ],
              ),
            ],
            if (!widget.seller && status == 'picked_up' && order['id'] is int)
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: () => Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => BuyerDriverLocationScreen(
                        token: widget.token,
                        request: widget.request,
                        orderId: order['id'] as int,
                        customerLat: (order['latitude'] as num?)?.toDouble(),
                        customerLng: (order['longitude'] as num?)?.toDouble(),
                        driverName: order['driver_name'] as String?,
                        driverPhone: order['driver_phone'] as String?,
                      ),
                    ),
                  ),
                  icon: const Icon(Icons.delivery_dining_rounded),
                  label: const Text('Track rider live'),
                ),
              ),
            if (!widget.seller)
              if (order['latitude'] case final num latitude)
                if (order['longitude'] case final num longitude)
                  TextButton.icon(
                    onPressed: () => showFoodLocation(
                      context,
                      latitude.toDouble(),
                      longitude.toDouble(),
                    ),
                    icon: const Icon(Icons.place_outlined),
                    label: const Text('View your delivery pin'),
                  ),
            if (!widget.seller && status == 'pending')
              Wrap(
                spacing: 8,
                children: [
                  if (_rows(order['items']).every((item) => item['id'] is int))
                    OutlinedButton(
                      onPressed: _updating
                          ? null
                          : () => _changePending(order, cancel: false),
                      child: const Text('Edit quantities'),
                    ),
                  TextButton(
                    onPressed: _updating
                        ? null
                        : () => _changePending(order, cancel: true),
                    child: const Text('Cancel order'),
                  ),
                ],
              ),
            if (widget.seller && next != null)
              FilledButton(
                onPressed: _updating
                    ? null
                    : () => _changeStatus(order['id'], next),
                child: Text(
                  next == 'accepted' ? 'Accept order' : 'Mark ready for pickup',
                ),
              ),
          ],
        ),
      ),
    );
  }
}
