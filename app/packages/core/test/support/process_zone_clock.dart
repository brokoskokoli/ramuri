import 'package:core/core.dart';
import 'package:core/fakes.dart';

/// [FakeClock], deren Versatz der Zone des Testprozesses folgt (`TZ`), wie die
/// Systemuhr der App. Für Tests, die die Tageszuordnung in der Prozesszone
/// prüfen (das Gate führt sie unter mehreren Zonen aus). Setzt ein Test
/// [utcOffset], gilt dieser feste Versatz wie bei [FakeClock].
class ProcessZoneClock extends FakeClock {
  ProcessZoneClock([DateTime? start]) : super(start ?? DateTime.utc(2026));

  Duration? _fixed;

  @override
  Duration get utcOffset => _fixed ?? now().toLocal().timeZoneOffset;

  @override
  set utcOffset(Duration d) => _fixed = d;

  @override
  Duration utcOffsetAt(DateTime at) =>
      _fixed ?? at.toUtc().toLocal().timeZoneOffset;
}

/// Uhr in der Zone des Prozesses, nur für die Zone (nicht für [Clock.now]).
final Clock processZone = ProcessZoneClock();
