// TASK-009a: Google's suggestions in the "Where should I search?" sheet.
// Fictional places only; the network, GPS and geocoder are faked.
import 'dart:async';

import 'package:cravera/core/session.dart';
import 'package:cravera/main.dart';
import 'package:cravera/services/craving_search.dart';
import 'package:cravera/services/location_service.dart';
import 'package:cravera/services/places_service.dart';
import 'package:cravera/widgets/glass.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';

import 'auth_test.dart' show FakeAuth;

const _nearby = SearchLocation(latitude: 10, longitude: 20, label: 'Near you', isDevice: true);

class _Phone extends LocationService {
  final lookUps = <String>[];
  @override
  Future<LocationResult> current() async => const LocationResult.found(_nearby);

  @override
  Future<SearchLocation?> lookUp(String place) async {
    lookUps.add(place.trim());
    if (place.trim() == 'Example Nowhere') return null;
    return SearchLocation(latitude: 1, longitude: 2, label: place.trim());
  }
}

/// Stands in for the place-suggest function.
class _Suggest extends PlacesService {
  _Suggest() : super(publishableKey: 'sb_publishable_test');

  /// (words, session token, where the search is) of each request for suggestions.
  final asked = <(String, String, SearchLocation?)>[];

  /// (place ID, session token) of each pick looked up.
  final resolved = <(String, String)>[];

  /// False: suggestions can't be had (offline, rate limited).
  bool up = true;

  /// Holds back the answer for "Slowtown" and the lookup of "fake-slow".
  final slow = Completer<void>();

  @override
  Future<List<PlaceSuggestion>?> suggestPlaces(String input, {required String sessionToken, SearchLocation? near}) async {
    asked.add((input.trim(), sessionToken, near));
    if (!up) return null;
    if (input.trim() == 'Slowtown') {
      await slow.future;
      return const [PlaceSuggestion(placeId: 'fake-slow', title: 'Slowtown Hall')];
    }
    return const [
      PlaceSuggestion(placeId: 'fake-place-1', title: '1 Example Street', subtitle: 'Exampleville, Testland'),
      PlaceSuggestion(placeId: 'fake-place-2', title: 'Example Square'),
      PlaceSuggestion(placeId: 'fake-slow', title: 'Example Slow Lane', subtitle: 'Exampleville'),
    ];
  }

  @override
  Future<({double latitude, double longitude, String? address})?> resolveSuggestion(String placeId, {required String sessionToken}) async {
    resolved.add((placeId, sessionToken));
    if (placeId == 'fake-place-2') return null;
    if (placeId == 'fake-slow') await slow.future;
    return (latitude: 7.0, longitude: 8.0, address: '1 Example Street, Exampleville, Testland');
  }
}

Future<void> _settle(WidgetTester tester) async {
  // The logo animates forever, so pumpAndSettle never finishes. Step time instead.
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<(AppSession, _Suggest, _Phone)> _openSheet(WidgetTester tester, {bool withSuggestions = true}) async {
  final suggest = _Suggest();
  final phone = _Phone();
  final session = AppSession(
    locationService: phone,
    search: withSuggestions ? CravingSearch(places: suggest) : null,
  );
  await tester.pumpWidget(MyApp(session: session));
  await tester.pump();
  await tester.tap(find.text('Continue as guest'));
  await _settle(tester);
  await tester.tap(find.byTooltip('Change location'));
  await _settle(tester);
  return (session, suggest, phone);
}

Finder get _field => find.byType(TextField).last;

/// Google's logo inside the match card whose small heading is [heading].
Finder _logoInCard(String heading) =>
    find.descendant(of: find.ancestor(of: find.text(heading), matching: find.byType(Glass)).first, matching: find.byType(Image));

void main() {
  for (final scale in [1.0, 2.0]) {
    testWidgets('typing shows Google\'s suggestions; a pick is shown as the match and set only by "Search here" (${scale}x text)', (tester) async {
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final (session, suggest, phone) = await _openSheet(tester);
      if (scale != 1) {
        tester.view.devicePixelRatio = 2;
        tester.view.physicalSize = const Size(640, 1136); // 320 x 568
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        await _settle(tester);
      }
      expect(find.textContaining('What you type goes to Google for suggestions'), findsOneWidget, reason: 'said before anything is sent');

      await tester.enterText(_field, 'Exam');
      await _settle(tester);
      expect(tester.takeException(), isNull, reason: 'no overflow');
      expect(suggest.asked.single.$1, 'Exam');
      expect(suggest.asked.single.$3?.label, 'Near you', reason: 'the search area goes along (the server passes on only a rough spot)');
      expect(find.text('1 Example Street'), findsOneWidget);
      expect(find.text('Exampleville, Testland'), findsOneWidget);
      expect(find.text('Example Square'), findsOneWidget);
      expect(find.bySemanticsLabel('1 Example Street, Exampleville, Testland'), findsOneWidget, reason: 'one button for a screen reader');
      expect(find.bySemanticsLabel('Google Maps'), findsOneWidget, reason: "Google's logo is shown with its suggestions");
      for (final row in ['1 Example Street', 'Example Square']) {
        final size = tester.getSize(find.ancestor(of: find.text(row), matching: find.byType(InkWell)).first);
        expect(size.height, greaterThanOrEqualTo(48), reason: '$row is a 48 dp target');
      }
      expect(session.searchLocation?.label, 'Near you');

      await tester.ensureVisible(find.text('1 Example Street'));
      await tester.tap(find.text('1 Example Street'));
      await _settle(tester);
      expect(tester.takeException(), isNull, reason: 'no overflow');
      expect(find.text('Google matched'), findsOneWidget);
      expect(find.text('1 Example Street, Exampleville, Testland'), findsOneWidget, reason: "Google's address for the pick");
      expect(find.text('Example Square'), findsNothing, reason: 'the other suggestions are gone');
      expect(find.byKey(const Key('google-credit')), findsOneWidget, reason: "Google's logo stays with the address it gave, pinned under the list");
      expect(find.bySemanticsLabel('Google Maps'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('^Google matched 1 Example Street')), findsOneWidget, reason: 'and a screen reader hears who matched it');
      expect(session.searchLocation?.label, 'Near you', reason: 'nothing is set until "Search here"');
      expect(suggest.resolved.single.$1, 'fake-place-1');
      expect(suggest.resolved.single.$2, suggest.asked.single.$2, reason: 'the pick ends the session its suggestions belonged to');
      expect(phone.lookUps, isEmpty, reason: "the phone's map service was not asked");

      await tester.ensureVisible(find.text('Search here'));
      await tester.tap(find.text('Search here'));
      await _settle(tester);
      expect(session.searchLocation?.latitude, 7);
      expect(session.searchLocation?.label, '1 Example Street');
      expect(find.text('1 Example Street'), findsOneWidget, reason: 'the chip names the pick');
      // Whole at any width and text size: it wraps, it is never cut.
      final credit = find.text('Searching near · Google\u00A0Maps');
      expect(credit, findsOneWidget, reason: "Google's name stays credited on Home");
      expect(tester.widget<Text>(credit).maxLines, isNull);
      expect(tester.renderObject<RenderParagraph>(credit).didExceedMaxLines, isFalse);
      expect(tester.takeException(), isNull, reason: 'no overflow');
    });
  }

  testWidgets('one request per pause in typing, none under three letters, and a late answer for earlier words is dropped', (tester) async {
    final (_, suggest, _) = await _openSheet(tester);
    await tester.enterText(_field, 'Ex');
    await _settle(tester);
    expect(suggest.asked, isEmpty, reason: 'two letters ask nothing');

    // Three quick edits, then a pause: one request, for the last words.
    for (final words in ['Exa', 'Exam', 'Examp']) {
      await tester.enterText(_field, words);
      await tester.pump(const Duration(milliseconds: 100));
    }
    await _settle(tester);
    expect(suggest.asked.map((a) => a.$1), ['Examp']);

    // Moving the cursor is not an edit.
    tester.testTextInput.updateEditingValue(const TextEditingValue(text: 'Examp', selection: TextSelection.collapsed(offset: 2)));
    await _settle(tester);
    expect(suggest.asked, hasLength(1));

    // A slow answer for words that were replaced never shows.
    await tester.enterText(_field, 'Slowtown');
    await _settle(tester);
    await tester.enterText(_field, 'Example');
    await _settle(tester);
    expect(find.text('Example Square'), findsOneWidget);
    suggest.slow.complete();
    await _settle(tester);
    expect(find.text('Slowtown Hall'), findsNothing);
    expect(find.text('Example Square'), findsOneWidget);
    expect({for (final a in suggest.asked) a.$2}, hasLength(1), reason: 'one session until a pick');

    // Fewer than three letters again: the suggestions go.
    await tester.enterText(_field, 'E');
    await _settle(tester);
    expect(find.text('Example Square'), findsNothing);
  });

  testWidgets('after a pick, typing again starts a new session; editing the words drops the match', (tester) async {
    final (session, suggest, _) = await _openSheet(tester);
    await tester.enterText(_field, 'Exam');
    await _settle(tester);
    await tester.tap(find.text('1 Example Street'));
    await _settle(tester);
    expect(find.text('Google matched'), findsOneWidget);

    await tester.enterText(_field, 'Examp');
    await _settle(tester);
    expect(find.text('Google matched'), findsNothing, reason: 'a match belongs to the words it was found for');
    expect(suggest.asked, hasLength(2));
    expect(suggest.asked[1].$2, isNot(suggest.asked[0].$2), reason: 'a new session after the pick');
    expect(session.searchLocation?.label, 'Near you');
  });

  testWidgets('a pick that can\'t be looked up says so and sets nothing; a slow one is dropped when the words change', (tester) async {
    final (session, suggest, _) = await _openSheet(tester);
    await tester.enterText(_field, 'Exam');
    await _settle(tester);
    await tester.tap(find.text('Example Square'));
    await _settle(tester);
    expect(find.textContaining("Couldn't find that place"), findsOneWidget);
    expect(find.text('Search here'), findsNothing);
    expect(session.searchLocation?.label, 'Near you');

    await tester.enterText(_field, 'Exampl');
    await _settle(tester);
    await tester.tap(find.text('Example Slow Lane'));
    await tester.pump();
    expect(find.text('Looking it up…'), findsOneWidget);
    await tester.enterText(_field, 'Example');
    await _settle(tester);
    suggest.slow.complete();
    await _settle(tester);
    expect(find.text('Google matched'), findsNothing, reason: 'the late lookup was for other words');
    expect(session.searchLocation?.label, 'Near you');
  });

  testWidgets('when suggestions can\'t be had, the sheet shows none and "Find" still works', (tester) async {
    final (session, suggest, phone) = await _openSheet(tester);
    suggest.up = false;
    await tester.enterText(_field, 'Example Corner');
    await _settle(tester);
    expect(suggest.asked, hasLength(1));
    expect(find.bySemanticsLabel('Google Maps'), findsNothing);
    expect(find.textContaining("Couldn't"), findsNothing, reason: 'no error for a missing convenience');

    await tester.tap(find.text('Find'));
    await _settle(tester);
    expect(phone.lookUps, ['Example Corner']);
    expect(find.text('Your phone found a spot'), findsOneWidget);
    expect(_logoInCard('Your phone found a spot'), findsNothing, reason: "the phone's match is not Google's");
    expect(find.byKey(const Key('google-credit')), findsNothing);
    await tester.ensureVisible(find.text('Search here'));
    await tester.tap(find.text('Search here'));
    await _settle(tester);
    expect(session.searchLocation?.label, 'Example Corner');
    expect(find.text('Searching near'), findsOneWidget, reason: "a place the phone matched carries no Google credit");
    expect(find.textContaining('Google Maps'), findsNothing);
  });

  testWidgets('without the server key there are no suggestions and the sheet says only what it does', (tester) async {
    await _openSheet(tester, withSuggestions: false);
    expect(find.textContaining("Your phone's map service looks up what you type"), findsOneWidget);
    expect(find.textContaining('Google'), findsNothing);
    await tester.enterText(_field, 'Example');
    await _settle(tester);
    expect(find.bySemanticsLabel('Google Maps'), findsNothing);
  });

  testWidgets('a slow typist can\u2019t spend a request per letter without end: after twelve the sheet stops asking and "Find" still works', (tester) async {
    final (session, suggest, phone) = await _openSheet(tester);
    var words = 'Exa';
    for (var i = 0; i < 20; i++) {
      words += 'm';
      await tester.enterText(_field, words);
      await tester.pump(const Duration(milliseconds: 600)); // a pause after every letter
    }
    await _settle(tester);
    expect(suggest.asked, hasLength(12));
    expect({for (final a in suggest.asked) a.$2}, hasLength(1), reason: 'all in one session');
    expect(find.textContaining('No more suggestions for now'), findsOneWidget);
    expect(find.bySemanticsLabel('Google Maps'), findsNothing);

    await tester.tap(find.text('Find'));
    await _settle(tester);
    expect(phone.lookUps, [words]);
    expect(find.text('Your phone found a spot'), findsOneWidget);
    expect(session.searchLocation?.label, 'Near you');
  });

  testWidgets("Google's logo stays on screen however the suggestions are scrolled, and is inside the card of the match it made", (tester) async {
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await _openSheet(tester);
    // A short sideways phone at 2x text with the keyboard up: 568 x 320, 200 dp of keyboard.
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(1136, 640);
    tester.view.padding = const FakeViewPadding(top: 48);
    tester.view.viewPadding = const FakeViewPadding(top: 48);
    tester.view.viewInsets = const FakeViewPadding(bottom: 400);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    await _settle(tester);
    tester.takeException(); // Home behind the sheet is not this test's subject
    await tester.enterText(_field, 'Exam');
    await _settle(tester);
    expect(tester.takeException(), isNull, reason: 'no overflow');

    const keyboardTop = 320.0 - 200.0;
    final logo = find.bySemanticsLabel('Google Maps');
    final list = find.ancestor(of: _field, matching: find.byType(SingleChildScrollView)).first;
    void expectLogoOnScreen(String when) {
      expect(logo, findsOneWidget, reason: when);
      final rect = tester.getRect(logo);
      expect(rect.top, greaterThanOrEqualTo(24), reason: '$when: below the status bar');
      expect(rect.bottom, lessThanOrEqualTo(keyboardTop), reason: '$when: above the keyboard');
      expect(rect.top, greaterThanOrEqualTo(tester.getRect(list).bottom), reason: '$when: outside the part that scrolls');
      expect(rect.height, greaterThan(8));
    }

    expectLogoOnScreen('at first');
    // Scroll to the last suggestion: the field and the first rows leave the view, the logo does not.
    await tester.ensureVisible(find.text('Example Slow Lane'));
    await _settle(tester);
    expect(find.text('Example Slow Lane').hitTestable(), findsOneWidget);
    expect(tester.getRect(_field).bottom, lessThanOrEqualTo(tester.getRect(list).top + 1), reason: 'the test needs the field scrolled away');
    expectLogoOnScreen('scrolled to the last suggestion');

    // With no room at all to pin it, it is the first row of the list instead.
    tester.view.viewInsets = const FakeViewPadding(bottom: 480); // 240 dp of keyboard: 56 dp left
    await _settle(tester);
    tester.takeException();
    expect(find.byKey(const Key('google-credit')), findsNothing);
    expect(find.descendant(of: list, matching: find.bySemanticsLabel('Google Maps')), findsOneWidget);

    // A match Google made: the same pinned logo, on screen wherever the card is scrolled to.
    tester.view.viewInsets = const FakeViewPadding(bottom: 400);
    await _settle(tester);
    tester.takeException();
    await tester.ensureVisible(find.text('1 Example Street'));
    await tester.tap(find.text('1 Example Street'));
    await _settle(tester);
    expect(find.text('Google matched'), findsOneWidget);
    expectLogoOnScreen('with the match showing');
    await tester.ensureVisible(find.text('Not the right place? Edit'));
    await _settle(tester);
    expectLogoOnScreen('scrolled to the end of the match');
    await tester.ensureVisible(find.text('1 Example Street, Exampleville, Testland'));
    await _settle(tester);
    expect(tester.getRect(find.text('1 Example Street, Exampleville, Testland')).overlaps(tester.getRect(list)), isTrue,
        reason: 'the address is in view');
    expectLogoOnScreen('with the address in view');

    // With no room to pin it, the logo is inside the card that shows the address.
    tester.view.viewInsets = const FakeViewPadding(bottom: 480);
    await _settle(tester);
    tester.takeException();
    expect(find.byKey(const Key('google-credit')), findsNothing);
    final card = tester.getRect(find.ancestor(of: find.text('Google matched'), matching: find.byType(Glass)).first);
    expect(card.expandToInclude(tester.getRect(_logoInCard('Google matched'))), card);
  });

  testWidgets('the field itself says the words go to Google, before a letter is typed; without suggestions it does not', (tester) async {
    await _openSheet(tester);
    final decoration = tester.widget<TextField>(_field).decoration!;
    expect(decoration.hintText, 'City or address (Google suggests as you type)');
    expect(decoration.hintMaxLines, 2, reason: 'not cut at large text');
    expect(find.text('City or address (Google suggests as you type)').hitTestable(), findsOneWidget, reason: 'on screen with the field, before any request');
  });

  testWidgets('without the server key the field says nothing of Google', (tester) async {
    await _openSheet(tester, withSuggestions: false);
    expect(tester.widget<TextField>(_field).decoration!.hintText, 'A city, neighborhood or address');
  });

  testWidgets('"Find" before the pause ends asks the phone only: no suggestion request is sent or shown', (tester) async {
    final (_, suggest, phone) = await _openSheet(tester);
    await tester.enterText(_field, 'Example Corner');
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('Find'));
    await tester.pump(const Duration(milliseconds: 400));
    await _settle(tester);
    expect(phone.lookUps, ['Example Corner']);
    expect(suggest.asked, isEmpty, reason: 'a request nobody would see is not paid for');
    expect(find.text('Your phone found a spot'), findsOneWidget);

    // The next edit asks Google again.
    await tester.enterText(_field, 'Example Corne');
    await _settle(tester);
    expect(suggest.asked.map((a) => a.$1), ['Example Corne']);
  });

  // What this shows: once Close is tapped, the sheet takes no more input while
  // it animates away (Flutter ignores a closing route), so neither the
  // keyboard's search key nor a tap on Find starts a lookup. It passes with
  // or without the `_live` check in `_find`, which is a second safety net.
  testWidgets('once Close is tapped the sheet takes no more input: the search key and a tap on Find ask nobody', (tester) async {
    final (_, suggest, phone) = await _openSheet(tester);
    await tester.enterText(_field, 'Example Corner');
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.byTooltip('Close'));
    await tester.pump(const Duration(milliseconds: 50)); // still on screen, closing
    expect(find.text('Where should I search?'), findsOneWidget, reason: 'the test needs the sheet mid-close');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.tap(find.text('Find'), warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 500));
    await _settle(tester);
    expect(phone.lookUps, isEmpty);
    expect(suggest.asked, isEmpty);
  });

  testWidgets('when "Find" finds nothing, Google is asked for the same words and its suggestions can be picked without retyping', (tester) async {
    final (session, suggest, phone) = await _openSheet(tester);
    await tester.enterText(_field, 'Example Nowhere');
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('Find'));
    await _settle(tester);
    expect(phone.lookUps, ['Example Nowhere']);
    expect(suggest.asked.map((a) => a.$1), ['Example Nowhere'], reason: 'asked once, after the phone found nothing');
    expect(find.text("Your phone couldn't find that place. Google suggests:"), findsOneWidget);
    expect(find.text('1 Example Street'), findsOneWidget);
    expect(find.bySemanticsLabel('Google Maps'), findsOneWidget);

    await tester.ensureVisible(find.text('1 Example Street'));
    await tester.tap(find.text('1 Example Street'));
    await _settle(tester);
    expect(find.text('Google matched'), findsOneWidget);
    expect(find.textContaining("couldn't find"), findsNothing);
    expect(session.searchLocation?.label, 'Near you', reason: 'nothing is set until "Search here"');
  });

  testWidgets('"Find" keeps the suggestions Google already gave and never asks twice for the same words, even after the last request allowed', (tester) async {
    final (_, suggest, phone) = await _openSheet(tester);
    await tester.enterText(_field, 'Example Nowhere');
    await _settle(tester);
    expect(suggest.asked, hasLength(1));
    expect(find.text('1 Example Street'), findsOneWidget);

    // The phone finds nothing: the same suggestions, no second request. Twice.
    for (var i = 1; i <= 2; i++) {
      await tester.tap(find.text('Find'));
      await _settle(tester);
      expect(phone.lookUps, hasLength(i));
      expect(suggest.asked, hasLength(1), reason: 'Find $i sent nothing more to Google');
      expect(find.text("Your phone couldn't find that place. Google suggests:"), findsOneWidget);
      expect(find.text('1 Example Street'), findsOneWidget);
    }

    // Use up the sheet's allowance, ending on words the phone can't find.
    await tester.enterText(_field, 'Example Nowh');
    await tester.pump(const Duration(milliseconds: 600));
    var words = '';
    for (var i = 0; i < 20; i++) {
      words = i.isEven ? 'Example Nowher' : 'Example Nowhere';
      await tester.enterText(_field, words);
      await tester.pump(const Duration(milliseconds: 600));
      if (suggest.asked.length == 12) break;
    }
    await _settle(tester);
    expect(suggest.asked, hasLength(12));
    expect(words, 'Example Nowhere', reason: 'the test needs the last request to be for words the phone misses');
    expect(find.text('1 Example Street'), findsOneWidget);
    await tester.tap(find.text('Find'));
    await _settle(tester);
    expect(suggest.asked, hasLength(12));
    expect(find.text('1 Example Street'), findsOneWidget, reason: 'the last suggestions are still offered');
    expect(find.text("Your phone couldn't find that place. Google suggests:"), findsOneWidget);
  });

  testWidgets('when "Find" finds nothing and Google has nothing either, the sheet says so once', (tester) async {
    final (_, suggest, _) = await _openSheet(tester);
    suggest.up = false;
    await tester.enterText(_field, 'Example Nowhere');
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('Find'));
    await _settle(tester);
    expect(find.text("Couldn't find that place. Try a fuller address or a city name."), findsOneWidget);
    expect(find.bySemanticsLabel('Google Maps'), findsNothing);
  });

  testWidgets('closing the sheet before the pause ends sends nothing', (tester) async {
    final (_, suggest, _) = await _openSheet(tester);
    await tester.enterText(_field, 'Example');
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.byTooltip('Close'));
    // The sheet is still on screen for its closing animation when the pause ends.
    await tester.pump(const Duration(milliseconds: 300));
    await _settle(tester);
    expect(suggest.asked, isEmpty, reason: 'what was typed in a sheet that was closed is not sent');
  });

  testWidgets('another account taking over before the pause ends sends nothing of what the first person typed', (tester) async {
    final suggest = _Suggest();
    final auth = FakeAuth();
    final session = AppSession(auth: auth, locationService: _Phone(), search: CravingSearch(places: suggest));
    await auth.signIn(email: FakeAuth.knownEmail, password: FakeAuth.knownPassword);
    await tester.pumpWidget(MyApp(session: session));
    await _settle(tester);
    await tester.tap(find.byTooltip('Change location'));
    await _settle(tester);
    await tester.enterText(_field, 'Example');
    await tester.pump(const Duration(milliseconds: 100));
    final before = session.accountGeneration;
    auth.switchTo('other@example.test');
    // Let the pause end with no frame in between, so nothing has been
    // redrawn or animated away yet. Two things stop the request here, each
    // enough alone: the app has already taken the sheet's route off the
    // stack, and the account is no longer the one the sheet was opened for.
    // (Removing either check alone leaves this test passing.)
    await tester.binding.delayed(const Duration(milliseconds: 500));
    expect(session.accountGeneration, isNot(before), reason: 'the test needs the account to have changed');
    expect(find.text('Where should I search?'), findsOneWidget, reason: 'and the sheet still drawn');
    expect(suggest.asked, isEmpty);
    await _settle(tester);
    expect(suggest.asked, isEmpty);
  });

  testWidgets("another account taking over with suggestions on screen closes the sheet: the first person's rows are gone and nothing more is sent", (tester) async {
    final suggest = _Suggest();
    final auth = FakeAuth();
    final session = AppSession(auth: auth, locationService: _Phone(), search: CravingSearch(places: suggest));
    await auth.signIn(email: FakeAuth.knownEmail, password: FakeAuth.knownPassword);
    await tester.pumpWidget(MyApp(session: session));
    await _settle(tester);
    await tester.tap(find.byTooltip('Change location'));
    await _settle(tester);
    await tester.enterText(_field, 'Example');
    await _settle(tester);
    expect(find.text('1 Example Street'), findsOneWidget);

    auth.switchTo('other@example.test');
    await _settle(tester);
    await _settle(tester);
    expect(find.text('Where should I search?'), findsNothing, reason: "the sheet was the first person's");
    expect(find.text('1 Example Street'), findsNothing);
    expect(suggest.asked, hasLength(1));
    expect(suggest.resolved, isEmpty);
  });

  test('a lookup or suggestions that finish after sign out, or for another account, give nothing', () async {
    final suggest = _Suggest();
    final auth = FakeAuth();
    final session = AppSession(auth: auth, locationService: _Phone(), search: CravingSearch(places: suggest));
    session.continueAsGuest();
    const picked = PlaceSuggestion(placeId: 'fake-slow', title: 'Example Slow Lane');

    final lookup = session.findSuggestedPlace(picked, 'session-0000-0000-0001');
    final typed = session.suggestPlaces('Slowtown', 'session-0000-0000-0001');
    await auth.signIn(email: FakeAuth.knownEmail, password: FakeAuth.knownPassword);
    await Future<void>.delayed(Duration.zero);
    auth.switchTo('other@example.test');
    await Future<void>.delayed(Duration.zero);
    suggest.slow.complete();
    expect(await lookup, isNull, reason: 'a place one person picked is not handed to another');
    expect(await typed, isNull, reason: 'nor are the suggestions for what they typed');

    // The same calls with nobody changing: answered.
    expect((await session.findSuggestedPlace(const PlaceSuggestion(placeId: 'fake-place-1', title: '1 Example Street'), 'session-0000-0000-0001'))?.matchedByGoogle, isTrue);
    expect(await session.suggestPlaces('Example', 'session-0000-0000-0001'), hasLength(3));
  });
}
