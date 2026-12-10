import '../preprocessing/movement_time_processor.dart';
import '../recording/belt_track.dart';

/// [spans] auf `[from, to]` beschnitten; was ganz außerhalb liegt, entfällt.
List<TimeSpan> clipSpans(List<TimeSpan> spans, DateTime from, DateTime to) => [
  for (final s in spans)
    if (s.end.isAfter(from) && s.start.isBefore(to))
      TimeSpan(
        start: s.start.isBefore(from) ? from : s.start,
        end: s.end.isAfter(to) ? to : s.end,
      ),
];

/// [base] ohne die (nach Beginn sortierten) Spannen [cut]; leere Reste
/// entfallen.
List<TimeSpan> subtractSpans(List<TimeSpan> base, List<TimeSpan> cut) {
  final out = <TimeSpan>[];
  for (final b in base) {
    var cursor = b.start;
    for (final c in cut) {
      if (!c.end.isAfter(cursor) || !c.start.isBefore(b.end)) continue;
      if (c.start.isAfter(cursor)) {
        out.add(TimeSpan(start: cursor, end: c.start));
      }
      if (c.end.isAfter(cursor)) cursor = c.end;
    }
    if (b.end.isAfter(cursor)) out.add(TimeSpan(start: cursor, end: b.end));
  }
  return out;
}

/// Einschwingzeit eines Bandlaufs (PAR-011) am Beginn jedes bewegten Stücks
/// (Start, Fortsetzen nach Pause, jede Änderung von Geschwindigkeit oder
/// Steigung).
List<TimeSpan> beltSettlingSpans(BeltTrack belt, Duration settle) => [
  for (final p in belt.constantPhases)
    TimeSpan(
      start: p.span.start,
      end: p.span.start.add(settle).isAfter(p.span.end)
          ? p.span.end
          : p.span.start.add(settle),
    ),
];
