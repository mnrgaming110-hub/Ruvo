import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:black_delivery_app/main.dart';
import 'package:black_delivery_app/food_marketplace.dart';
import 'package:black_delivery_app/ruvo_theme.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets('Delivery history survives a failed refresh and retries', (
    tester,
  ) async {
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: DriverFoodOrders(
          token: 'test-token',
          history: true,
          request: (path, {body, token}) async {
            calls++;
            if (calls == 2) throw StateError('Offline');
            return {
              'orders': [
                {
                  'id': calls == 1 ? 101 : 102,
                  'status': 'delivered',
                  'items': [],
                  'total': 350,
                },
              ],
            };
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Order #101'), findsOneWidget);
    await tester.tap(find.byTooltip('Refresh orders'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Order #101'), findsOneWidget);
    expect(find.textContaining('Could not refresh'), findsOneWidget);
    await tester.tap(find.byTooltip('Refresh orders'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Order #101'), findsNothing);
    expect(find.textContaining('Order #102'), findsOneWidget);
  });

  testWidgets('Buyer orders stay visible through a failed refresh', (
    tester,
  ) async {
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: FoodBuyerScreen(
          token: 'test-token',
          locate: () async => {},
          resolvePhotoPath: (path) => path,
          request: (path, {body, token}) async {
            if (path == '/api/food/menu') return {'items': []};
            expect(path, '/api/food/orders');
            calls++;
            if (calls == 2) throw StateError('Offline');
            return {
              'orders': [
                {'id': 18, 'status': 'pending', 'items': [], 'total': 170},
              ],
            };
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Orders'));
    await tester.pumpAndSettle();
    expect(find.text('Order #18'), findsOneWidget);
    expect(
      tester.widget<Text>(find.text('My food orders')).style?.fontFamily,
      'Plus Jakarta Sans',
    );
    await tester.tap(find.byTooltip('Refresh orders'));
    await tester.pumpAndSettle();
    expect(find.text('Order #18'), findsOneWidget);
    expect(find.textContaining('Could not refresh'), findsOneWidget);
    await tester.tap(find.byTooltip('Refresh orders'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Could not refresh'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Seller can filter orders without a delivery address', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: FoodSellerScreen(
          token: 'test-token',
          pickPhoto: () async => null,
          request: (path, {body, token}) async => {
            'orders': [
              {'id': 101, 'status': 'pending', 'total': 750, 'items': []},
              {
                'id': 102,
                'status': 'ready',
                'total': 350,
                'items': [],
                'address': 'Private customer address',
              },
            ],
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Order #101'), findsOneWidget);
    expect(find.text('Order #102'), findsOneWidget);
    expect(find.text('Private customer address'), findsNothing);
    await tester.tap(find.text('Ready · 1'));
    await tester.pumpAndSettle();
    expect(find.text('Order #101'), findsNothing);
    expect(find.text('Order #102'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  Future<void> configurePhoneScreen(WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(390, 844);
    tester.view.devicePixelRatio = 1.0;

    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  testWidgets('Dinner groups keep category, portion price and checkout ID', (
    tester,
  ) async {
    await configurePhoneScreen(tester);
    Map<String, dynamic> dish({
      required int id,
      required String category,
      required String name,
      required String portion,
      required int price,
    }) => {
      'id': id,
      'seller_id': 10,
      'pickup_group': 'sample',
      'name': '$category · $name · $portion',
      'category': category,
      'dish': name,
      'portion': portion,
      'preview_dinner': true,
      'available': true,
      'price': price,
      'sold': 0,
      'photo': '',
    };
    final items = [
      dish(
        id: 12,
        category: 'Rice',
        name: 'Chicken rice',
        portion: 'Full',
        price: 950,
      ),
      dish(
        id: 13,
        category: 'Rice',
        name: 'Chicken rice',
        portion: 'Half',
        price: 550,
      ),
      dish(
        id: 14,
        category: 'Noodles',
        name: 'Vegetable noodles',
        portion: 'Single serving',
        price: 450,
      ),
    ];
    items.last['seller_id'] = 11;
    items.last['seller_name'] = 'Noodle Kitchen';
    for (final item in items.take(2)) {
      item['seller_name'] = 'Rice Kitchen';
    }
    final pendingLocation = Completer<Map<String, Object?>>();
    Map<String, Object?>? placedOrder;
    await tester.pumpWidget(
      MaterialApp(
        home: FoodBuyerScreen(
          token: 'test-token',
          locate: () => pendingLocation.future,
          resolvePhotoPath: (path) => path,
          request: (path, {body, token}) async {
            if (path == '/api/food/menu') {
              return {
                'items': items,
                'drivers': [
                  {
                    'id': 21,
                    'name': 'Driver A',
                    'seller_ids': [10],
                    'delivery_fee': 0,
                  },
                  {
                    'id': 22,
                    'name': 'Driver B',
                    'seller_ids': [11],
                  },
                ],
              };
            }
            expect(path, '/api/food/orders');
            if (body != null) placedOrder = body;
            return {'orders': []};
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Driver A · Available'));
    await tester.pumpAndSettle();
    expect(find.text('Chicken rice'), findsOneWidget);
    expect(find.text('Vegetable noodles'), findsNothing);
    await tester.ensureVisible(find.text('Rice'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rice'));
    await tester.pumpAndSettle();
    expect(find.text('Chicken rice'), findsOneWidget);
    expect(find.text('Vegetable noodles'), findsNothing);
    expect(find.byIcon(Icons.restaurant_rounded), findsWidgets);

    await tester.tap(find.text('Half'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Add'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('View cart · 1'));
    await tester.pumpAndSettle();
    expect(find.text('Total  Rs. 550'), findsOneWidget);
    await tester.tap(find.byTooltip('Increase quantity'));
    await tester.pump();
    expect(find.text('Total  Rs. 1,100'), findsOneWidget);
    await tester.tap(find.byTooltip('Decrease quantity'));
    await tester.pump();
    expect(find.text('Total  Rs. 550'), findsOneWidget);
    expect(find.text('Finding location…'), findsNothing);
    await tester.tap(find.text('Use current location'));
    await tester.pump();
    expect(find.text('Finding location…'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), '123 Test Road');
    await tester.tap(find.text('Place order'));
    await tester.pumpAndSettle();
    expect(placedOrder?['quoted_delivery_fee'], 0);
    expect(placedOrder?['items'], [
      {'id': 13, 'quantity': 1, 'price': 550},
    ]);
    expect(placedOrder?['driver_id'], 21);
    expect(placedOrder?['address'], '123 Test Road');
    pendingLocation.complete({'address': 'Late GPS result'});
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  const sessionKey = 'ruvo_session_v1';
  const storage = FlutterSecureStorage();

  String sessionToken(Duration remaining) {
    final expiry = DateTime.now().add(remaining);
    final claims = base64Url.encode(
      utf8.encode(
        jsonEncode({
          'sub': '42',
          'sid': 'test-session',
          'exp': expiry.millisecondsSinceEpoch ~/ 1000,
        }),
      ),
    );
    return 'header.$claims.signature';
  }

  Future<void> saveSession(String token, {String role = 'driver'}) =>
      storage.write(
        key: sessionKey,
        value: jsonEncode({
          'role': role,
          'name': 'Test Account',
          'token': token,
          'refresh_token': 'old-refresh',
        }),
      );

  Future<void> openScreen(WidgetTester tester, String buttonText) async {
    final button = find.text(buttonText);

    expect(button, findsOneWidget);

    await tester.ensureVisible(button);
    await tester.pumpAndSettle();

    await tester.tap(button);
    await tester.pumpAndSettle();
  }

  testWidgets('Welcome screen loads correctly', (WidgetTester tester) async {
    await configurePhoneScreen(tester);

    await tester.pumpWidget(const BlackDeliveryApp());
    await tester.pumpAndSettle();

    expect(find.text('Order Now'), findsOneWidget);
    expect(find.text('Become a Rider'), findsOneWidget);
  });

  testWidgets('Reopening restores the session until sign-out', (tester) async {
    await configurePhoneScreen(tester);
    final expiry = DateTime.now().add(const Duration(hours: 1));
    final claims = base64Url.encode(
      utf8.encode(jsonEncode({'exp': expiry.millisecondsSinceEpoch ~/ 1000})),
    );
    const storage = FlutterSecureStorage();
    const key = 'ruvo_session_v1';
    await storage.write(
      key: key,
      value: jsonEncode({
        'role': 'driver',
        'name': 'Test Driver',
        'token': 'header.$claims.signature',
      }),
    );

    for (var launch = 0; launch < 2; launch++) {
      await tester.pumpWidget(const BlackDeliveryApp());
      await tester.pumpAndSettle();
      expect(find.text('Hello, Test Driver!'), findsOneWidget);
      if (launch == 0) await tester.pumpWidget(const SizedBox.shrink());
    }

    await tester.tap(find.byTooltip('More options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Sign out'));
    await tester.pumpAndSettle();
    expect(await storage.read(key: key), isNull);
    expect(find.text('Order Now'), findsOneWidget);
  });

  testWidgets('A lost renewal response retries the same persisted rotation', (
    tester,
  ) async {
    await configurePhoneScreen(tester);
    await saveSession(sessionToken(const Duration(minutes: -1)));
    final renewed = sessionToken(const Duration(minutes: 15));
    final rotations = <String>[];
    final logoutTokens = <String>[];

    await tester.pumpWidget(
      BlackDeliveryApp(
        sessionRequest: (path, {body, token}) async {
          if (path == '/api/auth/logout') {
            logoutTokens.add(body!['refresh_token'] as String);
            return {'success': true};
          }
          expect(path, '/api/auth/refresh');
          expect(body!['refresh_token'], 'old-refresh');
          final persisted =
              jsonDecode((await storage.read(key: sessionKey))!) as Map;
          expect(persisted['rotation_id'], body['rotation_id']);
          rotations.add(body['rotation_id'] as String);
          if (rotations.length == 1) {
            throw const RegistrationApiException('Network unavailable.');
          }
          return {
            'success': true,
            'access_token': renewed,
            'refresh_token': 'new-refresh',
            'role': 'driver',
          };
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('RUVO could not restore your session.'), findsOneWidget);
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(rotations, hasLength(2));
    expect(rotations[0], rotations[1]);
    expect(find.text('Hello, Test Account!'), findsOneWidget);
    final persisted = jsonDecode((await storage.read(key: sessionKey))!) as Map;
    expect(persisted['token'], renewed);
    expect(persisted['refresh_token'], 'new-refresh');
    expect(persisted.containsKey('rotation_id'), isFalse);
    await tester.tap(find.byTooltip('More options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Sign out'));
    await tester.pumpAndSettle();
    expect(logoutTokens, ['new-refresh']);
    expect(await storage.read(key: sessionKey), isNull);
    expect(find.text('Order Now'), findsOneWidget);
  });

  testWidgets(
    'An active API request retries once with a renewed access token',
    (tester) async {
      await configurePhoneScreen(tester);
      final original = sessionToken(const Duration(minutes: 5));
      final replacement = sessionToken(const Duration(minutes: 15));
      await saveSession(original, role: 'customer');
      final menuTokens = <String?>[];
      var refreshes = 0;
      await tester.pumpWidget(
        BlackDeliveryApp(
          sessionRequest: (path, {body, token}) async {
            if (path == '/api/auth/refresh') {
              refreshes++;
              return {
                'success': true,
                'access_token': replacement,
                'refresh_token': 'new-refresh',
                'role': 'customer',
              };
            }
            expect(path, '/api/food/menu');
            menuTokens.add(token);
            if (token == original) {
              throw const RegistrationApiException('Expired.', statusCode: 401);
            }
            return {'success': true, 'items': []};
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(menuTokens, [original, replacement]);
      expect(refreshes, 1);
      expect(find.text('RUVO Order'), findsOneWidget);
    },
  );

  testWidgets('A revoked saved session returns to sign-in', (tester) async {
    await configurePhoneScreen(tester);
    await saveSession(sessionToken(const Duration(minutes: -1)));
    await tester.pumpWidget(
      BlackDeliveryApp(
        sessionRequest: (path, {body, token}) async {
          expect(path, '/api/auth/refresh');
          throw const RegistrationApiException(
            'Session revoked.',
            statusCode: 401,
          );
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Order Now'), findsOneWidget);
    expect(await storage.read(key: sessionKey), isNull);
  });

  testWidgets('Customer registration navigation works', (
    WidgetTester tester,
  ) async {
    await configurePhoneScreen(tester);

    await tester.pumpWidget(const BlackDeliveryApp());
    await tester.pumpAndSettle();

    await openScreen(tester, 'Order Now');

    expect(find.text('Create your account'), findsOneWidget);
  });

  testWidgets('Rider registration navigation works', (
    WidgetTester tester,
  ) async {
    await configurePhoneScreen(tester);

    await tester.pumpWidget(const BlackDeliveryApp());
    await tester.pumpAndSettle();

    await openScreen(tester, 'Become a Rider');

    expect(find.text('Become a rider'), findsOneWidget);
  });

  testWidgets('OTP verification requires a six-digit code', (tester) async {
    await configurePhoneScreen(tester);
    await tester.pumpWidget(
      const MaterialApp(
        home: RegistrationCodeScreen(
          name: 'Test Customer',
          phone: '94700000000',
          role: UserRole.customer,
          resendAfter: 60,
        ),
      ),
    );
    expect(find.text('Verify your phone'), findsOneWidget);
    expect(
      find.text('Enter the 6-digit code sent on WhatsApp to +94700000000.'),
      findsOneWidget,
    );
    expect(
      tester
          .widget<TextButton>(
            find.widgetWithText(TextButton, 'Resend OTP in 60s'),
          )
          .onPressed,
      isNull,
    );
    await tester.tap(find.text('VERIFY'));
    await tester.pump();
    expect(find.text('Enter the 6-digit code.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'Both customer and rider login screens use email OTP plus contact phone',
    (tester) async {
      await configurePhoneScreen(tester);
      for (final role in [UserRole.customer, UserRole.driver]) {
        await tester.pumpWidget(
          MaterialApp(
            home: RegistrationScreen(key: ValueKey(role), role: role),
          ),
        );
        expect(find.text('Any Gmail for 6-digit OTP'), findsOneWidget);
        expect(find.text('+94'), findsOneWidget);
        expect(find.text('Password'), findsNothing);
        expect(
          find.widgetWithText(FilledButton, 'Send OTP & Create Account →'),
          findsOneWidget,
        );
      }
    },
  );

  testWidgets(
    'Rider cockpit expands new and active orders while collapsing delivered and other orders',
    (tester) async {
      await configurePhoneScreen(tester);
      await tester.pumpWidget(
        MaterialApp(
          home: DriverDashboard(
            driverName: 'Aslam',
            token: 'driver-token',
            request: (path, {body, token}) async {
              if (path == '/api/driver/availability') {
                return {'status': 'available'};
              }
              if (path == '/api/food/driver/orders') {
                return {
                  'orders': [
                    {
                      'id': 201,
                      'status': 'pending',
                      'customer_name': 'Nimal',
                      'seller_name': 'RUVO Kitchen',
                      'address': '42 Galle Rd',
                      'total': 1450,
                      'items': [],
                    },
                    {
                      'id': 202,
                      'status': 'picked_up',
                      'customer_name': 'Kamal',
                      'seller_name': 'RUVO Kitchen',
                      'address': '18 Marine Dr',
                      'total': 950,
                      'items': [],
                    },
                  ],
                };
              }
              if (path == '/api/food/driver/history') {
                return {
                  'orders': [
                    {
                      'id': 199,
                      'status': 'delivered',
                      'customer_name': 'Saman',
                      'seller_name': 'RUVO Kitchen',
                      'total': 1200,
                      'items': [],
                    },
                    {
                      'id': 198,
                      'status': 'cancelled',
                      'customer_name': 'Ruwan',
                      'seller_name': 'RUVO Kitchen',
                      'total': 600,
                      'items': [],
                    },
                  ],
                };
              }
              return {};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Style 1 Clean Pill Tabs: opens on New (1) showing Order #201
      expect(find.text('New (1)'), findsOneWidget);
      expect(find.text('Active (1)'), findsOneWidget);
      expect(find.text('Delivered (2)'), findsOneWidget);
      expect(find.text('Order #201'), findsOneWidget);
      expect(find.text('Order #202'), findsNothing);
      expect(find.text('Order #199'), findsNothing);

      // Tapping Active (1) shows Active deliveries with STOP 1 badge
      await tester.tap(find.text('Active (1)'));
      await tester.pumpAndSettle();
      expect(find.text('STOP 1 · NEXT DROP'), findsOneWidget);
      expect(find.text('Order #202'), findsOneWidget);

      // Tapping Delivered (2) shows delivered & other orders compactly
      await tester.tap(find.text('Delivered (2)'));
      await tester.pumpAndSettle();
      expect(find.text('Order #199'), findsOneWidget);
      expect(find.text('Order #198'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'Customer and rider past orders support single delete and mark-all delete',
    (tester) async {
      await configurePhoneScreen(tester);
      final deletedCalls = <Map<String, Object?>>[];
      var customerOrders = [
        {'id': 301, 'status': 'delivered', 'total': 1200, 'items': []},
        {'id': 302, 'status': 'cancelled', 'total': 850, 'items': []},
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: FoodBuyerScreen(
            token: 'customer-token',
            locate: () async => {},
            resolvePhotoPath: (p) => p,
            request: (path, {body, token}) async {
              if (path == '/api/food/menu') return {'items': []};
              if (path == '/api/food/orders/delete') {
                deletedCalls.add(body!);
                if (body['delete_all'] == true) {
                  customerOrders = [];
                } else {
                  final ids = (body['order_ids'] as List).cast<int>();
                  customerOrders = customerOrders
                      .where((o) => !ids.contains(o['id']))
                      .toList();
                }
                return {'success': true};
              }
              return {'orders': customerOrders};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Orders'));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('Past'));
      await tester.pumpAndSettle();

      // Single delete on order #301
      await tester.tap(find.byTooltip('Delete order').first);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();
      expect(deletedCalls.last, {'order_ids': [301]});
      expect(find.text('Order #301'), findsNothing);
      expect(find.text('Order #302'), findsOneWidget);

      // Mark all & delete remaining
      await tester.tap(find.text('Mark all'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete (1)'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();
      expect(deletedCalls.last, {'delete_all': true});
      expect(find.text('No past orders yet.'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();

      // Rider side single + mark-all delete
      final riderDeletedCalls = <Map<String, Object?>>[];
      var riderHistory = [
        {
          'id': 401,
          'status': 'delivered',
          'customer_name': 'Saman',
          'seller_name': 'Kitchen',
          'total': 1100,
          'items': [],
        },
        {
          'id': 402,
          'status': 'delivered',
          'customer_name': 'Nimal',
          'seller_name': 'Kitchen',
          'total': 900,
          'items': [],
        },
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: DriverDashboard(
            driverName: 'Aslam',
            token: 'driver-token',
            request: (path, {body, token}) async {
              if (path == '/api/driver/availability') {
                return {'status': 'available'};
              }
              if (path == '/api/food/driver/orders') return {'orders': []};
              if (path == '/api/food/driver/history') {
                return {'orders': riderHistory};
              }
              if (path == '/api/food/driver/orders/delete') {
                riderDeletedCalls.add(body!);
                if (body['delete_all'] == true) {
                  riderHistory = [];
                } else {
                  final ids = (body['order_ids'] as List).cast<int>();
                  riderHistory = riderHistory
                      .where((o) => !ids.contains(o['id']))
                      .toList();
                }
                return {'success': true};
              }
              return {};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delivered (2)'));
      await tester.pumpAndSettle();

      // Single delete on rider order #401
      await tester.tap(find.byTooltip('Delete order').first);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();
      expect(riderDeletedCalls.last, {'order_ids': [401]});
      expect(find.text('Order #401'), findsNothing);
      expect(find.text('Order #402'), findsOneWidget);

      // Mark all & delete on rider side
      await tester.tap(find.text('Mark all'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete (1)'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();
      expect(riderDeletedCalls.last, {'delete_all': true});
      expect(find.text('No completed deliveries yet.'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test('cleanRuvoDishName strips category prefix and Single serving', () {
    expect(
      cleanRuvoDishName('Parotta and curry · 2 Parotta · Single serving'),
      '2 Parotta',
    );
    expect(
      cleanRuvoDishName('Kotthu · Chicken Kotthu · Full'),
      'Chicken Kotthu (Full)',
    );
    expect(
      cleanRuvoDishName('Pittu, rotti and noodles · Egg Rotti · Single serving'),
      'Egg Rotti',
    );
    expect(cleanRuvoDishName('Rice'), 'Rice');
  });

  testWidgets('Customer cannot order from an offline or busy rider', (
    tester,
  ) async {
    await configurePhoneScreen(tester);
    await tester.pumpWidget(
      MaterialApp(
        home: FoodBuyerScreen(
          token: 'customer-token',
          locate: () async => {},
          resolvePhotoPath: (p) => p,
          request: (path, {body, token}) async {
            return {
              'drivers': [
                {
                  'id': 7,
                  'name': 'Hasny',
                  'seller_ids': [2],
                  'availability': 'emergency_off',
                },
              ],
              'items': [
                {
                  'id': 11,
                  'seller_id': 2,
                  'seller_name': 'Dinner Spot',
                  'name': '2 Parotta',
                  'price': 400,
                  'available': true,
                  'sold': 5,
                  'pickup_group': 'main',
                },
              ],
            };
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Tap the offline rider pill
    await tester.tap(find.text('Hasny · Offline'));
    await tester.pumpAndSettle();
    expect(
      find.text('Hasny is currently Offline and cannot accept orders.'),
      findsOneWidget,
    );

    // Offline rider hides Add button and shows Offline badge
    expect(find.text('Offline'), findsOneWidget);
    expect(find.byTooltip('Add'), findsNothing);
    expect(find.textContaining('View cart'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'Style 2 My Combos supports per-rider add, edit, and 1-tap direct order',
    (tester) async {
      await configurePhoneScreen(tester);
      final placedOrders = <Map<String, Object?>>[];
      await tester.pumpWidget(
        MaterialApp(
          home: FoodBuyerScreen(
            token: 'combo-test-token',
            locate: () async => {},
            resolvePhotoPath: (p) => p,
            request: (path, {body, token}) async {
              if (path == '/api/food/orders') {
                placedOrders.add(body!);
                return {'success': true, 'order': {'id': 777}};
              }
              return {
                'drivers': [
                  {
                    'id': 10,
                    'name': 'Hasny',
                    'seller_ids': [11],
                    'availability': 'available',
                  },
                  {
                    'id': 5,
                    'name': 'Husny',
                    'seller_ids': [1],
                    'availability': 'available',
                  },
                ],
                'items': [
                  {
                    'id': 152,
                    'seller_id': 11,
                    'seller_name': "Hasny's Menu",
                    'name': 'Parotta and curry · 2 Parotta · Single serving',
                    'price': 120,
                    'available': true,
                    'sold': 5,
                    'pickup_group': 'hasny',
                  },
                  {
                    'id': 178,
                    'seller_id': 11,
                    'seller_name': "Hasny's Menu",
                    'name': 'Pittu, rotti and noodles · 15. Beef rotti · Single serving',
                    'price': 140,
                    'available': true,
                    'sold': 3,
                    'pickup_group': 'hasny',
                  },
                  {
                    'id': 8,
                    'seller_id': 1,
                    'seller_name': 'RUVO Dinner Kitchen',
                    'name': 'Kotthu · Beef Kotthu · Full',
                    'price': 1100,
                    'available': true,
                    'sold': 10,
                    'pickup_group': 'husny',
                  },
                ],
              };
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Select Hasny and open Combos tab in bottom dock
      await tester.tap(find.text('Hasny · Available'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Combos'));
      await tester.pumpAndSettle();
      expect(find.text("Hasny's Combos"), findsOneWidget);

      // Create new combo for Hasny
      await tester.tap(find.text('New combo'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Combo name'),
        'My Usual Dinner',
      );
      await tester.enterText(
        find.widgetWithText(
          TextField,
          'Delivery address for 1-tap order (optional)',
        ),
        '12 Galle Rd, Colombo',
      );
      await tester.ensureVisible(find.byTooltip('Add to combo').first);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Add to combo').first);
      await tester.pumpAndSettle();
      await tester.drag(find.byType(ListView), const Offset(0, -250));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Add to combo').at(1));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('Save combo'));
      await tester.pumpAndSettle();

      expect(find.text('My Usual Dinner'), findsOneWidget);
      expect(find.text('1× 2 Parotta + 1× Beef rotti'), findsOneWidget);

      // Switching to Husny hides Hasny's combo (per-rider isolation)
      await tester.tap(find.text('Husny · Available'));
      await tester.pumpAndSettle();
      expect(find.text('My Usual Dinner'), findsNothing);

      // Switch back to Hasny and 1-tap Order directly (nothing in between!)
      await tester.tap(find.text('Hasny · Available'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Order now'));
      await tester.pumpAndSettle();

      expect(placedOrders.length, 1);
      expect(placedOrders.first['driver_id'], 10);
      expect(placedOrders.first['address'], '12 Galle Rd, Colombo');
      expect(placedOrders.first['note'], '1 parcel');
      expect((placedOrders.first['items'] as List).length, 2);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test('ruvoUri always resolves to a valid server URL even without dart-define', () {
    final uri = ruvoUri('/api/auth/request-otp');
    expect(uri.scheme, 'https');
    expect(uri.host, isNotEmpty);
    expect(uri.path, '/api/auth/request-otp');
  });

  testWidgets('Hot Deals carousel renders cleanly on narrow 360px phone screen without overflow', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final futureExpiry = DateTime.now()
        .toUtc()
        .add(const Duration(hours: 3, minutes: 45))
        .toIso8601String();
    await tester.pumpWidget(
      MaterialApp(
        home: FoodBuyerScreen(
          token: 'customer',
          locate: () async => {},
          resolvePhotoPath: (path) => path,
          request: (path, {body, token}) async {
            if (path == '/api/food/menu') {
              return {
                'drivers': [
                  {
                    'id': 1,
                    'name': 'Husny',
                    'status': 'available',
                    'seller_ids': [5],
                  },
                ],
                'items': [
                  {
                    'id': 101,
                    'seller_id': 5,
                    'seller_name': 'Husny Menu',
                    'name': 'Fried Rice · Chicken Fried Rice · Full',
                    'price': 1000,
                    'original_price': 1040,
                    'offer_label': "Today's Offer",
                    'offer_expires_at': futureExpiry,
                    'photo': '',
                    'available': true,
                    'sold': 5,
                  },
                  {
                    'id': 102,
                    'seller_id': 5,
                    'seller_name': 'Husny Menu',
                    'name': 'Biriyani · Family Chicken Sawan · Full',
                    'price': 12500,
                    'original_price': 15000,
                    'offer_label': 'Flash Deal',
                    'offer_expires_at': futureExpiry,
                    'photo': '',
                    'available': true,
                    'sold': 2,
                  },
                ],
              };
            }
            return {'success': true, 'orders': []};
          },
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.takeException(), isNull);
    expect(find.text('Hot Deals'), findsOneWidget);
    expect(find.text('Rs. 1000'), findsWidgets);
    expect(find.text('Rs. 1040'), findsWidgets);
    expect(find.text('Grab +'), findsWidgets);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'Guest browse-first mode renders live menu on 360px phone and triggers Sign In cleanly',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var signInTriggered = false;
      String? capturedMenuToken = 'sentinel';
      await tester.pumpWidget(
        MaterialApp(
          home: FoodBuyerScreen(
            token: '',
            locate: () async => {'address': 'Colombo'},
            resolvePhotoPath: (p) => p,
            onSignInRequested: () => signInTriggered = true,
            request: (path, {body, token}) async {
              if (path == '/api/food/menu') {
                capturedMenuToken = token;
                return {
                  'drivers': [
                    {
                      'id': 1,
                      'name': 'Husny',
                      'availability': 'available',
                      'seller_ids': [5],
                      'delivery_fee': 250,
                    },
                  ],
                  'items': [
                    {
                      'id': 201,
                      'seller_id': 5,
                      'seller_name': 'Husny Menu',
                      'name': 'Kotthu · Chicken Kottu · Normal',
                      'price': 700,
                      'original_price': 730,
                      'offer_label': 'Hot Deal',
                      'photo': '',
                      'available': true,
                      'sold': 8,
                    },
                  ],
                };
              }
              return {'success': true};
            },
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.takeException(), isNull);
      expect(capturedMenuToken, isNull);
      expect(find.text('Sign In'), findsOneWidget);
      await tester.tap(find.text('Sign In'));
      await tester.pump();
      expect(signInTriggered, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'Guest opening a shared rider link (?rider=id) sees only that rider menu and hides rival riders',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: FoodBuyerScreen(
            token: '',
            lockedDriverId: 2,
            locate: () async => {'address': 'Colombo'},
            resolvePhotoPath: (p) => p,
            request: (path, {body, token}) async {
              if (path == '/api/food/menu') {
                return {
                  'drivers': [
                    {
                      'id': 1,
                      'name': 'RivalRider',
                      'availability': 'available',
                      'seller_ids': [10],
                      'delivery_fee': 250,
                    },
                    {
                      'id': 2,
                      'name': 'Husny',
                      'availability': 'available',
                      'seller_ids': [20],
                      'delivery_fee': 250,
                    },
                  ],
                  'items': [
                    {
                      'id': 301,
                      'seller_id': 10,
                      'seller_name': 'Rival Kitchen',
                      'name': 'Kotthu · Rival Special · Normal',
                      'price': 900,
                      'photo': '',
                      'available': true,
                      'sold': 1,
                    },
                    {
                      'id': 302,
                      'seller_id': 20,
                      'seller_name': 'Husny Menu',
                      'name': 'Kotthu · Husny Chicken Kottu · Normal',
                      'price': 700,
                      'photo': '',
                      'available': true,
                      'sold': 9,
                    },
                  ],
                };
              }
              return {'success': true};
            },
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.takeException(), isNull);
      expect(find.textContaining('Husny Chicken Kottu'), findsOneWidget);
      expect(find.textContaining('Rival Special'), findsNothing);
      expect(find.textContaining('RivalRider'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'Scrolled category pill stays visible on tap and tapping dish card opens full Dish Details sheet on 360px phone',
    (tester) async {
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const longComboName = 'Combo 1 - 2 Parotta + Half Chicken Curry + Gravy';
      await tester.pumpWidget(
        MaterialApp(
          theme: buildRuvoTheme(),
          home: FoodBuyerScreen(
            token: '',
            resolvePhotoPath: (p) => p,
            locate: () async => const <String, Object?>{},
            request: (path, {body, method, token}) async {
              if (path == '/api/food/menu') {
                return {
                  'drivers': [
                    {
                      'id': 5,
                      'name': 'Husny',
                      'availability': 'available',
                      'seller_ids': [1],
                    },
                  ],
                  'items': [
                    for (final entry in const [
                      ('Combos & Packs', longComboName, 'Combo', 270, 1),
                      ('Curries', 'Beef Curry', 'Full', 420, 2),
                      ('Fried Rice', 'Egg Fried Rice', 'Normal', 650, 3),
                      ('Hoppers', 'Egg Hopper', 'Single serving', 120, 4),
                      ('Kottu', 'Chicken Kottu', 'Normal', 730, 5),
                      ('Parotta & Curry', '3 Parotta', 'Single serving', 180, 6),
                      ('Dolphin Kottu', 'Beef Dolphin Kottu', 'Normal', 950, 7),
                    ])
                      {
                        'id': entry.$5,
                        'seller_id': 1,
                        'seller_name': 'RUVO Dinner Kitchen',
                        'name': '${entry.$1} · ${entry.$2} · ${entry.$3}',
                        'preview_dinner': true,
                        'category': entry.$1,
                        'dish': entry.$2,
                        'portion': entry.$3,
                        'price': entry.$4,
                        'photo': '',
                        'available': true,
                        'sold': 1,
                      },
                  ],
                };
              }
              return {'success': true};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Tap long combo card -> Dish Details bottom sheet opens with full untruncated name + Add to cart
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -320));
      await tester.pumpAndSettle();
      await tester.tap(find.text(longComboName));
      await tester.pumpAndSettle();
      expect(find.text('Add to cart'), findsOneWidget);
      Navigator.of(tester.element(find.text('Add to cart'))).pop();
      await tester.pumpAndSettle();

      // 2. Scroll back up, scroll right in category bar, tap far-right Dolphin Kottu -> pill stays visible & filters dishes
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 360));
      await tester.pumpAndSettle();
      final dolphinPill = find.descendant(
        of: find.byKey(const PageStorageKey<String>('ruvo_cat_bar')),
        matching: find.text('Dolphin Kottu'),
      );
      await tester.ensureVisible(dolphinPill);
      await tester.pumpAndSettle();
      await tester.tap(dolphinPill);
      await tester.pumpAndSettle();
      expect(dolphinPill, findsOneWidget);
      expect(find.text('Beef Dolphin Kottu'), findsOneWidget);
      expect(find.text('Beef Curry'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'Sign In and Sign Up submit button is unclipped on compact 360x640 screen, locks while sending, and counts down on 429 / resend',
    (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var sendCalls = 0;
      var throwRateLimit = false;
      Completer<({int resendAfter, String channel})>? pendingSend;

      await tester.pumpWidget(
        MaterialApp(
          home: RegistrationScreen(
            role: UserRole.customer,
            requestEmailCode: (name, email, phone, role, {mode = 'auto'}) {
              sendCalls++;
              if (throwRateLimit) {
                return Future.error(
                  const RegistrationApiException(
                    'Too many requests. Please wait 25s and try again.',
                    statusCode: 429,
                    retryAfterSeconds: 25,
                  ),
                );
              }
              pendingSend = Completer<({int resendAfter, String channel})>();
              return pendingSend!.future;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Sign Up mode button fits completely inside 360x640 viewport without clipping
      final signUpBtn = find.widgetWithText(
        FilledButton,
        'Send OTP & Create Account →',
      );
      expect(signUpBtn, findsOneWidget);
      final signUpRect = tester.getRect(signUpBtn);
      expect(signUpRect.bottom, lessThanOrEqualTo(640.0));
      expect(signUpRect.top, greaterThanOrEqualTo(0.0));

      // 2. Switch to Sign In mode -> button fits completely inside 360x640 viewport
      await tester.tap(find.text('Sign In'));
      await tester.pumpAndSettle();
      final signInBtn = find.widgetWithText(
        FilledButton,
        'Send OTP & Sign In →',
      );
      expect(signInBtn, findsOneWidget);
      final signInRect = tester.getRect(signInBtn);
      expect(signInRect.bottom, lessThanOrEqualTo(640.0));

      // Fill phone + email and tap Send OTP -> button locks ('Sending OTP…') preventing double-taps
      final fields = find.byType(TextFormField);
      await tester.enterText(fields.at(0), '714253922');
      await tester.enterText(fields.at(1), 'mnrgaming11.0@gmail.com');
      await tester.tap(signInBtn);
      await tester.pump();

      expect(sendCalls, 1);
      final lockedBtn = find.widgetWithText(FilledButton, 'Sending OTP…');
      expect(lockedBtn, findsOneWidget);
      expect(tester.widget<FilledButton>(lockedBtn).onPressed, isNull);

      // Complete OTP send -> navigates to RegistrationCodeScreen with live 30s countdown
      pendingSend!.complete((resendAfter: 30, channel: 'email'));
      await tester.pumpAndSettle();

      expect(find.text('Verify your email'), findsOneWidget);
      final resend30 = find.widgetWithText(TextButton, 'Resend OTP in 30s');
      expect(resend30, findsOneWidget);
      expect(tester.widget<TextButton>(resend30).onPressed, isNull);

      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Resend OTP in 29s'), findsOneWidget);

      await tester.pump(const Duration(seconds: 29));
      final resendReady = find.widgetWithText(TextButton, 'Resend OTP');
      expect(resendReady, findsOneWidget);
      expect(tester.widget<TextButton>(resendReady).onPressed, isNotNull);

      // Pop back, simulate 429 rate-limit response -> inline error visible, button not clipped, live 25s countdown active
      await tester.tap(find.text('Wrong phone number or email? Edit'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextFormField).at(1),
        'other@gmail.com',
      );
      await tester.pump();
      throwRateLimit = true;
      await tester.tap(
        find.widgetWithText(FilledButton, 'Send OTP & Sign In →'),
      );
      await tester.pump();

      expect(
        find.text('Too many requests. Please wait 25s and try again.'),
        findsOneWidget,
      );
      final cooldownBtn = find.widgetWithText(
        FilledButton,
        'Resend OTP in 25s',
      );
      expect(cooldownBtn, findsOneWidget);
      expect(tester.widget<FilledButton>(cooldownBtn).onPressed, isNull);
      expect(tester.getRect(cooldownBtn).bottom, lessThanOrEqualTo(640.0));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'Menu search ("ko", "kottu", "roti") searches across all categories, hides floating bottom bar during search focus, and restores selection on clear',
    (tester) async {
      // Unit verification of bidirectional Sri Lankan spelling normalization
      expect(
        normalizeRuvoMenuSearch('Chicken Kotthu'),
        normalizeRuvoMenuSearch('chicken kottu'),
      );
      expect(
        normalizeRuvoMenuSearch('Beef Rotti'),
        normalizeRuvoMenuSearch('beef roti'),
      );
      expect(
        normalizeRuvoMenuSearch('3 Parotta'),
        normalizeRuvoMenuSearch('3 parota'),
      );

      tester.view.physicalSize = const Size(360, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildRuvoTheme(),
          home: FoodBuyerScreen(
            token: '',
            resolvePhotoPath: (p) => p,
            locate: () async => const <String, Object?>{},
            request: (path, {body, method, token}) async {
              if (path == '/api/food/menu') {
                return {
                  'drivers': [
                    {
                      'id': 13,
                      'name': 'Husnyyyy',
                      'availability': 'available',
                      'seller_ids': [1],
                    },
                  ],
                  'items': [
                    for (final entry in const [
                      ('Curries', 'Chicken Curry', 'Half', 170, 101),
                      (
                        'String Hoppers',
                        'Chicken String Hopper Kotthu',
                        'Normal',
                        750,
                        102,
                      ),
                      ('Kotthu', 'Veg Kotthu', 'Normal', 350, 103),
                      (
                        'Pittu, Rotti & Noodles',
                        'Beef Rotti',
                        'Portion',
                        120,
                        104,
                      ),
                    ])
                      {
                        'id': entry.$5,
                        'seller_id': 1,
                        'seller_name': 'Husnyyyy Kitchen',
                        'name': '${entry.$1} · ${entry.$2} · ${entry.$3}',
                        'preview_dinner': true,
                        'category': entry.$1,
                        'dish': entry.$2,
                        'portion': entry.$3,
                        'price': entry.$4,
                        'photo': '',
                        'available': true,
                        'sold': 1,
                      },
                  ],
                };
              }
              return {'success': true};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Floating bottom dock is visible before search focus
      expect(find.text('Combos'), findsOneWidget);

      // Select 'Curries' category -> only Chicken Curry is shown
      final curriesPill = find.descendant(
        of: find.byKey(const PageStorageKey<String>('ruvo_cat_bar')),
        matching: find.text('Curries'),
      );
      await tester.ensureVisible(curriesPill);
      await tester.tap(curriesPill);
      await tester.pumpAndSettle();
      expect(find.text('Chicken Curry'), findsOneWidget);
      expect(find.text('Veg Kotthu'), findsNothing);
      expect(find.text('Chicken String Hopper Kotthu'), findsNothing);

      // Add Chicken Curry to cart so the orange 'View cart' CTA is active
      await tester.tap(find.byIcon(Icons.add_rounded).first);
      await tester.pumpAndSettle();
      expect(find.textContaining('View cart'), findsOneWidget);

      // Focus search box and type "ko" -> floating bottom bar + View cart CTA hide,
      // and search matches across ALL categories (not restricted to Curries!)
      final searchField = find.widgetWithText(
        TextField,
        'Search kottu, rice, curry…',
      );
      await tester.tap(searchField);
      await tester.enterText(searchField, 'ko');
      await tester.pumpAndSettle();

      expect(find.text('No dishes match your search.'), findsNothing);
      expect(find.text('Chicken String Hopper Kotthu'), findsOneWidget);
      expect(find.text('Veg Kotthu'), findsOneWidget);
      expect(find.text('Chicken Curry'), findsNothing);
      // Floating bottom dock & orange View cart CTA are hidden while mobile search is focused
      expect(find.text('Combos'), findsNothing);
      expect(find.textContaining('View cart'), findsNothing);

      // Typing "kottu" (and uppercase "KOTTU") matches "Kotthu" dishes
      await tester.enterText(searchField, 'KOTTU');
      await tester.pumpAndSettle();
      expect(find.text('Chicken String Hopper Kotthu'), findsOneWidget);
      expect(find.text('Veg Kotthu'), findsOneWidget);

      // Typing "roti" matches "Beef Rotti"
      await tester.enterText(searchField, 'roti');
      await tester.pumpAndSettle();
      expect(find.text('Beef Rotti'), findsOneWidget);
      expect(find.text('Veg Kotthu'), findsNothing);

      // Clearing search via the Clear button restores the previous 'Curries' category selection
      await tester.tap(find.byTooltip('Clear search'));
      await tester.pumpAndSettle();
      expect(find.text('Chicken Curry'), findsOneWidget);
      expect(find.text('Veg Kotthu'), findsNothing);

      // Switching to 'All', searching "ko", and clearing restores all dishes + bottom bar on unfocus
      final allPill = find.descendant(
        of: find.byKey(const PageStorageKey<String>('ruvo_cat_bar')),
        matching: find.text('All'),
      );
      await tester.ensureVisible(allPill);
      await tester.tap(allPill);
      await tester.pumpAndSettle();
      expect(find.text('Chicken Curry'), findsOneWidget);
      expect(find.text('Veg Kotthu'), findsOneWidget);

      await tester.tap(searchField);
      await tester.enterText(searchField, 'ko');
      await tester.pumpAndSettle();
      expect(find.text('Chicken Curry'), findsNothing);

      await tester.enterText(searchField, '');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();

      expect(find.text('Chicken Curry'), findsOneWidget);
      expect(find.text('Veg Kotthu'), findsOneWidget);
      expect(find.text('Combos'), findsOneWidget);
      expect(find.textContaining('View cart'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'Dish Details sheet shows immediate Checkout CTA after adding item and shows rider menu heading on 360px phone',
    (tester) async {
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var signInTriggered = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildRuvoTheme(),
          home: FoodBuyerScreen(
            token: '',
            initialDriverId: 5,
            onSignInRequested: () => signInTriggered = true,
            resolvePhotoPath: (p) => p,
            locate: () async => const <String, Object?>{},
            request: (path, {body, method, token}) async {
              if (path == '/api/food/menu') {
                return {
                  'drivers': [
                    {
                      'id': 5,
                      'name': 'Husny',
                      'availability': 'available',
                      'delivery_fee': 250,
                      'seller_ids': [9],
                    },
                  ],
                  'items': [
                    {
                      'id': 452,
                      'seller_id': 9,
                      'seller_name': 'RUVO Dinner Kitchen',
                      'name': 'Parotta & Curry · 2 Parotta with Curry · Standard',
                      'preview_dinner': true,
                      'category': 'Parotta & Curry',
                      'dish': '2 Parotta with Curry',
                      'portion': 'Standard',
                      'price': 120,
                      'photo': '',
                      'available': true,
                      'sold': 1,
                    },
                  ],
                };
              }
              return {'success': true};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Shared rider link shows "Husny's Menu" instead of generic "RUVO Dinner Kitchen"
      expect(find.text("Husny's Menu"), findsOneWidget);
      expect(find.text('RUVO Dinner Kitchen'), findsNothing);

      // Tap dish card to open Dish Details modal sheet
      await tester.tap(find.text('2 Parotta with Curry'));
      await tester.pumpAndSettle();

      // Tap "Add to cart" inside Dish Details sheet
      await tester.tap(find.text('Add to cart'));
      await tester.pumpAndSettle();

      // Checkout CTA appears immediately inside the sheet without needing to dismiss it
      final checkoutCta = find.textContaining('Sign in to Checkout · 1');
      expect(checkoutCta, findsOneWidget);
      await tester.tap(checkoutCta);
      await tester.pumpAndSettle();

      expect(signInTriggered, isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
