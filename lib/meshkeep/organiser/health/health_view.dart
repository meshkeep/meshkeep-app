// Meshkeep: the event health dashboard, a tab of the plan detail. Each fact
// is under the source it came from, with its age. Ages come from the injected
// clock and refresh on that clock every [healthRefresh], with no widget timer.

import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../engine/clock.dart';
import '../plan.dart';
import 'health_model.dart';
import 'health_text.dart';

class HealthView extends StatefulWidget {
  const HealthView({
    super.key,
    required this.plan,
    required this.source,
    required this.clock,
  });

  final EventPlan plan;

  /// Asked on each refresh; null means no radio is joined to the channel.
  final HealthSource? Function() source;
  final EngineClock clock;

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

  @override
  void initState() {
    super.initState();
    _arm();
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
    super.dispose();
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
    return ListView(
      key: const Key('health-view'),
      padding: const EdgeInsets.all(16),
      children: [
        if (!r.hasRadio)
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Text(
              HealthText.noRadioNote,
              key: const Key('health-no-radio'),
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
                    HealthText.held,
                    HealthText.faults,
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
                        dash(d.visit.held),
                        dash(d.visit.faults),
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
