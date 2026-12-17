// Meshkeep: the console passphrase screen, and the gate that shows it until
// the vault is open. Set once on first use, entered once per tab.

import 'package:flutter/material.dart';

import 'vault.dart';

abstract final class VaultScreenText {
  static const String title = 'Console passphrase';
  static const String passphrase = 'Passphrase';
  static const String repeat = 'Repeat passphrase';
  static const String hint = '8 to 128 bytes. It cannot be recovered.';
  static const String set = 'Set passphrase';
  static const String unlock = 'Unlock';
  static const String forgot = 'Forgot passphrase';
  static const String forgotTitle = 'Clear this browser?';
  static const String clear = 'Clear';
  static const String cancel = 'Cancel';
  static const String lock = 'Lock';
}

/// Shows [child] while [vault] is open and the passphrase screen otherwise.
class VaultGate extends StatelessWidget {
  const VaultGate({super.key, required this.vault, required this.child});

  final Vault vault;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: vault,
      builder: (context, _) {
        if (vault.unlocked) return child;
        // Its own navigator: the app's has been taken out of the tree.
        return Navigator(
          onGenerateRoute: (_) => MaterialPageRoute<void>(
            builder: (_) => VaultScreen(vault: vault),
          ),
        );
      },
    );
  }
}

class VaultScreen extends StatefulWidget {
  const VaultScreen({super.key, required this.vault});

  final Vault vault;

  @override
  State<VaultScreen> createState() => _VaultScreenState();
}

class _VaultScreenState extends State<VaultScreen> {
  final _pass = TextEditingController();
  final _again = TextEditingController();
  bool? _isSet;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    widget.vault.isSet.then((v) {
      if (mounted) setState(() => _isSet = v);
    });
  }

  @override
  void dispose() {
    _pass.dispose();
    _again.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final setting = _isSet == false;
    if (setting && _pass.text != _again.text) {
      setState(() => _error = VaultText.mismatch);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (setting) {
        await widget.vault.setUp(_pass.text);
      } else {
        await widget.vault.unlock(_pass.text);
      }
    } on VaultException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _forgot() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text(VaultScreenText.forgotTitle),
        content: const Text(VaultText.forgotBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text(VaultScreenText.cancel),
          ),
          TextButton(
            key: const Key('vault-forgot-confirm'),
            onPressed: () => Navigator.pop(c, true),
            child: const Text(VaultScreenText.clear),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await widget.vault.forgot();
    if (!mounted) return;
    _pass.clear();
    _again.clear();
    setState(() {
      _isSet = false;
      _error = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final isSet = _isSet;
    return Scaffold(
      appBar: AppBar(title: const Text(VaultScreenText.title)),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: isSet == null
              ? const SizedBox.shrink()
              : ListView(
                  padding: const EdgeInsets.all(24),
                  shrinkWrap: true,
                  children: [
                    TextField(
                      key: const Key('vault-pass'),
                      controller: _pass,
                      obscureText: true,
                      autofocus: true,
                      decoration: const InputDecoration(
                        labelText: VaultScreenText.passphrase,
                      ),
                      onSubmitted: (_) => isSet ? _submit() : null,
                    ),
                    if (!isSet) ...[
                      TextField(
                        key: const Key('vault-again'),
                        controller: _again,
                        obscureText: true,
                        decoration: const InputDecoration(
                          labelText: VaultScreenText.repeat,
                          helperText: VaultScreenText.hint,
                        ),
                        onSubmitted: (_) => _submit(),
                      ),
                    ],
                    if (_error != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: Text(
                          _error!,
                          key: const Key('vault-error'),
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
                    const SizedBox(height: 20),
                    FilledButton(
                      key: const Key('vault-submit'),
                      onPressed: _busy ? null : _submit,
                      child: Text(
                        isSet ? VaultScreenText.unlock : VaultScreenText.set,
                      ),
                    ),
                    if (isSet)
                      TextButton(
                        key: const Key('vault-forgot'),
                        onPressed: _busy ? null : _forgot,
                        child: const Text(VaultScreenText.forgot),
                      ),
                  ],
                ),
        ),
      ),
    );
  }
}
