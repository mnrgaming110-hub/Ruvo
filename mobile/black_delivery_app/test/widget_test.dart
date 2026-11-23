import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:black_delivery_app/main.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  Future<void> configurePhoneScreen(WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(390, 844);
    tester.view.devicePixelRatio = 1.0;

    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Future<void> openScreen(
    WidgetTester tester,
    String buttonText,
  ) async {
    final button = find.text(buttonText);

    expect(button, findsOneWidget);

    await tester.ensureVisible(button);
    await tester.pumpAndSettle();

    await tester.tap(button);
    await tester.pumpAndSettle();
  }

  testWidgets('Welcome screen loads correctly',
      (WidgetTester tester) async {
    await configurePhoneScreen(tester);

    await tester.pumpWidget(const BlackDeliveryApp());
    await tester.pumpAndSettle();

    expect(find.text('Order Now'), findsOneWidget);
    expect(find.text('Become a Driver'), findsOneWidget);
  });

  testWidgets('Customer registration navigation works',
      (WidgetTester tester) async {
    await configurePhoneScreen(tester);

    await tester.pumpWidget(const BlackDeliveryApp());
    await tester.pumpAndSettle();

    await openScreen(tester, 'Order Now');

    expect(find.text('Create your account'), findsOneWidget);
  });

  testWidgets('Driver registration navigation works',
      (WidgetTester tester) async {
    await configurePhoneScreen(tester);

    await tester.pumpWidget(const BlackDeliveryApp());
    await tester.pumpAndSettle();

    await openScreen(tester, 'Become a Driver');

    expect(
      find.text('Become a delivery partner'),
      findsOneWidget,
    );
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
    expect(tester.widget<TextButton>(find.widgetWithText(TextButton, 'Resend code')).onPressed, isNull);
    await tester.tap(find.text('VERIFY'));
    await tester.pump();
    expect(find.text('Enter the 6-digit code.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
