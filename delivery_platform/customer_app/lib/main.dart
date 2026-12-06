import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_core/delivery_ui.dart';
import 'package:shared_core/shared_core.dart';

Future<void> main() => runDeliveryApp(
  role: 'customer',
  home: const CustomerMenu(),
  routes: [
    GoRoute(
      path: '/cart',
      builder: (_, _) =>
          const DeliveryGate(role: 'customer', child: CartPage()),
    ),
    GoRoute(
      path: '/orders',
      builder: (_, _) =>
          const DeliveryGate(role: 'customer', child: OrderHistory()),
    ),
    GoRoute(
      path: '/orders/:id',
      builder: (_, state) => DeliveryGate(
        role: 'customer',
        child: TrackOrder(id: state.pathParameters['id']!),
      ),
    ),
  ],
);

final menuPage = FutureProvider.autoDispose.family<List<Dish>, int>(
  (ref, page) => ref.watch(repositoryProvider).menu(page),
);
final cachedMenu = FutureProvider.autoDispose<List<Dish>>(
  (ref) => ref.watch(repositoryProvider).cachedMenu(),
);

typedef CartLine = ({Dish dish, int quantity});
final cart = NotifierProvider.autoDispose<Cart, Map<String, CartLine>>(
  Cart.new,
);

class Cart extends Notifier<Map<String, CartLine>> {
  @override
  Map<String, CartLine> build() {
    ref.watch(authProvider.select((state) => state.value?.session?.user.id));
    return const {};
  }

  bool change(Dish dish, int by) {
    final current = state[dish.id]?.quantity ?? 0;
    final next = current + by;
    if (next > 20 ||
        (current == 0 && state.length >= pageSize) ||
        (state.isNotEmpty && state.values.first.dish.rider != dish.rider)) {
      return false;
    }
    state = {...state}..remove(dish.id);
    if (next > 0) state = {...state, dish.id: (dish: dish, quantity: next)};
    return true;
  }

  void clear() => state = const {};
}

class CustomerMenu extends ConsumerStatefulWidget {
  const CustomerMenu({super.key});
  @override
  ConsumerState<CustomerMenu> createState() => _CustomerMenuState();
}

class _CustomerMenuState extends ConsumerState<CustomerMenu> {
  int _page = 0;

  @override
  Widget build(BuildContext context) {
    final loading = ref.watch(menuPage(_page));
    final fallback = _page == 0 ? ref.watch(cachedMenu).value : null;
    final items = loading.value ?? fallback ?? const <Dish>[];
    final count = ref
        .watch(cart)
        .values
        .fold(0, (sum, line) => sum + line.quantity);
    return Scaffold(
      appBar: AppBar(
        title: const Text('RUVO Order'),
        actions: [
          IconButton(
            tooltip: 'My orders',
            onPressed: () => context.push('/orders'),
            icon: const Icon(Icons.receipt_long_outlined),
          ),
          IconButton(
            tooltip: 'Sign out',
            onPressed: ref.read(repositoryProvider).signOut,
            icon: const Icon(Icons.logout),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          try {
            ref.invalidate(menuPage(_page));
            await ref.read(menuPage(_page).future);
          } catch (_) {}
        },
        child: ListView.builder(
          key: ValueKey(_page),
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          itemCount: items.length + 2,
          itemBuilder: (context, index) {
            if (index == 0) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Food near you',
                    style: Theme.of(context).textTheme.headlineMedium
                        ?.copyWith(fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 8),
                  if (loading.isLoading) const LinearProgressIndicator(),
                  if (loading.hasError)
                    TextButton(
                      onPressed: () => ref.invalidate(menuPage(_page)),
                      child: Text(
                        items.isEmpty
                            ? 'Menu unavailable. Retry'
                            : 'Showing saved menu. Retry',
                      ),
                    ),
                  if (loading.hasValue && items.isEmpty)
                    const Text('No dishes on this page.'),
                ],
              );
            }
            if (index == items.length + 1) {
              return Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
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
            final dish = items[index - 1];
            return _FoodCard(
              key: ValueKey(dish.id),
              dish: dish,
              onAdd: () {
                if (!ref.read(cart.notifier).change(dish, 1)) {
                  deliveryNotice(
                    context,
                    'Order up to 15 dishes from one rider, with up to 20 of each.',
                  );
                }
              },
            );
          },
        ),
      ),
      bottomNavigationBar: count == 0
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: FilledButton.icon(
                  onPressed: () => context.push('/cart'),
                  icon: const Icon(Icons.shopping_bag_outlined),
                  label: Text('View cart · $count'),
                ),
              ),
            ),
    );
  }
}

class _FoodCard extends StatelessWidget {
  const _FoodCard({required this.dish, required this.onAdd, super.key});
  final Dish dish;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) => Card(
    clipBehavior: Clip.antiAlias,
    margin: const EdgeInsets.only(bottom: 14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (dish.photo case final photo?)
          AspectRatio(
            aspectRatio: 2,
            child: CachedNetworkImage(
              imageUrl: photo,
              fit: BoxFit.cover,
              memCacheWidth: 800,
              fadeInDuration: Duration.zero,
              fadeOutDuration: Duration.zero,
              placeholder: (_, _) => const ColoredBox(color: Color(0xFFF1E8DC)),
              errorWidget: (_, _, _) => const ColoredBox(
                color: Color(0xFFF1E8DC),
                child: Icon(Icons.restaurant),
              ),
            ),
          ),
        ListTile(
          title: Text(dish.name),
          subtitle: Text('Rs. ${dish.price}'),
          trailing: FilledButton(
            onPressed: dish.available ? onAdd : null,
            child: Text(dish.available ? 'Add' : 'Sold out'),
          ),
        ),
      ],
    ),
  );
}

class CartPage extends ConsumerStatefulWidget {
  const CartPage({super.key});
  @override
  ConsumerState<CartPage> createState() => _CartPageState();
}

class _CartPageState extends ConsumerState<CartPage> {
  final _address = TextEditingController();
  Coordinate? _pin;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final pin = _pin;
    final address = _address.text.trim();
    if (pin == null || address.isEmpty) {
      setState(() => _error = 'Set a delivery pin and enter the address.');
      return;
    }
    final state = ref.read(cart);
    if (state.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final repo = ref.read(repositoryProvider);
    try {
      final id = await repo.checkout(
        quantities: state.map((id, line) => MapEntry(id, line.quantity)),
        address: address,
        pin: pin,
      );
      if (!mounted) return;
      ref.read(cart.notifier).clear();
      try {
        await repo.acknowledgeCheckout();
      } catch (_) {}
      if (mounted) context.replace('/orders/$id');
    } on StateError catch (error) {
      if (mounted) {
        setState(() => _error = error.message);
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Could not confirm checkout. Retry with the same cart and address.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = ref.watch(cart).values.toList();
    final total = items.fold(
      0,
      (sum, item) => sum + item.quantity * item.dish.price,
    );
    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        appBar: AppBar(title: const Text('Your cart')),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (items.isEmpty) const Text('Your cart is empty.'),
            for (final item in items)
              ListTile(
                title: Text(item.dish.name),
                subtitle: Text('Rs. ${item.quantity * item.dish.price}'),
                trailing: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    IconButton(
                      tooltip: 'Remove one',
                      onPressed: _busy
                          ? null
                          : () => ref.read(cart.notifier).change(item.dish, -1),
                      icon: const Icon(Icons.remove),
                    ),
                    Text('${item.quantity}'),
                    IconButton(
                      tooltip: 'Add one',
                      onPressed: _busy || item.quantity >= 20
                          ? null
                          : () => ref.read(cart.notifier).change(item.dish, 1),
                      icon: const Icon(Icons.add),
                    ),
                  ],
                ),
              ),
            if (items.isNotEmpty) ...[
              const Divider(),
              Text(
                'Subtotal · Rs. $total',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _address,
                maxLength: 500,
                enabled: !_busy,
                decoration: const InputDecoration(
                  labelText: 'Delivery address',
                ),
              ),
              OutlinedButton.icon(
                onPressed: _busy
                    ? null
                    : () async {
                        final point = await showModalBottomSheet<Coordinate>(
                          context: context,
                          isScrollControlled: true,
                          builder: (_) => _PinPicker(initial: _pin),
                        );
                        if (mounted && point != null) {
                          setState(() => _pin = point);
                        }
                      },
                icon: const Icon(Icons.location_on_outlined),
                label: Text(
                  _pin == null ? 'Choose delivery pin' : 'Change delivery pin',
                ),
              ),
              if (_error case final error?) Text(error),
              FilledButton(
                onPressed: _busy ? null : _submit,
                child: Text(_busy ? 'Placing order…' : 'Place order'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

LatLng _latLng(Coordinate p) => LatLng(p.latitude, p.longitude);

class _PinPicker extends StatefulWidget {
  const _PinPicker({required this.initial});
  final Coordinate? initial;
  @override
  State<_PinPicker> createState() => _PinPickerState();
}

class _PinPickerState extends State<_PinPicker> {
  late LatLng? _point = widget.initial == null
      ? null
      : _latLng(widget.initial!);

  @override
  Widget build(BuildContext context) => SafeArea(
    child: SizedBox(
      height: MediaQuery.sizeOf(context).height * .77,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('Tap the map to set the delivery pin'),
          ),
          Expanded(
            child: FlutterMap(
              options: MapOptions(
                initialCenter: _point ?? const LatLng(7.8731, 80.7718),
                initialZoom: _point == null ? 7 : 16,
                onTap: (_, point) => setState(() => _point = point),
              ),
              children: [
                _tiles(),
                if (_point case final point?)
                  MarkerLayer(
                    markers: [
                      Marker(
                        point: point,
                        child: const Icon(
                          Icons.location_on,
                          color: Colors.deepOrange,
                          size: 36,
                        ),
                      ),
                    ],
                  ),
                _attribution,
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: FilledButton(
              onPressed: _point == null
                  ? null
                  : () => Navigator.pop(context, (
                      latitude: _point!.latitude,
                      longitude: _point!.longitude,
                    )),
              child: const Text('Use this pin'),
            ),
          ),
        ],
      ),
    ),
  );
}

TileLayer _tiles() => TileLayer(
  urlTemplate: const String.fromEnvironment(
    'OSM_TILE_URL',
    defaultValue: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
  ),
  userAgentPackageName: 'lk.ruvo.platform.customer_app',
);
const _attribution = SimpleAttributionWidget(
  source: Text('© OpenStreetMap contributors'),
);

final orderHistory = FutureProvider.autoDispose
    .family<List<DeliveryOrder>, int>(
      (ref, page) => ref.watch(repositoryProvider).orderPage(false, page),
    );
final orderStatus = StreamProvider.autoDispose.family<DeliveryOrder?, String>(
  (ref, id) => ref.watch(repositoryProvider).order(id),
);
final riderPosition = StreamProvider.autoDispose.family<RiderPosition?, String>(
  (ref, id) => ref.watch(repositoryProvider).location(id),
);

class OrderHistory extends ConsumerStatefulWidget {
  const OrderHistory({super.key});
  @override
  ConsumerState<OrderHistory> createState() => _OrderHistoryState();
}

class _OrderHistoryState extends ConsumerState<OrderHistory> {
  int _page = 0;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('My orders'),
      actions: [
        IconButton(
          tooltip: 'Refresh orders',
          onPressed: () => ref.invalidate(orderHistory(_page)),
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: ref
        .watch(orderHistory(_page))
        .when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, _) => Center(
            child: TextButton(
              onPressed: () => ref.invalidate(orderHistory(_page)),
              child: const Text('Retry orders'),
            ),
          ),
          data: (items) => ListView.builder(
            itemCount: items.length + 1,
            itemBuilder: (context, index) {
              if (index == items.length) {
                return Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    if (items.isEmpty) const Text('No orders on this page.'),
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
              final order = items[index];
              final shortId = order.id.length > 8
                  ? order.id.substring(0, 8)
                  : order.id;
              return ListTile(
                title: Text('Order #$shortId'),
                subtitle: Text(order.status.replaceAll('_', ' ')),
                trailing: Text('Rs. ${order.total}'),
                onTap: () => context.push('/orders/${order.id}'),
              );
            },
          ),
        ),
  );
}

class TrackOrder extends ConsumerWidget {
  const TrackOrder({required this.id, super.key});
  final String id;

  Future<void> _support(BuildContext context, WidgetRef ref) async {
    try {
      final advice = await ref
          .read(repositoryProvider)
          .advice(operations: false);
      if (context.mounted) {
        deliveryNotice(
          context,
          advice ?? 'Support guidance is unavailable right now.',
        );
      }
    } catch (_) {
      if (context.mounted) {
        deliveryNotice(context, 'Could not load support guidance.');
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) => Scaffold(
    appBar: AppBar(
      title: const Text('Track order'),
      actions: [
        IconButton(
          tooltip: 'Delivery support',
          onPressed: () => _support(context, ref),
          icon: const Icon(Icons.support_agent),
        ),
      ],
    ),
    body: ref
        .watch(orderStatus(id))
        .when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, _) => Center(
            child: TextButton(
              onPressed: () => ref.invalidate(orderStatus(id)),
              child: const Text('Retry tracking'),
            ),
          ),
          data: (order) {
            if (order == null) {
              return const Center(child: Text('Order unavailable.'));
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ListTile(
                  title: Text(order.status.replaceAll('_', ' ')),
                  subtitle: Text(order.address),
                  trailing: Text('Rs. ${order.total}'),
                ),
                Expanded(
                  child: _TrackingMap(key: ValueKey(order.id), order: order),
                ),
              ],
            );
          },
        ),
  );
}

class _TrackingMap extends ConsumerStatefulWidget {
  const _TrackingMap({required this.order, super.key});
  final DeliveryOrder order;
  @override
  ConsumerState<_TrackingMap> createState() => _TrackingMapState();
}

class _TrackingMapState extends ConsumerState<_TrackingMap> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (mounted && widget.order.status == 'on_the_way') setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final order = widget.order;
    final live = order.status == 'on_the_way'
        ? ref.watch(riderPosition(order.rider))
        : null;
    final location = live?.value;
    final fresh =
        location != null &&
        DateTime.now().toUtc().difference(location.updatedAt) <=
            const Duration(seconds: 30);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (live != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              fresh
                  ? 'Rider location is live'
                  : 'Waiting for a fresh rider location',
            ),
          ),
        Expanded(
          child: FlutterMap(
            options: MapOptions(
              initialCenter: _latLng(order.pin),
              initialZoom: 14,
            ),
            children: [
              _tiles(),
              MarkerLayer(
                markers: [
                  Marker(
                    point: _latLng(order.pin),
                    child: const Icon(
                      Icons.location_pin,
                      color: Colors.deepOrange,
                      size: 36,
                    ),
                  ),
                ],
              ),
              if (fresh)
                TweenAnimationBuilder<LatLng>(
                  tween: _LatLngTween(_latLng(location.coordinate)),
                  duration: const Duration(milliseconds: 750),
                  curve: Curves.easeOut,
                  builder: (_, point, child) => MarkerLayer(
                    markers: [
                      Marker(
                        point: point,
                        width: 45,
                        height: 45,
                        child: child!,
                      ),
                    ],
                  ),
                  child: const Icon(
                    Icons.delivery_dining,
                    color: Color(0xFF145E42),
                    size: 35,
                  ),
                ),
              _attribution,
            ],
          ),
        ),
      ],
    );
  }
}

class _LatLngTween extends Tween<LatLng> {
  _LatLngTween(LatLng point) : super(begin: point, end: point);
  @override
  LatLng lerp(double t) => LatLng(
    begin!.latitude + (end!.latitude - begin!.latitude) * t,
    begin!.longitude + (end!.longitude - begin!.longitude) * t,
  );
}
