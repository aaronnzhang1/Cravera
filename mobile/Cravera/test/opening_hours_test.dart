import 'package:cravera/core/opening_hours.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // Monday 1 June 2026, 20:00 UTC = 13:00 at UTC-7 (the place's own date: 2026-06-01).
  final now = DateTime.utc(2026, 6, 1, 20);
  const offset = -420;

  test('more than 45 minutes left: "Open until" on the place\'s own clock', () {
    final line = hoursLine(
      now: now, closesAt: DateTime.utc(2026, 6, 2, 6), closesLocal: '2026-06-01T23:00',
      hoursDate: '2026-06-01', today: '11:00 AM – 11:00 PM', utcOffsetMinutes: offset,
    );
    expect(line?.label, 'Open until 11 PM');
    expect(line?.closesSoon, false);
    expect(line?.today, '11:00 AM – 11:00 PM');
  });

  test('45 minutes or less: "Closes soon" with the time', () {
    final line = hoursLine(now: now, closesAt: DateTime.utc(2026, 6, 1, 20, 45), closesLocal: '2026-06-01T13:45', utcOffsetMinutes: offset);
    expect(line?.label, 'Closes soon · 1:45 PM');
    expect(line?.closesSoon, true);
    expect(hoursLine(now: now, closesAt: DateTime.utc(2026, 6, 1, 20, 46), closesLocal: '2026-06-01T13:46', utcOffsetMinutes: offset)?.closesSoon, false);
  });

  test('a closing on a later day says so', () {
    expect(hoursLine(now: now, closesAt: DateTime.utc(2026, 6, 2, 9), closesLocal: '2026-06-02T02:00', utcOffsetMinutes: offset)?.label, 'Open until 2 AM tomorrow');
    expect(hoursLine(now: now, closesAt: DateTime.utc(2026, 6, 3, 9), closesLocal: '2026-06-03T02:00', utcOffsetMinutes: offset)?.label, 'Open until Wed 2 AM');
  });

  test("the server's clock time is used as is: a daylight-saving change can't shift it", () {
    // Closes 3 AM after the clocks fall back; the current offset alone would say 4 AM.
    final line = hoursLine(
      now: DateTime.utc(2026, 11, 1, 5), closesAt: DateTime.utc(2026, 11, 1, 11), closesLocal: '2026-11-01T03:00', utcOffsetMinutes: -420,
    );
    expect(line?.label, 'Open until 3 AM tomorrow');
  });

  test('without the place\'s clock time, no time is promised', () {
    expect(hoursLine(now: now, closesAt: DateTime.utc(2026, 6, 2, 6), utcOffsetMinutes: offset)?.label, 'Open now');
    expect(hoursLine(now: now, closesAt: DateTime.utc(2026, 6, 1, 20, 30), utcOffsetMinutes: offset)?.label, 'Closes soon');
  });

  test("today's line shows only on the place's date it was given for", () {
    HoursLine? at(DateTime t) => hoursLine(now: t, hoursDate: '2026-06-01', today: '9:00 AM – 2:00 AM', utcOffsetMinutes: offset);
    expect(at(DateTime.utc(2026, 6, 2, 6, 59))?.today, '9:00 AM – 2:00 AM', reason: '23:59 at the place');
    expect(at(DateTime.utc(2026, 6, 2, 7, 1))?.today, isNull, reason: 'past its midnight');
    expect(hoursLine(now: now, hoursDate: '2026-05-31', today: 'x', utcOffsetMinutes: offset)?.today, isNull, reason: 'a date already past');
    expect(hoursLine(now: now, today: 'x', utcOffsetMinutes: offset)?.today, isNull, reason: 'no date: not shown');
  });

  test('no closing time from Google: "Open now"; a past closing time: nothing', () {
    expect(hoursLine(now: now)?.label, 'Open now');
    expect(hoursLine(now: now, closesAt: DateTime.utc(2026, 6, 1, 19)), isNull);
    expect(hoursLine(now: now, closesAt: now), isNull);
  });

  test('the end of the place\'s date', () {
    expect(endOfPlaceDate('2026-06-01', -420), DateTime.utc(2026, 6, 2, 7));
    expect(endOfPlaceDate('2026-06-01', 330), DateTime.utc(2026, 6, 1, 18, 30), reason: 'India, UTC+5:30');
    expect(endOfPlaceDate(null, 0), isNull);
  });

  test('clock formats', () {
    expect(formatWallClock(7, 0), '7 AM');
    expect(formatWallClock(23, 30), '11:30 PM');
    expect(formatWallClock(0, 0), '12 AM');
    expect(formatWallClock(12, 0), '12 PM');
    expect(formatWallClock(23, 5, use24h: true), '23:05');
  });
}
