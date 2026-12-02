import 'dart:ui' show Locale, PlatformDispatcher;

import 'package:flutter_test/flutter_test.dart';

import 'package:cravera/core/units.dart';

void main() {
  test('miles in the US, UK, Liberia and Myanmar; km elsewhere', () {
    expect(unitFor(const Locale('en', 'US')), DistanceUnit.miles);
    expect(unitFor(const Locale('en', 'GB')), DistanceUnit.miles);
    expect(unitFor(const Locale('en', 'CA')), DistanceUnit.km);
    expect(unitFor(const Locale('fr', 'FR')), DistanceUnit.km);
    expect(unitFor(const Locale('en')), DistanceUnit.km, reason: 'no region: the metric default');
  });

  test('place distances keep one decimal in either unit', () {
    expect(formatDistance(644, DistanceUnit.miles), '0.4 mi');
    expect(formatDistance(1200, DistanceUnit.km), '1.2 km');
    expect(spokenDistance(644, DistanceUnit.miles), '0.4 miles away');
    expect(spokenDistance(1200, DistanceUnit.km), '1.2 kilometres away');
  });

  test('the card says where a distance is from (TASK-007)', () {
    expect(distanceFrom(644, null, DistanceUnit.miles), '0.4 mi from you');
    expect(distanceFrom(1200, 'Union Square', DistanceUnit.km), '1.2 km from Union Square');
    expect(spokenDistanceFrom(644, null, DistanceUnit.miles), '0.4 miles from you');
    expect(spokenDistanceFrom(1200, 'Union Square', DistanceUnit.km), '1.2 kilometres from Union Square');
  });

  test('radii read as round numbers and stay inside the server limits', () {
    expect(formatRadius(5000, DistanceUnit.km), '5 km');
    expect(formatRadius(5000, DistanceUnit.miles), '3.1 mi');
    for (final unit in DistanceUnit.values) {
      for (final m in radiusChoices(unit)) {
        expect(m, inInclusiveRange(500, maxRadiusMeters), reason: '$m m in $unit');
        expect(formatRadius(m, unit), isNot(contains('.0')));
      }
    }
    expect(radiusChoices(DistanceUnit.miles).map((m) => formatRadius(m, DistanceUnit.miles)),
        ['0.5 mi', '1 mi', '2 mi', '3 mi', '5 mi', '8 mi', '10 mi', '15 mi', '20 mi', '25 mi', '30 mi']);
    expect(radiusChoices(DistanceUnit.km).map((m) => formatRadius(m, DistanceUnit.km)),
        ['1 km', '2 km', '3 km', '5 km', '8 km', '10 km', '15 km', '20 km', '30 km', '40 km', '50 km']);
    // The presets are stops; a distance saved in the other unit lands on the nearest one.
    for (final unit in DistanceUnit.values) {
      expect(radiusChoices(unit), containsAll([walkingRadius(unit), shortDriveRadius(unit)]));
    }
    expect(formatRadius(radiusChoices(DistanceUnit.miles)[nearestRadiusStop(5000, DistanceUnit.miles)], DistanceUnit.miles), '3 mi');
  });

  test('the person\u2019s own unit wins over the phone\u2019s region, and goes when cleared', () {
    addTearDown(() => chosenUnit = null);
    chosenUnit = DistanceUnit.km;
    expect(formatDistance(1609), '1.6 km');
    chosenUnit = DistanceUnit.miles;
    expect(formatDistance(1609), '1.0 mi');
    chosenUnit = null;
    expect(deviceUnit, unitFor(PlatformDispatcher.instance.locale));
  });
}
