// Meshkeep: provision a depot from the app. USB on Android and desktop,
// Bluetooth through the connected radio (meshkeep-spec, depot provisioning).

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../bridge/api/invite.dart';
import '../invite/invite_preview.dart';
import '../ui/scan_screen.dart';
import 'controller.dart';
import 'frames.dart' show hex;
import 'messages.dart';
import 'plan_visit.dart';
import 'provisioner.dart';

/// Opens a scanner and returns the text it read, or null.
typedef InviteScanner = Future<String?> Function(BuildContext context);

class MeshkeepProvisionScreen extends StatefulWidget {
  const MeshkeepProvisionScreen({
    super.key,
    required this.controller,
    this.scanner = scanInvite,
    this.onShare,
    this.initialInvite,
    this.initialPaths = const [],
    this.visit,
  });

  /// An invite to start from, and area paths for the depot (`path_len ||
  /// path`), as the organiser's plan has them.
  final Invite? initialInvite;
  final List<Uint8List> initialPaths;

  /// Set when opened from a plan's depot entry.
  final PlanVisit? visit;

  final ProvisionController controller;
  final InviteScanner? scanner;

  /// Shares text; null hides the button.
  final Future<void> Function(String text)? onShare;

  @override
  State<MeshkeepProvisionScreen> createState() => _ScreenState();
}

class _ScreenState extends State<MeshkeepProvisionScreen>
    with WidgetsBindingObserver {
  final _password = TextEditingController();
  final _confirmPassword = TextEditingController();
  bool _showPassword = false;
  final _invite = TextEditingController();
  final _paths = TextEditingController();
  String? _port;
  bool _espnow = true;
  int _channel = 1;
  bool _settingsLoaded = false;

  ProvisionController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final start = widget.initialInvite;
    if (start != null) {
      _invite.text = buildInvite(invite: start);
      c.invite = start;
    }
    _paths.text = widget.initialPaths.map(hex).join('\n');
    if (c.usbAllowed) c.refreshPorts();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      c.appResumed();
    } else if (state == AppLifecycleState.paused) {
      c.appPaused();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    c.abandon();
    _password.dispose();
    _confirmPassword.dispose();
    _invite.dispose();
    _paths.dispose();
    super.dispose();
  }

  void _setInvite(String text) {
    _invite.text = text.trim();
    c.setInvite(previewInvite(_invite.text)?.invite);
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (data?.text != null) _setInvite(data!.text!);
  }

  Future<void> _scan() async {
    final text = await widget.scanner!(context);
    if (text != null && mounted) _setInvite(text);
  }

  Future<bool> _confirm(String text, String action) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        content: Text(text),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text(ProvText.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(action),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        return Scaffold(
          appBar: AppBar(title: const Text(ProvText.title)),
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (c.busy) const LinearProgressIndicator(),
              ..._body(context),
              if (c.message != null)
                Padding(
                  padding: const EdgeInsets.only(top: 16),
                  child: Text(
                    c.message!,
                    key: const Key('provision-message'),
                    style: TextStyle(
                      color: c.messageIsError
                          ? Theme.of(context).colorScheme.error
                          : null,
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  List<Widget> _body(BuildContext context) {
    switch (c.stage) {
      case ProvisionStage.choose:
        return _choose();
      case ProvisionStage.locked:
        return _locked();
      case ProvisionStage.ready:
        return _ready(context);
      case ProvisionStage.stopped:
        return [
          if (!c.overWifi)
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton(
                key: const Key('provision-reset-stopped'),
                onPressed: c.busy
                    ? null
                    : () async {
                        if (await _confirm(
                          ProvText.resetConfirm,
                          ProvText.reset,
                        )) {
                          await c.reset();
                        }
                      },
                child: const Text(ProvText.reset),
              ),
            ),
        ];
      case ProvisionStage.done:
        return [
          const Text(ProvText.doneNote),
          if (c.reissuedText != null) ..._reissued(context),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: () => Navigator.of(context).maybePop(),
            child: const Text(ProvText.done),
          ),
        ];
    }
  }

  List<Widget> _choose() {
    final note = c.platformNote;
    return [
      if (note != null) Text(note, key: const Key('provision-platform-note')),
      if (c.usbAllowed) ...[
        const SizedBox(height: 8),
        const Text(ProvText.usb, style: TextStyle(fontWeight: FontWeight.w600)),
        if (c.ports.isEmpty)
          const Text(ProvText.noPorts)
        else
          DropdownButton<String>(
            isExpanded: true,
            value: c.ports.contains(_port) ? _port : null,
            hint: const Text(ProvText.port),
            items: [
              for (final p in c.ports)
                DropdownMenuItem(value: p, child: Text(p)),
            ],
            onChanged: c.busy ? null : (v) => setState(() => _port = v),
          ),
        Row(
          children: [
            TextButton(
              onPressed: c.busy ? null : c.refreshPorts,
              child: const Text(ProvText.refresh),
            ),
            const Spacer(),
            FilledButton(
              key: const Key('provision-connect-usb'),
              onPressed: c.busy || _port == null
                  ? null
                  : () => c.connectUsb(_port!),
              child: const Text(ProvText.connect),
            ),
          ],
        ),
      ],
      if (c.wifiAllowed) ...[
        const SizedBox(height: 16),
        const Text(
          ProvText.wifi,
          style: TextStyle(fontWeight: FontWeight.w600),
        ),
        const Text(ProvText.wifiHint),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton(
            key: const Key('provision-connect-wifi'),
            onPressed: c.busy ? null : c.connectWifi,
            child: const Text(ProvText.connect),
          ),
        ),
      ],
      if (c.bleAllowed) ...[
        const SizedBox(height: 16),
        const Text(
          ProvText.bluetooth,
          style: TextStyle(fontWeight: FontWeight.w600),
        ),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton(
            key: const Key('provision-connect-ble'),
            onPressed: c.busy ? null : c.connectBle,
            child: const Text(ProvText.connect),
          ),
        ),
      ],
    ];
  }

  List<Widget> _locked() {
    final claim = !(c.info?.passwordSet ?? true);
    return [
      Text(
        claim ? ProvText.claimTitle : ProvText.unlockTitle,
        style: Theme.of(context).textTheme.titleMedium,
      ),
      const SizedBox(height: 8),
      TextField(
        key: const Key('provision-password'),
        controller: _password,
        obscureText: !_showPassword,
        enabled: !c.busy,
        autocorrect: false,
        enableSuggestions: false,
        decoration: InputDecoration(
          labelText: ProvText.password,
          helperText: claim ? ProvText.passwordRule : null,
        ),
      ),
      if (claim)
        TextField(
          key: const Key('provision-password-confirm'),
          controller: _confirmPassword,
          obscureText: !_showPassword,
          enabled: !c.busy,
          autocorrect: false,
          enableSuggestions: false,
          decoration: const InputDecoration(
            labelText: ProvText.confirmPassword,
          ),
        ),
      CheckboxListTile(
        key: const Key('provision-password-show'),
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
        title: const Text(ProvText.showPassword),
        value: _showPassword,
        onChanged: (v) => setState(() => _showPassword = v ?? false),
      ),
      const SizedBox(height: 8),
      Align(
        alignment: Alignment.centerRight,
        child: FilledButton(
          key: const Key('provision-password-go'),
          onPressed: c.busy ? null : () => _submitPassword(claim),
          child: Text(claim ? ProvText.claim : ProvText.unlock),
        ),
      ),
    ];
  }

  /// The password is cleared from the fields on every submit, whatever the
  /// answer.
  Future<void> _submitPassword(bool claim) {
    final p = _password.text;
    final confirm = _confirmPassword.text;
    _password.clear();
    _confirmPassword.clear();
    return claim ? c.claim(p, confirm: confirm) : c.unlock(p);
  }

  List<Widget> _ready(BuildContext context) {
    final info = c.info;
    if (info != null && !_settingsLoaded) {
      _settingsLoaded = true;
      _espnow = info.espnow != 0;
      _channel = info.espnowChannel == 0 ? 1 : info.espnowChannel;
    }
    return [
      if (info != null) Text(ProvText.space(c.held.length, info.maxChannels)),
      const SizedBox(height: 16),
      Text(ProvText.invite, style: Theme.of(context).textTheme.titleSmall),
      TextField(
        key: const Key('provision-invite'),
        controller: _invite,
        minLines: 1,
        maxLines: 3,
        enabled: !c.busy,
        decoration: const InputDecoration(hintText: 'MESHKEEP:'),
        onChanged: (t) => c.setInvite(previewInvite(t)?.invite),
      ),
      Row(
        children: [
          TextButton(onPressed: _paste, child: const Text(ProvText.paste)),
          if (widget.scanner != null)
            TextButton(onPressed: _scan, child: const Text(ProvText.scan)),
        ],
      ),
      if (_invite.text.isNotEmpty && c.invite == null)
        Text(
          ProvText.notInvite,
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
      TextField(
        key: const Key('provision-paths'),
        controller: _paths,
        minLines: 1,
        maxLines: 4,
        enabled: !c.busy,
        decoration: const InputDecoration(labelText: ProvText.areaPaths),
      ),
      const SizedBox(height: 8),
      Align(
        alignment: Alignment.centerRight,
        child: FilledButton(
          key: const Key('provision-add'),
          onPressed: c.busy || c.invite == null
              ? null
              : () => c.add(_paths.text),
          child: const Text(ProvText.add),
        ),
      ),
      ..._planVisit(context),
      const SizedBox(height: 16),
      Text(ProvText.channels, style: Theme.of(context).textTheme.titleSmall),
      if (c.held.isEmpty) const Text(ProvText.noChannels),
      for (final h in c.held)
        ListTile(
          key: Key('provision-channel-${h.depotIdHex}'),
          contentPadding: EdgeInsets.zero,
          title: Text(h.depotIdHex),
          subtitle: Text(
            ProvText.slotLine(h.depotIdHex, h.data.held, h.data.pathCount),
          ),
          trailing: TextButton(
            onPressed: c.busy
                ? null
                : () async {
                    if (await _confirm(
                      ProvText.removeConfirm,
                      ProvText.remove,
                    )) {
                      await c.remove(h.depotId);
                    }
                  },
            child: const Text(ProvText.remove),
          ),
        ),
      if (info != null && info.hasEspNow) ...[
        const SizedBox(height: 16),
        SwitchListTile(
          key: const Key('provision-espnow'),
          contentPadding: EdgeInsets.zero,
          title: const Text(ProvText.espnow),
          value: _espnow,
          onChanged: c.busy ? null : (v) => setState(() => _espnow = v),
        ),
        Row(
          children: [
            const Expanded(child: Text(ProvText.espnowChannel)),
            DropdownButton<int>(
              key: const Key('provision-espnow-channel'),
              value: _channel,
              items: [
                for (var n = 1; n <= 13; n++)
                  DropdownMenuItem(value: n, child: Text('$n')),
              ],
              onChanged: c.busy ? null : (v) => setState(() => _channel = v!),
            ),
          ],
        ),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton(
            key: const Key('provision-espnow-apply'),
            onPressed: c.busy
                ? null
                : () => c.setEspNow(on: _espnow, channel: _channel),
            child: const Text(ProvText.apply),
          ),
        ),
      ],
      if (c.reissuedText != null) ..._reissued(context),
      const SizedBox(height: 16),
      Row(
        children: [
          if (c.overUsb)
            TextButton(
              key: const Key('provision-reset'),
              onPressed: c.busy
                  ? null
                  : () async {
                      if (await _confirm(
                        ProvText.resetConfirm,
                        ProvText.reset,
                      )) {
                        await c.reset();
                      }
                    },
              child: Text(
                ProvText.reset,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          const Spacer(),
          FilledButton(
            key: const Key('provision-finish'),
            onPressed: c.busy ? null : c.finish,
            child: const Text(ProvText.done),
          ),
        ],
      ),
    ];
  }

  /// The plan's depot: read it, check its paths, remove it once the event
  /// is over.
  List<Widget> _planVisit(BuildContext context) {
    final v = widget.visit;
    final id = c.lastAdded ?? v?.depotId;
    if (v == null || id == null) return const [];
    HeldChannel? mine;
    for (final h in c.held) {
      if (hex(h.depotId) == hex(id)) mine = h;
    }
    final want = v.expectedDigest;
    final differ =
        mine != null &&
        want != null &&
        hex(mine.data.digest) != hex(want);
    return [
      if (differ)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            ProvText.pathsDiffer,
            key: const Key('provision-paths-differ'),
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ),
      if (v.depotId != null)
        Wrap(
          spacing: 8,
          children: [
            TextButton(
              key: const Key('provision-read'),
              onPressed: c.busy ? null : c.refreshVisit,
              child: const Text(ProvText.readDepot),
            ),
            if (v.canRemoveAfter)
              TextButton(
                key: const Key('provision-remove-event'),
                onPressed: c.busy
                    ? null
                    : () async {
                        if (await _confirm(
                          ProvText.removeAfterConfirm,
                          ProvText.removeAfter,
                        )) {
                          await c.remove(v.depotId!);
                        }
                      },
                child: const Text(ProvText.removeAfter),
              ),
          ],
        ),
    ];
  }

  List<Widget> _reissued(BuildContext context) {
    final t = c.reissuedText!;
    return [
      const SizedBox(height: 16),
      Text(ProvText.reissued, style: Theme.of(context).textTheme.titleSmall),
      const SizedBox(height: 8),
      Center(
        child: Container(
          color: Colors.white,
          padding: const EdgeInsets.all(8),
          child: QrImageView(data: t, size: 220),
        ),
      ),
      const SizedBox(height: 8),
      SelectableText(t, key: const Key('provision-reissued-text')),
      Row(
        children: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: t));
              if (context.mounted) {
                ScaffoldMessenger.of(
                  context,
                ).showSnackBar(const SnackBar(content: Text(ProvText.copied)));
              }
            },
            child: const Text(ProvText.copy),
          ),
          if (widget.onShare != null)
            TextButton(
              onPressed: () => widget.onShare!(t),
              child: const Text(ProvText.share),
            ),
        ],
      ),
    ];
  }
}
