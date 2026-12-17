// Meshkeep: the one hex encoder. Lower case, two digits per byte, no
// separators.

String hexOf(List<int> b) =>
    b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
