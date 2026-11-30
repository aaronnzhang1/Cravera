import 'package:cravera/core/opening_hours.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // Monday 1 June 2026, 20:00 UTC = 13:00 in Los Angeles (PDT); that date ends at 07:00 UTC.
  final now = DateTime.utc(2026, 6, 1, 20);
  final dayEnds = DateTime.utc(2026, 6, 2, 7);
  HoursLine? line({DateTime? at, DateTime? closesAt, String? closesLocal, String? today, String? date = '2026-06-01', DateTime? ends}) =>
      hoursLine(now: at ?? now, closesAt: closesAt, closesLocal: closesLocal, hoursDate: date, dayEndsAt: ends ?? dayEnds, today: today);

  test('more than 45 minutes left: "Open until" on the place\'s own clock', () {
    final l = line(closesAt: DateTime.utc(2026, 6, 2, 6), closesLocal: '2026-06-01T23:00', today: '11:00 AM – 11:00 PM');
    expect(l?.label, 'Open until 11 PM');
    expect(l?.closesSoon, false);
    expect(l?.today, '11:00 AM – 11:00 PM');
  });

  test('45 minutes or less: "Closes soon" with the time', () {
    final l = line(closesAt: DateTime.utc(2026, 6, 1, 20, 45), closesLocal: '2026-06-01T13:45');
    expect(l?.label, 'Closes soon · 1:45 PM');
    expect(l?.closesSoon, true);
    expect(line(closesAt: DateTime.utc(2026, 6, 1, 20, 46), closesLocal: '2026-06-01T13:46')?.closesSoon, false);
  });

  test('a closing on a later day names the weekday (never "tomorrow", which a clock can get wrong)', () {
    expect(line(closesAt: DateTime.utc(2026, 6, 2, 9), closesLocal: '2026-06-02T02:00')?.label, 'Open until Tue 2 AM');
    expect(line(closesAt: DateTime.utc(2026, 6, 3, 9), closesLocal: '2026-06-03T02:00')?.label, 'Open until Wed 2 AM');
  });

  test("the server's clock time is used as is: a daylight-saving change can't shift it", () {
    final l = hoursLine(
      now: DateTime.utc(2026, 11, 1, 5), closesAt: DateTime.utc(2026, 11, 1, 11), closesLocal: '2026-11-01T03:00',
      hoursDate: '2026-10-31', dayEndsAt: DateTime.utc(2026, 11, 1, 7),
    );
    expect(l?.label, 'Open until Sun 3 AM');
  });

  test('Santiago: clocks fall back at midnight, so the place stays on its date until the server says it ends', () {
    // Sat 4 Apr 2026, 23:50 (-03); midnight becomes 23:00 (-04), so Saturday ends at 04:00 UTC.
    final ends = DateTime.utc(2026, 4, 5, 4);
    HoursLine? at(DateTime t) => hoursLine(
          now: t, closesAt: DateTime.utc(2026, 4, 5, 4, 5), closesLocal: '2026-04-05T00:05',
          hoursDate: '2026-04-04', dayEndsAt: ends, today: '12:00 PM – 12:05 AM',
        );
    final after03 = at(DateTime.utc(2026, 4, 5, 3, 10)); // 23:10 (-04), still Saturday
    expect(after03?.today, '12:00 PM – 12:05 AM');
    expect(after03?.label, 'Open until Sun 12:05 AM');
    final afterMidnight = at(DateTime.utc(2026, 4, 5, 4, 1)); // Sunday 00:01
    expect(afterMidnight?.today, isNull);
    expect(afterMidnight?.label, 'Closes soon · Sun 12:05 AM', reason: 'the same words before and after midnight: always true');
  });

  test('"Closes soon" waits for the earliest the time can be: a clock jumped forward cannot announce it early', () {
    final closes = DateTime.utc(2026, 6, 1, 20, 50);
    // The cautious clock reads 20:10 (40 min left); the earliest is 20:00 (50 min left).
    final l = hoursLine(now: DateTime.utc(2026, 6, 1, 20, 10), earliestNow: now, closesAt: closes, closesLocal: '2026-06-01T13:50', hoursDate: '2026-06-01', dayEndsAt: dayEnds);
    expect(l?.label, 'Open until 1:50 PM');
    expect(l?.closesSoon, false);
  });

  test('without the clock time or the dates, no time is promised', () {
    expect(line(closesAt: DateTime.utc(2026, 6, 2, 6))?.label, 'Open now');
    expect(line(closesAt: DateTime.utc(2026, 6, 1, 20, 30))?.label, 'Closes soon');
    expect(line(closesAt: DateTime.utc(2026, 6, 2, 6), closesLocal: '2026-06-01T23:00', date: null)?.label, 'Open now');
  });

  test("a clock just past the place's midnight still names the weekday, so the label stays true", () {
    // Searched Mon 23:59 at the place; closes Tue 00:30. The app's cautious clock may already read Tue.
    for (final at in [DateTime.utc(2026, 6, 2, 6, 59), DateTime.utc(2026, 6, 2, 7, 2)]) {
      final l = line(at: at, closesAt: DateTime.utc(2026, 6, 2, 7, 30), closesLocal: '2026-06-02T00:30');
      expect(l?.label, 'Closes soon · Tue 12:30 AM');
    }
  });

  test("today's line shows only until the place's date ends", () {
    expect(line(at: DateTime.utc(2026, 6, 2, 6, 59), today: '9:00 AM – 2:00 AM')?.today, '9:00 AM – 2:00 AM');
    expect(line(at: DateTime.utc(2026, 6, 2, 7), today: '9:00 AM – 2:00 AM')?.today, isNull);
    expect(line(today: 'x', date: null)?.today, isNull, reason: 'no date: not shown');
  });

  test('no closing time from Google: "Open now"; a past closing time: nothing', () {
    expect(line()?.label, 'Open now');
    expect(line(closesAt: DateTime.utc(2026, 6, 1, 19)), isNull);
    expect(line(closesAt: now), isNull);
  });

  test('clock formats', () {
    expect(formatWallClock(7, 0), '7 AM');
    expect(formatWallClock(23, 30), '11:30 PM');
    expect(formatWallClock(0, 0), '12 AM');
    expect(formatWallClock(12, 0), '12 PM');
    expect(formatWallClock(23, 5, use24h: true), '23:05');
  });
}
