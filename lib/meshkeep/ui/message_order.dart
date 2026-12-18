// Meshkeep: display order of the channel's messages. Messages are shown in
// the order they were sent, not the order they arrived, so a message fetched
// late from a depot slots into place.

import '../bridge/api/types.dart';
import '../bridge/api/view.dart';

/// A sender timestamp more than this far ahead of arrival is a bad clock.
const int maxFutureSkewSeconds = 24 * 60 * 60;

/// [items] with the message items ordered by sent time. Late arrivals slot
/// into place; non-message items keep their positions in the list.
///
/// A message's sent time is its sender timestamp (for the user's own message,
/// its local send time). When the sender's clock is more than 24 hours ahead
/// of arrival, or the timestamp is missing, arrival time is used instead.
/// Equal sent times keep arrival order, then compare by message id.
List<ViewItem> orderBySentTime(List<ViewItem> items) {
  final messageIndexes = <int>[
    for (var i = 0; i < items.length; i++)
      if (items[i].kind == ViewItemKind.message) i,
  ];
  if (messageIndexes.length < 2) return List.of(items);

  final ordered = <_Ordered>[
    for (final i in messageIndexes) _Ordered(items[i], i),
  ];
  ordered.sort(_compare);
  final result = List<ViewItem>.of(items);
  for (var i = 0; i < messageIndexes.length; i++) {
    result[messageIndexes[i]] = ordered[i].item;
  }
  return result;
}

class _Ordered {
  _Ordered(this.item, this.arrivalIndex);

  final ViewItem item;
  final int arrivalIndex;

  int get sentTime {
    final sender = item.senderTs;
    final received = item.received;
    if (sender == null) return received ?? 0;
    if (received != null && sender > received + maxFutureSkewSeconds) {
      return received;
    }
    return sender;
  }
}

int _compare(_Ordered a, _Ordered b) {
  var c = a.sentTime.compareTo(b.sentTime);
  if (c != 0) return c;
  // Arrival order: the received time, then the item's index in the list.
  final ar = a.item.received;
  final br = b.item.received;
  if (ar != null && br != null) {
    c = ar.compareTo(br);
    if (c != 0) return c;
  }
  c = a.arrivalIndex.compareTo(b.arrivalIndex);
  if (c != 0) return c;
  return _compareIds(a.item.id, b.item.id);
}

int _compareIds(MessageId? a, MessageId? b) {
  if (identical(a, b)) return 0;
  if (a == null) return -1;
  if (b == null) return 1;
  var c = _compareBytes(a.senderPrefix, b.senderPrefix);
  if (c != 0) return c;
  c = a.senderEpoch.compareTo(b.senderEpoch);
  if (c != 0) return c;
  c = a.sequence.compareTo(b.sequence);
  if (c != 0) return c;
  return _compareBytes(a.digest, b.digest);
}

int _compareBytes(List<int> a, List<int> b) {
  final n = a.length < b.length ? a.length : b.length;
  for (var i = 0; i < n; i++) {
    final c = a[i].compareTo(b[i]);
    if (c != 0) return c;
  }
  return a.length.compareTo(b.length);
}
