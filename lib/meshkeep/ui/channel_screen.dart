// Meshkeep: the channel, apart from ordinary channels: messages with their
// delivery states, a composer, catch-up, export and leave.

import 'package:flutter/material.dart';

import '../bridge/api/types.dart';
import '../bridge/api/view.dart';
import '../../theme/mesh_theme.dart';
import '../export/export_log.dart';
import 'message_chip.dart';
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
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontSize: 14,
                        height: 20 / 14,
                      ),
                    ),
                  ),
                ),
              if (s.radioStatusText != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      s.radioStatusText!,
                      key: const Key('meshkeep-radio-status'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontSize: 14,
                        height: 20 / 14,
                      ),
                    ),
                  ),
                ),
              if (s.radioLacksHeldChannel)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          MkText.radioMissingChannel,
                          key: const Key('meshkeep-radio-missing'),
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontSize: 14,
                            height: 20 / 14,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: () => s.sendInviteToRadio(),
                        child: const Text(MkText.sendInvite),
                      ),
                    ],
                  ),
                ),
              Expanded(
                child: s.items.isEmpty
                    ? const Center(child: Text(MkText.empty))
                    : ListView(
                        padding: const EdgeInsets.all(12),
                        children: [
                          for (final i in s.items)
                            _ItemView(session: s, item: i),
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
                      style: TextStyle(
                        color: theme.colorScheme.error,
                        fontSize: 14,
                      ),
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
                      const SizedBox(width: 8),
                      IconButton.filled(
                        tooltip: MkText.send,
                        onPressed: _send,
                        style: IconButton.styleFrom(
                          foregroundColor: theme.colorScheme.onPrimary,
                          minimumSize: const Size(56, 56),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(MeshRadii.md),
                          ),
                        ),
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
              fontSize: 14,
              height: 20 / 14,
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
    final stateText = state == null ? null : session.stateTextFor(item);
    final held = state?.kind == OutboxStateKind.held && state?.expired != true;
    final sendAgain = session.canSendAgain(item);
    final noDepot =
        own &&
        state != null &&
        !state.expired &&
        state.kind != OutboxStateKind.stored &&
        state.kind != OutboxStateKind.retired &&
        state.kind != OutboxStateKind.discarded &&
        (session.invite?.depots.isEmpty ?? false);
    final discardable =
        own &&
        !sendAgain &&
        !session.isPendingSend(item) &&
        state != null &&
        state.kind != OutboxStateKind.stored &&
        state.kind != OutboxStateKind.retired &&
        state.kind != OutboxStateKind.discarded;
    final conflict = item.kind == ViewItemKind.conflict;
    final scheme = theme.colorScheme;
    final mine = MeshBubbleTheme.of(context);
    const round = Radius.circular(18);
    const tight = Radius.circular(4);
    final fill = own ? mine.me : scheme.surfaceContainerHigh;
    final ink = own ? mine.meInk : scheme.onSurface;
    return Align(
      alignment: own ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.sizeOf(context).width * 0.86,
        ),
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
        decoration: BoxDecoration(
          color: fill,
          border: Border.all(
            color: own ? mine.meBorder : scheme.outlineVariant,
          ),
          borderRadius: BorderRadius.only(
            topLeft: round,
            topRight: round,
            bottomLeft: own ? round : tight,
            bottomRight: own ? tight : round,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              who,
              style: theme.textTheme.labelLarge?.copyWith(
                color: ink,
                fontSize: 15,
                height: 20 / 15,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (conflict)
              Text(
                MkText.conflict,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: ink,
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                ),
              ),
            Text(
              item.text ?? '',
              style: theme.textTheme.bodyLarge?.copyWith(
                color: ink,
                fontSize: 18,
                height: 26 / 18,
              ),
            ),
            if (state != null && stateText != null) ...[
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    MeshkeepStateChip(state: state, label: stateText),
                    if (sendAgain)
                      Padding(
                        padding: const EdgeInsets.only(left: 8),
                        child: OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: ink,
                            side: BorderSide(color: ink),
                            minimumSize: const Size(64, 56),
                          ),
                          onPressed: () => _confirmSendAgain(context, item),
                          child: const Text(MkText.sendAgain),
                        ),
                      )
                    else if (held && id != null)
                      Padding(
                        padding: const EdgeInsets.only(left: 8),
                        child: OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: ink,
                            side: BorderSide(color: ink),
                            minimumSize: const Size(64, 56),
                          ),
                          onPressed: () => session.retry(id),
                          child: const Text(MkText.tryAgain),
                        ),
                      ),
                    if (discardable && id != null)
                      Padding(
                        padding: const EdgeInsets.only(left: 8),
                        child: TextButton(
                          style: TextButton.styleFrom(
                            foregroundColor: ink,
                            minimumSize: const Size(64, 56),
                          ),
                          onPressed: () => _confirmDiscard(context, id),
                          child: const Text(MkText.discard),
                        ),
                      ),
                  ],
                ),
              ),
              if (noDepot)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    MkText.noDepotInInvite,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: ink,
                      fontSize: 14,
                      height: 20 / 14,
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _confirmDiscard(BuildContext context, MessageId id) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text(MkText.discardConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text(MkText.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text(MkText.discard),
          ),
        ],
      ),
    );
    if (ok == true) session.discard(id);
  }

  Future<void> _confirmSendAgain(BuildContext context, ViewItem item) async {
    final warning = session.sendAgainWarning(item) ?? '';
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text(MkText.sendAgain),
        content: Text(warning),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text(MkText.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text(MkText.sendAgain),
          ),
        ],
      ),
    );
    if (ok == true) session.sendAgain(item);
  }
}
