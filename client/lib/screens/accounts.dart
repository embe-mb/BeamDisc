import 'package:flutter/material.dart';

import '../input/arrow_focus.dart';
import '../api.dart';
import '../system_insets.dart';
import 'sign_in.dart';

/// Change the signed-in user's own password.
Future<void> showChangePassword(BuildContext context, BeamDiscApi api) async {
  final current = TextEditingController();
  final next = TextEditingController();
  final confirm = TextEditingController();
  String? error;
  var busy = false;
  final done = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setLocal) {
      Future<void> save() async {
        if (next.text != confirm.text) return setLocal(() => error = "The new passwords don't match.");
        if (next.text.characters.length < 8) return setLocal(() => error = 'Use at least 8 characters.');
        setLocal(() {
          busy = true;
          error = null;
        });
        try {
          await api.changePassword(current.text, next.text);
          if (ctx.mounted) Navigator.pop(ctx, true);
        } on ApiException catch (e) {
          setLocal(() {
            busy = false;
            error = e.status == 401 ? "The current password isn't right." : e.message;
          });
        }
      }

      return AlertDialog(
        title: const Text('Change password'),
        content: SizedBox(
          width: 360,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: current, obscureText: true, autofocus: true, enabled: !busy,
                decoration: const InputDecoration(labelText: 'Current password')),
            const SizedBox(height: 8),
            TextField(controller: next, obscureText: true, enabled: !busy,
                decoration: const InputDecoration(labelText: 'New password', helperText: 'At least 8 characters')),
            const SizedBox(height: 8),
            TextField(controller: confirm, obscureText: true, enabled: !busy,
                decoration: const InputDecoration(labelText: 'New password again'), onSubmitted: (_) => save()),
            if (error != null) ...[
              const SizedBox(height: 12),
              Text(error!, style: TextStyle(color: Theme.of(ctx).colorScheme.error)),
            ],
          ]),
        ),
        actions: [
          TextButton(onPressed: busy ? null : () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: busy ? null : save, child: const Text('Change')),
        ],
      );
    }),
  );
  for (final c in [current, next, confirm]) {
    c.dispose();
  }
  if (done == true && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Password changed. Other devices signed in as you have been signed out.')));
  }
}

/// Admins: add, change and remove users.
class ManageUsersScreen extends StatefulWidget {
  const ManageUsersScreen({super.key, required this.api});
  final BeamDiscApi api;

  @override
  State<ManageUsersScreen> createState() => _ManageUsersScreenState();
}

class _ManageUsersScreenState extends State<ManageUsersScreen> {
  List<Account>? _users;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final u = await widget.api.users();
      if (mounted) setState(() => _users = u..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase())));
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  void _snack(String s) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));

  Future<void> _edit([Account? user]) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _UserDialog(api: widget.api, user: user, isMe: user?.id == widget.api.account?.id),
    );
    if (saved == true) await _load();
  }

  Future<void> _delete(Account u) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Remove ${u.name}?'),
        content: const Text('Their account and their watched list are deleted. The discs and film information stay.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(ctx).colorScheme.error),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await widget.api.deleteUser(u.id);
      await _load();
    } on ApiException catch (e) {
      _snack(e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final users = _users;
    final me = widget.api.account?.id;
    return Scaffold(
      appBar: AppBar(title: const Text('Users')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _edit(),
        icon: const Icon(Icons.person_add_alt_1),
        label: const Text('Add user'),
      ),
      body: users == null
          ? Center(child: _error != null ? Text(_error!) : const CircularProgressIndicator())
          : ListView(
              padding: clearOfSystemBars(context, const EdgeInsets.fromLTRB(16, 8, 16, 96)),
              children: [
                for (final u in users)
                  Card(
                    child: RowWithButtons(
                      row: ListTile(
                        leading: ProfileAvatar(name: u.name),
                        title: Text(u.id == me ? '${u.name} (you)' : u.name),
                        subtitle: Text([
                          u.admin ? 'Admin' : 'User',
                          if (u.hidden) 'not shown on the sign-in screen',
                        ].join(' · ')),
                        onTap: () => _edit(u),
                      ),
                      buttons: [
                        IconButton(tooltip: 'Edit', onPressed: () => _edit(u), icon: const Icon(Icons.edit_outlined)),
                        if (u.id != me)
                          IconButton(
                            tooltip: 'Remove',
                            onPressed: () => _delete(u),
                            icon: Icon(Icons.delete_outline, color: t.colorScheme.error),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
    );
  }
}

class _UserDialog extends StatefulWidget {
  const _UserDialog({required this.api, this.user, required this.isMe});
  final BeamDiscApi api;
  final Account? user;
  final bool isMe;

  @override
  State<_UserDialog> createState() => _UserDialogState();
}

class _UserDialogState extends State<_UserDialog> {
  late final _name = TextEditingController(text: widget.user?.name ?? '');
  final _password = TextEditingController();
  late bool _admin = widget.user?.admin ?? false;
  late bool _hidden = widget.user?.hidden ?? false;
  bool _busy = false;
  String? _error;

  bool get _isNew => widget.user == null;

  Future<void> _save() async {
    final pw = _password.text;
    if (_isNew && pw.characters.length < 8 || !_isNew && pw.isNotEmpty && pw.characters.length < 8) {
      return setState(() => _error = 'A password is at least 8 characters.');
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final u = widget.user;
      if (u == null) {
        await widget.api.createUser(_name.text.trim(), pw, admin: _admin, hidden: _hidden);
      } else {
        await widget.api.updateUser(
          u.id,
          name: _name.text.trim() == u.name ? null : _name.text.trim(),
          password: pw.isEmpty ? null : pw,
          admin: _admin == u.admin ? null : _admin,
          hidden: _hidden == u.hidden ? null : _hidden,
        );
        if (widget.isMe) await widget.api.me();
      }
      if (mounted) Navigator.pop(context, true);
    } on ApiException catch (e) {
      setState(() {
        _busy = false;
        _error = e.message[0].toUpperCase() + e.message.substring(1);
      });
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(_isNew ? 'Add user' : 'Edit ${widget.user!.name}'),
      content: SizedBox(
        width: 380,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: _name, autofocus: _isNew, enabled: !_busy,
              decoration: const InputDecoration(labelText: 'Name')),
          const SizedBox(height: 8),
          TextField(
            controller: _password,
            obscureText: true,
            enabled: !_busy,
            decoration: InputDecoration(
              labelText: _isNew ? 'Password' : 'New password',
              helperText: _isNew ? 'At least 8 characters' : 'Leave empty to keep the current one',
            ),
          ),
          const SizedBox(height: 8),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _admin,
            // An admin can't take away their own admin rights.
            onChanged: _busy || widget.isMe ? null : (v) => setState(() => _admin = v),
            title: const Text('Admin'),
            subtitle: const Text('Can manage users, rescan and edit film information'),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _hidden,
            onChanged: _busy ? null : (v) => setState(() => _hidden = v),
            title: const Text('Hide from the sign-in screen'),
            subtitle: const Text('Sign in by typing the name instead'),
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
        ]),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _busy ? null : _save, child: Text(_isNew ? 'Add' : 'Save')),
      ],
    );
  }
}
