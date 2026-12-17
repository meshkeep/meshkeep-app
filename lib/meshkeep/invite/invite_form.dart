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

class InviteForm extends StatefulWidget {
  const InviteForm({
    super.key,
    required this.clock,
    required this.rng,
    required this.onIssued,
    this.existing,
  });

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
  late final TextEditingController _from;
  late final TextEditingController _until;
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
      _from = TextEditingController(text: formatUtc(old.validFrom));
      _until = TextEditingController(text: formatUtc(old.validUntil));
      _region = TextEditingController(text: old.region);
      _depots = List.of(old.depots);
      _channel = old.espnowChannel ?? 1;
    } else {
      final now = widget.clock.unixS;
      // Start at the top of the current hour, end a day later.
      final start = now == null ? null : now - now % 3600;
      _name = TextEditingController();
      _from = TextEditingController(text: start == null ? '' : formatUtc(start));
      _until = TextEditingController(
        text: start == null ? '' : formatUtc(start + 86400),
      );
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
    _from.dispose();
    _until.dispose();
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
    validFrom: parseUtc(_from.text),
    validUntil: parseUtc(_until.text),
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
            Expanded(child: _dateField(_from, InviteText.validFrom)),
            const SizedBox(width: 12),
            Expanded(
              child: _dateField(
                _until,
                InviteText.validUntil,
                error: _error(InviteField.window),
              ),
            ),
          ],
        ),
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
                onPressed: _addDepot,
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
            onChanged: (v) => setState(() => _newSecret = v),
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

  Widget _dateField(
    TextEditingController c,
    String label, {
    String? error,
  }) {
    final bad = c.text.isNotEmpty && parseUtc(c.text) == null;
    return TextField(
      controller: c,
      keyboardType: TextInputType.datetime,
      autocorrect: false,
      decoration: InputDecoration(
        labelText: label,
        hintText: InviteText.windowHint,
        errorText: error ?? (_submitted && bad ? InviteText.badDate : null),
        border: const OutlineInputBorder(),
      ),
      onChanged: (_) => setState(() {}),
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
