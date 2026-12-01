// Home v2 (2026-11-30): the orb as a lit sphere, the living orb on Home, and
// cards with depth. They are decoration: these tests pin the sizes the layout
// relies on, that nothing moves when the system asks for less motion, and
// that screen readers and taps pass them by.
import 'package:cravera/widgets/cravera_logo.dart';
import 'package:cravera/widgets/floating_cards.dart';
import 'package:cravera/widgets/living_orb.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// [child] in the middle of a phone screen; [still] is the system's "less motion" setting.
Widget _host(Widget child, {bool still = false}) => MaterialApp(
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: still),
          child: Scaffold(body: Center(child: child)),
        ),
      ),
    );

void main() {
  testWidgets('the sphere draws at every size the app uses, resting and thinking, and stays that size', (tester) async {
    // The chat header, the short-phone Home, sign-in, Home, the loading screen.
    for (final size in [36.0, 64.0, 92.0, 108.0, 112.0]) {
      for (final thinking in [false, true]) {
        await tester.pumpWidget(_host(CraveraLogo(size: size, thinking: thinking)));
        // Through a full turn, so every layer is drawn at more than one angle.
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 1700));
        }
        expect(tester.takeException(), isNull, reason: '$size, thinking $thinking');
        expect(tester.getSize(find.byType(CraveraLogo)), Size.square(size));
      }
    }
  });

  testWidgets('the living orb takes the height the old rings did, at both of Home\'s sizes', (tester) async {
    for (final size in [108.0, 64.0]) {
      await tester.pumpWidget(_host(LivingOrb(size: size)));
      await tester.pump(const Duration(seconds: 2));
      expect(tester.takeException(), isNull);
      final box = tester.getSize(find.byType(LivingOrb));
      expect(box, LivingOrb.extent(size));
      // The rings before it were a square of 1.7 times the orb: Home's layout keeps its place.
      expect(box.height, closeTo(size * 1.7, 0.01));
      // Narrower than the narrowest phone's content width (320 dp less the page's padding).
      expect(box.width, lessThanOrEqualTo(280));
      expect(tester.getSize(find.byType(CraveraLogo)), Size.square(size));
    }
  });

  testWidgets('in a space narrower than its orbits the living orb shrinks to fit and stays centred (local Codex on #65)', (tester) async {
    await tester.pumpWidget(_host(const SizedBox(width: 200, child: LivingOrb(size: 108))));
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
    final orb = tester.getRect(find.byType(LivingOrb));
    expect(orb.width, lessThanOrEqualTo(200));
    // The sphere is in the middle of the space it was given, not pushed to one side.
    expect(tester.getCenter(find.byType(CraveraLogo)).dx, closeTo(orb.center.dx, 0.5));
    // Drawn smaller, in proportion: the sphere is 108 of the picture's 270.
    expect(tester.getRect(find.byType(CraveraLogo)).width, closeTo(200 * 108 / 270, 0.5));
  });

  testWidgets('the living orb moves, and holds still when the system asks for less motion', (tester) async {
    await tester.pumpWidget(_host(const LivingOrb(size: 108)));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.hasRunningAnimations, isTrue);
    final rest = tester.getTopLeft(find.byType(CraveraLogo));
    // A quarter of a float later the sphere has risen.
    await tester.pump(const Duration(milliseconds: 1500));
    expect(tester.getTopLeft(find.byType(CraveraLogo)).dy, lessThan(rest.dy));

    await tester.pumpWidget(_host(const LivingOrb(size: 108), still: true));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.hasRunningAnimations, isFalse);
    final still = tester.getTopLeft(find.byType(CraveraLogo));
    await tester.pump(const Duration(seconds: 3));
    expect(tester.getTopLeft(find.byType(CraveraLogo)), still);
  });

  testWidgets('the living orb is decoration: taps pass through it and screen readers skip it', (tester) async {
    var taps = 0;
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      _host(
        Stack(
          alignment: Alignment.center,
          children: [
            Semantics(
              label: 'behind the orb',
              button: true,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => taps++,
                child: const SizedBox(width: 300, height: 300),
              ),
            ),
            const LivingOrb(size: 108),
          ],
        ),
      ),
    );
    await tester.tapAt(tester.getCenter(find.byType(LivingOrb)));
    expect(taps, 1);
    // Nothing in the orb is announced: the only node here is the button behind it.
    expect(find.bySemanticsLabel(RegExp('.')), findsOneWidget);
    expect(find.bySemanticsLabel('behind the orb'), findsOneWidget);
    handle.dispose();
  });

  testWidgets('the drifting cards build tilted on a small phone, name only cuisines, and hold still with less motion', (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_host(const SizedBox.expand(child: FloatingCards())));
    await tester.pump(const Duration(seconds: 5));
    expect(tester.takeException(), isNull);
    expect(tester.hasRunningAnimations, isTrue);
    // Never a restaurant's name: every name the app shows comes from Google Places.
    final words = tester.widgetList<Text>(find.descendant(of: find.byType(FloatingCards), matching: find.byType(Text))).map((t) => t.data).toSet();
    expect(words, {'Ramen', 'Tacos', 'Sushi', 'Pizza', 'Salad', 'Burgers'});

    await tester.pumpWidget(_host(const SizedBox.expand(child: FloatingCards()), still: true));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.hasRunningAnimations, isFalse);
    expect(tester.takeException(), isNull);
  });
}
