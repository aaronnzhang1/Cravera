import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:share_plus/share_plus.dart';

import '../core/app_colors.dart';
import '../core/routes.dart';
import '../core/session.dart';
import '../services/friends_service.dart';
import '../widgets/glass.dart';
import '../widgets/username_dialog.dart';

/// Friends (TASK-015 F1). Signed in: your username, Add friend by exact
/// username, requests and friends. Guests: create an account, and Invite.
class FriendsScreen extends StatelessWidget {
  const FriendsScreen({super.key});

  /// Opens the system share sheet with [text]. Tests replace it.
  @visibleForTesting
  static Future<void> Function(String text) shareText =
      (text) => SharePlus.instance.share(ShareParams(text: text));

  /// What Invite shares. No link yet: the app isn't in a store.
  static const inviteText =
      'I’m using Cravera: tell it what you’re craving and it picks one open place nearby. Want to try it with me?';

  @override
  Widget build(BuildContext context) {
    final session = AppSessionScope.of(context);
    if (session.isSignedIn && session.friends != null) {
      // A new account on this phone starts from a fresh list.
      return _SignedInFriends(key: ValueKey(session.accountGeneration), session: session);
    }
    return const _GuestFriends();
  }
}

/// Opens the share sheet; if sharing isn't available, copies the invite.
Future<void> _invite(BuildContext context) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    await FriendsScreen.shareText(FriendsScreen.inviteText);
  } catch (_) {
    await Clipboard.setData(const ClipboardData(text: FriendsScreen.inviteText));
    messenger
      ..clearSnackBars()
      ..showSnackBar(const SnackBar(content: Text('Invite copied. Paste it in a message to a friend.')));
  }
}

/// Bottom padding clears the floating nav bar.
EdgeInsets _listPadding(BuildContext context) =>
    EdgeInsets.fromLTRB(16, 8, 16, 24 + MediaQuery.paddingOf(context).bottom);

class _GuestFriends extends StatelessWidget {
  const _GuestFriends();

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return ListView(
      padding: _listPadding(context),
      children: [
        const PageHeader(title: 'Friends', subtitle: 'Food is better shared.'),
        Glass(
          tint: AppColors.accent,
          padding: const EdgeInsets.fromLTRB(20, 22, 20, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const _AvatarStack(),
              const SizedBox(height: 16),
              Text('Bring your people', style: text.headlineSmall),
              const SizedBox(height: 6),
              Text(
                'Create an account to add friends. Invite the people you eat with, too.',
                style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
              ),
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  // Pushed, so Back returns here and the guest session is kept.
                  onPressed: () => context.push(AppRoutes.signUp),
                  child: const Text('Create account'),
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: () => _invite(context),
                  icon: const Icon(Icons.person_add_alt_1_rounded),
                  label: const Text('Invite a friend'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _SignedInFriends extends StatefulWidget {
  const _SignedInFriends({super.key, required this.session});
  final AppSession session;

  @override
  State<_SignedInFriends> createState() => _SignedInFriendsState();
}

class _SignedInFriendsState extends State<_SignedInFriends> {
  final _add = TextEditingController();
  List<FriendEntry>? _entries;
  bool _failed = false;

  /// True while a request is on its way: the buttons wait for it.
  bool _busy = false;

  /// Numbers list reads: an older answer never replaces a newer one.
  int _read = 0;

  FriendsService get _service => widget.session.friends!;

  /// The account this page was opened for. The page is rebuilt for a new
  /// one, but an answer can arrive before that rebuild: it is dropped.
  late final int _generation = widget.session.accountGeneration;
  bool get _current => mounted && widget.session.accountGeneration == _generation;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _add.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final read = ++_read;
    if (_failed) setState(() => _failed = false);
    final entries = await _service.list();
    if (!_current || read != _read) return;
    setState(() {
      _entries = entries ?? _entries;
      _failed = entries == null;
    });
  }

  /// Runs one change, says how it went, and reads the list again.
  Future<void> _act(Future<FriendOutcome> Function() change, {VoidCallback? onDone}) async {
    if (_busy || !_current) return;
    final messenger = ScaffoldMessenger.of(context)..clearSnackBars();
    setState(() => _busy = true);
    final outcome = await change();
    if (!_current) return;
    if (outcome == FriendOutcome.sent || outcome == FriendOutcome.accepted) onDone?.call();
    messenger.showSnackBar(SnackBar(content: Text(friendMessage(outcome))));
    // The buttons wait for the new list, so a row that was just answered
    // can't be tapped again.
    await _load();
    if (mounted) setState(() => _busy = false);
  }

  void _send() {
    final name = normalizeUsername(_add.text);
    if (!usernameFormat.hasMatch(name)) {
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text(friendMessage(FriendOutcome.invalid))));
      return;
    }
    _act(() => _service.send(name), onDone: _add.clear);
  }

  Future<void> _remove(FriendEntry entry) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Remove ${entry.title}?'),
        content: const Text('They won’t be told. You can add each other again later.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Remove')),
        ],
      ),
    );
    if (sure == true && _current) await _act(() => _service.remove(entry.id));
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final session = AppSessionScope.of(context);
    final username = session.profile?.username;
    final entries = _entries;
    List<FriendEntry> of(FriendKind kind) => [for (final e in entries ?? const <FriendEntry>[]) if (e.kind == kind) e];
    final incoming = of(FriendKind.incoming);
    final friends = of(FriendKind.friend);
    final outgoing = of(FriendKind.outgoing);

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        // Pull to refresh works even when everything fits on screen.
        physics: const AlwaysScrollableScrollPhysics(),
        padding: _listPadding(context),
        children: [
          const PageHeader(title: 'Friends', subtitle: 'Food is better shared.'),
          Glass(
            tint: AppColors.accent,
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (username == null) ...[
                  Text('Pick a username so friends can add you', style: text.titleMedium),
                  const SizedBox(height: 4),
                  Text(
                    'People find you only by typing it exactly. Nobody can browse or search for you.',
                    style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
                  ),
                  const SizedBox(height: 14),
                  FilledButton(
                    // Closed while a save is on its way, as in Profile.
                    onPressed: session.profile == null || session.profileSaving ? null : () => editUsername(context, session),
                    child: const Text('Pick a username'),
                  ),
                ] else ...[
                  Text('You’re @$username', style: text.titleMedium),
                  const SizedBox(height: 4),
                  Text(
                    'Friends add you by typing it exactly.',
                    style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: _add,
                    enabled: !_busy,
                    maxLength: 20,
                    autocorrect: false,
                    enableSuggestions: false,
                    textInputAction: TextInputAction.send,
                    decoration: const InputDecoration(
                      labelText: 'Add a friend',
                      hintText: 'Their exact username',
                      prefixText: '@',
                      counterText: '',
                    ),
                    onSubmitted: (_) => _send(),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton(
                          onPressed: _busy ? null : _send,
                          child: const Text('Send request'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () => _invite(context),
                          child: const Text('Invite'),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          if (entries == null && !_failed)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator()),
            ),
          if (_failed)
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 18, 6, 0),
              child: Row(
                children: [
                  Expanded(
                    child: Text('Couldn’t load your friends.',
                        style: text.bodyMedium?.copyWith(color: AppColors.textSecondary)),
                  ),
                  TextButton(onPressed: _load, child: const Text('Try again')),
                ],
              ),
            ),
          if (incoming.isNotEmpty) ...[
            const _SectionLabel('Requests'),
            _Rows([
              for (final e in incoming)
                _PersonRow(
                  entry: e,
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextButton(
                        onPressed: _busy ? null : () => _act(() => _service.respond(e.id, accept: false)),
                        child: const Text('Decline'),
                      ),
                      FilledButton.tonal(
                        onPressed: _busy ? null : () => _act(() => _service.respond(e.id, accept: true)),
                        child: const Text('Accept'),
                      ),
                    ],
                  ),
                ),
            ]),
          ],
          if (entries != null) ...[
            const _SectionLabel('Your friends'),
            if (friends.isEmpty)
              Glass(
                padding: const EdgeInsets.all(18),
                child: Text(
                  'No friends yet. Add someone by their username, or invite them.',
                  style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
                ),
              )
            else
              _Rows([
                for (final e in friends)
                  _PersonRow(
                    entry: e,
                    trailing: IconButton(
                      tooltip: 'Remove ${e.title}',
                      onPressed: _busy ? null : () => _remove(e),
                      icon: const Icon(Icons.person_remove_outlined),
                    ),
                  ),
              ]),
          ],
          if (outgoing.isNotEmpty) ...[
            const _SectionLabel('Sent'),
            _Rows([
              for (final e in outgoing)
                _PersonRow(
                  entry: e,
                  subtitle: 'Waiting for them',
                  trailing: TextButton(
                    onPressed: _busy ? null : () => _act(() => _service.cancel(e.id)),
                    child: const Text('Cancel'),
                  ),
                ),
            ]),
          ],
        ],
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.label);
  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 22, 6, 8),
      child: Text(
        label.toUpperCase(),
        style: Theme.of(context).textTheme.labelMedium?.copyWith(color: AppColors.textMuted, letterSpacing: 1.2),
      ),
    );
  }
}

class _Rows extends StatelessWidget {
  const _Rows(this.rows);
  final List<Widget> rows;

  @override
  Widget build(BuildContext context) {
    return Glass(
      child: Column(
        children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) const Divider(height: 1, indent: 68, color: AppColors.glassEdge),
            rows[i],
          ],
        ],
      ),
    );
  }
}

class _PersonRow extends StatelessWidget {
  const _PersonRow({required this.entry, required this.trailing, this.subtitle});
  final FriendEntry entry;
  final Widget trailing;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final second = subtitle ?? (entry.displayName != null && entry.username != null ? '@${entry.username}' : null);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(color: AppColors.accentSoft, shape: BoxShape.circle),
            child: const Icon(Icons.person_outline_rounded, size: 20, color: AppColors.accent),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: MergeSemantics(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(entry.title, style: text.titleMedium, overflow: TextOverflow.ellipsis),
                  if (second != null)
                    Text(second, style: text.bodyMedium?.copyWith(color: AppColors.textSecondary)),
                ],
              ),
            ),
          ),
          trailing,
        ],
      ),
    );
  }
}

/// Three overlapping circles: a group, without pretending to be real people.
class _AvatarStack extends StatelessWidget {
  const _AvatarStack();

  static const _icons = [Icons.ramen_dining_rounded, Icons.local_pizza_rounded, Icons.lunch_dining_rounded];
  static const _colors = [AppColors.accentLight, AppColors.sage, AppColors.accentPressed];

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: SizedBox(
        height: 48,
        width: 48 + 2 * 32,
        child: Stack(
          children: [
            for (var i = 0; i < 3; i++)
              Positioned(
                left: i * 32.0,
                child: Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: _colors[i],
                    shape: BoxShape.circle,
                    border: Border.all(color: AppColors.surface, width: 3),
                  ),
                  child: Icon(_icons[i], color: AppColors.onAccent, size: 22),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
