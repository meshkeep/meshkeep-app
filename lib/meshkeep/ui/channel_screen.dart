// Meshkeep: the channel, apart from ordinary channels: messages with their
// delivery states, a composer, catch-up, export and leave.

import 'package:flutter/material.dart';

import '../bridge/api/types.dart';
import '../bridge/api/view.dart';
import '../export/export_log.dart';
import 'session.dart';
import 'strings.dart';

/// Hands an export file to the platform share sheet.
typedef ExportShare = Future<void> Function(ExportFile file);

class MeshkeepChannelScreen extends StatefulWidget {
  const MeshkeepChannelScreen({
    super.key,
    required this.session,
    required this.share,
  });

  final MeshkeepSession session;
  final ExportShare share;

  @override
  State<MeshkeepChannelScreen> createState() => _MeshkeepChannelScreenState();
}

class _MeshkeepChannelScreenState extends State<MeshkeepChannelScreen> {
  final _text = TextEditingController();

  MeshkeepSession get s => widget.session;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _send() {
    final t = _text.text.trim();
    if (t.isEmpty) return;
    final refusal = s.send(t);
    if (refusal == null) _text.clear();
  }

  Future<void> _leave() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text(MkText.leaveConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text(MkText.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text(MkText.leave),
          ),
        ],
      ),
    );
    if (ok != true) return;
    if (await s.leave() && mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: s,
      builder: (context, _) {
        final theme = Theme.of(context);
        final checked = s.checkedAtUnix;
        return Scaffold(
          appBar: AppBar(
            title: Text(s.eventName ?? ''),
            actions: [
              PopupMenuButton<String>(
                onSelected: (v) {
                  switch (v) {
                    case 'catchup':
                      s.catchUp();
                    case 'export':
                      widget.share(s.exportFile());
                    case 'leave':
                      _leave();
                  }
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'catchup', child: Text(MkText.catchUp)),
                  PopupMenuItem(value: 'export', child: Text(MkText.exportLog)),
                  PopupMenuItem(value: 'leave', child: Text(MkText.leave)),
                ],
              ),
            ],
          ),
          body: Column(
            children: [
              if (checked != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      MkText.checkedAt(formatLocalHhmm(checked)),
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                ),
              Expanded(
                child: s.items.isEmpty
                    ? const Center(child: Text(MkText.empty))
                    : ListView(
                        padding: const EdgeInsets.all(12),
                        children: [
                          for (final i in s.items) _ItemView(session: s, item: i),
                        ],
                      ),
              ),
              if (s.notice != null)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      s.notice!,
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  ),
                ),
              SafeArea(
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _text,
                          minLines: 1,
                          maxLines: 3,
                          decoration: const InputDecoration(
                            hintText: MkText.messageHint,
                            border: OutlineInputBorder(),
                          ),
                          onSubmitted: (_) => _send(),
                        ),
                      ),
                      IconButton(
                        tooltip: MkText.send,
                        onPressed: _send,
                        icon: const Icon(Icons.send),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// "hh:mm" in the phone's time zone.
String formatLocalHhmm(int unixS) {
  final d = DateTime.fromMillisecondsSinceEpoch(unixS * 1000);
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(d.hour)}:${two(d.minute)}';
}

class _ItemView extends StatelessWidget {
  const _ItemView({required this.session, required this.item});

  final MeshkeepSession session;
  final ViewItem item;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    switch (item.kind) {
      case ViewItemKind.message:
      case ViewItemKind.conflict:
        return _message(context, theme);
      case ViewItemKind.gap:
        return _marker(
          theme,
          item.expired == true ? MkText.expired : MkText.missing,
        );
      case ViewItemKind.unknownMissing:
        return _marker(theme, MkText.missingMany);
      case ViewItemKind.unreadable:
        return _marker(theme, MkText.unreadable);
      case ViewItemKind.earlierOnDepot:
        return _marker(
          theme,
          MkText.earlierOnDepot,
          action: TextButton(
            onPressed: session.catchUp,
            child: const Text(MkText.load),
          ),
        );
    }
  }

  Widget _marker(ThemeData theme, String text, {Widget? action}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      children: [
        Expanded(
          child: Text(
            text,
            style: theme.textTheme.bodySmall?.copyWith(
              fontStyle: FontStyle.italic,
            ),
          ),
        ),
        ?action,
      ],
    ),
  );

  Widget _message(BuildContext context, ThemeData theme) {
    final own = session.isOwn(item);
    final id = item.id;
    final who = own
        ? MkText.you
        : (item.label ?? (id == null ? '' : hexOf(id.senderPrefix)));
    final state = item.state;
    final stateText = state == null ? null : MkText.state(state);
    final held = state?.kind == OutboxStateKind.held && state?.expired != true;
    final conflict = item.kind == ViewItemKind.conflict;
    return Align(
      alignment: own ? Alignment.centerRight : Alignment.centerLeft,
      child: Card(
        margin: const EdgeInsets.symmetric(vertical: 4),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(who, style: theme.textTheme.labelSmall),
              if (conflict)
                Text(MkText.conflict, style: theme.textTheme.labelSmall),
              Text(item.text ?? ''),
              if (stateText != null)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(stateText, style: theme.textTheme.bodySmall),
                    if (held && id != null)
                      TextButton(
                        onPressed: () => session.retry(id),
                        child: const Text(MkText.tryAgain),
                      ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}
