import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../core/app_colors.dart';
import '../core/routes.dart';
import '../core/session.dart';
import '../core/units.dart';
import '../services/saved_places_service.dart';
import '../services/auth_service.dart';
import '../services/profile_service.dart';
import '../services/saved_addresses_service.dart';
import '../widgets/glass.dart';
import '../widgets/username_dialog.dart';

class ProfileScreen extends StatelessWidget {
  const ProfileScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final session = AppSessionScope.of(context);
    final text = Theme.of(context).textTheme;
    final name = session.isGuest ? 'Guest' : session.displayName;
    final been = session.saved.byStatus(SavedStatus.been).length;
    final profile = session.profile;
    // Not while a save is on its way: an editor opened now would start from
    // the old value and could undo the change being saved.
    final canEdit = session.isSignedIn && profile != null && !session.profileSaving;

    return ListView(
      // Bottom padding clears the floating nav bar.
      padding: EdgeInsets.fromLTRB(16, 8, 16, 24 + MediaQuery.paddingOf(context).bottom),
      children: [
        const PageHeader(title: 'Profile'),
        Glass(
          padding: const EdgeInsets.all(18),
          child: Row(
            children: [
              Container(
                width: 64,
                height: 64,
                decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [AppColors.accentLight, AppColors.accentPressed],
                  ),
                ),
                alignment: Alignment.center,
                child: session.isGuest
                    ? const Icon(Icons.person_rounded, color: AppColors.onAccent, size: 30)
                    : Text(name[0].toUpperCase(), style: text.headlineSmall?.copyWith(color: AppColors.onAccent)),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(name, style: text.titleLarge),
                    const SizedBox(height: 2),
                    Text(
                      // The email is in the Account section below.
                      session.isGuest ? 'Browsing as a guest' : 'Signed in',
                      style: text.bodyMedium?.copyWith(color: AppColors.textMuted),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: _Stat(
                value: '${session.saved.items.length}',
                label: 'Saved',
                onTap: () => context.go(AppRoutes.appBookmarks),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(child: _Stat(value: '$been', label: 'Been')),
          ],
        ),
        if (session.isGuest) ...[
          const SizedBox(height: 12),
          Glass(
            tint: AppColors.accent,
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Make Cravera yours', style: text.titleMedium),
                const SizedBox(height: 4),
                Text(
                  'Create a free account to keep your name, dietary preferences and search distance on any phone.',
                  style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
                ),
                const SizedBox(height: 14),
                FilledButton(
                  // Keep the guest session (and its location) until sign-up completes.
                  // Pushed, so Back returns here and the guest session is kept.
                  onPressed: () => context.push(AppRoutes.signUp),
                  child: const Text('Create account'),
                ),
              ],
            ),
          ),
        ],
        if (session.isSignedIn) ...[
          const _SectionLabel('Account'),
          Glass(
            child: Column(
              children: [
                _Row(
                  icon: Icons.badge_outlined,
                  title: 'Name',
                  value: profile?.displayName ?? session.displayName,
                  onTap: canEdit ? () => _editName(context, session) : null,
                  enabled: canEdit || profile == null,
                ),
                const _RowDivider(),
                // How friends add you (TASK-015); only through its own call, rate limited.
                _Row(
                  icon: Icons.alternate_email_rounded,
                  title: 'Username',
                  value: profile == null ? '' : (profile.username == null ? 'Pick one' : '@${profile.username}'),
                  onTap: canEdit && session.friends != null ? () => editUsername(context, session) : null,
                  enabled: (canEdit && session.friends != null) || profile == null,
                ),
                const _RowDivider(),
                _Row(icon: Icons.mail_outline_rounded, title: 'Email', value: session.email ?? ''),
              ],
            ),
          ),
        ],
        // What changes your results and differs from person to person
        // (TASK-013). What the app can infer, or that repeats another
        // setting, isn't here.
        const _SectionLabel('Search'),
        if (!canEdit && !session.profileSaving)
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 0, 6, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    session.isGuest
                        ? 'Create an account to save preferences.'
                        : session.profileLoadFailed
                            ? 'Couldn’t load your preferences.'
                            : 'Loading your preferences…',
                    style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
                  ),
                ),
                if (session.isSignedIn && session.profileLoadFailed)
                  TextButton(onPressed: session.retryProfileLoad, child: const Text('Try again')),
              ],
            ),
          ),
        Glass(
          child: Column(
            children: [
              _Row(
                icon: Icons.near_me_rounded,
                title: 'Search distance',
                value: profile == null ? null : formatRadius(profile.defaultRadiusMeters),
                onTap: canEdit ? () => _editRadius(context, session) : null,
                enabled: canEdit,
              ),
              const _RowDivider(),
              _Row(
                icon: Icons.straighten_rounded,
                title: 'Distance units',
                value: profile == null ? null : (deviceUnit == DistanceUnit.miles ? 'Miles' : 'Kilometres'),
                onTap: canEdit ? () => _editUnit(context, session) : null,
                enabled: canEdit,
              ),
              const _RowDivider(),
              _Row(
                icon: Icons.bookmark_rounded,
                title: 'Saved addresses',
                // Its own table: shown for anyone signed in, whether or not the profile has loaded.
                // A failed read is never shown as "None yet": a tap reads again.
                value: !session.isSignedIn
                    ? null
                    : session.addressesLoadFailed
                        ? "Couldn't load your places. Tap to try again"
                        : session.savedAddresses.isEmpty
                            ? 'None yet. Save one in the location sheet'
                            : session.savedAddresses.map((a) => a.label).join(', '),
                onTap: !session.isSignedIn
                    ? null
                    : session.addressesLoadFailed
                        ? session.reloadAddresses
                        : session.savedAddresses.isNotEmpty
                            ? () => _editAddresses(context, session)
                            : null,
                enabled: session.isSignedIn,
              ),
              const _RowDivider(),
              _Row(
                icon: Icons.restaurant_menu_rounded,
                title: 'Dietary preferences',
                value: profile == null ? null : _dietSummary(profile.dietaryPreferences),
                onTap: canEdit ? () => _editDiet(context, session) : null,
                enabled: canEdit,
              ),
            ],
          ),
        ),
        const _SectionLabel('More'),
        Glass(
          child: Column(
            children: [
              _Row(icon: Icons.shield_outlined, title: 'Privacy & data', onTap: () => _showPrivacy(context)),
              const _RowDivider(),
              _Row(icon: Icons.help_outline_rounded, title: 'Help', onTap: () => _showHelp(context)),
              const _RowDivider(),
              // A guest has nothing to sign out of: the row offers the account
              // they may already have (TASK-UI-5). Their search and place are kept.
              session.isGuest
                  ? _Row(
                      icon: Icons.login_rounded,
                      title: 'Sign in',
                      onTap: () => context.push(AppRoutes.signIn),
                    )
                  : _Row(
                      icon: Icons.logout_rounded,
                      title: 'Sign out',
                      onTap: () {
                        // Clear any message that might mention the old user's place.
                        ScaffoldMessenger.of(context).clearSnackBars();
                        session.signOut();
                        context.go(AppRoutes.signIn);
                      },
                    ),
            ],
          ),
        ),
        // The one action that can't be undone sits apart, last.
        if (session.isSignedIn) ...[
          const SizedBox(height: 24),
          Glass(
            child: _Row(
              icon: Icons.delete_outline_rounded,
              title: 'Delete account',
              color: AppColors.danger,
              onTap: () => _confirmDelete(context, session),
            ),
          ),
        ],
      ],
    );
  }
}

/// Asks before deleting: it can't be undone. Then deletes the account on the
/// server (the caller's own only) and returns to sign-in.
Future<void> _confirmDelete(BuildContext context, AppSession session) async {
  // The account this confirmation is for: if another one is signed in by the
  // time Delete is tapped, nothing happens.
  final account = session.accountId;
  if (account == null) return;
  final sure = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('Delete your account?'),
      content: const Text('Your account and profile are removed for good. This can’t be undone.'),
      actions: [
        TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(true),
          style: TextButton.styleFrom(foregroundColor: AppColors.danger),
          child: const Text('Delete'),
        ),
      ],
    ),
  );
  if (sure != true || !context.mounted || session.accountId != account) return;
  final outcome = await session.deleteAccount(expectedAccountId: account);
  if (!context.mounted) return;
  if (outcome == AuthOutcome.ok && session.accountId == null) {
    ScaffoldMessenger.of(context).clearSnackBars();
    context.go(AppRoutes.signIn);
  } else {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(authMessage(outcome))));
  }
}



String _capitalized(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

String _dietSummary(List<String> diet) {
  if (diet.isEmpty) return 'None';
  final first = _capitalized(diet.first);
  return diet.length == 1 ? first : '$first +${diet.length - 1}';
}

/// Saves one edit and tells the person how it went. Only that field is
/// sent; the session drops the answer if the account changed meanwhile.
Future<void> _save(BuildContext context, AppSession session, ProfileChange change) async {
  final messenger = ScaffoldMessenger.of(context);
  final outcome = await session.updateProfile(change);
  messenger
    ..clearSnackBars()
    ..showSnackBar(SnackBar(content: Text(profileSaveMessage(outcome))));
}

/// Saves [change] once an editor closes, unless the account changed while it
/// was open (then nothing is saved onto the wrong person).
Future<void> _saveEdit(BuildContext context, AppSession session, String? account, ProfileChange change) async {
  if (!context.mounted || session.profile == null || session.accountId != account) return;
  await _save(context, session, change);
}

Future<void> _editName(BuildContext context, AppSession session) async {
  // An old "Saved." message would cover the editor's bottom option.
  ScaffoldMessenger.of(context).clearSnackBars();
  final current = session.profile;
  if (current == null) return;
  final account = session.accountId;
  final name = await _askText(context, title: 'Your name', initial: current.displayName, maxLength: Profile.maxNameLength);
  if (name == null || !context.mounted) return;
  await _saveEdit(context, session, account, ProfileChange(displayName: name));
}

/// A one-field dialog. Returns the text, or null if cancelled.
Future<String?> _askText(
  BuildContext context, {
  required String title,
  required String initial,
  required int maxLength,
  String? hint,
  bool allowEmpty = false,
}) =>
    showDialog<String>(
      context: context,
      builder: (_) => _TextDialog(title: title, initial: initial, maxLength: maxLength, hint: hint, allowEmpty: allowEmpty),
    );

/// Owns its text controller, so it lives until the dialog's closing
/// animation is over (disposing it when the dialog returns is too early).
class _TextDialog extends StatefulWidget {
  const _TextDialog({required this.title, required this.initial, required this.maxLength, this.hint, this.allowEmpty = false});
  final String title;
  final String initial;
  final int maxLength;
  final String? hint;
  final bool allowEmpty;

  @override
  State<_TextDialog> createState() => _TextDialogState();
}

class _TextDialogState extends State<_TextDialog> {
  late final _controller = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  bool get _ok => widget.allowEmpty || _controller.text.trim().isNotEmpty;

  void _submit() {
    if (_ok) Navigator.of(context).pop(_controller.text);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        maxLength: widget.maxLength,
        textCapitalization: TextCapitalization.words,
        decoration: InputDecoration(
          hintText: widget.hint,
          labelText: widget.title,
          errorText: _ok ? null : 'Enter at least one character.',
        ),
        onChanged: (_) => setState(() {}),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        TextButton(onPressed: _ok ? _submit : null, child: const Text('Save')),
      ],
    );
  }
}

Future<void> _editDiet(BuildContext context, AppSession session) async {
  // An old "Saved." message would cover the editor's bottom option.
  ScaffoldMessenger.of(context).clearSnackBars();
  final current = session.profile;
  if (current == null) return;
  final account = session.accountId;
  final chosen = await showModalBottomSheet<List<String>>(
    context: context,
    isScrollControlled: true,
    // Above the floating nav bar (on the tabs' navigator it sits under it).
    useRootNavigator: true,
    builder: (_) => _DietSheet(initial: current.dietaryPreferences),
  );
  if (chosen == null || !context.mounted) return;
  await _saveEdit(context, session, account, ProfileChange(dietaryPreferences: chosen));
}

/// The dietary choices sheet. Owns its selection: the sheet's builder can
/// run again (route or layout changes), and a selection kept there was reset,
/// so a tap could vanish and Save could store nothing (seen on the emulator).
class _DietSheet extends StatefulWidget {
  const _DietSheet({required this.initial});
  final List<String> initial;

  @override
  State<_DietSheet> createState() => _DietSheetState();
}

class _DietSheetState extends State<_DietSheet> {
  late final Set<String> _picked = {...widget.initial};

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Dietary preferences', style: text.titleLarge),
            const SizedBox(height: 4),
            Text(
              'Saved to your account. Search doesn’t use them yet.',
              style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final d in Profile.dietaryChoices)
                  FilterChip(
                    label: Text(_capitalized(d)),
                    selected: _picked.contains(d),
                    materialTapTargetSize: MaterialTapTargetSize.padded,
                    onSelected: (on) => setState(() => on ? _picked.add(d) : _picked.remove(d)),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: () => Navigator.of(context).pop([
                  for (final d in Profile.dietaryChoices)
                    if (_picked.contains(d)) d,
                ]),
                child: const Text('Save'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> _editRadius(BuildContext context, AppSession session) async {
  // An old "Saved." message would cover the editor's bottom option.
  ScaffoldMessenger.of(context).clearSnackBars();
  final current = session.profile;
  if (current == null) return;
  final account = session.accountId;
  final chosen = await showModalBottomSheet<int>(
    context: context,
    isScrollControlled: true,
    // Above the floating nav bar (on the tabs' navigator it sits under it).
    useRootNavigator: true,
    builder: (sheetContext) {
      final text = Theme.of(sheetContext).textTheme;
      return SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
                child: Text('Search distance', style: text.titleLarge),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text(
                  'How far new searches look from your location.',
                  style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
                ),
              ),
              // Stops in the person's unit; a saved distance between stops (5 km
              // is 3.1 mi) starts at the nearest. Saved when the slider is let
              // go, or when a preset is tapped.
              _RadiusSlider(
                initial: current.defaultRadiusMeters,
                onChosen: (m) => Navigator.of(sheetContext).pop(m),
              ),
            ],
          ),
        ),
      );
    },
  );
  // Saved even if it matches what the sheet showed: an earlier choice may
  // still be saving, and the last pick must win.
  if (chosen == null || !context.mounted) return;
  await _saveEdit(context, session, account, ProfileChange(defaultRadiusMeters: chosen));
}

/// The search distance as a slider over round stops, with two presets.
class _RadiusSlider extends StatefulWidget {
  final int initial;
  final ValueChanged<int> onChosen;
  const _RadiusSlider({required this.initial, required this.onChosen});

  @override
  State<_RadiusSlider> createState() => _RadiusSliderState();
}

class _RadiusSliderState extends State<_RadiusSlider> {
  /// The round stops, plus the saved distance itself when it falls between
  /// them (20 km is 12.4 mi), so every stop, the nearest one too, can be
  /// chosen and saved.
  late final List<int> _stops = ({...radiusChoices(), widget.initial}.toList()..sort());

  /// Where the slider started: the saved distance. Save is offered only once
  /// another stop is chosen, so it is never replaced without the person
  /// choosing.
  /// The slider itself never saves: keyboards and screen readers move it a
  /// stop at a time, each step reported as a release.
  late final int _start = _stops.indexOf(widget.initial);
  late int _index = _start;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Text(formatRadius(_stops[_index]), style: text.headlineSmall),
          ),
          Slider(
            value: _index.toDouble(),
            min: 0,
            max: (_stops.length - 1).toDouble(),
            divisions: _stops.length - 1,
            label: formatRadius(_stops[_index]),
            semanticFormatterCallback: (v) => formatRadius(_stops[v.round()]),
            onChanged: (v) => setState(() => _index = v.round()),
          ),
          // The range at each end, so the far stops are known before dragging.
          // Read from the slider itself by screen readers, so skipped here.
          ExcludeSemantics(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  for (final m in [_stops.first, _stops.last])
                    Text(formatRadius(m), style: text.labelMedium?.copyWith(color: AppColors.textMuted)),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: FilledButton(
              onPressed: _index == _start ? null : () => widget.onChosen(_stops[_index]),
              style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
              child: Text(_index == _start ? 'Save' : 'Save ${formatRadius(_stops[_index])}'),
            ),
          ),
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final (label, meters) in [('Walking distance', walkingRadius()), ('Short drive', shortDriveRadius())])
                  ActionChip(
                    label: Text('$label · ${formatRadius(meters)}'),
                    onPressed: () => widget.onChosen(meters),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The person's saved places to search from (TASK-009b): remove them here;
/// they are saved from the location sheet.
Future<void> _editAddresses(BuildContext context, AppSession session) async {
  ScaffoldMessenger.of(context).clearSnackBars();
  await showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    builder: (sheetContext) => ListenableBuilder(
      listenable: session,
      builder: (sheetContext, _) {
        final text = Theme.of(sheetContext).textTheme;
        final saved = session.savedAddresses;
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 4),
                child: Text('Saved addresses', style: text.titleLarge),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text(
                  'Only each name and Google’s place ID are kept, with your account.',
                  style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
                ),
              ),
              if (saved.isEmpty)
                const Padding(padding: EdgeInsets.fromLTRB(20, 8, 20, 16), child: Text('Nothing saved.')),
              // Scrolls inside the sheet, so with all ten saved every Remove
              // stays in reach (this is the only place to remove one).
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
              for (final a in saved)
                ListTile(
                  leading: Icon(switch (a.kind) {
                    AddressKind.home => Icons.home_rounded,
                    AddressKind.work => Icons.work_rounded,
                    AddressKind.other => Icons.place_rounded,
                  }),
                  title: Text(a.label),
                  trailing: IconButton(
                    tooltip: 'Remove ${a.label}',
                    icon: const Icon(Icons.delete_outline_rounded, color: AppColors.danger),
                    onPressed: () async {
                      final messenger = ScaffoldMessenger.of(context);
                      final outcome = await session.removeAddress(a.id);
                      if (outcome != AddressOutcome.ok) messenger.showSnackBar(SnackBar(content: Text(addressMessage(outcome))));
                    },
                  ),
                ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    ),
  );
}

/// Miles or kilometres, kept on the profile (TASK-010).
Future<void> _editUnit(BuildContext context, AppSession session) async {
  ScaffoldMessenger.of(context).clearSnackBars();
  final current = session.profile;
  if (current == null) return;
  final account = session.accountId;
  final chosen = await showModalBottomSheet<DistanceUnit>(
    context: context,
    useRootNavigator: true,
    builder: (sheetContext) {
      final text = Theme.of(sheetContext).textTheme;
      return SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
              child: Text('Distance units', style: text.titleLarge),
            ),
            for (final (unit, label) in [(DistanceUnit.miles, 'Miles'), (DistanceUnit.km, 'Kilometres')])
              ListTile(
                title: Text(label),
                trailing: unit == deviceUnit ? const Icon(Icons.check_rounded, color: AppColors.accent) : null,
                selected: unit == deviceUnit,
                onTap: () => Navigator.of(sheetContext).pop(unit),
              ),
            const SizedBox(height: 8),
          ],
        ),
      );
    },
  );
  if (chosen == null || !context.mounted) return;
  await _saveEdit(context, session, account, ProfileChange(distanceUnit: chosen));
}

void _showHelp(BuildContext context) {
  showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('How Cravera works'),
      content: const SingleChildScrollView(
        child: Text(
          'Type what you\u2019re craving, in your own words. Cravera shows one place that is open now and near you.\n\n'
          'No shows the next place. Cheaper, Closer and Something else change the search. After a few Nos, '
          'Narrow it down lets you type more, like \u201cno seafood\u201d.\n\n'
          'Yes opens directions in your maps app. The place chip at the top sets where to search; '
          'Search distance in Profile sets how far.',
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: const Text('OK'))],
    ),
  );
}

void _showPrivacy(BuildContext context) {
  showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('Privacy & data'),
      content: const SingleChildScrollView(
        child: Text(
          'With an account, Cravera keeps your email, name, search settings, dietary preferences, saved places and saved addresses. '
          'Only you can read or change them, and Delete account removes them for good.\n\n'
          'If you pick a username, people can send you a friend request by typing it exactly; nobody can browse or search the users. '
          'A friend, or someone you asked, sees your name and username. Remove a friend at any time.\n\n'
          'To find a place, your craving and the area you search are sent to Google (Places and Gemini). '
          'Cravera doesn’t keep your searches or your location.',
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: const Text('OK'))],
    ),
  );
}

class _Stat extends StatelessWidget {
  final String value;
  final String label;
  final VoidCallback? onTap;
  const _Stat({required this.value, required this.label, this.onTap});

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Glass(
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Column(
            children: [
              Text(value, style: text.headlineSmall?.copyWith(color: AppColors.accent)),
              const SizedBox(height: 2),
              Text(label, style: text.bodyMedium?.copyWith(color: AppColors.textMuted)),
            ],
          ),
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  final String text;
  const _SectionLabel(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 22, 6, 8),
      child: Text(
        text.toUpperCase(),
        style: Theme.of(context).textTheme.labelMedium?.copyWith(color: AppColors.textMuted, letterSpacing: 1.2),
      ),
    );
  }
}

class _Row extends StatelessWidget {
  final IconData icon;
  final String title;

  /// The current setting, shown under the title.
  final String? value;

  /// Null makes a plain row with no chevron.
  final VoidCallback? onTap;

  /// False shows a setting greyed out (guests, or while the profile loads).
  final bool enabled;
  final Color? color;
  const _Row({required this.icon, required this.title, this.value, this.onTap, this.enabled = true, this.color});

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final c = !enabled ? AppColors.textSecondary : (color ?? AppColors.textPrimary);
    final row = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 52),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        child: Row(
          children: [
            Icon(icon, size: 22, color: color ?? AppColors.textSecondary),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: text.titleMedium?.copyWith(color: c)),
                  if (value != null && value!.isNotEmpty)
                    Text(value!, style: text.bodyMedium?.copyWith(color: AppColors.textSecondary)),
                ],
              ),
            ),
            if (onTap != null) Icon(Icons.chevron_right_rounded, color: (color ?? AppColors.textMuted).withValues(alpha: 0.8)),
          ],
        ),
      ),
    );
    // One control for screen readers: title and value read together.
    return MergeSemantics(
      child: onTap == null
          ? Semantics(enabled: enabled, child: row)
          : InkWell(onTap: onTap, child: row),
    );
  }
}

class _RowDivider extends StatelessWidget {
  const _RowDivider();

  @override
  Widget build(BuildContext context) =>
      const Divider(height: 1, indent: 52, color: AppColors.glassEdge);
}
