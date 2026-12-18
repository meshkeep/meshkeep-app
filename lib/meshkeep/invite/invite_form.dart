// Meshkeep: create or reissue an invite. [InviteForm] is the form alone, for
// a screen or a pane (the organiser console reuses it). The clock and the
// randomness are injected.

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../bridge/api/invite.dart';
import '../bridge/api/rng.dart';
import '../engine/clock.dart';
import 'invite_builder.dart';
import 'invite_preview.dart';
import 'invite_text.dart';

/// Called with the new invite and its `MESHKEEP:` text. The form stays busy
/// until it completes; an error shows on the form.
typedef InviteIssued = FutureOr<void> Function(Invite invite, String text);

/// Asks for a date and time in the phone's time zone and returns it as Unix
/// seconds, or null if cancelled. [currentUnix] is where the pickers start.
typedef InviteTimePicker =
    Future<int?> Function(BuildContext context, int currentUnix);

/// The phone's time zone offset at [unixS].
Duration systemOffsetAt(int unixS) =>
    DateTime.fromMillisecondsSinceEpoch(unixS * 1000).timeZoneOffset;

/// The date picker, then the time picker, in the phone's time zone.
Future<int?> pickLocalDateTime(BuildContext context, int currentUnix) async {
  final cur = DateTime.fromMillisecondsSinceEpoch(currentUnix * 1000);
  final date = await showDatePicker(
    context: context,
    initialDate: cur,
    firstDate: DateTime(2024),
    lastDate: DateTime(2100),
  );
  if (date == null || !context.mounted) return null;
  final time = await showTimePicker(
    context: context,
    initialTime: TimeOfDay.fromDateTime(cur),
  );
  if (time == null) return null;
  final picked = DateTime(date.year, date.month, date.day, time.hour, time.minute);
  return picked.millisecondsSinceEpoch ~/ 1000;
}

class InviteForm extends StatefulWidget {
  const InviteForm({
    super.key,
    required this.clock,
    required this.rng,
    required this.onIssued,
    this.existing,
    this.header,
    this.offsetAt = systemOffsetAt,
    this.pickTime = pickLocalDateTime,
  });

  /// Content shown above the form, such as the updated-invite paste and scan
  /// actions on Update invite.
  final Widget? header;

  /// The time zone the window is shown and entered in. Stored times are UTC.
  final Duration Function(int unixS) offsetAt;
  final InviteTimePicker pickTime;

  final EngineClock clock;
  final MkRng rng;
  final InviteIssued onIssued;

  /// Null creates a new event. Otherwise the form reissues this invite: the
  /// name and region are fixed, and "New secret" is offered.
  final Invite? existing;

  @override
  State<InviteForm> createState() => _InviteFormState();
}

class _InviteFormState extends State<InviteForm> {
  late final TextEditingController _name;
  int? _fromS;
  int? _untilS;
  late final TextEditingController _region;
  late List<Uint8List> _depots;
  late int _channel;
  bool _newSecret = false;

  /// The depots before "New secret" cleared them, put back when it is
  /// turned off.
  List<Uint8List>? _depotsBeforeNewSecret;
  bool _submitted = false;
  bool _busy = false;
  bool _advanced = false;
  String? _failure;

  Invite? get _old => widget.existing;

  @override
  void initState() {
    super.initState();
    final old = _old;
    if (old != null) {
      _name = TextEditingController(text: old.eventName);
      _fromS = old.validFrom;
      _untilS = old.validUntil;
      _region = TextEditingController(text: old.region);
      _depots = List.of(old.depots);
      _channel = old.espnowChannel ?? 1;
    } else {
      final now = widget.clock.unixS;
      // Start at the top of the current hour, end a day later.
      final start = now == null ? null : now - now % 3600;
      _name = TextEditingController();
      _fromS = start;
      _untilS = start == null ? null : start + 86400;
      // No region by default: repeaters without it would drop the event.
      _region = TextEditingController();
      // Depot IDs come only from provisioning, never from typing.
      _depots = [];
      _channel = 1;
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _region.dispose();
    super.dispose();
  }

  void _suggestRegion() {
    final name = _name.text.trim();
    if (_old != null || name.isEmpty) return;
    setState(() => _region.text = suggestRegion(name, widget.rng));
  }

  InviteDraft _draft() => InviteDraft(
    eventName: _name.text,
    validFrom: _fromS,
    validUntil: _untilS,
    depots: _depots,
    region: _region.text.trim(),
    espnowChannel: _channel,
  );

  List<InviteProblem> get _problems => _submitted
      ? checkDraft(_draftForCheck(), nowUnix: widget.clock.unixS)
      : const [];

  InviteDraft _draftForCheck() {
    final d = _draft();
    final old = _old;
    if (old == null) return d;
    return InviteDraft(
      eventName: old.eventName,
      validFrom: d.validFrom,
      validUntil: d.validUntil,
      depots: d.depots,
      region: old.region,
      espnowChannel: d.espnowChannel,
    );
  }

  String? _error(InviteField f) {
    for (final p in _problems) {
      if (p.field == f) return p.message;
    }
    return null;
  }

  Future<void> _submit() async {
    if (_busy) return;
    setState(() {
      _submitted = true;
      _failure = null;
    });
    final now = widget.clock.unixS;
    final d = _draft();
    final old = _old;
    // A problem in a hidden field opens Advanced so it shows.
    final problems = checkDraft(_draftForCheck(), nowUnix: now);
    if (problems.any(
      (p) =>
          p.field == InviteField.region || p.field == InviteField.espnowChannel,
    )) {
      setState(() => _advanced = true);
    }
    final Invite invite;
    try {
      if (old == null) {
        invite = createInvite(d, widget.rng, nowUnix: now);
      } else if (_newSecret) {
        invite = newSecretInvite(old, widget.rng, changes: d, nowUnix: now);
      } else {
        invite = reissueInvite(old, d, nowUnix: now);
      }
    } on InviteInvalid catch (e) {
      // Field problems show under their fields; a core refusal shows here.
      if (problems.isEmpty) {
        setState(() => _failure = e.toString());
      }
      return;
    }
    // One at a time: taps while the first is saving do nothing.
    setState(() => _busy = true);
    try {
      await widget.onIssued(invite, buildInvite(invite: invite));
    } catch (_) {
      if (mounted) setState(() => _failure = InviteText.saveFailed);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final reissuing = _old != null;
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
          children: [
            if (widget.header != null) ...[
              widget.header!,
              const SizedBox(height: 16),
            ],
            if (reissuing) ...[
              Text(InviteText.reissueIntro, style: muted),
              const SizedBox(height: 16),
            ],
            TextField(
              controller: _name,
              enabled: !reissuing,
              decoration: InputDecoration(
                labelText: InviteText.eventName,
                errorText: _error(InviteField.eventName),
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 16),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: _timeField(
                    const ValueKey('from-field'),
                    InviteText.validFrom,
                    _fromS,
                    (v) => _fromS = v,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _timeField(
                    const ValueKey('until-field'),
                    InviteText.validUntil,
                    _untilS,
                    (v) => _untilS = v,
                    error: _error(InviteField.window),
                  ),
                ),
              ],
            ),
            if (_fromS != null && _untilS != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                child: Text(
                  InviteText.utc(
                    '${formatUtc(_fromS!)} to ${formatUtc(_untilS!)}',
                  ),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            // Reissue only: the pinned depots, which can be removed. New IDs
            // come from provisioning.
            if (reissuing && _depots.isNotEmpty) ...[
              const SizedBox(height: 20),
              Text(InviteText.depotsLabel, style: theme.textTheme.titleSmall),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final d in _depots)
                    InputChip(
                      key: ValueKey('depot-${depotHex(d)}'),
                      label: Text(depotHex(d)),
                      deleteIcon: const Icon(Icons.close, size: 18),
                      deleteButtonTooltipMessage: InviteText.removeDepot,
                      onDeleted: () => setState(
                        () => _depots = [
                          for (final x in _depots)
                            if (depotHex(x) != depotHex(d)) x,
                        ],
                      ),
                    ),
                ],
              ),
              if (_error(InviteField.depots) != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    _error(InviteField.depots)!,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ),
            ],
            if (reissuing) ...[
              const SizedBox(height: 12),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text(InviteText.newSecret),
                subtitle: const Text(InviteText.newSecretDesc),
                value: _newSecret,
                onChanged: (v) => setState(() {
                  _newSecret = v;
                  // A new channel has no depots until they are provisioned.
                  // Turned off again, the depots come back.
                  if (v) {
                    _depotsBeforeNewSecret = _depots;
                    _depots = [];
                  } else {
                    _depots = _depotsBeforeNewSecret ?? _depots;
                    _depotsBeforeNewSecret = null;
                  }
                }),
              ),
            ],
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const ValueKey('invite-advanced'),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                ),
                onPressed: () => setState(() => _advanced = !_advanced),
                icon: Icon(_advanced ? Icons.expand_less : Icons.expand_more),
                label: const Text(InviteText.advanced),
              ),
            ),
            if (_advanced) ...[
              const SizedBox(height: 8),
              TextField(
                key: const ValueKey('invite-region'),
                controller: _region,
                enabled: !reissuing,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: InviteText.region,
                  helperText: InviteText.regionHelp,
                  helperMaxLines: 2,
                  errorText: _error(InviteField.region),
                  errorMaxLines: 2,
                  suffixIcon: reissuing
                      ? null
                      : IconButton(
                          tooltip: InviteText.regenerate,
                          icon: const Icon(Icons.auto_awesome_outlined),
                          onPressed: _name.text.trim().isEmpty
                              ? null
                              : _suggestRegion,
                        ),
                ),
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<int>(
                key: const ValueKey('espnow'),
                isExpanded: true,
                initialValue: _channel,
                decoration: InputDecoration(
                  labelText: InviteText.espnow,
                  helperText: InviteText.espnowHelp,
                  errorText: _error(InviteField.espnowChannel),
                ),
                items: [
                  for (var c = espnowChannelMin; c <= espnowChannelMax; c++)
                    DropdownMenuItem(
                      value: c,
                      child: Text(c == 1 ? InviteText.espnowDefault : '$c'),
                    ),
                ],
                onChanged: (v) {
                  if (v != null) setState(() => _channel = v);
                },
              ),
            ],
            if (_failure != null) ...[
              const SizedBox(height: 12),
              Text(_failure!, style: TextStyle(color: theme.colorScheme.error)),
            ],
            const SizedBox(height: 24),
            FilledButton(
              key: const ValueKey('invite-submit'),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(56),
              ),
              onPressed: _busy ? null : _submit,
              child: Text(reissuing ? InviteText.reissue : InviteText.create),
            ),
          ],
        ),
      ),
    );
  }

  Widget _timeField(
    Key key,
    String label,
    int? value,
    void Function(int?) set, {
    String? error,
  }) {
    final shown = value == null
        ? ''
        : formatUtc(value + widget.offsetAt(value).inSeconds);
    return InkWell(
      key: key,
      borderRadius: BorderRadius.circular(16),
      onTap: () async {
        final current = value ?? widget.clock.unixS ?? 1767225600;
        final picked = await widget.pickTime(context, current);
        if (picked != null && mounted) setState(() => set(picked));
      },
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          errorText:
              error ?? (_submitted && value == null ? InviteText.badDate : null),
          errorMaxLines: 2,
        ),
        child: Text(
          shown.isEmpty ? ' ' : shown,
          style: const TextStyle(
            fontFeatures: [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
  }
}
