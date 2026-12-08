import 'package:flutter/material.dart';

import '../api.dart';
import '../settings.dart';
import 'sign_in.dart';

/// First run (or after "Change server"): where the BeamDisc server is.
class ConnectScreen extends StatefulWidget {
  const ConnectScreen({super.key, this.initial});
  final SavedServer? initial;

  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends State<ConnectScreen> {
  late final _address = TextEditingController(text: widget.initial?.address ?? '');
  bool _busy = false;
  String? _error;

  Future<void> _connect() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    BeamDiscApi? api;
    try {
      final uri = BeamDiscApi.parseAddress(_address.text);
      api = BeamDiscApi(uri, null);
      final info = await api.info();
      await SavedServer(_address.text.trim(), null).save();
      if (!mounted) return;
      Navigator.of(context).pushReplacement(MaterialPageRoute(
        builder: (_) => info.needsSetup
            ? SetupScreen(api: api!, address: _address.text.trim(), serverName: info.name)
            : SignInScreen(api: api!, address: _address.text.trim(), serverName: info.name),
      ));
    } on FormatException catch (e) {
      setState(() => _error = e.message);
    } on ApiException catch (e) {
      api?.close();
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return AuthScaffold(
      title: 'BeamDisc',
      subtitle: 'Connect to your disc server',
      children: [
        TextField(
          controller: _address,
          autofocus: true,
          enabled: !_busy,
          keyboardType: TextInputType.url,
          decoration: const InputDecoration(
            labelText: 'Server address',
            hintText: '192.168.1.20 or 192.168.1.20:18080',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (_) => _connect(),
        ),
        if (_error != null) ...[
          const SizedBox(height: 16),
          Text(_error!, style: TextStyle(color: t.colorScheme.error)),
        ],
        const SizedBox(height: 24),
        BusyButton(busy: _busy, label: 'Connect', onPressed: _connect),
      ],
    );
  }
}
