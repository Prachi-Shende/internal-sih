import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:travara/screens/onboarding_screen.dart';

void main() {
  testWidgets(
    'onboarding and its entry button render without network artwork',
    (tester) async {
      await tester.pumpWidget(const MaterialApp(home: OnboardingScreen()));
      await tester.pumpAndSettle();
      expect(find.text('Your Journey\nBegins Here'), findsOneWidget);
      expect(
        find.widgetWithText(ElevatedButton, 'Get Started'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
