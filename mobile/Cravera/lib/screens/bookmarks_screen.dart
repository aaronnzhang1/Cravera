import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/app_colors.dart';
import '../core/opening_hours.dart';
import '../core/routes.dart';
import '../core/session.dart';
import '../core/units.dart';
import '../models/place_details.dart';
import '../models/restaurant.dart';
import '../services/location_service.dart' show SearchLocation;
import '../services/place_viewer.dart';
import '../services/saved_hub.dart';
import '../services/saved_places_service.dart';
import '../widgets/glass.dart';
import '../widgets/place_details_section.dart';
import '../widgets/saved_map.dart';
import 'home_screen.dart' show directionsUri;

/// Saved (TASK-004, redesigned in TASK-011 PR 2): the signed-in person's
/// places. Want to go: city chips, search, nearest first, a one-tap "Mark as
/// been". Been: your totals, photos, your rating and note, "Go again".
/// Each place's name and address are fetched fresh when this screen opens
/// (Google's terms don't allow storing them).
class BookmarksScreen extends StatefulWidget {
  const BookmarksScreen({super.key});

  @override
  State<BookmarksScreen> createState() => _BookmarksScreenState();
}

enum _WantSort { nearest, newest }

enum _BeenSort { topRated, recent }

class _BookmarksScreenState extends State<BookmarksScreen> {
  SavedStatus _tab = SavedStatus.wantToGo;
  bool _showMap = false;
  bool _asked = false;

  /// Want to go's city chip; null for All.
  String? _city;
  bool _searching = false;
  final _search = TextEditingController();
  _WantSort _wantSort = _WantSort.nearest;
  _BeenSort _beenSort = _BeenSort.topRated;

  /// The account the search words and filters were chosen for.
  int? _filtersGeneration;

  /// Redraws when an open place shown closes, its hours stop being fresh, or
  /// a failed place's wait ends, so an idle screen never keeps recommending a
  /// closed place. Replaced on every build; never for a moment already past.
  Timer? _hoursTimer;

  void _redrawIn(Duration? wait) {
    _hoursTimer?.cancel();
    _hoursTimer = wait == null
        ? null
        : Timer(wait, () {
            if (mounted) setState(() {});
          });
  }

  @override
  void dispose() {
    _hoursTimer?.cancel();
    _search.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Once per visit: fresh names and addresses for the saved places.
    if (_asked) return;
    final hub = AppSessionScope.of(context).saved;
    if (hub.status == SavedLoadStatus.loaded) {
      _asked = true;
      // Each visit re-reads the stored rows (cheap, our own database) before
      // the fresh names, so Saved never shows an out-of-date list for long.
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        await hub.load();
        await hub.loadBasics();
      });
    }
  }

  /// Metres from where searches happen to [p], when both are known.
  int? _meters(SearchLocation? from, SavedBasics? b) {
    final lat = b?.latitude;
    final lng = b?.longitude;
    if (from == null || lat == null || lng == null) return null;
    return metersBetween(from.latitude, from.longitude, lat, lng);
  }

  /// What a place's hours say now: "Open until 10 PM" (open) or "Closed
  /// now"; null when its hours weren't asked for or Google said nothing.
  ({String label, bool open})? _openState(SavedHours? h, bool use24h, DateTime now) {
    if (h == null || h.openNow == null) return null;
    if (h.openNow == true) {
      final line = hoursLine(
        now: now,
        closesAt: h.closesAt,
        closesLocal: h.closesLocal,
        hoursDate: h.hoursDate,
        dayEndsAt: h.dayEndsAt,
        today: h.hoursToday,
        use24h: use24h,
      );
      if (line != null) return (label: line.label, open: true);
    }
    return (label: 'Closed now', open: false);
  }

  /// The search box's words, matched on the phone (no call): name, cuisine,
  /// address, city or your note.
  bool _matches(SavedPlace p, SavedBasics? b) {
    final q = _search.text.trim().toLowerCase();
    if (q.isEmpty) return true;
    return [b?.name, b?.cuisine, b?.address, b?.city, p.note].any((s) => s != null && s.toLowerCase().contains(q));
  }

  @override
  Widget build(BuildContext context) {
    final session = AppSessionScope.of(context);
    final hub = session.saved;
    final text = Theme.of(context).textTheme;
    // Another account: nothing typed or chosen for the previous one stays
    // (search words can be a note or an address), and its place names are
    // asked for (once its list has loaded, below).
    if (_filtersGeneration != hub.generation) {
      if (_filtersGeneration != null) _asked = false;
      _filtersGeneration = hub.generation;
      _search.clear();
      _searching = false;
      _city = null;
      _showMap = false;
    }
    // The list may finish loading after this screen opened.
    if (!_asked && hub.status == SavedLoadStatus.loaded && hub.items.isNotEmpty) {
      _asked = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => hub.loadBasics());
    }
    final safeBottom = MediaQuery.paddingOf(context).bottom;
    final bottom = 24 + safeBottom;

    if (!session.isSignedIn) {
      return ListView(
        padding: EdgeInsets.fromLTRB(16, 8, 16, bottom),
        children: [
          const PageHeader(title: 'Saved', subtitle: 'Places you want to try and places you loved.'),
          _Prompt(
            icon: Icons.bookmark_add_outlined,
            title: 'Create an account to save places',
            body: 'Saved places stay with your account on any phone.',
            // Pushed, so Back returns here and the guest session is kept.
            action: FilledButton(onPressed: () => context.push(AppRoutes.signUp), child: const Text('Create account')),
          ),
        ],
      );
    }

    final from = session.searchLocation;
    final cityCount = {for (final p in hub.items) ?hub.basics(p.placeId)?.city}.length;
    final inTab = hub.byStatus(_tab);
    // Want to go's chips: each city with how many places, most first.
    final cities = <String, int>{};
    if (_tab == SavedStatus.wantToGo) {
      for (final p in inTab) {
        final c = hub.basics(p.placeId)?.city;
        if (c != null) cities[c] = (cities[c] ?? 0) + 1;
      }
    }
    final chips = cities.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    final city = cities.containsKey(_city) ? _city : null;

    final places = [
      for (final p in inTab)
        if (_matches(p, hub.basics(p.placeId)) && (city == null || hub.basics(p.placeId)?.city == city)) p,
    ];
    final nearest = from != null && _wantSort == _WantSort.nearest;
    if (_tab == SavedStatus.wantToGo && nearest) {
      // Nearest first; places without a location keep their order, after.
      final order = {for (final (i, p) in places.indexed) p.placeId: i};
      int key(SavedPlace p) => _meters(from, hub.basics(p.placeId)) ?? 1 << 40;
      places.sort((a, b) {
        final byDistance = key(a).compareTo(key(b));
        return byDistance != 0 ? byDistance : order[a.placeId]!.compareTo(order[b.placeId]!);
      });
    } else if (_tab == SavedStatus.been) {
      final never = DateTime.fromMillisecondsSinceEpoch(0);
      int recent(SavedPlace a, SavedPlace b) => (b.beenAt ?? never).compareTo(a.beenAt ?? never);
      places.sort(_beenSort == _BeenSort.recent ? recent : (a, b) {
        final byRating = (b.rating ?? 0).compareTo(a.rating ?? 0);
        return byRating != 0 ? byRating : recent(a, b);
      });
    }
    final showMapButton = mapsAvailable && places.isNotEmpty;

    // "Open now from your list" (TASK-011 PR 3): hours for the 3 nearest Want
    // to go places only (each is a paid Enterprise lookup), kept 15 minutes.
    final use24h = MediaQuery.alwaysUse24HourFormatOf(context);
    final byDistance = <(SavedPlace, int)>[
      if (from != null)
        for (final p in hub.byStatus(SavedStatus.wantToGo))
          if (_meters(from, hub.basics(p.placeId)) case final m?) (p, m),
    ]..sort((a, b) => a.$2.compareTo(b.$2));
    final checked = byDistance.take(3).toList();
    if (_tab == SavedStatus.wantToGo && checked.isNotEmpty) {
      final ids = [for (final (p, _) in checked) p.placeId];
      WidgetsBinding.instance.addPostFrameCallback((_) => hub.loadHours(ids));
    }
    // Each judged by the latest the server's clock can read (the phone's own
    // may be slow, fast or changed), so a closed place is never shown open.
    final serverNow = {for (final (p, _) in checked) p.placeId: hub.hoursServerNow(p.placeId) ?? DateTime.now()};
    final openStates = {
      for (final (p, _) in checked) p.placeId: _openState(hub.hours(p.placeId), use24h, serverNow[p.placeId]!),
    };
    final openNow = [for (final (p, m) in checked) if (openStates[p.placeId]?.open == true) (p, m)].firstOrNull;
    // The next moment what is shown can change: a shown open place closing,
    // hours going stale, or a failed place's wait ending (then they are asked
    // for again). Only moments still ahead: a past one would redraw at once,
    // again and again.
    Duration? redraw;
    for (final (p, _) in checked) {
      for (final wait in [
        if (openStates[p.placeId]?.open == true) hub.hours(p.placeId)?.closesAt?.difference(serverNow[p.placeId]!),
        hub.hoursExpiresIn(p.placeId),
        hub.hoursRetryIn(p.placeId),
      ]) {
        if (wait != null && wait > Duration.zero && (redraw == null || wait < redraw)) redraw = wait;
      }
    }
    _redrawIn(_tab == SavedStatus.wantToGo ? redraw : null);

    final list = ListView(
      padding: EdgeInsets.fromLTRB(16, 8, 16, bottom + (showMapButton ? 72 : 0)),
      children: [
        PageHeader(
          title: 'Saved',
          subtitle: hub.items.isEmpty
              ? 'Places you save show up here.'
              : [
                  '${hub.items.length} ${hub.items.length == 1 ? 'place' : 'places'}',
                  if (cityCount > 0) '$cityCount ${cityCount == 1 ? 'city' : 'cities'}',
                ].join(' · '),
          trailing: hub.items.isEmpty
              ? null
              : IconButton(
                  tooltip: _searching ? 'Close search' : 'Search your saved places',
                  icon: Icon(_searching ? Icons.close_rounded : Icons.search_rounded),
                  onPressed: () => setState(() {
                    _searching = !_searching;
                    if (!_searching) _search.clear();
                  }),
                ),
        ),
        if (_searching)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: TextField(
              controller: _search,
              autofocus: true,
              textInputAction: TextInputAction.search,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                hintText: 'Name, cuisine, city or note',
                prefixIcon: Icon(Icons.search_rounded),
              ),
            ),
          ),
        SegmentedButton<SavedStatus>(
          segments: [
            ButtonSegment(value: SavedStatus.wantToGo, label: Text('Want to go (${hub.byStatus(SavedStatus.wantToGo).length})')),
            ButtonSegment(value: SavedStatus.been, label: Text('Been (${hub.byStatus(SavedStatus.been).length})')),
          ],
          selected: {_tab},
          onSelectionChanged: (s) => setState(() {
            _tab = s.first;
            _showMap = false;
          }),
        ),
        const SizedBox(height: 12),
        if (hub.status == SavedLoadStatus.loading && hub.items.isEmpty)
          const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))
        else if (hub.status == SavedLoadStatus.failed && hub.items.isEmpty)
          _Prompt(
            icon: Icons.cloud_off_rounded,
            title: "Couldn't load your saved places",
            body: 'Check your connection and try again.',
            action: OutlinedButton(onPressed: hub.load, child: const Text('Try again')),
          )
        else if (inTab.isEmpty)
          _Prompt(
            icon: _tab == SavedStatus.wantToGo ? Icons.bookmark_add_outlined : Icons.check_circle_outline_rounded,
            title: _tab == SavedStatus.wantToGo ? 'Nothing saved yet' : 'No places marked as been',
            body: _tab == SavedStatus.wantToGo
                ? 'Tap the bookmark on a pick you like.'
                : 'Tap the check on a place in Want to go after you go.',
          )
        else ...[
          if (_tab == SavedStatus.been) _BeenTotals(been: inTab, hub: hub),
          // Also while a city is chosen, so All stays in reach.
          if (_tab == SavedStatus.wantToGo && (chips.length > 1 || city != null))
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final (label, value) in [('All', null), for (final c in chips) ('${c.key} · ${c.value}', c.key)])
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text(label),
                        selected: city == value,
                        showCheckmark: false,
                        // Dark when chosen, with light text, for contrast.
                        selectedColor: AppColors.textPrimary,
                        labelStyle: TextStyle(color: city == value ? AppColors.background : AppColors.textPrimary),
                        onSelected: (_) => setState(() => _city = value),
                      ),
                    ),
                ],
              ),
            ),
          if (_tab == SavedStatus.wantToGo && openNow != null)
            _OpenNowCard(
              place: openNow.$1,
              basics: hub.basics(openNow.$1.placeId),
              hours: hub.hours(openNow.$1.placeId),
              label: openStates[openNow.$1.placeId]!.label,
              meters: openNow.$2,
              onOpen: () => _openPlace(context, openNow.$1),
            ),
          _ListHeading(
            title: _tab == SavedStatus.wantToGo ? 'Your list' : "Places you've been",
            sort: _tab == SavedStatus.wantToGo
                ? (from == null
                    ? null
                    : _SortMenu(
                        label: nearest ? 'Nearest first' : 'Newest first',
                        options: const ['Nearest first', 'Newest first'],
                        onSelected: (i) => setState(() => _wantSort = _WantSort.values[i]),
                      ))
                : _SortMenu(
                    label: _beenSort == _BeenSort.topRated ? 'Your top rated' : 'Most recent',
                    options: const ['Your top rated', 'Most recent'],
                    onSelected: (i) => setState(() => _beenSort = _BeenSort.values[i]),
                  ),
          ),
          if (hub.basicsStatus == SavedLoadStatus.failed)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  Expanded(child: Text("Couldn't load place names.", style: text.bodyMedium?.copyWith(color: AppColors.textSecondary))),
                  TextButton(onPressed: hub.loadBasics, child: const Text('Try again')),
                ],
              ),
            ),
          if (places.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Text('No saved places match.', textAlign: TextAlign.center, style: text.bodyLarge?.copyWith(color: AppColors.textSecondary)),
            )
          else if (_showMap && mapsAvailable)
            SavedMap(
              // A new set of places (a city chip, a search) is a new map, which
              // fits its pins as it opens; a new order or other rebuilds keep
              // the camera.
              key: ValueKey((places.map((p) => p.placeId).toList()..sort()).join(',')),
              places: places,
              hub: hub,
              onOpen: (p) => _openPlace(context, p),
            )
          else
            for (final p in places)
              Padding(
                // Keyed by place, so a row's state (a pending Mark as been)
                // stays with its place when the list is filtered or re-sorted.
                key: ValueKey(p.placeId),
                padding: const EdgeInsets.only(bottom: 10),
                child: _tab == SavedStatus.wantToGo
                    ? _WantRow(
                        place: p,
                        basics: hub.basics(p.placeId),
                        meters: _meters(from, hub.basics(p.placeId)),
                        open: openStates[p.placeId],
                        onTap: () => _openPlace(context, p),
                      )
                    : _BeenCard(place: p, basics: hub.basics(p.placeId), hub: hub, onOpen: () => _openPlace(context, p)),
              ),
          // Places data outside a Google map needs Google's credit.
          Padding(
            padding: const EdgeInsets.only(top: 12, left: 4),
            child: Semantics(
              label: 'Google Maps',
              image: true,
              excludeSemantics: true,
              child: Align(
                alignment: Alignment.centerLeft,
                child: Image.asset('assets/images/google_maps_logo.png', height: 16, fit: BoxFit.contain),
              ),
            ),
          ),
        ],
      ],
    );
    if (!showMapButton) return list;
    return Stack(
      children: [
        Positioned.fill(child: list),
        Positioned(
          left: 0,
          right: 0,
          bottom: 16 + safeBottom,
          child: Center(
            child: FilledButton.icon(
              onPressed: () => setState(() => _showMap = !_showMap),
              icon: Icon(_showMap ? Icons.view_list_rounded : Icons.map_outlined),
              label: Text(_showMap ? 'List' : 'Map'),
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.textPrimary,
                foregroundColor: AppColors.background,
                minimumSize: const Size(48, 48),
                padding: const EdgeInsets.symmetric(horizontal: 20),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// Opens the place's full page (the smart card's), its details loaded now:
  /// one Place Details request per opening, nothing ahead of time.
  void _openPlace(BuildContext context, SavedPlace place) {
    final hub = AppSessionScope.of(context).saved;
    // A row or pin built for a previous account can still be tapped before
    // the screen redraws: only open places the current account has saved.
    if (!hub.contains(place.placeId)) return;
    // The account at the tap, captured once: the builder below runs again on
    // later rebuilds (after a switch, too), and the first frame may come late.
    final generation = hub.generation;
    showModalBottomSheet<void>(
      context: context,
      // Above the floating nav bar, so its buttons are never covered.
      useRootNavigator: true,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: AppColors.background,
      builder: (context) => _SavedPlaceSheet(placeId: place.placeId, hub: hub, generation: generation),
    );
  }
}

/// A saved place's full page, with Saved's own controls (Want to go / Been,
/// note, remove) at the top. It owns the page's details loader for as long
/// as it is on screen.
class _SavedPlaceSheet extends StatefulWidget {
  final String placeId;
  final SavedHub hub;

  /// [SavedHub.generation] when the place was tapped.
  final int generation;
  const _SavedPlaceSheet({required this.placeId, required this.hub, required this.generation});

  @override
  State<_SavedPlaceSheet> createState() => _SavedPlaceSheetState();
}

class _SavedPlaceSheetState extends State<_SavedPlaceSheet> {
  late final PlaceViewer _viewer = PlaceViewer(places: widget.hub.places, placeId: widget.placeId);

  /// The account the sheet was opened for. Once it changes, the sheet (still
  /// on screen while it animates away) shows nothing of either account.
  int get _generation => widget.generation;
  bool _watchingPop = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Stop loading the moment the sheet is popped (Close, swipe, account
    // change), not when its exit animation ends.
    if (_watchingPop) return;
    final route = ModalRoute.of(context);
    if (route == null) return;
    _watchingPop = true;
    route.popped.then((_) => _viewer.close());
    // Load only for the account that tapped, and only if the sheet is still
    // open (an account change may have popped it before its first frame).
    if (route.isCurrent && widget.hub.generation == _generation && widget.hub.contains(widget.placeId)) {
      unawaited(_viewer.load());
    } else {
      _viewer.close();
    }
  }

  @override
  void dispose() {
    _viewer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final hub = widget.hub;
    // The sheet ends above the keyboard, so a focused note field scrolls into
    // the part of the page that is really visible.
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.92,
      minChildSize: 0.5,
      maxChildSize: 0.92,
      builder: (context, scroll) => ListenableBuilder(
        listenable: Listenable.merge([hub, _viewer]),
        builder: (context, _) {
          final text = Theme.of(context).textTheme;
          // The place may have been removed (or the account changed) meanwhile.
          final sameAccount = hub.generation == _generation;
          if (!sameAccount) _viewer.close();
          final current = sameAccount ? hub.items.where((p) => p.placeId == widget.placeId).firstOrNull : null;
          if (current == null) {
            return ListView(
              controller: scroll,
              children: const [SizedBox(height: 120, child: Center(child: Text('This place is no longer saved.')))],
            );
          }
          final basics = hub.basics(current.placeId);
          final details = _viewer.details;
          return PlacePage(
            scroll: scroll,
            media: _viewer,
            title: basics?.name ?? 'Saved place',
            details: details,
            header: [
              // Always in this slot, so the controls below keep their place
              // (and a note draft) when the address arrives late.
              if (basics?.address != null)
                Text(basics!.address!, style: text.bodyMedium?.copyWith(color: AppColors.textMuted))
              else
                const SizedBox.shrink(),
              const SizedBox(height: 16),
              _SavedControls(place: current, basics: basics, hub: hub, showMapsLink: details?.mapsUri == null),
              const SizedBox(height: 8),
            ],
            pending: _viewer.status == PlaceViewStatus.failed ? DetailsFailed(onRetry: _viewer.load) : const DetailsThinking(),
          );
        },
      ),
      ),
    );
  }
}

class _Prompt extends StatelessWidget {
  final IconData icon;
  final String title;
  final String body;
  final Widget? action;
  const _Prompt({required this.icon, required this.title, required this.body, this.action});

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Glass(
      padding: const EdgeInsets.fromLTRB(20, 28, 20, 20),
      child: Column(
        children: [
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(shape: BoxShape.circle, color: AppColors.accentSoft),
            child: Icon(icon, color: AppColors.accent, size: 30),
          ),
          const SizedBox(height: 16),
          Text(title, style: text.titleLarge, textAlign: TextAlign.center),
          const SizedBox(height: 6),
          Text(body, textAlign: TextAlign.center, style: text.bodyMedium?.copyWith(color: AppColors.textMuted)),
          if (action != null) ...[const SizedBox(height: 18), action!],
        ],
      ),
    );
  }
}

/// A list's heading with its sort menu, when it has one.
class _ListHeading extends StatelessWidget {
  final String title;
  final Widget? sort;
  const _ListHeading({required this.title, required this.sort});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 8, 0, 4),
      child: Row(
        children: [
          Expanded(child: Text(title, style: Theme.of(context).textTheme.titleMedium)),
          // Both wrap at large text sizes on narrow phones.
          // Held to the right edge, in line with the cards below.
          if (sort != null) Flexible(child: Align(alignment: Alignment.centerRight, child: sort!)),
        ],
      ),
    );
  }
}

class _SortMenu extends StatelessWidget {
  final String label;
  final List<String> options;
  final ValueChanged<int> onSelected;
  const _SortMenu({required this.label, required this.options, required this.onSelected});

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<int>(
      tooltip: 'Sort: $label',
      onSelected: onSelected,
      itemBuilder: (_) => [for (final (i, o) in options.indexed) PopupMenuItem(value: i, child: Text(o))],
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(child: Text(label, style: Theme.of(context).textTheme.labelLarge?.copyWith(color: AppColors.accent))),
            const Icon(Icons.expand_more_rounded, color: AppColors.accent),
          ],
        ),
      ),
    );
  }
}

/// The title of a saved place's row: its name, or why there is none.
String _titleOf(SavedBasics? b, SavedHub hub) => b == null
    ? (hub.basicsStatus == SavedLoadStatus.loading || hub.basicsStatus == SavedLoadStatus.idle
        ? 'Loading…'
        : 'Name not loaded: Saved shows names for your newest ${SavedHub.maxPlaces} places')
    : b.missing
        ? 'No longer on Google Maps'
        : b.name ?? "Couldn't load this place";

/// A plain tile where a photo would be (Want to go rows have none, by the
/// maintainer's choice: each photo is a paid call).
class _PlainTile extends StatelessWidget {
  final double size;
  const _PlainTile({required this.size});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: AppColors.surface2, borderRadius: BorderRadius.circular(16)),
      child: const Icon(Icons.restaurant_rounded, color: AppColors.textMuted),
    );
  }
}

/// A Want to go row: name, cuisine and distance (or city), your note, and a
/// one-tap "Mark as been".
class _WantRow extends StatefulWidget {
  final SavedPlace place;
  final SavedBasics? basics;
  final int? meters;

  /// Its hours now, for the 3 nearest places only.
  final ({String label, bool open})? open;
  final VoidCallback onTap;
  const _WantRow({required this.place, required this.basics, required this.meters, this.open, required this.onTap});

  @override
  State<_WantRow> createState() => _WantRowState();
}

class _WantRowState extends State<_WantRow> {
  bool _busy = false;

  Future<void> _markBeen(SavedHub hub, String name) async {
    final messenger = ScaffoldMessenger.of(context);
    // Saved's page and the account at the tap: the answer is told only there
    // (the row itself is gone after a move, so `mounted` can't say).
    final route = ModalRoute.of(context);
    final generation = hub.generation;
    setState(() => _busy = true);
    // Sent against the row this button was drawn with.
    final outcome = await hub.setStatus(widget.place.placeId, SavedStatus.been, expected: widget.place);
    if (mounted) setState(() => _busy = false);
    if (hub.generation != generation || (route != null && !route.isCurrent)) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(outcome == SavedOutcome.ok ? '$name moved to Been.' : savedMessage(outcome))));
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final hub = AppSessionScope.of(context).saved;
    final b = widget.basics;
    final title = _titleOf(b, hub);
    final meters = widget.meters;
    final details = [?b?.cuisine, meters != null ? formatDistance(meters) : b?.city].nonNulls.join(' · ');
    return Glass(
      padding: EdgeInsets.zero,
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: widget.onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 10, 6, 10),
          child: Row(
            children: [
              const _PlainTile(size: 56),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: text.titleMedium, maxLines: 2, overflow: TextOverflow.ellipsis),
                    if (details.isNotEmpty)
                      Text(
                        details,
                        style: text.bodySmall?.copyWith(color: AppColors.textSecondary),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        semanticsLabel: [?b?.cuisine, meters != null ? spokenDistance(meters) : b?.city].nonNulls.join(', '),
                      ),
                    if (widget.open case final open?)
                      Text(
                        open.label,
                        style: text.bodySmall?.copyWith(
                          color: open.open ? AppColors.sage : AppColors.textSecondary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    if (widget.place.note != null) ...[
                      const SizedBox(height: 4),
                      Text(widget.place.note!, style: text.bodyMedium, maxLines: 2, overflow: TextOverflow.ellipsis),
                    ],
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Mark ${b?.name ?? 'this place'} as been',
                onPressed: _busy ? null : () => _markBeen(hub, b?.name ?? 'This place'),
                icon: const Icon(Icons.check_rounded),
                color: AppColors.accent,
                style: IconButton.styleFrom(
                  minimumSize: const Size(48, 48),
                  side: BorderSide(color: AppColors.accent.withValues(alpha: 0.45), width: 1.5),
                  backgroundColor: AppColors.accent.withValues(alpha: 0.08),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// "Open now from your list": the nearest of the 3 checked Want to go places
/// that Google says is open now, with "Let's go" (directions to it).
class _OpenNowCard extends StatelessWidget {
  final SavedPlace place;
  final SavedBasics? basics;
  final SavedHours? hours;
  final String label;
  final int meters;
  final VoidCallback onOpen;
  const _OpenNowCard({
    required this.place,
    required this.basics,
    required this.hours,
    required this.label,
    required this.meters,
    required this.onOpen,
  });

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final b = basics;
    final lat = b?.latitude;
    final lng = b?.longitude;
    final directions = lat == null || lng == null
        ? null
        : directionsUri(Restaurant(placeId: place.placeId, name: b?.name ?? '', latitude: lat, longitude: lng));
    final details = [?b?.cuisine, ?hours?.priceLevel, '${formatDistance(meters)} from you'].join(' · ');
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 4),
      child: Semantics(
        container: true,
        child: Glass(
          padding: EdgeInsets.zero,
          child: InkWell(
            borderRadius: BorderRadius.circular(20),
            onTap: onOpen,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(width: 8, height: 8, decoration: const BoxDecoration(color: AppColors.sage, shape: BoxShape.circle)),
                      const SizedBox(width: 6),
                      // Wraps at large text sizes on narrow phones.
                      Flexible(child: Text('Open now from your list', style: text.labelLarge?.copyWith(color: AppColors.sage))),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(b?.name ?? 'Saved place', style: text.titleLarge, maxLines: 2, overflow: TextOverflow.ellipsis),
                  Text(details, style: text.bodySmall?.copyWith(color: AppColors.textSecondary)),
                  Text(label, style: text.bodyMedium?.copyWith(color: AppColors.sage, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 10),
                  FilledButton.icon(
                    onPressed: directions == null
                        ? null
                        : () async {
                            final messenger = ScaffoldMessenger.of(context);
                            if (!await launchUrl(directions, mode: LaunchMode.externalApplication)) {
                              messenger.showSnackBar(const SnackBar(content: Text('Could not open navigation app.')));
                            }
                          },
                    icon: const Icon(Icons.near_me_rounded),
                    label: const Text("Let's go"),
                    style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Been's three totals, from the stored rows only: places been, your average
/// rating (of the places you rated), and cities.
class _BeenTotals extends StatelessWidget {
  final List<SavedPlace> been;
  final SavedHub hub;
  const _BeenTotals({required this.been, required this.hub});

  @override
  Widget build(BuildContext context) {
    final rated = [for (final p in been) ?p.rating];
    final average = rated.isEmpty ? null : rated.reduce((a, b) => a + b) / rated.length;
    final cities = {for (final p in been) ?hub.basics(p.placeId)?.city}.length;
    final tiles = [
      ('${been.length}', 'places been', '${been.length} places been'),
      (average == null ? '–' : average.toStringAsFixed(1), 'your average',
          average == null ? 'No ratings yet' : 'Your average rating: ${average.toStringAsFixed(1)} out of ${SavedPlace.maxRating}'),
      ('$cities', cities == 1 ? 'city' : 'cities', '$cities ${cities == 1 ? 'city' : 'cities'}'),
    ];
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        children: [
          for (final (i, (value, label, spoken)) in tiles.indexed) ...[
            if (i > 0) const SizedBox(width: 8),
            Expanded(
              child: Semantics(
                container: true,
                label: spoken,
                excludeSemantics: true,
                child: Glass(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(value, style: text.headlineSmall),
                      Text(label, style: text.bodySmall?.copyWith(color: AppColors.textSecondary)),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// A Been card: the place's photo (credited), name, cuisine and city, your
/// rating (labelled as yours), your note, "Go again" and "Edit note".
class _BeenCard extends StatelessWidget {
  final SavedPlace place;
  final SavedBasics? basics;
  final SavedHub hub;
  final VoidCallback onOpen;
  const _BeenCard({required this.place, required this.basics, required this.hub, required this.onOpen});

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final b = basics;
    final photo = b?.photo;
    final rating = place.rating;
    final lat = b?.latitude;
    final lng = b?.longitude;
    final directions = lat == null || lng == null
        ? null
        : directionsUri(Restaurant(placeId: place.placeId, name: b?.name ?? '', latitude: lat, longitude: lng));
    return Glass(
      padding: EdgeInsets.zero,
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  photo == null ? const _PlainTile(size: 84) : _CardPhoto(photo: photo, hub: hub),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(_titleOf(b, hub), style: text.titleMedium, maxLines: 2, overflow: TextOverflow.ellipsis),
                        if ([?b?.cuisine, ?b?.city].isNotEmpty)
                          Text([?b?.cuisine, ?b?.city].join(' · '),
                              style: text.bodySmall?.copyWith(color: AppColors.textSecondary), maxLines: 1, overflow: TextOverflow.ellipsis),
                        const SizedBox(height: 4),
                        if (rating != null)
                          Semantics(
                            container: true,
                            label: 'Your rating: $rating out of ${SavedPlace.maxRating}',
                            excludeSemantics: true,
                            child: Wrap(
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                for (var i = 1; i <= SavedPlace.maxRating; i++)
                                  Icon(i <= rating ? Icons.star_rounded : Icons.star_outline_rounded, size: 20, color: AppColors.gold),
                                const SizedBox(width: 6),
                                Text('Your rating', style: text.labelMedium?.copyWith(color: AppColors.textSecondary)),
                              ],
                            ),
                          )
                        else
                          TextButton(
                            onPressed: onOpen,
                            style: TextButton.styleFrom(minimumSize: const Size(48, 48), padding: EdgeInsets.zero, alignment: Alignment.centerLeft),
                            child: const Text('How was it? Tap to rate'),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              // Google requires each photo's authors credited with it.
              if (photo != null)
                Wrap(
                  spacing: 8,
                  children: [
                    for (final (i, a) in photo.authors.indexed)
                      LinkText(label: i == 0 ? 'Photo: ${a.name}' : a.name, uri: a.uri, style: text.labelSmall),
                  ],
                ),
              if (place.note != null) ...[
                const SizedBox(height: 4),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(color: AppColors.surface2, borderRadius: BorderRadius.circular(14)),
                  child: Text.rich(
                    TextSpan(children: [
                      TextSpan(text: 'Your note · ', style: TextStyle(fontWeight: FontWeight.w600, color: AppColors.textSecondary)),
                      TextSpan(text: place.note),
                    ]),
                    style: text.bodyMedium,
                  ),
                ),
              ],
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: FilledButton(
                      onPressed: directions == null
                          ? null
                          : () async {
                              final messenger = ScaffoldMessenger.of(context);
                              if (!await launchUrl(directions, mode: LaunchMode.externalApplication)) {
                                messenger.showSnackBar(const SnackBar(content: Text('Could not open navigation app.')));
                              }
                            },
                      style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
                      child: const Text('Go again'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton(
                      onPressed: onOpen,
                      style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
                      child: Text(place.note == null ? 'Add a note' : 'Edit note'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A Been card's photo, asked for only once the card is on screen (a list
/// builds cards a little before they scroll into view, and each photo is a
/// paid call), then kept in the hub while the app is open.
class _CardPhoto extends StatefulWidget {
  final DetailPhoto photo;
  final SavedHub hub;
  const _CardPhoto({required this.photo, required this.hub});

  @override
  State<_CardPhoto> createState() => _CardPhotoState();
}

class _CardPhotoState extends State<_CardPhoto> {
  ScrollPosition? _position;

  bool _checkScheduled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _position?.removeListener(_scheduleCheck);
    _position = Scrollable.maybeOf(context)?.position;
    _position?.addListener(_scheduleCheck);
    _scheduleCheck();
  }

  /// Every rebuild of the card, too: a new sort can move it on screen
  /// without any scroll (cheap; at most once a frame).
  @override
  void didUpdateWidget(_CardPhoto old) {
    super.didUpdateWidget(old);
    _scheduleCheck();
  }

  @override
  void dispose() {
    _position?.removeListener(_scheduleCheck);
    super.dispose();
  }

  /// Checks after the next layout, when the card's position is current (a
  /// scroll notifies before the list has moved its cards).
  void _scheduleCheck() {
    if (_checkScheduled) return;
    _checkScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkScheduled = false;
      _check();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// Asks for the photo once any of it is inside the list's visible area.
  void _check() {
    if (!mounted) return;
    final name = widget.photo.name;
    if (widget.hub.photo(name) != null || widget.hub.photoFailed(name)) return;
    final box = context.findRenderObject();
    final view = Scrollable.maybeOf(context)?.context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return;
    final visible = view is RenderBox && view.attached && view.hasSize
        ? view.localToGlobal(Offset.zero) & view.size
        : Offset.zero & MediaQuery.sizeOf(context);
    if ((box.localToGlobal(Offset.zero) & box.size).overlaps(visible)) widget.hub.loadPhoto(name);
  }

  @override
  Widget build(BuildContext context) {
    final hub = widget.hub;
    final photo = widget.photo;
    final bytes = hub.photo(photo.name);
    return ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: Container(
        width: 84,
        height: 84,
        color: AppColors.surface2,
        child: bytes != null
            ? Image.memory(
                bytes,
                fit: BoxFit.cover,
                semanticLabel: 'Photo of this place',
                errorBuilder: (_, _, _) {
                  WidgetsBinding.instance.addPostFrameCallback((_) => hub.photoBroken(photo.name));
                  return const SizedBox.shrink();
                },
              )
            : hub.photoFailed(photo.name)
                ? IconButton(
                    tooltip: 'Photo didn’t load. Try again',
                    onPressed: () => hub.loadPhoto(photo.name, retry: true),
                    icon: const Icon(Icons.refresh_rounded, color: AppColors.textMuted),
                  )
                : const Icon(Icons.restaurant_rounded, color: AppColors.textMuted),
      ),
    );
  }
}

/// Saved's controls for one place: move it between Want to go and Been,
/// edit its note, open it in Google Maps, or remove it. Every change is
/// confirmed by the server before it shows; a failure says so and keeps the
/// old state.
class _SavedControls extends StatefulWidget {
  final SavedPlace place;
  final SavedBasics? basics;
  final SavedHub hub;

  /// False when the details below already link to Google Maps.
  final bool showMapsLink;
  const _SavedControls({required this.place, required this.basics, required this.hub, required this.showMapsLink});

  @override
  State<_SavedControls> createState() => _SavedControlsState();
}

class _SavedControlsState extends State<_SavedControls> with AutomaticKeepAliveClientMixin {
  // Kept while scrolled out of the page's lazy list, so a note draft (and a
  // save in progress) survives scrolling through the details.
  @override
  bool get wantKeepAlive => true;

  late final TextEditingController _note;

  /// The row the note draft was started from. Save note is sent against it,
  /// so a draft can never overwrite a note changed elsewhere unseen.
  late SavedPlace _noteBase;

  /// The newer row, when the stored note changed elsewhere under a draft
  /// being written. Kept apart from [_noteBase]: a plain save is still sent
  /// against the older row (and changes nothing); only "Replace" in the
  /// dialog that shows this note is sent against it.
  SavedPlace? _conflict;

  bool _busy = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    // The draft and the row it starts from, set together now: a `late`
    // initializer would run on first read, which may be after a newer row
    // has arrived (then a stale draft would look current).
    _note = TextEditingController(text: widget.place.note ?? '');
    _noteBase = widget.place;
  }

  @override
  void didUpdateWidget(_SavedControls old) {
    super.didUpdateWidget(old);
    final p = widget.place;
    if (p.rowId == _noteBase.rowId && p.revision == _noteBase.revision) return;
    final stored = p.note ?? '';
    final draft = _note.text.trim();
    if (p.rowId == _noteBase.rowId && p.note == _noteBase.note) {
      // Only the status or rating changed (or the note is back to the one
      // this draft started from): the draft is still based on this note.
      _noteBase = p;
      _conflict = null;
    } else if (draft == stored) {
      // The field already says what is stored (this phone's own save).
      _noteBase = p;
      _conflict = null;
    } else if (_conflict == null && draft == (_noteBase.note ?? '')) {
      // An untouched field shows the newer note.
      _note.text = stored;
      _noteBase = p;
    } else {
      // Changed elsewhere while this draft was being written: keep the draft
      // and its base; Save note asks before replacing the newer note.
      _conflict = p;
    }
  }

  /// Save note. When the note was changed elsewhere, asks first, showing that
  /// note: "Replace" is sent against exactly the row shown, "Keep that note"
  /// puts it in the field.
  Future<void> _saveNote() async {
    final placeId = widget.place.placeId;
    final conflict = _conflict;
    if (conflict == null) {
      await _run(() => widget.hub.setNote(placeId, _note.text, expected: _noteBase));
      return;
    }
    final stored = conflict.note ?? '';
    final replace = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Replace the note saved elsewhere?'),
        content: Text(stored.isEmpty ? 'Your note was removed on another device.' : 'Saved on another device: “$stored”'),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Keep that note')),
          TextButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('Replace')),
        ],
      ),
    );
    if (replace == null || !mounted) return;
    if (replace) {
      await _run(() => widget.hub.setNote(placeId, _note.text, expected: conflict));
    } else {
      // A newer row arrived while the dialog was open (checked against the
      // hub itself: this sheet may not have rebuilt yet): keep the draft;
      // the line above the field shows the newest note, to choose again.
      final latest = widget.hub.items.where((x) => x.placeId == placeId).firstOrNull;
      if (latest == null || latest.rowId != conflict.rowId || latest.revision != conflict.revision) {
        setState(() => _message = 'That note changed again. Check it above, then save.');
        return;
      }
      setState(() {
        _note.text = stored;
        _noteBase = conflict;
        _conflict = null;
        _message = null;
      });
    }
  }

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _run(Future<SavedOutcome> Function() call, {bool closeOnOk = false}) async {
    // The sheet this runs in: after a slow answer it may already be closing,
    // and then nothing else may be popped in its place.
    final route = ModalRoute.of(context);
    setState(() {
      _busy = true;
      _message = null;
    });
    final outcome = await call();
    if (!mounted) return;
    if (outcome == SavedOutcome.ok && closeOnOk) {
      if (route != null && route.isCurrent) Navigator.of(context).pop();
      return;
    }
    setState(() {
      _busy = false;
      _message = outcome == SavedOutcome.ok ? 'Saved.' : savedMessage(outcome);
    });
  }

  /// Moving a place back to Want to go removes its rating (the database
  /// clears it with the been date), so a rated place asks first.
  Future<void> _setStatus(SavedStatus status) async {
    final p = widget.place;
    if (status == p.status) return;
    if (status == SavedStatus.wantToGo && p.rating != null) {
      final sure = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Move back to Want to go?'),
          content: const Text('Your rating for this place will be removed.'),
          actions: [
            TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Keep as Been')),
            TextButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('Move back')),
          ],
        ),
      );
      if (sure != true || !mounted) return;
    }
    // Sent against the row the person saw (and confirmed about): if it has
    // changed since, nothing changes and Saved shows what is stored.
    await _run(() => widget.hub.setStatus(p.placeId, status, expected: p));
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final text = Theme.of(context).textTheme;
    final p = widget.place;
    final b = widget.basics;
    final maps = Uri.parse('https://www.google.com/maps/search/?api=1&query=${Uri.encodeQueryComponent(b?.name ?? 'Google')}&query_place_id=${p.placeId}');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        SegmentedButton<SavedStatus>(
          segments: const [
            ButtonSegment(value: SavedStatus.wantToGo, label: Text('Want to go')),
            ButtonSegment(value: SavedStatus.been, label: Text('Been')),
          ],
          selected: {p.status},
          onSelectionChanged: _busy ? null : (s) => _setStatus(s.first),
        ),
        // Your own rating and the date, only for a place you have been to (TASK-011).
        if (p.status == SavedStatus.been) ...[
          const SizedBox(height: 16),
          _YourRating(
            rating: p.rating,
            // Tapping the star you gave takes the rating away.
            onRate: _busy ? null : (stars) => _run(() => widget.hub.setRating(p.placeId, stars == p.rating ? null : stars, expected: p)),
          ),
          if (p.beenAt != null)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                'Marked as been on ${MaterialLocalizations.of(context).formatShortDate(p.beenAt!.toLocal())}',
                style: text.bodySmall?.copyWith(color: AppColors.textSecondary),
              ),
            ),
        ],
        const SizedBox(height: 16),
        if (_conflict != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Semantics(
              liveRegion: true,
              child: Text(
                (_conflict!.note ?? '').isEmpty
                    ? 'Your note was removed on another device.'
                    : 'Your note was changed on another device to: “${_conflict!.note}”',
                style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
              ),
            ),
          ),
        TextField(
          controller: _note,
          enabled: !_busy,
          maxLength: SavedPlace.maxNoteLength,
          maxLines: 3,
          minLines: 1,
          decoration: const InputDecoration(labelText: 'Your note', hintText: 'What to order, who to bring…'),
        ),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton(
            onPressed: _busy ? null : _saveNote,
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            child: const Text('Save note'),
          ),
        ),
        if (_message != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Semantics(liveRegion: true, child: Text(_message!, style: text.bodyMedium?.copyWith(color: AppColors.textSecondary))),
          ),
        if (widget.showMapsLink) ...[
          OutlinedButton.icon(
            onPressed: () => launchUrl(maps, mode: LaunchMode.externalApplication),
            icon: const Icon(Icons.map_outlined),
            label: const Text('Open in Google Maps'),
            style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
          ),
          const SizedBox(height: 8),
        ],
        TextButton.icon(
          onPressed: _busy ? null : () => _run(() => widget.hub.remove(p.placeId, expected: p), closeOnOk: true),
          icon: const Icon(Icons.delete_outline_rounded, color: AppColors.danger),
          label: const Text('Remove from Saved', style: TextStyle(color: AppColors.danger)),
          style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
        ),
      ],
    );
  }
}

/// The person's own rating of a place they have been to: five stars, each a
/// button. Labelled as theirs, so it is never taken for Google's rating
/// (TASK-011). [onRate] is null while a change is being saved.
class _YourRating extends StatelessWidget {
  final int? rating;
  final ValueChanged<int>? onRate;
  const _YourRating({required this.rating, required this.onRate});

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final stars = rating ?? 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        // One sentence for screen readers; the stars below are the buttons.
        Semantics(
          container: true,
          label: rating == null ? 'Your rating: not rated yet' : 'Your rating: $rating out of ${SavedPlace.maxRating}',
          excludeSemantics: true,
          child: Text(
            rating == null ? 'Your rating · tap a star' : 'Your rating',
            style: text.labelLarge?.copyWith(color: AppColors.textSecondary),
          ),
        ),
        Wrap(
          children: [
            for (var i = 1; i <= SavedPlace.maxRating; i++)
              SizedBox(
                width: 48,
                height: 48,
                child: IconButton(
                  tooltip: i == rating ? 'Remove your rating' : 'Rate $i ${i == 1 ? 'star' : 'stars'}',
                  onPressed: onRate == null ? null : () => onRate!(i),
                  // Filled or outlined, so the count shows by shape as well as colour.
                  icon: Icon(i <= stars ? Icons.star_rounded : Icons.star_outline_rounded, size: 30),
                  color: AppColors.gold,
                  disabledColor: AppColors.gold.withValues(alpha: 0.45),
                ),
              ),
          ],
        ),
      ],
    );
  }
}
