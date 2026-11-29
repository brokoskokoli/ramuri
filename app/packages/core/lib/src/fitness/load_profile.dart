import 'banister_trimp.dart';
import 'edwards_trimp.dart';
import 'fitness_parameters.dart';
import 'heart_rate_basis.dart';
import 'heart_rate_reserve.dart';

/// Belastungsprofil (FR-0197): welches TRIMP-Modell die Tageslast rechnet.
/// Start ist [edwards].
enum LoadProfile {
  edwards,
  banister;

  /// Gespeicherter Name; unbekannt oder `null` -> [edwards] (Start).
  static LoadProfile fromStorage(String? value) => values.firstWhere(
    (p) => p.name == value,
    orElse: () => LoadProfile.edwards,
  );
}

/// Warum ein Profil nicht anwendbar ist.
enum LoadProfileIssue {
  missingRestingHeartRate,
  missingCoefficients,

  /// Ruhepuls da, aber `r` nach FR-0060 nicht berechenbar (HFmax fehlt oder
  /// ist nicht über dem Ruhepuls, Reserve unter PAR-019): jeder TRIMP stünde
  /// auf „nicht verfügbar“.
  heartRateReserveUnusable,
}

/// Ergebnis der Profilauflösung: entweder ein [model] oder die [issues].
/// Es gibt keinen stillen Wechsel auf ein anderes Profil (FR-0197, OQ-0053):
/// Ist das gewählte Profil nicht anwendbar, steht das hier und die App zeigt
/// es an.
class LoadProfileResolution {
  const LoadProfileResolution._(this.profile, this.model, this.issues);

  final LoadProfile profile;

  /// Das anzuwendende Modell, `null` bei nicht anwendbarem Profil.
  final LoadModel? model;
  final List<LoadProfileIssue> issues;

  bool get applicable => model != null;
}

/// Wählt das Modell zum [requested] Profil. Edwards ist immer anwendbar (die
/// HFmax-Prüfung macht das Modell selbst); das Modell ist [edwards], die
/// aktive Variante von `loadModelFamily` (ADR-0004, NFR-0005). Banister nur
/// mit Ruhepuls UND Koeffizientenangabe, und nur, wenn `r` nach FR-0060 mit
/// [reserve] (aktive Variante von `heartRateReserveFamily`) berechenbar ist
/// (PAR-018, PAR-019 über [HeartRateReserveModel.check]); sonst nicht
/// anwendbar mit den fehlenden Angaben. Banister wird aus [coefficients]
/// gebaut, nie aus der Registry.
LoadProfileResolution resolveLoadProfile({
  required LoadProfile requested,
  required HeartRateBasis basis,
  required LoadCoefficients? coefficients,
  required FitnessParameters fitness,
  required LoadModel edwards,
  required HeartRateReserveModel reserve,
}) {
  switch (requested) {
    case LoadProfile.edwards:
      return LoadProfileResolution._(LoadProfile.edwards, edwards, const []);
    case LoadProfile.banister:
      final issues = [
        if (basis.usableRestingBpm == null)
          LoadProfileIssue.missingRestingHeartRate,
        if (coefficients == null) LoadProfileIssue.missingCoefficients,
        if (basis.usableRestingBpm != null &&
            reserve.check(basis, fitness) != null)
          LoadProfileIssue.heartRateReserveUnusable,
      ];
      if (issues.isNotEmpty) {
        return LoadProfileResolution._(LoadProfile.banister, null, issues);
      }
      return LoadProfileResolution._(
        LoadProfile.banister,
        BanisterTrimp(coefficients!),
        const [],
      );
  }
}
