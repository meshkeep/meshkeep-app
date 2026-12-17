// Meshkeep: show an invite as a QR code and share its text. The invite is a
// password: the text is hidden until asked for, is never copied to the
// clipboard by the app, and goes only to the platform share sheet. It is
// never offered over MeshCore.

import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../bridge/api/invite.dart';
import 'invite_preview.dart';
import 'invite_qr.dart';
import 'invite_text.dart';

/// Hands [text] to the platform share sheet.
typedef InviteShare = Future<void> Function(String text, String subject);

Future<void> shareInviteText(String text, String subject) =>
    SharePlus.instance.share(ShareParams(text: text, subject: subject));

/// The invite's details, QR code, password warning and share button, for a
/// screen or a pane.
class InviteShareView extends StatefulWidget {
  const InviteShareView({
    super.key,
    required this.invite,
    required this.text,
    this.share = shareInviteText,
    this.embedded = false,
  });

  /// Laid out as a column inside another scrolling view, with no padding.
  final bool embedded;

  final Invite invite;

  /// The invite's `MESHKEEP:` text, from `buildInvite`.
  final String text;
  final InviteShare share;

  @override
  State<InviteShareView> createState() => _InviteShareViewState();
}

class _InviteShareViewState extends State<InviteShareView> {
  bool _showText = false;

  @override
  Widget build(BuildContext context) {
    final i = widget.invite;
    final theme = Theme.of(context);
    final window =
        '${formatUtc(i.validFrom)} to ${formatUtc(i.validUntil)} UTC';
    final children = [
      Text(i.eventName, style: theme.textTheme.titleLarge),
      const SizedBox(height: 4),
      Text(InviteText.window(window)),
      Text(InviteText.version(i.version)),
      const SizedBox(height: 16),
      Center(child: InviteQr(text: widget.text)),
      const SizedBox(height: 16),
      Row(
        children: [
          Icon(Icons.lock_outline, size: 18, color: theme.colorScheme.error),
          const SizedBox(width: 8),
          const Expanded(child: Text(InviteText.passwordWarning)),
        ],
      ),
      const SizedBox(height: 12),
      Row(
        children: [
          FilledButton.icon(
            onPressed: () => widget.share(widget.text, i.eventName),
            icon: const Icon(Icons.share),
            label: const Text(InviteText.share),
          ),
          const SizedBox(width: 8),
          TextButton(
            onPressed: () => setState(() => _showText = !_showText),
            child: Text(_showText ? InviteText.hideText : InviteText.showText),
          ),
        ],
      ),
      if (_showText) ...[
        const SizedBox(height: 8),
        Text(widget.text, style: const TextStyle(fontFamily: 'monospace')),
      ],
    ];
    if (widget.embedded) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: children,
      );
    }
    return ListView(padding: const EdgeInsets.all(16), children: children);
  }
}

/// [InviteShareView] as a screen.
class InviteShareScreen extends StatelessWidget {
  const InviteShareScreen({
    super.key,
    required this.invite,
    required this.text,
    this.share = shareInviteText,
  });

  final Invite invite;
  final String text;
  final InviteShare share;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text(InviteText.shareTitle)),
      body: InviteShareView(invite: invite, text: text, share: share),
    );
  }
}
