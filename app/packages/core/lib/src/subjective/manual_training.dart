import 'srpe.dart';
import 'subjective_limits.dart';

/// Art eines nachgetragenen Trainings (FR-0199). `other` ist „Sonstiges“ und
/// zählt nur für Belastung und Pausenende (OQ-0058). Die Kraftarten zählen nur
/// für die Belastung (DEC-0077), erkannt allein über [isStrength].
enum ManualTrainingKind {
  run('run'),
  other('other'),
  strengthLegs('strength_legs'),
  strengthUpper('strength_upper');

  const ManualTrainingKind(this.wire);

  /// Wert in Datenbank und Archiv.
  final String wire;

  /// Krafttraining („Kraft Beine/Hüfte“ oder „Kraft Oberkörper/Rumpf“). Die
  /// einzige Stelle, an der der Kern Krafttraining erkennt (DEC-0077).
  bool get isStrength => this == strengthLegs || this == strengthUpper;

  /// `null` bei unbekanntem Text.
  static ManualTrainingKind? fromWire(String? s) {
    for (final v in values) {
      if (v.wire == s) return v;
    }
    return null;
  }
}

/// Stufe beim Beintraining (PAR-238), nur bei [ManualTrainingKind.strengthLegs].
enum LegTrainingLevel {
  light,
  moderate,
  hard;

  /// Wert in Datenbank und Archiv.
  String get wire => name;

  /// `null` bei unbekanntem Text.
  static LegTrainingLevel? fromWire(String? s) {
    for (final v in values) {
      if (v.wire == s) return v;
    }
    return null;
  }
}

/// Ein nachgetragenes Training (FR-0199): Datum (Kalendertag), Art, Dauer, RPE,
/// bei „Kraft Beine/Hüfte“ die Stufe (PAR-238).
/// Es liegt in eigener Tabelle und erzeugt keine GPS-, VO₂max- oder Lauf-Werte.
class ManualTraining {
  /// [day] zählt nur mit Jahr, Monat und Tag (Kalendertag, ohne Zeitzone).
  /// [duration] muss ganze Sekunden und größer als 0 sein, [rpe] 0 bis 10; sonst
  /// [SubjectiveRangeError]. Dass der Tag nicht in der Zukunft liegt, prüft
  /// [requireNotAfter] (braucht die Uhr). [legLevel] ist genau bei
  /// [ManualTrainingKind.strengthLegs] gesetzt, sonst [ArgumentError].
  /// [hcAuto] (automatisch übernommen) gibt es nur mit [hcId], sonst
  /// [SubjectiveRangeError].
  ManualTraining({
    required DateTime day,
    required this.kind,
    required this.duration,
    required int rpe,
    this.legLevel,
    this.hcId,
    this.hcAuto = false,
  }) : day = DateTime.utc(day.year, day.month, day.day),
       rpe = checkRpe(rpe)! {
    if ((kind == ManualTrainingKind.strengthLegs) != (legLevel != null)) {
      throw ArgumentError.value(
        legLevel?.name,
        'legLevel',
        'genau bei strengthLegs gesetzt',
      );
    }
    if (duration.inMicroseconds <= 0 ||
        duration.inMicroseconds % Duration.microsecondsPerSecond != 0) {
      throw SubjectiveRangeError('duration');
    }
    if (hcId != null && hcId!.isEmpty) throw SubjectiveRangeError('hcId');
    if (hcAuto && hcId == null) throw SubjectiveRangeError('hcAuto');
  }

  /// Kalendertag als UTC-Mitternacht.
  final DateTime day;
  final ManualTrainingKind kind;
  final Duration duration;
  final int rpe;

  /// Stufe beim Beintraining (PAR-238); `null` bei allen anderen Arten.
  final LegTrainingLevel? legLevel;

  /// Health-Connect-ID der übernommenen Einheit (K62 F2); `null` bei selbst
  /// eingetragenen Trainings. Dieselbe Einheit wird nicht zweimal übernommen.
  final String? hcId;

  /// Automatisch aus Health Connect übernommen und seither nicht von Hand
  /// geändert (FR-0199); nur mit [hcId].
  final bool hcAuto;

  /// `JJJJ-MM-TT`.
  String get isoDay {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${day.year.toString().padLeft(4, '0')}-${two(day.month)}-${two(day.day)}';
  }

  /// Wirft [SubjectiveRangeError], wenn der Tag nach dem Kalendertag von
  /// [today] liegt.
  void requireNotAfter(DateTime today) {
    final t = DateTime.utc(today.year, today.month, today.day);
    if (day.isAfter(t)) throw SubjectiveRangeError('day');
  }

  /// sRPE aus Dauer und RPE; kein Umrechnungsfaktor (PAR-086 fehlt).
  SrpeLoad get srpe => SrpeLoad.compute(duration: duration, rpe: rpe);

  @override
  bool operator ==(Object other) =>
      other is ManualTraining &&
      other.day == day &&
      other.kind == kind &&
      other.duration == duration &&
      other.rpe == rpe &&
      other.legLevel == legLevel &&
      other.hcId == hcId &&
      other.hcAuto == hcAuto;

  @override
  int get hashCode =>
      Object.hash(day, kind, duration, rpe, legLevel, hcId, hcAuto);

  @override
  String toString() => 'ManualTraining(…)';
}

/// Gespeichertes nachgetragenes Training.
class StoredManualTraining {
  const StoredManualTraining({required this.id, required this.training});
  final int id;
  final ManualTraining training;
}
