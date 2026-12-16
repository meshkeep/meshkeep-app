// Meshkeep: the delivery-state chip under an own message
// (docs/brand/app-identity.md in meshkeep-spec). Icon and word together, so
// colour is never the only signal.

import 'package:flutter/material.dart';

import '../bridge/api/types.dart';

/// Ink and fill for one state, per brightness.
class _ChipColours {
  const _ChipColours(this.ink, [this.fill]);
  final Color ink;
  final Color? fill;
}

_ChipColours _colours(OutboxState s, bool dark) {
  if (s.expired) {
    return dark
        ? const _ChipColours(Color(0xFFBBAFBF))
        : const _ChipColours(Color(0xFF554A5A));
  }
  switch (s.kind) {
    case OutboxStateKind.queued:
      return dark
          ? const _ChipColours(Color(0xFFE3D7E6))
          : const _ChipColours(Color(0xFF4E4354));
    case OutboxStateKind.sent:
    case OutboxStateKind.checking:
      return dark
          ? const _ChipColours(Color(0xFFC9D5FF))
          : const _ChipColours(Color(0xFF24376A));
    case OutboxStateKind.waiting:
      return dark
          ? const _ChipColours(Color(0xFFFFD873))
          : const _ChipColours(Color(0xFF5C4100));
    case OutboxStateKind.stored:
    case OutboxStateKind.retired:
      return dark
          ? const _ChipColours(Color(0xFF003733), Color(0xFF8FD3CA))
          : const _ChipColours(Color(0xFFFFFFFF), Color(0xFF2E6A65));
    case OutboxStateKind.held:
      return dark
          ? const _ChipColours(Color(0xFF5E1131), Color(0xFFFFB0C8))
          : const _ChipColours(Color(0xFFFFFFFF), Color(0xFF8C1D4B));
    case OutboxStateKind.discarded:
      return dark
          ? const _ChipColours(Color(0xFFBBAFBF))
          : const _ChipColours(Color(0xFF554A5A));
  }
}

IconData _icon(OutboxState s) {
  if (s.expired) return Icons.close;
  switch (s.kind) {
    case OutboxStateKind.queued:
      return Icons.schedule;
    case OutboxStateKind.sent:
    case OutboxStateKind.checking:
      return Icons.check;
    case OutboxStateKind.waiting:
      return Icons.hourglass_empty;
    case OutboxStateKind.stored:
    case OutboxStateKind.retired:
      return Icons.inventory_2_outlined;
    case OutboxStateKind.held:
      return Icons.pause_circle_outline;
    case OutboxStateKind.discarded:
      return Icons.close;
  }
}

/// A 28 dp chip showing [label] for [state].
class MeshkeepStateChip extends StatelessWidget {
  const MeshkeepStateChip({super.key, required this.state, required this.label});

  final OutboxState state;
  final String label;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final c = _colours(state, dark);
    return Container(
      height: 28,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: c.fill,
        border: Border.all(color: c.fill ?? c.ink, width: 1.5),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(_icon(state), size: 16, color: c.ink),
          const SizedBox(width: 4),
          Text(
            label,
            style: Theme.of(context).textTheme.labelMedium?.copyWith(
              color: c.ink,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}
