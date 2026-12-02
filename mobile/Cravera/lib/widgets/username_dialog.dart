import 'package:flutter/material.dart';

import '../core/session.dart';
import '../services/friends_service.dart';

/// Asks for a username and saves it (TASK-015 F1). Used by Profile and
/// Friends. Says how it went in a snack bar.
Future<void> editUsername(BuildContext context, AppSession session) async {
  final messenger = ScaffoldMessenger.of(context);
  messenger.clearSnackBars();
  final account = session.accountId;
  final generation = session.accountGeneration;
  bool sameAccount() => session.accountId == account && session.accountGeneration == generation;
  final current = session.profile?.username;
  // What the dialog is based on: a save that lands while it is open makes
  // this one answer "changed" instead of overwriting it.
  final revision = session.profile?.usernameRev ?? 0;
  final typed = await showDialog<String>(
    context: context,
    builder: (_) => _UsernameDialog(initial: current ?? ''),
  );
  if (typed == null || !context.mounted || !sameAccount()) return;
  if (normalizeUsername(typed) == (current ?? '')) return;
  final outcome = await session.setUsername(typed, revision: revision);
  if (!context.mounted || !sameAccount()) return;
  final message = outcome == FriendOutcome.ok
      ? (session.profile?.username == null ? 'Username removed.' : 'Username saved.')
      : friendMessage(outcome);
  messenger
    ..clearSnackBars()
    ..showSnackBar(SnackBar(content: Text(message)));
}

/// Owns its text controller, so it lives until the closing animation ends.
class _UsernameDialog extends StatefulWidget {
  const _UsernameDialog({required this.initial});
  final String initial;

  @override
  State<_UsernameDialog> createState() => _UsernameDialogState();
}

class _UsernameDialogState extends State<_UsernameDialog> {
  late final _controller = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  String get _value => normalizeUsername(_controller.text);

  /// Empty removes the username (only offered when there is one).
  bool get _ok => _value.isEmpty ? widget.initial.isNotEmpty : usernameFormat.hasMatch(_value);

  void _submit() {
    if (_ok) Navigator.of(context).pop(_controller.text);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Your username'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Friends add you by typing it exactly. It’s the only way to find you.'),
          const SizedBox(height: 8),
          TextField(
            controller: _controller,
            autofocus: true,
            maxLength: 20,
            autocorrect: false,
            enableSuggestions: false,
            textCapitalization: TextCapitalization.none,
            decoration: InputDecoration(
              labelText: 'Username',
              prefixText: '@',
              helperText: widget.initial.isEmpty
                  ? 'Letters, numbers and _'
                  : 'Leave empty to remove it. A change clears requests waiting for you.',
              helperMaxLines: 2,
              errorText: _value.isEmpty || _ok ? null : '3 to 20 letters, numbers or _',
            ),
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _submit(),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        TextButton(onPressed: _ok ? _submit : null, child: const Text('Save')),
      ],
    );
  }
}
