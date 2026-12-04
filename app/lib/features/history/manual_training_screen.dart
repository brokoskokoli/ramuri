import 'package:core/core.dart';
import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/ui.dart';
import '../summary/subjective_section.dart' show SubjectiveChoice, rpeWord;

/// Übernahme einer importierten Einheit als Training (K62 F2, FR-0199): öffnet
/// den Nachtrag, vorbelegt mit Tag, Art und Dauer von [e] und seiner Kennung;
/// der Puls geht nie ein (SEC-0005). Liefert `true`, wenn gespeichert wurde.
/// Passt als `onAdopt` des Detail-Screens einer importierten Einheit.
Future<bool> adoptImportedExercise(
  BuildContext context,
  HealthRecord e, {
  required SubjectiveService service,
  required Clock clock,
  required String today,
}) async {
  final saved = await Navigator.of(context).push<bool>(
    MaterialPageRoute(
      builder: (_) => ManualTrainingScreen(
        service: service,
        today: today,
        prefill: ManualTrainingPrefill(
          day: exerciseLocalDay(e, clock.utcOffsetAt(e.start)),
          kind: manualKindOfExercise(e.exerciseType),
          minutes: exerciseMinutes(e),
          hcId: e.id,
        ),
      ),
    ),
  );
  return saved == true;
}

/// Bezeichnung der Art eines Nachtrags (FR-0199, DEC-0077); im Nachtrag und
/// im Verlauf dieselbe.
String manualKindLabel(AppLocalizations l10n, ManualTrainingKind kind) =>
    switch (kind) {
      ManualTrainingKind.run => l10n.manualKindRun,
      ManualTrainingKind.strengthLegs => l10n.manualKindStrengthLegs,
      ManualTrainingKind.strengthUpper => l10n.manualKindStrengthUpper,
      ManualTrainingKind.other => l10n.manualKindOther,
    };

/// Bezeichnung der Stufe beim Beintraining (PAR-238).
String legLevelLabel(AppLocalizations l10n, LegTrainingLevel level) =>
    switch (level) {
      LegTrainingLevel.light => l10n.manualLegLevelLight,
      LegTrainingLevel.moderate => l10n.manualLegLevelModerate,
      LegTrainingLevel.hard => l10n.manualLegLevelHard,
    };

/// Art eines Nachtrags mit Stufe, wie der Verlauf sie zeigt, z. B.
/// „Kraft Beine/Hüfte · hart“.
String manualKindText(AppLocalizations l10n, ManualTraining t) {
  final kind = manualKindLabel(l10n, t.kind);
  final level = t.legLevel;
  return level == null
      ? kind
      : l10n.manualRowKindLevel(kind, legLevelLabel(l10n, level));
}

/// Vorbelegung des Nachtrags aus einer importierten Einheit (K62 F2): Tag, Art
/// und Dauer; die Anstrengung (RPE) fragt die App. Der Nachtrag merkt sich
/// [hcId], damit dieselbe Einheit nicht zweimal übernommen wird.
class ManualTrainingPrefill {
  const ManualTrainingPrefill({
    required this.day,
    required this.kind,
    required this.minutes,
    required this.hcId,
  });

  final DateTime day;
  final ManualTrainingKind kind;
  final int minutes;
  final String hcId;
}

/// Training nachtragen oder ändern (FR-0199): Datum (Standard heute, nie nach
/// heute), Art (Lauf, Kraft Beine/Hüfte, Kraft Oberkörper/Rumpf, Sonstiges;
/// bei Beinen die Stufe nach PAR-238, Vorgabe „mittel“), Dauer in Minuten und
/// RPE (Pflicht). Nichts ist vorausgewählt außer Datum, Art und Stufe. Gibt
/// `true` zurück, wenn gespeichert wurde. Inhalte stehen nie in Meldungen oder
/// Logs.
class ManualTrainingScreen extends StatefulWidget {
  const ManualTrainingScreen({
    super.key,
    required this.service,
    required this.today,
    this.existing,
    this.prefill,
    this.initialKind,
  });

  final SubjectiveService service;

  /// Heutiger Ortstag (`JJJJ-MM-TT`); spätere Tage sind nicht wählbar.
  final String today;
  final StoredManualTraining? existing;

  /// Übernahme einer importierten Einheit; ohne [existing].
  final ManualTrainingPrefill? prefill;

  /// Vorgewählte Art eines neuen Eintrags (ohne [existing] und [prefill]),
  /// z. B. „Sonstiges“ aus dem Start einer anderen Sportart (FR-0221).
  final ManualTrainingKind? initialKind;

  @override
  State<ManualTrainingScreen> createState() => _ManualTrainingScreenState();
}

class _ManualTrainingScreenState extends State<ManualTrainingScreen> {
  late DateTime _day;
  late ManualTrainingKind _kind;

  /// Stufe beim Beintraining; zählt nur bei [ManualTrainingKind.strengthLegs].
  LegTrainingLevel _legLevel = LegTrainingLevel.moderate;
  int? _rpe;
  final _minutes = TextEditingController();
  bool _submitted = false;
  bool _failed = false;
  bool _saving = false;

  DateTime get _todayDate => DateTime.parse('${widget.today}T00:00:00Z');

  @override
  void initState() {
    super.initState();
    final t = widget.existing?.training;
    final p = t == null ? widget.prefill : null;
    _day = t?.day ?? p?.day ?? _todayDate;
    _kind = t?.kind ?? p?.kind ?? widget.initialKind ?? ManualTrainingKind.run;
    _legLevel = t?.legLevel ?? LegTrainingLevel.moderate;
    _rpe = t?.rpe;
    if (t != null) _minutes.text = '${t.duration.inMinutes}';
    if (p != null) _minutes.text = '${p.minutes}';
  }

  @override
  void dispose() {
    _minutes.dispose();
    super.dispose();
  }

  /// Ganze Minuten über 0, sonst `null`.
  int? get _minutesValue {
    final n = int.tryParse(_minutes.text.trim());
    return n != null && n > 0 ? n : null;
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _day.isAfter(_todayDate) ? _todayDate : _day,
      firstDate: DateTime(_todayDate.year - 20),
      lastDate: _todayDate,
    );
    if (picked == null || !mounted) return;
    setState(() => _day = DateTime.utc(picked.year, picked.month, picked.day));
  }

  Future<void> _save() async {
    setState(() => _submitted = true);
    final minutes = _minutesValue;
    final rpe = _rpe;
    if (minutes == null || rpe == null || _saving) return;
    setState(() {
      _saving = true;
      _failed = false;
    });
    try {
      final training = ManualTraining(
        day: _day,
        kind: _kind,
        duration: Duration(minutes: minutes),
        rpe: rpe,
        // Die Stufe gehört nur zu „Kraft Beine/Hüfte“ (PAR-238).
        legLevel: _kind == ManualTrainingKind.strengthLegs ? _legLevel : null,
        // Beim Ändern bleibt die Herkunft; neu nur aus der Übernahme.
        hcId: widget.existing?.training.hcId ?? widget.prefill?.hcId,
      );
      final existing = widget.existing;
      if (existing == null) {
        await widget.service.addTraining(training);
      } else {
        await widget.service.updateTraining(existing.id, training);
      }
      if (mounted) Navigator.of(context).pop(true);
    } on Object {
      // Weder Inhalte noch Ausnahmetext weitergeben.
      if (mounted) {
        setState(() {
          _saving = false;
          _failed = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final c = RamuriColors.of(context);
    final text = Theme.of(context).textTheme;
    final material = MaterialLocalizations.of(context);
    final rpe = _rpe;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.existing == null ? l10n.manualAddTitle : l10n.manualEditTitle,
        ),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          key: const Key('manual_form'),
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                header: true,
                child: Text(l10n.manualDate, style: text.titleSmall),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton.icon(
                  key: const Key('manual_date'),
                  onPressed: _pickDate,
                  icon: const Icon(Icons.calendar_today_outlined, size: 20),
                  label: Text(material.formatMediumDate(_day)),
                ),
              ),
              const SizedBox(height: 20),
              Semantics(
                header: true,
                child: Text(l10n.manualKind, style: text.titleSmall),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final (key, kind) in const [
                    ('manual_kind_run', ManualTrainingKind.run),
                    (
                      'manual_kind_strength_legs',
                      ManualTrainingKind.strengthLegs,
                    ),
                    (
                      'manual_kind_strength_upper',
                      ManualTrainingKind.strengthUpper,
                    ),
                    ('manual_kind_other', ManualTrainingKind.other),
                  ])
                    SubjectiveChoice(
                      key: Key(key),
                      label: manualKindLabel(l10n, kind),
                      selected: _kind == kind,
                      onTap: () => setState(() => _kind = kind),
                    ),
                ],
              ),
              if (_kind == ManualTrainingKind.strengthLegs) ...[
                const SizedBox(height: 20),
                Semantics(
                  header: true,
                  child: Text(l10n.manualLegLevel, style: text.titleSmall),
                ),
                const SizedBox(height: 8),
                Wrap(
                  key: const Key('manual_leg_level'),
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final level in LegTrainingLevel.values)
                      SubjectiveChoice(
                        key: Key('manual_leg_level_${level.name}'),
                        label: legLevelLabel(l10n, level),
                        semanticLabel:
                            '${l10n.manualKindStrengthLegs}, '
                            '${legLevelLabel(l10n, level)}',
                        selected: _legLevel == level,
                        onTap: () => setState(() => _legLevel = level),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  l10n.manualLegLevelHardHelp,
                  key: const Key('manual_leg_level_help'),
                  style: text.bodySmall?.copyWith(color: c.textMuted),
                ),
              ],
              const SizedBox(height: 20),
              TextField(
                key: const Key('manual_minutes'),
                controller: _minutes,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: l10n.manualDuration,
                  errorText: _submitted && _minutesValue == null
                      ? l10n.manualDurationError
                      : null,
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 20),
              Wrap(
                spacing: 12,
                runSpacing: 2,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Semantics(
                    header: true,
                    child: Text(l10n.manualRpeTitle, style: text.titleSmall),
                  ),
                  Text(
                    rpe == null
                        ? l10n.subjectiveRpeNone
                        : l10n.subjectiveRpeSelected(rpe, rpeWord(l10n, rpe)),
                    key: const Key('manual_rpe_label'),
                    style: text.labelLarge?.copyWith(color: c.accent),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (var n = rpeMin; n <= rpeMax; n++)
                    SubjectiveChoice(
                      key: Key('manual_rpe_$n'),
                      label: '$n',
                      semanticLabel: '$n, ${rpeWord(l10n, n)}',
                      selected: rpe == n,
                      round: false,
                      onTap: () => setState(() => _rpe = rpe == n ? null : n),
                    ),
                ],
              ),
              if (_submitted && rpe == null) ...[
                const SizedBox(height: 8),
                Text(
                  l10n.manualRpeError,
                  key: const Key('manual_rpe_error'),
                  style: text.bodySmall?.copyWith(color: c.danger),
                ),
              ],
              if (_failed) ...[
                const SizedBox(height: 12),
                Text(
                  l10n.manualSaveFailed,
                  key: const Key('manual_save_failed'),
                  style: text.bodySmall?.copyWith(color: c.danger),
                ),
              ],
              const SizedBox(height: 24),
              RamuriPrimaryButton(
                key: const Key('manual_save'),
                label: l10n.manualSave,
                onPressed: _saving ? null : _save,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
