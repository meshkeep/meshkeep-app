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

bool _isKeep(OutboxState s) =>
    !s.expired &&
    (s.kind == OutboxStateKind.stored || s.kind == OutboxStateKind.retired);

/// The keep mark from the logo (docs/brand/logo.svg), the Stored glyph.
class _KeepGlyph extends StatelessWidget {
  const _KeepGlyph({required this.size, required this.color});

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size.square(size),
    painter: _KeepPainter(color),
  );
}

class _KeepPainter extends CustomPainter {
  _KeepPainter(this.color);

  final Color color;

  // The mark spans x 192..832, y 246..794 in the logo's 1024 units.
  static Path _path() {
    Path pill(double x, double y, double w) => Path()
      ..moveTo(x, y)
      ..arcToPoint(Offset(x, y + 58), radius: const Radius.circular(29), clockwise: false)
      ..relativeLineTo(w, 0)
      ..arcToPoint(Offset(x + w, y), radius: const Radius.circular(29), clockwise: false)
      ..close();
    const r = Radius.circular(94);
    final body = Path()
      ..moveTo(192, 246)
      ..relativeLineTo(152, 0)
      ..relativeLineTo(0, 102)
      ..relativeLineTo(92, 0)
      ..lineTo(436, 246)
      ..relativeLineTo(152, 0)
      ..relativeLineTo(0, 102)
      ..relativeLineTo(92, 0)
      ..lineTo(680, 246)
      ..relativeLineTo(152, 0)
      ..relativeLineTo(0, 345)
      ..arcToPoint(const Offset(738, 685), radius: r)
      ..lineTo(453, 685)
      ..lineTo(296, 794)
      ..lineTo(296, 685)
      ..relativeLineTo(-10, 0)
      ..arcToPoint(const Offset(192, 591), radius: r)
      ..close();
    return Path.combine(
      PathOperation.difference,
      Path.combine(PathOperation.difference, body, pill(341, 452, 342)),
      pill(341, 555, 216),
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    final k = size.width / 640;
    canvas
      ..scale(k)
      ..translate(-192, -(246 - (640 - 548) / 2));
    canvas.drawPath(_path(), Paint()..color = color);
  }

  @override
  bool shouldRepaint(_KeepPainter old) => old.color != color;
}

/// A dashed rounded-rectangle outline.
class _DashedBorder extends CustomPainter {
  _DashedBorder(this.color, this.radius);

  final Color color;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    final rrect = RRect.fromRectAndRadius(
      (Offset.zero & size).deflate(0.75),
      Radius.circular(radius),
    );
    for (final m in (Path()..addRRect(rrect)).computeMetrics()) {
      for (var d = 0.0; d < m.length; d += 7) {
        canvas.drawPath(m.extractPath(d, d + 4), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBorder old) =>
      old.color != color || old.radius != radius;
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
    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_isKeep(state))
            _KeepGlyph(size: 16, color: c.ink)
          else
            Icon(_icon(state), size: 16, color: c.ink),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              color: c.ink,
              fontSize: 14,
              height: 18 / 14,
              fontWeight: FontWeight.w500,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
    if (state.expired) {
      return CustomPaint(
        painter: _DashedBorder(c.ink, 8),
        child: SizedBox(height: 28, child: content),
      );
    }
    return Container(
      height: 28,
      decoration: BoxDecoration(
        color: c.fill,
        border: Border.all(color: c.fill ?? c.ink, width: 1.5),
        borderRadius: BorderRadius.circular(8),
      ),
      child: content,
    );
  }
}
