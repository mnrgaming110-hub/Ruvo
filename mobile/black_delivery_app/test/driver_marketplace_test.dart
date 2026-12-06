import 'dart:async';

import 'package:black_delivery_app/driver_marketplace.dart';
import 'package:black_delivery_app/food_marketplace.dart';
import 'package:black_delivery_app/marketplace_device.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('Pickup location fills an editable address', (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    final pending = Completer<Map<String, Object?>>();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              TextField(controller: controller),
              UseCurrentPickupLocation(
                controller: controller,
                enabled: true,
                locate: () => pending.future,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.text('Use current location'));
    await tester.pump();
    expect(find.text('Finding location…'), findsOneWidget);
    pending.complete({'address': 'Colombo, 6JRXWV8G+X2', 'approximate': true});
    await tester.pumpAndSettle();
    expect(controller.text, 'Colombo, 6JRXWV8G+X2');
    expect(find.textContaining('Add the street'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '12 Lake Road, Colombo');
    expect(controller.text, '12 Lake Road, Colombo');
  });

  testWidgets('Pickup keeps usable coordinates and protects typed addresses', (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    var request = Completer<Map<String, Object?>>();
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: UseCurrentPickupLocation(
      controller: controller, enabled: true, locate: () => request.future,
    ))));
    Future<void> locate(Map<String, Object?> result, {String? edit}) async {
      request = Completer<Map<String, Object?>>();
      await tester.tap(find.text('Use current location'));
      if (edit != null) controller.text = edit;
      request.complete(result);
      await tester.pumpAndSettle();
    }
    await locate({'latitude': 91, 'longitude': 80});
    expect(controller.text, isEmpty);
    await locate({'latitude': 6.91, 'longitude': 79.84, 'address': ' '});
    expect(controller.text, '6.910000, 79.840000');
    await locate({'latitude': 6.92, 'longitude': 79.85});
    expect(controller.text, '6.920000, 79.850000');
    controller.text = 'Kitchen entrance';
    await locate({'latitude': 6.91, 'longitude': 79.84});
    expect(controller.text, 'Kitchen entrance');
    await locate({'address': 'Old street'}, edit: 'New street');
    expect(controller.text, 'New street');
  });

  testWidgets('Stop waits for the active location update then sends OFF', (
    tester,
  ) async {
    final active = Completer<Map<String, dynamic>>();
    final updates = <Map<String, Object?>>[];
    var positions = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DriverLiveLocationControl(
            token: 'driver',
            orderId: 42,
            locate: () async {
              positions++;
              return {'latitude': 6.9, 'longitude': 79.9};
            },
            request: (path, {body, token}) async {
              expect(path, '/api/food/driver/orders/42/location');
              expect(token, 'driver');
              updates.add(body!);
              if (body['enabled'] == true) return active.future;
              return {'success': true, 'enabled': false};
            },
          ),
        ),
      ),
    );
    expect(positions, 0);
    await tester.tap(find.text('Share live location'));
    await tester.pump();
    expect(updates, [
      {'enabled': true, 'latitude': 6.9, 'longitude': 79.9},
    ]);
    await tester.tap(find.text('Stop sharing location'));
    await tester.pump();
    expect(updates, hasLength(1));
    active.complete({'success': true, 'enabled': true});
    await tester.pumpAndSettle();
    expect(updates.last, {'enabled': false});
    await tester.pump(const Duration(seconds: 45));
    expect(updates, hasLength(2));
    expect(positions, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Driver can toggle an assigned dish and save typed food', (
    tester,
  ) async {
    var available = true;
    Map<String, Object?>? created;
    await tester.pumpWidget(
      MaterialApp(
        home: DriverCatalogScreen(
          token: 'driver',
          pickPhoto: () async => null,
          resolvePhotoPath: (path) => path,
          request: (path, {body, token}) async {
            expect(token, 'driver');
            if (path == '/api/food/driver/menu/10/availability') {
              available = body!['available'] as bool;
              return {'success': true};
            }
            if (body != null) {
              expect(path, '/api/food/driver/menu');
              created = body;
              return {'success': true, 'id': 11};
            }
            expect(path, '/api/food/driver/menu?compact_photos=true');
            return {
              'sellers': [
                {'id': 5, 'name': 'Test Kitchen'},
              ],
              'items': [
                {
                  'id': 10,
                  'seller_id': 5,
                  'seller_name': 'Test Kitchen',
                  'name': 'Rice',
                  'price': 500,
                  'photo': '',
                  'pickup_address': '123 Market Road',
                  'available': available,
                },
              ],
            };
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(find.textContaining('Sold out'), findsOneWidget);
    await tester.tap(find.text('Add food'));
    await tester.pumpAndSettle();
    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), 'Vegetable noodles');
    await tester.enterText(fields.at(1), '400');
    await tester.ensureVisible(find.text('Save food'));
    await tester.tap(find.text('Save food'));
    await tester.pumpAndSettle();
    expect(created, {
      'seller_id': 5,
      'name': 'Vegetable noodles',
      'price': 400,
      'pickup_address': '123 Market Road',
      'available': true,
    });
  });

  testWidgets('Buyer menu refresh keeps sold-out food visible', (tester) async {
    var available = true;
    await tester.pumpWidget(
      MaterialApp(
        home: FoodBuyerScreen(
          token: 'customer',
          locate: () async => {},
          resolvePhotoPath: (path) => path,
          request: (path, {body, token}) async {
            expect(path, '/api/food/menu');
            return {
              'items': [
                {
                  'id': 10,
                  'name': 'Rice',
                  'price': 500,
                  'photo': '',
                  'available': available,
                  'sold': 0,
                },
              ],
            };
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('Add'), findsOneWidget);
    available = false;
    await tester.pump(const Duration(seconds: 15));
    await tester.pumpAndSettle();
    expect(find.text('Rice'), findsOneWidget);
    expect(find.text('Rs. 500'), findsOneWidget);
    expect(find.text('SOLD OUT'), findsOneWidget);
    expect(find.byTooltip('Add'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
