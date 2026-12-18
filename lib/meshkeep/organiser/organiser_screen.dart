// Meshkeep: the Organiser section. A list of events and, for the picked
// event, its plan: invite, depots and actions. Two panes from 900 dp wide;
// one pane at a time below that.

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../bridge/api/invite.dart';
import '../bridge/api/rng.dart';
import '../engine/clock.dart';
import '../invite/invite_form.dart';
import '../invite/invite_preview.dart';
import '../invite/invite_share.dart';
import '../invite/invite_text.dart';
import '../ui/scan_screen.dart';
import '../ui/session.dart';
import '../ui/strings.dart';
import '../vault/vault_screen.dart' show VaultScreenText;
import 'depot_screen.dart';
import 'health/health_model.dart' show HealthSource;
import 'health/health_text.dart';
import 'health/health_view.dart';
import 'organiser_controller.dart';
import 'organiser_text.dart';
import 'plan.dart';
import 'plan_file.dart' show PlanFileText;
import 'plan_file_io.dart';
import 'plan_file_ui.dart';
import 'plan_ops.dart' show addsOnlyDepot, pinnedInvite;
import 'visit/area_path_editor.dart' show RepeaterChoice;
import 'visit/visit_panel.dart';
import 'visit/visit_text.dart';

const double twoPaneWidth = 900;

/// Tells the console a provisioning visit added the channel to a depot.
typedef ProvisionReport =
    Future<void> Function(
      Uint8List? depotId,
      Invite invite,
      Map<String, Object?> visit,
    );

/// Opens depot provisioning for the depot at [index] of [plan]. Reports each
/// channel added through [report].
typedef OpenProvision =
    Future<void> Function(
      BuildContext context,
      EventPlan plan,
      int index,
      ProvisionReport report,
    );

/// What the screens need besides the controller; tests replace each.
class OrganiserEnv {
  const OrganiserEnv({
    required this.clock,
    required this.rng,
    required this.openProvision,
    this.share = shareInviteText,
    this.offsetAt = systemOffsetAt,
    this.pickTime = pickLocalDateTime,
    this.healthSource,
    this.session,
    this.planFiles = const PlanFileIo(),
    this.repeaters,
    this.onLock,
    this.openLink = openExternalLink,
    this.scanner = scanInvite,
  });

  final EngineClock clock;
  final MkRng rng;
  final OpenProvision openProvision;
  final InviteShare share;
  final Duration Function(int unixS) offsetAt;
  final InviteTimePicker pickTime;

  /// The member core's view of a plan's channel for the Health tab. Null, or
  /// a null result, means no radio is joined to the channel.
  final HealthSource? Function(EventPlan plan)? healthSource;

  /// The app's one session, for the Health tab's Join this channel action.
  final MeshkeepSession? session;
  final PlanFileIo planFiles;

  /// Repeaters the connected radio knows a path to, for the area path
  /// editor. Null: none.
  final List<RepeaterChoice> Function()? repeaters;

  /// Web build: forgets the console passphrase key. Null elsewhere.
  final VoidCallback? onLock;

  /// Opens the depot guide and the firmware releases.
  final OpenLink openLink;

  /// Opens the scanner for an updated invite. Null hides Scan.
  final Future<String?> Function(BuildContext)? scanner;
}

class OrganiserScreen extends StatefulWidget {
  const OrganiserScreen({super.key, required this.controller, required this.env});

  final OrganiserController controller;
  final OrganiserEnv env;

  @override
  State<OrganiserScreen> createState() => _OrganiserScreenState();
}

class _OrganiserScreenState extends State<OrganiserScreen> {
  String? _selected;
  bool _loadFailed = false;
  final ValueNotifier<bool> _planFileBusy = ValueNotifier<bool>(false);

  OrganiserController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    if (!c.loaded) {
      c.load().catchError((Object _) {
        if (mounted) setState(() => _loadFailed = true);
      });
    }
  }

  @override
  void dispose() {
    _planFileBusy.dispose();
    super.dispose();
  }

  Route<void> _detailRoute(String id) => MaterialPageRoute<void>(
    builder: (_) => _DetailScreen(
      controller: c,
      env: widget.env,
      planId: id,
      onSwitch: _switchTo,
      busy: _planFileBusy,
      onExportFile: _exportFile,
    ),
  );

  void _switchTo(BuildContext context, String id) {
    if (MediaQuery.sizeOf(context).width >= twoPaneWidth) {
      setState(() => _selected = id);
    } else {
      Navigator.of(context).pushReplacement(_detailRoute(id));
    }
  }

  Future<void> _create() async {
    final id = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => _CreateScreen(controller: c, env: widget.env),
      ),
    );
    if (id != null && mounted) _open(id);
  }

  Future<void> _paste() async {
    final id = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => _PasteScreen(controller: c)),
    );
    if (id != null && mounted) _open(id);
  }

  void _setPlanFileBusy(bool busy) {
    if (mounted) _planFileBusy.value = busy;
  }

  Future<void> _importFile() async {
    if (_planFileBusy.value) return;
    final id = await importPlanFile(
      context,
      c,
      widget.env.planFiles,
      onBusy: _setPlanFileBusy,
    );
    if (id != null && mounted) _open(id);
  }

  Future<void> _exportFile(BuildContext context, EventPlan plan) async {
    if (_planFileBusy.value) return;
    await exportPlanFile(
      context,
      plan,
      widget.env.planFiles,
      onBusy: _setPlanFileBusy,
    );
  }

  void _open(String id) {
    if (MediaQuery.sizeOf(context).width >= twoPaneWidth) {
      setState(() => _selected = id);
    } else {
      Navigator.of(context).push(_detailRoute(id));
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final wide = MediaQuery.sizeOf(context).width >= twoPaneWidth;
        final list = _EventList(
          plans: c.plans,
          loaded: c.loaded,
          failed: _loadFailed && !c.loaded,
          selected: wide ? _selected : null,
          onTap: (id) {
            if (wide) {
              setState(() => _selected = id);
            } else {
              Navigator.of(context).push(_detailRoute(id));
            }
          },
        );
        final sel = c.byId(_selected);
        return Scaffold(
          appBar: AppBar(
            title: const Text(OrgText.title),
            actions: [
              IconButton(
                key: const Key('org-add-invite'),
                tooltip: OrgText.addInvite,
                icon: const Icon(Icons.input),
                onPressed: _paste,
              ),
              ValueListenableBuilder<bool>(
                valueListenable: _planFileBusy,
                builder: (context, busy, _) => IconButton(
                  key: const Key('org-import-file'),
                  tooltip: PlanFileText.importFile,
                  icon: busy
                      ? const SizedBox(
                          key: Key('org-import-busy'),
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.file_open),
                  onPressed: busy ? null : _importFile,
                ),
              ),
              if (widget.env.onLock != null)
                IconButton(
                  key: const Key('org-lock'),
                  tooltip: VaultScreenText.lock,
                  icon: const Icon(Icons.lock_outline),
                  onPressed: widget.env.onLock,
                ),
            ],
          ),
          floatingActionButton: FloatingActionButton.extended(
            key: const Key('org-new'),
            onPressed: _create,
            icon: const Icon(Icons.add),
            label: const Text(OrgText.newEvent),
          ),
          body: wide
              ? Row(
                  children: [
                    SizedBox(width: 360, child: list),
                    const VerticalDivider(width: 1),
                    Expanded(
                      child: sel == null
                          ? const Center(child: Text(OrgText.pickEvent))
                          : EventDetailView(
                              key: ValueKey(sel.planId),
                              controller: c,
                              env: widget.env,
                              planId: sel.planId,
                              onSwitch: _switchTo,
                              busy: _planFileBusy,
                              onExportFile: _exportFile,
                            ),
                    ),
                  ],
                )
              : list,
        );
      },
    );
  }
}

class _EventList extends StatelessWidget {
  const _EventList({
    required this.plans,
    required this.loaded,
    required this.failed,
    required this.selected,
    required this.onTap,
  });

  final List<EventPlan> plans;
  final bool loaded;
  final bool failed;
  final String? selected;
  final void Function(String id) onTap;

  @override
  Widget build(BuildContext context) {
    if (failed || (loaded && plans.isEmpty)) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            failed ? OrgText.loadFailed : OrgText.noEvents,
            key: failed ? const Key('org-load-failed') : null,
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.only(bottom: 88),
      children: [
        for (final p in plans)
          _EventTile(plan: p, selected: p.planId == selected, onTap: onTap),
      ],
    );
  }
}

class _EventTile extends StatelessWidget {
  const _EventTile({
    required this.plan,
    required this.selected,
    required this.onTap,
  });

  final EventPlan plan;
  final bool selected;
  final void Function(String id) onTap;

  @override
  Widget build(BuildContext context) {
    final i = plan.parsed;
    return ListTile(
      key: ValueKey('event-${plan.planId}'),
      selected: selected,
      title: Text(i.eventName, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        plan.replaced
            ? OrgText.replaced
            : '${formatUtc(i.validFrom)} UTC, ${OrgText.version(i.version)}',
      ),
      trailing: plan.replaced ? const Icon(Icons.lock_outline) : null,
      onTap: () => onTap(plan.planId),
    );
  }
}

/// The detail as a screen, for phone width.
class _DetailScreen extends StatelessWidget {
  const _DetailScreen({
    required this.controller,
    required this.env,
    required this.planId,
    required this.onSwitch,
    required this.busy,
    required this.onExportFile,
  });

  final OrganiserController controller;
  final OrganiserEnv env;
  final String planId;
  final void Function(BuildContext, String) onSwitch;
  final ValueListenable<bool> busy;
  final Future<void> Function(BuildContext, EventPlan) onExportFile;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final p = controller.byId(planId);
        return Scaffold(
          appBar: AppBar(title: Text(p?.eventName ?? OrgText.title)),
          body: p == null
              ? const SizedBox.shrink()
              : EventDetailView(
                  controller: controller,
                  env: env,
                  planId: planId,
                  onSwitch: onSwitch,
                  busy: busy,
                  onExportFile: onExportFile,
                ),
        );
      },
    );
  }
}

/// One event's plan and its actions.
class EventDetailView extends StatelessWidget {
  const EventDetailView({
    super.key,
    required this.controller,
    required this.env,
    required this.planId,
    required this.onSwitch,
    required this.busy,
    required this.onExportFile,
  });

  final OrganiserController controller;
  final OrganiserEnv env;
  final String planId;

  /// Shows another plan in place of this one (after a new secret).
  final void Function(BuildContext context, String planId) onSwitch;
  final ValueListenable<bool> busy;
  final Future<void> Function(BuildContext, EventPlan) onExportFile;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final plan = controller.byId(planId);
        if (plan == null) return const SizedBox.shrink();
        return DefaultTabController(
          length: 2,
          child: Column(
            children: [
              const TabBar(
                tabs: [
                  Tab(text: HealthText.plan),
                  Tab(text: HealthText.tab, key: Key('org-tab-health')),
                ],
              ),
              Expanded(
                child: TabBarView(
                  children: [
                    _body(context, plan),
                    HealthView(
                      plan: plan,
                      source: () => env.healthSource?.call(plan),
                      clock: env.clock,
                      session: env.session,
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _body(BuildContext context, EventPlan plan) {
    final theme = Theme.of(context);
    final inv = plan.parsed;
    final active = [
      for (var i = 0; i < plan.depots.length; i++)
        if (plan.depots[i].state != DepotState.retired) i,
    ];
    final retired = [
      for (var i = 0; i < plan.depots.length; i++)
        if (plan.depots[i].state == DepotState.retired) i,
    ];
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(inv.eventName, style: theme.textTheme.titleLarge),
        const SizedBox(height: 4),
        Text(
          OrgText.window(
            '${formatUtc(inv.validFrom)} to ${formatUtc(inv.validUntil)}',
          ),
        ),
        Text(OrgText.version(inv.version)),
        const SizedBox(height: 12),
        if (plan.replaced) ...[
          Text(
            OrgText.replaced,
            key: const Key('org-replaced'),
            style: TextStyle(color: theme.colorScheme.error),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: [
              if (plan.replacedBy != null &&
                  controller.byId(plan.replacedBy) != null)
                TextButton(
                  key: const Key('org-open-new'),
                  onPressed: () => onSwitch(context, plan.replacedBy!),
                  child: const Text(OrgText.replacedBy),
                ),
              TextButton(
                key: const Key('org-delete'),
                onPressed: () => _deletePlan(context, plan),
                child: const Text(OrgText.delete),
              ),
            ],
          ),
        ] else
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                key: const Key('org-share'),
                onPressed: () => _share(context, plan),
                icon: const Icon(Icons.qr_code_2),
                label: const Text(OrgText.share),
              ),
              OutlinedButton.icon(
                key: const Key('org-reissue'),
                onPressed: () => _reissue(context, plan),
                icon: const Icon(Icons.edit_outlined),
                label: const Text(OrgText.reissue),
              ),
              ValueListenableBuilder<bool>(
                valueListenable: busy,
                builder: (context, working, _) => OutlinedButton(
                  key: const Key('org-export-file'),
                  onPressed: working
                      ? null
                      : () => onExportFile(context, plan),
                  child: working
                      ? const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox(
                              key: Key('org-export-busy'),
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            SizedBox(width: 8),
                            Text(PlanFileText.exportFile),
                          ],
                        )
                      : const Text(PlanFileText.exportFile),
                ),
              ),
            ],
          ),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: Text(OrgText.depots, style: theme.textTheme.titleMedium),
            ),
            if (!plan.replaced)
              TextButton.icon(
                key: const Key('org-add-depot'),
                onPressed: () => _editDepot(context, plan, null),
                icon: const Icon(Icons.add),
                label: const Text(OrgText.addDepot),
              ),
          ],
        ),
        if (active.isEmpty) const Text(OrgText.noDepots),
        for (final i in active)
          _DepotCard(
            key: ValueKey('depot-card-$i'),
            depot: plan.depots[i],
            readOnly: plan.replaced,
            onEdit: () => _editDepot(context, plan, i),
            onProvision: () => env.openProvision(
              context,
              plan,
              i,
              (id, invite, visit) =>
                  controller.provisioned(plan.planId, i, id, invite, visit),
            ),
            onRetire: () => _retire(context, plan, i),
            onRemove: () => _remove(context, plan, i),
          ),
        if (retired.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text(OrgText.retiredTitle, style: theme.textTheme.titleMedium),
          for (final i in retired)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(plan.depots[i].label),
              subtitle: Text(
                plan.depots[i].lastVisit?['removed'] == true
                    ? '${plan.depots[i].idHex}. ${VisitText.removed}'
                    : plan.depots[i].idHex,
              ),
            ),
        ],
      ],
    );
  }

  Future<bool> _ask(
    BuildContext context,
    String title,
    String body,
    String action,
  ) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text(OrgText.cancel),
          ),
          TextButton(
            key: const Key('org-confirm'),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(action),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  Future<void> _retire(BuildContext context, EventPlan plan, int i) async {
    final d = plan.depots[i];
    if (await _ask(
      context,
      OrgText.retireTitle(d.label),
      OrgText.retireBody,
      OrgText.retire,
    )) {
      await controller.retire(plan, i);
    }
  }

  Future<void> _remove(BuildContext context, EventPlan plan, int i) async {
    final d = plan.depots[i];
    if (await _ask(
      context,
      OrgText.removeTitle(d.label),
      OrgText.removeBody,
      OrgText.remove,
    )) {
      await controller.removePlanned(plan, i);
    }
  }

  Future<void> _deletePlan(BuildContext context, EventPlan plan) async {
    if (await _ask(
      context,
      OrgText.delete,
      plan.depots.any((d) => d.id != null) || plan.retired.isNotEmpty
          ? OrgText.deleteBodyDepots
          : OrgText.deleteBody,
      OrgText.delete,
    )) {
      await controller.deleteReplaced(plan);
      // One pane: leave the detail screen. Two panes: the pane empties.
      if (context.mounted && MediaQuery.sizeOf(context).width < twoPaneWidth) {
        Navigator.of(context).maybePop();
      }
    }
  }

  void _share(BuildContext context, EventPlan plan) {
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => InviteShareScreen(
          invite: plan.parsed,
          text: plan.invite,
          share: env.share,
        ),
      ),
    );
  }

  Future<void> _reissue(BuildContext context, EventPlan plan) async {
    final id = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => _ReissueScreen(controller: controller, env: env, plan: plan),
      ),
    );
    if (id != null && id != plan.planId && context.mounted) {
      onSwitch(context, id);
    }
  }

  Future<void> _editDepot(BuildContext context, EventPlan plan, int? i) async {
    final r = await Navigator.of(context).push<Object>(
      MaterialPageRoute(
        builder: (_) => DepotScreen(
          existing: i == null ? null : plan.depots[i],
          choices: env.repeaters?.call() ?? const [],
          openLink: env.openLink,
        ),
      ),
    );
    if (r is DepotPaste) {
      if (!context.mounted) return;
      // An invite mkhost updated with its depot: the same event takes it in.
      final id = await Navigator.of(context).push<String>(
        MaterialPageRoute(builder: (_) => _PasteScreen(controller: controller)),
      );
      if (id != null && id != plan.planId && context.mounted) {
        onSwitch(context, id);
      }
      return;
    }
    if (r is! DepotEdit) return;
    if (i == null) {
      await controller.addDepot(plan, r.label, r.paths, r.notes);
    } else {
      await controller.edit(
        plan,
        i,
        label: r.label,
        paths: r.paths,
        notes: r.notes,
      );
    }
  }
}

class _DepotCard extends StatelessWidget {
  const _DepotCard({
    super.key,
    required this.depot,
    required this.readOnly,
    required this.onEdit,
    required this.onProvision,
    required this.onRetire,
    required this.onRemove,
  });

  final PlannedDepot depot;
  final bool readOnly;
  final VoidCallback onEdit;
  final VoidCallback onProvision;
  final VoidCallback onRetire;
  final VoidCallback onRemove;

  String get _state {
    switch (depot.state) {
      case DepotState.planned:
        return OrgText.planned;
      case DepotState.provisioned:
        return OrgText.provisioned;
      case DepotState.retired:
        return OrgText.retiredState;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final at = depot.lastVisit?['at'];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    depot.label,
                    style: theme.textTheme.titleSmall,
                  ),
                ),
                Text(_state, key: const Key('depot-state')),
              ],
            ),
            Text(depot.id == null ? OrgText.noId : depot.idHex),
            Text(OrgText.pathsCount(depot.areaPaths.length)),
            Text(
              at is int
                  ? OrgText.lastVisit(formatUtc(at))
                  : OrgText.notVisited,
            ),
            if (depot.visitDue)
              Text(
                OrgText.visitDue,
                style: TextStyle(color: theme.colorScheme.error),
              )
            else if (depot.lastVisit?['pathsMatch'] == false)
              Text(
                VisitText.pathsDiffer,
                key: const Key('depot-paths-differ'),
                style: TextStyle(color: theme.colorScheme.error),
              ),
            if (depot.notes.isNotEmpty) Text(depot.notes),
            if (depot.lastVisit != null)
              ExpansionTile(
                key: const Key('depot-visit-tile'),
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(bottom: 8),
                dense: true,
                title: Text(VisitText.title, style: theme.textTheme.bodyMedium),
                expandedAlignment: Alignment.centerLeft,
                children: [VisitPanel(visit: depot.lastVisit!)],
              ),
            // A replaced plan is read-only, but its depots still hold the
            // old channel: they can be visited to remove it.
            if (readOnly &&
                depot.state == DepotState.provisioned &&
                depot.id != null)
              TextButton(
                key: const Key('depot-visit-old'),
                onPressed: onProvision,
                child: const Text(VisitText.visit),
              ),
            if (!readOnly)
              Wrap(
                spacing: 8,
                children: [
                  TextButton(
                    key: const Key('depot-provision'),
                    onPressed: onProvision,
                    child: Text(
                      depot.state == DepotState.provisioned
                          ? VisitText.visit
                          : OrgText.provision,
                    ),
                  ),
                  TextButton(
                    key: const Key('depot-edit'),
                    onPressed: onEdit,
                    child: const Text(OrgText.editDepot),
                  ),
                  if (depot.state == DepotState.provisioned)
                    TextButton(
                      key: const Key('depot-retire'),
                      onPressed: onRetire,
                      child: const Text(OrgText.retire),
                    ),
                  if (depot.state == DepotState.planned)
                    TextButton(
                      key: const Key('depot-remove'),
                      onPressed: onRemove,
                      child: const Text(OrgText.remove),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class _CreateScreen extends StatelessWidget {
  const _CreateScreen({required this.controller, required this.env});

  final OrganiserController controller;
  final OrganiserEnv env;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text(InviteText.createTitle)),
      body: InviteForm(
        clock: env.clock,
        rng: env.rng,
        offsetAt: env.offsetAt,
        pickTime: env.pickTime,
        onIssued: (invite, _) async {
          final id = await controller.create(invite);
          if (context.mounted) Navigator.of(context).pop(id);
        },
      ),
    );
  }
}

class _ReissueScreen extends StatefulWidget {
  const _ReissueScreen({
    required this.controller,
    required this.env,
    required this.plan,
  });

  final OrganiserController controller;
  final OrganiserEnv env;
  final EventPlan plan;

  @override
  State<_ReissueScreen> createState() => _ReissueScreenState();
}

class _ReissueScreenState extends State<_ReissueScreen> {
  bool _busy = false;
  String? _error;

  Future<void> _paste() async {
    if (_busy) return;
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted) return;
    final text = data?.text;
    if (text == null || text.trim().isEmpty) return;
    await _take(text);
  }

  Future<void> _scan() async {
    if (_busy) return;
    final text = await widget.env.scanner?.call(context);
    if (text == null || !mounted) return;
    await _take(text);
  }

  Future<void> _take(String text) async {
    if (_busy) return;
    final p = previewInvite(text);
    if (p == null) {
      setState(() => _error = MkText.notAnInvite);
      return;
    }
    final plan = widget.controller.byId(widget.plan.planId) ?? widget.plan;
    if (!addsOnlyDepot(plan.parsed, p.invite)) {
      setState(() => _error = InviteText.onlyAddedDepot);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final id = await widget.controller.issued(plan, p.invite);
      if (mounted) Navigator.of(context).pop(id);
    } catch (_) {
      if (mounted) setState(() => _error = InviteText.saveFailed);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _header(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(InviteText.updatedInviteTitle, style: theme.textTheme.titleSmall),
        const SizedBox(height: 4),
        Text(
          InviteText.updatedInviteHelp,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.tonalIcon(
              key: const Key('org-update-paste'),
              onPressed: _busy ? null : _paste,
              icon: const Icon(Icons.content_paste),
              label: const Text(MkText.paste),
            ),
            if (widget.env.scanner != null)
              OutlinedButton.icon(
                key: const Key('org-update-scan'),
                onPressed: _busy ? null : _scan,
                icon: const Icon(Icons.qr_code_scanner),
                label: const Text(MkText.scan),
              ),
          ],
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              _error!,
              key: const Key('org-update-error'),
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ),
        const SizedBox(height: 12),
        const Divider(),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text(InviteText.reissueTitle)),
      body: InviteForm(
        clock: widget.env.clock,
        rng: widget.env.rng,
        offsetAt: widget.env.offsetAt,
        pickTime: widget.env.pickTime,
        // Only the Provisioned depots are pinned.
        existing: pinnedInvite(widget.plan),
        header: _header(context),
        onIssued: (invite, _) async {
          final id = await widget.controller.issued(widget.plan, invite);
          if (context.mounted) Navigator.of(context).pop(id);
        },
      ),
    );
  }
}

class _PasteScreen extends StatefulWidget {
  const _PasteScreen({required this.controller});

  final OrganiserController controller;

  @override
  State<_PasteScreen> createState() => _PasteScreenState();
}

class _PasteScreenState extends State<_PasteScreen> {
  final _text = TextEditingController();
  bool _busy = false;
  bool _failed = false;

  Future<void> _add(Invite invite) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      final id = await widget.controller.adopt(invite);
      if (mounted) Navigator.of(context).pop(id);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final preview = previewInvite(_text.text);
    return Scaffold(
      appBar: AppBar(title: const Text(OrgText.pasteTitle)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            key: const Key('org-paste-field'),
            controller: _text,
            minLines: 2,
            maxLines: 5,
            autocorrect: false,
            enableSuggestions: false,
            decoration: const InputDecoration(
              labelText: MkText.inviteLabel,
              hintText: MkText.inviteHint,
              border: OutlineInputBorder(),
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 8),
          if (preview != null)
            Text(preview.eventName)
          else if (_text.text.trim().isNotEmpty)
            Text(
              MkText.notAnInvite,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          const SizedBox(height: 16),
          if (_failed)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                InviteText.saveFailed,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          FilledButton(
            key: const Key('org-paste-add'),
            onPressed: preview == null || _busy
                ? null
                : () => _add(preview.invite),
            child: const Text(InviteText.continueLabel),
          ),
        ],
      ),
    );
  }
}
