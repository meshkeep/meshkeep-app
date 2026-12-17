// Meshkeep: the area path editor. Paths are picked from repeaters the
// connected radio knows, or typed as hex (meshkeep-spec docs/web-console.md,
// Area paths). At most 8 per depot.

import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../../connector/meshcore_protocol.dart' show advTypeRepeater;
import '../../../models/contact.dart';
import '../../provision/frames.dart'
    show hex, maxAreaPaths, maxPathBytes, parseAreaPath;
import 'visit_text.dart';

/// A repeater the radio holds a path to.
class RepeaterChoice {
  const RepeaterChoice(this.name, this.path);

  final String name;

  /// `path_len || path`.
  final Uint8List path;

  String get pathHex => hex(path);
}

/// The repeaters among [contacts] with a known path of at least one hop, by
/// name. The area path is the path as the radio holds it: the length byte
/// carries the hash size in its top two bits and the hop count below.
List<RepeaterChoice> repeaterChoices(Iterable<Contact> contacts) {
  final out = <RepeaterChoice>[];
  for (final c in contacts) {
    final hops = c.pathLength;
    final width = c.pathHashWidth;
    if (c.type != advTypeRepeater || hops < 1 || width < 1 || width > 4) {
      continue;
    }
    if (c.path.length != hops * width || c.path.length > maxPathBytes) continue;
    final bytes = Uint8List.fromList([((width - 1) << 6) | hops, ...c.path]);
    if (parseAreaPath(hex(bytes)) == null) continue;
    out.add(RepeaterChoice(c.name, bytes));
  }
  out.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  return out;
}

List<String> _lines(String text) => [
  for (final l in text.split('\n'))
    if (l.trim().isNotEmpty) l.trim().toLowerCase(),
];

/// The hex field of a depot's area paths with a picker over [choices]. The
/// text in [controller] is the paths, one per line.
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
    final lines = _lines(controller.text);
    final known = {for (final c in choices) c.pathHex};
    final kept = [
      for (final l in lines)
        if (!known.contains(l)) l,
    ];
    final picked = {
      for (final c in choices)
        if (lines.contains(c.pathHex)) c.pathHex,
    };
    final result = await showDialog<Set<String>>(
      context: context,
      builder: (_) =>
          _PickDialog(choices: choices, initial: picked, others: kept.length),
    );
    if (result == null) return;
    // Hand-typed lines stay in place; picked ones follow in the order shown.
    final next = [
      for (final l in lines)
        if (!known.contains(l) || result.contains(l)) l,
      for (final c in choices)
        if (result.contains(c.pathHex) && !lines.contains(c.pathHex)) c.pathHex,
    ];
    controller.text = next.join('\n');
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
              helperText:
                  '${VisitText.pathsCount(_lines(controller.text).length, maxAreaPaths)}. ${VisitText.hexHint}',
              errorText: error,
            ),
          ),
        ),
        if (choices.isNotEmpty)
          TextButton(
            key: const Key('area-pick'),
            onPressed: () => _pick(context),
            child: const Text(VisitText.pickRepeaters),
          ),
      ],
    );
  }
}

class _PickDialog extends StatefulWidget {
  const _PickDialog({
    required this.choices,
    required this.initial,
    required this.others,
  });

  final List<RepeaterChoice> choices;
  final Set<String> initial;

  /// Paths in the field that are not repeaters of this list.
  final int others;

  @override
  State<_PickDialog> createState() => _PickDialogState();
}

class _PickDialogState extends State<_PickDialog> {
  late final Set<String> _on = {...widget.initial};

  bool get _full => _on.length + widget.others >= maxAreaPaths;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(VisitText.pickTitle),
      content: SizedBox(
        width: 360,
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final (i, c) in widget.choices.indexed)
              CheckboxListTile(
                key: Key('area-choice-$i'),
                contentPadding: EdgeInsets.zero,
                title: Text(c.name),
                subtitle: Text(c.pathHex),
                value: _on.contains(c.pathHex),
                onChanged: !_on.contains(c.pathHex) && _full
                    ? null
                    : (v) => setState(() {
                        if (v ?? false) {
                          _on.add(c.pathHex);
                        } else {
                          _on.remove(c.pathHex);
                        }
                      }),
              ),
          ],
        ),
      ),
      actions: [
        Text(VisitText.pathsCount(_on.length + widget.others, maxAreaPaths)),
        TextButton(
          key: const Key('area-pick-done'),
          onPressed: () => Navigator.pop(context, _on),
          child: const Text(VisitText.done),
        ),
      ],
    );
  }
}
