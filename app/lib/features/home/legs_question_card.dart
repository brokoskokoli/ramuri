import 'package:core/core.dart';
import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/ui.dart';

/// Morgenfrage „Beine“ auf „Heute“ (FR-0225, PAR-243): freiwillig, zu jeder
/// Uhrzeit des Ortstags, fünf Stufen 1–5 mit der Mitte „wie sonst“. Ob sie
/// erscheint (Plan, kein Warnsignal), entscheidet „Heute“.
///
/// Eine Stufe gilt für den Ortstag der Uhr beim Tippen. Tippen auf die
/// gewählte Stufe löscht die Angabe, eine andere ersetzt sie. Nach jeder
/// gespeicherten Änderung ruft die Karte [onChanged] (Prüfung des Plans von
/// heute); scheitert das Speichern, bleibt die Anzeige, [onChanged] läuft
/// nicht und ein Hinweis (SnackBar) meldet den Fehler. Die Angabe deutet
/// nichts und ist nie ein Warnsignal; der Knopf darunter öffnet den Ablauf
/// „Beschwerden melden“ ([onReport], FR-0203).
class LegsQuestionCard extends StatefulWidget {
  const LegsQuestionCard({
    super.key,
    required this.store,
    required this.clock,
    required this.onChanged,
    required this.onReport,
  });

  final LegFeelingStore store;
  final Clock clock;
  final VoidCallback onChanged;

  /// `null`, solange eine Aktion läuft.
  final VoidCallback? onReport;

  @override
  State<LegsQuestionCard> createState() => _LegsQuestionCardState();
}

class _LegsQuestionCardState extends State<LegsQuestionCard> {
  /// Ortstag und Angabe des zuletzt geladenen bzw. gespeicherten Stands.
  DateTime? _day;
  LegFeeling? _value;
  bool _saving = false;

  /// Lauf von [_load]; nur der neueste setzt den Stand.
  int _loadRun = 0;

  DateTime get _today => localCalendarDay(widget.clock.now(), widget.clock);

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(LegsQuestionCard old) {
    super.didUpdateWidget(old);
    // Andere Sitzung (z. B. nach Wiederherstellen) oder andere Uhr: neu laden.
    if (old.store != widget.store || old.clock != widget.clock) _load();
  }

  Future<void> _load() async {
    final run = ++_loadRun;
    final day = _today;
    LegFeeling? value;
    try {
      value = await widget.store.legFeeling(day);
    } on Object {
      return;
    }
    if (!mounted || run != _loadRun || _saving) return;
    setState(() {
      _day = day;
      _value = value;
    });
  }

  Future<void> _tap(LegFeeling tapped) async {
    if (_saving) return;
    // Ortstag der Uhr beim Tippen (auch nach Mitternacht oder einem
    // Zonenwechsel seit dem Laden).
    final day = _today;
    final current = day == _day ? _value : null;
    final next = current == tapped ? null : tapped;
    setState(() => _saving = true);
    _loadRun++;
    try {
      await widget.store.setLegFeeling(day, next);
    } on Object {
      // Ohne Inhalt und ohne Ausnahme im Hinweis; ist die Karte schon
      // ausgehängt, bleibt es still.
      if (!mounted) return;
      setState(() => _saving = false);
      _saveFailed();
      return;
    }
    if (!mounted) return;
    setState(() {
      _saving = false;
      _day = day;
      _value = next;
    });
    widget.onChanged();
  }

  void _saveFailed() {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          key: const Key('home_legs_save_failed'),
          content: Text(AppLocalizations.of(context).homeLegsSaveFailed),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final t = Theme.of(context).textTheme;
    // Eine Angabe eines anderen Tags (z. B. vor Mitternacht) zeigt die Karte
    // nicht als heutige.
    final selected = _day == _today ? _value : null;
    final labels = [
      l.homeLegsLevel1,
      l.homeLegsLevel2,
      l.homeLegsLevel3,
      l.homeLegsLevel4,
      l.homeLegsLevel5,
    ];
    Widget option(LegFeeling v) {
      final label = labels[v.level - 1];
      final on = v == selected;
      final style = OutlinedButton.styleFrom(
        minimumSize: const Size.fromHeight(RamuriTheme.minTarget),
        alignment: Alignment.centerLeft,
      );
      final onPressed = _saving ? null : () => _tap(v);
      final child = Text(label);
      return Semantics(
        key: Key('home_legs_level_${v.level}'),
        button: true,
        selected: on,
        label: l.homeLegsLevelSemantics(v.level, label),
        excludeSemantics: true,
        onTap: onPressed,
        child: on
            ? FilledButton.tonal(
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(RamuriTheme.minTarget),
                  alignment: Alignment.centerLeft,
                ),
                onPressed: onPressed,
                child: child,
              )
            : OutlinedButton(style: style, onPressed: onPressed, child: child),
      );
    }

    return RamuriCard(
      key: const Key('home_legs_card'),
      radius: 24,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(l.homeLegsQuestion, style: t.titleSmall),
          ),
          const SizedBox(height: 10),
          for (final v in LegFeeling.values) ...[
            if (v != LegFeeling.values.first) const SizedBox(height: 6),
            option(v),
          ],
          const SizedBox(height: 12),
          Text(l.homeLegsComplaints, style: t.bodySmall),
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              key: const Key('home_legs_report'),
              style: TextButton.styleFrom(
                minimumSize: const Size(0, RamuriTheme.minTarget),
              ),
              onPressed: widget.onReport,
              child: Text(l.planWarnReport),
            ),
          ),
        ],
      ),
    );
  }
}
