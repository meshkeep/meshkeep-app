// Meshkeep: the last visit of a depot, as a panel on its entry.

import 'package:flutter/material.dart';

import 'visit.dart';
import 'visit_text.dart';

class VisitPanel extends StatelessWidget {
  const VisitPanel({super.key, required this.visit});

  final Map<String, Object?> visit;

  @override
  Widget build(BuildContext context) {
    final v = VisitView.fromJson(visit);
    final theme = Theme.of(context);
    Widget row(String k, String value, {Key? key}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 110, child: Text(k)),
          Expanded(child: Text(value, key: key)),
        ],
      ),
    );
    return Column(
      key: const Key('visit-panel'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (v.removed) Text(VisitText.removed, key: const Key('visit-removed')),
        if (v.pathsMatch == false)
          Text(
            VisitText.pathsDiffer,
            key: const Key('visit-paths-differ'),
            style: TextStyle(color: theme.colorScheme.error),
          ),
        if (v.firmware != null) row(VisitText.firmware, v.firmware!),
        if (v.faults != null)
          row(
            VisitText.faults,
            v.faults == 0 ? VisitText.none : '${v.faults}',
            key: const Key('visit-faults'),
          ),
        if (v.storeUsed != null)
          row(
            VisitText.store,
            VisitText.storeUsed(v.storeUsed!, v.storeBytes ?? 0),
            key: const Key('visit-store'),
          ),
        if (v.held != null)
          row(VisitText.held, '${v.held}', key: const Key('visit-held')),
        if (v.oldestHeldS != null)
          row(VisitText.oldest, VisitText.span(v.oldestHeldS!)),
        if (v.epoch != null)
          row(VisitText.epoch, '${v.epoch}', key: const Key('visit-epoch')),
        if (v.hasEspNow)
          row(
            VisitText.espnow,
            (v.espnow ?? 0) == 0
                ? VisitText.off
                : VisitText.on(v.espnowChannel ?? 1),
            key: const Key('visit-espnow'),
          ),
        if (!v.removed)
          row(
            VisitText.announcements,
            v.announcements.isEmpty
                ? VisitText.noAnnouncements
                : v.announcements.map(VisitText.announcement).join('\n'),
            key: const Key('visit-announcements'),
          ),
      ],
    );
  }
}
