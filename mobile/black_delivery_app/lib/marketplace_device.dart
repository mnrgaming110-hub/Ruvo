import 'dart:async';
import 'dart:convert';

import 'ruvo_config.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geocoding/geocoding.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';

const _contactChannel = MethodChannel('ruvo/contact');

String _displayPhone(String phone) {
  final clean = phone.trim();
  return clean.startsWith('+') ? clean : '+$clean';
}

Future<void> callRuvoPhone(BuildContext context, String phone) async {
  try {
    if (kIsWeb || defaultTargetPlatform == TargetPlatform.iOS) {
      if (!await launchUrl(Uri(scheme: 'tel', path: _displayPhone(phone)), webOnlyWindowName: '_self')) {
        throw PlatformException(code: 'dialer_unavailable');
      }
      return;
    }
    await _contactChannel.invokeMethod<void>('call', {'phone': phone});
  } on PlatformException {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(behavior: SnackBarBehavior.floating, duration: const Duration(seconds: 2), content: Text('Could not open dialer for ${_displayPhone(phone)}.'),
        ),
      );
    }
  } on MissingPluginException {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(behavior: SnackBarBehavior.floating, duration: const Duration(seconds: 2), content: Text('Call ${_displayPhone(phone)} from your phone.')),
      );
    }
  }
}

String formatRuvoCutoffClock(DateTime dt) {
  final local = dt.toLocal();
  final h24 = local.hour;
  final h12 = h24 == 0 ? 12 : (h24 > 12 ? h24 - 12 : h24);
  final min = local.minute.toString().padLeft(2, '0');
  final ampm = h24 >= 12 ? 'PM' : 'AM';
  return '$h12:$min $ampm';
}

String _shareDishLabel(Object? raw) {
  final text = (raw ?? '').toString().trim();
  if (text.isEmpty) return '';
  final parts = text.split(' · ').map((p) => p.trim()).where((p) => p.isNotEmpty).toList();
  if (parts.length == 3) {
    final dish = parts[1];
    final portion = parts[2];
    final low = portion.toLowerCase();
    return (low == 'single serving' || low == 'single' || low == 'standard')
        ? dish
        : '$dish ($portion)';
  }
  return text;
}

/// Rider display name for the share header. Strips WhatsApp formatting
/// characters so a name can never break the bold header, and caps length.
String _shareRiderLabel(String? raw) {
  final cleaned = (raw ?? '')
      .replaceAll(RegExp(r'[*_~`\r\n]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (cleaned.isEmpty) return '';
  return cleaned.length > 28 ? cleaned.substring(0, 28).trim() : cleaned;
}

String _shareBaseDishKey(Object? raw) {
  final text = (raw ?? '').toString().trim();
  if (text.isEmpty) return '';
  final parts = text.split(' · ').map((p) => p.trim()).where((p) => p.isNotEmpty).toList();
  var base = parts.length >= 2 ? parts[1] : text;
  base = base
      .replaceAll(RegExp(r'\s*\((?:normal|full|half|small|medium|large|regular|single serving|standard)\)\s*$', caseSensitive: false), '')
      .replaceAll(RegExp(r'\s+(?:normal|full|half|regular)$', caseSensitive: false), '')
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceAll(RegExp(r'\bkotht?hu\b|\bkottu\b'), 'kotthu')
      .replaceAll(RegExp(r'\broti\b'), 'rotti')
      .replaceAll(RegExp(r'\b(?:parota|parata|paratha|paratta|porotta)\b'), 'parotta');
  return base;
}

List<Map<String, dynamic>> _pickDistinctDishes(
  List<Map<String, dynamic>> source,
  int maxCount,
) {
  final bestByBase = <String, Map<String, dynamic>>{};
  final order = <String>[];
  for (final item in source) {
    final key = _shareBaseDishKey(item['name']);
    if (key.isEmpty) continue;
    final prev = bestByBase[key];
    if (prev == null) {
      bestByBase[key] = item;
      order.add(key);
    } else {
      final pNew = (item['price'] as num?)?.toInt() ?? 1 << 30;
      final pOld = (prev['price'] as num?)?.toInt() ?? 1 << 30;
      if (pNew < pOld) bestByBase[key] = item;
    }
  }
  // Spread picks across categories (round-robin) so a share never shows 4
  // dishes from one category when other categories are available.
  final byCategory = <String, List<String>>{};
  for (final key in order) {
    final item = bestByBase[key]!;
    final rawName = (item['name'] ?? '').toString();
    final rawCategory = (item['category'] as String?)?.trim() ?? '';
    final category =
        (rawCategory.isNotEmpty ? rawCategory : rawName.split(' · ').first)
            .toLowerCase();
    byCategory.putIfAbsent(category, () => []).add(key);
  }
  final picked = <String>[];
  var round = 0;
  while (picked.length < maxCount) {
    var added = false;
    for (final keys in byCategory.values) {
      if (round < keys.length && picked.length < maxCount) {
        picked.add(keys[round]);
        added = true;
      }
    }
    if (!added) break;
    round++;
  }
  return [for (final k in picked) bestByBase[k]!];
}

String buildRuvoWhatsAppMenuShareText(
  List<Map<String, dynamic>> items, {
  int? driverId,
  String? driverName,
  String? cutoffLabel,
  DateTime? cutoffAt,
  String orderUrl = kRuvoDefaultOrderUrl,
}) {
  final personalUrl = driverId != null
      ? Uri.parse(orderUrl).replace(queryParameters: {'driver_id': '$driverId'}).toString()
      : orderUrl;
  final available = items.where((i) => i['available'] != false).toList();
  final rawOffers = available.where((i) {
    final orig = i['original_price'];
    final price = i['price'];
    final label = (i['offer_label'] as String?)?.trim() ?? '';
    return (orig is num && price is num && orig > price) || label.isNotEmpty;
  }).toList();
  final offers = _pickDistinctDishes(rawOffers, 4);
  final previewItems = offers.isNotEmpty
      ? offers
      : _pickDistinctDishes(available, 4);
  final distinctAvailableCount = {
    for (final item in available)
      if (_shareBaseDishKey(item['name']).isNotEmpty)
        _shareBaseDishKey(item['name']),
  }.length;

  final hasActiveCutoff = cutoffAt != null && cutoffAt.isAfter(DateTime.now());
  final mealTitle = (cutoffLabel?.trim().isNotEmpty == true)
      ? cutoffLabel!.trim()
      : 'Today\'s';

  final buf = StringBuffer();
  if (hasActiveCutoff) {
    buf.writeln(
      '*$mealTitle Orders Open ⏰ Order before ${formatRuvoCutoffClock(cutoffAt)}!*',
    );
  } else {
    final riderLabel = _shareRiderLabel(driverName);
    buf.writeln(
      riderLabel.isEmpty
          ? '*Today\'s Live Menu + Hot Deals 🔥*'
          : '*$riderLabel\'s Live Menu + Hot Deals 🔥*',
    );
  }
  if (previewItems.isNotEmpty) {
    for (final item in previewItems) {
      final rawName = _shareDishLabel(item['name']);
      final price = item['price'];
      final orig = iPriceOrNull(item['original_price']);
      if (rawName.isEmpty) continue;
      if (orig != null && price is num && orig > price) {
        buf.writeln('• $rawName — *Rs. $price* (~Rs. $orig~)');
      } else {
        buf.writeln('• $rawName — *Rs. $price*');
      }
    }
    if (distinctAvailableCount > previewItems.length) {
      buf.writeln('…and ${distinctAvailableCount - previewItems.length} more dishes available!');
    }
    buf.writeln();
  }
  buf
    ..writeln('See real food photos, live stock & order in 15 sec (no app download needed):')
    ..writeln('👉 $personalUrl')
    ..write('Cash on Delivery · Live GPS tracking!');
  return buf.toString();
}

num? iPriceOrNull(Object? value) => value is num ? value : null;

Future<void> shareRuvoTextOnWhatsApp(
  BuildContext context,
  String message,
) async {
  final text = message.trim();
  if (text.isEmpty) return;
  try {
    // Open native WhatsApp directly without bouncing through Chrome/wa.me first.
    if (!kIsWeb) {
      final direct = Uri(
        scheme: 'whatsapp',
        host: 'send',
        queryParameters: {'text': text},
      );
      if (await launchUrl(direct, mode: LaunchMode.externalApplication)) {
        return;
      }
    }
    final uri = Uri.https('wa.me', '/', {'text': text});
    if (!await launchUrl(
      uri,
      mode: LaunchMode.externalApplication,
      webOnlyWindowName: '_blank',
    )) {
      throw PlatformException(code: 'whatsapp_unavailable');
    }
  } on PlatformException {
    await Clipboard.setData(ClipboardData(text: text));
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(behavior: SnackBarBehavior.floating, duration: Duration(seconds: 2), content: Text('WhatsApp not found — menu message copied to clipboard!'),
        ),
      );
    }
  } on MissingPluginException {
    await Clipboard.setData(ClipboardData(text: text));
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(behavior: SnackBarBehavior.floating, duration: Duration(seconds: 2), content: Text('Menu message copied — paste it into WhatsApp!'),
        ),
      );
    }
  }
}

Future<void> openRuvoWhatsApp(
  BuildContext context,
  String phone, {
  String? message,
}) async {
  try {
    final text = message?.trim().isNotEmpty == true
        ? message!.trim() : 'Hi, contacting you via RUVO Delivery.';
    if (kIsWeb || defaultTargetPlatform == TargetPlatform.iOS) {
      var digits = phone.replaceAll(RegExp(r'[^0-9]'), '');
      if (digits.startsWith('0') && digits.length == 10) {
        digits = '94${digits.substring(1)}';
      } else if (digits.length == 9 && digits.startsWith('7')) {
        digits = '94$digits';
      }
      if (!await launchUrl(Uri.https('wa.me', '/$digits', {'text': text}), mode: LaunchMode.externalApplication, webOnlyWindowName: '_blank')) {
        throw PlatformException(code: 'whatsapp_unavailable');
      }
      return;
    }
    await _contactChannel.invokeMethod<void>('whatsapp', {'phone': phone, 'text': text});
  } on PlatformException {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(behavior: SnackBarBehavior.floating, duration: const Duration(seconds: 2), content: Text('Could not open WhatsApp for ${_displayPhone(phone)}.'),
        ),
      );
    }
  } on MissingPluginException {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(behavior: SnackBarBehavior.floating, duration: const Duration(seconds: 2), content: Text('Message ${_displayPhone(phone)} on WhatsApp.'),
        ),
      );
    }
  }
}

Future<String?> pickDishPhoto() => _readDishPhoto(ImageSource.gallery);

Future<String?> captureDishPhoto() => _readDishPhoto(ImageSource.camera);

Future<String?> _readDishPhoto(ImageSource source) async {
  final file = await ImagePicker().pickImage(
    source: source,
    maxWidth: 1280,
    maxHeight: 1280,
    imageQuality: 80,
  );
  if (file == null) return null;
  if (await file.length() > 5 * 1024 * 1024) {
    throw const FormatException('Choose a photo that is 5 MB or smaller.');
  }
  final bytes = await file.readAsBytes();
  final mime = switch (bytes) {
    [0xff, 0xd8, 0xff, ...] => 'image/jpeg',
    [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, ...] => 'image/png',
    [0x52, 0x49, 0x46, 0x46, _, _, _, _, 0x57, 0x45, 0x42, 0x50, ...] =>
      'image/webp',
    _ => throw const FormatException('Choose a JPG, PNG or WebP photo.'),
  };
  return 'data:$mime;base64,${base64Encode(bytes)}';
}

Future<Position> _currentPosition() async {
  try {
    return await _requestPosition().timeout(const Duration(seconds: 12));
  } on TimeoutException {
    throw const FormatException(
      'Your device did not return a location in time.',
    );
  } on PermissionDeniedException {
    throw const FormatException(
      'Allow location access for RUVO in your browser or device settings.',
    );
  } on LocationServiceDisabledException {
    throw const FormatException('Turn on location services on this device.');
  }
}

Future<void> _checkLocationPermission() async {
  if (!kIsWeb) {
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    if (permission == LocationPermission.denied ||
        permission == LocationPermission.deniedForever) {
      throw const FormatException('Location permission is off.');
    }
  }
}

Future<Position> _requestPosition() async {
  await _checkLocationPermission();
  return Geolocator.getCurrentPosition(
    locationSettings: const LocationSettings(
      accuracy: LocationAccuracy.high,
      timeLimit: Duration(seconds: 12),
    ),
  );
}

Future<Map<String, Object?>> locateForFoodOrder() async {
  const idealAccuracy = 25;
  const fallbackAccuracy = 75;
  Position? bestFix;
  final Position position;
  try {
    await _checkLocationPermission().timeout(const Duration(seconds: 12));
    final completer = Completer<Position>();
    StreamSubscription<Position>? sub;
    Timer? softTimer;
    Timer? hardTimer;

    void finish(Position fix) {
      if (completer.isCompleted) return;
      softTimer?.cancel();
      hardTimer?.cancel();
      unawaited(sub?.cancel() ?? Future<void>.value());
      completer.complete(fix);
    }

    void fail(Object err) {
      if (completer.isCompleted) return;
      softTimer?.cancel();
      hardTimer?.cancel();
      unawaited(sub?.cancel() ?? Future<void>.value());
      completer.completeError(err);
    }

    var softElapsed = false;
    sub =
        Geolocator.getPositionStream(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
          ),
        ).listen(
          (fix) {
            final accuracy = fix.accuracy;
            final age = DateTime.now().difference(fix.timestamp);
            if (!accuracy.isFinite ||
                accuracy <= 0 ||
                age > const Duration(seconds: 35)) {
              return;
            }
            if (bestFix == null || accuracy < bestFix!.accuracy) {
              bestFix = fix;
            }
            if (accuracy <= idealAccuracy ||
                (softElapsed && accuracy <= fallbackAccuracy)) {
              finish(fix);
            }
          },
          onError: fail,
          onDone: () {
            final candidate = bestFix;
            if (candidate != null && candidate.accuracy <= 120) {
              finish(candidate);
            } else {
              fail(TimeoutException('Location stream ended'));
            }
          },
        );

    // After 7s indoors, accept a good reading up to 75m instead of making users wait/fail.
    softTimer = Timer(const Duration(seconds: 7), () {
      softElapsed = true;
      final candidate = bestFix;
      if (candidate != null && candidate.accuracy <= fallbackAccuracy) {
        finish(candidate);
      }
    });
    hardTimer = Timer(const Duration(seconds: 16), () {
      final candidate = bestFix;
      if (candidate != null && candidate.accuracy <= 120) {
        finish(candidate);
      } else {
        fail(TimeoutException('Location timeout'));
      }
    });

    position = await completer.future;
  } on TimeoutException {
    final accuracy = bestFix?.accuracy;
    throw FormatException(
      accuracy == null
          ? 'Your device did not return a location in time.'
          : 'Your device could only locate you within about ${accuracy.round()} m. Try moving near a window or pick your pin on the map.',
    );
  } on PermissionDeniedException {
    throw const FormatException(
      'Allow location access for RUVO in your browser or device settings.',
    );
  } on LocationServiceDisabledException {
    throw const FormatException('Turn on location services on this device.');
  }
  return kIsWeb ? _webAddressForPosition(position) : _addressForPosition(position);
}

Future<Map<String, Object?>> locatePickup() async {
  if (!kIsWeb) return locateForFoodOrder();
  final position = await Geolocator.getCurrentPosition(
    locationSettings: const LocationSettings(
      accuracy: LocationAccuracy.high,
      timeLimit: Duration(seconds: 20),
    ),
  );
  return _webAddressForPosition(position);
}

Future<Map<String, Object?>> _webAddressForPosition(Position position) async {
  try {
    final response = await http.get(Uri.https('photon.komoot.io', '/reverse', {
      'lat': position.latitude.toString(),
      'lon': position.longitude.toString(),
      'radius': '0.05',
    })).timeout(const Duration(seconds: 5));
    if (response.statusCode == 200) {
      final address = pickupStreetAddress(jsonDecode(utf8.decode(response.bodyBytes)),
          allowHouseNumber: position.accuracy > 0 && position.accuracy <= 25);
      if (address != null) {
        return {'latitude': position.latitude, 'longitude': position.longitude,
          'accuracy': position.accuracy, 'address': address, 'mappedStreet': true};
      }
    }
  } on Exception {
    // Keep the existing area lookup and GPS fallback when mapping is unavailable.
  }
  return _addressForPosition(position);
}

String? pickupStreetAddress(Object? response, {required bool allowHouseNumber}) {
  if (response is! Map || response['features'] is! List) return null;
  for (final feature in response['features'] as List) {
    if (feature is! Map || feature['properties'] is! Map) continue;
    final properties = feature['properties'] as Map;
    final street = properties['street'] ??
        (properties['osm_key'] == 'highway' ? properties['name'] : null);
    if (street is! String || street.trim().isEmpty) continue;
    final line = [if (allowHouseNumber) properties['housenumber'], street]
        .whereType<String>().map((s) => s.trim()).where((s) => s.isNotEmpty).join(' ');
    return {line, properties['district'], properties['city'], properties['postcode']}
        .whereType<String>().where((s) => s.trim().isNotEmpty).join(', ');
  }
  return null;
}

Future<Map<String, Object?>> _addressForPosition(Position position) async {
  final result = await describeFoodLocation(
    LatLng(position.latitude, position.longitude),
  );
  result['accuracy'] = position.accuracy;
  if (result['address'] == null) {
    try {
      final response = await http
          .get(
            Uri.https('api.bigdatacloud.net', '/data/reverse-geocode-client', {
              'latitude': position.latitude.toString(),
              'longitude': position.longitude.toString(),
              'localityLanguage': 'en',
            }),
          )
          .timeout(const Duration(seconds: 5));
      if (response.statusCode != 200) return result;
      final location = jsonDecode(response.body);
      if (location is Map<String, dynamic> &&
          location['lookupSource'] == 'reverseGeocoding') {
        final address =
            {
                  location['locality'],
                  location['city'],
                  location['postcode'],
                  location['plusCode'],
                }
                .whereType<String>()
                .map((part) => part.trim())
                .where((part) => part.isNotEmpty)
                .join(', ');
        if (address.isNotEmpty) {
          result['address'] = address;
          result['approximate'] = true;
        }
      }
    } on Exception {
      // Keep the GPS pin if the address service is unavailable.
    }
  }
  return result;
}

/// A new pin may replace a coordinate label while preserving a typed landmark.
bool canFillPinCoordinates(String address) {
  final text = address.trim();
  if (text.isEmpty) return true;
  final parts = text.split(',');
  if (parts.length != 2) return false;
  final latitude = double.tryParse(parts.first.trim());
  final longitude = double.tryParse(parts.last.trim());
  return latitude != null && latitude.abs() <= 90 &&
      longitude != null && longitude.abs() <= 180;
}

String locationAddressHint(Map<String, Object?> location) {
  final accuracy = location['accuracy'];
  if (accuracy is num && accuracy.isFinite && accuracy > 100) {
    return 'Location is approximate (±${accuracy.round()} m). Check the address.';
  }
  if (location['approximate'] == true) {
    return 'Area and location code filled in. Add the street and house number.';
  }
  return 'Check the address and add a house number or landmark if needed.';
}

class UseCurrentPickupLocation extends StatefulWidget {
  const UseCurrentPickupLocation({
    super.key,
    required this.controller,
    required this.enabled,
    this.locate = locatePickup,
  });

  final TextEditingController controller;
  final bool enabled;
  final Future<Map<String, Object?>> Function() locate;

  @override
  State<UseCurrentPickupLocation> createState() =>
      _UseCurrentPickupLocationState();
}

class _UseCurrentPickupLocationState extends State<UseCurrentPickupLocation> {
  bool _finding = false;

  Future<void> _fill() async {
    final previousAddress = widget.controller.text;
    setState(() => _finding = true);
    var message = 'Location unavailable. Enter the pickup address.';
    try {
      final location = await widget.locate();
      if (!mounted || !widget.enabled) return;
      if (widget.controller.text != previousAddress) return;
      final address = location['address'];
      if (address is String && address.trim().isNotEmpty) {
        widget.controller.text = address.trim();
        message = location['mappedStreet'] == true
            ? 'Pickup address filled from OpenStreetMap contributors. Check the suggested location.'
            : locationAddressHint(location);
      } else {
        final lat = location['latitude'];
        final lon = location['longitude'];
        if (lat is num && lat.isFinite && lat.abs() <= 90 &&
            lon is num && lon.isFinite && lon.abs() <= 180) {
          if (canFillPinCoordinates(previousAddress)) {
            widget.controller.text =
                '${lat.toStringAsFixed(6)}, ${lon.toStringAsFixed(6)}';
            message = 'Pickup coordinates filled in. Check the location and add a landmark if needed.';
          } else {
            message = 'Street name unavailable. Your pickup address was kept.';
          }
        }
      }
    } on PermissionDeniedException {
      message = defaultTargetPlatform == TargetPlatform.iOS
          ? 'On iPhone, open Settings > Privacy & Security > Location Services. Allow location for RUVO or Safari Websites, then try again. You can also type the pickup address.'
          : 'Allow location for RUVO in your browser settings, or type the pickup address.';
    } on TimeoutException {
      message = 'Location timed out. Try again near a window or type the pickup address.';
    } on LocationServiceDisabledException {
      message = 'Turn on Location Services or type the pickup address.';
    } on FormatException catch (error) {
      message = error.message;
    } on Exception {
      // The address field is always available for manual entry.
    } finally {
      if (mounted) setState(() => _finding = false);
    }
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(behavior: SnackBarBehavior.floating, duration: const Duration(seconds: 2), content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) => TextButton.icon(
    onPressed: widget.enabled && !_finding ? _fill : null,
    icon: const Icon(Icons.my_location),
    label: Text(_finding ? 'Finding location…' : 'Use current location'),
  );
}

Stream<Map<String, Object?>> watchAndroidDriverLocation() async* {
  await _checkLocationPermission();
  await for (final position in Geolocator.getPositionStream(
    locationSettings: AndroidSettings(
      accuracy: LocationAccuracy.high,
      intervalDuration: const Duration(seconds: 3),
      foregroundNotificationConfig: const ForegroundNotificationConfig(
        notificationTitle: 'RUVO live delivery',
        notificationText: 'Sharing your location with the customer.',
        enableWakeLock: true,
      ),
    ),
  )) {
    final age = DateTime.now().difference(position.timestamp);
    if (!position.accuracy.isFinite ||
        position.accuracy <= 0 ||
        position.accuracy > 80 ||
        age > const Duration(seconds: 35)) {
      continue;
    }
    yield {'latitude': position.latitude, 'longitude': position.longitude};
  }
}

Future<Map<String, Object?>> locateDriverCoordinates() async {
  final position = await _currentPosition();
  return {'latitude': position.latitude, 'longitude': position.longitude};
}

/// Fast non-throwing GPS lookup used to sort multi-stop delivery routes (1, 2, 3).
Future<LatLng?> tryQuickDriverPosition() async {
  if (kIsWeb) return null;
  try {
    final permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied ||
        permission == LocationPermission.deniedForever) {
      return null;
    }
    final last = await Geolocator.getLastKnownPosition();
    if (last != null) return LatLng(last.latitude, last.longitude);
    final pos = await Geolocator.getCurrentPosition(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.medium,
        timeLimit: Duration(seconds: 5),
      ),
    );
    return LatLng(pos.latitude, pos.longitude);
  } catch (_) {
    return null;
  }
}

Future<Map<String, Object?>> describeFoodLocation(LatLng point) async {
  final result = <String, Object?>{
    'latitude': point.latitude,
    'longitude': point.longitude,
  };
  if (kIsWeb ||
      ![
        TargetPlatform.android,
        TargetPlatform.iOS,
        TargetPlatform.macOS,
      ].contains(defaultTargetPlatform)) {
    return result;
  }
  try {
    final places = await Geocoding()
        .placemarkFromCoordinates(point.latitude, point.longitude)
        .timeout(const Duration(seconds: 4));
    if (places.isNotEmpty) {
      final place = places.first;
      final components = {
        place.street,
        if ((place.street ?? '').trim().isEmpty) place.thoroughfare,
        place.subLocality,
        place.locality,
        place.postalCode,
      }.whereType<String>().where((part) => part.trim().isNotEmpty);
      final address = components.join(', ');
      if (address.isNotEmpty) result['address'] = address;
    }
  } on Exception {
    // The selected pin is usable even when the device cannot find an address.
  }
  return result;
}

Future<Map<String, Object?>?> pickFoodLocation(
  BuildContext context,
  double? latitude,
  double? longitude,
) {
  final initial = latitude != null && longitude != null
      ? LatLng(latitude, longitude)
      : null;
  return Navigator.of(context)
      .push<LatLng>(
        MaterialPageRoute(builder: (_) => _LocationPicker(initial: initial)),
      )
      .then((point) => point == null ? null : describeFoodLocation(point));
}

void showFoodLocation(BuildContext context, double latitude, double longitude) {
  Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) =>
          _LocationPicker(initial: LatLng(latitude, longitude), readOnly: true),
    ),
  );
}

class _LocationPicker extends StatefulWidget {
  const _LocationPicker({this.initial, this.readOnly = false});

  final LatLng? initial;
  final bool readOnly;

  @override
  State<_LocationPicker> createState() => _LocationPickerState();
}

class _LocationPickerState extends State<_LocationPicker> {
  late LatLng? pin = widget.initial;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.readOnly ? 'Delivery pin' : 'Choose delivery pin'),
    ),
    body: Column(
      children: [
        if (!widget.readOnly)
          const Padding(
            padding: EdgeInsets.all(12),
            child: Text('Tap the map to place or move your delivery pin.'),
          ),
        Expanded(
          child: FlutterMap(
            options: MapOptions(
              initialCenter: widget.initial ?? const LatLng(7.8731, 80.7718),
              initialZoom: widget.initial == null ? 7 : 16,
              maxZoom: 19,
              onTap: widget.readOnly
                  ? null
                  : (_, point) => setState(() => pin = point),
            ),
            children: [
              TileLayer(
                urlTemplate: const String.fromEnvironment(
                  'RUVO_MAP_TILES',
                  defaultValue:
                      'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                ),
                userAgentPackageName: 'com.blackdelivery.black_delivery_app',
              ),
              if (pin case final point?)
                MarkerLayer(
                  markers: [
                    Marker(
                      point: point,
                      alignment: Alignment.topCenter,
                      child: const Icon(
                        Icons.location_pin,
                        color: Colors.deepOrange,
                        size: 36,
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
        ),
        if (!widget.readOnly)
          SafeArea(
            top: false,
            minimum: const EdgeInsets.all(12),
            child: FilledButton(
              onPressed: pin == null ? null : () => Navigator.pop(context, pin),
              child: const Text('Use this pin'),
            ),
          ),
      ],
    ),
  );
}
