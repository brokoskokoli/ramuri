import 'package:core/core.dart';
import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/ui.dart';

/// Karte „Kamera-Bildverarbeitung (Diagnose)“ auf den Entwicklereinstellungen
/// (FR-0217, nur Entwicklermodus): fünf Diagnose-Schalter, ohne gespeicherte
/// Einstellung auf dem Standard ([ppgCameraDiagnosticsDefault]); unter einem
/// abweichenden Schalter der Hinweis „Abweicht vom Standard“, darunter
/// „Auf Standard zurücksetzen“ und der Hinweis. Sie wirken im Entwicklermodus
/// auf Tages- und Ruhepulsmessung ([ppgCameraDiagnosticsFor]), nur soweit die
/// Kamera sie anbietet (ADR-0011). Geräteeinstellung wie die Kamerawahl.
class PpgCameraDiagnosticsSection extends StatefulWidget {
  const PpgCameraDiagnosticsSection({super.key, required this.store});

  final PpgCameraDiagnosticsStore store;

  /// Schlüssel eines Schalters (Tests, E2E).
  static Key switchKey(PpgCameraDiagnostic d) => Key('dev_ppg_diag_${d.wire}');

  /// Schlüssel des Hinweises „Abweicht vom Standard“ unter einem Schalter.
  static Key differsKey(PpgCameraDiagnostic d) =>
      Key('dev_ppg_diag_differs_${d.wire}');

  /// Schlüssel der Schaltfläche „Auf Standard zurücksetzen“.
  static const resetKey = Key('dev_ppg_diag_reset');

  @override
  State<PpgCameraDiagnosticsSection> createState() =>
      _PpgCameraDiagnosticsSectionState();
}

class _PpgCameraDiagnosticsSectionState
    extends State<PpgCameraDiagnosticsSection> {
  /// `null`, bis die Schalter gelesen sind.
  Set<PpgCameraDiagnostic>? _on;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    Set<PpgCameraDiagnostic> on;
    try {
      on = await widget.store.read();
    } catch (_) {
      on = ppgCameraDiagnosticsDefault; // Nicht lesbar: wie der Standard.
    }
    if (!mounted) return;
    setState(() => _on = on);
  }

  /// Liest die Schalter neu, z. B. nach einem gescheiterten Zurücksetzen.
  /// Anders als [_load] bleibt bei einem Lesefehler die bisherige Anzeige
  /// (kein Rückfall auf den Standard, keine weitere Meldung).
  Future<void> _reload() async {
    final Set<PpgCameraDiagnostic> on;
    try {
      on = await widget.store.read();
    } catch (_) {
      return;
    }
    if (!mounted) return;
    setState(() => _on = on);
  }

  /// Speichert den Schalter. Scheitert das Speichern, erscheint
  /// `settingsSaveFailed` (ohne Werte, SEC-0009) und der Schalter zeigt
  /// weiter den gespeicherten Stand.
  Future<void> _set(PpgCameraDiagnostic d, bool value) async {
    final messenger = ScaffoldMessenger.of(context);
    final failed = AppLocalizations.of(context).settingsSaveFailed;
    try {
      await widget.store.set(d, on: value);
    } on StorageException {
      messenger.showSnackBar(SnackBar(content: Text(failed)));
      return;
    }
    if (!mounted) return;
    setState(
      () => _on = {...?_on}
        ..remove(d)
        ..addAll([if (value) d]),
    );
  }

  /// Setzt alle Schalter auf den Standard zurück. Scheitert das Speichern,
  /// erscheint `settingsSaveFailed` (ohne Werte, SEC-0009) und die Seite
  /// zeigt den danach gespeicherten Stand ([_reload]): Das Zurücksetzen
  /// schreibt die Schalter einzeln und kann mittendrin scheitern.
  Future<void> _reset() async {
    final messenger = ScaffoldMessenger.of(context);
    final failed = AppLocalizations.of(context).settingsSaveFailed;
    try {
      await widget.store.reset();
    } on StorageException {
      messenger.showSnackBar(SnackBar(content: Text(failed)));
      await _reload();
      return;
    }
    if (!mounted) return;
    setState(() => _on = ppgCameraDiagnosticsDefault);
  }

  String _title(AppLocalizations l10n, PpgCameraDiagnostic d) => switch (d) {
    PpgCameraDiagnostic.noiseReductionOff => l10n.devDiagNoiseReductionOff,
    PpgCameraDiagnostic.edgeOff => l10n.devDiagEdgeOff,
    PpgCameraDiagnostic.awbFixed => l10n.devDiagAwbFixed,
    PpgCameraDiagnostic.tonemapLinear => l10n.devDiagTonemapLinear,
    PpgCameraDiagnostic.shadingOff => l10n.devDiagShadingOff,
  };

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final c = RamuriColors.of(context);
    final theme = Theme.of(context).textTheme;
    final on = _on;
    bool differs(PpgCameraDiagnostic d) =>
        on != null && on.contains(d) != ppgCameraDiagnosticsDefault.contains(d);
    final anyDiffers = PpgCameraDiagnostic.values.any(differs);
    return Column(
      key: const Key('dev_ppg_diag'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 12, bottom: 4),
          child: Text(l10n.devDiagTitle, style: theme.titleMedium),
        ),
        for (final d in PpgCameraDiagnostic.values)
          SwitchListTile(
            key: PpgCameraDiagnosticsSection.switchKey(d),
            contentPadding: EdgeInsets.zero,
            title: Text(_title(l10n, d)),
            subtitle: differs(d)
                ? Text(
                    l10n.devDiagDiffers,
                    key: PpgCameraDiagnosticsSection.differsKey(d),
                  )
                : null,
            value: on?.contains(d) ?? ppgCameraDiagnosticsDefault.contains(d),
            onChanged: on == null ? null : (v) => _set(d, v),
          ),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton(
            key: PpgCameraDiagnosticsSection.resetKey,
            onPressed: anyDiffers ? _reset : null,
            child: Text(l10n.devDiagReset),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 4, bottom: 12),
          child: Text(
            l10n.devDiagHint,
            style: theme.bodySmall!.copyWith(color: c.textMuted),
          ),
        ),
      ],
    );
  }
}
