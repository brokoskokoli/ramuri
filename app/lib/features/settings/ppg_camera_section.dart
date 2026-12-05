import 'package:core/core.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/ui.dart';
import '../measure/camera_finder_screen.dart';

/// Karte „Kamera für die Pulsmessung“ auf den Entwicklereinstellungen
/// (FR-0220, nur Entwicklermodus): „Standard“ löscht die Wahl von Hand, darunter
/// je Rückkamera aus [PpgCamera.cameras] ein Eintrag. Nicht nutzbare Kameras sind
/// sichtbar, aber nicht wählbar, mit Grund. Darunter „Kamera suchen“ öffnet die
/// Kamerasuche ([CameraFinderScreen]). Die Liste braucht kein Kamera-Recht.
/// Ohne Rückkamera (auch bei nicht lesbarer Liste) „Keine Rückkamera“ mit „Erneut
/// versuchen“; Liste und Wahl von Hand werden auch bei der Rückkehr der App in den
/// Vordergrund neu gelesen. Kennungen und Liste werden nicht geloggt.
class PpgCameraSection extends StatefulWidget {
  const PpgCameraSection({
    super.key,
    required this.camera,
    required this.choice,
    this.diagnostics,
  });

  final PpgCamera camera;
  final PpgCameraChoiceStore choice;

  /// Diagnose-Schalter (FR-0217) für die Vorschau der Kamerasuche; ohne Angabe der Standard.
  final PpgCameraDiagnosticsStore? diagnostics;

  /// Schlüssel eines Eintrags (Tests, E2E); `null` = „Standard“.
  static Key entryKey(PpgCameraRef? ref) =>
      Key('about_ppg_camera_${ref?.key ?? 'default'}');

  @override
  State<PpgCameraSection> createState() => _PpgCameraSectionState();
}

class _PpgCameraSectionState extends State<PpgCameraSection>
    with WidgetsBindingObserver {
  List<PpgCameraInfo>? _cameras;
  PpgCameraRef? _manual;

  // Zählt die Lesevorgänge und die gespeicherten Wahlen: Ein älteres Lesen überschreibt
  // weder ein neueres noch eine Wahl, die währenddessen gespeichert wurde.
  int _reads = 0;
  int _choices = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _load();
  }

  /// Liest Kameraliste und Wahl von Hand neu; bis dahin bleibt der bisherige Stand stehen.
  Future<void> _load() async {
    final read = ++_reads;
    final choices = _choices;
    List<PpgCameraInfo> cameras;
    PpgCameraRef? manual;
    try {
      cameras = await widget.camera.cameras();
    } catch (_) {
      // Liste nicht lesbar: wie ohne Rückkamera (keine Wahl möglich).
      cameras = const [];
    }
    try {
      manual = await widget.choice.readManual();
    } catch (_) {
      manual = null;
    }
    if (!mounted || read != _reads) return;
    setState(() {
      _cameras = cameras;
      if (choices == _choices) _manual = manual;
    });
  }

  /// Speichert die Wahl. Scheitert das Speichern, erscheint
  /// `settingsSaveFailed` (ohne Kennung, SEC-0009) und die bisherige Wahl
  /// bleibt markiert.
  Future<void> _select(String? key) async {
    final ref = PpgCameraRef.parse(key);
    final messenger = ScaffoldMessenger.of(context);
    final failed = AppLocalizations.of(context).settingsSaveFailed;
    // Vor und nach dem Speichern zählen: Jedes Lesen, das sich damit überschneidet, lässt
    // die Wahl stehen.
    _choices++;
    try {
      await widget.choice.setManual(ref);
    } on StorageException {
      messenger.showSnackBar(SnackBar(content: Text(failed)));
      return;
    } finally {
      _choices++;
    }
    if (!mounted) return;
    setState(() => _manual = ref);
  }

  /// Öffnet die Kamerasuche (FR-0220) mit Zahlen und „Als feste Wahl setzen“; danach
  /// gilt die neu gelesene Wahl.
  Future<void> _find() async {
    await Navigator.of(context).push<PpgCameraRef>(
      MaterialPageRoute(
        builder: (_) => CameraFinderScreen(
          camera: widget.camera,
          choice: widget.choice,
          developerMode: true,
          allowManual: true,
          diagnostics: widget.diagnostics,
        ),
      ),
    );
    if (!mounted) return;
    await _load();
  }

  String? _reason(AppLocalizations l10n, PpgCameraUnusable? u) => switch (u) {
    null => null,
    PpgCameraUnusable.noFlash => l10n.devCameraNoFlash,
    PpgCameraUnusable.frameRate => l10n.devCameraNoFrameRate,
    PpgCameraUnusable.other => l10n.devCameraUnusable,
  };

  static Widget? _subtitle(List<String> parts, TextStyle style) =>
      parts.isEmpty ? null : Text(parts.join(' · '), style: style);

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final c = RamuriColors.of(context);
    final theme = Theme.of(context).textTheme;
    final muted = theme.bodySmall!.copyWith(color: c.textMuted);
    final cameras = _cameras;
    final nf = NumberFormat.decimalPatternDigits(
      locale: Localizations.localeOf(context).toString(),
      decimalDigits: 1,
    );
    final children = <Widget>[
      Padding(
        padding: const EdgeInsets.only(top: 12, bottom: 4),
        child: Text(l10n.devCameraTitle, style: theme.titleMedium),
      ),
    ];
    if (cameras == null) {
      children.add(const SizedBox(height: 48));
    } else if (cameras.isEmpty) {
      children
        ..add(
          Padding(
            key: const Key('about_ppg_camera_none'),
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text(l10n.devCameraNone, style: muted),
          ),
        )
        ..add(
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: OutlinedButton.icon(
              key: const Key('about_ppg_camera_reload'),
              icon: const Icon(Icons.refresh),
              label: Text(l10n.devCameraReload),
              onPressed: _load,
            ),
          ),
        );
    } else {
      final manual = _manual;
      final missing =
          manual != null && !cameras.any((cam) => cam.ref == manual);
      if (missing) {
        children.add(
          Padding(
            key: const Key('about_ppg_camera_missing'),
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              l10n.devCameraMissing,
              style: theme.bodySmall!.copyWith(color: c.text),
            ),
          ),
        );
      }
      children.add(
        RadioGroup<String>(
          groupValue: missing ? '' : (manual?.key ?? ''),
          onChanged: _select,
          child: Column(
            children: [
              RadioListTile<String>(
                key: PpgCameraSection.entryKey(null),
                contentPadding: EdgeInsets.zero,
                value: '',
                title: Text(l10n.devCameraDefaultChoice),
              ),
              for (final cam in cameras)
                RadioListTile<String>(
                  key: PpgCameraSection.entryKey(cam.ref),
                  contentPadding: EdgeInsets.zero,
                  value: cam.ref.key,
                  enabled: cam.usable,
                  title: Text(l10n.devCameraName(cam.ref.key)),
                  subtitle: _subtitle([
                    if (cam.focalLengthMm != null)
                      l10n.devCameraFocal(nf.format(cam.focalLengthMm)),
                    // Bildrate nur bei nutzbaren Kameras; nicht nutzbare zeigen ihren Grund.
                    if (cam.usable && cam.frameRate != null)
                      l10n.devCameraFrameRate(cam.frameRate!),
                    if (cam.isDefault) l10n.devCameraDefaultChoice,
                    ?_reason(l10n, cam.unusable),
                  ], muted),
                ),
            ],
          ),
        ),
      );
    }
    if (cameras != null && cameras.isNotEmpty) {
      children.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: OutlinedButton.icon(
            key: const Key('about_ppg_camera_find'),
            icon: const Icon(Icons.camera_alt_outlined),
            label: Text(l10n.devCameraFind),
            onPressed: _find,
          ),
        ),
      );
    }
    return Column(
      key: const Key('about_ppg_camera'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
  }
}
