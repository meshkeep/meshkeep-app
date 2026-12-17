// Meshkeep: the area path editor. A path is built by picking repeaters the
// connected radio knows in order from the depot outward, or typed as hex
// (meshkeep-spec docs/web-console.md, Area paths; wire format section 8;
// ADR 0009). At most 8 per depot.

import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../../connector/meshcore_protocol.dart' show advTypeRepeater;
import '../../../models/contact.dart';
import '../../provision/frames.dart' show hex, maxAreaPaths, maxPathBytes;
import 'visit_text.dart';

/// A repeater the radio knows, by the first two bytes of its public key (its
/// hash on a path, ADR 0009).
class RepeaterChoice {
  const RepeaterChoice(this.name, this.prefix);

  final String name;

  /// 2 bytes.
  final Uint8List prefix;

  String get prefixHex => hex(prefix);
}

/// Hops in one area path: 32 bytes of path at 2 bytes a hop.
const int maxAreaHops = maxPathBytes ~/ 2;

/// The repeaters among [contacts], by name.
List<RepeaterChoice> repeaterChoices(Iterable<Contact> contacts) {
  final out = <RepeaterChoice>[
    for (final c in contacts)
      if (c.type == advTypeRepeater && c.publicKey.length >= 2)
        RepeaterChoice(c.name, Uint8List.fromList(c.publicKey.sublist(0, 2))),
  ];
  out.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  return out;
}

/// The area path through [chain], from the depot outward and ending with the
/// repeater that transmits the last hop: `0x40 | n` (2-byte hashes) then each
/// repeater's 2-byte prefix. A repeater in direct range of the depot alone is
/// `41 xxxx`.
Uint8List areaPathOf(List<RepeaterChoice> chain) {
  assert(chain.isNotEmpty && chain.length <= maxAreaHops);
  return Uint8List.fromList([
    0x40 | chain.length,
    for (final r in chain) ...r.prefix,
  ]);
}

List<String> _lines(String text) => [
  for (final l in text.split('\n'))
    if (l.trim().isNotEmpty) l.trim().toLowerCase(),
];

/// The hex field of a depot's area paths, one per line, with a picker that
/// builds one path from repeaters in order. [choices] are the radio's
/// repeaters.
class AreaPathField extends StatelessWidget {
  const AreaPathField({
    super.key,
    required this.controller,
    required this.choices,
    this.error,
  });

  final TextEditingController controller;
  final List<RepeaterChoice> choices;
  final String? error;

  Future<void> _pick(BuildContext context) async {
    final chain = await showDialog<List<RepeaterChoice>>(
      context: context,
      builder: (_) => _PickDialog(choices: choices),
    );
    if (chain == null || chain.isEmpty) return;
    final lines = _lines(controller.text);
    if (lines.length >= maxAreaPaths) return;
    controller.text = [...lines, hex(areaPathOf(chain))].join('\n');
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ListenableBuilder(
          listenable: controller,
          builder: (context, _) => TextField(
            key: const Key('depot-paths'),
            controller: controller,
            minLines: 2,
            maxLines: 6,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: VisitText.pathsTitle,
              hintText: VisitText.hexHint,
              helperText: VisitText.pathsHelp,
              helperMaxLines: 3,
              counterText: VisitText.pathsCount(
                _lines(controller.text).length,
                maxAreaPaths,
              ),
              errorText: error,
            ),
          ),
        ),
        if (choices.isNotEmpty)
          ListenableBuilder(
            listenable: controller,
            builder: (context, _) => TextButton(
              key: const Key('area-pick'),
              onPressed: _lines(controller.text).length >= maxAreaPaths
                  ? null
                  : () => _pick(context),
              child: const Text(VisitText.pickRepeaters),
            ),
          ),
      ],
    );
  }
}

/// Pick repeaters in order, from the depot outward; the last picked is the
/// one that transmits to everyone in earshot.
class _PickDialog extends StatefulWidget {
  const _PickDialog({required this.choices});

  final List<RepeaterChoice> choices;

  @override
  State<_PickDialog> createState() => _PickDialogState();
}

class _PickDialogState extends State<_PickDialog> {
  final List<RepeaterChoice> _chain = [];

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text(VisitText.pickTitle),
      content: SizedBox(
        width: 360,
        child: ListView(
          shrinkWrap: true,
          children: [
            const Text(VisitText.pickHelp),
            for (final (i, c) in widget.choices.indexed)
              CheckboxListTile(
                key: Key('area-choice-$i'),
                contentPadding: EdgeInsets.zero,
                title: Text(c.name),
                subtitle: Text(
                  _chain.contains(c)
                      ? '${_chain.indexOf(c) + 1}. ${c.prefixHex}'
                      : c.prefixHex,
                ),
                value: _chain.contains(c),
                onChanged: !_chain.contains(c) && _chain.length >= maxAreaHops
                    ? null
                    : (v) => setState(() {
                        if (v ?? false) {
                          _chain.add(c);
                        } else {
                          _chain.remove(c);
                        }
                      }),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const Key('area-pick-done'),
          onPressed: _chain.isEmpty
              ? null
              : () => Navigator.pop(context, [..._chain]),
          child: const Text(VisitText.add),
        ),
      ],
    );
  }
}
