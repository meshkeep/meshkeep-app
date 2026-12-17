// Meshkeep: create or reissue an invite. [InviteForm] is the form alone, for
// a screen or a pane (the organiser console reuses it); [InviteFormScreen]
// adds the share step. The clock and the randomness are injected.

import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../bridge/api/invite.dart';
import '../bridge/api/rng.dart';
import '../engine/clock.dart';
import 'invite_builder.dart';
import 'invite_preview.dart';
import 'invite_share.dart';
import '../ui/strings.dart';
import 'invite_text.dart';

/// Called with the new invite and its `MESHKEEP:` text.
typedef InviteIssued = void Function(Invite invite, String text);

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
    this.offsetAt = systemOffsetAt,
    this.pickTime = pickLocalDateTime,
  });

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
  final _depotInput = TextEditingController();
  final _nameFocus = FocusNode();
  late List<Uint8List> _depots;
  late int _channel;
  bool _newSecret = false;
  bool _submitted = false;
  String? _depotError;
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
      _region = TextEditingController();
      _depots = [];
      _channel = 1;
    }
    _nameFocus.addListener(() {
      if (!_nameFocus.hasFocus) _fillRegion(onlyIfEmpty: true);
    });
  }

  @override
  void dispose() {
    _name.dispose();
    _region.dispose();
    _depotInput.dispose();
    _nameFocus.dispose();
    super.dispose();
  }

  void _fillRegion({required bool onlyIfEmpty}) {
    if (_old != null) return;
    final name = _name.text.trim();
    if (name.isEmpty || (onlyIfEmpty && _region.text.isNotEmpty)) return;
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

  void _addDepot() {
    if (_newSecret) return;
    final id = parseDepotHex(_depotInput.text);
    if (id == null) {
      setState(() => _depotError = InviteText.badDepot);
    } else if (_depots.any((d) => depotHex(d) == depotHex(id))) {
      setState(() => _depotError = InviteText.dupDepot);
    } else if (_depots.length >= maxInviteDepots) {
      setState(() => _depotError = InviteText.tooManyDepots);
    } else {
      setState(() {
        _depots = [..._depots, id];
        _depotInput.clear();
        _depotError = null;
      });
    }
  }

  void _submit() {
    setState(() {
      _submitted = true;
      _failure = null;
    });
    final now = widget.clock.unixS;
    final d = _draft();
    final old = _old;
    try {
      final Invite invite;
      if (old == null) {
        invite = createInvite(d, widget.rng, nowUnix: now);
      } else if (_newSecret) {
        invite = newSecretInvite(old, widget.rng, changes: d, nowUnix: now);
      } else {
        invite = reissueInvite(old, d, nowUnix: now);
      }
      widget.onIssued(invite, buildInvite(invite: invite));
    } on InviteInvalid catch (e) {
      // Field problems show under their fields; a core refusal shows here.
      if (checkDraft(_draftForCheck(), nowUnix: now).isEmpty) {
        setState(() => _failure = e.toString());
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final reissuing = _old != null;
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        TextField(
          controller: _name,
          focusNode: _nameFocus,
          enabled: !reissuing,
          decoration: InputDecoration(
            labelText: InviteText.eventName,
            errorText: _error(InviteField.eventName),
            border: const OutlineInputBorder(),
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
        if (_fromS != null && _untilS != null) ...[
          const SizedBox(height: 4),
          Text(
            InviteText.utc(
              '${formatUtc(_fromS!)} to ${formatUtc(_untilS!)}',
            ),
            style: theme.textTheme.bodySmall,
          ),
        ],
        const SizedBox(height: 16),
        Text(InviteText.depotsLabel, style: theme.textTheme.titleSmall),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 4,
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
        const SizedBox(height: 8),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextField(
                key: const ValueKey('depot-input'),
                controller: _depotInput,
                enabled: !_newSecret,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: InviteText.depotId,
                  hintText: InviteText.depotHint,
                  errorText: _depotError ?? _error(InviteField.depots),
                  border: const OutlineInputBorder(),
                ),
                onSubmitted: (_) => _addDepot(),
              ),
            ),
            const SizedBox(width: 8),
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: OutlinedButton(
                onPressed: _newSecret ? null : _addDepot,
                child: const Text(InviteText.addDepot),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        TextField(
          controller: _region,
          enabled: !reissuing,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(
            labelText: InviteText.region,
            errorText: _error(InviteField.region),
            border: const OutlineInputBorder(),
            suffixIcon: reissuing
                ? null
                : IconButton(
                    tooltip: InviteText.regenerate,
                    icon: const Icon(Icons.refresh),
                    onPressed: () => _fillRegion(onlyIfEmpty: false),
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
            errorText: _error(InviteField.espnowChannel),
            border: const OutlineInputBorder(),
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
        if (reissuing) ...[
          const SizedBox(height: 8),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text(InviteText.newSecret),
            subtitle: const Text(InviteText.newSecretDesc),
            value: _newSecret,
            onChanged: (v) => setState(() {
              _newSecret = v;
              // A new channel has no depots until they are provisioned.
              if (v) {
                _depots = [];
                _depotError = null;
              }
            }),
          ),
        ],
        if (_failure != null) ...[
          const SizedBox(height: 8),
          Text(_failure!, style: TextStyle(color: theme.colorScheme.error)),
        ],
        const SizedBox(height: 16),
        FilledButton(
          onPressed: _submit,
          child: Text(reissuing ? InviteText.reissue : InviteText.create),
        ),
      ],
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
      onTap: () async {
        final current = value ?? widget.clock.unixS ?? 1767225600;
        final picked = await widget.pickTime(context, current);
        if (picked != null && mounted) setState(() => set(picked));
      },
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          errorText: error ?? (_submitted && value == null ? InviteText.badDate : null),
          border: const OutlineInputBorder(),
        ),
        child: Text(shown.isEmpty ? ' ' : shown),
      ),
    );
  }
}

/// The form as a screen. Issuing swaps it for the share screen.
class InviteFormScreen extends StatelessWidget {
  const InviteFormScreen({
    super.key,
    required this.clock,
    required this.rng,
    this.existing,
    this.share = shareInviteText,
  });

  final EngineClock clock;
  final MkRng rng;
  final Invite? existing;
  final InviteShare share;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
          existing == null ? InviteText.createTitle : InviteText.reissueTitle,
        ),
        actions: [
          if (existing == null)
            TextButton(
              onPressed: () => Navigator.of(context).pushReplacement<void, void>(
                MaterialPageRoute(
                  builder: (_) => InvitePasteScreen(
                    clock: clock,
                    rng: rng,
                    share: share,
                  ),
                ),
              ),
              child: const Text(InviteText.reissueExisting),
            ),
        ],
      ),
      body: InviteForm(
        clock: clock,
        rng: rng,
        existing: existing,
        onIssued: (invite, text) => Navigator.of(context).pushReplacement<void, void>(
          MaterialPageRoute(
            builder: (_) =>
                InviteShareScreen(invite: invite, text: text, share: share),
          ),
        ),
      ),
    );
  }
}

/// Paste an existing invite to reissue it.
class InvitePasteScreen extends StatefulWidget {
  const InvitePasteScreen({
    super.key,
    required this.clock,
    required this.rng,
    this.share = shareInviteText,
  });

  final EngineClock clock;
  final MkRng rng;
  final InviteShare share;

  @override
  State<InvitePasteScreen> createState() => _InvitePasteScreenState();
}

class _InvitePasteScreenState extends State<InvitePasteScreen> {
  final _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final preview = previewInvite(_text.text);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text(InviteText.pasteTitle)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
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
          if (preview != null) ...[
            Text(preview.eventName, style: theme.textTheme.titleLarge),
            Text(InviteText.version(preview.invite.version)),
          ] else if (_text.text.trim().isNotEmpty)
            Text(
              MkText.notAnInvite,
              style: TextStyle(color: theme.colorScheme.error),
            ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: preview == null
                ? null
                : () => Navigator.of(context).pushReplacement<void, void>(
                    MaterialPageRoute(
                      builder: (_) => InviteFormScreen(
                        clock: widget.clock,
                        rng: widget.rng,
                        existing: preview.invite,
                        share: widget.share,
                      ),
                    ),
                  ),
            child: const Text(InviteText.continueLabel),
          ),
        ],
      ),
    );
  }
}
