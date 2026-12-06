import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_core/delivery_ui.dart';
import 'package:shared_core/shared_core.dart';
import 'package:url_launcher/url_launcher.dart';

Future<void> main() => runDeliveryApp(
  role: 'rider',
  home: const RiderHome(),
  routes: [
    GoRoute(
      path: '/menu',
      builder: (_, _) => const DeliveryGate(role: 'rider', child: RiderMenu()),
    ),
  ],
);

final riderOrders = StreamProvider.autoDispose<List<DeliveryOrder>>(
  (ref) => ref.watch(repositoryProvider).recentOrders(true),
);
final riderProfile = FutureProvider.autoDispose<DeliveryRecord>(
  (ref) => ref.watch(repositoryProvider).profile(),
);

class RiderHome extends ConsumerStatefulWidget {
  const RiderHome({super.key});

  @override
  ConsumerState<RiderHome> createState() => _RiderHomeState();
}

class _RiderHomeState extends ConsumerState<RiderHome> {
  static const _orange = Color(0xFFFF6900);
  static const _orangeDark = Color(0xFFE55300);
  static const _orangeSoft = Color(0xFFFFF3E8);
  static const _green = Color(0xFF159B60);
  static const _greenSoft = Color(0xFFE9F8F0);
  static const _bg = Color(0xFFFFFEFC);
  static const _border = Color(0xFFF1E5DA);
  static const _muted = Color(0xFF6B6560);

  StreamSubscription<Position>? _gps;
  Timer? _timer;
  Position? _latest;
  Future<void>? _sending;
  bool _switching = false;
  bool _changingAvailability = false;
  bool _loadingHistory = false;
  bool _more = true;
  int _page = 1;
  int _tabIndex = 0;
  bool _newExpanded = true;
  bool _activeExpanded = true;
  bool _deliveredExpanded = false;
  bool _otherExpanded = false;
  final _older = <DeliveryOrder>[];
  final _updating = <String>{};

  @override
  void initState() {
    super.initState();
    ref.listenManual(riderOrders, (previous, next) {
      if (next.value != null &&
          _gps != null &&
          !next.value!.any((order) => order.status == 'on_the_way')) {
        unawaited(_sharing(false));
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    unawaited(_gps?.cancel() ?? Future.value());
    super.dispose();
  }

  Future<void> _sharing(bool enabled) async {
    if (_switching) return;
    setState(() => _switching = true);
    final repo = ref.read(repositoryProvider);
    try {
      if (!enabled) {
        _timer?.cancel();
        await _gps?.cancel();
        _gps = null;
        await _sending;
        await repo.stopSharing();
        return;
      }
      if (!await Geolocator.isLocationServiceEnabled()) {
        throw StateError('Location services are off.');
      }
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (!mounted) return;
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        throw StateError('Location permission is required.');
      }
      _latest = null;
      final locationSettings =
          !kIsWeb && defaultTargetPlatform == TargetPlatform.android
          ? AndroidSettings(
              accuracy: LocationAccuracy.high,
              intervalDuration: const Duration(seconds: 5),
              foregroundNotificationConfig: const ForegroundNotificationConfig(
                notificationTitle: 'RUVO Rider',
                notificationText: 'Sharing your location for active deliveries',
                enableWakeLock: true,
              ),
            )
          : const LocationSettings(
              accuracy: LocationAccuracy.high,
              distanceFilter: 5,
            );
      _gps = Geolocator.getPositionStream(locationSettings: locationSettings)
          .listen(
            (point) => _latest = point,
            onError: (Object error) {
              if (mounted) {
                deliveryNotice(
                  context,
                  'GPS unavailable. Check location permissions.',
                );
              }
            },
          );
      _timer = Timer.periodic(const Duration(seconds: 5), (_) {
        final position = _latest;
        if (position == null ||
            _sending != null ||
            DateTime.now().difference(position.timestamp) >
                const Duration(seconds: 30)) {
          return;
        }
        _sending = _publish(repo, position).whenComplete(() => _sending = null);
      });
    } catch (error) {
      if (mounted) {
        deliveryNotice(
          context,
          'Could not change location sharing. Check GPS and connectivity.',
        );
      }
    } finally {
      if (mounted) setState(() => _switching = false);
    }
  }

  Future<void> _publish(DeliveryRepository repo, Position position) async {
    try {
      await repo.publish((
        latitude: position.latitude,
        longitude: position.longitude,
      ));
    } catch (_) {
      // The next tick retries. The buyer UI expires stale positions.
    }
  }

  Future<void> _setOnline(bool value) async {
    if (_changingAvailability) return;
    setState(() => _changingAvailability = true);
    try {
      await ref.read(repositoryProvider).setOnline(value);
      ref.invalidate(riderProfile);
    } catch (_) {
      if (mounted) {
        deliveryNotice(context, 'Availability update failed. Try again.');
      }
    } finally {
      if (mounted) setState(() => _changingAvailability = false);
    }
  }

  Future<void> _advance(DeliveryOrder order) async {
    if (!_updating.add(order.id)) return;
    setState(() {});
    try {
      await ref.read(repositoryProvider).advance(order);
    } catch (_) {
      if (mounted) {
        deliveryNotice(
          context,
          'Could not change this order. Refresh and retry.',
        );
      }
    } finally {
      if (mounted) setState(() => _updating.remove(order.id));
    }
  }

  Future<void> _moreOrders() async {
    if (_loadingHistory) return;
    setState(() => _loadingHistory = true);
    try {
      final rows = await ref.read(repositoryProvider).orderPage(true, _page);
      if (mounted) {
        setState(() {
          _page++;
          _older.addAll(rows);
          _more = rows.length == pageSize;
        });
      }
    } catch (_) {
      if (mounted) deliveryNotice(context, 'Could not load older orders.');
    } finally {
      if (mounted) setState(() => _loadingHistory = false);
    }
  }

  Future<void> _directions(DeliveryOrder order) async {
    final uri = Uri.https('www.google.com', '/maps/dir/', {
      'api': '1',
      'destination': '${order.pin.latitude},${order.pin.longitude}',
      'dir_action': 'navigate',
    });
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
    } catch (_) {}
    if (mounted) deliveryNotice(context, 'Could not open directions.');
  }

  Future<void> _advice() async {
    try {
      final result = await ref
          .read(repositoryProvider)
          .advice(operations: true);
      if (mounted) {
        deliveryNotice(
          context,
          result ?? 'Operations advice is unavailable right now.',
        );
      }
    } catch (_) {
      if (mounted) deliveryNotice(context, 'Could not load operations advice.');
    }
  }

  Future<void> _confirmSignOut() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Sign out of RUVO?'),
        content: const Text('You will need to verify again to sign back in.'),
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
    if (confirmed != true) return;
    if (_gps != null) await _sharing(false);
    if (mounted) await ref.read(repositoryProvider).signOut();
  }

  Widget _orderCard(DeliveryOrder order) {
    final action = switch (order.status) {
      'pending' => 'Accept order',
      'preparing' => 'Start delivery',
      'on_the_way' => 'Mark delivered',
      _ => null,
    };
    final stepIdx = switch (order.status) {
      'pending' => 0,
      'preparing' => 1,
      'on_the_way' => 2,
      'delivered' => 3,
      _ => -1,
    };
    final isDelivered = order.status == 'delivered';
    final badgeBg = order.status == 'pending'
        ? _orangeSoft
        : (order.status == 'on_the_way' || isDelivered)
        ? _greenSoft
        : const Color(0xFFFFF8F2);
    final badgeFg = order.status == 'pending'
        ? _orangeDark
        : (order.status == 'on_the_way' || isDelivered)
        ? _green
        : const Color(0xFF18181B);

    return Container(
      key: ValueKey(order.id),
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _bg,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: order.status == 'pending'
              ? const Color(0xFFFFD8BA)
              : _border,
          width: order.status == 'pending' ? 1.4 : 1.0,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Order #${order.id.length > 8 ? order.id.substring(0, 8) : order.id}',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: badgeBg,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  order.status.replaceAll('_', ' '),
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: badgeFg,
                  ),
                ),
              ),
            ],
          ),
          if (!isDelivered && stepIdx >= 0)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Row(
                children: [
                  for (var i = 0; i < 4; i++) ...[
                    Expanded(
                      child: Container(
                        height: 5,
                        decoration: BoxDecoration(
                          color: i <= stepIdx ? _orange : _border,
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                    ),
                    if (i < 3) const SizedBox(width: 5),
                  ],
                ],
              ),
            ),
          const SizedBox(height: 4),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(Icons.location_on_outlined, size: 16, color: _orange),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  order.address,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          _OrderDishes(orderId: order.id),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: _orangeSoft,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                const Expanded(
                  child: Text(
                    'Order total',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  'Rs. ${order.total}',
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    color: _orangeDark,
                  ),
                ),
              ],
            ),
          ),
          if (action != null)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 6,
                children: [
                  if (order.status == 'on_the_way')
                    OutlinedButton.icon(
                      onPressed: () => _directions(order),
                      icon: const Icon(Icons.directions_rounded, size: 18),
                      label: const Text('Directions'),
                    ),
                  FilledButton(
                    onPressed: _updating.contains(order.id)
                        ? null
                        : () => _advance(order),
                    child: Text(action),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _collapsibleSection({
    required String title,
    required int count,
    required Color accent,
    required IconData icon,
    required bool expanded,
    required VoidCallback onToggle,
    required List<Widget> children,
    String? emptyHint,
  }) => Container(
    margin: const EdgeInsets.only(bottom: 12),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: _border),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: onToggle,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
            child: Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(icon, size: 18, color: accent),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    title,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '$count',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      color: accent,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                AnimatedRotation(
                  turns: expanded ? 0.5 : 0.0,
                  duration: const Duration(milliseconds: 200),
                  child: const Icon(
                    Icons.keyboard_arrow_down_rounded,
                    color: _muted,
                  ),
                ),
              ],
            ),
          ),
        ),
        AnimatedCrossFade(
          duration: const Duration(milliseconds: 220),
          crossFadeState: expanded
              ? CrossFadeState.showSecond
              : CrossFadeState.showFirst,
          firstChild: const SizedBox.shrink(),
          secondChild: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: children.isEmpty
                ? Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 8,
                    ),
                    child: Text(
                      emptyHint ?? 'No orders here.',
                      style: const TextStyle(color: _muted, fontSize: 13),
                    ),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: children,
                  ),
          ),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final live = ref.watch(riderOrders);
    final profile = ref.watch(riderProfile);
    final recent = live.value ?? const <DeliveryOrder>[];
    final byId = {for (final order in _older) order.id: order};
    final orders = [
      ...recent,
      ...byId.values.where((order) => !recent.any((r) => r.id == order.id)),
    ];
    final newOrders = [for (final o in orders) if (o.status == 'pending') o];
    final activeOrders = [
      for (final o in orders)
        if (o.status == 'preparing' || o.status == 'on_the_way') o,
    ];
    final deliveredOrders = [
      for (final o in orders) if (o.status == 'delivered') o,
    ];
    final otherOrders = [
      for (final o in orders)
        if (o.status != 'pending' &&
            o.status != 'preparing' &&
            o.status != 'on_the_way' &&
            o.status != 'delivered')
          o,
    ];
    final active = recent.any((order) => order.status == 'on_the_way');
    final isOnline = profile.value?['is_online'] == true;
    final canToggleOnline =
        !_changingAvailability && !profile.isLoading && !profile.hasError;

    return Scaffold(
      backgroundColor: _bg,
      appBar: AppBar(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        title: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.bolt_rounded, color: _orange),
            SizedBox(width: 4),
            Text('RUVO Rider', style: TextStyle(fontWeight: FontWeight.w800)),
          ],
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: InkWell(
              borderRadius: BorderRadius.circular(999),
              onTap: canToggleOnline ? () => _setOnline(!isOnline) : null,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: isOnline ? _greenSoft : const Color(0xFFF3F4F6),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: isOnline
                        ? _green.withValues(alpha: 0.35)
                        : Colors.black12,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: isOnline ? _green : Colors.grey,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      isOnline ? 'Online' : 'Offline',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        color: isOnline ? _green : _muted,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: 'Operations support',
            onPressed: _advice,
            icon: const Icon(Icons.support_agent),
          ),
          PopupMenuButton<String>(
            tooltip: 'More options',
            onSelected: (value) {
              if (value == 'sign_out') unawaited(_confirmSignOut());
            },
            itemBuilder: (_) => const [
              PopupMenuItem(
                value: 'sign_out',
                child: Row(
                  children: [
                    Icon(Icons.logout_rounded, size: 18, color: Colors.redAccent),
                    SizedBox(width: 8),
                    Text('Sign out', style: TextStyle(color: Colors.redAccent)),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
      body: IndexedStack(
        index: _tabIndex,
        children: [
          ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
            children: [
              // Warm Orange Cockpit Summary
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [_orange, _orangeDark],
                  ),
                  borderRadius: BorderRadius.circular(22),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'RUVO RIDER COCKPIT',
                      style: TextStyle(
                        color: Color(0xFFFFE4CC),
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.0,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      isOnline
                          ? 'Online & ready for orders'
                          : 'You are currently offline',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        _statChip(
                          'NEW',
                          '${newOrders.length}',
                          highlight: newOrders.isNotEmpty,
                          onTap: () => setState(() => _newExpanded = true),
                        ),
                        const SizedBox(width: 8),
                        _statChip(
                          'ACTIVE',
                          '${activeOrders.length}',
                          onTap: () => setState(() => _activeExpanded = true),
                        ),
                        const SizedBox(width: 8),
                        _statChip(
                          'DELIVERED',
                          '${deliveredOrders.length}',
                          onTap: () => setState(
                            () => _deliveredExpanded = !_deliveredExpanded,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              if (profile.hasError)
                TextButton(
                  onPressed: () => ref.invalidate(riderProfile),
                  child: const Text('Retry availability'),
                ),
              if (active || _gps != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Card(
                    color: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(18),
                      side: const BorderSide(color: _border),
                    ),
                    child: SwitchListTile(
                      title: const Text(
                        'Share live location',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                      subtitle: const Text(
                        'Updates every 5s while on the way',
                        style: TextStyle(fontSize: 12),
                      ),
                      value: _gps != null,
                      onChanged: _switching ? null : _sharing,
                    ),
                  ),
                ),
              if (live.isLoading)
                const Padding(
                  padding: EdgeInsets.only(top: 12),
                  child: LinearProgressIndicator(),
                ),
              if (live.hasError)
                TextButton(
                  onPressed: () => ref.invalidate(riderOrders),
                  child: const Text('Retry orders'),
                ),
              const SizedBox(height: 14),
              if (live.hasValue && newOrders.isEmpty && activeOrders.isEmpty)
                Container(
                  padding: const EdgeInsets.all(18),
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: _border),
                  ),
                  child: const Row(
                    children: [
                      Icon(Icons.delivery_dining_rounded, color: _orange),
                      SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          'No active orders right now. New requests appear automatically.',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                ),
              if (newOrders.isNotEmpty)
                _collapsibleSection(
                  title: 'New orders',
                  count: newOrders.length,
                  accent: _orange,
                  icon: Icons.notifications_active_rounded,
                  expanded: _newExpanded,
                  onToggle: () => setState(() => _newExpanded = !_newExpanded),
                  children: [for (final o in newOrders) _orderCard(o)],
                ),
              if (activeOrders.isNotEmpty)
                _collapsibleSection(
                  title: 'Active deliveries',
                  count: activeOrders.length,
                  accent: _green,
                  icon: Icons.two_wheeler_rounded,
                  expanded: _activeExpanded,
                  onToggle: () =>
                      setState(() => _activeExpanded = !_activeExpanded),
                  children: [for (final o in activeOrders) _orderCard(o)],
                ),
              _collapsibleSection(
                title: 'Delivered orders',
                count: deliveredOrders.length,
                accent: _muted,
                icon: Icons.check_circle_outline_rounded,
                expanded: _deliveredExpanded,
                emptyHint: 'No completed deliveries yet.',
                onToggle: () =>
                    setState(() => _deliveredExpanded = !_deliveredExpanded),
                children: [
                  for (final o in deliveredOrders) _orderCard(o),
                  if (_more && recent.length == pageSize)
                    TextButton(
                      onPressed: _loadingHistory ? null : _moreOrders,
                      child: const Text('Load older orders'),
                    ),
                ],
              ),
              if (otherOrders.isNotEmpty)
                _collapsibleSection(
                  title: 'Other orders',
                  count: otherOrders.length,
                  accent: Colors.blueGrey,
                  icon: Icons.inventory_2_outlined,
                  expanded: _otherExpanded,
                  onToggle: () =>
                      setState(() => _otherExpanded = !_otherExpanded),
                  children: [for (final o in otherOrders) _orderCard(o)],
                ),
            ],
          ),
          const RiderMenu(embedded: true),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tabIndex,
        backgroundColor: Colors.white,
        indicatorColor: _orangeSoft,
        surfaceTintColor: Colors.transparent,
        onDestinationSelected: (index) => setState(() => _tabIndex = index),
        destinations: [
          NavigationDestination(
            icon: Badge(
              isLabelVisible: newOrders.isNotEmpty,
              label: Text('${newOrders.length}'),
              backgroundColor: _orange,
              child: const Icon(Icons.delivery_dining_outlined),
            ),
            selectedIcon: Badge(
              isLabelVisible: newOrders.isNotEmpty,
              label: Text('${newOrders.length}'),
              backgroundColor: _orange,
              child: const Icon(Icons.delivery_dining_rounded, color: _orange),
            ),
            label: 'Orders',
          ),
          const NavigationDestination(
            icon: Icon(Icons.restaurant_menu_outlined),
            selectedIcon: Icon(Icons.restaurant_menu_rounded, color: _orange),
            label: 'My menu',
          ),
        ],
      ),
    );
  }

  Widget _statChip(
    String label,
    String value, {
    bool highlight = false,
    VoidCallback? onTap,
  }) => Expanded(
    child: InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: highlight
              ? Colors.white
              : Colors.white.withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w800,
                color: highlight ? _orangeDark : const Color(0xFFFFE4CC),
              ),
            ),
            const SizedBox(height: 2),
            Text(
              value,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                color: highlight ? _orange : Colors.white,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _OrderDishes extends ConsumerWidget {
  const _OrderDishes({required this.orderId});
  final String orderId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lines = ref.watch(orderLinesProvider(orderId));
    return lines.when(
      loading: () => const LinearProgressIndicator(),
      error: (_, _) => TextButton(
        onPressed: () => ref.invalidate(orderLinesProvider(orderId)),
        child: const Text('Retry order items'),
      ),
      data: (items) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final item in items)
            Text(
              '${item.quantity} × ${item.name} · Rs. ${item.unitPrice} each',
            ),
        ],
      ),
    );
  }
}

final riderMenuProvider = FutureProvider.autoDispose.family<List<Dish>, int>(
  (ref, page) => ref.watch(repositoryProvider).menu(page, own: true),
);

class RiderMenu extends ConsumerStatefulWidget {
  const RiderMenu({super.key, this.embedded = false});
  final bool embedded;

  @override
  ConsumerState<RiderMenu> createState() => _RiderMenuState();
}

class _RiderMenuState extends ConsumerState<RiderMenu> {
  int _page = 0;
  final _saving = <String>{};

  Future<void> _toggle(Dish item, bool value) async {
    if (!_saving.add(item.id)) return;
    setState(() {});
    try {
      await ref.read(repositoryProvider).setAvailable(item, value);
      ref.invalidate(riderMenuProvider(_page));
    } catch (_) {
      if (mounted) deliveryNotice(context, 'Could not save availability.');
    } finally {
      if (mounted) setState(() => _saving.remove(item.id));
    }
  }

  Future<void> _edit([Dish? dish]) async {
    final changed = await showDialog<bool>(
      context: context,
      builder: (_) => _DishEditor(dish: dish),
    );
    if (mounted && changed == true) ref.invalidate(riderMenuProvider(_page));
  }

  @override
  Widget build(BuildContext context) {
    final page = ref.watch(riderMenuProvider(_page));
    final body = page.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (_, _) => Center(
        child: TextButton(
          onPressed: () => ref.invalidate(riderMenuProvider(_page)),
          child: const Text('Retry menu'),
        ),
      ),
      data: (items) => ListView.builder(
        padding: const EdgeInsets.all(16),
        itemCount: items.length + 2,
        itemBuilder: (context, index) {
          if (index == 0) {
            return Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'My food menu',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
                  ),
                  FilledButton.icon(
                    onPressed: _edit,
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: const Text('Add dish'),
                  ),
                ],
              ),
            );
          }
          if (index == items.length + 1) {
            return Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (items.isEmpty) const Text('No dishes on this page.'),
                if (_page > 0)
                  TextButton(
                    onPressed: () => setState(() => _page--),
                    child: const Text('Previous'),
                  ),
                if (items.length == pageSize)
                  TextButton(
                    onPressed: () => setState(() => _page++),
                    child: const Text('Next 15'),
                  ),
              ],
            );
          }
          final item = items[index - 1];
          return Card(
            key: ValueKey(item.id),
            color: Colors.white,
            elevation: 0,
            margin: const EdgeInsets.only(bottom: 10),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
              side: const BorderSide(color: Color(0xFFF1E5DA)),
            ),
            child: ListTile(
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 6,
              ),
              leading: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: item.photo == null
                    ? Container(
                        width: 54,
                        height: 54,
                        color: const Color(0xFFFFF3E8),
                        child: const Icon(
                          Icons.restaurant_rounded,
                          color: Color(0xFFFF6900),
                        ),
                      )
                    : SizedBox(
                        width: 54,
                        height: 54,
                        child: CachedNetworkImage(
                          imageUrl: item.photo!,
                          fit: BoxFit.cover,
                          errorWidget: (_, _, _) =>
                              const Icon(Icons.restaurant),
                        ),
                      ),
              ),
              title: Text(
                item.name,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              subtitle: Text(
                'Rs. ${item.price} · ${item.available ? "Available" : "Sold out"}',
              ),
              onTap: () => _edit(item),
              trailing: Switch(
                value: item.available,
                onChanged: _saving.contains(item.id)
                    ? null
                    : (value) => _toggle(item, value),
              ),
            ),
          );
        },
      ),
    );
    if (widget.embedded) return body;
    return Scaffold(
      appBar: AppBar(
        title: const Text('My food menu'),
        actions: [
          IconButton(
            tooltip: 'Add dish',
            onPressed: _edit,
            icon: const Icon(Icons.add),
          ),
        ],
      ),
      body: body,
    );
  }
}

class _DishEditor extends ConsumerStatefulWidget {
  const _DishEditor({required this.dish});
  final Dish? dish;

  @override
  ConsumerState<_DishEditor> createState() => _DishEditorState();
}

class _DishEditorState extends ConsumerState<_DishEditor> {
  late final _name = TextEditingController(text: widget.dish?.name);
  late final _price = TextEditingController(
    text: widget.dish?.price.toString(),
  );
  XFile? _photo;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _price.dispose();
    super.dispose();
  }

  Future<void> _choosePhoto(ImageSource source) async {
    try {
      final picked = await ImagePicker().pickImage(source: source);
      if (mounted && picked != null) setState(() => _photo = picked);
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not open the image picker.');
    }
  }

  Future<void> _save() async {
    final price = int.tryParse(_price.text);
    if (_name.text.trim().isEmpty ||
        price == null ||
        price < 1 ||
        price > 10000000) {
      setState(
        () => _error = 'Enter a dish name and a valid whole-rupee price.',
      );
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final repo = ref.read(repositoryProvider);
      final photo = _photo;
      final url = photo == null
          ? null
          : await repo.uploadPhoto(await photo.readAsBytes());
      await repo.saveDish(
        id: widget.dish?.id,
        name: _name.text.trim(),
        price: price,
        photo: url,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = 'Could not save. Check the photo and connection.';
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: AlertDialog(
      title: Text(widget.dish == null ? 'Add dish' : 'Edit dish'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _name,
              maxLength: 120,
              decoration: const InputDecoration(labelText: 'Dish name'),
            ),
            TextField(
              controller: _price,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Price (Rs.)'),
            ),
            Wrap(
              children: [
                TextButton(
                  onPressed: _busy
                      ? null
                      : () => _choosePhoto(ImageSource.gallery),
                  child: Text(
                    _photo == null ? 'Choose photo' : 'Replace photo',
                  ),
                ),
                TextButton(
                  onPressed: _busy
                      ? null
                      : () => _choosePhoto(ImageSource.camera),
                  child: const Text('Camera'),
                ),
              ],
            ),
            if (_error case final error?) Text(error),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _busy ? null : _save,
          child: Text(_busy ? 'Saving…' : 'Save'),
        ),
      ],
    ),
  );
}
