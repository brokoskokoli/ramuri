import 'package:core/core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/ui.dart';
import '../../ui/format/unit_format.dart';
import 'prediction_card.dart' show predictionDistanceName;
import 'reference_run_picker.dart';

/// Eingabe einer Referenzleistung (FR-0129): Art Wettkampf oder Test, Distanz
/// (Vorwahl oder frei in der gewählten Einheit), Zeit, Datum. Geprüft wird mit
/// [ReferencePerformance.validate] aus `core`; ein Fehler steht als Text da,
/// nichts wird verschluckt. Gibt die Referenz zurück oder `null` bei Abbruch.
///
/// Mit [loadRuns] gibt es zusätzlich den Weg „Aus einem Lauf übernehmen“
/// ([showReferenceRunPicker]): Die Auswahl füllt Distanz, Zeit und Datum und
/// gibt die Referenz als bestätigten Lauf mit Lauf-ID zurück
/// ([referenceFromRun]), geprüft wie eine eingegebene.
Future<ReferencePerformance?> showReferenceForm(
  BuildContext context, {
  required Clock clock,
  required UnitFormatter formatter,
  ReferenceRunLoader? loadRuns,
}) => showDialog<ReferencePerformance>(
  context: context,
  builder: (_) => ReferenceFormDialog(
    clock: clock,
    formatter: formatter,
    loadRuns: loadRuns,
  ),
);

class ReferenceFormDialog extends StatefulWidget {
  const ReferenceFormDialog({
    super.key,
    required this.clock,
    required this.formatter,
    this.loadRuns,
  });

  /// Uhr: „jetzt“ (Anlegezeit) und Ortstag „heute“ in ihrer Zone.
  final Clock clock;
  final UnitFormatter formatter;

  /// Läufe für „Aus einem Lauf übernehmen“; `null`: Weg nicht angeboten.
  final ReferenceRunLoader? loadRuns;

  @override
  State<ReferenceFormDialog> createState() => _ReferenceFormDialogState();
}

class _ReferenceFormDialogState extends State<ReferenceFormDialog> {
  static const _kinds = [ReferenceKind.race, ReferenceKind.test];

  ReferenceKind _kind = ReferenceKind.race;

  /// Vorwahl oder `null` für „Andere“.
  PredictionDistance? _preset = PredictionDistance.fiveKilometers;
  final _distance = TextEditingController();
  final _hours = TextEditingController();
  final _minutes = TextEditingController();
  final _seconds = TextEditingController();

  /// Gewählter Tag als Datumswert (UTC-Mitternacht).
  late DateTime _date = _today;
  String? _error;

  /// Betrifft [_error] die Zeit? Dann steht er direkt unter den Zeitfeldern.
  bool _timeError = false;

  /// Ortstag „heute“ in der Zone der Uhr (Datumswert).
  DateTime get _today => calendarDay(widget.clock.now(), widget.clock);

  @override
  void dispose() {
    _distance.dispose();
    _minutes.dispose();
    _hours.dispose();
    _seconds.dispose();
    super.dispose();
  }

  int _number(TextEditingController c) => int.tryParse(c.text.trim()) ?? 0;

  /// Distanz in Metern; `null`, wenn die freie Eingabe keine Zahl ist.
  double? _meters() {
    final preset = _preset;
    if (preset != null) return preset.meters;
    final v = double.tryParse(_distance.text.trim().replaceAll(',', '.'));
    if (v == null || !v.isFinite) return null;
    return widget.formatter.unit == DistanceUnit.miles
        ? v * DistanceUnit.metersPerMile
        : v * 1000;
  }

  void _save() {
    final l10n = AppLocalizations.of(context);
    final meters = _meters();
    if (meters == null) {
      setState(() {
        _error = l10n.predictionErrorDistanceMissing;
        _timeError = false;
      });
      return;
    }
    final seconds =
        _number(_hours) * 3600 + _number(_minutes) * 60 + _number(_seconds);
    _finish(
      ReferencePerformance(
        kind: _kind,
        distanceMeters: meters,
        seconds: seconds.toDouble(),
        date: _date,
        createdAt: widget.clock.now(),
      ),
    );
  }

  /// Prüft [reference] ([ReferencePerformance.validate], PAR-208) und gibt
  /// sie zurück; sonst steht der Fehler im Formular.
  void _finish(ReferencePerformance reference) {
    final l10n = AppLocalizations.of(context);
    const params = PredictionParameters();
    final problem = reference.validate(_today, params);
    if (problem != null) {
      setState(() {
        _timeError =
            problem == ReferenceProblem.nonPositiveTime ||
            problem == ReferenceProblem.paceOutOfRange;
        _error = switch (problem) {
          ReferenceProblem.distanceTooShort =>
            l10n.predictionErrorDistanceShort(
              widget.formatter.distance(params.minimumReferenceMeters),
            ),
          ReferenceProblem.nonPositiveTime => l10n.predictionErrorTime,
          ReferenceProblem.paceOutOfRange => l10n.predictionErrorPace(
            widget.formatter.paceLimit(
              params.fastestReferencePaceSecondsPerKm,
              fastest: true,
            ),
            widget.formatter.paceLimit(
              params.slowestReferencePaceSecondsPerKm,
              fastest: false,
            ),
          ),
          ReferenceProblem.dateInFuture => l10n.predictionErrorDate,
        };
      });
      return;
    }
    Navigator.pop(context, reference);
  }

  /// „Aus einem Lauf übernehmen“: füllt Distanz, Zeit und Datum aus dem Lauf
  /// und übernimmt ihn als bestätigten Lauf (FR-0129, FR-0131).
  Future<void> _fromRun(ReferenceRunLoader loadRuns) async {
    FocusManager.instance.primaryFocus?.unfocus();
    final run = await showReferenceRunPicker(
      context,
      clock: widget.clock,
      formatter: widget.formatter,
      loadRuns: loadRuns,
    );
    if (run == null || !mounted) return;
    final reference = referenceFromRun(run, widget.clock.now());
    if (reference == null) return;
    final total = reference.seconds.round();
    final value = widget.formatter.unit.distanceFromMeters(
      reference.distanceMeters,
    );
    setState(() {
      _preset = null;
      final text = value.toStringAsFixed(2);
      _distance.text = widget.formatter.languageCode == 'de'
          ? text.replaceAll('.', ',')
          : text;
      _hours.text = '${total ~/ 3600}';
      _minutes.text = '${total % 3600 ~/ 60}';
      _seconds.text = '${total % 60}';
      _date = calendarDate(reference.date);
      _error = null;
      _timeError = false;
    });
    _finish(reference);
  }

  Future<void> _pickDate() async {
    // Ohne das stellt der Navigator nach dem Dialog den Fokus des zuletzt
    // benutzten Zeitfelds wieder her, und die Tastatur springt auf (wie im
    // Zielformular, E2E API 36).
    FocusManager.instance.primaryFocus?.unfocus();
    // Der Kalender rechnet in lokalen Tagen: Datumswerte über ihre Felder
    // hinein, die Wahl als Datumswert zurück.
    DateTime local(DateTime d) => DateTime(d.year, d.month, d.day);
    final picked = await showDatePicker(
      context: context,
      initialDate: local(_date),
      firstDate: DateTime(2000),
      lastDate: local(_today),
    );
    if (picked != null && mounted) {
      setState(() => _date = calendarDate(picked));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final c = RamuriColors.of(context);
    final theme = Theme.of(context).textTheme;
    final lang = Localizations.localeOf(context).languageCode;
    final unitLabel = widget.formatter.distanceLabel;

    String kindLabel(ReferenceKind k) => k == ReferenceKind.race
        ? l10n.predictionKindRace
        : l10n.predictionKindTest;

    Widget label(String text) => Padding(
      padding: const EdgeInsets.only(top: 14, bottom: 6),
      child: Semantics(
        header: true,
        child: Text(
          text,
          style: theme.labelLarge!.copyWith(fontWeight: FontWeight.w800),
        ),
      ),
    );

    Widget timeField(String key, TextEditingController ctrl, String text) =>
        Expanded(
          child: TextField(
            key: Key(key),
            controller: ctrl,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: InputDecoration(labelText: text),
          ),
        );

    Widget errorText() => Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Text(
        _error!,
        key: const Key('prediction_form_error'),
        style: theme.bodyMedium!.copyWith(color: c.danger),
      ),
    );

    return AlertDialog(
      key: const Key('prediction_form'),
      title: Text(l10n.predictionFormTitle),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.loadRuns case final load?)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: OutlinedButton.icon(
                key: const Key('prediction_form_from_run'),
                onPressed: () => _fromRun(load),
                icon: const Icon(Icons.directions_run_rounded),
                label: Text(l10n.referenceFromRun),
              ),
            ),
          label(l10n.predictionFormKind),
          Wrap(
            spacing: 8,
            children: [
              for (final k in _kinds)
                RamuriChip(
                  key: Key('prediction_form_kind_${k.name}'),
                  label: kindLabel(k),
                  selected: _kind == k,
                  onPressed: () => setState(() => _kind = k),
                ),
            ],
          ),
          label(l10n.predictionFormDistance),
          Wrap(
            spacing: 8,
            children: [
              for (final d in PredictionDistance.values)
                RamuriChip(
                  key: Key('prediction_form_distance_${d.name}'),
                  label: predictionDistanceName(l10n, d),
                  selected: _preset == d,
                  onPressed: () => setState(() => _preset = d),
                ),
              RamuriChip(
                key: const Key('prediction_form_distance_other'),
                label: l10n.predictionFormDistanceOther,
                selected: _preset == null,
                onPressed: () => setState(() => _preset = null),
              ),
            ],
          ),
          if (_preset == null)
            TextField(
              key: const Key('prediction_form_distance_field'),
              controller: _distance,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(
                labelText: l10n.predictionFormDistanceField(unitLabel),
              ),
            ),
          label(l10n.predictionFormTime),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              timeField(
                'prediction_form_hours',
                _hours,
                l10n.predictionFormHours,
              ),
              const SizedBox(width: 8),
              timeField(
                'prediction_form_minutes',
                _minutes,
                l10n.predictionFormMinutes,
              ),
              const SizedBox(width: 8),
              timeField(
                'prediction_form_seconds',
                _seconds,
                l10n.predictionFormSeconds,
              ),
            ],
          ),
          if (_timeError) errorText(),
          label(l10n.predictionFormDate),
          OutlinedButton(
            key: const Key('prediction_form_date'),
            onPressed: _pickDate,
            child: Text(DateFormat.yMMMd(lang).format(_date)),
          ),
          if (_error != null && !_timeError) errorText(),
        ],
      ),
      actions: [
        TextButton(
          key: const Key('prediction_form_cancel'),
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.predictionCancel),
        ),
        TextButton(
          key: const Key('prediction_form_save'),
          onPressed: _save,
          child: Text(l10n.predictionFormSave),
        ),
      ],
    );
  }
}
