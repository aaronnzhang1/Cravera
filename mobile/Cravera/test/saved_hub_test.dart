import 'dart:async';

import 'package:cravera/services/places_service.dart';
import 'package:cravera/services/saved_hub.dart';
import 'package:cravera/services/saved_places_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_saved_places.dart';

// Fictional data only; no network.

/// Answers saved-place basics from a script and records each request.
class FakeBasics extends PlacesService {
  FakeBasics() : super(publishableKey: 'sb_publishable_test');
  final requests = <List<String>>[];
  bool fails = false;
  Completer<void>? gate;

  /// The places the function would read from the caller's rows.
  List<String> rows = const [];

  @override
  Future<List<SavedBasics>?> savedBasics({required String accessToken}) async {
    final placeIds = rows;
    requests.add(placeIds);
    await gate?.future;
    if (fails) return null;
    return [
      for (final id in placeIds)
        id == 'gone'
            ? SavedBasics(placeId: id, missing: true)
            : SavedBasics(placeId: id, name: 'Test Place $id', address: '1 Fictional St', city: id.startsWith('b') ? 'Testburg' : 'Testville'),
    ];
  }
}

void main() {
  ratingTests();

  test('signing in loads that account; switching accounts clears it first', () async {
    final service = FakeSavedPlaces()..rows.add(const SavedPlace(placeId: 'a1', note: 'A note'));
    final hub = SavedHub(service: service);
    hub.switchAccount('account-a');
    await pumpEventQueue();
    expect(hub.items.map((p) => p.placeId), ['a1']);

    service.rows
      ..clear()
      ..add(const SavedPlace(placeId: 'b1'));
    hub.switchAccount('account-b');
    expect(hub.items, isEmpty, reason: 'A\'s places are gone before B\'s load');
    await pumpEventQueue();
    expect(hub.items.map((p) => p.placeId), ['b1']);

    hub.switchAccount(null);
    expect(hub.items, isEmpty);
  });

  test('a list that answers after the account changed is dropped', () async {
    final service = FakeSavedPlaces()
      ..rows.add(const SavedPlace(placeId: 'a1'))
      ..listGate = Completer<void>();
    final hub = SavedHub(service: service);
    hub.switchAccount('account-a');
    hub.switchAccount(null); // signed out while loading
    service.listGate!.complete();
    await pumpEventQueue();
    expect(hub.items, isEmpty);
  });

  test('a failed load shows failed and can be tried again', () async {
    final service = FakeSavedPlaces()..listFails = true;
    final hub = SavedHub(service: service);
    hub.switchAccount('account-a');
    await pumpEventQueue();
    expect(hub.status, SavedLoadStatus.failed);
    service.listFails = false;
    await hub.load();
    expect(hub.status, SavedLoadStatus.loaded);
  });

  test('changes apply only after the server confirms; a failure keeps the old state', () async {
    final service = FakeSavedPlaces();
    final hub = SavedHub(service: service);
    hub.switchAccount('account-a');
    await pumpEventQueue();

    expect(await hub.add('p1'), SavedOutcome.ok);
    expect(hub.contains('p1'), isTrue);
    expect(await hub.setStatus('p1', SavedStatus.been), SavedOutcome.ok);
    expect(hub.byStatus(SavedStatus.been).single.placeId, 'p1');
    expect(await hub.setNote('p1', '  Try the noodles  '), SavedOutcome.ok);
    expect(hub.items.single.note, 'Try the noodles');

    service.failWith = SavedOutcome.network;
    expect(await hub.setStatus('p1', SavedStatus.wantToGo), SavedOutcome.network);
    expect(hub.items.single.status, SavedStatus.been, reason: 'old state kept');
    expect(await hub.remove('p1'), SavedOutcome.network);
    expect(hub.contains('p1'), isTrue);

    service.failWith = null;
    expect(await hub.setNote('p1', ''), SavedOutcome.ok);
    expect(hub.items.single.note, isNull, reason: 'an empty note clears it');
    expect(await hub.remove('p1'), SavedOutcome.ok);
    expect(hub.items, isEmpty);
  });

  test('a guest or signed-out hub saves nothing', () async {
    final hub = SavedHub(service: FakeSavedPlaces());
    expect(await hub.add('p1'), SavedOutcome.failed);
    expect(hub.items, isEmpty);
  });

  test('basics: one request per open for the saved places, per-place results, dropped after a switch', () async {
    final service = FakeSavedPlaces()..rows.addAll(const [SavedPlace(placeId: 'a1'), SavedPlace(placeId: 'b2'), SavedPlace(placeId: 'gone')]);
    final places = FakeBasics()..rows = const ['a1', 'b2', 'gone'];
    final hub = SavedHub(service: service, places: places, accessToken: () => 'fake-token');
    hub.switchAccount('account-a');
    await pumpEventQueue();
    await hub.loadBasics();
    expect(places.requests, [
      ['a1', 'b2', 'gone'],
    ]);
    expect(hub.basics('a1')!.city, 'Testville');
    expect(hub.basics('b2')!.city, 'Testburg');
    expect(hub.basics('gone')!.missing, isTrue);

    places.gate = Completer<void>();
    final late = hub.loadBasics();
    hub.switchAccount('account-b');
    places.gate!.complete();
    await late;
    expect(hub.basics('a1'), isNull, reason: 'A\'s places never show for B');
  });

  test('basics that fail show as failed', () async {
    final service = FakeSavedPlaces()..rows.add(const SavedPlace(placeId: 'a1'));
    final places = FakeBasics()..fails = true;
    final hub = SavedHub(service: service, places: places, accessToken: () => 'fake-token');
    hub.switchAccount('account-a');
    await pumpEventQueue();
    await hub.loadBasics();
    expect(hub.basicsStatus, SavedLoadStatus.failed);
  });

  test('nothing can be toggled before the list has loaded', () async {
    final service = FakeSavedPlaces()..listGate = Completer<void>();
    final hub = SavedHub(service: service);
    hub.switchAccount('account-a');
    expect(await hub.add('p1'), SavedOutcome.notReady);
    expect(service.rows, isEmpty);
    service.listGate!.complete();
  });

  test('an older list read can\u2019t erase a bookmark confirmed after it started', () async {
    final service = FakeSavedPlaces();
    final hub = SavedHub(service: service);
    hub.switchAccount('account-a');
    await pumpEventQueue();
    service.listGate = Completer<void>();
    final staleRead = hub.load(); // reads before the save
    final snapshotRows = <SavedPlace>[];
    expect(snapshotRows, isEmpty);
    expect(await hub.add('p1'), SavedOutcome.ok);
    service.listGate!.complete();
    service.listGate = null;
    await staleRead;
    await pumpEventQueue();
    expect(hub.contains('p1'), isTrue);
  });

  test('a lost answer re-reads the list, so a change that did land shows', () async {
    final service = FakeSavedPlaces()..rows.add(const SavedPlace(placeId: 'p1'));
    final hub = SavedHub(service: service);
    hub.switchAccount('account-a');
    await pumpEventQueue();
    // The delete reaches the server but its answer is lost.
    service.rows.clear();
    service.failWith = SavedOutcome.network;
    expect(await hub.remove('p1'), SavedOutcome.network);
    service.failWith = null;
    await pumpEventQueue();
    expect(hub.contains('p1'), isFalse, reason: 'the re-read shows it is gone');
  });

  test('without an access token no basics are asked for', () async {
    final service = FakeSavedPlaces()..rows.add(const SavedPlace(placeId: 'a1'));
    final places = FakeBasics()..rows = const ['a1'];
    final hub = SavedHub(service: service, places: places, accessToken: () => null);
    hub.switchAccount('account-a');
    await pumpEventQueue();
    await hub.loadBasics();
    expect(places.requests, isEmpty);
  });

  test('a write that times out and commits later is shown once it settles', () async {
    final service = _SlowRemove()..rows.add(const SavedPlace(placeId: 'p1'));
    final hub = SavedHub(service: service, writeTimeout: const Duration(milliseconds: 20));
    hub.switchAccount('account-a');
    await pumpEventQueue();
    expect(await hub.remove('p1'), SavedOutcome.network); // the app stops waiting
    await pumpEventQueue();
    expect(hub.contains('p1'), isTrue, reason: 'the first re-read ran before the delete landed');
    service.finish(); // the delete commits now
    await pumpEventQueue();
    expect(hub.contains('p1'), isFalse, reason: 're-read again once the write settled');
  });

  test('a newer note never lands before an older, timed-out one', () async {
    final service = _GatedNotes()..rows.add(const SavedPlace(placeId: 'p1'));
    final hub = SavedHub(service: service, writeTimeout: const Duration(milliseconds: 20));
    hub.switchAccount('account-a');
    await pumpEventQueue();
    expect(await hub.setNote('p1', 'first'), SavedOutcome.network); // still on its way
    expect(await hub.setNote('p1', 'second'), SavedOutcome.pending, reason: 'not queued behind an unconfirmed write');
    expect(service.sent, ['first']);
    service.release();
    await pumpEventQueue();
    expect(await hub.setNote('p1', 'second'), SavedOutcome.ok);
    expect(service.sent, ['first', 'second']);
    await pumpEventQueue();
    expect(hub.items.single.note, 'second');
  });

  test('an older list read that answers last is dropped', () async {
    final service = _GatedLists()..rows.add(const SavedPlace(placeId: 'p1', note: 'old'));
    final hub = SavedHub(service: service);
    hub.switchAccount('account-a');
    service.releaseNext(); // the first load
    await pumpEventQueue();
    final older = hub.load(); // snapshot: note 'old'
    service.rows[0] = const SavedPlace(placeId: 'p1', note: 'new'); // another phone edits
    final newer = hub.load(); // snapshot: note 'new'
    service.releaseLast(); // the newer answers first
    await pumpEventQueue();
    service.releaseNext(); // then the older
    await older;
    await newer;
    expect(hub.items.single.note, 'new');
  });
}

/// TASK-011 part 1: the rating, the been date and the revision.
void ratingTests() {
  Future<(SavedHub, FakeSavedPlaces)> hubWith(List<SavedPlace> rows) async {
    final service = FakeSavedPlaces()..rows.addAll(rows);
    final hub = SavedHub(service: service);
    hub.switchAccount('account-a');
    await pumpEventQueue();
    return (hub, service);
  }

  test('a stored row is read strictly: your rating and the date only on a place marked as been', () {
    final been = SavedPlace.fromRow({'place_id': 'p1', 'status': 'been', 'note': 'x', 'rating': 4, 'been_at': '2026-12-01T12:00:00+00:00', 'revision': 7})!;
    expect((been.rating, been.beenAt, been.revision), (4, DateTime.utc(2026, 12, 1, 12), 7));
    // A rating outside the range, of the wrong kind, or on a want-to-go place is left out; so is a bad date.
    for (final bad in [0, 6, '5', 4.5, null]) {
      expect(SavedPlace.fromRow({'place_id': 'p1', 'status': 'been', 'rating': bad})!.rating, isNull, reason: '$bad');
    }
    final want = SavedPlace.fromRow({'place_id': 'p1', 'status': 'want_to_go', 'rating': 5, 'been_at': '2026-12-01T12:00:00+00:00'})!;
    expect((want.rating, want.beenAt), (null, null));
    expect(SavedPlace.fromRow({'place_id': 'p1', 'status': 'been', 'been_at': 'yesterday', 'revision': -3})!.beenAt, isNull);
    expect(SavedPlace.fromRow({'place_id': 'p1', 'status': 'been', 'revision': -3})!.revision, 0);
    // A row from before this change has none of the new columns.
    final old = SavedPlace.fromRow({'place_id': 'p1', 'status': 'been', 'note': null})!;
    expect((old.rating, old.beenAt, old.revision), (null, null, 0));
    expect(SavedPlace.fromRow({'place_id': 'p/1', 'status': 'been'}), isNull);
  });

  test('your rating: only on a place marked as been; cleared with the date when it goes back; the hub shows the stored row', () async {
    final (hub, service) = await hubWith(const [SavedPlace(placeId: 'p1')]);
    // Not been yet: the table refuses a rating, and nothing changes.
    expect(await hub.setRating('p1', 4), SavedOutcome.failed);
    expect(hub.items.single.rating, isNull);

    expect(await hub.setStatus('p1', SavedStatus.been), SavedOutcome.ok);
    expect(hub.items.single.beenAt, service.now, reason: "the date is the database's");
    expect(hub.items.single.revision, 1, reason: "and so is the row's version");

    expect(await hub.setRating('p1', 4), SavedOutcome.ok);
    expect(hub.items.single.rating, 4);
    expect(await hub.setRating('p1', 6), SavedOutcome.invalid);
    expect(await hub.setRating('p1', 0), SavedOutcome.invalid);
    expect(hub.items.single.rating, 4, reason: 'a rating outside the range changes nothing');

    // A later note edit doesn't move the date.
    service.now = DateTime.utc(2027, 1, 5);
    expect(await hub.setNote('p1', 'Get the spicy miso'), SavedOutcome.ok);
    expect(hub.items.single.beenAt, DateTime.utc(2026, 12, 1, 12));

    expect(await hub.setRating('p1', null), SavedOutcome.ok);
    expect(hub.items.single.rating, isNull, reason: 'null clears it');
    expect(await hub.setRating('p1', 5), SavedOutcome.ok);

    // Back to want to go: the database clears the rating and the date, and the hub shows that.
    expect(await hub.setStatus('p1', SavedStatus.wantToGo), SavedOutcome.ok);
    expect((hub.items.single.rating, hub.items.single.beenAt), (null, null));
    expect(service.rows.single.rating, isNull);
    // Been again: a new date.
    expect(await hub.setStatus('p1', SavedStatus.been), SavedOutcome.ok);
    expect(hub.items.single.beenAt, DateTime.utc(2027, 1, 5));
  });

  test('a change made against an older version of the row changes nothing, and Saved shows what is stored', () async {
    final (hub, service) = await hubWith([SavedPlace(placeId: 'p1', status: SavedStatus.been, note: 'old', rating: 3, beenAt: DateTime.utc(2026, 11, 30), revision: 3)]);
    // Another phone (or a write of this one that answered late) changed the row.
    service.rows[0] = service.rows[0].copyWith(note: 'from the other phone', rating: 5, revision: 4);

    expect(await hub.setNote('p1', 'mine'), SavedOutcome.stale);
    await pumpEventQueue();
    expect(service.rows.single.note, 'from the other phone', reason: 'the older write changed nothing');
    expect((hub.items.single.note, hub.items.single.rating, hub.items.single.revision), ('from the other phone', 5, 4), reason: 'read again');
    expect(savedMessage(SavedOutcome.stale), contains('changed somewhere else'));

    // Now this phone's change is made against the current version, and applies.
    expect(await hub.setNote('p1', 'mine'), SavedOutcome.ok);
    expect((service.rows.single.note, service.rows.single.revision), ('mine', 5));

    // A place removed elsewhere: the change finds no row, and the list is read again.
    service.rows.clear();
    expect(await hub.setRating('p1', 2), SavedOutcome.stale);
    await pumpEventQueue();
    expect(hub.items, isEmpty);
  });

  test('a place removed and saved again elsewhere is a new row: a change made against the old one changes nothing', () async {
    final (hub, service) = await hubWith(const []);
    expect(await hub.add('p1'), SavedOutcome.ok);
    final first = hub.items.single;
    expect((first.rowId, first.revision), ('fake-row-1', 0), reason: 'the bookmark knows its stored row at once');

    // Another phone removes it and saves it again: a new row, at revision 0 again.
    service.rows.clear();
    await service.add('p1');
    expect((service.rows.single.rowId, service.rows.single.revision), ('fake-row-2', 0));

    expect(await hub.setNote('p1', 'late note'), SavedOutcome.stale);
    await pumpEventQueue();
    expect(service.rows.single.note, isNull, reason: 'the new row is untouched');
    expect(hub.items.single.rowId, 'fake-row-2', reason: 'read again');
  });

  test('Remove deletes only the row the screen showed: never a rating added since, or a place saved again', () async {
    final (hub, service) = await hubWith([const SavedPlace(placeId: 'p1', rowId: 'r1', revision: 1)]);
    final shown = hub.items.single;

    // Another phone marks it as been and rates it after this screen opened.
    service.rows[0] = service.rows[0].copyWith(status: SavedStatus.been, rating: 5, revision: 3);
    expect(await hub.remove('p1', expected: shown), SavedOutcome.stale);
    await pumpEventQueue();
    expect(service.rows.single.rating, 5, reason: 'the rating is not deleted unseen');
    expect(hub.items.single.rating, 5, reason: 'read again');

    // Removed and saved again elsewhere: a new row, also kept.
    final seen = hub.items.single;
    service.rows.clear();
    await service.add('p1');
    expect(await hub.remove('p1', expected: seen), SavedOutcome.stale);
    expect(service.rows, hasLength(1));

    // Against the row as stored, it is removed.
    await hub.load();
    expect(await hub.remove('p1'), SavedOutcome.ok);
    expect(service.rows, isEmpty);
    expect(hub.items, isEmpty);
  });

  test('a removal queued behind a pending write deletes only the row there was at the tap', () async {
    final service = _GatedNotes()..rows.add(const SavedPlace(placeId: 'p1', rowId: 'r1', revision: 1));
    final hub = SavedHub(service: service);
    hub.switchAccount('account-a');
    await pumpEventQueue();

    final note = hub.setNote('p1', 'first'); // still on its way
    final removal = hub.remove('p1'); // the pick's bookmark, tapped meanwhile
    // Another phone rates it, and a list read lands before the removal runs.
    service.rows[0] = service.rows[0].copyWith(status: SavedStatus.been, rating: 5, revision: 4);
    await hub.load();
    expect(hub.items.single.rating, 5);
    service.release();

    expect(await note, SavedOutcome.stale);
    expect(await removal, SavedOutcome.stale, reason: 'the row at the tap is gone');
    expect(service.rows.single.rating, 5, reason: 'the newer row survives');
  });

  test('saving and unsaving at once: the unsave removes the row the save made', () async {
    final (hub, service) = await hubWith(const []);
    final add = hub.add('p1');
    final removal = hub.remove('p1');
    expect((await add, await removal), (SavedOutcome.ok, SavedOutcome.ok));
    expect(service.rows, isEmpty);
    expect(hub.items, isEmpty);
  });

  test('a change confirmed on the row the screen showed never applies to a newer one read meanwhile', () async {
    final (hub, service) = await hubWith([SavedPlace(placeId: 'p1', rowId: 'r1', status: SavedStatus.been, rating: 3, beenAt: DateTime.utc(2026, 11, 30), revision: 1)]);
    final shown = hub.items.single;

    // While the "Move back?" dialog is open, another phone rates it 5 and the list is read again.
    service.rows[0] = service.rows[0].copyWith(rating: 5, revision: 2);
    await hub.load();
    expect(hub.items.single.rating, 5);

    // The person confirmed removing a rating of 3, not the 5 they never saw.
    expect(await hub.setStatus('p1', SavedStatus.wantToGo, expected: shown), SavedOutcome.stale);
    expect((service.rows.single.status, service.rows.single.rating), (SavedStatus.been, 5));

    // The same for a star tapped on the older row.
    expect(await hub.setRating('p1', null, expected: shown), SavedOutcome.stale);
    expect(service.rows.single.rating, 5);
  });
}

/// Note updates that settle only when released, recording what was sent.
class _GatedNotes extends FakeSavedPlaces {
  final sent = <String?>[];
  final _gates = <Completer<void>>[];
  void release() {
    for (final g in _gates) {
      if (!g.isCompleted) g.complete();
    }
  }

  @override
  Future<(SavedOutcome, SavedPlace?)> update(
    SavedPlace expected, {
    SavedStatus? status,
    String? note,
    bool clearNote = false,
    int? rating,
    bool clearRating = false,
  }) async {
    sent.add(note);
    if (sent.length == 1) {
      final g = Completer<void>();
      _gates.add(g);
      await g.future;
    }
    return super.update(expected, status: status, note: note, clearNote: clearNote, rating: rating, clearRating: clearRating);
  }
}

/// List reads that take their snapshot at once and answer when released.
class _GatedLists extends FakeSavedPlaces {
  final _pending = <(Completer<void>, List<SavedPlace>)>[];
  void releaseNext() => _pending.removeAt(0).$1.complete();
  void releaseLast() => _pending.removeLast().$1.complete();

  @override
  Future<List<SavedPlace>?> list() async {
    final snapshot = List.of(rows);
    final gate = Completer<void>();
    _pending.add((gate, snapshot));
    await gate.future;
    return snapshot;
  }
}

/// A remove that commits only when told to (a slow network).
class _SlowRemove extends FakeSavedPlaces {
  final _done = Completer<void>();
  void finish() {
    rows.clear();
    _done.complete();
  }

  @override
  Future<SavedOutcome> remove(SavedPlace expected) async {
    await _done.future;
    return SavedOutcome.ok;
  }
}
