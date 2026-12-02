import 'dart:async' show Timer, unawaited;
import 'dart:math' as math;
import 'dart:typed_data' show Uint8List;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/app_colors.dart';
import '../core/app_theme.dart' show AppRadius;
import '../core/opening_hours.dart';
import '../core/routes.dart';
import '../core/session.dart';
import '../core/units.dart';
import '../models/place_details.dart';
import '../models/restaurant.dart';
import '../services/craving_search.dart';
import '../services/location_service.dart';
import '../services/places_service.dart';
import '../services/saved_addresses_service.dart';
import '../services/saved_places_service.dart';
import '../widgets/cravera_logo.dart';
import '../widgets/floating_cards.dart';
import '../widgets/glass.dart';
import '../widgets/living_orb.dart';
import '../widgets/place_details_section.dart';
import '../widgets/swipe_decision.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  /// The craving field on Home (its hint changes, so tests find it by key).
  static const cravingFieldKey = Key('craving-input');

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  /// Keeps the drifting cards' state (positions, motion) from Home into the search.
  final _floatingCardsKey = GlobalKey();

  final _promptController = TextEditingController();
  final _repromptController = TextEditingController();

  /// Keeps the outcome screen's input the same widget when the keyboard
  /// switches it between the pinned and the fully scrolling layout, so the
  /// field keeps focus and the keyboard stays up.
  final _outcomeInputKey = GlobalKey();

  /// Cravera's newest reply in the chat, and the search it was last scrolled
  /// into view for: each new answer is brought to the top of the view once.
  final _replyKey = GlobalKey();
  int? _replyShownFor;

  /// Whether the chat uses its compact layout (header, thread and input in
  /// one scroll view), set while building it.
  bool _outcomeTight = false;

  /// The account generation the typed drafts belong to: when the account is
  /// lost or replaced, drafts are cleared so the next person never sees them.
  int? _draftsFor;

  /// The search ([CravingSearch.searchId]) the user hid "Narrow it down"
  /// for; any new search, even with the same words, can show it again.
  int? _narrowHiddenFor;

  /// Wakes the screen at the shown pick's next change with no tap ("Closes
  /// soon", closing, the 15 minutes): see [CravingSearch.nextChange].
  Timer? _wake;
  DateTime? _wakeAt;

  void _scheduleWake(CravingSearch search) {
    final at = search.nextChange;
    if (at == _wakeAt) return;
    _wake?.cancel();
    _wakeAt = at;
    if (at == null) return;
    // At the change itself: closing and the end of the day count as reached
    // at that very moment. Should a timer fire a hair early, the rebuild
    // schedules again for the little that is left.
    final wait = search.untilNextChange ?? Duration.zero;
    _wake = Timer(wait, () {
      if (!mounted) return;
      _wakeAt = null;
      if (search.checkFresh()) setState(() {});
    });
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Ask for the device location once, after the first frame (the session
    // isn't reachable from context before then).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final session = AppSessionScope.of(context);
      if (session.searchLocation == null && session.locationProblem == null) {
        session.useDeviceLocation();
      }
      // Coming back to Home later: results that may have closed are dropped.
      session.search.checkFresh();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _wake?.cancel();
    _promptController.dispose();
    _repromptController.dispose();
    super.dispose();
  }

  /// Back from the background: results that may have closed are dropped.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || !mounted) return;
    // The pre-sleep timer measured time without the sleep (Android's timers
    // pause in deep sleep): drop it and schedule again from the corrected clock.
    _wake?.cancel();
    _wake = null;
    _wakeAt = null;
    AppSessionScope.of(context).search.checkFresh();
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final session = AppSessionScope.of(context);
    final search = session.search;
    // A different person now: drop what the previous one typed (after this
    // frame, since clearing a field rebuilds its listeners).
    final generation = session.accountGeneration;
    if (_draftsFor != generation) {
      final changed = _draftsFor != null;
      _draftsFor = generation;
      if (changed) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          _promptController.clear();
          _repromptController.clear();
          // Close any dialog the previous person opened (e.g. "Where should I search?").
          Navigator.of(context, rootNavigator: true).popUntil((route) => route is! PopupRoute);
        });
      }
    }
    _scheduleWake(search);
    return switch (search.status) {
      SearchStatus.idle => _buildIdle(context, session),
      SearchStatus.loading => _buildLoading(context),
      // An expired card is never drawn, even before the next check runs.
      SearchStatus.showing => search.isFresh ? _buildResult(context, session) : _expiredNow(context, search),
      // Nothing fit: the chat lists the closest open places (TASK-UI-5).
      SearchStatus.closest => search.isFresh ? _buildOutcome(context, search) : _expiredNow(context, search),
      SearchStatus.exhausted || SearchStatus.failed || SearchStatus.expired => _buildOutcome(context, search),
    };
  }

  /// Home: one question, the location and one input, over drifting cards and
  /// a breathing orb, so it feels alive (maintainer, 2026-11-26). Nothing
  /// tappable competes with typing (TASK-UI-2).
  Widget _buildIdle(BuildContext context, AppSession session) {
    final text = Theme.of(context).textTheme;
    // LayoutBuilder reruns when the keyboard resizes the body, so [typing] stays current.
    return LayoutBuilder(
      builder: (context, box) {
        // While typing, drop the orb and headline so the input always fits above the
        // keyboard. Read the keyboard from the view: Scaffold hides it from the body's MediaQuery.
        final typing = View.of(context).viewInsets.bottom > 0;
        // Short screens (such as iPhone SE) get a smaller orb.
        final compact = box.maxHeight < 640;
        return Stack(
          fit: StackFit.expand,
          children: [
            if (_drifting(context)) FloatingCards(key: _floatingCardsKey),
            // Fade the cards out toward the bottom, so the examples and the
            // input always sit on a calm background.
            IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      AppColors.background.withValues(alpha: 0),
                      AppColors.background.withValues(alpha: 0.7),
                      AppColors.background,
                    ],
                    stops: const [0.0, 0.6, 0.82],
                  ),
                ),
              ),
            ),
            SafeArea(
              // The floating nav sits behind the keyboard while typing, so don't keep room for it then.
              bottom: !typing,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 520),
                  // Fills the screen as before; scrolls instead of overflowing
                  // when large text makes the page taller than a small phone.
                  child: LayoutBuilder(
                    builder: (context, area) => SingleChildScrollView(
                      child: ConstrainedBox(
                        constraints: BoxConstraints(minWidth: area.maxWidth, minHeight: area.maxHeight),
                        child: IntrinsicHeight(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
                    child: Column(
                      children: [
                        // Where the search looks (left) and the person (right), like a
                        // delivery app's address bar (TASK-UI-5 mockup, 2026-11-29).
                        Row(
                          children: [
                            Flexible(
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: _LocationChip(session: session, onTap: () => _askForPlace(session)),
                              ),
                            ),
                            const SizedBox(width: 12),
                            _AvatarButton(session: session),
                          ],
                        ),
                        const Spacer(),
                        if (!typing) ...[
                          LivingOrb(size: compact ? 64 : 108),
                          SizedBox(height: compact ? 18 : 30),
                          _Greeting(session: session, style: text.displaySmall),
                          const SizedBox(height: 10),
                          Text(
                            'What are you craving?',
                            textAlign: TextAlign.center,
                            style: text.titleMedium?.copyWith(fontSize: 18, color: AppColors.textSecondary),
                          ),
                        ],
                        const Spacer(),
                        _LocationProblemBanner(session: session, onFix: () => _askForPlace(session)),
                        // No preset chips (maintainer, 2026-11-29): the input shows a
                        // changing example instead, so there is nothing to pick from.
                        _CyclingHint(
                          builder: (hint) => _PromptInput(
                            alive: true,
                            fieldKey: HomeScreen.cravingFieldKey,
                            controller: _promptController,
                            isBusy: false,
                            hint: hint,
                            onSend: () => _startSearch(_promptController.text.trim()),
                          ),
                        ),
                        const SizedBox(height: 14),
                        _OpenNowLine(radiusMeters: session.search.radiusMeters),
                      ],
                    ),
                  ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  /// Whether the drifting cards are drawn behind Home and the loading view:
  /// not at large text, where they get in the way of reading (TASK-UI-5).
  static bool _drifting(BuildContext context) => MediaQuery.textScalerOf(context).scale(1) < 1.5;

  /// Shows the out-of-date screen and records the expiry right after this
  /// frame, so everything listening (the nav bar too) updates together.
  Widget _expiredNow(BuildContext context, CravingSearch search) {
    WidgetsBinding.instance.addPostFrameCallback((_) => search.checkFresh());
    return _buildOutcome(context, search);
  }

  Widget _buildLoading(BuildContext context) {
    // The same drifting cards as Home keep moving behind Cravera at work
    // (one widget, moved between the two screens by its key, so they don't jump).
    return PopScope(
      canPop: false,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (_drifting(context)) FloatingCards(key: _floatingCardsKey),
          Center(
            child: _LoadingView(
              understanding: AppSessionScope.of(context).search.understanding,
              understood: AppSessionScope.of(context).search.understood,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildResult(BuildContext context, AppSession session) {
    final search = session.search;
    return _PickView(
      restaurant: search.current!,
      photo: search.currentPhoto,
      session: session,
      onNo: search.next,
      onYes: _onYes,
      onNewCraving: _newCraving,
      onRefine: _onReprompt,
      narrowDown: search.offerRefine && _narrowHiddenFor != search.searchId
          ? _NarrowDown(
              controller: _repromptController,
              onSubmit: _onReprompt,
              onHide: () => setState(() => _narrowHiddenFor = search.searchId),
            )
          : null,
    );
  }

  /// Back to Home for a new craving, with an empty field: the last craving's
  /// words are not left there to type into (TASK-UI-5).
  void _newCraving() {
    _promptController.clear();
    _repromptController.clear();
    AppSessionScope.of(context).search.reset();
  }

  /// True from a tap on Search until its request starts, so a second tap
  /// while waiting (for the profile, or the place) can't send a second one.
  bool _starting = false;

  Future<void> _startSearch(String prompt) async {
    if (_starting) return;
    _starting = true;
    try {
      await _startSearchOnce(prompt);
    } finally {
      _starting = false;
    }
  }

  Future<void> _startSearchOnce(String prompt) async {
    if (prompt.isEmpty || AppSessionScope.of(context).search.status == SearchStatus.loading) return;
    final session = AppSessionScope.of(context);
    if (session.locationChanging) {
      // Searching now would use the area the user is leaving.
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Still finding your location. Try again in a moment.')),
      );
      return;
    }
    // The craving belongs to whoever typed it: if another account takes over
    // while the place dialog is open, nothing from it is used.
    final generation = session.accountGeneration;
    if (session.searchLocation == null) {
      final gotPlace = await _askForPlace(session, generation);
      if (!gotPlace || !mounted || session.accountGeneration != generation) return;
    }

    final near = session.searchLocation;
    if (near == null || session.accountGeneration != generation) return;
    // A refine draft belongs to the search it was typed for.
    _repromptController.clear();
    // Right after sign-in, wait for the profile so its distance is used.
    await session.profileReady;
    if (!mounted || session.accountGeneration != generation) return;
    // The place may have changed while waiting: search where Home shows now.
    final nearNow = session.searchLocation;
    if (nearNow == null || session.locationChanging) return;
    await session.search.start(prompt, nearNow);
  }

  /// Adds the user's extra words to the craving and searches again.
  void _onReprompt(String extra) {
    if (extra.trim().isEmpty) return;
    _repromptController.clear();
    final search = AppSessionScope.of(context).search;
    search.refine(extra).then((_) {
      if (mounted) _promptController.text = search.query;
    });
  }

  void _onYes() {
    final session = AppSessionScope.of(context);
    final search = session.search;
    // Never send someone to a place based on an old "open now", or while
    // the search area is changing.
    if (session.locationChanging || !search.checkFresh()) return;
    final current = search.current;
    if (current == null) return;
    _showNavOptions(context, current, search);
  }

  /// Out of results, nothing found, or a failed search: say which, and offer
  /// the next step (refine, try again, or start over).
  Widget _buildOutcome(BuildContext context, CravingSearch search) {
    // A long thread (many messages, large text, small phone) could leave the
    // newest reply out of view: scroll it to the top once per answer. Older
    // messages stay above it, the suggestions below. In the compact layout
    // "New search" scrolls too, so there scroll only as far as needed.
    if (_replyShownFor != search.searchId) {
      _replyShownFor = search.searchId;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final reply = _replyKey.currentContext;
        if (reply == null || !reply.mounted) return;
        if (_outcomeTight) {
          // Only as far as needed, but a reply taller than the view starts at
          // its first line rather than its last.
          final box = reply.findRenderObject();
          final view = Scrollable.maybeOf(reply)?.position.viewportDimension;
          if (box is RenderBox && view != null && box.size.height > view) {
            Scrollable.ensureVisible(reply, alignment: 0);
          } else {
            Scrollable.ensureVisible(reply, alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
          }
        } else {
          Scrollable.ensureVisible(reply, alignment: 0);
        }
      });
    }
    final text = Theme.of(context).textTheme;
    final failed = search.status == SearchStatus.failed;
    final expired = search.status == SearchStatus.expired || !search.isFresh;
    // Cheaper / Closer found nothing that beats the card. Only what this
    // search found (one page of Google's places), never "none is open".
    final relative = search.nothingRelative ?? search.relativeMiss;
    // Places came back but none fit: list the closest ones, said plainly.
    final closest = expired ? const <Restaurant>[] : search.closestPlaces;
    final compared = search.comparedTo;
    final (title, detail) = expired
        ? ('These results are out of date.', 'Places may have closed since. Search again to see what is open now.')
        : search.queryTooLong
            ? ('That craving is too long.', 'Keep it under ${CravingSearch.maxQueryLength} characters and search again.')
            : failed
                ? searchErrorText(search.error ?? PlacesSearchError.server)
                : closest.isNotEmpty
                    ? (
                        'No exact match in this search.',
                        compared == null
                            ? 'These open places came closest.'
                            : 'These open places are $compared, but may not fit your craving.',
                      )
                : relative != null
                    ? ("Couldn't find a $relative match.", 'Try other words, or search again.')
                : search.noNewPlaces
                    ? ('No new matches found.', 'Try other words.')
                : search.foundNothing
                    // What this one search found, never a claim about the area.
                    ? (search.messages.length > 1
                        ? ("This search didn't find an open match.", 'Try other words, or pick a way forward.')
                        : ("This search didn't find an open match for “${search.query}”.", 'Try other words, or pick a way forward.'))
                // Only what this search showed: it saw one page of Google's
                // places (maybe at one price, maybe without its extra search),
                // so never "every open match".
                    : ('No more results from this search.', 'Add something to narrow or change it.');
    // Retrying only helps when the request itself was fine.
    final canRetry = expired || (failed && search.error != PlacesSearchError.rejected);
    // Out of matches (none, or all rejected): the concierge suggests ways on.
    final canRefine = !canRetry && !failed;
    // Each is one refine of this search: the words are sent as typed text would
    // be, so a hint says what is asked for, never what the answer will be.
    const similar = (Icons.auto_awesome_rounded, 'Something similar', 'Ask for food like this', 'something similar');
    const surprise = (Icons.shuffle_rounded, 'Surprise me', 'Let Cravera choose', 'surprise me');
    final suggestions = search.foundNothing || closest.isNotEmpty
        ? const [similar, (Icons.restaurant_menu_rounded, 'Any cuisine', 'Ask for any kind of food', 'any cuisine'), surprise]
        : const [
            (Icons.savings_outlined, 'Cheaper', 'Ask for lower prices', 'cheaper'),
            (Icons.swap_horiz_rounded, 'Something different', 'Ask for another kind of food', 'something different'),
            surprise,
          ];
    // The answer arrives piece by piece, once per search.
    var piece = 0;
    Widget appear(String name, Widget child, {VoidCallback? onShown}) => _Appear(
          key: ValueKey('appear-${search.searchId}-$name'),
          delay: Duration(milliseconds: 40 * piece++),
          onShown: onShown,
          child: child,
        );
    // Not a roadblock page: the answer reads like the next turn of a chat
    // (maintainer, 2026-11-27), with one-tap ways forward and the input
    // pinned at the bottom like Home's.
    return LayoutBuilder(
      builder: (context, box) {
        // Read the keyboard from the view: Scaffold hides it from the body's MediaQuery.
        final typing = View.of(context).viewInsets.bottom > 0;
        // Below this height (a short phone on its side with the keyboard up)
        // the whole screen scrolls instead, so the input is never squeezed.
        final tight = box.maxHeight < 300;
        // Too little room for a fixed "New search" plus a usable thread (short
        // sideways phone, keyboard up): everything scrolls together instead.
        final cramped = box.maxHeight < 160;
        _outcomeTight = tight;
        final header = Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: _newCraving,
            icon: const Icon(Icons.arrow_back_rounded, size: 20),
            label: const Text('New search'),
          ),
        );
        final conversation = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(height: typing ? 4 : 16),
            // One bubble per message the guest sent, like a chat thread.
            if (!search.queryTooLong)
              for (final (i, message) in search.messages.indexed) ...[
                if (i > 0) const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerRight,
                  child: _Bubble(fromGuest: true, child: Text(message, style: text.bodyLarge)),
                ),
              ],
            const SizedBox(height: 12),
            appear(
              'reply',
              Row(
                key: _replyKey,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const CraveraLogo(size: 36),
                  const SizedBox(width: 10),
                  Flexible(
                    child: _Bubble(
                      fromGuest: false,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(title, style: text.titleMedium),
                          const SizedBox(height: 4),
                          Text(detail, style: text.bodyMedium?.copyWith(color: AppColors.textSecondary)),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (canRefine)
              Padding(
                padding: const EdgeInsets.only(left: 46, top: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // The closest open places, from this answer: a tap opens
                    // one as the pick, without another search.
                    for (final place in closest) ...[
                      appear(
                        'place-${place.placeId}',
                        // Seen from the moment it is visible (and tappable).
                        onShown: () => search.closestRowShown(place.placeId),
                        _ClosestRow(
                          place: place,
                          onOpen: () {
                            HapticFeedback.selectionClick();
                            search.openClosest(place.placeId);
                          },
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
                    if (closest.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(4, 6, 4, 8),
                        child: Text(
                          'OR CHANGE THE SEARCH',
                          style: text.labelSmall?.copyWith(color: AppColors.textMuted, letterSpacing: 1.1),
                        ),
                      ),
                    for (final (icon, label, hint, words) in suggestions) ...[
                      appear(
                        'way-$words',
                        _WayForward(
                          icon: icon,
                          label: label,
                          hint: hint,
                          onTap: () {
                            HapticFeedback.selectionClick();
                            _onReprompt(words);
                          },
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
                  ],
                ),
              ),
          ],
        );
        final Widget? footer = canRetry
            ? FilledButton.icon(
                onPressed: search.retry,
                icon: const Icon(Icons.refresh_rounded),
                label: Text(expired ? 'Search again' : 'Try again'),
              )
            : canRefine
                ? _PromptInput(
                    key: _outcomeInputKey,
                    controller: _repromptController,
                    isBusy: false,
                    hint: 'Tell me more…',
                    sendTooltip: 'Search again',
                    onSend: () => _onReprompt(_repromptController.text),
                  )
                : null;
        return SafeArea(
          bottom: !typing,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                // Compact (short screen or keyboard up): "New search" stays fixed
                // above; the thread and the input scroll together below it.
                child: cramped
                    ? SingleChildScrollView(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [header, conversation, const SizedBox(height: 8), ?footer],
                        ),
                      )
                    : tight
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          header,
                          Expanded(
                            child: SingleChildScrollView(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [conversation, const SizedBox(height: 8), ?footer],
                              ),
                            ),
                          ),
                        ],
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          header,
                          Expanded(child: SingleChildScrollView(child: conversation)),
                          const SizedBox(height: 8),
                          ?footer,
                        ],
                      ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// Lets the user pick where to search: a typed place, or the device
  /// location again. Returns true once a location is set.
  Future<bool> _askForPlace(AppSession session, [int? generation]) async {
    final opened = generation ?? session.accountGeneration;
    final choice = await showModalBottomSheet<_PlaceChoice>(
      context: context,
      // Above the nav bar, and tall enough to stay clear of the keyboard.
      useRootNavigator: true,
      isScrollControlled: true,
      // However tall it grows (a short window, large text), it stays below the status bar.
      useSafeArea: true,
      builder: (_) => _PlaceSheet(
        session: session,
        // The same account as the check below: taken before the sheet opens.
        openedFor: opened,
        offerDeviceLocation: session.searchLocation?.isDevice != true,
      ),
    );
    // Another account took over meanwhile: its location is not the previous person's to set.
    if (choice == null || !mounted || session.accountGeneration != opened) return false;
    if (choice.useDevice) {
      final before = session.searchLocation;
      await session.useDeviceLocation();
      final problem = session.locationProblem;
      if (problem != null && mounted) {
        // Say so, because the bar may still show an earlier typed place.
        // Never echo the place: messages can outlive the screen (even sign out).
        final keeping = before != null ? ' Still searching the place you set.' : '';
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${locationProblemText(problem)}$keeping')));
      }
      return session.searchLocation != null;
    }
    // The place the guest saw named and confirmed in the sheet.
    final place = choice.place;
    if (place == null) return false;
    session.useFoundPlace(place);
    return true;
  }

}

// ---------------------------------------------------------------------------
// Loading view — full screen, no auto-dismiss
// ---------------------------------------------------------------------------

class _LoadingView extends StatefulWidget {
  /// True until the server has read the craving (the first step).
  final bool understanding;

  /// What Cravera understood, as labels; empty when it went by the guest's
  /// own words; null before it knows.
  final List<String>? understood;
  const _LoadingView({required this.understanding, required this.understood});
  @override
  State<_LoadingView> createState() => _LoadingViewState();
}

/// Shows the concierge working through its steps, so the wait explains itself.
class _LoadingViewState extends State<_LoadingView> {
  static const _steps = ['Understanding your craving', "Checking what's open nearby", 'Choosing your best match'];
  /// Steps finished. The first finishes when the craving has really been
  /// read; the others follow on a timer while the search runs.
  int _done = 0;
  bool _advancing = false;

  @override
  void initState() {
    super.initState();
    if (!widget.understanding) _start();
  }

  @override
  void didUpdateWidget(_LoadingView old) {
    super.didUpdateWidget(old);
    if (!widget.understanding) _start();
  }

  void _start() {
    if (_advancing) return;
    _advancing = true;
    _done = 1;
    _advance();
  }

  Future<void> _advance() async {
    while (mounted && _done < _steps.length - 1) {
      await Future<void>.delayed(const Duration(milliseconds: 850));
      if (!mounted) return;
      setState(() => _done++);
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const CraveraLogo(size: 112, thinking: true),
          const SizedBox(height: 36),
          Text('On it…', style: text.headlineSmall),
          const SizedBox(height: 20),
          for (var i = 0; i < _steps.length; i++)
            Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Pending steps use the muted text color, which still meets AA contrast.
                    SizedBox.square(
                      dimension: 20,
                      child: i < _done
                          ? const Icon(Icons.check_circle_rounded, size: 20, color: AppColors.sage)
                          : i == _done
                          // Reduce Motion: a still icon instead of a spinner.
                          ? (MediaQuery.disableAnimationsOf(context)
                                ? const Icon(Icons.radio_button_checked_rounded, size: 20, color: AppColors.accent)
                                : const CircularProgressIndicator(strokeWidth: 2, color: AppColors.accent))
                          : const Icon(Icons.circle_outlined, size: 20, color: AppColors.textMuted),
                    ),
                    const SizedBox(width: 12),
                    // Flexible lets a long step wrap on narrow phones with large text.
                    Flexible(
                      child: Text(
                        _steps[i],
                        style: text.bodyLarge?.copyWith(color: i <= _done ? AppColors.textSecondary : AppColors.textMuted),
                      ),
                    ),
                  ],
                ),
              ),
          // What Cravera understood (TASK-UI-4): from the server's reading of
          // the craving only, never place data, shown once it is known.
          if (widget.understood case final labels? when labels.isNotEmpty) ...[
            const SizedBox(height: 16),
            Semantics(
              liveRegion: true,
              label: 'Cravera understood: ${labels.join(', ')}',
              excludeSemantics: true,
              child: Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [for (final l in labels) _UnderstoodChip(label: l)],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _UnderstoodChip extends StatelessWidget {
  final String label;
  const _UnderstoodChip({required this.label});

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: AppColors.accentSoft,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Text(label, style: Theme.of(context).textTheme.labelLarge?.copyWith(color: AppColors.textPrimary)),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Inline restaurant card (replaces the bottom sheet)
// ---------------------------------------------------------------------------

/// The pick, full screen: the photo as a hero, then the facts, refine chips
/// and big No / Yes buttons in thumb reach. Every fact shown comes from
/// Places; the reasons are built by the server from Places facts.
/// Shown above the place when nothing open fit the craving and the server
/// sent the closest places instead (TASK-006), so they aren't taken as matches.
class _ClosestOnlyNote extends StatelessWidget {
  /// "cheaper" or "closer" after those refines: the judge saw only the places
  /// that beat the card, so no claim about everything open nearby.
  final String? comparedTo;
  const _ClosestOnlyNote({this.comparedTo});

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.info_outline_rounded, size: 18, color: AppColors.textMuted),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              comparedTo == null
                  ? "We didn't find an exact match. These are the closest results."
                  : "This one is $comparedTo, but it may not fit your craving exactly.",
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: AppColors.textMuted),
            ),
          ),
        ],
      ),
    );
  }
}

class _PickView extends StatelessWidget {
  final Restaurant restaurant;
  final Uint8List? photo;
  final AppSession session;
  final VoidCallback onNo;
  final VoidCallback onYes;
  final VoidCallback onNewCraving;
  final ValueChanged<String> onRefine;

  /// "Narrow it down" (after several Nos), or null.
  final Widget? narrowDown;

  const _PickView({
    required this.restaurant,
    required this.photo,
    required this.session,
    required this.onNo,
    required this.onYes,
    required this.onNewCraving,
    required this.onRefine,
    required this.narrowDown,
  });

  /// The toolbar is fixed above the card when the space above the footer is
  /// at least this tall (dp); in less, it scrolls with the card.
  static const pinToolbarFrom = 320.0;

  /// One-tap refines: label, and the words sent to the server with the
  /// current intent (TASK-002), so each one changes the search.
  static const refines = [('Cheaper', 'cheaper'), ('Closer', 'closer'), ('Something else', 'something different')];

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final saved = session.isBookmarked(restaurant.placeId);
    // The row the bookmark is drawn with: a tap acts on this, not on what a
    // list read may have brought since.
    final savedRow = session.savedRow(restaurant.placeId);
    final hasAddress = (restaurant.address ?? '').trim().isNotEmpty;
    final checked = session.search.currentDetails?.details?.why ?? const <String>[];
    final why = checked.isNotEmpty ? checked : restaurant.reasons;

    return LayoutBuilder(
      builder: (context, box) {
        // The photo gives up the room the toolbar takes (about 60 dp), so the
        // place's name starts where it would without a toolbar.
        final photoHeight = (box.maxHeight * 0.42 - 60).clamp(160.0, 420.0);
        // While typing in "Narrow it down", the footer keeps only that field,
        // so it fits above the keyboard even on a short or sideways phone.
        // Read the keyboard from the view: Scaffold hides it from the body's MediaQuery.
        final typing = View.of(context).viewInsets.bottom > 0;
        final toolbar = _CardToolbar(
          leading: _RoundIcon(
            icon: Icons.arrow_back_rounded,
            color: AppColors.textPrimary,
            tooltip: 'New craving',
            onPressed: onNewCraving,
          ),
          title: session.search.query,
          trailing: _RoundIcon(
            icon: saved ? Icons.bookmark_rounded : Icons.bookmark_outline_rounded,
            color: saved ? AppColors.accent : AppColors.textPrimary,
            tooltip: saved ? 'Remove bookmark' : 'Bookmark',
            onPressed: () => _toggleSaved(context, session, restaurant, shownSaved: saved, shownRow: savedRow),
          ),
        );
        return Column(
          children: [
            // "New craving" and the bookmark sit in a toolbar above the card,
            // never over it. With room (any upright phone) the toolbar is
            // fixed, so they stay in reach however far the card is scrolled
            // (TASK-UI-5). In a short space (a sideways phone, a small
            // window, the keyboard up) the card needs the room more: the
            // toolbar is then the card's first row and scrolls with it.
            Expanded(
              child: LayoutBuilder(
                builder: (context, room) {
                  final pinned = room.maxHeight >= pinToolbarFrom;
                  return Column(
                    children: [
                      // The same slots either way, so the card keeps its
                      // scroll position and photo when this switches.
                      pinned ? toolbar : const SizedBox.shrink(),
                      // Swipe the card: right is "Let's go", left is "Not this" (the
                      // buttons below do the same). Clipped so a tilted card never
                      // covers the toolbar or the footer.
                      Expanded(
                        child: ClipRect(
                          child: SwipeDecision(
                            key: ValueKey('swipe-${restaurant.placeId}'),
                            onLeft: onNo,
                            onRight: onYes,
                            child: SingleChildScrollView(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  pinned ? const SizedBox.shrink() : toolbar,
                                  _PhotoArea(
                                    key: ValueKey(restaurant.placeId),
                                    height: photoHeight,
                                    restaurant: restaurant,
                                    photo: photo,
                                    search: session.search,
                                  ),
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        if (session.search.closestOnly) ...[
                                          _ClosestOnlyNote(comparedTo: session.search.comparedTo),
                                          const SizedBox(height: 12),
                                        ],
                                        Text(
                                          restaurant.name,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: text.headlineMedium,
                                        ),
                                        const SizedBox(height: 10),
                                        // At a glance: rating, kind, price, distance as tidy pills.
                                        _FactPills(restaurant: restaurant, near: session.search.near),
                                        const SizedBox(height: 8),
                                        _HoursRow(restaurant: restaurant),
                                        if (hasAddress) ...[
                                          const SizedBox(height: 8),
                                          Row(
                                            children: [
                                              const Icon(Icons.place_outlined, size: 16, color: AppColors.textMuted),
                                              const SizedBox(width: 4),
                                              Expanded(
                                                child: Text(
                                                  restaurant.address!.trim(),
                                                  maxLines: 1,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: text.bodySmall?.copyWith(color: AppColors.textMuted),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ],
                                        // Why this pick: facts the server checked for this craving
                                        // (ADR 0005), else the Places-only reasons from search.
                                        if (why.isNotEmpty) ...[
                                          const SizedBox(height: 14),
                                          Wrap(
                                            spacing: 8,
                                            runSpacing: 8,
                                            children: [for (final w in why) _WhyChip(label: w)],
                                          ),
                                        ],
                                        // TASK-UI-4: Cravera's take and more, loaded as the place shows.
                                        PlaceDetailsSection(search: session.search, restaurant: restaurant),
                                        // Places data shown outside a Google map needs this credit
                                        // (the official logo, unmodified), at the end of the card.
                                        const _GoogleMapsCredit(),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
            // Refine chips and Not this / Let's go stay on screen and in thumb reach,
            // above the home indicator, whatever the screen height or text size.
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Offstage (not `if`) keeps every footer child in its place,
                    // so "Narrow it down" keeps its open state when the keyboard opens.
                    Offstage(
                      offstage: typing,
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            // Cheaper compares with this place's price: without one, it can't (TASK-006).
                            for (final (label, words) in refines)
                              if (words != 'cheaper' || restaurant.priceLevel != null) ...[
                              ActionChip(label: Text(label), onPressed: () => onRefine(words)),
                              const SizedBox(width: 8),
                            ],
                          ],
                        ),
                      ),
                    ),
                    narrowDown ?? const SizedBox.shrink(),
                    Offstage(
                      offstage: typing,
                      child: Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Row(
                          children: [
                            // At least 56 dp, taller when large text needs it (never clipped).
                            Expanded(
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(minHeight: 56),
                                child: OutlinedButton.icon(
                                  onPressed: () {
                                    HapticFeedback.lightImpact();
                                    onNo();
                                  },
                                  icon: const Icon(Icons.close_rounded),
                                  label: const Text('Not this'),
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(minHeight: 56),
                                child: FilledButton.icon(
                                  onPressed: () {
                                    HapticFeedback.mediumImpact();
                                    onYes();
                                  },
                                  icon: const Icon(Icons.near_me_rounded),
                                  label: const Text("Let's go"),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Location bar — where searches happen, with a way to change it
// ---------------------------------------------------------------------------

String locationProblemText(LocationProblem problem) => switch (problem) {
  LocationProblem.serviceOff => 'Location is off on this device.',
  LocationProblem.denied => 'Location permission was denied.',
  LocationProblem.deniedForever => 'Location is blocked in settings.',
  LocationProblem.failed => "Couldn't get your location.",
};

/// Google's price level as shown on the card: 0 is free, 1–4 are dollar
/// signs, anything else (or nothing) shows no price.
String? priceLabel(int? level) => switch (level) {
  0 => 'Free',
  1 || 2 || 3 || 4 => '\$' * level!,
  _ => null,
};

/// What to tell the user when a search fails: a title and what to do next.
(String, String) searchErrorText(PlacesSearchError error) => switch (error) {
  PlacesSearchError.network => ('No connection.', 'Check your internet, then try again.'),
  PlacesSearchError.server => ("Search isn't working right now.", 'Try again in a moment.'),
  PlacesSearchError.notConfigured => ("Search isn't set up in this app.", 'Try again, or reinstall the app.'),
  PlacesSearchError.rejected => ('Something went wrong with that search.', 'Try again.'),
  PlacesSearchError.tooMany => ("That's a lot of searches in a short time.", 'Wait a few minutes, then try again.'),
  PlacesSearchError.dailyLimit => ("Cravera has reached today's search limit.", 'Try again tomorrow.'),
};

/// A small glass pill showing where searches happen. Tap it to change.
/// "Cravera" on the left and the location chip at the right edge, on one
/// line when both fit at the guest's text size. When they don't (a narrow
/// phone, large text, a long place name), the chip moves to its own line,
/// still on the right, so the title never shrinks below the chosen size.
/// Where the search looks: "Searching near" over the place, with a round icon,
/// like a delivery app's address bar.
class _LocationChip extends StatelessWidget {
  final AppSession session;
  final VoidCallback onTap;
  const _LocationChip({required this.session, required this.onTap});

  static String labelFor(AppSession session) =>
      session.isLocating ? 'Locating…' : (session.searchLocation?.label ?? 'Set location');

  @override
  Widget build(BuildContext context) {
    final location = session.searchLocation;
    final text = Theme.of(context).textTheme;
    final byGoogle = location?.matchedByGoogle == true && !session.isLocating;
    return Tooltip(
      message: 'Change location',
      child: Glass(
        radius: 999,
        child: InkWell(
          onTap: session.isLocating ? null : onTap,
          // At least 48 dp tall so it is easy to tap, even with small system text.
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(6, 6, 12, 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(shape: BoxShape.circle, color: AppColors.accentSoft),
                    child: Icon(
                      location != null ? Icons.near_me_rounded : Icons.location_off_rounded,
                      size: 18,
                      color: location != null ? AppColors.accent : AppColors.textMuted,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          // A name picked from Google's suggestions is Google's
                          // text: it is credited wherever it is shown (in a
                          // space this small, Google allows its name in words).
                          byGoogle ? 'Searching near · Google\u00A0Maps'
                              // "Near you" already says "near".
                              : (location?.isDevice == true && !session.isLocating ? 'Searching' : 'Searching near'),
                          // The credit is never cut: with it, the line wraps
                          // instead (the two words of the name stay together).
                          maxLines: byGoogle ? null : 1,
                          overflow: byGoogle ? TextOverflow.visible : TextOverflow.ellipsis,
                          style: text.labelSmall?.copyWith(color: AppColors.textMuted, fontWeight: FontWeight.w500),
                        ),
                        Text(
                          labelFor(session),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: text.labelLarge?.copyWith(color: AppColors.textPrimary),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 4),
                  const Icon(Icons.expand_more_rounded, size: 18, color: AppColors.textSecondary),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The person's initial (or a person icon for a guest); opens Profile.
class _AvatarButton extends StatelessWidget {
  final AppSession session;
  const _AvatarButton({required this.session});

  @override
  Widget build(BuildContext context) {
    final name = _Greeting.nameOf(session);
    void open() => context.go(AppRoutes.appProfile);
    return Tooltip(
      message: 'Your profile',
      // The tap goes on the semantics node too: excluding the avatar's own
      // semantics would otherwise leave screen readers a button they can't press.
      child: Semantics(
        button: true,
        label: 'Your profile',
        onTap: open,
        excludeSemantics: true,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: open,
          child: Container(
            width: 48,
            height: 48,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: const RadialGradient(
                center: Alignment(-0.3, -0.4),
                colors: [AppColors.accentLight, AppColors.accent],
              ),
              border: Border.all(color: AppColors.surface, width: 2),
              boxShadow: [BoxShadow(color: AppColors.accent.withValues(alpha: 0.35), blurRadius: 16, offset: const Offset(0, 6))],
            ),
            child: name == null
                ? const Icon(Icons.person_rounded, color: AppColors.onAccent, size: 24)
                : Text(
                    name.characters.first.toUpperCase(),
                    // Fixed size: the letter is a picture of the person, not text to read.
                    textScaler: TextScaler.noScaling,
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(color: AppColors.onAccent, fontSize: 20),
                  ),
          ),
        ),
      ),
    );
  }
}

/// "Good evening, Alex": the time of day, and the name for a signed-in person
/// who has one. Guests (and accounts named "there", the server's stand-in)
/// see only the greeting.
class _Greeting extends StatelessWidget {
  final AppSession session;
  final TextStyle? style;
  const _Greeting({required this.session, required this.style});

  static String? nameOf(AppSession session) {
    if (!session.isSignedIn) return null;
    // First name only: "Sam Rivera" greets as "Sam".
    final name = session.displayName.trim().split(RegExp(r'\s+')).first;
    return name.isEmpty || name.toLowerCase() == 'there' ? null : name;
  }

  static String partOfDay(DateTime now) => switch (now.hour) {
        >= 5 && < 12 => 'Good morning',
        >= 12 && < 17 => 'Good afternoon',
        _ => 'Good evening',
      };

  @override
  Widget build(BuildContext context) {
    final name = nameOf(session);
    final greeting = partOfDay(DateTime.now());
    return Text.rich(
      TextSpan(
        text: name == null ? greeting : '$greeting,\n',
        children: [
          if (name != null) TextSpan(text: name, style: const TextStyle(color: AppColors.accent)),
        ],
      ),
      textAlign: TextAlign.center,
      maxLines: 3,
      overflow: TextOverflow.ellipsis,
      style: style?.copyWith(height: 1.05),
    );
  }
}

/// Shows a different example craving in the empty input every few seconds,
/// in place of the old preset chips. Stays on the first when the system asks
/// for less motion.
class _CyclingHint extends StatefulWidget {
  final Widget Function(String hint) builder;
  const _CyclingHint({required this.builder});

  static const examples = [
    'Try: cozy ramen, not too pricey',
    'Try: tacos, open late',
    'Try: healthy and quick',
    'Try: date-night sushi',
    'Try: a really good burger',
  ];

  @override
  State<_CyclingHint> createState() => _CyclingHintState();
}

class _CyclingHintState extends State<_CyclingHint> {
  Timer? _timer;
  int _index = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _timer?.cancel();
    _timer = MediaQuery.disableAnimationsOf(context)
        ? null
        : Timer.periodic(const Duration(milliseconds: 3500), (_) {
            if (mounted) setState(() => _index = (_index + 1) % _CyclingHint.examples.length);
          });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(_CyclingHint.examples[_index]);
}

/// A live dot and what every answer promises: open right now, within the
/// person's distance.
class _OpenNowLine extends StatefulWidget {
  final int? radiusMeters;
  const _OpenNowLine({required this.radiusMeters});

  /// The server's default when the person hasn't set one (`DEFAULT_RADIUS_M`).
  static const defaultRadiusMeters = 5000;

  @override
  State<_OpenNowLine> createState() => _OpenNowLineState();
}

class _OpenNowLineState extends State<_OpenNowLine> with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(vsync: this, duration: const Duration(seconds: 2));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _pulse.stop();
    } else if (!_pulse.isAnimating) {
      _pulse.repeat();
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final distance = formatRadius(widget.radiusMeters ?? _OpenNowLine.defaultRadiusMeters);
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        AnimatedBuilder(
          animation: _pulse,
          builder: (context, _) => Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: AppColors.sage,
              boxShadow: [
                BoxShadow(color: AppColors.sage.withValues(alpha: 0.5 * (1 - _pulse.value)), spreadRadius: 6 * _pulse.value),
              ],
            ),
          ),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            'Only places open right now · within $distance',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(color: AppColors.textSecondary, fontWeight: FontWeight.w500),
          ),
        ),
      ],
    );
  }
}

/// Explains a location problem above the composer, with a way to fix it.
class _LocationProblemBanner extends StatelessWidget {
  final AppSession session;
  final VoidCallback onFix;
  const _LocationProblemBanner({required this.session, required this.onFix});

  @override
  Widget build(BuildContext context) {
    final problem = session.locationProblem;
    if (problem == null || session.searchLocation != null || session.isLocating) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Glass(
        radius: 18,
        padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
        child: Row(
          children: [
            const Icon(Icons.location_off_rounded, size: 18, color: AppColors.textMuted),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '${locationProblemText(problem)} Type a place instead.',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: AppColors.textSecondary),
              ),
            ),
            TextButton(onPressed: onFix, child: const Text('Set place')),
          ],
        ),
      ),
    );
  }
}

/// What the guest chose in the place sheet: a place they confirmed, or the
/// device location.
class _PlaceChoice {
  final SearchLocation? place;
  final bool useDevice;
  const _PlaceChoice.found(SearchLocation this.place) : useDevice = false;
  const _PlaceChoice.device() : place = null, useDevice = true;
}

/// Save a place as Home, Work or a name of the person's own (TASK-009b).
/// Home and Work already saved can't be chosen again.
/// "Another place" starts empty: Google's title for the place can be a street
/// address, and no address text may be stored, so the name is the person's own.
class _SaveAddressDialog extends StatefulWidget {
  final Set<AddressKind> taken;
  const _SaveAddressDialog({required this.taken});

  @override
  State<_SaveAddressDialog> createState() => _SaveAddressDialogState();
}

class _SaveAddressDialogState extends State<_SaveAddressDialog> {
  late AddressKind _kind = [AddressKind.home, AddressKind.work].firstWhere((k) => !widget.taken.contains(k), orElse: () => AddressKind.other);
  late final _name = TextEditingController(text: _defaultName(_kind));

  String _defaultName(AddressKind k) => switch (k) {
        AddressKind.home => 'Home',
        AddressKind.work => 'Work',
        AddressKind.other => '',
      };

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final name = _name.text.trim();
    return AlertDialog(
      // Scrolls on a small phone with the keyboard up, or with large text.
      scrollable: true,
      title: const Text('Save this place'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          RadioGroup<AddressKind>(
            groupValue: _kind,
            onChanged: (v) {
              if (v == null || (widget.taken.contains(v) && v != AddressKind.other)) return;
              setState(() {
                _kind = v;
                _name.text = _defaultName(_kind);
              });
            },
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final (k, label) in [(AddressKind.home, 'Home'), (AddressKind.work, 'Work'), (AddressKind.other, 'Another place')])
                  RadioListTile<AddressKind>(
                    value: k,
                    enabled: !(widget.taken.contains(k) && k != AddressKind.other),
                    title: Text(widget.taken.contains(k) && k != AddressKind.other ? '$label (already saved)' : label),
                    contentPadding: EdgeInsets.zero,
                  ),
              ],
            ),
          ),
          TextField(
            controller: _name,
            maxLength: SavedAddress.maxLabelLength,
            decoration: const InputDecoration(labelText: 'Name', hintText: 'Your own name for it, like Gym'),
            onChanged: (_) => setState(() {}),
          ),
          Text(
            'Only this name and Google\u2019s place ID are saved, with your account.',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(color: AppColors.textMuted),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton(
          onPressed: name.isEmpty ? null : () => Navigator.of(context).pop((_kind, name)),
          child: const Text('Save'),
        ),
      ],
    );
  }
}

/// Where to search (TASK-UI-5): type a place, see the address the phone
/// actually matched, then confirm. The phone's map service takes its own
/// first match, so nothing is set until the guest has seen it and tapped
/// "Search here". Nothing typed here is stored or sent to Cravera's server.
/// (TASK-009a puts Google's suggestions in this same sheet.)
class _PlaceSheet extends StatefulWidget {
  final AppSession session;

  /// The account generation the sheet was opened for, read before it opened.
  /// What is typed here is that person's: nothing is sent for anyone else.
  final int openedFor;
  final bool offerDeviceLocation;
  const _PlaceSheet({required this.session, required this.openedFor, required this.offerDeviceLocation});
  @override
  State<_PlaceSheet> createState() => _PlaceSheetState();
}

class _PlaceSheetState extends State<_PlaceSheet> {
  final _controller = TextEditingController();
  final _focus = FocusNode();

  /// Numbers each lookup, so a slow answer for earlier words is dropped.
  int _lookup = 0;
  bool _finding = false;
  bool _notFound = false;

  /// The match for the words now in the field, once found.
  SearchLocation? _match;

  /// Google's suggestions for the words now in the field (TASK-009a).
  List<PlaceSuggestion> _suggestions = const [];

  /// The words suggestions were last asked for (or are about to be).
  String _suggestedFor = '';
  Timer? _suggestSoon;

  /// Numbers each request for suggestions, so a slow answer for earlier words is dropped.
  int _suggestRequest = 0;

  /// One Autocomplete session: the suggestions for one place, and the lookup
  /// of the pick, which ends it. A new one starts after each pick.
  String _sessionToken = PlacesService.newSessionToken();

  /// After the guest stops typing for this long, suggestions are asked for:
  /// one request per pause, not one per letter.
  static const _typingPause = Duration(milliseconds: 400);

  /// The most suggestion requests one opening of the sheet may send. Each is
  /// a billable Google call out of a daily allowance everyone shares, and a
  /// slow typist pauses after every letter: after this many the sheet stops
  /// asking and "Find" (the phone's own map service) is the way on.
  static const _maxSuggestRequests = 12;
  int _suggestSent = 0;
  bool get _suggestSpent => _suggestSent >= _maxSuggestRequests;

  ModalRoute<Object?>? _route;

  /// False once the sheet is closing or closed (it stays on screen for its
  /// closing animation), or someone other than the person it was opened for
  /// is in the app: then nothing more is sent.
  bool get _live => mounted && (_route?.isCurrent ?? true) && widget.session.accountGeneration == widget.openedFor;

  @override
  void initState() {
    super.initState();
    // A match belongs to the words it was found for: editing them drops it.
    _controller.addListener(_edited);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
  }

  String _foundFor = '';

  void _edited() {
    final words = _controller.text.trim();
    // The listener also fires when only the cursor moves: ask again only for new words.
    if (words != _suggestedFor) {
      _suggestedFor = words;
      _suggestSoon?.cancel();
      _suggestRequest++;
      if (_suggestions.isNotEmpty) setState(() => _suggestions = const []);
      if (words.length >= 3 && widget.session.canSuggestPlaces && !_suggestSpent) _suggestSoon = Timer(_typingPause, _suggest);
    }
    if (words == _foundFor) return;
    if (_match == null && !_notFound && !_finding) return;
    _lookup++;
    setState(() {
      _match = null;
      _notFound = false;
      _finding = false;
    });
  }

  Future<void> _suggest() async {
    // The pause ended after the sheet began to close, or after the account
    // changed: what was typed is not sent.
    if (!_live || _suggestSpent) return;
    final request = _suggestRequest;
    final words = _suggestedFor;
    _suggestSent++;
    // Google has now been asked for these words: they are not asked for twice.
    _askedFor = words;
    final found = await widget.session.suggestPlaces(words, _sessionToken);
    if (!_live || request != _suggestRequest) return;
    setState(() => _suggestions = found ?? const []);
  }

  /// The words of the last request to Google that was sent, or null. An edit
  /// makes them stale by changing the words; "Find" does not.
  String? _askedFor;

  /// A suggestion was tapped: look up where it is and show it as the match.
  Future<void> _pick(PlaceSuggestion picked) async {
    if (_finding || !_live) return;
    _suggestSoon?.cancel();
    _suggestRequest++;
    final lookup = ++_lookup;
    final token = _sessionToken;
    // The lookup ends this session: whatever is typed next starts a new one.
    _sessionToken = PlacesService.newSessionToken();
    // The match belongs to the words in the field, as with "Find".
    _foundFor = _controller.text.trim();
    setState(() {
      _suggestions = const [];
      _finding = true;
      _notFound = false;
      _match = null;
    });
    final found = await widget.session.findSuggestedPlace(picked, token);
    if (!_live || lookup != _lookup) return;
    setState(() {
      _finding = false;
      _match = found;
      _notFound = found == null;
    });
  }

  @override
  void dispose() {
    _suggestSoon?.cancel();
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _find() async {
    final words = _controller.text.trim();
    // Not from a sheet that is closing, or once someone else is in the app.
    if (words.isEmpty || _finding || !_live) return;
    // "Find" asks the phone, not Google: a suggestion request still waiting
    // for the pause is dropped (if the phone finds the place it would be paid
    // for and never shown). Suggestions Google already gave for these words,
    // or is about to, are kept: they are hidden while the phone looks and
    // while its match shows, and are there again if it finds nothing.
    _suggestSoon?.cancel();
    final lookup = ++_lookup;
    _foundFor = words;
    setState(() {
      _finding = true;
      _notFound = false;
      _match = null;
    });
    final found = await widget.session.findTypedPlace(words);
    if (!_live || lookup != _lookup) return;
    setState(() {
      _finding = false;
      _match = found;
      _notFound = found == null;
    });
    // The phone found nothing: Google may still know the place. Unless it
    // was already asked for these very words, ask it now, so the guest can
    // pick without retyping (one request, out of the sheet's allowance).
    if (found == null && words.length >= 3 && words == _suggestedFor && _askedFor != words && widget.session.canSuggestPlaces) {
      unawaited(_suggest());
    }
  }

  /// A saved place (TASK-009b): looked up fresh from Google, then searched
  /// there at once (one tap).
  Future<void> _useSaved(SavedAddress address) async {
    if (_finding || !_live) return;
    _suggestSoon?.cancel();
    final lookup = ++_lookup;
    setState(() {
      _finding = true;
      _notFound = false;
      _match = null;
      _savedMessage = null;
    });
    final found = await widget.session.findSavedAddress(address);
    if (!mounted || !_live || lookup != _lookup) return;
    if (found != null) {
      Navigator.of(context).pop(_PlaceChoice.found(found));
      return;
    }
    setState(() {
      _finding = false;
      _savedMessage = "Couldn't look up ${address.label} right now. Try again.";
    });
  }

  /// What saving the shown place said, if anything.
  String? _savedMessage;

  /// Saves the place Google matched, as Home, Work or a name the person gives.
  Future<void> _saveMatch(SearchLocation match) async {
    final placeId = match.placeId;
    if (placeId == null) return;
    final taken = {for (final a in widget.session.savedAddresses) a.kind};
    final choice = await showDialog<(AddressKind, String)>(
      context: context,
      builder: (_) => _SaveAddressDialog(taken: taken),
    );
    if (choice == null || !_live) return;
    final outcome = await widget.session.saveAddress(choice.$1, choice.$2, placeId);
    if (!_live) return;
    setState(() => _savedMessage = outcome == AddressOutcome.ok ? 'Saved as ${choice.$2}.' : addressMessage(outcome));
  }

  void _editAgain() {
    _lookup++;
    _foundFor = '';
    setState(() {
      _match = null;
      _notFound = false;
    });
    _focus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final match = _match;
    final named = match?.matchedAddress;
    final near = named == null ? null : match?.matchedNear;
    final who = match?.matchedByGoogle == true ? 'Google' : 'Your phone';
    // Google's logo must be on screen whenever its words are: its
    // suggestions, or the address of a pick. It is pinned in a strip under
    // the list (above the keyboard), outside the scrolling part, so no
    // scrolling can separate the two. Only with almost
    // no room at all (a window barely taller than the keyboard) is it the
    // first row of the list instead, so the strip can never crowd out the list.
    final showsSuggestions = !_finding && match == null && _suggestions.isNotEmpty;
    final showsGoogleMatch = !_finding && !_notFound && match?.matchedByGoogle == true;
    final room = MediaQuery.sizeOf(context).height - MediaQuery.viewInsetsOf(context).bottom - MediaQuery.viewPaddingOf(context).top;
    final pinLogo = (showsSuggestions || showsGoogleMatch) && room >= 120;
    return SafeArea(
      child: Padding(
        // Above the keyboard.
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(child: Text('Where should I search?', style: text.headlineSmall)),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _controller,
                focusNode: _focus,
                autofocus: true,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  // Said in the field itself, where it is read before the
                  // first letter is typed and so before anything is sent.
                  hintText: widget.session.canSuggestPlaces
                      ? 'City or address (Google suggests as you type)'
                      : 'A city, neighborhood or address',
                  hintMaxLines: 2,
                  prefixIcon: const Icon(Icons.search_rounded),
                  suffixIcon: Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: TextButton(onPressed: _finding ? null : _find, child: const Text('Find')),
                  ),
                ),
                onSubmitted: (_) => _find(),
              ),
              const SizedBox(height: 12),
              // The person's saved places (TASK-009b), one tap each.
              if (match == null && !_finding)
                ListenableBuilder(
                  listenable: widget.session,
                  builder: (context, _) {
                    final saved = widget.session.savedAddresses;
                    if (saved.isEmpty) return const SizedBox.shrink();
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final a in saved)
                            ActionChip(
                              avatar: Icon(switch (a.kind) {
                                AddressKind.home => Icons.home_rounded,
                                AddressKind.work => Icons.work_rounded,
                                AddressKind.other => Icons.place_rounded,
                              }, size: 18),
                              label: Text(a.label),
                              tooltip: 'Search near ${a.label}',
                              onPressed: () => _useSaved(a),
                            ),
                        ],
                      ),
                    );
                  },
                ),
              if (_savedMessage != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(_savedMessage!, style: text.bodyMedium?.copyWith(color: AppColors.textSecondary)),
                  ),
                ),
              if (_finding)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 10),
                  child: Row(
                    children: [
                      SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.5)),
                      SizedBox(width: 12),
                      Expanded(child: Text('Looking it up…')),
                    ],
                  ),
                )
              else if (_notFound && _suggestions.isEmpty)
                // Never echoes what was typed.
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Text(
                    "Couldn't find that place. Try a fuller address or a city name.",
                    style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
                  ),
                )
              else if (match != null) ...[
                Semantics(
                  container: true,
                  liveRegion: true,
                  label: named == null
                      ? "Your phone found a spot for this, but couldn't name it."
                      : '$who matched $named${near == null ? '' : ', near $near'}',
                  child: ExcludeSemantics(
                    child: Glass(
                      radius: AppRadius.medium,
                      padding: const EdgeInsets.fromLTRB(10, 10, 14, 10),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const _RowIcon(Icons.location_on_rounded),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  named == null ? 'Your phone found a spot' : '$who matched',
                                  style: text.bodySmall?.copyWith(color: AppColors.textMuted),
                                ),
                                Text(
                                  named ?? "It couldn't name it. Check the words, or search there anyway.",
                                  style: named == null ? text.bodyMedium : text.titleMedium,
                                ),
                                // The exact spot, when the address above is only an area.
                                if (near != null)
                                  Text('Near $near', style: text.bodySmall?.copyWith(color: AppColors.textMuted)),
                                // Google's address carries Google's logo, in
                                // the same card, so one is never seen without the other.
                                // (Pinned under the list when there is room, see above.)
                                if (match.matchedByGoogle && !pinLogo) const _GoogleMapsCredit(topPadding: 6),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: () => Navigator.of(context).pop(_PlaceChoice.found(match)),
                  child: const Text('Search here'),
                ),
                // A place Google matched can be saved (signed in; guests store nothing).
                if (match.placeId != null && widget.session.isSignedIn && widget.session.addresses != null)
                  TextButton.icon(
                    onPressed: () => _saveMatch(match),
                    icon: const Icon(Icons.bookmark_add_outlined),
                    label: const Text('Save this place'),
                  ),
                TextButton(onPressed: _editAgain, child: const Text('Not the right place? Edit')),
              ]
              // Google's suggestions for the words so far. Every word in a row
              // is Google's, and its logo says so (its terms ask for that).
              // (The logo is pinned under the list, see above; here only when
              // there is no room to pin it.)
              else if (_suggestions.isNotEmpty) ...[
                // The phone's own lookup found nothing; these are Google's.
                if (_notFound)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Text(
                      "Your phone couldn't find that place. Google suggests:",
                      style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
                    ),
                  ),
                if (!pinLogo)
                  const Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(padding: EdgeInsets.only(left: 4), child: _GoogleMapsCredit(topPadding: 0)),
                  ),
                for (final s in _suggestions) _SuggestionRow(suggestion: s, onTap: () => _pick(s)),
              ]
              // The sheet has asked as often as it may: say what still works.
              else if (_suggestSpent && !_finding && !_notFound)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Text(
                    'No more suggestions for now. "Find" looks up what you typed.',
                    style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
                  ),
                ),
              if (widget.offerDeviceLocation) ...[
                const SizedBox(height: 4),
                OutlinedButton.icon(
                  onPressed: () => Navigator.of(context).pop(const _PlaceChoice.device()),
                  icon: const Icon(Icons.near_me_rounded, size: 20),
                  label: const Text('Use my location'),
                ),
              ],
              const SizedBox(height: 12),
              // Say where the text goes before it is sent (Android's geocoder may use the network).
              Text(
                widget.session.canSuggestPlaces
                    ? 'What you type goes to Google for suggestions, and to your phone\'s map service for "Find". The text itself is not kept.'
                    : "Your phone's map service looks up what you type. The text itself is not kept.",
                textAlign: TextAlign.center,
                style: text.bodySmall?.copyWith(color: AppColors.textMuted),
              ),
            ],
          ),
        ),
            ),
            if (pinLogo)
              const Padding(
                key: Key('google-credit'),
                padding: EdgeInsets.fromLTRB(24, 4, 24, 8),
                child: Align(alignment: Alignment.centerLeft, child: _GoogleMapsCredit(topPadding: 0)),
              ),
          ],
        ),
      ),
    );
  }
}

/// One of Google's suggestions in the place sheet: a whole-row button, at
/// least 48 dp tall, read as one thing by a screen reader.
class _SuggestionRow extends StatelessWidget {
  final PlaceSuggestion suggestion;
  final VoidCallback onTap;
  const _SuggestionRow({required this.suggestion, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final subtitle = suggestion.subtitle;
    return Semantics(
      button: true,
      label: subtitle == null ? suggestion.title : '${suggestion.title}, $subtitle',
      excludeSemantics: true,
      onTap: onTap,
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.medium),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
            child: Row(
              children: [
                const Icon(Icons.place_outlined, size: 20, color: AppColors.textMuted),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(suggestion.title, style: text.bodyLarge),
                      if (subtitle != null) Text(subtitle, style: text.bodySmall?.copyWith(color: AppColors.textMuted)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Narrow it down — a small option under the card after several Nos
// ---------------------------------------------------------------------------

/// A small "Narrow it down" chip that opens a one-line input when tapped.
/// ✕ hides it (closed: for this search; open: back to the chip).
class _NarrowDown extends StatefulWidget {
  final TextEditingController controller;
  final ValueChanged<String> onSubmit;
  final VoidCallback onHide;
  const _NarrowDown({required this.controller, required this.onSubmit, required this.onHide});

  @override
  State<_NarrowDown> createState() => _NarrowDownState();
}

class _NarrowDownState extends State<_NarrowDown> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    if (!_open) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          TextButton.icon(
            onPressed: () => setState(() => _open = true),
            icon: const Icon(Icons.tune_rounded, size: 18),
            label: const Text('Narrow it down'),
          ),
          IconButton(
            tooltip: 'Hide',
            iconSize: 18,
            color: AppColors.textMuted,
            onPressed: widget.onHide,
            icon: const Icon(Icons.close_rounded),
          ),
        ],
      );
    }
    return Row(
      children: [
        Expanded(
          child: TextField(
            controller: widget.controller,
            autofocus: true,
            textInputAction: TextInputAction.search,
            decoration: const InputDecoration(
              hintText: 'e.g. cheaper, no seafood',
              isDense: true,
              contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            ),
            onSubmitted: widget.onSubmit,
          ),
        ),
        IconButton(
          tooltip: 'Search again',
          color: AppColors.accent,
          onPressed: () => widget.onSubmit(widget.controller.text),
          icon: const Icon(Icons.arrow_upward_rounded),
        ),
        IconButton(
          tooltip: 'Close',
          color: AppColors.textMuted,
          onPressed: () => setState(() => _open = false),
          icon: const Icon(Icons.close_rounded),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Chat bubble — the out-of-results screen reads like a conversation
// ---------------------------------------------------------------------------

/// A chat bubble: the guest's craving (right, olive tint) or Cravera's answer
/// (left, white card).
class _Bubble extends StatelessWidget {
  final bool fromGuest;
  final Widget child;
  const _Bubble({required this.fromGuest, required this.child});

  @override
  Widget build(BuildContext context) {
    const r = Radius.circular(20);
    const tail = Radius.circular(6);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        // Cravera's answer is glass, like every other surface (TASK-UI-5).
        color: fromGuest ? AppColors.accentSoft : AppColors.glassBase,
        border: fromGuest ? null : Border.all(color: AppColors.glassEdge),
        borderRadius: BorderRadius.only(
          topLeft: fromGuest ? r : tail,
          topRight: fromGuest ? tail : r,
          bottomLeft: r,
          bottomRight: r,
        ),
      ),
      child: child,
    );
  }
}

/// Fades and lifts its child into place once, after [delay], so the chat's
/// answer arrives piece by piece. No motion when the phone asks for less.
class _Appear extends StatefulWidget {
  final Duration delay;
  final Widget child;

  /// Called once, when the child has become visible and usable, and at
  /// least half of it is inside the visible part of its scroll view (a row
  /// below the fold has not been seen until it is scrolled to).
  final VoidCallback? onShown;
  const _Appear({super.key, this.delay = Duration.zero, this.onShown, required this.child});

  @override
  State<_Appear> createState() => _AppearState();
}

class _AppearState extends State<_Appear> with SingleTickerProviderStateMixin {
  static const _length = Duration(milliseconds: 220);
  late final AnimationController _controller = AnimationController(vsync: this, duration: widget.delay + _length);
  late final Animation<double> _shown = CurvedAnimation(
    parent: _controller,
    curve: Interval(
      widget.delay.inMilliseconds / (widget.delay + _length).inMilliseconds,
      1,
      curve: Curves.easeOutCubic,
    ),
  );
  bool _started = false;
  bool _reported = false;

  /// The same point from which the child takes touches and focus.
  bool get _usable => _shown.value >= 0.5;

  /// The scroll view this piece sits in (the chat thread), if any.
  ScrollableState? _scrollable;
  bool _checking = false;

  /// Whether at least half of the child is inside the scroll view's visible part.
  bool get _inView {
    final view = _scrollable?.context.findRenderObject();
    final box = context.findRenderObject();
    if (_scrollable == null) return true;
    if (view is! RenderBox || !view.hasSize || box is! RenderBox || !box.hasSize) return false;
    final top = box.localToGlobal(Offset.zero, ancestor: view).dy;
    final bottom = top + box.size.height;
    final visible = (bottom < view.size.height ? bottom : view.size.height) - (top > 0 ? top : 0);
    return visible >= box.size.height / 2;
  }

  /// Looks again once this frame is laid out: after an animation step, a
  /// scroll, or a rebuild (the keyboard resizing the view).
  void _report() {
    if (_reported || widget.onShown == null || _checking) return;
    _checking = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checking = false;
      if (!mounted || _reported || !_usable || !_inView) return;
      _reported = true;
      widget.onShown?.call();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scrollable = Scrollable.maybeOf(context);
    if (scrollable != _scrollable) {
      _scrollable?.position.removeListener(_report);
      _scrollable = scrollable;
      scrollable?.position.addListener(_report);
    }
    if (_started) return;
    _started = true;
    _controller.addListener(_report);
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = 1;
    } else {
      _controller.forward();
    }
  }

  @override
  void dispose() {
    _scrollable?.position.removeListener(_report);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _report(); // the view may have been resized
    return FadeTransition(
      opacity: _shown,
      child: AnimatedBuilder(
        animation: _shown,
        child: widget.child,
        // Not usable (by touch, a screen reader or a keyboard) until it can
        // be seen: nothing that still looks like empty space may open a place
        // or send a search.
        builder: (context, child) => IgnorePointer(
          ignoring: !_usable,
          child: ExcludeFocus(
            excluding: !_usable,
            child: Transform.translate(offset: Offset(0, 8 * (1 - _shown.value)), child: child),
          ),
        ),
      ),
    );
  }
}

/// The pick's toolbar: a round back arrow ("New craving") on the left, the
/// craving itself as the title, the bookmark on the right.
/// It sits above the card (fixed, outside its scroll view) or is the card's
/// first row; either way nothing lies over the card, so no text, link or
/// focused control can end up behind it.
class _CardToolbar extends StatelessWidget {
  final Widget leading;
  final String title;
  final Widget trailing;
  const _CardToolbar({required this.leading, required this.title, required this.trailing});

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      key: const Key('card-toolbar'),
      decoration: const BoxDecoration(
        color: AppColors.background,
        border: Border(bottom: BorderSide(color: AppColors.glassEdge)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          children: [
            leading,
            const SizedBox(width: 12),
            // What the guest asked for, so the pick reads as the answer to it.
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            const SizedBox(width: 12),
            trailing,
          ],
        ),
      ),
    );
  }
}

/// A round olive-tinted icon, at the start of a chat row.
class _RowIcon extends StatelessWidget {
  final IconData icon;
  const _RowIcon(this.icon);

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 38,
      height: 38,
      decoration: BoxDecoration(color: AppColors.accentSoft, shape: BoxShape.circle),
      child: Icon(icon, size: 20, color: AppColors.accent),
    );
  }
}

/// One of the closest open places, listed in the chat when nothing fit the
/// craving. Every fact is Google's, from the search answer: no photo and no
/// details are loaded for a place until it is opened.
class _ClosestRow extends StatelessWidget {
  final Restaurant place;
  final VoidCallback onOpen;
  const _ClosestRow({required this.place, required this.onOpen});

  @override
  Widget build(BuildContext context) {
    final search = AppSessionScope.of(context).search;
    final text = Theme.of(context).textTheme;
    // The same rule as the card's hours line; no line means it has closed.
    final hours = hoursLine(
      now: search.now,
      earliestNow: search.earliestNow,
      closesAt: place.closesAt,
      closesLocal: place.closesLocal,
      hoursDate: place.hoursDate,
      dayEndsAt: place.dayEndsAt,
      use24h: MediaQuery.alwaysUse24HourFormatOf(context),
    );
    if (hours == null) return const SizedBox.shrink();
    final cuisine = (place.cuisine ?? '').trim();
    final price = priceLabel(place.priceLevel);
    final meters = place.distanceMeters;
    final facts = [if (cuisine.isNotEmpty) cuisine, if (meters != null) formatDistance(meters), ?price];
    final spoken = [
      place.name,
      if (cuisine.isNotEmpty) cuisine,
      if (meters != null) spokenDistance(meters),
      if (price != null) 'Price $price',
      hours.label,
    ];
    return Semantics(
      button: true,
      label: spoken.join(', '),
      onTap: onOpen,
      excludeSemantics: true,
      child: Glass(
        radius: AppRadius.medium,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onOpen,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 56),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 9, 8, 9),
                child: Row(
                  children: [
                    const _RowIcon(Icons.restaurant_rounded),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            place.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: text.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                          ),
                          if (facts.isNotEmpty)
                            Text(facts.join(' · '), style: text.bodySmall?.copyWith(color: AppColors.textMuted)),
                          Text(
                            hours.label,
                            style: text.bodySmall?.copyWith(
                              color: hours.closesSoon ? AppColors.tomato : AppColors.sage,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Icon(Icons.chevron_right_rounded, color: AppColors.textMuted),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A one-tap way forward in the chat: what it is, and what it will do.
class _WayForward extends StatelessWidget {
  final IconData icon;
  final String label;
  final String hint;
  final VoidCallback onTap;
  const _WayForward({required this.icon, required this.label, required this.hint, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Semantics(
      button: true,
      label: '$label. $hint',
      onTap: onTap,
      excludeSemantics: true,
      child: Glass(
        radius: AppRadius.medium,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 56),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 9, 12, 9),
                child: Row(
                  children: [
                    _RowIcon(icon),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(label, style: text.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
                          Text(hint, style: text.bodySmall?.copyWith(color: AppColors.textMuted)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

Future<void> _showNavOptions(BuildContext context, Restaurant restaurant, CravingSearch search) {
  return showModalBottomSheet<void>(
    context: context,
    // As tall as its rows need (large text on a small phone), scrolling beyond
    // that, and never under the status bar or a cutout.
    isScrollControlled: true,
    useSafeArea: true,
    builder: (context) {
      return SafeArea(
        child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.navigation_rounded),
              title: const Text('Navigate there'),
              subtitle: const Text('Open directions in your maps app'),
              onTap: () async {
                Navigator.of(context).pop();
                // The sheet may have been open a while: check again that this
                // is still the current, fresh result before opening Maps.
                if (!search.checkFresh() || search.current?.placeId != restaurant.placeId) return;
                await _openNavigation(context, restaurant);
              },
            ),
            ListTile(
              leading: const Icon(Icons.close_rounded),
              title: const Text('Cancel'),
              onTap: () => Navigator.of(context).pop(),
            ),
            const SizedBox(height: 8),
          ],
        ),
        ),
      );
    },
  );
}

/// Directions to this exact place: its coordinates as the destination and its
/// Google place ID, never a search by name (which could pick another branch).
/// Null when the place has no coordinates.
Uri? directionsUri(Restaurant restaurant) {
  final lat = restaurant.latitude;
  final lng = restaurant.longitude;
  if (lat == null || lng == null) return null;
  return Uri.https('www.google.com', '/maps/dir/', {
    'api': '1',
    'destination': '$lat,$lng',
    'destination_place_id': restaurant.placeId,
  });
}

Future<void> _openNavigation(BuildContext context, Restaurant restaurant) async {
  final uri = directionsUri(restaurant);
  final launched = uri != null && await launchUrl(uri, mode: LaunchMode.externalApplication);

  if (!context.mounted) return;
  if (!launched) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not open navigation app.')));
  }
}

// ---------------------------------------------------------------------------
// Prompt input bar: one rounded composer with mic and send
// ---------------------------------------------------------------------------

class _PromptInput extends StatelessWidget {
  final TextEditingController controller;
  final bool isBusy;
  final VoidCallback onSend;
  final String hint;
  final String sendTooltip;
  final Key? fieldKey;

  /// Home's field: a slow light travels around its edge (Home v2).
  final bool alive;
  const _PromptInput({
    super.key,
    this.fieldKey,
    this.alive = false,
    required this.controller,
    required this.isBusy,
    required this.onSend,
    this.hint = 'Ask Cravera…',
    this.sendTooltip = 'Search',
  });

  @override
  Widget build(BuildContext context) {
    final field = _field(context);
    return alive ? _TravellingEdge(child: field) : field;
  }

  Widget _field(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        boxShadow: [
          BoxShadow(color: AppColors.accent.withValues(alpha: 0.18), blurRadius: 28),
          // A soft sage halo, so the input reads as the one place to start.
          BoxShadow(color: AppColors.accentLight.withValues(alpha: 0.22), spreadRadius: 4),
        ],
      ),
      child: Glass(
        blur: true,
        radius: 999,
        padding: const EdgeInsets.all(6),
        child: Row(
          children: [
            const SizedBox(width: 10),
            const Icon(Icons.auto_awesome_rounded, color: AppColors.accent, size: 22),
            Expanded(
              child: TextField(
                key: fieldKey,
                controller: controller,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => onSend(),
                decoration: InputDecoration(
                  hintText: hint,
                  filled: false,
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 14),
                ),
              ),
            ),
            _IconAction(
              icon: Icons.mic_none_rounded,
              tooltip: 'Voice (coming soon)',
              onPressed: () {
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Voice input coming soon')));
              },
            ),
            const SizedBox(width: 2),
            _IconAction(
              icon: Icons.arrow_upward_rounded,
              tooltip: sendTooltip,
              onPressed: onSend,
              filled: true,
              disabled: isBusy,
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Shared small widgets
// ---------------------------------------------------------------------------

class _IconAction extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final bool filled;
  final bool disabled;

  const _IconAction({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.filled = false,
    this.disabled = false,
  });

  @override
  Widget build(BuildContext context) {
    final button = IconButton(
      tooltip: tooltip,
      onPressed: disabled ? null : onPressed,
      style: IconButton.styleFrom(
        // The filled button's colour comes from the shaded ball behind it.
        backgroundColor: Colors.transparent,
        foregroundColor: filled ? AppColors.onAccent : AppColors.textSecondary,
        disabledBackgroundColor: AppColors.surface3,
      ),
      icon: Icon(icon),
    );
    return SizedBox(
      width: 48,
      height: 48,
      child: !filled || disabled
          ? button
          // Lit from the top left like the orb, with its own shadow: a
          // thing to press, not a flat disc (Home v2). The darkest part
          // behind the icon is still the accent green or deeper, so the
          // white icon keeps its contrast.
          : DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: const RadialGradient(
                  center: Alignment(-0.35, -0.45),
                  radius: 1.0,
                  colors: [Color(0xFF6C8A45), AppColors.accent, Color(0xFF3A5222)],
                  stops: [0.0, 0.55, 1.0],
                ),
                boxShadow: [
                  BoxShadow(color: AppColors.accent.withValues(alpha: 0.42), blurRadius: 14, offset: const Offset(0, 6)),
                ],
              ),
              child: button,
            ),
    );
  }
}

/// A slow light, green then clay, travelling around the craving field's edge
/// (Home v2): the one place to start looks awake. Drawn around the field,
/// never over it. Still when the system asks for less motion.
class _TravellingEdge extends StatefulWidget {
  final Widget child;
  const _TravellingEdge({required this.child});

  @override
  State<_TravellingEdge> createState() => _TravellingEdgeState();
}

class _TravellingEdgeState extends State<_TravellingEdge> with SingleTickerProviderStateMixin {
  late final AnimationController _turn = AnimationController(vsync: this, duration: const Duration(seconds: 8));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _turn.stop();
    } else if (!_turn.isAnimating) {
      _turn.repeat();
    }
  }

  @override
  void dispose() {
    _turn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // The light is its own layer: each tick repaints that layer only, not
    // the field, the greeting and the rest of Home. It lies above the field
    // and draws only outside it, so the field's frosted glass never has the
    // moving light behind it to blur again each frame, and no tint reaches
    // the text.
    return Stack(
      clipBehavior: Clip.none,
      children: [
        widget.child,
        // Larger than the field on every side by [_EdgePainter.room], so the
        // line and its glow are drawn inside this layer's own bounds.
        Positioned(
          left: -_EdgePainter.room,
          top: -_EdgePainter.room,
          right: -_EdgePainter.room,
          bottom: -_EdgePainter.room,
          child: IgnorePointer(
            child: RepaintBoundary(child: CustomPaint(painter: _EdgePainter(_turn))),
          ),
        ),
      ],
    );
  }
}

class _EdgePainter extends CustomPainter {
  final Animation<double> turn;
  _EdgePainter(this.turn) : super(repaint: turn);

  static const _clay = Color(0xFFC98B6B);

  /// The space around the field this painter's layer has: the line sits 1.5
  /// outside the field, and its glow (a 6 wide stroke blurred by 7) reaches
  /// about 20 further.
  static const room = 24.0;

  @override
  void paint(Canvas canvas, Size size) {
    // The field itself, inside this larger layer.
    final rect = (Offset.zero & size).deflate(room);
    // Nothing is drawn over the field: only the ring of space around it.
    canvas.clipPath(
      Path.combine(
        PathOperation.difference,
        Path()..addRect(Offset.zero & size),
        Path()..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(rect.height))),
      ),
    );
    final edge = RRect.fromRectAndRadius(rect.inflate(1.5), Radius.circular(rect.height));
    final shader = SweepGradient(
      colors: [
        AppColors.accentLight.withValues(alpha: 0.20),
        AppColors.accent.withValues(alpha: 0.95),
        AppColors.accentLight.withValues(alpha: 0.20),
        _clay.withValues(alpha: 0.85),
        AppColors.accentLight.withValues(alpha: 0.20),
      ],
      stops: const [0.0, 0.20, 0.45, 0.70, 1.0],
      transform: GradientRotation(turn.value * 2 * math.pi),
    ).createShader(rect);
    // A soft glow of the same light, then the line itself.
    canvas.drawRRect(
      edge,
      Paint()
        ..shader = shader
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7),
    );
    canvas.drawRRect(
      edge,
      Paint()
        ..shader = shader
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(_EdgePainter old) => false;
}

class _PhotoHeader extends StatelessWidget {
  /// Already downloaded by [PlacesService.photoBytes], so nothing here goes
  /// to the network. Null shows the placeholder.
  final Uint8List? photo;

  /// Called when [photo] can't be decoded (the placeholder shows instead).
  final VoidCallback? onBroken;
  const _PhotoHeader({required this.photo, this.onBroken});

  @override
  Widget build(BuildContext context) {
    final bytes = photo;
    final placeholder = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [AppColors.accentSoft, AppColors.surface2],
        ),
      ),
      child: const Center(child: Icon(Icons.restaurant_rounded, color: AppColors.textMuted, size: 56)),
    );
    return SizedBox(
      height: 210,
      width: double.infinity,
      child: bytes == null
          ? placeholder
          : Image.memory(
              bytes,
              fit: BoxFit.cover,
              gaplessPlayback: true,
              // Bytes that aren't a valid image show the placeholder.
              errorBuilder: (context, error, stack) {
                final broken = onBroken;
                if (broken != null) WidgetsBinding.instance.addPostFrameCallback((_) => broken());
                return placeholder;
              },
            ),
    );
  }
}

/// The pick's photo, then its credit. Before details load it is the search
/// photo. Once the guest opens the card (TASK-UI-4) it becomes a gallery of
/// up to 5 Places photos: each is fetched only when swiped to, and the credit
/// under it is always that photo's own authors, as Google requires.
class _PhotoArea extends StatefulWidget {
  final double height;
  final Restaurant restaurant;
  final Uint8List? photo;
  final CravingSearch search;

  const _PhotoArea({
    super.key,
    required this.height,
    required this.restaurant,
    required this.photo,
    required this.search,
  });

  @override
  State<_PhotoArea> createState() => _PhotoAreaState();
}

class _PhotoAreaState extends State<_PhotoArea> {
  int _page = 0;

  @override
  Widget build(BuildContext context) {
    final search = widget.search;
    final gallery = search.currentGallery;
    final r = widget.restaurant;
    if (gallery.isEmpty) {
      final credit = widget.photo != null && (r.photoCredits.isNotEmpty || r.photoMapsUri != null)
          ? _PhotoCredit(authors: r.photoCredits, avatar: search.avatar, mapsUri: r.photoMapsUri)
          : null;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: widget.height,
            child: _PhotoHeader(photo: widget.photo),
          ),
          // Google requires crediting every photo author (avatar, name,
          // profile link) and a link to the photo on Maps. Directly under the
          // photo, so any number of credits can wrap without covering controls.
          if (credit != null) Padding(padding: const EdgeInsets.fromLTRB(14, 2, 14, 0), child: credit),
        ],
      );
    }
    final page = _page.clamp(0, gallery.length - 1);
    // The page in view is loaded here, and only it: swiping is what asks.
    search.loadGalleryPhoto(gallery[page]);
    return SizedBox(
      height: widget.height,
      child: Stack(
        fit: StackFit.expand,
        children: [
          PageView.builder(
            itemCount: gallery.length,
            onPageChanged: (i) => setState(() => _page = i),
            // Each page carries its own credit, so a photo is never seen
            // next to another photo's authors, even mid-swipe.
            itemBuilder: (context, i) => _GalleryPage(
              photo: gallery[i],
              index: i,
              count: gallery.length,
              search: search,
            ),
          ),
        ],
      ),
    );
  }
}

/// One gallery photo with its own credit along its bottom edge (on the cream
/// scrim, readable over any photo), its place in the gallery, and Try again
/// when it failed to load.
class _GalleryPage extends StatelessWidget {
  final DetailPhoto photo;
  final int index;
  final int count;
  final CravingSearch search;
  const _GalleryPage({required this.photo, required this.index, required this.count, required this.search});

  @override
  Widget build(BuildContext context) {
    final bytes = search.galleryPhoto(photo.name);
    final failed = search.galleryFailed(photo.name);
    return Stack(
      fit: StackFit.expand,
      children: [
        Semantics(
          label: 'Photo ${index + 1} of $count',
          image: true,
          child: _PhotoHeader(photo: bytes, onBroken: () => search.galleryPhotoBroken(photo.name)),
        ),
        if (failed)
          Center(
            child: TextButton.icon(
              onPressed: () => search.loadGalleryPhoto(photo, retry: true),
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Photo didn’t load. Try again'),
              style: TextButton.styleFrom(
                backgroundColor: AppColors.scrim,
                foregroundColor: AppColors.textPrimary,
                minimumSize: const Size(48, 48),
              ),
            ),
          ),
        if (count > 1)
          Positioned(
            top: 22,
            left: 0,
            right: 0,
            child: Center(
              child: ExcludeSemantics(
                child: DecoratedBox(
                  decoration: BoxDecoration(color: AppColors.scrim, borderRadius: BorderRadius.circular(12)),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    child: Text(
                      '${index + 1} / $count',
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(color: AppColors.textPrimary),
                    ),
                  ),
                ),
              ),
            ),
          ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: ColoredBox(
            color: AppColors.scrim,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              // Credit only once the photo shows: it belongs to the image.
              child: bytes == null || failed
                  ? const SizedBox(height: 48)
                  : _PhotoCredit(authors: photo.authors, avatar: search.avatar, mapsUri: photo.mapsUri),
            ),
          ),
        ),
      ],
    );
  }
}

/// The photo's credit, over the photo: each author's avatar and name (linking
/// to their page when Google gives one, https only), and a link to the photo
/// on Google Maps, as Google's Places policies require.
class _PhotoCredit extends StatelessWidget {
  final List<PhotoAuthor> authors;
  final Uint8List? Function(String? avatarUri) avatar;
  final String? mapsUri;
  const _PhotoCredit({required this.authors, required this.avatar, required this.mapsUri});

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.labelSmall?.copyWith(color: AppColors.textPrimary);
    return Align(
      alignment: Alignment.centerLeft,
      child: Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 4,
          children: [
            for (final (i, a) in authors.indexed)
              _CreditLink(
                uri: a.uri,
                label: 'Photo by ${a.name}',
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _AuthorAvatar(name: a.name, bytes: avatar(a.avatarUri)),
                    const SizedBox(width: 6),
                    // The full name, wrapping if long: Google requires the whole credit.
                    Flexible(
                      child: Text(
                        i == 0 ? 'Photo: ${a.name}' : a.name,
                        style: style?.copyWith(decoration: a.uri == null ? null : TextDecoration.underline),
                      ),
                    ),
                  ],
                ),
              ),
            if (mapsUri != null)
              _CreditLink(
                uri: mapsUri,
                label: 'View photo on Google Maps',
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Wraps at large text sizes instead of being clipped.
                    Flexible(
                      child: Text('View on Google Maps', style: style?.copyWith(decoration: TextDecoration.underline)),
                    ),
                    const SizedBox(width: 2),
                    const Icon(Icons.open_in_new_rounded, size: 14, color: AppColors.textPrimary),
                  ],
                ),
              ),
          ],
        ),
    );
  }
}

/// One credit, at least 48 x 48 dp so it is easy to tap, opening [uri] outside the
/// app; plain text when there is no link.
class _CreditLink extends StatelessWidget {
  final String? uri;
  final String label;
  final Widget child;
  const _CreditLink({required this.uri, required this.label, required this.child});

  @override
  Widget build(BuildContext context) {
    final link = uri == null ? null : Uri.tryParse(uri!);
    final body = ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Center(widthFactor: 1, child: child),
      ),
    );
    if (link == null) return Semantics(label: label, excludeSemantics: true, child: body);
    void open() => launchUrl(link, mode: LaunchMode.externalApplication);
    // The tap action sits on this node: excludeSemantics hides the InkWell's.
    return Semantics(
      link: true,
      label: label,
      excludeSemantics: true,
      onTap: open,
      child: InkWell(borderRadius: BorderRadius.circular(8), onTap: open, child: body),
    );
  }
}

/// The author's avatar (already downloaded by [PlacesService.avatarBytes]),
/// or their initial until it loads or when there is none.
class _AuthorAvatar extends StatelessWidget {
  final String name;
  final Uint8List? bytes;
  const _AuthorAvatar({required this.name, required this.bytes});

  @override
  Widget build(BuildContext context) {
    final initial = Text(
      name.characters.first.toUpperCase(),
      style: Theme.of(context).textTheme.labelSmall?.copyWith(color: AppColors.textPrimary),
    );
    final data = bytes;
    return ClipOval(
      child: Container(
        width: 22,
        height: 22,
        color: AppColors.surface2,
        alignment: Alignment.center,
        child: data == null
            ? initial
            : Image.memory(data, width: 22, height: 22, fit: BoxFit.cover, errorBuilder: (_, _, _) => initial),
      ),
    );
  }
}

/// The official Google Maps logo (unmodified, non-outlined on the plain
/// background), as Google's Places policies prefer: 18 dp tall (16–19), with
/// at least 10 dp clear space above and 5 dp below, labelled for screen readers.
/// Today's hours, from Google only: "Open until 11 PM", or "Closes soon"
/// in the last 45 minutes, with Google's line for today when it gave one.
class _HoursRow extends StatelessWidget {
  final Restaurant restaurant;
  const _HoursRow({required this.restaurant});

  @override
  Widget build(BuildContext context) {
    final r = restaurant;
    final search = AppSessionScope.of(context).search;
    final line = hoursLine(
      now: search.now,
      earliestNow: search.earliestNow,
      closesAt: r.closesAt,
      closesLocal: r.closesLocal,
      hoursDate: r.hoursDate,
      dayEndsAt: r.dayEndsAt,
      today: r.hoursToday,
      use24h: MediaQuery.alwaysUse24HourFormatOf(context),
    );
    if (line == null) return const SizedBox.shrink();
    final color = line.closesSoon ? AppColors.tomato : AppColors.sage;
    final style = Theme.of(context).textTheme.bodySmall;
    final today = line.today;
    return Semantics(
      label: today == null ? line.label : '${line.label}. Today: $today',
      excludeSemantics: true,
      // Wraps instead of cutting: on a narrow card or at large text, today's
      // hours (maybe two service windows) go on their own line, whole.
      child: Wrap(
        spacing: 10,
        runSpacing: 2,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(line.closesSoon ? Icons.schedule_rounded : Icons.circle, size: line.closesSoon ? 16 : 9, color: color),
              const SizedBox(width: 6),
              Flexible(child: Text(line.label, style: style?.copyWith(color: color, fontWeight: FontWeight.w600))),
            ],
          ),
          if (today != null) Text('Today $today', style: style?.copyWith(color: AppColors.textMuted)),
        ],
      ),
    );
  }
}

/// Rating, kind, price and distance as small pills, so the facts read at a glance.
class _FactPills extends StatelessWidget {
  final Restaurant restaurant;

  /// Where the search looked; the distance pill says it's from there.
  final SearchLocation? near;
  const _FactPills({required this.restaurant, this.near});

  @override
  Widget build(BuildContext context) {
    final r = restaurant;
    final cuisine = (r.cuisine ?? '').trim();
    final price = priceLabel(r.priceLevel);
    // The device's location reads "from you"; a set place by its name.
    final from = near == null || near!.isDevice ? null : near!.label;
    // A name picked from Google's suggestions is Google's text: credited
    // right in the pill, as on the location bar, since the card's logo can be
    // out of view at large text.
    final byGoogle = from != null && near!.matchedByGoogle;
    // The last field is a text credit shown in regular weight after the label.
    final pills = <(IconData, String, String, Color, String?)>[
      if (r.rating != null) (Icons.star_rounded, r.rating!.toStringAsFixed(1), 'Rated ${r.rating!.toStringAsFixed(1)} on Google', AppColors.gold, null),
      if (cuisine.isNotEmpty) (Icons.local_dining_rounded, cuisine, cuisine, AppColors.textSecondary, null),
      if (price != null) (Icons.payments_outlined, price, 'Price $price', AppColors.textSecondary, null),
      if (r.distanceMeters != null)
        (
          Icons.near_me_outlined,
          distanceFrom(r.distanceMeters!, from),
          byGoogle
              ? '${spokenDistanceFrom(r.distanceMeters!, from)}, place name from Google Maps'
              : spokenDistanceFrom(r.distanceMeters!, from),
          AppColors.sage,
          // Non-breaking spaces keep the credit in one piece when it wraps.
          byGoogle ? '\u00A0·\u00A0Google\u00A0Maps' : null,
        ),
    ];
    if (pills.isEmpty) return const SizedBox.shrink();
    final style = Theme.of(context).textTheme.labelLarge;
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final (icon, label, spoken, color, credit) in pills)
          Semantics(
            label: spoken,
            excludeSemantics: true,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: AppColors.surface,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: AppColors.border),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 16, color: color),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text.rich(
                        TextSpan(
                          text: label,
                          children: [
                            // Google's text attribution is regular weight (400).
                            if (credit != null)
                              TextSpan(text: credit, style: const TextStyle(fontWeight: FontWeight.w400)),
                          ],
                        ),
                        style: style?.copyWith(color: AppColors.textPrimary),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// One checked reason for the pick (ADR 0005), as a quiet tomato chip.
class _WhyChip extends StatelessWidget {
  final String label;
  const _WhyChip({required this.label});

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: AppColors.tomato.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.check_rounded, size: 16, color: AppColors.tomato),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                label,
                style: Theme.of(context).textTheme.labelLarge?.copyWith(color: AppColors.tomato, fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _GoogleMapsCredit extends StatelessWidget {
  final double topPadding;
  const _GoogleMapsCredit({this.topPadding = 20});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(top: topPadding, bottom: 5),
      child: Semantics(
        label: 'Google Maps',
        image: true,
        excludeSemantics: true,
        child: Image.asset('assets/images/google_maps_logo.png', height: 16, fit: BoxFit.contain),
      ),
    );
  }
}

class _RoundIcon extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String tooltip;
  final VoidCallback onPressed;
  const _RoundIcon({required this.icon, required this.color, required this.tooltip, required this.onPressed});

  @override
  Widget build(BuildContext context) {
    return IconButton.filled(
      tooltip: tooltip,
      onPressed: onPressed,
      // An outlined round button, like the back arrow across the toolbar.
      style: IconButton.styleFrom(
        backgroundColor: AppColors.background,
        foregroundColor: color,
        side: const BorderSide(color: AppColors.glassEdge),
      ),
      icon: Icon(icon),
    );
  }
}

/// The bookmark on the pick (TASK-004): saves the place for a signed-in
/// person; guests are asked to create an account, and nothing is stored.
Future<void> _toggleSaved(
  BuildContext context,
  AppSession session,
  Restaurant restaurant, {
  required bool shownSaved,
  SavedPlace? shownRow,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final wasSaved = shownSaved;
  final outcome = await session.toggleBookmark(restaurant, shownSaved: shownSaved, shownRow: shownRow);
  messenger.hideCurrentSnackBar();
  final message = switch (outcome) {
    null => 'Create an account to save places.',
    SavedOutcome.ok => wasSaved ? 'Removed from Saved.' : 'Saved to Want to go.',
    final failed => savedMessage(failed),
  };
  messenger.showSnackBar(SnackBar(content: Text(message)));
}
