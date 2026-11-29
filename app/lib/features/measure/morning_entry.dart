import 'package:adapters/adapters.dart';
import 'package:core/core.dart';
import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/ui.dart';
import '../plan/plan_recovery_trigger.dart';
import 'morning_belt.dart';
import 'morning_launcher.dart';
import 'morning_measure_controller.dart';
import 'morning_result_view.dart';
import 'morning_trend_screen.dart';
import 'resting_measure_launcher.dart';

/// Was die Einstiege (Karte auf Heute, Eintrag im Profil) wissen müssen.
class MorningEntryState {
  const MorningEntryState({
    required this.developerMode,
    required this.measurements,
    this.optIn = false,
    this.window = MorningWindow.standard,
  });

  /// Entwicklermodus an (nur für den unauffälligen Hinweis).
  final bool developerMode;
  final List<MorningMeasurement> measurements;

  /// Opt-in für Kamera-RMSSD (nur für die Markierung, K-1).
  final bool optIn;

  /// Das Morgenfenster (PAR-160K): darin bietet die Karte nach der Messung
  /// „Noch einmal messen“ an.
  final MorningWindow window;
}

/// Lädt Entwicklermodus und Messungen; `null`, wenn die Morgenmessung nicht
/// erreichbar ist ([morningMeasurementReachable]: Entwicklermodus oder lnRMSSD
/// liegend „bestanden“), kein Speicher für Morgenmessungen da ist oder das
/// Laden scheitert (dann fehlt der Einstieg still).
Future<MorningEntryState?> loadMorningEntry({
  required StorageSession session,
  required Clock clock,
  Map<ValidationQuantity, ValidationState> validationState = ppgValidationState,
}) async {
  if (session is! MorningStorage) return null;
  try {
    final dev = await SettingsDeveloperModeStore(
      session.settings,
      clock,
    ).read();
    if (!morningMeasurementReachable(
      developerMode: dev,
      state: validationState,
    )) {
      return null;
    }
    return MorningEntryState(
      developerMode: dev,
      optIn:
          await session.settings.get(SettingKeys.morningCameraRmssdOptIn) ==
          '1',
      window: await SettingsMorningWindowStore(session.settings, clock).read(),
      measurements: [
        for (final e in await (session as MorningStorage).morning.list())
          e.value,
      ],
    );
  } catch (_) {
    return null;
  }
}

/// Öffnet die Morgenmessung über der aktuellen Seite; mit der Kamera aus dem
/// [PpgCameraScope]. Ohne Kamera passiert nichts (es gibt dann auch keinen
/// Einstieg). Danach prüft [recovery] (sonst der [PlanRecoveryScope]) den
/// Plan von heute (FR-0157).
Future<void> openMorningMeasurement(
  BuildContext context, {
  required StorageSession session,
  required Clock clock,
  Map<ValidationQuantity, ValidationState> validationState = ppgValidationState,
  DeviceInfoReader device = readDeviceInfo,
  MorningMeasureHooks hooks = const MorningMeasureHooks(),
  MorningBelt? belt,
  PlanRecoveryTrigger? recovery,
}) async {
  final camera = PpgCameraScope.maybeOf(context);
  if (camera == null || session is! MorningStorage) return;
  final evaluate = PpgCameraScope.evaluateOf(context);
  // Nach der Morgenmessung den Plan von heute prüfen (FR-0157, nur bei
  // „adaptiv“ wirksam); ohne Scope und ohne [recovery] nicht.
  final trigger = recovery ?? PlanRecoveryScope.maybeOf(context);
  await Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => MorningMeasureHost(
        camera: camera,
        store: (session as MorningStorage).morning,
        settings: session.settings,
        clock: clock,
        evaluate: evaluate,
        device: device,
        hooks: hooks,
        belt: belt,
        validationState: validationState,
      ),
    ),
  );
  await trigger?.recheck();
}

/// Öffnet die Seite Morgenwerte über der aktuellen Seite; eine Wahl für heute
/// prüft dort [recovery] (sonst der [PlanRecoveryScope]) den Plan (FR-0157).
Future<void> openMorningValues(
  BuildContext context, {
  required StorageSession session,
  required Clock clock,
  Map<ValidationQuantity, ValidationState> validationState = ppgValidationState,
  DeviceInfoReader device = readDeviceInfo,
  PlanRecoveryTrigger? recovery,
}) {
  // Nach einer Wahl für heute den Plan prüfen (FR-0157), wie nach einer
  // Morgenmessung; ohne Scope und ohne [recovery] nicht.
  final trigger = recovery ?? PlanRecoveryScope.maybeOf(context);
  return Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => MorningTrendScreen(
        session: session,
        clock: clock,
        validationState: validationState,
        device: device,
        recovery: trigger,
      ),
    ),
  );
}

/// Karte „Morgenmessung“ auf Heute (Design `morgen/Heute`): offen mit „Jetzt
/// messen“, oder die heutige Messung mit Ruhepuls und RMSSD. Erscheint nur,
/// wenn die Morgenmessung erreichbar ist und eine Kamera da ist; sonst
/// nichts. Im Entwicklermodus steht ein unauffälliger Hinweis darin.
class MorningCard extends StatefulWidget {
  const MorningCard({
    super.key,
    required this.session,
    required this.clock,
    this.validationState = ppgValidationState,
    this.device = readDeviceInfo,
    this.beltFactory,
  });

  final StorageSession session;
  final Clock clock;
  final Map<ValidationQuantity, ValidationState> validationState;
  final DeviceInfoReader device;

  /// Je Messung eine neue Gurt-RR-Quelle (Teil E); `null` ohne Pulsquelle.
  final MorningBelt Function()? beltFactory;

  @override
  State<MorningCard> createState() => _MorningCardState();
}

class _MorningCardState extends State<MorningCard> {
  late Future<MorningEntryState?> _future = _load();

  Future<MorningEntryState?> _load() => loadMorningEntry(
    session: widget.session,
    clock: widget.clock,
    validationState: widget.validationState,
  );

  /// Morgenwerte; danach neu laden, denn dort kann eine andere Messung als
  /// gültige gewählt worden sein.
  Future<void> _openValues() async {
    await openMorningValues(
      context,
      session: widget.session,
      clock: widget.clock,
      validationState: widget.validationState,
      device: widget.device,
    );
    if (!mounted) return;
    setState(() {
      _future = _load();
    });
  }

  Future<void> _open() async {
    await openMorningMeasurement(
      context,
      session: widget.session,
      clock: widget.clock,
      validationState: widget.validationState,
      device: widget.device,
      belt: widget.beltFactory?.call(),
    );
    if (!mounted) return;
    // Block statt Pfeil: setState darf keine Future zurückgeben.
    setState(() {
      _future = _load();
    });
  }

  @override
  Widget build(BuildContext context) {
    if (PpgCameraScope.maybeOf(context) == null) {
      return const SizedBox.shrink();
    }
    return FutureBuilder<MorningEntryState?>(
      future: _future,
      builder: (context, snapshot) {
        final st = snapshot.data;
        if (st == null) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: _build(context, st),
        );
      },
    );
  }

  Widget _build(BuildContext context, MorningEntryState st) {
    final l10n = AppLocalizations.of(context);
    final locale = Localizations.localeOf(context).toString();
    final now = widget.clock.now();
    final offset = widget.clock.utcOffsetAt(now);
    final today = morningCountingToday(
      st.measurements,
      nowUtc: now,
      utcOffset: offset,
    );
    final done = today.isEmpty ? null : today.first;
    // Mit gültiger Messung im Morgenfenster: „Noch einmal messen“ (FR-0215).
    final again = done != null && st.window.contains(now, offset);
    final marks = done == null
        ? null
        : morningTrendMarks(
            developerMode: st.developerMode,
            optIn: st.optIn,
            state: widget.validationState,
          );
    final rmssdMark = marks == null ? null : morningMarkText(l10n, marks.rmssd);
    return RamuriCard(
      key: const Key('morning_card'),
      tone: RamuriCardTone.panel,
      // Die Panel-Karte setzt das dunkle Thema erst unterhalb von RamuriCard:
      // Schrift und Farben müssen von dort gelesen werden.
      child: Builder(
        builder: (context) {
          final theme = Theme.of(context).textTheme;
          final c = RamuriColors.of(context);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                header: true,
                child: Text(l10n.morningTitle, style: theme.titleMedium),
              ),
              const SizedBox(height: 6),
              if (done == null) ...[
                Text(
                  l10n.morningCardOpen,
                  key: const Key('morning_card_open'),
                  style: theme.bodyMedium,
                ),
                const SizedBox(height: 12),
                RamuriPrimaryButton(
                  key: const Key('morning_card_start'),
                  label: l10n.morningCardStart,
                  onPressed: _open,
                ),
              ] else ...[
                Text(
                  morningWhenLabel(l10n, locale, done),
                  key: const Key('morning_card_when'),
                  style: theme.labelMedium!.copyWith(color: c.textMuted),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: _Figure(
                        label: l10n.morningRestingHr,
                        value: morningHrText(locale, done.restingHrBpm),
                        valueKey: const Key('morning_card_hr'),
                      ),
                    ),
                    Expanded(
                      child: _Figure(
                        label: l10n.morningRmssd,
                        value: done.rmssdMs == null
                            ? '–'
                            : done.rmssdMs!.round().toString(),
                        valueKey: const Key('morning_card_rmssd'),
                      ),
                    ),
                  ],
                ),
                if (rmssdMark != null && done.rmssdMs != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    rmssdMark,
                    key: const Key('morning_card_rmssd_mark'),
                    style: theme.labelSmall!.copyWith(color: c.textMuted),
                  ),
                ],
                if (again) ...[
                  const SizedBox(height: 12),
                  RamuriSecondaryButton(
                    key: const Key('morning_card_again'),
                    label: l10n.morningAgain,
                    onPressed: _open,
                  ),
                ],
              ],
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  key: const Key('morning_card_history'),
                  onPressed: _openValues,
                  child: Text(l10n.morningHistory),
                ),
              ),
              if (st.developerMode) ...[
                const SizedBox(height: 10),
                Text(
                  l10n.morningDevActive,
                  key: const Key('morning_dev_hint'),
                  style: theme.labelSmall!.copyWith(color: c.textMuted),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _Figure extends StatelessWidget {
  const _Figure({
    required this.label,
    required this.value,
    required this.valueKey,
  });

  final String label;
  final String value;
  final Key valueKey;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: t.labelSmall),
        Text(value, key: valueKey, style: t.headlineMedium),
      ],
    );
  }
}

/// Eintrag „Morgenmessung“ in der Übersicht hinter dem Profil-Symbol; nur
/// unter denselben Bedingungen wie die Karte auf Heute.
class MorningTile extends StatefulWidget {
  const MorningTile({
    super.key,
    required this.session,
    required this.clock,
    this.enabled = true,
    this.validationState = ppgValidationState,
    this.device = readDeviceInfo,
    this.beltFactory,
  });

  final StorageSession session;
  final Clock clock;
  final bool enabled;
  final Map<ValidationQuantity, ValidationState> validationState;
  final DeviceInfoReader device;

  /// Je Messung eine neue Gurt-RR-Quelle (Teil E); `null` ohne Pulsquelle.
  final MorningBelt Function()? beltFactory;

  @override
  State<MorningTile> createState() => _MorningTileState();
}

class _MorningTileState extends State<MorningTile> {
  late final Future<MorningEntryState?> _future = loadMorningEntry(
    session: widget.session,
    clock: widget.clock,
    validationState: widget.validationState,
  );

  @override
  Widget build(BuildContext context) {
    if (PpgCameraScope.maybeOf(context) == null) {
      return const SizedBox.shrink();
    }
    return FutureBuilder<MorningEntryState?>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.data == null) return const SizedBox.shrink();
        final l10n = AppLocalizations.of(context);
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              key: const Key('overview_morning'),
              leading: const Icon(Icons.wb_twilight_rounded),
              title: Text(l10n.morningTitle),
              trailing: const Icon(Icons.chevron_right_rounded),
              enabled: widget.enabled,
              onTap: widget.enabled
                  ? () => openMorningMeasurement(
                      context,
                      session: widget.session,
                      clock: widget.clock,
                      validationState: widget.validationState,
                      device: widget.device,
                      belt: widget.beltFactory?.call(),
                    )
                  : null,
            ),
            ListTile(
              key: const Key('overview_morning_values'),
              leading: const Icon(Icons.show_chart_rounded),
              title: Text(l10n.morningValuesTitle),
              trailing: const Icon(Icons.chevron_right_rounded),
              enabled: widget.enabled,
              onTap: widget.enabled
                  ? () => openMorningValues(
                      context,
                      session: widget.session,
                      clock: widget.clock,
                      validationState: widget.validationState,
                      device: widget.device,
                    )
                  : null,
            ),
          ],
        );
      },
    );
  }
}
