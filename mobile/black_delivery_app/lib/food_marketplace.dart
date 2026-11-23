import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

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
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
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
      picture = Image.network(
        url,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => placeholder(),
      );
    }
    return SizedBox.square(
      dimension: size,
      child: ClipRRect(borderRadius: BorderRadius.circular(12), child: picture),
    );
  }
}

class FoodBuyerScreen extends StatefulWidget {
  const FoodBuyerScreen({
    super.key,
    required this.token,
    required this.request,
    required this.onParcelDelivery,
    required this.locate,
    this.pickLocation,
    required this.resolvePhotoPath,
  });

  final String token;
  final FoodRequest request;
  final VoidCallback onParcelDelivery;
  final FoodLocation locate;
  final FoodMapPicker? pickLocation;
  final String Function(String) resolvePhotoPath;

  @override
  State<FoodBuyerScreen> createState() => _FoodBuyerScreenState();
}

class _FoodBuyerScreenState extends State<FoodBuyerScreen> {
  final _quantities = <int, int>{};
  List<Map<String, dynamic>> _menu = [];
  String _search = '';
  bool _loading = true;
  bool _failed = false;
  bool _bestSellers = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final response = await widget.request(
        '/api/food/menu',
        token: widget.token,
      );
      final items = _rows(response['items']);
      if (!mounted) return;
      final available = items
          .where((item) => item['available'] == true)
          .map((item) => item['id'])
          .toSet();
      setState(() {
        _menu = items;
        _quantities.removeWhere((id, _) => !available.contains(id));
      });
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _changeQuantity(int id, int change) {
    final next = (_quantities[id] ?? 0) + change;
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
      final dish = _menu.firstWhere((item) => item['id'] == id);
      final cartSeller = _menu.firstWhere(
        (item) => item['id'] == _quantities.keys.first,
      );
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
    setState(() {
      if (next <= 0) {
        _quantities.remove(id);
      } else {
        _quantities[id] = next;
      }
    });
  }

  Future<void> _checkout() async {
    final items = _menu
        .where((item) => _quantities.containsKey(item['id']))
        .toList();
    final ordered = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => _FoodCheckout(
          request: widget.request,
          token: widget.token,
          locate: widget.locate,
          pickLocation: widget.pickLocation,
          items: items,
          quantities: Map.of(_quantities),
        ),
      ),
    );
    if (!mounted || ordered != true) return;
    setState(_quantities.clear);
    await _load();
    if (mounted) _showOrders();
  }

  void _showOrders() {
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          appBar: AppBar(title: const Text('My food orders')),
          body: _OrderList(token: widget.token, request: widget.request),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final matches = _menu
        .where(
          (item) => (item['name'] as String).toLowerCase().contains(_search),
        )
        .toList();
    matches.sort((a, b) {
      if (_bestSellers) {
        final bySales = (b['sold'] as int).compareTo(a['sold'] as int);
        if (bySales != 0) return bySales;
      }
      return (a['name'] as String).compareTo(b['name'] as String);
    });
    final count = _quantities.values.fold(0, (sum, count) => sum + count);
    final total = _menu.fold<int>(0, (sum, item) {
      return sum + (item['price'] as int) * (_quantities[item['id']] ?? 0);
    });
    return Scaffold(
      appBar: AppBar(
        title: const Text('RUVO Food'),
        actions: [
          IconButton(
            onPressed: _showOrders,
            tooltip: 'My food orders',
            icon: const Icon(Icons.receipt_long),
          ),
          PopupMenuButton<VoidCallback>(
            tooltip: 'More options',
            onSelected: (action) => action(),
            itemBuilder: (_) => [
              PopupMenuItem(
                value: widget.onParcelDelivery,
                child: const Text('Parcel delivery'),
              ),
              PopupMenuItem(
                value: _loading ? null : () => _load(),
                enabled: !_loading,
                child: const Text('Refresh menu'),
              ),
            ],
          ),
        ],
      ),
      bottomNavigationBar: count == 0
          ? null
          : SafeArea(
              minimum: const EdgeInsets.all(16),
              child: FilledButton.icon(
                onPressed: _checkout,
                icon: const Icon(Icons.shopping_cart_outlined),
                label: Text('View cart · $count  •  ${_price(total)}'),
              ),
            ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            decoration: const InputDecoration(
              hintText: 'Search food',
              prefixIcon: Icon(Icons.search),
              border: OutlineInputBorder(),
            ),
            onChanged: (value) =>
                setState(() => _search = value.trim().toLowerCase()),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            children: [
              ChoiceChip(
                label: const Text('Best sellers'),
                selected: _bestSellers,
                onSelected: (_) => setState(() => _bestSellers = true),
              ),
              ChoiceChip(
                label: const Text('All food'),
                selected: !_bestSellers,
                onSelected: (_) => setState(() => _bestSellers = false),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (_loading)
            const Center(child: CircularProgressIndicator())
          else if (_failed)
            TextButton(
              onPressed: _load,
              child: const Text('Could not load the menu. Retry'),
            )
          else if (matches.isEmpty)
            Text(
              _search.isEmpty
                  ? 'No dishes have been listed yet.'
                  : 'No dishes match your search.',
            )
          else
            for (final item in matches)
              _DishCard(
                item: item,
                resolvePhotoPath: widget.resolvePhotoPath,
                quantity: _quantities[item['id']] ?? 0,
                add: () => _changeQuantity(item['id'] as int, 1),
                remove: () => _changeQuantity(item['id'] as int, -1),
              ),
        ],
      ),
    );
  }
}

class _DishCard extends StatelessWidget {
  const _DishCard({
    required this.item,
    required this.resolvePhotoPath,
    required this.quantity,
    required this.add,
    required this.remove,
  });

  final Map<String, dynamic> item;
  final String Function(String) resolvePhotoPath;
  final int quantity;
  final VoidCallback add;
  final VoidCallback remove;

  @override
  Widget build(BuildContext context) {
    final photo = item['photo'] as String?;
    final photoUrl = photo != null && photo.startsWith('/')
        ? resolvePhotoPath(photo)
        : photo;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _DishPhoto(photoUrl),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item['name'] as String,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  if (item['seller_name'] case final String seller)
                    Text(seller, style: Theme.of(context).textTheme.bodySmall),
                  Text(
                    _price(item['price']),
                    style: Theme.of(context).textTheme.bodyLarge,
                  ),
                  if (item['available'] != true)
                    const Text('Sold out')
                  else if (quantity == 0)
                    FilledButton.icon(
                      onPressed: add,
                      icon: const Icon(Icons.add),
                      label: const Text('Add'),
                    )
                  else
                    Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        IconButton(
                          onPressed: remove,
                          tooltip: 'Remove one',
                          icon: const Icon(Icons.remove),
                        ),
                        Text('$quantity'),
                        IconButton(
                          onPressed: add,
                          tooltip: 'Add one',
                          icon: const Icon(Icons.add),
                        ),
                      ],
                    ),
                ],
              ),
            ),
          ],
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
  });

  final FoodRequest request;
  final String token;
  final FoodLocation locate;
  final FoodMapPicker? pickLocation;
  final List<Map<String, dynamic>> items;
  final Map<int, int> quantities;

  @override
  State<_FoodCheckout> createState() => _FoodCheckoutState();
}

class _FoodCheckoutState extends State<_FoodCheckout> {
  final _form = GlobalKey<FormState>();
  final _address = TextEditingController();
  double? _latitude;
  double? _longitude;
  bool _locating = false;
  bool _ordering = false;
  String? _requestKey;

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  Future<void> _applyLocation(
    Future<Map<String, Object?>?> Function() locate,
  ) async {
    setState(() => _locating = true);
    try {
      final location = await locate();
      if (!mounted || location == null) return;
      final address = location['address'];
      _latitude = (location['latitude'] as num?)?.toDouble();
      _longitude = (location['longitude'] as num?)?.toDouble();
      _requestKey = null;
      if (address is String && address.trim().isNotEmpty) {
        _address.text = address;
      } else if (_latitude != null && _longitude != null) {
        _notice(context, 'Location found. Enter your delivery address.');
      } else {
        _notice(context, 'Location unavailable. Enter your delivery address.');
      }
    } catch (_) {
      if (mounted) {
        _notice(context, 'Location unavailable. Enter your delivery address.');
      }
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  Future<void> _order() async {
    if (_ordering || !_form.currentState!.validate()) return;
    final random = Random.secure();
    _requestKey ??= List.generate(
      24,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    setState(() => _ordering = true);
    try {
      await widget.request(
        '/api/food/orders',
        token: widget.token,
        body: {
          'request_key': _requestKey,
          'items': [
            for (final item in widget.items)
              {
                'id': item['id'],
                'quantity': widget.quantities[item['id']],
                'price': item['price'],
              },
          ],
          'address': _address.text.trim(),
          if (_latitude != null && _longitude != null) ...{
            'latitude': _latitude,
            'longitude': _longitude,
          },
        },
      );
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted) _notice(context, 'Could not confirm the order. $error');
    } finally {
      if (mounted) setState(() => _ordering = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final total = widget.items.fold<int>(0, (sum, item) {
      return sum + (item['price'] as int) * widget.quantities[item['id']]!;
    });
    return PopScope(
      canPop: !_ordering,
      child: Scaffold(
        appBar: AppBar(title: const Text('Your cart')),
        body: Form(
          key: _form,
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              for (final item in widget.items)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    '${widget.quantities[item['id']]} × ${item['name']}',
                  ),
                  trailing: Text(
                    _price(
                      (item['price'] as int) * widget.quantities[item['id']]!,
                    ),
                  ),
                ),
              const Divider(),
              Text(
                'Food total  ${_price(total)}',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _address,
                onChanged: (_) => _requestKey = null,
                enabled: !_ordering && !_locating,
                decoration: const InputDecoration(
                  labelText: 'Delivery address',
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
              if (widget.pickLocation case final FoodMapPicker pickLocation)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: _locating || _ordering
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
              FilledButton(
                onPressed: _locating || _ordering ? null : _order,
                child: Text(_ordering ? 'Placing order…' : 'Place order'),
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
  });

  final String token;
  final FoodRequest request;
  final FoodPhotoPicker pickPhoto;

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('RUVO Seller'),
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
            _SellerMenu(token: token, request: request, pickPhoto: pickPhoto),
            _SellerMenu(
              token: token,
              request: request,
              pickPhoto: pickPhoto,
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
    this.sales = false,
  });

  final String token;
  final FoodRequest request;
  final FoodPhotoPicker pickPhoto;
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

  void _refresh() => setState(() => _items = _load());

  Future<void> _edit([Map<String, dynamic>? item]) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => _DishEditor(
          token: widget.token,
          request: widget.request,
          pickPhoto: widget.pickPhoto,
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
                    leading: _DishPhoto(item['photo'] as String?, size: 52),
                    title: Text(item['name'] as String),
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
    required this.item,
  });

  final String token;
  final FoodRequest request;
  final FoodPhotoPicker pickPhoto;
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
  late String? _photo = widget.item?['photo'] as String?;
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
      if (mounted && selected != null) setState(() => _photo = selected);
    } catch (error) {
      if (mounted) _notice(context, 'Could not open the photo. $error');
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _save() async {
    if (_saving || !_form.currentState!.validate()) return;
    if (_photo == null) {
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
          'photo': _photo,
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
              Center(child: _DishPhoto(_photo, size: 128)),
              TextButton.icon(
                onPressed: _picking || _saving ? null : _choosePhoto,
                icon: const Icon(Icons.add_a_photo_outlined),
                label: Text(
                  _photo == null ? 'Choose food photo' : 'Change food photo',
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
              TextFormField(
                controller: _pickupAddress,
                enabled: !_saving,
                maxLength: 500,
                decoration: const InputDecoration(
                  labelText: 'Restaurant pickup address',
                ),
                validator: (value) => (value?.trim().length ?? 0) < 3
                    ? 'Enter the address drivers should collect from.'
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

class _OrderListState extends State<_OrderList> {
  late Future<List<Map<String, dynamic>>> _orders = _load();
  Timer? _poll;
  bool _updating = false;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _poll = Timer.periodic(const Duration(seconds: 15), (_) {
      if (ModalRoute.of(context)?.isCurrent == true && !_updating) _refresh();
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<List<Map<String, dynamic>>> _load() async {
    _loading = true;
    try {
      final response = await widget.request(
        '/api/food/orders',
        token: widget.token,
      );
      return _rows(response['orders']);
    } finally {
      _loading = false;
    }
  }

  void _refresh() {
    if (!_loading) setState(() => _orders = _load());
  }

  Future<void> _changeStatus(Object? id, String status) async {
    setState(() => _updating = true);
    try {
      await widget.request(
        '/api/food/orders/$id/status',
        token: widget.token,
        body: {'status': status},
      );
      if (mounted) _refresh();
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
        final orders = snapshot.data ?? [];
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    widget.seller ? 'Incoming orders' : 'Order status',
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
            if (snapshot.connectionState != ConnectionState.done &&
                !snapshot.hasData)
              const Center(child: CircularProgressIndicator())
            else if (snapshot.hasError)
              TextButton(
                onPressed: _refresh,
                child: const Text('Could not load orders. Retry'),
              )
            else if (orders.isEmpty)
              const Text('No orders yet.')
            else
              for (final order in orders) _orderCard(order),
          ],
        );
      },
    );
  }

  Widget _orderCard(Map<String, dynamic> order) {
    final status = order['status'];
    final label = switch (status) {
      'pending' => 'Awaiting acceptance',
      'accepted' => 'Preparing',
      'ready' => 'Ready for pickup',
      'picked_up' => 'On the way',
      'delivered' => 'Delivered',
      _ => '$status',
    };
    final next = switch (status) {
      'pending' => 'accepted',
      'accepted' => 'ready',
      _ => null,
    };
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Order #${order['id']} · $label',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            for (final item in _rows(order['items']))
              Text('${item['quantity']} × ${item['name']}'),
            Text(_price(order['total'])),
            Text(order['address'] as String),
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
