// Meshkeep: the export and import actions for plan files. The passphrase
// lives in a text controller for the length of one dialog and is passed to
// the core; it is never kept or logged.

import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../bridge/api/rng.dart';
import 'organiser_controller.dart';
import 'organiser_text.dart';
import 'plan.dart';
import 'plan_file.dart';
import 'plan_file_io.dart';

/// Asks for a passphrase. [twice] asks for it again and checks they match.
/// Returns null when cancelled.
Future<String?> askPassphrase(
  BuildContext context, {
  required bool twice,
  required String action,
}) => showDialog<String>(
  context: context,
  builder: (_) => _PassphraseDialog(twice: twice, action: action),
);

class _PassphraseDialog extends StatefulWidget {
  const _PassphraseDialog({required this.twice, required this.action});

  final bool twice;
  final String action;

  @override
  State<_PassphraseDialog> createState() => _PassphraseDialogState();
}

class _PassphraseDialogState extends State<_PassphraseDialog> {
  final _one = TextEditingController();
  final _two = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _one.clear();
    _two.clear();
    _one.dispose();
    _two.dispose();
    super.dispose();
  }

  void _submit() {
    if (_one.text.isEmpty) return;
    if (widget.twice && _one.text != _two.text) {
      setState(() => _error = PlanFileText.mismatch);
      return;
    }
    Navigator.pop(context, _one.text);
  }

  Widget _field(Key key, TextEditingController c, String label) => TextField(
    key: key,
    controller: c,
    obscureText: true,
    autocorrect: false,
    enableSuggestions: false,
    decoration: InputDecoration(labelText: label),
    onChanged: (_) => setState(() => _error = null),
  );

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.action),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.twice) const Text(PlanFileText.hint),
          _field(const Key('pf-pass'), _one, PlanFileText.passphrase),
          if (widget.twice)
            _field(const Key('pf-pass2'), _two, PlanFileText.repeat),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _error!,
                key: const Key('pf-error'),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text(OrgText.cancel),
        ),
        TextButton(
          key: const Key('pf-ok'),
          onPressed: _submit,
          child: Text(widget.action),
        ),
      ],
    );
  }
}

void _say(BuildContext context, String text) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
}

/// Seals [plan] under a passphrase asked for twice and hands the file over.
Future<void> exportPlanFile(
  BuildContext context,
  EventPlan plan,
  MkRng rng,
  PlanFileIo io,
) async {
  final pass = await askPassphrase(
    context,
    twice: true,
    action: PlanFileText.exportFile,
  );
  if (pass == null || !context.mounted) return;
  Uint8List bytes;
  try {
    bytes = sealPlanFile(plan, pass, rng, sealer: io.sealer);
  } on PlanFileException catch (e) {
    _say(context, e.message);
    return;
  }
  try {
    await io.save(planFileName(plan.eventName), bytes);
  } on Object {
    if (context.mounted) _say(context, PlanFileText.saveFailed);
  }
}

/// Picks a file, asks for its passphrase and takes the plan in. Returns the
/// ID of the plan to show, or null.
Future<String?> importPlanFile(
  BuildContext context,
  OrganiserController controller,
  PlanFileIo io,
) async {
  Uint8List? file;
  try {
    file = await io.pick();
  } on Object {
    if (context.mounted) _say(context, PlanFileText.readFailed);
    return null;
  }
  if (file == null || !context.mounted) return null;
  final pass = await askPassphrase(
    context,
    twice: false,
    action: PlanFileText.importFile,
  );
  if (pass == null || !context.mounted) return null;
  try {
    final plan = openPlanFile(file, pass, sealer: io.sealer);
    return await controller.importPlan(
      plan,
      (existing) => _confirm(
        context,
        PlanFileText.replaceTitle,
        PlanFileText.replaceBody(existing.eventName),
        PlanFileText.replace,
      ),
      () => _confirm(
        context,
        PlanFileText.replacedTitle,
        PlanFileText.replacedBody,
        PlanFileText.add,
      ),
    );
  } on PlanFileException catch (e) {
    if (context.mounted) _say(context, e.message);
    return null;
  }
}

Future<bool> _confirm(
  BuildContext context,
  String title,
  String body,
  String action,
) async =>
    await showDialog<bool>(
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
    ) ??
    false;
