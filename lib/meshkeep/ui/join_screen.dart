// Meshkeep: join a channel from a pasted or scanned invite.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../invite/invite_preview.dart';
import 'session.dart';
import 'strings.dart';

/// Opens a scanner and returns the text it read, or null.
typedef InviteScanner = Future<String?> Function(BuildContext context);

class MeshkeepJoinScreen extends StatefulWidget {
  const MeshkeepJoinScreen({
    super.key,
    required this.session,
    this.scanner,
    this.initialInvite,
  });

  final MeshkeepSession session;

  /// Null hides the scan button.
  final InviteScanner? scanner;

  /// Invite text to start with, for a code read elsewhere.
  final String? initialInvite;

  @override
  State<MeshkeepJoinScreen> createState() => _MeshkeepJoinScreenState();
}

class _MeshkeepJoinScreenState extends State<MeshkeepJoinScreen> {
  late final _controller = TextEditingController(text: widget.initialInvite);
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  InvitePreview? get _preview => widget.session.preview(_controller.text);

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (data?.text == null || !mounted) return;
    setState(() {
      _controller.text = data!.text!.trim();
      _error = null;
    });
  }

  Future<void> _scan() async {
    final text = await widget.scanner!(context);
    if (text == null || !mounted) return;
    setState(() {
      _controller.text = text.trim();
      _error = null;
    });
  }

  Future<void> _join() async {
    setState(() => _busy = true);
    var ok = false;
    String? error;
    try {
      ok = await widget.session.join(_controller.text);
      error = widget.session.notice;
    } catch (_) {
      error = MkText.joinFailed;
    }
    if (!mounted) return;
    if (ok) {
      Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _busy = false;
      _error = error;
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = _preview;
    final text = _controller.text.trim();
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text(MkText.joinTitle)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _controller,
            minLines: 2,
            maxLines: 5,
            autocorrect: false,
            enableSuggestions: false,
            decoration: const InputDecoration(
              labelText: MkText.inviteLabel,
              hintText: MkText.inviteHint,
              border: OutlineInputBorder(),
            ),
            onChanged: (_) => setState(() => _error = null),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              TextButton.icon(
                onPressed: _paste,
                icon: const Icon(Icons.content_paste),
                label: const Text(MkText.paste),
              ),
              if (widget.scanner != null)
                TextButton.icon(
                  onPressed: _scan,
                  icon: const Icon(Icons.qr_code_scanner),
                  label: const Text(MkText.scan),
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (p != null) ...[
            Text(p.eventName, style: theme.textTheme.titleLarge),
            const SizedBox(height: 4),
            Text(MkText.valid(p.window)),
          ] else if (text.isNotEmpty)
            Text(
              MkText.notAnInvite,
              style: TextStyle(color: theme.colorScheme.error),
            ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
          ],
          const SizedBox(height: 16),
          FilledButton(
            onPressed: p == null || _busy ? null : _join,
            child: const Text(MkText.join),
          ),
        ],
      ),
    );
  }
}
