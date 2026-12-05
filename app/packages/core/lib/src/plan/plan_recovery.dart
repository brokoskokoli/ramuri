import '../../ports/storage_plan.dart' show PlanRepository, PlanVersionRecord;
import '../../ports/storage_settings.dart';
import '../readiness/readiness_explanation.dart' show ReadinessDirection;
import '../readiness/readiness_model.dart' show readinessBandOf;
import '../readiness/readiness_result.dart';
import '../subjective/leg_feeling.dart';
import '../subjective/manual_training.dart' show LegTrainingLevel;
import 'leg_rest.dart';
import 'plan_unit.dart';
import 'plan_warning.dart' show WarningHeld;
import 'weekly_time.dart' show planDay;

/// Plananpassung an Erholung (FR-0216, K61): ob Gesundheitsdaten den Plan
/// verändern. Vorgabe ist [fixed].
enum PlanAdaptationMode {
  /// Gesundheitsdaten werden erhoben und angezeigt, ändern den Plan aber nicht.
  fixed('fixed'),

  /// Zusätzlich gilt die Lockerung nach PAR-173 ([applyRecoveryEase]).
  adaptive('adaptive');

  const PlanAdaptationMode(this.storageValue);

  /// Wert in den Einstellungen ([planAdaptationKey]).
  final String storageValue;

  /// Nur der gespeicherte Wert `adaptive` ergibt [adaptive]; fehlt der
  /// Eintrag oder ist er unbekannt, gilt [fixed] (fail-closed: ohne
  /// ausdrückliche Wahl ändern Gesundheitsdaten den Plan nicht).
  static PlanAdaptationMode fromStorage(String? value) =>
      value == adaptive.storageValue ? adaptive : fixed;
}

/// Schlüssel in `settings` für [PlanAdaptationMode] (FR-0216): `fixed` oder
/// `adaptive`; fehlt der Eintrag, gilt `fixed`. Nutzereinstellung: kommt ins
/// Archiv, „Alles löschen“ leert sie mit den Einstellungen.
const String planAdaptationKey = 'plan.adaptation';

/// Port: Schalter „Plananpassung an Erholung“ lesen und setzen.
abstract interface class PlanAdaptationStore {
  Future<PlanAdaptationMode> read();

  Future<void> set(PlanAdaptationMode mode, {required DateTime at});
}

/// [PlanAdaptationStore] in [SettingsStore] unter [planAdaptationKey].
class SettingsPlanAdaptationStore implements PlanAdaptationStore {
  const SettingsPlanAdaptationStore(this._settings);

  final SettingsStore _settings;

  @override
  Future<PlanAdaptationMode> read() async =>
      PlanAdaptationMode.fromStorage(await _settings.get(planAdaptationKey));

  @override
  Future<void> set(PlanAdaptationMode mode, {required DateTime at}) =>
      _settings.set(planAdaptationKey, mode.storageValue, at: at);
}

/// Grund-Code ([PlanVersionDraft.reason]) einer Fassung, in der eine
/// intensive Einheit wegen eines niedrigen Readiness-Werts locker wurde
/// (PAR-173). Auslöser ist `feedback` (kein eigener Auslöser im Schema).
const String planReasonReadiness = 'readiness';

/// Grund-Code der Fassung nach dem Wechsel auf „fix“, wenn die Lockerung von
/// heute dadurch entfällt.
const String planReasonAdaptationFixed = 'adaptationFixed';

/// Grund-Code einer Fassung, in der eine harte Einheit an einem Abstandstag
/// nach Beintraining locker wurde oder zurückkam (PAR-241, FR-0224).
const String planReasonLegTraining = 'legTraining';

/// Grund-Code einer Fassung, in der die harte Einheit von heute nach der
/// Morgenfrage „Beine“ locker wurde oder zurückkam (PAR-244, FR-0225).
const String planReasonLegFeeling = 'legFeeling';

/// PAR-244: Ab dieser Stufe der Morgenfrage „Beine“ (PAR-243) erscheint ein
/// Hinweis (4, „schlechter als sonst“).
const int legFeelingHintLevel = 4;

/// PAR-244: Ab dieser Stufe wird bei „adaptiv“ die harte Einheit des Tages
/// locker (5, „viel schlechter als sonst“).
const int legFeelingEaseLevel = 5;

/// Lockert die Angabe [f] der Morgenfrage „Beine“ die harte Einheit ihres
/// Tages (PAR-244, Stufe 5)? Ohne Angabe nie.
bool legFeelingEases(LegFeeling? f) =>
    f != null && f.level >= legFeelingEaseLevel;

/// Schlüssel im `summary` einer Fassung: die Einheiten, die die Lockerung
/// nach PAR-173 ersetzt hat ([RecoveryEased]), ab dem Montag der Woche von
/// „heute“. Fehlt er, hat die Fassung nichts gelockert.
const String planRecoveryKey = 'recoveryEased';

/// Readiness eines Tags, so wie die Planregel sie braucht (PAR-173). Kein
/// Messwert, nur Band und die Faktoren der Erklärung (FR-0117).
class PlanReadinessDay {
  const PlanReadinessDay({
    required this.day,
    required this.band,
    this.drivers = const [],
  });

  /// Aus einem Wert 0 bis 100 (Band nach FR-0116).
  PlanReadinessDay.number({
    required DateTime day,
    required int value,
    List<ReadinessFactorId> drivers = const [],
  }) : this(day: day, band: readinessBandOf(value), drivers: drivers);

  /// Aus dem Ergebnis des Modells für [day]. Ohne Zahl (eingeschränkte
  /// Einschätzung, unzureichende Daten) ohne Band: wirkt nicht.
  factory PlanReadinessDay.of(DateTime day, ReadinessResult r) =>
      PlanReadinessDay(
        day: day,
        band: r.state == ReadinessState.number ? r.band : null,
        drivers: [
          for (final d in r.explanation.drivers)
            if (d.direction == ReadinessDirection.lower) d.id,
        ],
      );

  /// Kalendertag des Werts.
  final DateTime day;

  /// `null`: keine Zahl.
  final ReadinessBand? band;

  /// Faktoren, die den Wert gesenkt haben, wichtigster zuerst (FR-0117).
  final List<ReadinessFactorId> drivers;

  /// Band „Erhöhte Belastung“ oder „Erholung empfohlen“ (PAR-173).
  bool get eases =>
      band == ReadinessBand.elevatedLoad ||
      band == ReadinessBand.recoveryAdvised;
}

/// Ursache einer Lockerung ([RecoveryEased.cause]).
enum RecoveryEaseCause {
  /// Niedrige Readiness (PAR-173); wird für den Tag gehalten.
  readiness,

  /// Abstandstag nach Beintraining (PAR-241); wird bei jeder Rechnung aus
  /// den Nachträgen neu bestimmt, nicht gehalten.
  legTraining,

  /// Morgenfrage „Beine“ mit Stufe 5 für heute (PAR-244); wird wie
  /// [legTraining] bei jeder Rechnung neu bestimmt, nicht gehalten.
  legFeeling,
}

/// Eine gelockerte Einheit: ihr Stand vor der Lockerung ([unit], gleiche
/// Felder wie beim Warnsignal), die Ursache und die Begründung: bei
/// [RecoveryEaseCause.readiness] Band und Faktoren (FR-0117), bei
/// [RecoveryEaseCause.legTraining] Tag und Stufe des Beintrainings
/// ([leg], keine Messwerte), bei [RecoveryEaseCause.legFeeling] nur die
/// angegebene Stufe ([feeling]).
class RecoveryEased {
  const RecoveryEased({
    required this.unit,
    required ReadinessBand this.band,
    this.drivers = const [],
  }) : cause = RecoveryEaseCause.readiness,
       leg = null,
       feeling = null;

  /// Lockerung nach PAR-241 an einem Abstandstag (PAR-239).
  const RecoveryEased.legTraining({
    required this.unit,
    required LegRestCause this.leg,
  }) : cause = RecoveryEaseCause.legTraining,
       band = null,
       drivers = const [],
       feeling = null;

  /// Lockerung nach PAR-244: Morgenfrage „Beine“ mit Stufe 5 am Tag der
  /// Einheit.
  const RecoveryEased.legFeeling({
    required this.unit,
    required LegFeeling this.feeling,
  }) : cause = RecoveryEaseCause.legFeeling,
       band = null,
       drivers = const [],
       leg = null;

  final WarningHeld unit;
  final RecoveryEaseCause cause;

  /// Nur bei [RecoveryEaseCause.readiness].
  final ReadinessBand? band;
  final List<ReadinessFactorId> drivers;

  /// Nur bei [RecoveryEaseCause.legTraining].
  final LegRestCause? leg;

  /// Nur bei [RecoveryEaseCause.legFeeling].
  final LegFeeling? feeling;

  DateTime get day => unit.day;

  Map<String, Object?> toJson() => {
    ...unit.toJson(),
    'cause': cause.name,
    if (band case final b?) 'band': b.name,
    if (cause == RecoveryEaseCause.readiness)
      'drivers': [for (final d in drivers) d.name],
    if (leg case final l?) ...{
      'legDay': _isoDay(l.trainingDay),
      'legLevel': l.level.wire,
    },
    if (feeling case final f?) 'legFeeling': f.level,
  };

  /// Fehlt `cause` (ältere Fassungen), gilt [RecoveryEaseCause.readiness].
  static RecoveryEased? fromJson(Object? json) {
    final unit = WarningHeld.fromJson(json);
    if (unit == null || json is! Map) return null;
    final rawCause = json['cause'];
    final cause = rawCause == null
        ? RecoveryEaseCause.readiness
        : RecoveryEaseCause.values.asNameMap()[rawCause];
    switch (cause) {
      case null:
        return null;
      case RecoveryEaseCause.legTraining:
        final day = _parseIsoDay(json['legDay']);
        final level = LegTrainingLevel.fromWire(json['legLevel'] as String?);
        if (day == null || level == null) return null;
        return RecoveryEased.legTraining(
          unit: unit,
          leg: LegRestCause(trainingDay: day, level: level),
        );
      case RecoveryEaseCause.legFeeling:
        final raw = json['legFeeling'];
        final feeling = LegFeeling.fromLevel(raw is int ? raw : null);
        if (feeling == null) return null;
        return RecoveryEased.legFeeling(unit: unit, feeling: feeling);
      case RecoveryEaseCause.readiness:
        final band = ReadinessBand.values.asNameMap()[json['band']];
        if (band == null) return null;
        final raw = json['drivers'];
        final ids = ReadinessFactorId.values.asNameMap();
        return RecoveryEased(
          unit: unit,
          band: band,
          drivers: raw is List ? [for (final d in raw) ?ids[d]] : const [],
        );
    }
  }
}

String _isoDay(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

DateTime? _parseIsoDay(Object? v) {
  if (v is! String) return null;
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(v);
  if (m == null) return null;
  return DateTime.utc(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
}

/// Die gelockerten Einheiten aus dem `summary` einer Fassung; leer, wenn sie
/// nichts gelockert hat. Unlesbare Einträge entfallen.
List<RecoveryEased> recoveryEasedFromSummary(Map<String, Object?> summary) {
  final raw = summary[planRecoveryKey];
  if (raw is! List) return const [];
  return [for (final e in raw) ?RecoveryEased.fromJson(e)];
}

/// Begründung einer nicht gehaltenen Lockerung, die beim Vergleich zweier
/// Fassungen zählt: bei [RecoveryEaseCause.legTraining] Tag und Stufe des
/// Beintrainings ([LegRestCause]), bei [RecoveryEaseCause.legFeeling] die
/// Stufe der Angabe. Bei [RecoveryEaseCause.readiness] `null`: Diese
/// Lockerung wird gehalten, Band und Faktoren bleiben die der Fassung, die
/// sie angelegt hat.
Object? _easeDetail(RecoveryEased e) => switch (e.cause) {
  RecoveryEaseCause.readiness => null,
  RecoveryEaseCause.legTraining => e.leg,
  RecoveryEaseCause.legFeeling => e.feeling?.level,
};

/// Schlüssel einer Lockerung für den Vergleich: Tag, Ursache und
/// Begründung ([_easeDetail]).
(DateTime, RecoveryEaseCause, Object?) _easeKey(RecoveryEased e) =>
    (planDay(e.day), e.cause, _easeDetail(e));

/// Die Lockerungen, die [version] neu angelegt hat (FR-0224, PAR-241 Text 3,
/// PAR-173 „mit Begründung“): Tag ab `validFrom` der Fassung, und [previous]
/// (die Fassung davor, nach Anlage geordnet) trägt an diesem Tag keine
/// Lockerung mit derselben Ursache und derselben Begründung ([_easeDetail]:
/// ein geänderter Tag oder eine geänderte Stufe des Beintrainings ist eine
/// neue Begründung). Ohne [previous] sind alle Lockerungen ab `validFrom` neu.
/// Vergleicht allgemein, nicht einzelne Ursachen. Reihenfolge wie im
/// `summary` von [version].
List<RecoveryEased> newRecoveryEased(
  PlanVersionRecord version,
  PlanVersionRecord? previous,
) {
  final from = planDay(version.validFrom);
  final before = previous == null
      ? const <(DateTime, RecoveryEaseCause, Object?)>{}
      : {
          for (final e in recoveryEasedFromSummary(previous.summary))
            _easeKey(e),
        };
  return [
    for (final e in recoveryEasedFromSummary(version.summary))
      if (!planDay(e.day).isBefore(from) && !before.contains(_easeKey(e))) e,
  ];
}

/// Ändert sich ab [today] nur die Begründung einer nicht gehaltenen
/// Lockerung (PAR-241: Tag oder Stufe des Beintrainings)? Wahr, wenn ein Tag
/// ab [today] in [before] (neueste Fassung) und in [after] (neue Rechnung)
/// mit derselben Ursache gelockert ist, die Begründung ([_easeDetail]) aber
/// abweicht. Dann schreibt `recalculatePlan` eine Fassung, auch wenn die
/// Einheiten gleich bleiben. Gleiche Tage, Ursachen und Begründungen ergeben
/// `false`; ebenso Tage, die nur in einer der beiden Listen liegen (dann
/// ändern sich die Einheiten selbst). Gehaltene Lockerungen (PAR-173) zählen
/// nicht.
bool easeReasonChanged({
  required List<RecoveryEased> before,
  required List<RecoveryEased> after,
  required DateTime today,
}) {
  final todayDay = planDay(today);
  Map<(DateTime, RecoveryEaseCause), Object?> byDay(List<RecoveryEased> l) => {
    for (final e in l)
      if (e.cause != RecoveryEaseCause.readiness &&
          !planDay(e.day).isBefore(todayDay))
        (planDay(e.day), e.cause): _easeDetail(e),
  };
  final old = byDay(before);
  for (final MapEntry(:key, :value) in byDay(after).entries) {
    if (old.containsKey(key) && old[key] != value) return true;
  }
  return false;
}

/// Kann die Lockerung [u] treffen? Geplant intensiv nach PAR-058 (Intervalle,
/// Tempodauerlauf, progressiver Lauf; der lange Lauf zählt nur für den
/// Abstand), offen (ohne Lauf) und ohne vom Nutzer festgelegte Art
/// (ADR-0010).
bool recoveryEasable(PlanUnit u) =>
    u.isHard && u.runId == null && !u.fixed.keepsKind;

/// Ergebnis von [applyRecoveryEase].
class RecoveryEaseResult {
  const RecoveryEaseResult(this.units, this.eased);

  final List<PlanUnit> units;

  /// Alle heute geltenden Lockerungen (gehaltene und neue), nach Tag.
  final List<RecoveryEased> eased;
}

/// Lockerung nach PAR-173 und PAR-241 über [units] (eine Rechnung ohne
/// Lockerung, Tag ab [today]):
///
/// * Nur bei [PlanAdaptationMode.adaptive]; bei „fix“ bleiben die Einheiten
///   unverändert, gehaltene Lockerungen ab heute entfallen.
/// * Eine Einheit nach [recoveryEasable] wird mit [ease] locker, wenn für
///   genau ihren Tag ein Wert in [readiness] liegt, der [PlanReadinessDay.eases]
///   erfüllt. Werte anderer Tage zählen nicht (nichts vorgezogen oder
///   übertragen). Ein hoher Wert ändert nichts.
/// * Eine Lockerung aus [held] (frühere Fassung, nur Ursache
///   [RecoveryEaseCause.readiness]) für den Tag bleibt, auch wenn der Wert
///   inzwischen besser ist: ein hoher Wert erhöht nie.
/// * PAR-241: Ist ihr Tag ein Abstandstag in [legRest] ([legRestDays]), wird
///   sie ebenso locker, Ursache [RecoveryEaseCause.legTraining]. Diese
///   Lockerung wird nicht gehalten: Der Aufrufer bestimmt [legRest] bei jeder
///   Rechnung neu.
/// * PAR-244: Ist [legFeeling] die Angabe der Morgenfrage „Beine“ für
///   [today] mit Stufe 5 ([legFeelingEases]), wird die Einheit von heute
///   ebenso locker, Ursache [RecoveryEaseCause.legFeeling]. Nur der Tag der
///   Angabe zählt; nicht gehalten, der Aufrufer liest die Angabe bei jeder
///   Rechnung neu.
///
/// Fallen mehrere Ursachen auf denselben Tag, wird einmal gelockert. Vorrang
/// hat die Readiness (gehalten oder fällig), dann das Beintraining, dann die
/// Morgenfrage.
///
/// Das Warnsignal legt der Aufrufer danach darüber (Vorrang, K58).
RecoveryEaseResult applyRecoveryEase({
  required List<PlanUnit> units,
  required DateTime today,
  required PlanAdaptationMode mode,
  required PlanUnit Function(PlanUnit hard) ease,
  Iterable<PlanReadinessDay> readiness = const [],
  List<RecoveryEased> held = const [],
  Map<DateTime, LegRestDay> legRest = const {},
  LegFeeling? legFeeling,
}) {
  if (mode != PlanAdaptationMode.adaptive) {
    return RecoveryEaseResult(units, const []);
  }
  final todayDay = planDay(today);
  final heldByDay = {
    for (final h in held)
      if (h.cause == RecoveryEaseCause.readiness && !h.day.isBefore(todayDay))
        h.day: h,
  };
  final lowByDay = {
    for (final r in readiness)
      if (r.eases) planDay(r.day): r,
  };
  final eased = <RecoveryEased>[];
  final out = <PlanUnit>[];
  for (final u in units) {
    final day = planDay(u.day);
    if (day.isBefore(todayDay) || !recoveryEasable(u)) {
      out.add(u);
      continue;
    }
    final h = heldByDay[day];
    final low = lowByDay[day];
    final leg = legRest[day];
    final before = WarningHeld(
      day: day,
      kind: u.kind,
      fixed: u.fixed,
      pinned: u.pinned,
      minutes: u.minutes,
      segments: u.segments,
    );
    final RecoveryEased entry;
    if (h != null) {
      entry = RecoveryEased(unit: before, band: h.band!, drivers: h.drivers);
    } else if (low != null) {
      entry = RecoveryEased(
        unit: before,
        band: low.band!,
        drivers: low.drivers,
      );
    } else if (leg != null) {
      entry = RecoveryEased.legTraining(unit: before, leg: leg.cause);
    } else if (day == todayDay && legFeelingEases(legFeeling)) {
      entry = RecoveryEased.legFeeling(unit: before, feeling: legFeeling!);
    } else {
      out.add(u);
      continue;
    }
    out.add(ease(u));
    eased.add(entry);
  }
  return RecoveryEaseResult(out, eased);
}

/// Stellt in [units] (gespeicherter Plan) die Einheiten der Lockerungen
/// [eased] wieder her (Art, Dauer, Abschnitte vor der Lockerung), damit die
/// Rechnung von der Fassung ohne Lockerung ausgeht. Nur offene lockere
/// Einheiten ohne Festlegung des Nutzers: Was der Nutzer danach festgelegt
/// hat, gilt weiter (ADR-0010).
List<PlanUnit> restoreRecoveryEased(
  List<PlanUnit> units,
  List<RecoveryEased> eased,
) {
  final byDay = {for (final e in eased) e.day: e.unit};
  return [
    for (final u in units)
      if (byDay[planDay(u.day)] case final h?
          when u.kind == PlanUnitKind.easy &&
              u.runId == null &&
              u.fixed == PlanUnitFixed.none)
        PlanUnit(
          id: u.id,
          day: u.day,
          kind: h.kind,
          phase: u.phase,
          weekIndex: u.weekIndex,
          minutes: h.minutes,
          segments: h.segments,
          pinned: u.pinned,
          fixed: h.fixed,
          method: u.method,
          methodVersion: u.methodVersion,
        )
      else
        u,
  ];
}

/// Ändern sich die nicht gehaltenen Lockerungen (Beintraining PAR-241,
/// Morgenfrage „Beine“ PAR-244) ab [today]? Vergleicht Tag und Ursache der
/// Lockerungen mit Ursache [RecoveryEaseCause.legTraining] oder
/// [RecoveryEaseCause.legFeeling] in [eased] (neueste Fassung) mit denen, die
/// nach [legRest] und [legFeeling] (Angabe für [today]) gelten müssten:
/// offene harte Einheit ([recoveryEasable]) nach dem Wiederherstellen
/// ([restoreRecoveryEased]), ohne Lockerung nach PAR-173 am selben Tag; am
/// selben Tag geht das Beintraining der Morgenfrage vor. [units] ist der
/// gespeicherte Plan. Neben dem Tag zählt die Begründung ([_easeDetail]):
/// Bleibt ein Tag gelockert, ändert sich aber Tag oder Stufe des
/// Beintrainings, ist das eine Änderung (PAR-241).
///
/// Ergebnis: die Ursache, deren Tage oder Begründungen sich ändern, bei
/// beiden [RecoveryEaseCause.legTraining]; `null`, wenn alles passt.
RecoveryEaseCause? selfReportEaseChange({
  required List<PlanUnit> units,
  required List<RecoveryEased> eased,
  required Map<DateTime, LegRestDay> legRest,
  LegFeeling? legFeeling,
  required DateTime today,
}) {
  final todayDay = planDay(today);
  bool selfReport(RecoveryEased e) =>
      e.cause == RecoveryEaseCause.legTraining ||
      e.cause == RecoveryEaseCause.legFeeling;
  final fromToday = [
    for (final e in eased)
      if (!e.day.isBefore(todayDay)) e,
  ];
  final current = {
    for (final e in fromToday)
      if (selfReport(e)) _easeKey(e),
  };
  final readinessDays = {
    for (final e in fromToday)
      if (e.cause == RecoveryEaseCause.readiness) e.day,
  };
  final restored = restoreRecoveryEased(
    [
      for (final u in units)
        if (!planDay(u.day).isBefore(todayDay)) u,
    ],
    [
      for (final e in fromToday)
        if (selfReport(e)) e,
    ],
  );
  final wanted = <(DateTime, RecoveryEaseCause, Object?)>{};
  for (final u in restored) {
    final day = planDay(u.day);
    if (readinessDays.contains(day) || !recoveryEasable(u)) continue;
    if (legRest[day] case final rest?) {
      wanted.add((day, RecoveryEaseCause.legTraining, rest.cause));
    } else if (day == todayDay && legFeelingEases(legFeeling)) {
      wanted.add((day, RecoveryEaseCause.legFeeling, legFeeling!.level));
    }
  }
  final changed = {
    ...current.difference(wanted),
    ...wanted.difference(current),
  };
  if (changed.isEmpty) return null;
  return changed.any((c) => c.$2 == RecoveryEaseCause.legTraining)
      ? RecoveryEaseCause.legTraining
      : RecoveryEaseCause.legFeeling;
}

/// Ergebnis beim Lesen der Angabe der Morgenfrage „Beine“ (PAR-244): gelesen
/// ([feeling], `null` = keine Angabe) oder Lesefehler ([failed]). Ein
/// Lesefehler ist keine Änderung der Angabe (FR-0225). Enthält nie den
/// Fehler selbst; Selbstangabe: nie loggen.
final class LegFeelingRead {
  /// Gelesen; `null` heißt: für den Tag ist nichts angegeben.
  const LegFeelingRead(this.feeling) : failed = false;

  /// Das Lesen ist gescheitert.
  const LegFeelingRead.failed() : feeling = null, failed = true;

  /// Liest mit [read]; jede Ausnahme ergibt [LegFeelingRead.failed].
  static Future<LegFeelingRead> of(Future<LegFeeling?> Function() read) async {
    try {
      return LegFeelingRead(await read());
    } on Object {
      return const LegFeelingRead.failed();
    }
  }

  final LegFeeling? feeling;
  final bool failed;
}

/// Stufe der Lockerung nach PAR-244 für [today] in [eased] (Ursache
/// [RecoveryEaseCause.legFeeling]); ohne sie `null`.
LegFeeling? heldLegFeeling(Iterable<RecoveryEased> eased, DateTime today) {
  final day = planDay(today);
  for (final e in eased) {
    if (e.cause == RecoveryEaseCause.legFeeling && planDay(e.day) == day) {
      return e.feeling;
    }
  }
  return null;
}

/// Angabe, mit der eine Fassung am Ortstag [today] rechnet (PAR-244): das
/// Gelesene aus [read]. Bei einem Lesefehler gilt die Stufe der Lockerung
/// nach PAR-244 für [today] in der neuesten Fassung von [plans]
/// ([heldLegFeeling]); ohne sie `null` (wie ohne Angabe). So bleibt eine
/// bestehende Lockerung, und es entsteht keine neue. Die Lockerung selbst
/// bestimmt weiter [applyRecoveryEase].
Future<LegFeeling?> legFeelingForVersion(
  LegFeelingRead read,
  PlanRepository plans,
  DateTime today,
) async {
  if (!read.failed) return read.feeling;
  final history = await plans.history();
  if (history.isEmpty) return null;
  return heldLegFeeling(recoveryEasedFromSummary(history.last.summary), today);
}

/// Ändern sich die nicht gehaltenen Lockerungen ab [today]
/// ([selfReportEaseChange])?
bool legEaseChanged({
  required List<PlanUnit> units,
  required List<RecoveryEased> eased,
  required Map<DateTime, LegRestDay> legRest,
  LegFeeling? legFeeling,
  required DateTime today,
}) =>
    selfReportEaseChange(
      units: units,
      eased: eased,
      legRest: legRest,
      legFeeling: legFeeling,
      today: today,
    ) !=
    null;

/// Empfehlung bei „fix“ (FR-0216, PAR-173): Der Plan bleibt, aber die App
/// empfiehlt für heute einen lockeren Lauf, wenn bei „adaptiv“ genau diese
/// Einheit gelockert würde: offene harte Einheit [unit] von [today]
/// ([recoveryEasable]) und ein Wert von [today] in einem Band nach
/// [PlanReadinessDay.eases]. Bei „adaptiv“ nie (dort lockert der Plan selbst),
/// ohne Wert, mit dem Wert eines anderen Tags oder ohne Zahl nicht.
bool recoveryRecommendsEasy({
  required PlanAdaptationMode mode,
  required PlanReadinessDay? readiness,
  required PlanUnit? unit,
  required DateTime today,
}) {
  if (mode != PlanAdaptationMode.fixed) return false;
  if (readiness == null || unit == null || !readiness.eases) return false;
  final day = planDay(today);
  return planDay(readiness.day) == day &&
      planDay(unit.day) == day &&
      recoveryEasable(unit);
}
