import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api.dart';
import '../settings.dart';
import '../system_insets.dart';
import 'connect.dart';
import '../widgets/logo.dart';
import 'shelf.dart';

/// The centred column the connect, setup and sign-in screens share.
class AuthScaffold extends StatelessWidget {
  const AuthScaffold({super.key, required this.title, this.subtitle, required this.children, this.maxWidth = 420});
  final String title;
  final String? subtitle;
  final List<Widget> children;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: clearOfSystemBars(context, const EdgeInsets.all(24)),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: AutofillGroup(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Center(child: BeamDiscLogo(size: 72)),
                  const SizedBox(height: 12),
                  Text(title, textAlign: TextAlign.center, style: t.textTheme.headlineMedium),
                  if (subtitle != null) ...[
                    const SizedBox(height: 4),
                    Text(subtitle!, textAlign: TextAlign.center,
                        style: t.textTheme.bodyMedium?.copyWith(color: t.colorScheme.onSurfaceVariant)),
                  ],
                  const SizedBox(height: 32),
                  ...children,
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class BusyButton extends StatelessWidget {
  const BusyButton({super.key, required this.busy, required this.label, required this.onPressed});
  final bool busy;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => FilledButton(
        onPressed: busy ? null : onPressed,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: busy
              ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
              : Text(label),
        ),
      );
}

/// A round badge with the user's initial, coloured by their name.
class ProfileAvatar extends StatelessWidget {
  const ProfileAvatar({super.key, required this.name, this.size = 40});
  final String name;
  final double size;

  static const _colors = [
    Color(0xFF3D7BFF), Color(0xFFE5484D), Color(0xFF30A46C), Color(0xFFF5A524),
    Color(0xFF8E4EC6), Color(0xFF12A594), Color(0xFFD6409F), Color(0xFF6E56CF),
  ];

  @override
  Widget build(BuildContext context) {
    final c = _colors[name.toLowerCase().codeUnits.fold<int>(0, (a, b) => (a * 31 + b) & 0x7fffffff) % _colors.length];
    final initial = name.isEmpty ? '?' : name.characters.first.toUpperCase();
    return CircleAvatar(
      radius: size / 2,
      backgroundColor: c,
      child: Text(initial,
          style: TextStyle(color: Colors.white, fontSize: size * 0.45, fontWeight: FontWeight.w600)),
    );
  }
}

/// After signing in: remember the session and open the shelf.
Future<void> _enter(BuildContext context, BeamDiscApi api, String address) async {
  await SavedServer(address, api.token).save();
  if (!context.mounted) return;
  Navigator.of(context).pushAndRemoveUntil(
    MaterialPageRoute(builder: (_) => ShelfScreen(api: api)),
    (_) => false,
  );
}

String _message(ApiException e) => switch (e.status) {
      401 => 'Wrong name or password.',
      429 => 'Too many wrong attempts. ${e.message[0].toUpperCase()}${e.message.substring(1)}.',
      _ => e.message,
    };

void _changeServer(BuildContext context, BeamDiscApi api, String address) {
  api.close();
  SavedServer.forget();
  Navigator.of(context).pushAndRemoveUntil(
    MaterialPageRoute(builder: (_) => ConnectScreen(initial: SavedServer(address, null))),
    (_) => false,
  );
}

/// A new server: create the admin account, with the code the server shows.
class SetupScreen extends StatefulWidget {
  const SetupScreen({super.key, required this.api, required this.address, required this.serverName});
  final BeamDiscApi api;
  final String address;
  final String serverName;

  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen> {
  final _code = TextEditingController();
  final _name = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  bool _busy = false;
  String? _error;

  Future<void> _create() async {
    if (_password.text != _confirm.text) {
      setState(() => _error = "The passwords don't match.");
      return;
    }
    if (_password.text.characters.length < 8) {
      setState(() => _error = 'Use a password of at least 8 characters.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.api.setup(_code.text.trim(), _name.text.trim(), _password.text);
      if (mounted) await _enter(context, widget.api, widget.address);
    } on ApiException catch (e) {
      setState(() => _error = e.status == 403 ? "That setup code isn't right." : _message(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    for (final c in [_code, _name, _password, _confirm]) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    InputDecoration deco(String label, {String? helper}) =>
        InputDecoration(labelText: label, helperText: helper, border: const OutlineInputBorder());
    return AuthScaffold(
      title: 'Set up ${widget.serverName}',
      subtitle: 'Create the admin account. Admins add the other users and look after the library.',
      children: [
        TextField(
          controller: _code,
          autofocus: true,
          enabled: !_busy,
          textCapitalization: TextCapitalization.characters,
          decoration: deco('Setup code', helper: 'Shown in the server\'s window, and in setup-code.txt in its data folder'),
        ),
        const SizedBox(height: 16),
        TextField(
          controller: _name,
          enabled: !_busy,
          autofillHints: const [AutofillHints.newUsername],
          decoration: deco('Your name'),
        ),
        const SizedBox(height: 16),
        TextField(
          controller: _password,
          enabled: !_busy,
          obscureText: true,
          autofillHints: const [AutofillHints.newPassword],
          decoration: deco('Password', helper: 'At least 8 characters'),
        ),
        const SizedBox(height: 16),
        TextField(
          controller: _confirm,
          enabled: !_busy,
          obscureText: true,
          decoration: deco('Password again'),
          onSubmitted: (_) => _create(),
        ),
        if (_error != null) ...[
          const SizedBox(height: 16),
          Text(_error!, style: TextStyle(color: t.colorScheme.error)),
        ],
        const SizedBox(height: 24),
        BusyButton(busy: _busy, label: 'Create admin account', onPressed: _create),
        const SizedBox(height: 8),
        TextButton(onPressed: () => _changeServer(context, widget.api, widget.address), child: const Text('Change server')),
      ],
    );
  }
}

/// Pick a profile and enter its password.
class SignInScreen extends StatefulWidget {
  const SignInScreen({super.key, required this.api, required this.address, required this.serverName});
  final BeamDiscApi api;
  final String address;
  final String serverName;

  @override
  State<SignInScreen> createState() => _SignInScreenState();
}

class _SignInScreenState extends State<SignInScreen> {
  static const _androidTv = MethodChannel('app.beamdisc.beamdisc/android_tv');
  List<Account>? _profiles;
  Account? _picked;
  bool _typeName = false;
  bool _nativePassword = false;
  final _name = TextEditingController();
  final _password = TextEditingController();
  final _passwordFocus = FocusNode();
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadProfiles();
  }

  Future<void> _loadProfiles() async {
    try {
      final p = await widget.api.profiles();
      final nativePassword = Platform.isAndroid && (await _androidTv.invokeMethod<bool>('isTelevision') ?? false);
      if (!mounted) return;
      setState(() {
        _profiles = p;
        _typeName = p.isEmpty;
        _nativePassword = nativePassword;
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  void _pick(Account? a) {
    setState(() {
      _picked = a;
      _typeName = a == null;
      _password.clear();
      _error = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && (!_nativePassword || a != null)) _passwordFocus.requestFocus();
    });
  }

  Future<void> _enterTvPassword() async {
    final password = await _androidTv.invokeMethod<String>('enterPassword');
    if (mounted && password != null) await _signIn(password);
  }

  Future<void> _signIn(String password) async {
    final name = _picked?.name ?? _name.text.trim();
    if (_busy || name.isEmpty || password.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.api.login(name, password);
      if (mounted) await _enter(context, widget.api, widget.address);
    } on ApiException catch (e) {
      setState(() => _error = _message(e));
      _password.clear();
      _passwordFocus.requestFocus();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _password.dispose();
    _passwordFocus.dispose();
    super.dispose();
  }

  Widget _tile(Account? a) {
    final t = Theme.of(context);
    final selected = a == null ? (_typeName && _picked == null && (_profiles?.isNotEmpty ?? false)) : _picked?.id == a.id;
    return SizedBox(
      width: 112,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: _busy ? null : () => _pick(a),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: selected ? t.colorScheme.primary : Colors.transparent, width: 2),
          ),
          child: Column(children: [
            a == null
                ? CircleAvatar(
                    radius: 32,
                    backgroundColor: t.colorScheme.surfaceContainerHighest,
                    child: Icon(Icons.person_add_alt_1, color: t.colorScheme.onSurfaceVariant, size: 28))
                : ProfileAvatar(name: a.name, size: 64),
            const SizedBox(height: 8),
            Text(a?.name ?? 'Someone else', maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final profiles = _profiles;
    final asking = _picked != null || _typeName;
    return AuthScaffold(
      title: widget.serverName,
      subtitle: "Who's watching?",
      maxWidth: 560,
      children: [
        if (profiles == null && _error == null)
          const Center(child: CircularProgressIndicator())
        else if (profiles != null && profiles.isNotEmpty)
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [for (final p in profiles) _tile(p), _tile(null)],
          ),
        if (asking) ...[
          const SizedBox(height: 24),
          if (_typeName) ...[
            TextField(
              controller: _name,
              enabled: !_busy,
              autofocus: true,
              autofillHints: const [AutofillHints.username],
              decoration: const InputDecoration(labelText: 'Name', border: OutlineInputBorder()),
              onSubmitted: (_) => _passwordFocus.requestFocus(),
            ),
            const SizedBox(height: 16),
          ],
          if (!_nativePassword)
            TextField(
              controller: _password,
              focusNode: _passwordFocus,
              enabled: !_busy,
              obscureText: true,
              autofillHints: const [AutofillHints.password],
              decoration: InputDecoration(
                labelText: _picked == null ? 'Password' : "${_picked!.name}'s password",
                border: const OutlineInputBorder(),
              ),
              onSubmitted: _signIn,
            ),
        ],
        if (_error != null) ...[
          const SizedBox(height: 16),
          Text(_error!, style: TextStyle(color: t.colorScheme.error)),
        ],
        if (asking) ...[
          const SizedBox(height: 24),
          if (_nativePassword)
            FilledButton(
              focusNode: _passwordFocus,
              onPressed: _busy ? null : _enterTvPassword,
              child: const Text('Enter password'),
            )
          else
            BusyButton(busy: _busy, label: 'Sign in', onPressed: () => _signIn(_password.text)),
        ],
        const SizedBox(height: 8),
        TextButton(onPressed: () => _changeServer(context, widget.api, widget.address), child: const Text('Change server')),
      ],
    );
  }
}

/// Launch with a saved server but nobody signed in: check the server, then
/// show its profiles (or its setup, or the connect screen if it's gone).
class ReconnectScreen extends StatefulWidget {
  const ReconnectScreen({super.key, required this.address});
  final String address;

  @override
  State<ReconnectScreen> createState() => _ReconnectScreenState();
}

class _ReconnectScreenState extends State<ReconnectScreen> {
  @override
  void initState() {
    super.initState();
    _go();
  }

  Future<void> _go() async {
    Widget next;
    try {
      final api = BeamDiscApi(BeamDiscApi.parseAddress(widget.address), null);
      final info = await api.info();
      next = info.needsSetup
          ? SetupScreen(api: api, address: widget.address, serverName: info.name)
          : SignInScreen(api: api, address: widget.address, serverName: info.name);
    } on Object {
      next = ConnectScreen(initial: SavedServer(widget.address, null));
    }
    if (mounted) Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => next));
  }

  @override
  Widget build(BuildContext context) => const Scaffold(body: Center(child: CircularProgressIndicator()));
}
