import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/app_colors.dart';
import '../models/place_details.dart';
import '../models/restaurant.dart';
import '../services/craving_search.dart';
import '../services/place_viewer.dart';

/// How each Places attribute reads, when Places reports it.
const attributeLabels = {
  'takeout': ('Takeout', 'No takeout'),
  'delivery': ('Delivery', 'No delivery'),
  'dineIn': ('Dine-in', 'No dine-in'),
  'servesVegetarianFood': ('Vegetarian options', 'No vegetarian options'),
  'outdoorSeating': ('Outdoor seating', 'No outdoor seating'),
  'goodForGroups': ('Good for groups', 'Not for groups'),
  'servesBeer': ('Beer', 'No beer'),
  'servesWine': ('Wine', 'No wine'),
};

/// The smart card's body under the pick's facts (TASK-UI-4). It loads by
/// itself when the place is shown: Cravera's take, Google's description and
/// review summary, and what the place offers, then "See full page".
class PlaceDetailsSection extends StatelessWidget {
  final CravingSearch search;
  final Restaurant restaurant;
  const PlaceDetailsSection({super.key, required this.search, required this.restaurant});

  @override
  Widget build(BuildContext context) {
    final load = search.currentDetails;
    return switch (load?.status) {
      null || DetailsStatus.loading => const DetailsThinking(),
      DetailsStatus.failed => DetailsFailed(onRetry: search.openDetails),
      DetailsStatus.loaded => _Loaded(details: load!.details!, search: search, restaurant: restaurant),
    };
  }
}

/// Cravera at work while details load: the assistant, not a spinner.
class DetailsThinking extends StatelessWidget {
  const DetailsThinking({super.key});

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Semantics(
        liveRegion: true,
        child: Row(
          children: [
            const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Cravera is reading up on this place…',
                style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class DetailsFailed extends StatelessWidget {
  final VoidCallback onRetry;
  const DetailsFailed({super.key, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Row(
        children: [
          Expanded(
            child: Text(
              "Couldn't load more about this place.",
              style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            onPressed: onRetry,
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            child: const Text('Try again'),
          ),
        ],
      ),
    );
  }
}

/// Cravera's take: the assistant's note, labelled as AI and as built on
/// Google data and reviews (ADR 0005).
class TakePanel extends StatelessWidget {
  /// The whole take as one note: shown when the server sent no separate notes.
  final String take;

  /// "What it is" and "Why it suits you" (TASK-008). With [whatItIs] the
  /// panel shows labelled notes; [why] is absent from Saved (no craving) and
  /// whenever the server had no checked note for it.
  final String? whatItIs;
  final String? why;

  /// Words the guest asked for that Google's data for this place doesn't
  /// have. The server's code picks them; the sentence is ours, not Gemini's.
  final List<String> notMentioned;

  /// Sensitive words the guest asked about that the place's data does have.
  /// The card points to the reviews; it never says what they mean.
  final List<String> mentioned;

  /// The guest asked about more such words than the lists carry.
  final bool more;

  /// Google's own yes or no for what the guest asked (TASK-012), in the
  /// server's sentences, without those in [shown].
  final List<String> perGoogle;
  final bool isAi;
  const TakePanel({
    super.key,
    required this.take,
    this.whatItIs,
    this.why,
    this.notMentioned = const [],
    this.mentioned = const [],
    this.more = false,
    this.perGoogle = const [],
    required this.isAi,
  });

  /// The server's findings in our own sentences (the same words the server
  /// puts in `take.text` for an older app).
  String get _unconfirmed {
    final and = more ? ', and more' : '';
    return [
      for (final line in perGoogle) '$line.',
      if (notMentioned.isNotEmpty) "Google's data for this place doesn't mention: ${notMentioned.join(', ')}$and.",
      if (mentioned.isNotEmpty)
        "Google's data or reviews mention: ${mentioned.join(', ')}${notMentioned.isEmpty ? and : ''}. Read them before you decide.",
      'Check with the restaurant if it matters.',
    ].join(' ');
  }

  /// [shown]: the same sentences already on the card (the pick's needs
  /// check), so each of Google's answers is said once.
  TakePanel.of(PlaceDetails details, {super.key, Set<String> shown = const {}})
      : perGoogle = [
          for (final line in details.takePerGoogle)
            if (!shown.contains(line)) line,
        ],
        take = details.take!,
        whatItIs = details.takeWhatItIs,
        why = details.takeWhy,
        notMentioned = details.takeNotMentioned,
        mentioned = details.takeMentioned,
        more = details.takeMore,
        isAi = details.takeIsAi;

  /// One labelled note. The label is a heading for screen readers, read in
  /// sentence case.
  List<Widget> _note(TextTheme text, String label, String body) => [
        Semantics(
          header: true,
          child: Text(
            label.toUpperCase(),
            semanticsLabel: label,
            // Secondary, not accent or muted: small text on the tinted panel
            // needs 4.5:1.
            style: text.labelSmall?.copyWith(color: AppColors.textSecondary, fontWeight: FontWeight.w700, letterSpacing: 0.8),
          ),
        ),
        const SizedBox(height: 2),
        Text(body, style: text.bodyLarge?.copyWith(color: AppColors.textPrimary, height: 1.35)),
      ];

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: AppColors.accentSoft,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.accent.withValues(alpha: 0.25)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.auto_awesome_rounded, size: 18, color: AppColors.accent),
                const SizedBox(width: 6),
                // Wraps at large text sizes instead of running off the panel.
                Flexible(
                  child: Text("Cravera's take", style: text.titleSmall?.copyWith(color: AppColors.accent, fontWeight: FontWeight.w700)),
                ),
              ],
            ),
            const SizedBox(height: 6),
            if (whatItIs == null)
              Text(take, style: text.bodyLarge?.copyWith(color: AppColors.textPrimary, height: 1.35))
            else ...[
              ..._note(text, 'What it is', whatItIs!),
              if (why != null) ...[
                const SizedBox(height: 10),
                ..._note(text, 'Why it suits you', why!),
              ],
              if (perGoogle.isNotEmpty || notMentioned.isNotEmpty || mentioned.isNotEmpty) ...[
                const SizedBox(height: 10),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Padding(
                      padding: EdgeInsets.only(top: 2),
                      child: Icon(Icons.info_outline_rounded, size: 16, color: AppColors.textSecondary),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        _unconfirmed,
                        style: text.bodyMedium?.copyWith(color: AppColors.textPrimary, height: 1.3),
                      ),
                    ),
                  ],
                ),
              ],
            ],
            const SizedBox(height: 6),
            Text(
              isAi ? 'AI take, based on Google data and reviews' : 'Based on Google data',
              // Secondary, not muted: muted text on the tinted panel measured
              // 4.39:1, under the 4.5:1 minimum for small text.
              style: text.labelSmall?.copyWith(color: AppColors.textSecondary),
            ),
          ],
        ),
      ),
    );
  }
}

class _Loaded extends StatelessWidget {
  final PlaceDetails details;
  final CravingSearch search;
  final Restaurant restaurant;
  const _Loaded({required this.details, required this.search, required this.restaurant});

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final offers = [
      for (final e in attributeLabels.entries)
        if (details.attributes[e.key] == true) e.value.$1,
    ];
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (details.take != null) TakePanel.of(details, shown: {for (final n in restaurant.checkedNeeds) n.text}),
          if (details.editorialSummary != null) ...[
            const SizedBox(height: 20),
            Text('About', style: text.titleMedium),
            const SizedBox(height: 4),
            // Whole, never cut with "…": the card scrolls (maintainer, 2026-11-29).
            Text(details.editorialSummary!, style: text.bodyMedium),
          ],
          if (details.reviewSummary != null) ...[
            const SizedBox(height: 20),
            _ReviewSummary(details: details, compact: true),
          ],
          if (offers.isNotEmpty) ...[
            const SizedBox(height: 20),
            Text('Offers', style: text.titleMedium),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [for (final o in offers) _Tag(label: o)],
            ),
          ],
          const SizedBox(height: 20),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: () => showPlacePage(context, media: search, title: restaurant.name, details: details),
              icon: const Icon(Icons.open_in_full_rounded, size: 18),
              label: const Text('See full page'),
              style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
            ),
          ),
        ],
      ),
    );
  }
}

class _ReviewSummary extends StatelessWidget {
  final PlaceDetails details;

  /// Clamped on the card; the full page shows all of it.
  /// The card's smaller text; the full page uses the larger size. Google's
  /// summary is shown whole in both.
  final bool compact;
  const _ReviewSummary({required this.details, this.compact = false});

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('What people say', style: text.titleMedium),
        const SizedBox(height: 4),
        Text(
          details.reviewSummary!,
          style: compact ? text.bodyMedium : text.bodyLarge,
        ),
        // Google requires its disclosure with its AI review summary.
        if (details.reviewSummaryDisclosure != null) ...[
          const SizedBox(height: 4),
          Text(details.reviewSummaryDisclosure!, style: text.labelSmall?.copyWith(color: AppColors.textMuted)),
        ],
      ],
    );
  }
}

class _Tag extends StatelessWidget {
  final String label;
  final bool yes;
  const _Tag({required this.label, this.yes = true});

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: AppColors.surface2,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(yes ? Icons.check_rounded : Icons.close_rounded, size: 16, color: yes ? AppColors.sage : AppColors.textMuted),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                label,
                style: Theme.of(context).textTheme.labelLarge?.copyWith(
                  color: yes ? AppColors.textPrimary : AppColors.textMuted,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The full page for a place, like a Yelp page, over the card. Swipe down or
/// tap Close to return to the same card.
Future<void> showPlacePage(
  BuildContext context, {
  required PlacePageMedia media,
  required String title,
  required PlaceDetails details,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    backgroundColor: AppColors.background,
    builder: (context) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.92,
      minChildSize: 0.5,
      maxChildSize: 0.92,
      builder: (context, scroll) => ListenableBuilder(
        listenable: media,
        builder: (context, _) => PlacePage(scroll: scroll, media: media, title: title, details: details),
      ),
    ),
  );
}

/// A place's full page: photos, Cravera's take, about, what people say,
/// amenities, links and reviews. Opened from the pick's card and from Saved.
/// [header] goes under the title (Saved's own controls); while [details] is
/// null, [pending] shows instead of them (loading or Try again).
class PlacePage extends StatefulWidget {
  final ScrollController scroll;
  final PlacePageMedia media;
  final String title;
  final PlaceDetails? details;
  final List<Widget> header;
  final Widget? pending;
  const PlacePage({
    super.key,
    required this.scroll,
    required this.media,
    required this.title,
    required this.details,
    this.header = const [],
    this.pending,
  });

  @override
  State<PlacePage> createState() => _PlacePageState();
}

class _PlacePageState extends State<PlacePage> {
  PlaceDetails? _avatarsFor;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scroll = widget.scroll;
    final media = widget.media;
    final details = widget.details;
    // Reviewers' avatars, once per details (after this frame: loading
    // notifies, which must not happen while building).
    if (details != null && !identical(details, _avatarsFor)) {
      _avatarsFor = details;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        media.loadAvatars([
          for (final r in details.reviews) PhotoAuthor(name: r.authorName, uri: r.authorUri, avatarUri: r.authorPhotoUri),
        ]);
      });
    }
    final titleRow = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: Text(widget.title, style: text.headlineSmall)),
        IconButton(
          tooltip: 'Close',
          onPressed: () => Navigator.of(context).pop(),
          icon: const Icon(Icons.close_rounded),
        ),
      ],
    );
    const padding = EdgeInsets.fromLTRB(20, 0, 20, 32);
    if (details == null) {
      return ListView(
        controller: scroll,
        padding: padding,
        children: [titleRow, ...widget.header, ?widget.pending],
      );
    }
    final gallery = media.pageGallery;
    final reported = [
      for (final e in attributeLabels.entries)
        if (details.attributes[e.key] != null) (e.value, details.attributes[e.key]!),
    ];
    return ListView(
      controller: scroll,
      padding: padding,
      children: [
        titleRow,
        ...widget.header,
        if (gallery.isNotEmpty) ...[
          const SizedBox(height: 8),
          SizedBox(
            // The photo plus room for its credit at the current text size.
            height: _Thumb.height(context, gallery),
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              // Only photos scrolled into view load: nothing ahead of time.
              cacheExtent: 0,
              itemCount: gallery.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (context, i) => _Thumb(photo: gallery[i], media: media),
            ),
          ),
        ],
        if (details.take != null) ...[
          const SizedBox(height: 16),
          TakePanel.of(details),
        ],
        if (details.editorialSummary != null) ...[
          const SizedBox(height: 16),
          Text('About', style: text.titleMedium),
          const SizedBox(height: 4),
          Text(details.editorialSummary!, style: text.bodyLarge),
        ],
        if (details.reviewSummary != null) ...[
          const SizedBox(height: 16),
          _ReviewSummary(details: details),
        ],
        if (reported.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text('Amenities', style: text.titleMedium),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [for (final ((yes, no), value) in reported) _Tag(label: value ? yes : no, yes: value)],
          ),
        ],
        const SizedBox(height: 16),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (details.websiteUri != null)
              _LinkButton(icon: Icons.restaurant_menu_rounded, label: 'Website & menu', uri: details.websiteUri!),
            if (details.mapsUri != null)
              _LinkButton(icon: Icons.map_outlined, label: 'Google Maps', uri: details.mapsUri!),
          ],
        ),
        if (details.reviews.isNotEmpty) ...[
          const SizedBox(height: 20),
          Text('Reviews', style: text.titleMedium),
          for (final r in details.reviews) _ReviewTile(review: r, media: media),
        ],
      ],
    );
  }
}

class _Thumb extends StatelessWidget {
  final DetailPhoto photo;
  final PlacePageMedia media;
  const _Thumb({required this.photo, required this.media});

  static const _width = 220.0;
  static const _photoHeight = 150.0;

  /// One credit line per author (Google requires each with the photo), the
  /// first prefixed with "Photo:".
  static List<String> _credits(DetailPhoto photo) =>
      [for (final (i, a) in photo.authors.indexed) i == 0 ? 'Photo: ${a.name}' : a.name];

  /// The gallery's height: the photo plus the tallest photo's complete
  /// credits, wrapped at the current text size, each at least a 48 dp tap
  /// target. Measured, never capped, so no author is ever cut off.
  static double height(BuildContext context, List<DetailPhoto> photos) {
    // The style the credit is drawn in (_LinkText), bold when the system asks.
    var style = DefaultTextStyle.of(context).style.merge(Theme.of(context).textTheme.labelMedium);
    if (MediaQuery.boldTextOf(context)) style = style.merge(const TextStyle(fontWeight: FontWeight.bold));
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    var tallest = 0.0;
    for (final photo in photos) {
      var credits = 0.0;
      for (final line in _credits(photo)) {
        final painter = TextPainter(text: TextSpan(text: line, style: style), textDirection: direction, textScaler: scaler)
          ..layout(maxWidth: _width);
        credits += painter.height < 48 ? 48 : painter.height;
        painter.dispose();
      }
      if (credits > tallest) tallest = credits;
    }
    return _photoHeight + tallest + 8;
  }

  @override
  Widget build(BuildContext context) {
    media.loadGalleryPhoto(photo);
    final bytes = media.galleryPhoto(photo.name);
    final credits = _credits(photo);
    return SizedBox(
      width: _width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Container(
              height: _photoHeight,
              width: _width,
              color: AppColors.surface2,
              child: bytes != null
                  ? Image.memory(
                      bytes,
                      fit: BoxFit.cover,
                      // Bytes that aren't a readable image: back to Try again (after
                      // this frame: it notifies, which can't happen while building).
                      errorBuilder: (_, _, _) {
                        WidgetsBinding.instance.addPostFrameCallback((_) => media.galleryPhotoBroken(photo.name));
                        return const SizedBox.shrink();
                      },
                    )
                  : media.galleryFailed(photo.name)
                      // A photo that didn't load (for example offline) can be asked for again.
                      // A short label that fits the tile at any text size; screen
                      // readers hear the whole sentence.
                      ? Center(
                          child: Semantics(
                            button: true,
                            label: 'Photo didn’t load. Try again',
                            // The button's own semantics are replaced, so its tap action too.
                            onTap: () => media.loadGalleryPhoto(photo, retry: true),
                            excludeSemantics: true,
                            // Icon above the label, which wraps at the largest text sizes.
                            child: TextButton(
                              onPressed: () => media.loadGalleryPhoto(photo, retry: true),
                              style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                              child: const Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [Icon(Icons.refresh_rounded), Text('Try again', textAlign: TextAlign.center)],
                              ),
                            ),
                          ),
                        )
                      : const Icon(Icons.restaurant_rounded, color: AppColors.textMuted),
            ),
          ),
          // Google requires each author with the photo, each linking to their page.
          if (bytes != null)
            for (final (i, author) in photo.authors.indexed) _LinkText(label: credits[i], uri: author.uri),
        ],
      ),
    );
  }
}

class _ReviewTile extends StatelessWidget {
  final PlaceReview review;
  final PlacePageMedia media;
  const _ReviewTile({required this.review, required this.media});

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final avatar = media.avatar(review.authorPhotoUri);
    final rating = review.rating;
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              ClipOval(
                child: Container(
                  width: 32,
                  height: 32,
                  color: AppColors.surface2,
                  alignment: Alignment.center,
                  child: avatar == null
                      ? Text(review.authorName.characters.first.toUpperCase(), style: text.labelLarge)
                      : Image.memory(avatar, width: 32, height: 32, fit: BoxFit.cover),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(child: _LinkText(label: review.authorName, uri: review.authorUri, style: text.titleSmall)),
            ],
          ),
          // Stars and date wrap onto two lines at large text sizes.
          Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (rating != null)
                Semantics(
                  label: 'Rated ${rating.toStringAsFixed(0)} out of 5',
                  child: ExcludeSemantics(
                    child: Text('★' * rating.round() + '☆' * (5 - rating.round()), style: text.bodyMedium?.copyWith(color: AppColors.gold)),
                  ),
                ),
              if (review.relativeTime != null)
                Text(review.relativeTime!, style: text.bodySmall?.copyWith(color: AppColors.textMuted)),
            ],
          ),
          const SizedBox(height: 4),
          Text(review.text, style: text.bodyMedium),
          if (review.mapsUri != null) _LinkText(label: 'View on Google Maps', uri: review.mapsUri),
        ],
      ),
    );
  }
}

/// A text link that opens outside the app, at least 48 dp tall; plain text without a link.
class _LinkText extends StatelessWidget {
  final String label;
  final String? uri;
  final TextStyle? style;
  const _LinkText({required this.label, required this.uri, this.style});

  @override
  Widget build(BuildContext context) {
    final base = style ?? Theme.of(context).textTheme.labelMedium;
    final link = uri == null ? null : Uri.tryParse(uri!);
    final body = ConstrainedBox(
      // At least 48 x 48 dp, even for a short name such as a co-author's.
      constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
      child: Align(
        alignment: Alignment.centerLeft,
        widthFactor: 1,
        child: Text(label, style: base?.copyWith(decoration: link == null ? null : TextDecoration.underline)),
      ),
    );
    if (link == null) return body;
    return InkWell(onTap: () => launchUrl(link, mode: LaunchMode.externalApplication), child: body);
  }
}

class _LinkButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final String uri;
  const _LinkButton({required this.icon, required this.label, required this.uri});

  @override
  Widget build(BuildContext context) {
    final link = Uri.tryParse(uri);
    return OutlinedButton.icon(
      onPressed: link == null ? null : () => launchUrl(link, mode: LaunchMode.externalApplication),
      icon: Icon(icon, size: 18),
      label: Text(label),
      style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
    );
  }
}
