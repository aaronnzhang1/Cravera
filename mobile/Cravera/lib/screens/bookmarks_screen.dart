import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/app_colors.dart';
import '../core/routes.dart';
import '../core/session.dart';
import '../services/place_viewer.dart';
import '../services/saved_hub.dart';
import '../services/saved_places_service.dart';
import '../widgets/glass.dart';
import '../widgets/place_details_section.dart';
import '../widgets/saved_map.dart';

/// Saved (TASK-004): the signed-in person's places, in Want to go and Been,
/// grouped by city. Each place's name and address are fetched fresh when this
/// screen opens (Google's terms don't allow storing them).
class BookmarksScreen extends StatefulWidget {
  const BookmarksScreen({super.key});

  @override
  State<BookmarksScreen> createState() => _BookmarksScreenState();
}

class _BookmarksScreenState extends State<BookmarksScreen> {
  SavedStatus _tab = SavedStatus.wantToGo;
  bool _showMap = false;
  bool _asked = false;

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

  @override
  Widget build(BuildContext context) {
    final session = AppSessionScope.of(context);
    final hub = session.saved;
    final text = Theme.of(context).textTheme;
    // The list may finish loading after this screen opened.
    if (!_asked && hub.status == SavedLoadStatus.loaded && hub.items.isNotEmpty) {
      _asked = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => hub.loadBasics());
    }
    final bottom = 24 + MediaQuery.paddingOf(context).bottom;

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

    final places = hub.byStatus(_tab);
    final groups = <String, List<SavedPlace>>{};
    for (final p in places) {
      final b = hub.basics(p.placeId);
      groups.putIfAbsent(b?.city ?? (b == null && hub.basicsStatus == SavedLoadStatus.loading ? 'Loading…' : 'Other places'), () => []).add(p);
    }

    return ListView(
      padding: EdgeInsets.fromLTRB(16, 8, 16, bottom),
      children: [
        PageHeader(
          title: 'Saved',
          subtitle: hub.items.isEmpty ? 'Places you save show up here.' : '${hub.items.length} ${hub.items.length == 1 ? 'place' : 'places'}',
        ),
        SegmentedButton<SavedStatus>(
          segments: [
            ButtonSegment(value: SavedStatus.wantToGo, label: Text('Want to go (${hub.byStatus(SavedStatus.wantToGo).length})')),
            ButtonSegment(value: SavedStatus.been, label: Text('Been (${hub.byStatus(SavedStatus.been).length})')),
          ],
          selected: {_tab},
          onSelectionChanged: (s) => setState(() => _tab = s.first),
        ),
        if (mapsAvailable && places.isNotEmpty)
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: () => setState(() => _showMap = !_showMap),
              icon: Icon(_showMap ? Icons.view_list_rounded : Icons.map_outlined),
              label: Text(_showMap ? 'Show list' : 'Show map'),
              style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            ),
          ),
        const SizedBox(height: 8),
        if (hub.status == SavedLoadStatus.loading && hub.items.isEmpty)
          const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))
        else if (hub.status == SavedLoadStatus.failed && hub.items.isEmpty)
          _Prompt(
            icon: Icons.cloud_off_rounded,
            title: "Couldn't load your saved places",
            body: 'Check your connection and try again.',
            action: OutlinedButton(onPressed: hub.load, child: const Text('Try again')),
          )
        else if (places.isEmpty)
          _Prompt(
            icon: _tab == SavedStatus.wantToGo ? Icons.bookmark_add_outlined : Icons.check_circle_outline_rounded,
            title: _tab == SavedStatus.wantToGo ? 'Nothing saved yet' : 'No places marked as been',
            body: _tab == SavedStatus.wantToGo
                ? 'Tap the bookmark on a pick you like.'
                : 'Open a saved place and mark it as Been after you go.',
          )
        else if (_showMap && mapsAvailable)
          SavedMap(places: places, hub: hub, onOpen: (p) => _openPlace(context, p))
        else ...[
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
          for (final entry in groups.entries) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 8, 4, 6),
              child: Text(entry.key, style: text.titleMedium),
            ),
            for (final p in entry.value)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: _SavedRow(place: p, basics: hub.basics(p.placeId), onTap: () => _openPlace(context, p)),
              ),
          ],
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

class _SavedRow extends StatelessWidget {
  final SavedPlace place;
  final SavedBasics? basics;
  final VoidCallback onTap;
  const _SavedRow({required this.place, required this.basics, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final b = basics;
    final hub = AppSessionScope.of(context).saved;
    final title = b == null
        ? (hub.basicsStatus == SavedLoadStatus.loading || hub.basicsStatus == SavedLoadStatus.idle
            ? 'Loading…'
            : 'Name not loaded: Saved shows names for your newest ${SavedHub.maxPlaces} places')
        : b.missing
            ? 'No longer on Google Maps'
            : b.name ?? "Couldn't load this place";
    return Glass(
      padding: EdgeInsets.zero,
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
          child: Row(
            children: [
              Icon(place.status == SavedStatus.been ? Icons.check_circle_rounded : Icons.bookmark_rounded,
                  color: place.status == SavedStatus.been ? AppColors.sage : AppColors.accent),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: text.titleMedium, maxLines: 2, overflow: TextOverflow.ellipsis),
                    if (b?.address != null)
                      Text(b!.address!, style: text.bodySmall?.copyWith(color: AppColors.textMuted), maxLines: 1, overflow: TextOverflow.ellipsis),
                    if (place.note != null) ...[
                      const SizedBox(height: 4),
                      Text(place.note!, style: text.bodyMedium, maxLines: 2, overflow: TextOverflow.ellipsis),
                    ],
                  ],
                ),
              ),
              const Icon(Icons.chevron_right_rounded, color: AppColors.textMuted),
            ],
          ),
        ),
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
