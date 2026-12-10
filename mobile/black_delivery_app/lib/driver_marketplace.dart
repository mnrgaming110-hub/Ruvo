import 'ruvo_menu_photo.dart';
import 'ruvo_ring.dart';

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'marketplace_device.dart';
import 'ruvo_firebase.dart';
import 'ruvo_theme.dart';

typedef DriverFoodRequest = Future<Map<String, dynamic>> Function(
  String path, {
  Map<String, Object?>? body,
  String? token,
});
typedef DriverPhotoPicker = Future<String?> Function();
typedef DriverLocation = Future<Map<String, Object?>> Function();
typedef DriverPriceScanner = Future<List<Map<String, dynamic>>> Function(
  String photo,
);

List<Map<String, dynamic>> _records(Object? value) =>
    (value as List<dynamic>).cast<Map<String, dynamic>>();

void _message(BuildContext context, String text) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
}

class DriverCatalogScreen extends StatefulWidget {
  const DriverCatalogScreen({
    super.key,
    required this.token,
    required this.request,
    required this.pickPhoto,
    required this.resolvePhotoPath,
    this.capturePhoto,
    this.scanPriceList,
    this.driverName,
    this.embedded = false,
  });

  final String? driverName;
  final String token;
  final DriverFoodRequest request;
  final DriverPhotoPicker pickPhoto;
  final String Function(String) resolvePhotoPath;
  final DriverPhotoPicker? capturePhoto;
  final DriverPriceScanner? scanPriceList;
  final bool embedded;

  @override
  State<DriverCatalogScreen> createState() => _DriverCatalogScreenState();
}

typedef _DriverCatalog = ({
  List<Map<String, dynamic>> sellers,
  List<Map<String, dynamic>> items,
});

class _DriverCatalogScreenState extends State<DriverCatalogScreen> {
  late Future<_DriverCatalog> _catalog = _load();
  final _savingItems = <int>{};
  bool _scanning = false;
  bool _savingCutoff = false;
  bool _togglingCategory = false;
  String? _cutoffLabel;
  DateTime? _cutoffAt;
  List<Map<String, dynamic>> _dailyCutoffs = [
    {'label': 'Breakfast', 'cutoff': '08:30', 'enabled': false},
    {'label': 'Lunch', 'cutoff': '12:00', 'enabled': false},
    {'label': 'Dinner', 'cutoff': '18:00', 'enabled': false},
  ];
  String _search = '';
  String? _category;
  final _availability = <int, bool>{};

  @override
  void initState() {
    super.initState();
    unawaited(_loadCutoff());
  }

  Future<void> _loadCutoff() async {
    try {
      final res = await widget.request('/api/driver/availability', token: widget.token);
      if (!mounted) return;
      final rawAt = res['order_cutoff_at'];
      final parsed = rawAt is String ? DateTime.tryParse(rawAt) : null;
      final active = parsed != null && parsed.isAfter(DateTime.now());
      final rawDaily = res['daily_cutoffs'];
      setState(() {
        _cutoffAt = active ? parsed : null;
        _cutoffLabel = active ? (res['order_cutoff_label'] as String?) : null;
        if (rawDaily is List && rawDaily.isNotEmpty) {
          _dailyCutoffs = [
            for (final s in rawDaily)
              if (s is Map)
                {
                  'label': '${s['label'] ?? 'Meal'}',
                  'cutoff': '${s['cutoff'] ?? '18:00'}',
                  'enabled': s['enabled'] == true,
                },
          ];
        }
      });
    } catch (_) {}
  }

  Future<void> _setCutoff(String? label, DateTime? cutoffAt) async {
    if (_savingCutoff) return;
    setState(() => _savingCutoff = true);
    try {
      await widget.request(
        '/api/driver/cutoff',
        token: widget.token,
        body: {
          'label': label,
          'cutoff_at': cutoffAt?.toUtc().toIso8601String(),
        },
      );
      if (!mounted) return;
      setState(() {
        _cutoffLabel = cutoffAt != null ? label : null;
        _cutoffAt = cutoffAt;
      });
      _pingMenuChanged();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            cutoffAt != null
                ? '$label cutoff set for ${formatRuvoCutoffClock(cutoffAt)}'
                : 'Order cutoff cleared — open anytime',
          ),
        ),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(error.toString().replaceFirst('Exception: ', ''))),
        );
      }
    } finally {
      if (mounted) setState(() => _savingCutoff = false);
    }
  }

  DateTime _nextLocalTime(int hour, int minute) {
    final now = DateTime.now();
    var target = DateTime(now.year, now.month, now.day, hour, minute);
    if (!target.isAfter(now.add(const Duration(minutes: 2)))) {
      target = target.add(const Duration(days: 1));
    }
    return target;
  }

  Future<void> _saveDailyCutoffs(List<Map<String, dynamic>> slots) async {
    if (_savingCutoff) return;
    setState(() => _savingCutoff = true);
    try {
      final res = await widget.request(
        '/api/driver/daily-cutoffs',
        token: widget.token,
        body: {'slots': slots},
      );
      if (!mounted) return;
      final rawAt = res['order_cutoff_at'];
      final parsed = rawAt is String ? DateTime.tryParse(rawAt) : null;
      setState(() {
        _dailyCutoffs = slots;
        _cutoffAt = parsed != null && parsed.isAfter(DateTime.now()) ? parsed : null;
        _cutoffLabel = _cutoffAt != null ? (res['order_cutoff_label'] as String?) : null;
      });
      _pingMenuChanged();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Daily auto-cutoff schedule saved — repeats automatically every day!'),
        ),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(error.toString().replaceFirst('Exception: ', ''))),
        );
      }
    } finally {
      if (mounted) setState(() => _savingCutoff = false);
    }
  }

  Future<void> _openRingSettingsSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      backgroundColor: RuvoColors.background,
      builder: (_) => const SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(16, 4, 16, 20),
          child: RuvoRingSettingsCard(role: 'driver'),
        ),
      ),
    );
  }

  Future<void> _openCutoffSheet() async {
    final draft = [
      for (final s in _dailyCutoffs) Map<String, dynamic>.of(s),
    ];
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: RuvoColors.white,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => SafeArea(
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              16,
              4,
              16,
              16 + MediaQuery.viewInsetsOf(ctx).bottom,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Auto Daily Meal Cutoffs',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w900),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Set once — repeats automatically every day. Tap any time to edit.',
                  style: TextStyle(fontSize: 12.5, color: RuvoColors.muted),
                ),
                const SizedBox(height: 10),
                for (var i = 0; i < draft.length; i++)
                  Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(
                      color: RuvoColors.background,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: RuvoColors.cardBorder),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '${draft[i]['label']}',
                            style: const TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 14,
                            ),
                          ),
                        ),
                        TextButton.icon(
                          onPressed: () async {
                            final parts = '${draft[i]['cutoff']}'.split(':');
                            final init = TimeOfDay(
                              hour: int.tryParse(parts.first) ?? 18,
                              minute: parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0,
                            );
                            final picked = await showTimePicker(
                              context: ctx,
                              initialTime: init,
                            );
                            if (picked != null) {
                              setSheetState(() {
                                draft[i]['cutoff'] =
                                    '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
                              });
                            }
                          },
                          icon: const Icon(Icons.access_time_rounded, size: 16),
                          label: Text('${draft[i]['cutoff']}'),
                        ),
                        Switch.adaptive(
                          value: draft[i]['enabled'] == true,
                          onChanged: (v) => setSheetState(() => draft[i]['enabled'] = v),
                        ),
                      ],
                    ),
                  ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton(
                        onPressed: () {
                          Navigator.of(ctx).pop();
                          unawaited(_saveDailyCutoffs(draft));
                        },
                        child: const Text(
                          'Save schedule',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton(
                      onPressed: () async {
                        Navigator.of(ctx).pop();
                        final picked = await showTimePicker(
                          context: context,
                          initialTime: TimeOfDay.now(),
                        );
                        if (picked != null && mounted) {
                          unawaited(
                            _setCutoff(
                              'Today Only',
                              _nextLocalTime(picked.hour, picked.minute),
                            ),
                          );
                        }
                      },
                      child: const Text('Today only'),
                    ),
                  ],
                ),
                if (_cutoffAt != null) ...[
                  const SizedBox(height: 6),
                  TextButton(
                    onPressed: () {
                      Navigator.of(ctx).pop();
                      unawaited(_setCutoff(null, null));
                    },
                    child: const Text('Clear today\'s override'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _toggleCategory(
    _DriverCatalog catalog,
    String category,
    bool available,
  ) async {
    if (_togglingCategory) return;
    setState(() => _togglingCategory = true);
    try {
      await widget.request(
        '/api/food/driver/menu/category-availability',
        token: widget.token,
        body: {'category': category, 'available': available},
      );
      if (!mounted) return;
      setState(() {
        for (final item in catalog.items) {
          final cat = item['category'] as String? ?? 'Other food';
          if (cat.toLowerCase() == category.toLowerCase()) {
            final id = item['id'];
            if (id is int) _availability[id] = available;
          }
        }
      });
      _pingMenuChanged();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            available
                ? 'Turned ON all "$category" dishes'
                : 'Turned OFF all "$category" dishes',
          ),
        ),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(error.toString().replaceFirst('Exception: ', ''))),
        );
      }
    } finally {
      if (mounted) setState(() => _togglingCategory = false);
    }
  }

  Future<_DriverCatalog> _load() async {
    final response = await widget.request(
      '/api/food/driver/menu?compact_photos=true',
      token: widget.token,
    );
    return (
      sellers: _records(response['sellers']),
      items: _records(response['items']),
    );
  }

  void _reload() {
    setState(() {
      _availability.clear();
      _catalog = _load();
    });
  }

  void _pingMenuChanged() {
    final driverId = extractJwtUserId(widget.token);
    if (driverId != null) {
      unawaited(RuvoFirebase.pingMenuUpdated(driverId: driverId));
    }
  }

  Future<bool> _edit(
    _DriverCatalog catalog, {
    Map<String, dynamic>? item,
  }) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => _DriverDishEditor(
          request: widget.request,
          token: widget.token,
          catalog: catalog,
          resolvePhotoPath: widget.resolvePhotoPath,
          pickPhoto: widget.pickPhoto,
          capturePhoto: widget.capturePhoto,
          item: item,
        ),
      ),
    );
    if (mounted && saved == true) {
      _pingMenuChanged();
      _reload();
    }
    return saved == true;
  }

  Future<void> _deleteItem(Map<String, dynamic> item) async {
    final id = item['id'] as int;
    if (_savingItems.contains(id)) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete dish?'),
        content: Text(
          'Remove "${cleanRuvoDishName(item['name'])}" from both RUVO Rider and RUVO Order?',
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
    if (confirmed != true || !mounted) return;
    setState(() => _savingItems.add(id));
    try {
      await widget.request(
        '/api/food/driver/menu/$id/delete',
        token: widget.token,
        body: const {},
      );
      if (mounted) {
        _pingMenuChanged();
        _message(context, 'Deleted from menu.');
        _reload();
      }
    } catch (error) {
      if (mounted) _message(context, 'Unable to delete item. $error');
    } finally {
      if (mounted) setState(() => _savingItems.remove(id));
    }
  }

  bool _deletingAll = false;
  bool _clearingOffers = false;

  Future<void> _clearAllOffers(int count) async {
    if (_clearingOffers || count <= 0) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('End all $count offers?'),
        content: const Text(
          'Every discounted dish will automatically return to its original price and all offer badges will be removed.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('End offers'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _clearingOffers = true);
    try {
      final res = await widget.request(
        '/api/food/driver/menu/clear-offers',
        token: widget.token,
        body: const {},
      );
      if (mounted) {
        _pingMenuChanged();
        final cleared = res['cleared'] ?? count;
        _message(context, 'Ended $cleared offers and restored original prices.');
        _reload();
      }
    } catch (error) {
      if (mounted) _message(context, 'Could not end offers. $error');
    } finally {
      if (mounted) setState(() => _clearingOffers = false);
    }
  }

  Future<void> _deleteAllMenu(int count) async {
    if (_deletingAll || count <= 0) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Delete all $count dishes?'),
        content: const Text(
          'This will remove every dish in your menu from both RUVO Rider and RUVO Order. You can add or paste a new menu anytime.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete all'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _deletingAll = true);
    try {
      final res = await widget.request(
        '/api/food/driver/menu/delete-all',
        token: widget.token,
        body: const {},
      );
      if (mounted) {
        _pingMenuChanged();
        final deleted = res['deleted'] ?? count;
        _message(context, 'Deleted $deleted dishes from your menu.');
        _reload();
      }
    } catch (error) {
      if (mounted) _message(context, 'Could not delete menu. $error');
    } finally {
      if (mounted) setState(() => _deletingAll = false);
    }
  }

  Future<void> _openPasteMenu(_DriverCatalog catalog) async {
    final imported = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => _DriverPasteMenuScreen(
          token: widget.token,
          request: widget.request,
          catalog: catalog,
          resolvePhotoPath: widget.resolvePhotoPath,
        ),
      ),
    );
    if (mounted && imported == true) {
      _pingMenuChanged();
      _reload();
    }
  }

  Future<void> _changeAvailability(int id, bool available) async {
    if (_savingItems.contains(id)) return;
    setState(() => _savingItems.add(id));
    try {
      await widget.request(
        '/api/food/driver/menu/$id/availability',
        token: widget.token,
        body: {'available': available},
      );
      _pingMenuChanged();
      if (mounted) setState(() => _availability[id] = available);
    } catch (error) {
      if (mounted) _message(context, 'Unable to update availability. $error');
    } finally {
      if (mounted) setState(() => _savingItems.remove(id));
    }
  }

  Future<void> _scan(_DriverCatalog catalog) async {
    final scan = widget.scanPriceList;
    if (_scanning || scan == null) return;
    setState(() => _scanning = true);
    try {
      final pick = await _choosePhotoSource(
        context,
        widget.pickPhoto,
        widget.capturePhoto,
      );
      if (!mounted || pick == null) return;
      final photo = await pick();
      if (photo == null || !mounted) return;
      final scanned = await scan(photo);
      if (!mounted) return;
      if (scanned.isEmpty) {
        _message(
          context,
          'No dishes and prices found in that photo. Try a clearer photo or Paste full menu.',
        );
        return;
      }
      final imported = await Navigator.of(context).push<bool>(
        MaterialPageRoute(
          builder: (_) => _DriverPasteMenuScreen(
            token: widget.token,
            request: widget.request,
            catalog: catalog,
            resolvePhotoPath: widget.resolvePhotoPath,
            initialItems: scanned,
            fromPhotoScan: true,
          ),
        ),
      );
      if (mounted && imported == true) {
        _pingMenuChanged();
        _reload();
      }
    } catch (error) {
      if (mounted) {
        final detail = error is TimeoutException
            ? 'Menu scan timed out. Try a clearer cropped photo or Paste menu.'
            : '$error';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            duration: const Duration(seconds: 6),
            content: Text('Could not scan the price list. $detail'),
            action: SnackBarAction(
              label: 'Paste menu',
              onPressed: () => _openPasteMenu(catalog),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final content = FutureBuilder(
      future: _catalog,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done &&
            !snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          return Center(
            child: TextButton(
              onPressed: _reload,
              child: const Text('Could not load the assigned catalog. Retry'),
            ),
          );
        }
        final catalog = snapshot.requireData;
        if (catalog.sellers.isEmpty) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.restaurant_menu_rounded,
                    size: 42,
                    color: RuvoColors.orange,
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Your personal rider menu is not active on this server yet.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Update the backend release on Hostless, then tap Refresh to start adding your own dishes.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: RuvoColors.muted, fontSize: 13),
                  ),
                  const SizedBox(height: 14),
                  FilledButton.icon(
                    onPressed: _reload,
                    icon: const Icon(Icons.refresh_rounded),
                    label: const Text('Refresh menu'),
                  ),
                ],
              ),
            ),
          );
        }
        String categoryOf(Map<String, dynamic> item) =>
            item['category'] as String? ?? 'Other food';
        final categories = catalog.items.map(categoryOf).toSet();
        final selected = categories.contains(_category) ? _category : null;
        final dishes =
            <(Object?, String, String), List<Map<String, dynamic>>>{};
        for (final item in catalog.items) {
          final category = categoryOf(item);
          if (selected != null && category != selected) continue;
          final name = (item['dish'] ?? item['name']) as String;
          if (!name.toLowerCase().contains(_search) &&
              !(item['name'] as String).toLowerCase().contains(_search)) {
            continue;
          }
          dishes
              .putIfAbsent((item['seller_id'], category, name), () => [])
              .add(item);
        }
        return ListView(
          key: const PageStorageKey('driver-catalog'),
          padding: const EdgeInsets.all(16),
          children: [
            if (widget.embedded)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text(
                      'My food menu',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        color: RuvoColors.text,
                      ),
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          onPressed: _reload,
                          tooltip: 'Refresh catalog',
                          icon: const Icon(Icons.refresh_rounded),
                        ),
                        PopupMenuButton<String>(
                          tooltip: 'More menu actions',
                          icon: const Icon(Icons.more_vert_rounded),
                          onSelected: (action) {
                            if (action == 'delete_all') {
                              unawaited(_deleteAllMenu(catalog.items.length));
                            } else if (action == 'clear_offers') {
                              final cnt = catalog.items
                                  .where(
                                    (i) =>
                                        (i['original_price'] is num &&
                                            (i['original_price'] as num) >
                                                ((i['price'] as num?) ?? 0)) ||
                                        ((i['offer_label'] as String?)
                                                ?.isNotEmpty ??
                                            false),
                                  )
                                  .length;
                              if (cnt > 0) unawaited(_clearAllOffers(cnt));
                            }
                          },
                          itemBuilder: (_) {
                            final offerCount = catalog.items
                                .where(
                                  (i) =>
                                      (i['original_price'] is num &&
                                          (i['original_price'] as num) >
                                              ((i['price'] as num?) ?? 0)) ||
                                      ((i['offer_label'] as String?)
                                              ?.isNotEmpty ??
                                          false),
                                )
                                .length;
                            return [
                              if (offerCount > 0)
                                PopupMenuItem(
                                  value: 'clear_offers',
                                  enabled: !_clearingOffers,
                                  child: Row(
                                    children: [
                                      const Icon(
                                        Icons.local_offer_outlined,
                                        size: 18,
                                        color: Color(0xFFB45309),
                                      ),
                                      const SizedBox(width: 8),
                                      Text('End offers ($offerCount)'),
                                    ],
                                  ),
                                ),
                              if (catalog.items.isNotEmpty)
                                PopupMenuItem(
                                  value: 'delete_all',
                                  enabled: !_deletingAll,
                                  child: Row(
                                    children: [
                                      const Icon(
                                        Icons.delete_sweep_rounded,
                                        size: 18,
                                        color: Colors.redAccent,
                                      ),
                                      const SizedBox(width: 8),
                                      Text(
                                        'Delete all (${catalog.items.length})',
                                        style: const TextStyle(
                                          color: Colors.redAccent,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                            ];
                          },
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: () {
                  final msg = buildRuvoWhatsAppMenuShareText(
                    catalog.items,
                    driverId: extractJwtUserId(widget.token),
                    driverName: widget.driverName,
                    cutoffLabel: _cutoffLabel,
                    cutoffAt: _cutoffAt,
                  );
                  unawaited(shareRuvoTextOnWhatsApp(context, msg));
                },
                style: FilledButton.styleFrom(
                  backgroundColor: RuvoColors.green,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                icon: const Icon(Icons.chat_rounded, size: 18),
                label: const Text(
                  'Share Menu on WhatsApp',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: () => _edit(catalog),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('Add food'),
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                if (widget.scanPriceList != null) ...[
                  Expanded(
                    child: _menuQuickTile(
                      icon: Icons.document_scanner_outlined,
                      label: _scanning ? 'Scanning' : 'Scan',
                      onTap: _scanning ? null : () => _scan(catalog),
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: _menuQuickTile(
                    icon: Icons.content_paste_go_rounded,
                    label: 'Paste',
                    onTap: () => _openPasteMenu(catalog),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _menuQuickTile(
                    icon: Icons.schedule_rounded,
                    label: _cutoffAt != null &&
                            _cutoffAt!.isAfter(DateTime.now())
                        ? formatRuvoCutoffClock(_cutoffAt!)
                        : 'Cutoffs',
                    highlight: _cutoffAt != null &&
                        _cutoffAt!.isAfter(DateTime.now()),
                    onTap: _savingCutoff ? null : _openCutoffSheet,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _menuQuickTile(
                    icon: Icons.notifications_active_outlined,
                    label: 'Ring',
                    onTap: _openRingSettingsSheet,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            (() {
              final activeOffers = catalog.items.where((i) {
                final hasDisc =
                    i['original_price'] is num &&
                    (i['original_price'] as num) > ((i['price'] as num?) ?? 0);
                final hasLbl =
                    (i['offer_label'] as String?)?.trim().isNotEmpty ?? false;
                return hasDisc || hasLbl;
              }).toList();
              if (activeOffers.isEmpty) return const SizedBox.shrink();
              String? soonestLabel;
              DateTime? soonest;
              for (final o in activeOffers) {
                final exp = DateTime.tryParse(
                  (o['offer_expires_at'] as String?) ?? '',
                );
                if (exp != null && (soonest == null || exp.isBefore(soonest))) {
                  soonest = exp;
                  soonestLabel = _formatOfferRemaining(o['offer_expires_at']);
                }
              }
              return Container(
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [Color(0xFF17171D), Color(0xFF2B1810)],
                  ),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: RuvoColors.orange.withValues(alpha: 0.45),
                  ),
                ),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: RuvoColors.orange.withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(
                        Icons.local_fire_department_rounded,
                        color: Color(0xFFF59E0B),
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${activeOffers.length} Active Offers Live',
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w800,
                              fontSize: 13.5,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            soonestLabel != null
                                ? 'Auto-ends · $soonestLabel'
                                : 'Shown in Customer Hot Deals carousel',
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.72),
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    FilledButton(
                      onPressed: _clearingOffers
                          ? null
                          : () => _clearAllOffers(activeOffers.length),
                      style: FilledButton.styleFrom(
                        backgroundColor: RuvoColors.orange,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        minimumSize: Size.zero,
                      ),
                      child: Text(
                        _clearingOffers ? '…' : 'End Now',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ],
                ),
              );
            })(),
            TextField(
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                labelText: 'Find a dish',
              ),
              onChanged: (value) =>
                  setState(() => _search = value.trim().toLowerCase()),
            ),
            const SizedBox(height: 12),
            if (categories.length > 1)
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final category in <String?>[null, ...categories])
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(999),
                          onTap: () => setState(() => _category = category),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: selected == category
                                  ? RuvoColors.darkDock
                                  : RuvoColors.white,
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: selected == category
                                    ? RuvoColors.darkDock
                                    : RuvoColors.cardBorder,
                              ),
                            ),
                            child: Text(
                              category ?? 'All food',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w800,
                                color: selected == category
                                    ? Colors.white
                                    : RuvoColors.text,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            if (selected != null ||
                (categories.length == 1 && catalog.items.length > 1))
              (() {
                final activeCategory = selected ?? categories.first;
                final catItems = [
                  for (final item in catalog.items)
                    if (categoryOf(item) == activeCategory) item,
                ];
                final anyOn = catItems.any(
                  (it) => _availability[it['id']] ?? (it['available'] == true),
                );
                return Container(
                  margin: const EdgeInsets.only(top: 10),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                  decoration: BoxDecoration(
                    color: RuvoColors.white,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: RuvoColors.cardBorder),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          'All "$activeCategory" dishes (${catItems.length})',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w800,
                            color: RuvoColors.text,
                          ),
                        ),
                      ),
                      Switch.adaptive(
                        value: anyOn,
                        onChanged: _togglingCategory
                            ? null
                            : (val) => _toggleCategory(catalog, activeCategory, val),
                      ),
                    ],
                  ),
                );
              })(),
            if (dishes.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: _search.isEmpty && catalog.items.isEmpty
                    ? Container(
                        padding: const EdgeInsets.all(18),
                        decoration: BoxDecoration(
                          color: RuvoColors.white,
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(color: RuvoColors.cardBorder),
                        ),
                        child: const Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Your own menu is ready!',
                              style: TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 15,
                              ),
                            ),
                            SizedBox(height: 4),
                            Text(
                              'Tap "Add food" or "Paste" above to add your dishes. Customers on RUVO Order will see your menu immediately.',
                              style: TextStyle(
                                color: RuvoColors.muted,
                                fontSize: 13,
                              ),
                            ),
                          ],
                        ),
                      )
                    : const Text('No matching dishes.'),
              ),
            for (final entry in dishes.entries)
              _dishCard(catalog, entry.key.$3, entry.value),
          ],
        );
      },
    );
    if (widget.embedded) return content;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Assigned food catalog'),
        actions: [
          IconButton(
            onPressed: _reload,
            tooltip: 'Refresh catalog',
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: content,
    );
  }

  Widget _menuQuickTile({
    required IconData icon,
    required String label,
    VoidCallback? onTap,
    bool highlight = false,
  }) {
    return Material(
      color: highlight ? RuvoColors.orangeSoft : RuvoColors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: highlight ? RuvoColors.orangeBorder : RuvoColors.cardBorder,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 19,
                color: highlight ? RuvoColors.orangeDark : RuvoColors.text,
              ),
              const SizedBox(height: 4),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  label,
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                    color: highlight ? RuvoColors.orangeDark : RuvoColors.text,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _dishCard(
    _DriverCatalog catalog,
    String name,
    List<Map<String, dynamic>> portions,
  ) {
    String? photo;
    for (final portion in portions) {
      final candidate = portion['photo'];
      if (candidate is String && candidate.isNotEmpty) {
        photo = candidate;
        break;
      }
    }
    final minPrice = portions
        .map((p) => p['price'])
        .whereType<int>()
        .fold<int?>(null, (a, b) => a == null || b < a ? b : a);
    final anyAvail = portions.any(
      (p) => _availability[p['id']] ?? (p['available'] == true),
    );
    return Card(
      key: ValueKey(portions.first['id']),
      margin: const EdgeInsets.only(top: 12),
      color: RuvoColors.white,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: const BorderSide(color: RuvoColors.cardBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (photo != null && photo.isNotEmpty)
            SizedBox(
              height: 118,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Opacity(
                    opacity: anyAvail ? 1.0 : 0.45,
                    child: photo.startsWith('data:image/')
                        ? (() {
                            final photoStr = photo!;
                            try {
                              final comma = photoStr.indexOf(',');
                              if (comma > 0) {
                                return Image.memory(
                                  base64Decode(photoStr.substring(comma + 1)),
                                  fit: BoxFit.cover,
                                  cacheWidth: 260,
                                  gaplessPlayback: true,
                                  filterQuality: FilterQuality.low,
                                  errorBuilder: (_, _, _) => Container(
                                    color: RuvoColors.surfaceTint,
                                    alignment: Alignment.center,
                                    child: const Icon(
                                      Icons.restaurant_rounded,
                                      size: 26,
                                      color: RuvoColors.muted,
                                    ),
                                  ),
                                );
                              }
                            } catch (_) {}
                            return Container(
                              color: RuvoColors.surfaceTint,
                              alignment: Alignment.center,
                              child: const Icon(
                                Icons.restaurant_rounded,
                                size: 26,
                                color: RuvoColors.muted,
                              ),
                            );
                          })()
                        : ruvoMenuPhoto(
                            widget.resolvePhotoPath(photo),
                            fit: BoxFit.cover,
                            cacheWidth: 260,
                            gaplessPlayback: true,
                            filterQuality: FilterQuality.low,
                            loadingBuilder: (context, child, progress) {
                              if (progress == null) return child;
                              return Container(
                                color: RuvoColors.surfaceTint,
                                alignment: Alignment.center,
                                child: const Icon(
                                  Icons.restaurant_rounded,
                                  size: 24,
                                  color: RuvoColors.cardBorder,
                                ),
                              );
                            },
                            errorBuilder: (_, _, _) => Container(
                              color: RuvoColors.surfaceTint,
                              alignment: Alignment.center,
                              child: const Icon(
                          Icons.restaurant_rounded,
                          color: RuvoColors.muted,
                        ),
                      ),
                    ),
                  ),
                  if (minPrice != null)
                    Positioned(
                      top: 8,
                      left: 8,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: RuvoColors.darkDock.withValues(alpha: 0.84),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          portions.length > 1
                              ? 'From Rs. $minPrice'
                              : 'Rs. $minPrice',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 11,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                    ),
                  Positioned(
                    top: 8,
                    right: 8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: anyAvail
                            ? RuvoColors.green
                            : const Color(0xFFDC2626),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        anyAvail ? '● In Stock' : '✕ Sold Out',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 10,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 2),
            child: Text(
              name,
              style: const TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 15,
                color: RuvoColors.text,
              ),
            ),
          ),
          for (final portion in portions) _portionRow(catalog, portion),
        ],
      ),
    );
  }

  Widget _portionRow(_DriverCatalog catalog, Map<String, dynamic> item) {
    final id = item['id'] as int;
    final available = _availability[id] ?? (item['available'] == true);
    final portion = item['portion'] as String?;
    final price = (item['price'] as num?)?.round() ?? 0;
    final orig = (item['original_price'] as num?)?.round();
    final hasDiscount = orig != null && orig > price;
    final offerLabel = (item['offer_label'] as String?)?.trim() ?? '';
    final label = portion == null || portion == 'Single serving'
        ? 'Rs. $price'
        : '$portion · Rs. $price';
    return ListTile(
      dense: true,
      title: Wrap(
        spacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            label,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          if (hasDiscount)
            Text(
              'Rs. $orig',
              style: const TextStyle(
                fontSize: 12,
                color: RuvoColors.muted,
                decoration: TextDecoration.lineThrough,
              ),
            ),
          if (offerLabel.isNotEmpty || hasDiscount)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: const Color(0xFFFEF3C7),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                offerLabel.isNotEmpty
                    ? offerLabel
                    : '${(((orig! - price) * 100) / orig).round()}% OFF',
                style: const TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFFB45309),
                ),
              ),
            ),
        ],
      ),
      subtitle: Text(available ? 'Available' : 'Sold out'),
      onTap: () => _edit(catalog, item: {...item, 'available': available}),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: 'Edit dish',
            visualDensity: VisualDensity.compact,
            color: RuvoColors.orangeDark,
            icon: const Icon(Icons.edit_outlined, size: 20),
            onPressed: _savingItems.contains(id)
                ? null
                : () => _edit(catalog, item: {...item, 'available': available}),
          ),
          IconButton(
            tooltip: 'Delete dish',
            visualDensity: VisualDensity.compact,
            color: Colors.redAccent,
            icon: const Icon(Icons.delete_outline_rounded, size: 20),
            onPressed: _savingItems.contains(id)
                ? null
                : () => _deleteItem(item),
          ),
          Tooltip(
            message: available ? 'Mark sold out' : 'Mark available',
            child: Switch(
              value: available,
              onChanged: _savingItems.contains(id)
                  ? null
                  : (value) => _changeAvailability(id, value),
            ),
          ),
        ],
      ),
    );
  }
}

Future<DriverPhotoPicker?> _choosePhotoSource(
  BuildContext context,
  DriverPhotoPicker gallery,
  DriverPhotoPicker? camera,
) {
  if (camera == null) return Future.value(gallery);
  return showModalBottomSheet<DriverPhotoPicker>(
    context: context,
    builder: (context) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.photo_camera_outlined),
            title: const Text('Take photo'),
            onTap: () => Navigator.pop(context, camera),
          ),
          ListTile(
            leading: const Icon(Icons.photo_library_outlined),
            title: const Text('Choose from gallery'),
            onTap: () => Navigator.pop(context, gallery),
          ),
        ],
      ),
    ),
  );
}

class _CatalogPhoto extends StatelessWidget {
  const _CatalogPhoto(this.photo, this.resolvePhotoPath, {this.size = 48});

  final String? photo;
  final String Function(String) resolvePhotoPath;
  final double size;

  @override
  Widget build(BuildContext context) {
    const placeholder = Center(child: Icon(Icons.restaurant));
    final path = photo;
    Widget content = placeholder;
    if (path != null && path.startsWith('data:')) {
      try {
        content = Image.memory(
          UriData.parse(path).contentAsBytes(),
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) => placeholder,
        );
      } on FormatException {
        content = placeholder;
      }
    } else if (path != null && (path.startsWith('/') || path.startsWith('http'))) {
      content = ruvoMenuPhoto(
        resolvePhotoPath(path),
        fit: BoxFit.cover,
        cacheWidth: 160,
        errorBuilder: (_, _, _) => placeholder,
      );
    }
    return SizedBox.square(
      dimension: size,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: ColoredBox(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          child: content,
        ),
      ),
    );
  }
}

String _formatLocalDateTime(DateTime dt) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final target = DateTime(dt.year, dt.month, dt.day);
  final diffDays = target.difference(today).inDays;
  final dayLabel = switch (diffDays) {
    0 => 'Today',
    1 => 'Tomorrow',
    _ => '${dt.day}/${dt.month}',
  };
  final hour12 = dt.hour % 12 == 0 ? 12 : dt.hour % 12;
  final min = dt.minute.toString().padLeft(2, '0');
  final ampm = dt.hour >= 12 ? 'PM' : 'AM';
  return '$dayLabel $hour12:$min $ampm';
}

Future<DateTime?> _pickOfferDateTime(
  BuildContext context, {
  required DateTime initial,
  required DateTime firstDate,
}) async {
  final date = await showDatePicker(
    context: context,
    initialDate: initial.isBefore(firstDate) ? firstDate : initial,
    firstDate: firstDate,
    lastDate: firstDate.add(const Duration(days: 30)),
  );
  if (date == null || !context.mounted) return null;
  final time = await showTimePicker(
    context: context,
    initialTime: TimeOfDay.fromDateTime(initial),
  );
  if (time == null) return null;
  return DateTime(date.year, date.month, date.day, time.hour, time.minute);
}

enum _OfferScheduleMode { nowUntil, fromUntil }

class _OfferSchedulePicker extends StatelessWidget {
  const _OfferSchedulePicker({
    required this.mode,
    required this.startsAt,
    required this.endsAt,
    required this.enabled,
    required this.onModeChanged,
    required this.onStartsAtChanged,
    required this.onEndsAtChanged,
  });

  final _OfferScheduleMode mode;
  final DateTime startsAt;
  final DateTime? endsAt;
  final bool enabled;
  final ValueChanged<_OfferScheduleMode> onModeChanged;
  final ValueChanged<DateTime> onStartsAtChanged;
  final ValueChanged<DateTime?> onEndsAtChanged;

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final midnight = DateTime(now.year, now.month, now.day, 23, 59);
    final tonightEnd = midnight.difference(now).inMinutes < 60
        ? now.add(const Duration(hours: 2))
        : midnight;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF17171D), Color(0xFF281710)],
        ),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: RuvoColors.orange.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.schedule_rounded,
                color: Color(0xFFF59E0B),
                size: 16,
              ),
              const SizedBox(width: 6),
              const Expanded(
                child: Text(
                  'Offer Schedule',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              SegmentedButton<_OfferScheduleMode>(
                showSelectedIcon: false,
                style: ButtonStyle(
                  visualDensity: VisualDensity.compact,
                  foregroundColor: WidgetStateProperty.resolveWith(
                    (states) => states.contains(WidgetState.selected)
                        ? Colors.white
                        : Colors.white70,
                  ),
                  backgroundColor: WidgetStateProperty.resolveWith(
                    (states) => states.contains(WidgetState.selected)
                        ? RuvoColors.orange
                        : const Color(0xFF23232D),
                  ),
                ),
                segments: const [
                  ButtonSegment(
                    value: _OfferScheduleMode.nowUntil,
                    label: Text('Now → Until', style: TextStyle(fontSize: 11)),
                  ),
                  ButtonSegment(
                    value: _OfferScheduleMode.fromUntil,
                    label: Text('From → Until', style: TextStyle(fontSize: 11)),
                  ),
                ],
                selected: {mode},
                onSelectionChanged: enabled
                    ? (s) => onModeChanged(s.first)
                    : null,
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (mode == _OfferScheduleMode.nowUntil) ...[
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final (label, targetEnd) in <(String, DateTime?)>[
                  ('Tonight', tonightEnd),
                  ('+2 hrs', now.add(const Duration(hours: 2))),
                  ('+4 hrs', now.add(const Duration(hours: 4))),
                  ('1 day', now.add(const Duration(days: 1))),
                  ('3 days', now.add(const Duration(days: 3))),
                  ('No limit', null),
                ])
                  ActionChip(
                    visualDensity: VisualDensity.compact,
                    backgroundColor: const Color(0xFF262632),
                    side: BorderSide(
                      color: (targetEnd == null && endsAt == null)
                          ? RuvoColors.orange
                          : Colors.white24,
                    ),
                    label: Text(
                      label,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    onPressed: enabled ? () => onEndsAtChanged(targetEnd) : null,
                  ),
              ],
            ),
            const SizedBox(height: 8),
            InkWell(
              onTap: !enabled
                  ? null
                  : () async {
                      final picked = await _pickOfferDateTime(
                        context,
                        initial: endsAt ?? tonightEnd,
                        firstDate: DateTime(now.year, now.month, now.day),
                      );
                      if (picked != null) onEndsAtChanged(picked);
                    },
              borderRadius: BorderRadius.circular(10),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 9,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFF22222C),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.white24),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.event_available_rounded,
                      color: Color(0xFFFBBF24),
                      size: 16,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        endsAt == null
                            ? 'Live now · No end time (tap to set exact time)'
                            : 'Live now → Ends ${_formatLocalDateTime(endsAt!)}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const Icon(
                      Icons.edit_calendar_rounded,
                      color: RuvoColors.orange,
                      size: 16,
                    ),
                  ],
                ),
              ),
            ),
          ] else ...[
            Row(
              children: [
                Expanded(
                  child: InkWell(
                    onTap: !enabled
                        ? null
                        : () async {
                            final picked = await _pickOfferDateTime(
                              context,
                              initial: startsAt,
                              firstDate: DateTime(now.year, now.month, now.day),
                            );
                            if (picked != null) {
                              onStartsAtChanged(picked);
                              if (endsAt == null || !endsAt!.isAfter(picked)) {
                                onEndsAtChanged(
                                  picked.add(const Duration(hours: 4)),
                                );
                              }
                            }
                          },
                    borderRadius: BorderRadius.circular(10),
                    child: Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0xFF22222C),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.white24),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'FROM',
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.6),
                              fontSize: 9.5,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            _formatLocalDateTime(startsAt),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 6),
                  child: Icon(
                    Icons.arrow_forward_rounded,
                    color: RuvoColors.orange,
                    size: 16,
                  ),
                ),
                Expanded(
                  child: InkWell(
                    onTap: !enabled
                        ? null
                        : () async {
                            final base = endsAt ??
                                startsAt.add(const Duration(hours: 4));
                            final picked = await _pickOfferDateTime(
                              context,
                              initial: base,
                              firstDate: DateTime(
                                startsAt.year,
                                startsAt.month,
                                startsAt.day,
                              ),
                            );
                            if (picked != null) onEndsAtChanged(picked);
                          },
                    borderRadius: BorderRadius.circular(10),
                    child: Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0xFF22222C),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.white24),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'UNTIL',
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.6),
                              fontSize: 9.5,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            endsAt != null
                                ? _formatLocalDateTime(endsAt!)
                                : 'Pick end time',
                            style: const TextStyle(
                              color: Color(0xFFFDE68A),
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

String? _formatOfferRemaining(Object? rawIso) {
  if (rawIso is! String || rawIso.isEmpty) return null;
  final expiry = DateTime.tryParse(rawIso)?.toLocal();
  if (expiry == null) return null;
  final diff = expiry.difference(DateTime.now());
  if (diff.isNegative || diff.inMinutes < 1) return 'Ending soon';
  if (diff.inDays >= 1) {
    final hrs = diff.inHours % 24;
    return hrs > 0 ? '${diff.inDays}d ${hrs}h left' : '${diff.inDays}d left';
  }
  if (diff.inHours >= 1) {
    final mins = diff.inMinutes % 60;
    return '${diff.inHours}h ${mins}m left';
  }
  return '${diff.inMinutes}m left';
}

const _kRuvoMenuCategories = <String>[
  'Auto',
  'Fried Rice',
  'Kotthu',
  'Dolphin Kotthu',
  'Curries',
  'Parotta and curry',
  'Hoppers',
  'String hoppers and curry',
  'Pittu, rotti and noodles',
  'Short Eats',
  'Bundy packs',
  'Drinks & Desserts',
];

enum _DishPortionMode { single, normalFull, halfFull }

class _DriverDishEditor extends StatefulWidget {
  const _DriverDishEditor({
    required this.request,
    required this.token,
    required this.catalog,
    required this.resolvePhotoPath,
    required this.pickPhoto,
    required this.capturePhoto,
    required this.item,
  });

  final DriverFoodRequest request;
  final String token;
  final _DriverCatalog catalog;
  final String Function(String) resolvePhotoPath;
  final DriverPhotoPicker pickPhoto;
  final DriverPhotoPicker? capturePhoto;
  final Map<String, dynamic>? item;

  @override
  State<_DriverDishEditor> createState() => _DriverDishEditorState();
}

class _DriverDishEditorState extends State<_DriverDishEditor> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(
    text: widget.item?['name'] as String?,
  );
  late final _price = TextEditingController(
    text: widget.item?['price']?.toString(),
  );
  final _secondPrice = TextEditingController();
  late final _originalPrice = TextEditingController(
    text: widget.item?['original_price']?.toString(),
  );
  late String _offerLabel = (widget.item?['offer_label'] as String?) ?? '';
  late _OfferScheduleMode _offerMode =
      (widget.item?['offer_starts_at'] is String &&
              (widget.item?['offer_starts_at'] as String).isNotEmpty)
          ? _OfferScheduleMode.fromUntil
          : _OfferScheduleMode.nowUntil;
  late DateTime _offerStartsAt =
      DateTime.tryParse((widget.item?['offer_starts_at'] as String?) ?? '')
          ?.toLocal() ??
      DateTime.now().add(const Duration(hours: 1));
  late DateTime? _offerEndsAt =
      DateTime.tryParse((widget.item?['offer_expires_at'] as String?) ?? '')
          ?.toLocal() ??
      (() {
        final now = DateTime.now();
        final midnight = DateTime(now.year, now.month, now.day, 23, 59);
        return midnight.difference(now).inMinutes < 60
            ? now.add(const Duration(hours: 2))
            : midnight;
      })();
  late int? _seller =
      widget.item?['seller_id'] as int? ??
      (widget.catalog.sellers.length == 1
          ? widget.catalog.sellers.single['id'] as int
          : null);
  late final _pickup = TextEditingController(
    text: widget.item?['pickup_address'] as String? ?? _defaultPickup(_seller),
  );
  late bool _available = widget.item?['available'] != false;
  String _selectedCategory = 'Auto';
  _DishPortionMode _portionMode = _DishPortionMode.single;
  String? _photo;
  bool _picking = false;
  bool _saving = false;

  String? _defaultPickup(int? seller) {
    if (seller == null) return null;
    final addresses = {
      for (final item in widget.catalog.items)
        if (item['seller_id'] == seller)
          if (item['pickup_address'] case final String pickup
              when pickup.isNotEmpty)
            pickup,
    };
    return addresses.length == 1 ? addresses.single : null;
  }

  @override
  void dispose() {
    _name.dispose();
    _price.dispose();
    _secondPrice.dispose();
    _originalPrice.dispose();
    _pickup.dispose();
    super.dispose();
  }

  Future<void> _selectPhoto() async {
    setState(() => _picking = true);
    try {
      final pick = await _choosePhotoSource(
        context,
        widget.pickPhoto,
        widget.capturePhoto,
      );
      if (pick == null || !mounted) return;
      final image = await pick();
      if (mounted && image != null) setState(() => _photo = image);
    } catch (error) {
      if (mounted) _message(context, 'Could not open the food photo. $error');
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  String _formatDishName(String rawName, {String? portion}) {
    final clean = rawName.trim();
    if (clean.contains(' · ')) return clean;
    final hasPortion = portion != null && portion.isNotEmpty;
    if (_selectedCategory == 'Auto' && !hasPortion) return clean;
    final cat = _selectedCategory == 'Auto' ? 'Other food' : _selectedCategory;
    final partPortion = hasPortion ? portion : 'Single serving';
    return '$cat · $clean · $partPortion';
  }

  Future<void> _save() async {
    if (_saving || !_form.currentState!.validate()) return;
    setState(() => _saving = true);
    try {
      final existing = widget.item;
      if (existing == null && _portionMode != _DishPortionMode.single) {
        final firstLabel =
            _portionMode == _DishPortionMode.normalFull ? 'Normal' : 'Half';
        final firstPrice = int.parse(_price.text.trim());
        final fullPrice = int.parse(_secondPrice.text.trim());
        await widget.request(
          '/api/food/driver/menu/bulk',
          token: widget.token,
          body: {
            'seller_id': _seller,
            'pickup_address': _pickup.text.trim(),
            'items': [
              {
                'name': _formatDishName(_name.text, portion: firstLabel),
                'price': firstPrice,
                if (_photo != null) 'photo': _photo,
                'available': _available,
              },
              {
                'name': _formatDishName(_name.text, portion: 'Full'),
                'price': fullPrice,
                if (_photo != null) 'photo': _photo,
                'available': _available,
              },
            ],
          },
        );
      } else {
        final parsedOrig = int.tryParse(_originalPrice.text.trim());
        final parsedPrice = int.parse(_price.text.trim());
        final cleanOffer = _offerLabel.trim();
        final hasOffer =
            (parsedOrig != null && parsedOrig > parsedPrice) ||
            cleanOffer.isNotEmpty;
        if (hasOffer &&
            _offerMode == _OfferScheduleMode.fromUntil &&
            _offerEndsAt != null &&
            !_offerEndsAt!.isAfter(_offerStartsAt)) {
          _message(context, 'Offer end time must be after start time.');
          return;
        }
        final startsIso =
            (hasOffer && _offerMode == _OfferScheduleMode.fromUntil)
                ? _offerStartsAt.toUtc().toIso8601String()
                : null;
        final endsIso =
            (hasOffer && _offerEndsAt != null)
                ? _offerEndsAt!.toUtc().toIso8601String()
                : null;
        await widget.request(
          '/api/food/driver/menu',
          token: widget.token,
          body: {
            'id': ?existing?['id'],
            'seller_id': ?_seller,
            'name': existing == null
                ? _formatDishName(_name.text)
                : _name.text.trim(),
            'price': parsedPrice,
            if (parsedOrig != null && parsedOrig > parsedPrice)
              'original_price': parsedOrig,
            if (cleanOffer.isNotEmpty) 'offer_label': cleanOffer,
            'offer_starts_at': ?startsIso,
            'offer_expires_at': ?endsIso,
            'pickup_address': _pickup.text.trim(),
            'photo': ?_photo,
            'available': _available,
          },
        );
      }
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted) _message(context, 'Could not save the food item. $error');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final existing = widget.item;
    final isMultiPortion =
        existing == null && _portionMode != _DishPortionMode.single;
    final firstPriceLabel = switch (_portionMode) {
      _DishPortionMode.single => 'Price in whole rupees',
      _DishPortionMode.normalFull => 'Normal price (Rs.)',
      _DishPortionMode.halfFull => 'Half price (Rs.)',
    };
    return PopScope(
      canPop: !_saving,
      child: Scaffold(
        appBar: AppBar(
          title: Text(existing == null ? 'Add food' : 'Edit food'),
        ),
        bottomNavigationBar: SafeArea(
          minimum: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          child: SizedBox(
            height: 50,
            child: FilledButton(
              onPressed: _picking || _saving ? null : _save,
              child: Text(
                _saving
                    ? 'Saving…'
                    : (isMultiPortion ? 'Save both portions' : 'Save food'),
              ),
            ),
          ),
        ),
        body: Form(
          key: _form,
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Center(
                child: _CatalogPhoto(
                  _photo ?? existing?['photo'] as String?,
                  widget.resolvePhotoPath,
                  size: 112,
                ),
              ),
              TextButton.icon(
                onPressed: _picking || _saving ? null : _selectPhoto,
                icon: const Icon(Icons.add_a_photo_outlined),
                label: Text(
                  _photo == null && existing == null
                      ? 'Add food photo'
                      : 'Change food photo',
                ),
              ),
              if (existing == null && widget.catalog.sellers.length > 1)
                DropdownButtonFormField<int>(
                  initialValue: _seller,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Seller'),
                  items: [
                    for (final seller in widget.catalog.sellers)
                      DropdownMenuItem(
                        value: seller['id'] as int,
                        child: Text(
                          seller['name'] as String,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: _saving
                      ? null
                      : (seller) {
                          setState(() {
                            _seller = seller;
                            _pickup.text = _defaultPickup(seller) ?? '';
                          });
                        },
                  validator: (seller) =>
                      seller == null ? 'Choose a seller.' : null,
                ),
              if (existing == null) ...[
                const SizedBox(height: 6),
                const Text(
                  'Category (optional)',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: RuvoColors.muted,
                  ),
                ),
                const SizedBox(height: 6),
                SizedBox(
                  height: 38,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: _kRuvoMenuCategories.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 6),
                    itemBuilder: (_, index) {
                      final cat = _kRuvoMenuCategories[index];
                      final selected = _selectedCategory == cat;
                      return ChoiceChip(
                        label: Text(cat),
                        selected: selected,
                        onSelected: _saving
                            ? null
                            : (_) => setState(() => _selectedCategory = cat),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 10),
                const Text(
                  'Portions',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: RuvoColors.muted,
                  ),
                ),
                const SizedBox(height: 6),
                SegmentedButton<_DishPortionMode>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(
                      value: _DishPortionMode.single,
                      label: Text('Single'),
                    ),
                    ButtonSegment(
                      value: _DishPortionMode.normalFull,
                      label: Text('Normal + Full'),
                    ),
                    ButtonSegment(
                      value: _DishPortionMode.halfFull,
                      label: Text('Half + Full'),
                    ),
                  ],
                  selected: {_portionMode},
                  onSelectionChanged: _saving
                      ? null
                      : (selection) =>
                          setState(() => _portionMode = selection.first),
                ),
                const SizedBox(height: 10),
              ],
              TextFormField(
                controller: _name,
                enabled: !_saving,
                maxLength: 120,
                decoration: const InputDecoration(labelText: 'Food name'),
                validator: (value) => (value?.trim().length ?? 0) < 2
                    ? 'Enter the food name.'
                    : null,
              ),
              TextFormField(
                controller: _price,
                enabled: !_saving,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: firstPriceLabel,
                  prefixText: 'Rs. ',
                ),
                validator: (value) {
                  final price = int.tryParse(value?.trim() ?? '');
                  return price == null || price < 1 || price > 1000000
                      ? 'Enter a price from Rs. 1 to Rs. 1,000,000.'
                      : null;
                },
              ),
              if (isMultiPortion) ...[
                const SizedBox(height: 10),
                TextFormField(
                  controller: _secondPrice,
                  enabled: !_saving,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Full price (Rs.)',
                    prefixText: 'Rs. ',
                  ),
                  validator: (value) {
                    final price = int.tryParse(value?.trim() ?? '');
                    return price == null || price < 1 || price > 1000000
                        ? 'Enter a Full price from Rs. 1 to Rs. 1,000,000.'
                        : null;
                  },
                ),
              ],
              UseCurrentPickupLocation(controller: _pickup, enabled: !_saving),
              TextFormField(
                controller: _pickup,
                enabled: !_saving,
                maxLength: 500,
                decoration: const InputDecoration(labelText: 'Pickup address'),
                validator: (value) => (value?.trim().length ?? 0) < 3
                    ? 'Enter the address for collection.'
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
              if (!isMultiPortion) ...[
                const SizedBox(height: 8),
                const Text(
                  'Offer / Discount (optional)',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: RuvoColors.muted,
                  ),
                ),
                const SizedBox(height: 6),
                TextField(
                  controller: _originalPrice,
                  enabled: !_saving,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Old price before discount (crossed out)',
                    prefixText: 'Rs. ',
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final badge in const [
                      '',
                      "Today's Offer",
                      'Special Today',
                      'Flash Deal',
                    ])
                      ChoiceChip(
                        label: Text(badge.isEmpty ? 'No badge' : badge),
                        selected: _offerLabel == badge,
                        onSelected: _saving
                            ? null
                            : (_) => setState(() => _offerLabel = badge),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                _OfferSchedulePicker(
                  mode: _offerMode,
                  startsAt: _offerStartsAt,
                  endsAt: _offerEndsAt,
                  enabled: !_saving,
                  onModeChanged: (m) => setState(() => _offerMode = m),
                  onStartsAtChanged: (dt) =>
                      setState(() => _offerStartsAt = dt),
                  onEndsAtChanged: (dt) => setState(() => _offerEndsAt = dt),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class DriverLiveLocationControl extends StatefulWidget {
  const DriverLiveLocationControl({
    super.key,
    required this.token,
    required this.request,
    this.orderId,
    this.activeOrderIds = const [],
    required this.locate,
    this.watchLocation,
    this.onPosition,
  });

  final String token;
  final DriverFoodRequest request;
  final int? orderId;
  final List<int> activeOrderIds;
  final DriverLocation locate;
  final Stream<Map<String, Object?>> Function()? watchLocation;
  final ValueChanged<LatLng>? onPosition;

  @override
  State<DriverLiveLocationControl> createState() =>
      _DriverLiveLocationControlState();
}

class _DriverLiveLocationControlState extends State<DriverLiveLocationControl>
    with WidgetsBindingObserver, AutomaticKeepAliveClientMixin {
  Timer? _timer;
  StreamSubscription<Map<String, Object?>>? _watch;
  Future<Map<String, dynamic>>? _sending;
  int _generation = 0;
  int? _samplingGeneration;
  bool _sharing = false;
  bool _stopping = false;
  bool _stopFailed = false;
  String? _status;

  @override
  bool get wantKeepAlive => _sharing || _stopping || _stopFailed;

  String get _path => widget.orderId == null
      ? '/api/food/driver/location'
      : '/api/food/driver/orders/${widget.orderId}/location';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    unawaited(_watch?.cancel());
    if (_sharing || _stopFailed) {
      _sharing = false;
      _generation++;
      unawaited(_disableAfter(_sending).catchError((Object _) {}));
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_sharing || widget.watchLocation != null) return;
    if (state == AppLifecycleState.resumed) {
      setState(() => _status = 'Updating your location…');
      unawaited(_publish(_generation));
    } else if (state == AppLifecycleState.paused) {
      setState(() => _status = 'Sharing resumes when you return to RUVO.');
    }
  }

  bool get _foreground {
    final state = WidgetsBinding.instance.lifecycleState;
    return state == null ||
        state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive;
  }

  bool _isCurrent(int generation) =>
      mounted && _sharing && _generation == generation;

  void _start() {
    if (_sharing || _stopping || _stopFailed) return;
    final generation = ++_generation;
    setState(() {
      _sharing = true;
      _status = widget.watchLocation == null
          ? 'Finding your location…'
          : 'Waiting for a fresh GPS fix (accurate to 80 m or better)…';
    });
    updateKeepAlive();
    if (widget.watchLocation case final watch?) {
      _watch = watch().listen(
        (coordinates) => unawaited(_publish(generation, coordinates)),
        onError: (Object error) {
          if (_isCurrent(generation)) {
            unawaited(
              _stop(
                reason: 'Location could not start. Check precise location permission and try again.',
              ),
            );
          }
        },
      );
      return;
    }
    _timer = Timer.periodic(const Duration(seconds: 12), (_) {
      if (_foreground) unawaited(_publish(generation));
    });
    unawaited(_publish(generation));
  }

  Future<void> _publish(int generation, [Map<String, Object?>? fix]) async {
    if (!_isCurrent(generation) ||
        (fix == null && !_foreground) ||
        _samplingGeneration == generation) {
      return;
    }
    _samplingGeneration = generation;
    Future<Map<String, dynamic>>? sent;
    try {
      final coordinates = fix ?? await widget.locate();
      if (!mounted || !_sharing || _generation != generation) return;
      if (fix == null && !_foreground) return;
      final latitude = coordinates['latitude'];
      final longitude = coordinates['longitude'];
      if (latitude is! num || longitude is! num) {
        throw const FormatException('Location unavailable.');
      }
      widget.onPosition?.call(LatLng(latitude.toDouble(), longitude.toDouble()));
      sent = widget.request(
        _path,
        token: widget.token,
        body: {'enabled': true, 'latitude': latitude, 'longitude': longitude},
      );
      _sending = sent;
      final driverId = extractJwtUserId(widget.token);
      final liveOrderIds = <int>{
        if (widget.orderId != null) widget.orderId!,
        ...widget.activeOrderIds,
      };
      for (final oid in liveOrderIds) {
        unawaited(
          RuvoFirebase.publishOrderLive(
            orderId: oid,
            status: 'picked_up',
            driverId: driverId,
            driverLat: latitude.toDouble(),
            driverLng: longitude.toDouble(),
          ),
        );
      }
      await sent;
      if (_isCurrent(generation)) {
        setState(
          () => _status = widget.orderId == null
              ? 'Sharing with customers on your active deliveries.'
              : 'Sharing with this customer.',
        );
      }
    } catch (_) {
      if (_isCurrent(generation)) {
        setState(() {
          _status = 'Could not send location. Waiting for the next update.';
        });
      }
    } finally {
      if (_samplingGeneration == generation) _samplingGeneration = null;
      if (_sending == sent) _sending = null;
    }
  }

  Future<void> _disableAfter(Future<Map<String, dynamic>>? pending) async {
    final path = _path;
    final send = widget.request;
    final token = widget.token;
    final liveOrderIds = <int>{
      if (widget.orderId != null) widget.orderId!,
      ...widget.activeOrderIds,
    };
    try {
      await pending;
    } catch (_) {
      // A timed-out update might still have reached the server.
    }
    for (final oid in liveOrderIds) {
      unawaited(RuvoFirebase.clearOrderLocation(orderId: oid));
    }
    await send(path, token: token, body: {'enabled': false});
  }

  Future<void> _stop({String? reason}) async {
    if (_stopping || (!_sharing && !_stopFailed)) return;
    _timer?.cancel();
    _generation++;
    setState(() {
      _sharing = false;
      _stopping = true;
      _status = 'Stopping location sharing…';
    });
    var failed = false;
    try {
      await _watch?.cancel();
      _watch = null;
      await _disableAfter(_sending);
    } catch (_) {
      failed = true;
    }
    if (!mounted) return;
    setState(() {
      _stopping = false;
      _stopFailed = failed;
      _status = failed
          ? 'Updates stopped on this device. The last shared location will expire shortly.'
          : reason;
    });
    updateKeepAlive();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 8),
        const Text('Live location'),
        Text(
          _status ??
              (widget.orderId == null
                  ? 'Share your location with customers on your active deliveries.'
                  : 'Share your position with this customer while this screen is open.'),
        ),
        TextButton.icon(
          onPressed: _stopping
              ? null
              : _sharing || _stopFailed
              ? () => _stop()
              : _start,
          icon: Icon(
            _sharing ? Icons.location_off_outlined : Icons.my_location,
          ),
          label: Text(
            _stopping
                ? 'Stopping…'
                : _sharing
                ? 'Stop sharing location'
                : _stopFailed
                ? 'Retry stopping'
                : 'Share live location',
          ),
        ),
      ],
    );
  }
}

class BuyerDriverLocationScreen extends StatefulWidget {
  const BuyerDriverLocationScreen({
    super.key,
    required this.token,
    required this.request,
    required this.orderId,
    this.customerLat,
    this.customerLng,
    this.driverName,
    this.driverPhone,
  });

  final String token;
  final DriverFoodRequest request;
  final int orderId;
  final double? customerLat;
  final double? customerLng;
  final String? driverName;
  final String? driverPhone;

  @override
  State<BuyerDriverLocationScreen> createState() =>
      _BuyerDriverLocationScreenState();
}

class _BuyerDriverLocationScreenState extends State<BuyerDriverLocationScreen>
    with WidgetsBindingObserver {
  final _map = MapController();
  Timer? _poll;
  StreamSubscription<Map<String, dynamic>?>? _liveOrderSub;
  LatLng? _position;
  DateTime? _updatedAt;
  DateTime? _lastFirestoreFixAt;
  bool _checking = false;
  bool _loaded = false;
  bool _mapReady = false;
  bool _stale = false;
  bool _error = false;
  bool _reconnecting = false;
  bool _orderCompleted = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
    _liveOrderSub = RuvoFirebase.streamOrderLive(widget.orderId).listen((data) {
      if (!mounted || data == null) return;
      final status = data['status'] as String?;
      if (status == 'delivered' || status == 'cancelled') {
        setState(() {
          _loaded = true;
          _error = false;
          _reconnecting = false;
          _stale = false;
          _orderCompleted = true;
          _position = null;
          _mapReady = false;
        });
        return;
      }
      final lat = data['driver_lat'];
      final lng = data['driver_lng'];
      if (lat is num && lng is num) {
        final point = LatLng(lat.toDouble(), lng.toDouble());
        final previous = _position;
        _lastFirestoreFixAt = DateTime.now();
        setState(() {
          _loaded = true;
          _error = false;
          _reconnecting = false;
          _stale = false;
          _orderCompleted = false;
          _position = point;
          _updatedAt = DateTime.now();
        });
        if (_mapReady && point != previous) {
          _map.move(point, _map.camera.zoom);
        }
      } else {
        // Rider explicitly stopped live sharing
        setState(() {
          _loaded = true;
          _stale = false;
          _position = null;
          _mapReady = false;
        });
      }
    });
    var pollTick = 0;
    _poll = Timer.periodic(const Duration(seconds: 5), (_) {
      pollTick++;
      if (!mounted || _orderCompleted || !_visible ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      final lastFix = _lastFirestoreFixAt;
      final fresh = lastFix != null &&
          DateTime.now().difference(lastFix) < const Duration(seconds: 12);
      if (fresh && pollTick % 6 != 0) return;
      _refresh();
    });
  }

  bool get _visible {
    final state = WidgetsBinding.instance.lifecycleState;
    return state != AppLifecycleState.hidden &&
        state != AppLifecycleState.paused &&
        state != AppLifecycleState.detached;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _poll?.cancel();
    unawaited(_liveOrderSub?.cancel());
    _map.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        ModalRoute.of(context)?.isCurrent == true) {
      _refresh();
    }
  }

  Future<void> _refresh() async {
    if (_checking || !_visible) return;
    _checking = true;
    try {
      final response = await widget.request(
        '/api/food/orders/${widget.orderId}/location',
        token: widget.token,
      );
      if (!mounted) return;
      final latitude = response['latitude'];
      final longitude = response['longitude'];
      final point =
          response['enabled'] == true && latitude is num && longitude is num
          ? LatLng(latitude.toDouble(), longitude.toDouble())
          : null;
      final timestamp = response['updated_at'];
      final updated = timestamp is String ? DateTime.tryParse(timestamp) : null;
      final recentFirestore =
          _lastFirestoreFixAt != null &&
          DateTime.now().difference(_lastFirestoreFixAt!) <
              const Duration(seconds: 12);
      if (point == null && recentFirestore && _position != null && !_orderCompleted) {
        // Firestore already delivered a fresher GPS fix than this HTTP poll
        return;
      }
      final previous = _position;
      setState(() {
        _loaded = true;
        _error = false;
        _reconnecting = false;
        _stale = response['stale'] == true;
        _position = point;
        _updatedAt = updated;
        if (point == null) _mapReady = false;
      });
      if (_mapReady && point != null && point != previous) {
        _map.move(point, _map.camera.zoom);
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _loaded = true;
          // Preserve last known rider pin on transient network blips instead of blanking the map.
          if (_position != null) {
            _reconnecting = true;
          } else {
            _error = true;
          }
        });
      }
    } finally {
      _checking = false;
    }
  }

  String? _etaSummary(LatLng rider, LatLng? home) {
    if (home == null) return null;
    final meters = const Distance().as(LengthUnit.Meter, rider, home);
    if (meters < 120) return 'Arriving now!';
    final km = (meters / 1000).toStringAsFixed(1);
    final mins = ((meters / 1000) / 22 * 60).ceil().clamp(1, 90);
    return '$mins min · $km km';
  }

  @override
  Widget build(BuildContext context) {
    final point = _position;
    final home = widget.customerLat != null && widget.customerLng != null
        ? LatLng(widget.customerLat!, widget.customerLng!)
        : null;
    final updated = _updatedAt;
    final age = updated == null
        ? null
        : DateTime.now().difference(updated).inSeconds.clamp(0, 45);
    final eta = point == null ? null : _etaSummary(point, home);

    return Scaffold(
      backgroundColor: RuvoColors.background,
      appBar: AppBar(
        title: const Text('Track your rider'),
        actions: [
          IconButton(
            onPressed: _refresh,
            tooltip: 'Refresh rider location',
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator())
          : point == null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 60,
                      height: 60,
                      decoration: BoxDecoration(
                        color: RuvoColors.orangeSoft,
                        borderRadius: BorderRadius.circular(18),
                      ),
                      child: const Icon(
                        Icons.location_searching_rounded,
                        color: RuvoColors.orange,
                        size: 30,
                      ),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      _orderCompleted
                          ? 'This delivery has been completed.'
                          : _error
                          ? 'Live location is unavailable for this order.'
                          : _stale
                          ? 'Waiting for a fresh location update from the rider.'
                          : 'The rider has not started sharing, or has turned sharing off.',
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
              ),
            )
          : Column(
              children: [
                Expanded(
                  child: Stack(
                    children: [
                      FlutterMap(
                        mapController: _map,
                        options: MapOptions(
                          initialCenter: point,
                          initialZoom: 15,
                          maxZoom: 19,
                          onMapReady: () => _mapReady = true,
                        ),
                        children: [
                          TileLayer(
                            urlTemplate: const String.fromEnvironment(
                              'RUVO_MAP_TILES',
                              defaultValue:
                                  'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                            ),
                            userAgentPackageName:
                                'com.blackdelivery.black_delivery_app',
                          ),
                          if (home != null)
                            PolylineLayer(
                              polylines: [
                                Polyline(
                                  points: [point, home],
                                  strokeWidth: 4.5,
                                  color: RuvoColors.orange,
                                ),
                              ],
                            ),
                          MarkerLayer(
                            markers: [
                              if (home != null)
                                Marker(
                                  point: home,
                                  width: 40,
                                  height: 40,
                                  child: Container(
                                    decoration: BoxDecoration(
                                      color: RuvoColors.green,
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: Colors.white,
                                        width: 2.5,
                                      ),
                                    ),
                                    child: const Icon(
                                      Icons.home_rounded,
                                      color: Colors.white,
                                      size: 20,
                                    ),
                                  ),
                                ),
                              Marker(
                                point: point,
                                width: 44,
                                height: 44,
                                child: Container(
                                  decoration: BoxDecoration(
                                    color: RuvoColors.orange,
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: Colors.white,
                                      width: 2.5,
                                    ),
                                    boxShadow: [
                                      BoxShadow(
                                        color: RuvoColors.orange.withValues(
                                          alpha: 0.35,
                                        ),
                                        blurRadius: 10,
                                      ),
                                    ],
                                  ),
                                  child: const Icon(
                                    Icons.delivery_dining_rounded,
                                    color: Colors.white,
                                    size: 22,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          Align(
                            alignment: Alignment.bottomRight,
                            child: Container(
                              margin: const EdgeInsets.all(6),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.82),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: const Text(
                                '© OpenStreetMap',
                                style: TextStyle(
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w600,
                                  color: Color(0xFF475569),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      Positioned(
                        top: 12,
                        left: 12,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(999),
                            boxShadow: const [
                              BoxShadow(
                                color: Colors.black12,
                                blurRadius: 8,
                              ),
                            ],
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 8,
                                height: 8,
                                decoration: BoxDecoration(
                                  color: _reconnecting
                                      ? RuvoColors.orange
                                      : RuvoColors.green,
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                _reconnecting
                                    ? 'Reconnecting…'
                                    : age == null
                                    ? 'Live'
                                    : 'Live · ${age}s ago',
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (eta != null)
                        Positioned(
                          top: 12,
                          right: 12,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: RuvoColors.text,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              eta,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                SafeArea(
                  top: false,
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                    decoration: const BoxDecoration(
                      color: Colors.white,
                      border: Border(
                        top: BorderSide(color: RuvoColors.cardBorder),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    widget.driverName != null &&
                                            widget.driverName!.isNotEmpty
                                        ? '${widget.driverName} is on the way'
                                        : 'Your rider is on the way',
                                    style: const TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                  Text(
                                    eta != null
                                        ? 'Order #${widget.orderId} · $eta'
                                        : 'Order #${widget.orderId}',
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: RuvoColors.muted,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            TextButton.icon(
                              label: const Text('Maps'),
                              icon: const Icon(
                                Icons.open_in_new_rounded,
                                size: 16,
                              ),
                              onPressed: () async {
                                final mapsUri = Uri.https(
                                  'www.google.com',
                                  '/maps/dir/',
                                  {
                                    'api': '1',
                                    'destination':
                                        '${point.latitude},${point.longitude}',
                                    'travelmode': 'driving',
                                  },
                                );
                                try {
                                  if (!kIsWeb &&
                                      defaultTargetPlatform ==
                                          TargetPlatform.android) {
                                    await const MethodChannel('ruvo/directions')
                                        .invokeMethod<void>('showPin', {
                                          'latitude': point.latitude,
                                          'longitude': point.longitude,
                                        });
                                    return;
                                  }
                                  if (!await launchUrl(
                                    mapsUri,
                                    mode: LaunchMode.externalApplication,
                                    webOnlyWindowName: '_blank',
                                  )) {
                                    throw PlatformException(
                                      code: 'maps_unavailable',
                                    );
                                  }
                                } on MissingPluginException {
                                  final opened = await launchUrl(
                                    mapsUri,
                                    mode: LaunchMode.externalApplication,
                                    webOnlyWindowName: '_blank',
                                  );
                                  if (!opened && context.mounted) {
                                    _message(
                                      context,
                                      'Could not open Google Maps.',
                                    );
                                  }
                                } on PlatformException {
                                  if (context.mounted) {
                                    _message(
                                      context,
                                      'Could not open Google Maps.',
                                    );
                                  }
                                }
                              },
                            ),
                          ],
                        ),
                        if (widget.driverPhone case final String phone
                            when phone.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: OutlinedButton.icon(
                                  onPressed: () =>
                                      callRuvoPhone(context, phone),
                                  icon: const Icon(
                                    Icons.call_outlined,
                                    size: 18,
                                  ),
                                  label: const Text('Call rider'),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: FilledButton.icon(
                                  style: FilledButton.styleFrom(
                                    backgroundColor: RuvoColors.green,
                                  ),
                                  onPressed: () => openRuvoWhatsApp(
                                    context,
                                    phone,
                                    message:
                                        'Hi, regarding my RUVO Order #${widget.orderId}.',
                                  ),
                                  icon: const Icon(
                                    Icons.chat_outlined,
                                    size: 18,
                                  ),
                                  label: const Text('WhatsApp'),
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
    );
  }
}

/// Interactive in-app multi-stop route card showing Rider + numbered stops 1, 2, 3
/// sorted by nearest saved customer delivery pin (works even when customer GPS is off).
class RiderMultiStopRouteCard extends StatefulWidget {
  const RiderMultiStopRouteCard({
    super.key,
    required this.orderedStops,
    this.riderPosition,
  });

  final List<({Map<String, dynamic> order, double? legKm})> orderedStops;
  final LatLng? riderPosition;

  @override
  State<RiderMultiStopRouteCard> createState() =>
      _RiderMultiStopRouteCardState();
}

class _RiderMultiStopRouteCardState extends State<RiderMultiStopRouteCard> {
  final MapController _mapController = MapController();
  bool _mapReady = false;

  @override
  void dispose() {
    _mapController.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant RiderMultiStopRouteCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_mapReady && widget.riderPosition != null && widget.riderPosition != oldWidget.riderPosition) {
      _mapController.move(widget.riderPosition!, _mapController.camera.zoom);
    }
  }

  Future<void> _openFullGoogleRoute(
    BuildContext context,
    List<LatLng> pins,
  ) async {
    if (pins.isEmpty) return;
    final capped = pins.length > 10 ? pins.sublist(0, 10) : pins;
    final coords = [
      for (final p in capped) '${p.latitude},${p.longitude}',
    ];
    final routeUri = Uri.https('www.google.com', '/maps/dir/', {
      'api': '1',
      'destination': coords.last,
      'travelmode': 'driving',
      'dir_action': 'navigate',
      if (coords.length > 1)
        'waypoints': coords.sublist(0, coords.length - 1).join('|'),
    });
    try {
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        await const MethodChannel('ruvo/directions').invokeMethod<void>(
          'openRoute',
          {
            'stops': [
              for (final p in capped)
                {'latitude': p.latitude, 'longitude': p.longitude},
            ],
          },
        );
        return;
      }
      if (!await launchUrl(
        routeUri,
        mode: LaunchMode.externalApplication,
        webOnlyWindowName: '_blank',
      )) {
        throw PlatformException(code: 'maps_unavailable');
      }
    } on MissingPluginException {
      final opened = await launchUrl(
        routeUri,
        mode: LaunchMode.externalApplication,
        webOnlyWindowName: '_blank',
      );
      if (!opened && context.mounted) {
        _message(context, 'Could not open Google Maps route.');
      }
    } on PlatformException {
      if (context.mounted) {
        _message(context, 'Could not open Google Maps route.');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final pinStops = <({int number, LatLng point, String label})>[];
    for (var i = 0; i < widget.orderedStops.length; i++) {
      final order = widget.orderedStops[i].order;
      final lat = order['latitude'];
      final lng = order['longitude'];
      if (lat is num && lng is num) {
        pinStops.add((
          number: i + 1,
          point: LatLng(lat.toDouble(), lng.toDouble()),
          label: 'Order #${order['id']}',
        ));
      }
    }
    if (pinStops.isEmpty) return const SizedBox.shrink();

    final riderPosition = widget.riderPosition;
    final routePoints = <LatLng>[
      ?riderPosition,
      for (final s in pinStops) s.point,
    ];
    final center = riderPosition ?? pinStops.first.point;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: RuvoColors.darkDock,
        borderRadius: BorderRadius.circular(20),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 185,
            child: Stack(
              children: [
                FlutterMap(
                  mapController: _mapController,
                  options: MapOptions(
                    initialCenter: center,
                    initialZoom: 13.5,
                    maxZoom: 19,
                    onMapReady: () => _mapReady = true,
                  ),
                  children: [
                    TileLayer(
                      urlTemplate: const String.fromEnvironment(
                        'RUVO_MAP_TILES',
                        defaultValue:
                            'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                      ),
                      userAgentPackageName:
                          'com.blackdelivery.black_delivery_app',
                    ),
                    if (routePoints.length >= 2)
                      PolylineLayer(
                        polylines: [
                          Polyline(
                            points: routePoints,
                            strokeWidth: 4,
                            color: RuvoColors.orange,
                          ),
                        ],
                      ),
                    MarkerLayer(
                      markers: [
                        if (riderPosition case final rPos?)
                          Marker(
                            point: rPos,
                            width: 34,
                            height: 34,
                            child: Container(
                              decoration: BoxDecoration(
                                color: RuvoColors.green,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: Colors.white,
                                  width: 2,
                                ),
                              ),
                              child: const Icon(
                                Icons.two_wheeler_rounded,
                                color: Colors.white,
                                size: 18,
                              ),
                            ),
                          ),
                        for (final stop in pinStops)
                          Marker(
                            point: stop.point,
                            width: stop.number == 1 ? 36 : 30,
                            height: stop.number == 1 ? 36 : 30,
                            child: Container(
                              decoration: BoxDecoration(
                                color: stop.number == 1
                                    ? RuvoColors.orange
                                    : RuvoColors.text,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: Colors.white,
                                  width: 2.2,
                                ),
                              ),
                              alignment: Alignment.center,
                              child: Text(
                                '${stop.number}',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w900,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                    Align(
                      alignment: Alignment.bottomRight,
                      child: Container(
                        margin: const EdgeInsets.all(6),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.82),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: const Text(
                          '© OpenStreetMap',
                          style: TextStyle(
                            fontSize: 9.5,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF475569),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                Positioned(
                  top: 10,
                  left: 10,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: RuvoColors.text,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      '${pinStops.length} ${pinStops.length == 1 ? "Stop" : "Stops"} · Nearest First',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'SMART ROUTE · ${pinStops.length} ACTIVE ${pinStops.length == 1 ? "STOP" : "STOPS"}',
                            style: const TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w900,
                              color: RuvoColors.orange,
                              letterSpacing: 0.6,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            'STOP 1: ${(widget.orderedStops.first.order['address'] as String?) ?? pinStops.first.label}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w800,
                              color: Colors.white,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (!kIsWeb &&
                        defaultTargetPlatform == TargetPlatform.android) ...[
                      const SizedBox(width: 8),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: RuvoColors.orange,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        onPressed: () => _openFullGoogleRoute(
                          context,
                          [for (final s in pinStops) s.point],
                        ),
                        icon: const Icon(Icons.alt_route_rounded, size: 16),
                        label: const Text(
                          'Route Map',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final s in pinStops)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: s.number == 1
                              ? RuvoColors.orange.withValues(alpha: 0.24)
                              : Colors.white.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          '${s.number}. ${s.label}',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w800,
                            color: s.number == 1
                                ? const Color(0xFFFFB27D)
                                : Colors.white70,
                          ),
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
  }
}

/// Computes nearest-neighbor stop order (1, 2, 3...) from rider GPS using saved delivery pins.
List<({Map<String, dynamic> order, double? legKm})> sortOrdersByNearestStop(
  List<Map<String, dynamic>> orders,
  LatLng? riderPosition,
) {
  final withPins = <Map<String, dynamic>>[];
  final withoutPins = <Map<String, dynamic>>[];
  for (final o in orders) {
    if (o['latitude'] is num && o['longitude'] is num) {
      withPins.add(o);
    } else {
      withoutPins.add(o);
    }
  }
  if (withPins.isEmpty) {
    return [for (final o in orders) (order: o, legKm: null)];
  }
  final dist = const Distance();
  final pool = List<Map<String, dynamic>>.from(withPins);
  final result = <({Map<String, dynamic> order, double? legKm})>[];
  LatLng? current = riderPosition;

  while (pool.isNotEmpty) {
    if (current == null) {
      final next = pool.removeAt(0);
      current = LatLng(
        (next['latitude'] as num).toDouble(),
        (next['longitude'] as num).toDouble(),
      );
      result.add((order: next, legKm: null));
      continue;
    }
    var bestIdx = 0;
    var bestMeters = double.infinity;
    for (var i = 0; i < pool.length; i++) {
      final candidate = LatLng(
        (pool[i]['latitude'] as num).toDouble(),
        (pool[i]['longitude'] as num).toDouble(),
      );
      final meters = dist.as(LengthUnit.Meter, current, candidate);
      if (meters < bestMeters) {
        bestMeters = meters;
        bestIdx = i;
      }
    }
    final chosen = pool.removeAt(bestIdx);
    final chosenPoint = LatLng(
      (chosen['latitude'] as num).toDouble(),
      (chosen['longitude'] as num).toDouble(),
    );
    result.add((order: chosen, legKm: bestMeters / 1000.0));
    current = chosenPoint;
  }
  for (final o in withoutPins) {
    result.add((order: o, legKm: null));
  }
  return result;
}


class _DriverPasteMenuScreen extends StatefulWidget {
  const _DriverPasteMenuScreen({
    required this.token,
    required this.request,
    required this.catalog,
    required this.resolvePhotoPath,
    this.initialItems,
    this.fromPhotoScan = false,
  });

  final String token;
  final DriverFoodRequest request;
  final _DriverCatalog catalog;
  final String Function(String) resolvePhotoPath;
  final List<Map<String, dynamic>>? initialItems;
  final bool fromPhotoScan;

  @override
  State<_DriverPasteMenuScreen> createState() => _DriverPasteMenuScreenState();
}

class _DriverPasteMenuScreenState extends State<_DriverPasteMenuScreen> {
  final _textController = TextEditingController();
  late final _pickupController = TextEditingController(
    text: _defaultPickup(_seller),
  );
  late int? _seller = widget.catalog.sellers.length == 1
      ? widget.catalog.sellers.single['id'] as int
      : null;
  late List<Map<String, dynamic>> _parsed = [
    for (final item in widget.initialItems ?? const <Map<String, dynamic>>[])
      Map<String, dynamic>.from(item),
  ];
  late bool _applyAsOffer =
      (widget.initialItems?.any((item) => item['is_offer'] == true) ?? false);
  late String _offerLabel = (() {
    for (final item in widget.initialItems ?? const <Map<String, dynamic>>[]) {
      final raw = (item['offer_label'] as String?)?.trim() ?? '';
      if (raw.isNotEmpty) return raw;
    }
    return "Today's Offer";
  })();
  _OfferScheduleMode _offerMode = _OfferScheduleMode.nowUntil;
  DateTime _offerStartsAt = DateTime.now().add(const Duration(hours: 1));
  late DateTime? _offerEndsAt = (() {
    final now = DateTime.now();
    final midnight = DateTime(now.year, now.month, now.day, 23, 59);
    return midnight.difference(now).inMinutes < 60
        ? now.add(const Duration(hours: 2))
        : midnight;
  })();
  bool _parsing = false;
  bool _saving = false;

  String? _defaultPickup(int? seller) {
    if (seller == null) return null;
    for (final item in widget.catalog.items) {
      if (item['seller_id'] == seller) {
        final pickup = item['pickup_address'];
        if (pickup is String && pickup.isNotEmpty) return pickup;
      }
    }
    return null;
  }

  @override
  void dispose() {
    _textController.dispose();
    _pickupController.dispose();
    super.dispose();
  }

  Future<void> _editParsedItem(int index) async {
    final item = _parsed[index];
    final dishCtrl = TextEditingController(
      text: (item['dish'] ?? item['name'] ?? '').toString(),
    );
    final portionCtrl = TextEditingController(
      text: (item['portion'] ?? 'Regular').toString(),
    );
    final priceCtrl = TextEditingController(
      text: (item['price'] ?? '').toString(),
    );
    var category = (item['category'] ?? 'Specials').toString();
    final updated = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Edit dish'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: dishCtrl,
                  decoration: const InputDecoration(labelText: 'Dish name'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: portionCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Portion (e.g. Regular, Normal, Full, Half)',
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: priceCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Price (Rs.)',
                    prefixText: 'Rs. ',
                  ),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  initialValue: _kRuvoMenuCategories.contains(category)
                      ? category
                      : 'Auto',
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Category'),
                  items: [
                    for (final cat in _kRuvoMenuCategories)
                      DropdownMenuItem(value: cat, child: Text(cat)),
                  ],
                  onChanged: (value) {
                    if (value != null) {
                      setDialogState(() => category = value);
                    }
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final dish = dishCtrl.text.trim();
                final portion = portionCtrl.text.trim();
                final price = int.tryParse(priceCtrl.text.trim());
                if (dish.length < 2 || price == null || price < 1) return;
                final finalCat =
                    category == 'Auto'
                        ? (item['category'] ?? 'Specials').toString()
                        : category;
                final portionLabel = portion.isEmpty ? 'Regular' : portion;
                final canonicalName =
                    (portionLabel.toLowerCase() == 'regular' ||
                            portionLabel.toLowerCase() == 'standard')
                        ? '$finalCat | $dish'
                        : '$finalCat | $dish — $portionLabel';
                Navigator.pop(context, {
                  ...item,
                  'category': finalCat,
                  'dish': dish,
                  'portion': portionLabel,
                  'name': canonicalName,
                  'price': price,
                  'confidence': 'high',
                });
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    dishCtrl.dispose();
    portionCtrl.dispose();
    priceCtrl.dispose();
    if (updated != null && mounted) {
      setState(() => _parsed[index] = updated);
    }
  }

  Future<void> _parseText() async {
    final text = _textController.text.trim();
    if (_parsing || text.length < 2) {
      _message(context, 'Paste a menu in any language or style first.');
      return;
    }
    setState(() => _parsing = true);
    try {
      final response = await widget.request(
        '/api/food/driver/menu/import-text',
        token: widget.token,
        body: {'text': text},
      );
      final items = _records(response['items'] ?? []);
      if (!mounted) return;
      final detectedOffer = response['is_offer'] == true;
      final detectedLabel = (response['offer_label'] as String?)?.trim() ?? '';
      setState(() {
        _parsed = items;
        if (detectedOffer) {
          _applyAsOffer = true;
          if (detectedLabel.isNotEmpty) _offerLabel = detectedLabel;
        }
      });
      if (items.isEmpty) {
        _message(
          context,
          'No dishes with prices found. Make sure each dish has a price number.',
        );
      }
    } catch (error) {
      if (mounted) _message(context, 'Could not recognize menu. $error');
    } finally {
      if (mounted) setState(() => _parsing = false);
    }
  }

  Future<void> _saveAll() async {
    if (_saving || _parsed.isEmpty) return;
    if (_seller == null) {
      _message(context, 'Choose a seller kitchen first.');
      return;
    }
    final pickup = _pickupController.text.trim();
    if (pickup.length < 3) {
      _message(context, 'Enter the pickup address for these dishes.');
      return;
    }
    setState(() => _saving = true);
    try {
      if (_applyAsOffer &&
          _offerMode == _OfferScheduleMode.fromUntil &&
          _offerEndsAt != null &&
          !_offerEndsAt!.isAfter(_offerStartsAt)) {
        _message(context, 'Offer end time must be after start time.');
        return;
      }
      final startsIso =
          (_applyAsOffer && _offerMode == _OfferScheduleMode.fromUntil)
              ? _offerStartsAt.toUtc().toIso8601String()
              : null;
      final endsIso =
          (_applyAsOffer && _offerEndsAt != null)
              ? _offerEndsAt!.toUtc().toIso8601String()
              : null;
      const maxBulkBatch = 100;
      var created = 0;
      var updated = 0;
      for (var start = 0; start < _parsed.length; start += maxBulkBatch) {
        final end = (start + maxBulkBatch < _parsed.length)
            ? start + maxBulkBatch
            : _parsed.length;
        final chunk = _parsed.sublist(start, end);
        final response = await widget.request(
          '/api/food/driver/menu/bulk',
          token: widget.token,
          body: {
            'seller_id': _seller,
            'pickup_address': pickup,
            'apply_as_offer': _applyAsOffer,
            if (_applyAsOffer) 'offer_label': _offerLabel,
            'offer_starts_at': ?startsIso,
            'offer_expires_at': ?endsIso,
            'items': [
              for (final item in chunk)
                {
                  'name': item['name'],
                  'price': item['price'],
                  'photo': item['photo'],
                  'available': true,
                },
            ],
          },
        );
        created += (response['created'] as num?)?.round() ?? 0;
        updated += (response['updated'] as num?)?.round() ?? 0;
      }
      if (!mounted) return;
      final msg = _applyAsOffer
          ? (updated > 0 && created > 0
              ? 'Applied $_offerLabel to $updated dishes & added $created new!'
              : updated > 0
                  ? 'Applied $_offerLabel to $updated existing dishes!'
                  : 'Added $created dishes with $_offerLabel badge!')
          : 'Added $created dishes with categories & photos!';
      _message(context, msg);
      Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted) _message(context, 'Could not save menu items. $error');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lowCount = _parsed
        .where((item) => item['confidence'] == 'low')
        .length;
    return Scaffold(
      backgroundColor: RuvoColors.background,
      appBar: AppBar(
        title: Text(
          widget.fromPhotoScan ? 'Review scanned menu' : 'Paste full menu',
        ),
      ),
      bottomNavigationBar: _parsed.isEmpty
          ? null
          : SafeArea(
              minimum: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: SizedBox(
                height: 52,
                child: FilledButton.icon(
                  onPressed: _saving ? null : _saveAll,
                  icon: const Icon(Icons.check_circle_outline_rounded),
                  label: Text(
                    _saving
                        ? 'Saving to RUVO…'
                        : (_applyAsOffer
                            ? 'Apply $_offerLabel to ${_parsed.length} dishes'
                            : 'Save all ${_parsed.length} dishes to menu'),
                  ),
                ),
              ),
            ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: RuvoColors.orangeSoft,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: RuvoColors.orangeBorder),
            ),
            child: Text(
              widget.fromPhotoScan
                  ? 'RUVO read ${_parsed.length} dishes from your menu photo with categories & photos. Tap any dish to quick-edit, then save all in 1 tap.${lowCount > 0 ? ' ($lowCount highlighted in amber to double-check.)' : ''}'
                  : 'Paste any menu in English, Sinhala, Tamil, or Singlish (e.g. from WhatsApp). RUVO automatically detects categories, portions, prices, and matching dish photos for both Rider & Customer apps.',
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(height: 12),
          if (widget.catalog.sellers.length > 1) ...[
            DropdownButtonFormField<int>(
              initialValue: _seller,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Kitchen / Seller'),
              items: [
                for (final seller in widget.catalog.sellers)
                  DropdownMenuItem(
                    value: seller['id'] as int,
                    child: Text(seller['name'] as String),
                  ),
              ],
              onChanged: _saving
                  ? null
                  : (seller) {
                      setState(() {
                        _seller = seller;
                        _pickupController.text = _defaultPickup(seller) ?? '';
                      });
                    },
            ),
            const SizedBox(height: 12),
          ],
          if (!widget.fromPhotoScan) ...[
            TextField(
              controller: _textController,
              enabled: !_parsing && !_saving,
              maxLines: 7,
              decoration: const InputDecoration(
                labelText: 'Paste menu text here',
                hintText:
                    'Example:\nKOTTU\nChicken Kottu Normal 850 / Full 1100\nචිකන් ෆ්‍රයිඩ් රයිස් - 950\nEgg Hopper 120',
                alignLabelWithHint: true,
              ),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _parsing || _saving ? null : _parseText,
              icon: const Icon(Icons.auto_awesome_rounded),
              label: Text(
                _parsing
                    ? 'Recognizing dishes & photos…'
                    : 'Recognize categories & photos',
              ),
            ),
          ],
          if (_parsed.isNotEmpty) ...[
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: _applyAsOffer
                    ? const Color(0xFFFFFBEB)
                    : RuvoColors.white,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: _applyAsOffer
                      ? const Color(0xFFF59E0B)
                      : RuvoColors.cardBorder,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: const Text(
                      'Apply as Offer / Daily Special',
                      style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
                    ),
                    subtitle: const Text(
                      'Updates matching dishes on your menu with crossed-out old prices (zero duplicates). End anytime in 1 tap.',
                      style: TextStyle(fontSize: 12),
                    ),
                    value: _applyAsOffer,
                    onChanged: _saving
                        ? null
                        : (val) => setState(() => _applyAsOffer = val),
                  ),
                  if (_applyAsOffer) ...[
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final preset in const [
                          "Today's Offer",
                          'Special Today',
                          'Flash Deal',
                        ])
                          ChoiceChip(
                            label: Text(preset),
                            selected: _offerLabel == preset,
                            onSelected: _saving
                                ? null
                                : (_) => setState(() => _offerLabel = preset),
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    _OfferSchedulePicker(
                      mode: _offerMode,
                      startsAt: _offerStartsAt,
                      endsAt: _offerEndsAt,
                      enabled: !_saving,
                      onModeChanged: (m) => setState(() => _offerMode = m),
                      onStartsAtChanged: (dt) =>
                          setState(() => _offerStartsAt = dt),
                      onEndsAtChanged: (dt) =>
                          setState(() => _offerEndsAt = dt),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 14),
            Text(
              'Pickup address for imported dishes',
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            UseCurrentPickupLocation(
              controller: _pickupController,
              enabled: !_saving,
            ),
            TextField(
              controller: _pickupController,
              enabled: !_saving,
              decoration: const InputDecoration(labelText: 'Pickup address'),
            ),
            const SizedBox(height: 16),
            Text(
              'Recognized dishes (${_parsed.length})',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 8),
            for (var i = 0; i < _parsed.length; i++)
              Card(
                margin: const EdgeInsets.only(bottom: 10),
                color: _parsed[i]['confidence'] == 'low'
                    ? const Color(0xFFFFFBEB)
                    : null,
                shape: _parsed[i]['confidence'] == 'low'
                    ? RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                        side: const BorderSide(color: Color(0xFFF59E0B)),
                      )
                    : null,
                child: ListTile(
                  onTap: _saving ? null : () => _editParsedItem(i),
                  leading: _CatalogPhoto(
                    _parsed[i]['photo'] as String?,
                    widget.resolvePhotoPath,
                    size: 52,
                  ),
                  title: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${_parsed[i]['dish']}',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                      if (_parsed[i]['confidence'] == 'low')
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFFFEF3C7),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: const Text(
                            'Check',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w800,
                              color: Color(0xFFB45309),
                            ),
                          ),
                        ),
                    ],
                  ),
                  subtitle: Text(
                    '${_parsed[i]['category']} · ${_parsed[i]['portion']} · Rs. ${_parsed[i]['price']}',
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: 'Edit dish',
                        icon: const Icon(Icons.edit_outlined, size: 20),
                        onPressed: _saving ? null : () => _editParsedItem(i),
                      ),
                      IconButton(
                        tooltip: 'Remove from import',
                        color: Colors.redAccent,
                        icon: const Icon(Icons.close_rounded, size: 20),
                        onPressed: _saving
                            ? null
                            : () => setState(() => _parsed.removeAt(i)),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }
}
