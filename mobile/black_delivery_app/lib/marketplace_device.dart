import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geocoding/geocoding.dart';
import 'package:geolocator/geolocator.dart';
import 'package:image_picker/image_picker.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';

Future<String?> pickDishPhoto() async {
  final file = await ImagePicker().pickImage(
    source: ImageSource.gallery,
    maxWidth: 1000,
    maxHeight: 1000,
    imageQuality: 82,
  );
  if (file == null) return null;
  if (await file.length() > 512 * 1024) {
    throw const FormatException('Choose a photo smaller than 512 KB.');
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

Future<Map<String, Object?>> locateForFoodOrder() async {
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
  final position = await Geolocator.getCurrentPosition(
    locationSettings: const LocationSettings(
      accuracy: LocationAccuracy.high,
      timeLimit: Duration(seconds: 12),
    ),
  );
  return describeFoodLocation(LatLng(position.latitude, position.longitude));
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
              const SimpleAttributionWidget(
                source: Text('© OpenStreetMap contributors'),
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
