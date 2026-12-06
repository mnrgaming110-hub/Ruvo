library;

import 'dart:ui' as ui;
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

export 'package:supabase_flutter/supabase_flutter.dart' show AuthState;

const pageSize = 15;
const supabaseUrl = String.fromEnvironment('SUPABASE_URL');
const supabaseKey = String.fromEnvironment('SUPABASE_PUBLISHABLE_KEY');
const storage = FlutterSecureStorage();

class SecureSessionStorage extends LocalStorage {
  const SecureSessionStorage(this.key);
  final String key;

  @override
  Future<void> initialize() async {}
  @override
  Future<bool> hasAccessToken() async => await accessToken() != null;
  @override
  Future<String?> accessToken() => storage.read(key: key);
  @override
  Future<void> persistSession(String persistSessionString) =>
      storage.write(key: key, value: persistSessionString);
  @override
  Future<void> removePersistedSession() => storage.delete(key: key);
}

Future<void> initializeDelivery(String role) async {
  if (supabaseUrl.isEmpty || supabaseKey.isEmpty) return;
  await Supabase.initialize(
    url: supabaseUrl,
    publishableKey: supabaseKey,
    authOptions: FlutterAuthClientOptions(
      localStorage: SecureSessionStorage(
        'ruvo-session-$role-${Uri.parse(supabaseUrl).host}',
      ),
    ),
  );
}

typedef DeliveryRecord = Map<String, dynamic>;
typedef Coordinate = ({double latitude, double longitude});

class Dish {
  const Dish(
    this.id,
    this.rider,
    this.name,
    this.price,
    this.photo,
    this.available,
  );
  factory Dish.fromRow(DeliveryRecord row) => Dish(
    row['id'] as String,
    row['rider_id'] as String,
    row['name'] as String,
    row['price'] as int,
    row['photo_url'] as String?,
    row['available'] as bool,
  );
  final String id, rider, name;
  final int price;
  final String? photo;
  final bool available;
}

class DeliveryOrder {
  const DeliveryOrder(
    this.id,
    this.rider,
    this.status,
    this.address,
    this.total,
    this.pin,
  );
  factory DeliveryOrder.fromRow(DeliveryRecord row) => DeliveryOrder(
    row['id'] as String,
    row['rider_id'] as String,
    row['status'] as String,
    row['address'] as String,
    row['total'] as int,
    (
      latitude: (row['latitude'] as num).toDouble(),
      longitude: (row['longitude'] as num).toDouble(),
    ),
  );
  final String id, rider, status, address;
  final int total;
  final Coordinate pin;
}

class RiderPosition {
  const RiderPosition(this.coordinate, this.updatedAt);
  factory RiderPosition.fromRow(DeliveryRecord row) => RiderPosition((
    latitude: (row['latitude'] as num).toDouble(),
    longitude: (row['longitude'] as num).toDouble(),
  ), DateTime.parse(row['updated_at'] as String));
  final Coordinate coordinate;
  final DateTime updatedAt;
}

class OrderLine {
  const OrderLine(this.name, this.unitPrice, this.quantity);

  factory OrderLine.fromRow(DeliveryRecord row) => OrderLine(
    row['name'] as String,
    row['unit_price'] as int,
    row['quantity'] as int,
  );

  final String name;
  final int unitPrice, quantity;
}

final orderLinesProvider = FutureProvider.autoDispose
    .family<List<OrderLine>, String>(
      (ref, orderId) => ref.watch(repositoryProvider).orderLines(orderId),
    );

final repositoryProvider = Provider<DeliveryRepository>(
  (ref) => DeliveryRepository(Supabase.instance.client),
);
final authProvider = StreamProvider<AuthState>(
  (ref) => ref.watch(repositoryProvider).authChanges,
);

class DeliveryRepository {
  const DeliveryRepository(this._client);
  final SupabaseClient _client;

  String? get userId => _client.auth.currentUser?.id;
  String get _requireUserId {
    final id = userId;
    if (id == null || id.isEmpty) {
      throw StateError('Sign in required.');
    }
    return id;
  }
  String? get userEmail => _client.auth.currentUser?.email;
  Stream<AuthState> get authChanges => _client.auth.onAuthStateChange;
  Future<void> signOut() => _client.auth.signOut(scope: SignOutScope.local);
  Future<void> signIn(String email, String password) async {
    await _client.auth.signInWithPassword(email: email, password: password);
  }

  Future<bool> signUp(
    String email,
    String password,
    String name,
    String role,
  ) async {
    final result = await _client.auth.signUp(
      email: email,
      password: password,
      data: {'full_name': name, 'role': role},
    );
    return result.session != null;
  }

  Future<({int resendAfter, String channel})> requestWhatsAppOtp({
    required String fullName,
    required String phone,
    required String role,
  }) async {
    final response = await _client.functions.invoke(
      'whatsapp-otp-request',
      body: {
        'full_name': fullName.trim(),
        'phone': phone.trim(),
        'role': role,
      },
    );
    final data = response.data;
    if (data is! DeliveryRecord || data['success'] != true) {
      final message = data is DeliveryRecord ? data['error'] : null;
      throw StateError(
        message is String && message.isNotEmpty
            ? message
            : 'Could not send WhatsApp OTP.',
      );
    }
    final delay = data['resend_after_seconds'];
    final channel = data['channel'];
    return (
      resendAfter: delay is int && delay > 0 ? delay : 60,
      channel: channel is String && channel.isNotEmpty ? channel : 'whatsapp',
    );
  }

  Future<void> verifyWhatsAppOtp({
    required String phone,
    required String otp,
  }) async {
    final response = await _client.functions.invoke(
      'whatsapp-otp-verify',
      body: {'phone': phone.trim(), 'otp': otp.trim()},
    );
    final data = response.data;
    if (data is! DeliveryRecord ||
        data['success'] != true ||
        data['refresh_token'] is! String) {
      final message = data is DeliveryRecord ? data['error'] : null;
      throw StateError(
        message is String && message.isNotEmpty
            ? message
            : 'Could not verify WhatsApp OTP.',
      );
    }
    await _client.auth.setSession(
      data['refresh_token'] as String,
      accessToken: data['access_token'] as String?,
    );
  }

  Future<DeliveryRecord> profile() =>
      _client.from('profiles').select().eq('id', _requireUserId).single();

  Future<List<OrderLine>> orderLines(String orderId) async {
    final rows = await _client
        .from('order_items')
        .select('name,unit_price,quantity')
        .eq('order_id', orderId)
        .order('food_item_id')
        .limit(pageSize);
    return rows.map(OrderLine.fromRow).toList();
  }

  String get _roleKey => 'role-${Uri.parse(supabaseUrl).host}-$userId';

  Future<String?> cachedRole() async {
    try {
      return await storage.read(key: _roleKey);
    } on Exception {
      return null;
    }
  }

  Future<String> verifiedRole() async {
    final key = _roleKey;
    final role = (await profile())['role'] as String;
    try {
      await storage.write(key: key, value: role);
    } on Exception {
      // An unavailable storage plugin does not block a verified sign-in.
    }
    return role;
  }

  Future<void> setOnline(bool online) async {
    await _client
        .from('profiles')
        .update({'is_online': online})
        .eq('id', _requireUserId);
  }

  String get _cacheKey => 'menu-${Uri.parse(supabaseUrl).host}-$userId';
  Future<List<Dish>> cachedMenu() async {
    final cached = await SharedPreferencesAsync().getString(_cacheKey);
    if (cached == null) return [];
    try {
      return (jsonDecode(cached) as List)
          .cast<DeliveryRecord>()
          .map(Dish.fromRow)
          .toList();
    } on FormatException {
      return [];
    } on TypeError {
      return [];
    }
  }

  Future<List<Dish>> menu(int page, {bool own = false}) async {
    final query = _client.from('food_items').select();
    final rows =
        await (own
                ? query.eq('rider_id', userId!)
                : query.eq('available', true))
            .order('created_at')
            .order('id')
            .range(page * pageSize, page * pageSize + pageSize - 1);
    if (page == 0 && !own) {
      try {
        await SharedPreferencesAsync().setString(_cacheKey, jsonEncode(rows));
      } on Exception {
        // A storage error should not discard a fresh menu.
      }
    }
    return rows.map(Dish.fromRow).toList();
  }

  Future<void> saveDish({
    String? id,
    required String name,
    required int price,
    String? photo,
  }) async {
    final values = <String, dynamic>{
      'name': name,
      'price': price,
      'photo_url': ?photo,
    };
    if (id == null) {
      await _client.from('food_items').insert({...values, 'rider_id': userId!});
    } else {
      await _client
          .from('food_items')
          .update(values)
          .eq('id', id)
          .eq('rider_id', userId!);
    }
  }

  Future<void> setAvailable(Dish dish, bool value) async {
    await _client
        .from('food_items')
        .update({'available': value})
        .eq('id', dish.id)
        .eq('rider_id', userId!);
  }

  Future<String> uploadPhoto(Uint8List bytes) async {
    // The plugin keeps aspect ratio. Decode dimensions to compute a bounded target.
    final codec = await _imageDimensions(bytes);
    final scale =
        (codec.width > codec.height ? codec.width : codec.height) / 800;
    final divisor = scale > 1 ? scale : 1;
    var width = (codec.width / divisor).round().clamp(1, 800).toInt();
    var height = (codec.height / divisor).round().clamp(1, 800).toInt();
    for (final quality in [78, 62, 45, 32, 22]) {
      final compressed = await FlutterImageCompress.compressWithList(
        bytes,
        minWidth: width,
        minHeight: height,
        quality: quality,
        format: CompressFormat.jpeg,
      );
      final dimensions = compressed.isEmpty
          ? null
          : await _imageDimensions(compressed);
      if (dimensions != null &&
          dimensions.width <= 800 &&
          dimensions.height <= 800 &&
          compressed.length < 100000) {
        final path = '${userId!}/${const Uuid().v4()}.jpg';
        final bucket = _client.storage.from('food-images');
        await bucket.uploadBinary(
          path,
          compressed,
          fileOptions: const FileOptions(
            contentType: 'image/jpeg',
            cacheControl: '31536000',
          ),
        );
        return bucket.getPublicUrl(path);
      }
      width = (width * .8).round().clamp(1, 800).toInt();
      height = (height * .8).round().clamp(1, 800).toInt();
    }
    throw StateError('This photo could not be compressed below 100 KB.');
  }

  Future<String> checkout({
    required Map<String, int> quantities,
    required String address,
    required Coordinate pin,
  }) async {
    final items = quantities.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    final body = {
      'items': [
        for (final item in items) {'id': item.key, 'quantity': item.value},
      ],
      'address': address.trim(),
      'latitude': pin.latitude,
      'longitude': pin.longitude,
    };
    final uid = _requireUserId;
    final previousKey = 'checkout-${Uri.parse(supabaseUrl).host}-$uid';
    final request = jsonEncode(body);
    final saved = await storage.read(key: previousKey);
    DeliveryRecord? previous;
    if (saved != null) {
      try {
        final decoded = jsonDecode(saved);
        if (decoded is DeliveryRecord) previous = decoded;
      } on FormatException {
        previous = null;
      }
    }
    final key =
        previous?['body'] == request && previous?['key'] is String
        ? previous!['key'] as String
        : const Uuid().v4();
    await storage.write(
      key: previousKey,
      value: jsonEncode({'body': request, 'key': key}),
    );
    final response = await _client.functions.invoke(
      'create-order',
      body: {...body, 'idempotency_key': key},
    );
    final data = response.data;
    if (data is! DeliveryRecord || data['order_id'] is! String) {
      final message = data is DeliveryRecord ? data['error'] : null;
      throw StateError(
        message is String && message.isNotEmpty
            ? message
            : 'Could not confirm checkout.',
      );
    }
    return data['order_id'] as String;
  }

  Future<void> acknowledgeCheckout() async {
    final uid = userId;
    if (uid == null || uid.isEmpty) return;
    await storage.delete(key: 'checkout-${Uri.parse(supabaseUrl).host}-$uid');
  }

  Stream<List<DeliveryOrder>> recentOrders(
    bool rider, {
    int limit = pageSize,
  }) => _client
      .from('orders')
      .stream(primaryKey: ['id'])
      .eq(rider ? 'rider_id' : 'customer_id', userId!)
      .order('created_at')
      .limit(limit)
      .map((rows) => rows.map(DeliveryOrder.fromRow).toList());

  Future<List<DeliveryOrder>> orderPage(bool rider, int page) async {
    final rows = await _client
        .from('orders')
        .select()
        .eq(rider ? 'rider_id' : 'customer_id', userId!)
        .order('created_at')
        .order('id')
        .range(page * pageSize, page * pageSize + pageSize - 1);
    return rows.map(DeliveryOrder.fromRow).toList();
  }

  Stream<DeliveryOrder?> order(String id) => _client
      .from('orders')
      .stream(primaryKey: ['id'])
      .eq('id', id)
      .map((rows) => rows.isEmpty ? null : DeliveryOrder.fromRow(rows.single));

  Stream<RiderPosition?> location(String riderId) => _client
      .from('rider_locations')
      .stream(primaryKey: ['rider_id'])
      .eq('rider_id', riderId)
      .map((rows) => rows.isEmpty ? null : RiderPosition.fromRow(rows.single));

  Future<void> advance(DeliveryOrder order) async {
    await _client.rpc(
      'advance_order',
      params: {'p_id': order.id, 'p_from': order.status},
    );
  }

  Future<void> publish(Coordinate point) async {
    await _client.rpc(
      'publish_location',
      params: {'p_latitude': point.latitude, 'p_longitude': point.longitude},
    );
  }

  Future<void> stopSharing() async => _client.rpc('stop_location');

  Future<String?> advice({required bool operations}) async {
    final response = await _client.functions.invoke(
      operations ? 'ai-operations-agent' : 'ai-support-agent',
    );
    return (response.data as DeliveryRecord)['advice'] as String?;
  }
}

Future<({int width, int height})> _imageDimensions(Uint8List data) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(data);
  try {
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      return (width: descriptor.width, height: descriptor.height);
    } finally {
      descriptor.dispose();
    }
  } finally {
    buffer.dispose();
  }
}
