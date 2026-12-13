import 'package:black_delivery_app/widgets/ruvo_onboarding_checklist.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('Onboarding checklist renders cleanly on 360px phone and dismisses',
      (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    var dismissed = false;
    var tappedStep = false;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: RuvoOnboardingChecklistCard(
              onDismiss: () => dismissed = true,
              steps: [
                const RuvoOnboardingStep(
                  title: 'Go Available for orders',
                  subtitle: 'Customers only see available riders',
                  completed: true,
                ),
                RuvoOnboardingStep(
                  title: 'Add or scan your menu',
                  subtitle: 'Snap a price list photo or add dishes',
                  completed: false,
                  onTap: () => tappedStep = true,
                ),
                const RuvoOnboardingStep(
                  title: 'Share your live menu on WhatsApp',
                  subtitle: 'Get your first orders in 2 minutes',
                  completed: false,
                ),
              ],
            ),
          ),
        ),
      ),
    );

    expect(find.text("Let's get started!"), findsOneWidget);
    expect(find.text('1/3'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Add or scan your menu'));
    expect(tappedStep, isTrue);

    await tester.tap(find.byTooltip('Dismiss checklist'));
    expect(dismissed, isTrue);
  });
}
