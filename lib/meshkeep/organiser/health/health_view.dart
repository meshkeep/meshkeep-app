// Meshkeep: the event health dashboard, a tab of the plan detail. Each fact
// is under the source it came from, with its age. Ages come from the injected
// clock and refresh on that clock every [healthRefresh], with no widget timer.

import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../engine/clock.dart';
import '../../provision/announcements.dart';
import '../../ui/session.dart';
import '../../ui/strings.dart';
import '../plan.dart';
import '../visit/visit_text.dart';
import 'health_model.dart';
import 'health_text.dart';

class HealthView extends StatefulWidget {
  const HealthView({
    super.key,
    required this.plan,
    required this.source,
    required this.clock,
    this.session,
  });

  final EventPlan plan;

  /// Asked on each refresh; null means no radio is joined to the channel.
  final HealthSource? Function() source;
  final EngineClock clock;

  /// The app's one session. When set, the tab offers joining this plan's
  /// channel while another channel (or none) is joined.
  final MeshkeepSession? session;

  @override
  State<HealthView> createState() => _HealthViewState();
}

class _NoRadio implements HealthSource {
  const _NoRadio();

  @override
  bool get hasRadio => false;

  @override
  int? get listeningSinceMonoMs => null;

  @override
  DepotHeard? heard(Uint8List depot) => null;

  @override
  List<SenderHeard> senders() => const [];

  @override
  Map<String, int> outbox() => const {};
}

class _HealthViewState extends State<HealthView> {
  EngineTimer? _timer;
  bool _joining = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    widget.session?.addListener(_onSession);
    _arm();
  }

  @override
  void didUpdateWidget(HealthView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session != widget.session) {
      oldWidget.session?.removeListener(_onSession);
      widget.session?.addListener(_onSession);
    }
    if (oldWidget.plan.invite != widget.plan.invite) _error = null;
  }

  void _onSession() {
    if (mounted) setState(() {});
  }

  void _arm() {
    _timer = widget.clock.at(
      widget.clock.monoMs + healthRefresh.inMilliseconds,
      () {
        if (!mounted) return;
        setState(() {});
        _arm();
      },
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    widget.session?.removeListener(_onSession);
    super.dispose();
  }

  bool _planJoined(MeshkeepSession s) =>
      s.isJoinedTo(widget.plan.parsed.secret);

  Future<void> _join() async {
    final s = widget.session;
    if (s == null || _joining) return;
    if (s.invite != null && !_planJoined(s)) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text(HealthText.joinConfirmTitle),
          content: const Text(HealthText.joinConfirmBody),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text(HealthText.cancel),
            ),
            TextButton(
              key: const Key('health-join-confirm'),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text(HealthText.join),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    if (_joining) return;
    setState(() {
      _joining = true;
      _error = null;
    });
    String? error;
    try {
      if (s.invite != null && !_planJoined(s)) {
        if (!await s.leave()) error = s.notice ?? MkText.joinFailed;
      }
      if (error == null && !_planJoined(s)) {
        if (!await s.join(widget.plan.invite)) {
          error = s.notice ?? MkText.joinFailed;
        }
      }
    } catch (_) {
      error = MkText.joinFailed;
    }
    if (!mounted) return;
    setState(() {
      _joining = false;
      _error = error;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final r = buildHealth(
      plan: widget.plan,
      source: widget.source() ?? const _NoRadio(),
      monoMs: widget.clock.monoMs,
      unixS: widget.clock.unixS,
    );
    String dash(Object? v) => v == null ? HealthText.unknown : '$v';
    Widget section(String title, Widget body) => Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: theme.textTheme.titleMedium),
          const SizedBox(height: 4),
          body,
        ],
      ),
    );
    Widget table(List<String> cols, List<List<String>> rows) =>
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: DataTable(
            columns: [for (final c in cols) DataColumn(label: Text(c))],
            rows: [
              for (final row in rows)
                DataRow(cells: [for (final c in row) DataCell(Text(c))]),
            ],
          ),
        );

    final flagged = [
      for (final d in r.depots)
        if (d.flags.isNotEmpty) d,
    ];
    final session = widget.session;
    final canJoin =
        session != null && !session.isJoinedTo(widget.plan.parsed.secret);
    return ListView(
      key: const Key('health-view'),
      padding: const EdgeInsets.all(16),
      children: [
        if (!r.hasRadio || canJoin || _error != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!r.hasRadio)
                  Text(
                    HealthText.noRadioNote,
                    key: const Key('health-no-radio'),
                  ),
                if (canJoin) ...[
                  if (!r.hasRadio) const SizedBox(height: 8),
                  FilledButton(
                    key: const Key('health-join'),
                    onPressed: _joining ? null : _join,
                    child: const Text(HealthText.joinAction),
                  ),
                ],
                if (_error != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _error!,
                    key: const Key('health-join-error'),
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ],
              ],
            ),
          ),
        section(
          HealthText.flagsTitle,
          flagged.isEmpty
              ? const Text(HealthText.noFlags)
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final d in flagged)
                      for (final f in HealthFlag.values)
                        if (d.flags.contains(f))
                          Text(
                            '${d.label}: ${HealthText.flag(f)}',
                            key: Key('flag-${d.label}-${f.name}'),
                            style: TextStyle(color: theme.colorScheme.error),
                          ),
                  ],
                ),
        ),
        section(
          HealthText.onAirTitle,
          r.depots.isEmpty
              ? const Text(HealthText.noDepots)
              : table(
                  const [
                    HealthText.depot,
                    HealthText.announced,
                    HealthText.epoch,
                    HealthText.oldest,
                    HealthText.path,
                    HealthText.direct,
                    HealthText.lastReply,
                  ],
                  [
                    for (final d in r.depots)
                      if (!r.hasRadio)
                        [d.label, ...List.filled(6, HealthText.noRadio)]
                      else
                        [
                          d.label,
                          d.announceAge != null
                              ? HealthText.ago(d.announceAge!)
                              : d.listeningFor == null
                              ? HealthText.never
                              : HealthText.neverSince(d.listeningFor!),
                          dash(d.onAir?.epoch),
                          d.onAir?.oldestHeldS == null
                              ? HealthText.unknown
                              : HealthText.span(d.onAir!.oldestHeldS!),
                          d.onAir == null
                              ? HealthText.unknown
                              : d.onAir!.pathKnown
                              ? HealthText.pathKnown
                              : HealthText.pathUnknown,
                          d.onAir == null || d.announceAge == null
                              ? HealthText.unknown
                              : d.onAir!.zeroHop
                              ? HealthText.yes
                              : HealthText.no,
                          d.replyAge == null
                              ? HealthText.unknown
                              : HealthText.ago(d.replyAge!),
                        ],
                  ],
                ),
        ),
        section(
          HealthText.visitTitle,
          r.depots.isEmpty
              ? const Text(HealthText.noDepots)
              : table(
                  const [
                    HealthText.depot,
                    HealthText.visited,
                    HealthText.storeUsed,
                    HealthText.firmware,
                    HealthText.held,
                    HealthText.oldest,
                    HealthText.epoch,
                    HealthText.faults,
                    HealthText.announcements,
                  ],
                  [
                    for (final d in r.depots)
                      [
                        d.label,
                        d.visitAge == null
                            ? HealthText.neverVisited
                            : HealthText.ago(d.visitAge!),
                        d.visit.storeUsed != null &&
                                (d.visit.storeBytes ?? 0) > 0
                            ? HealthText.used(
                                d.visit.storeUsed!,
                                d.visit.storeBytes!,
                              )
                            : HealthText.unknown,
                        dash(d.visit.firmware),
                        dash(d.visit.held),
                        d.visit.oldestHeldS == null
                            ? HealthText.unknown
                            : HealthText.span(d.visit.oldestHeldS!),
                        dash(d.visit.epoch),
                        dash(d.visit.faults),
                        d.visit.announcements.isEmpty
                            ? HealthText.unknown
                            : d.visit.announcements
                                  .take(maxAnnouncements)
                                  .map(VisitText.announcement)
                                  .join('\n'),
                      ],
                  ],
                ),
        ),
        section(
          HealthText.membersTitle,
          !r.hasRadio
              ? const Text(HealthText.noRadio)
              : r.members.isEmpty
              ? const Text(HealthText.noMembers)
              : table(
                  const [HealthText.sender, HealthText.lastMessage],
                  [
                    for (final m in r.members)
                      [m.prefixHex, HealthText.ago(m.age)],
                  ],
                ),
        ),
        section(
          HealthText.outboxTitle,
          !r.hasRadio
              ? const Text(HealthText.noRadio)
              : r.outbox.isEmpty
              ? const Text(HealthText.noMessages)
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final e in r.outbox.entries)
                      Text('${e.key}: ${e.value}'),
                  ],
                ),
        ),
      ],
    );
  }
}
