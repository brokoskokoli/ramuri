import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/ui.dart';
import '../sensors/sensor_manager.dart';
import '../sensors/sensors_screen.dart';
import 'resting_widgets.dart';

/// Gurtzeile oben im Einstieg der Morgenmessung (Design `morgen/Main`) nach
/// dem Verbindungsstand des Sensordienstes (FR-0226): „verbunden: Name“,
/// „Bluetooth aus“ mit „Bluetooth einschalten“, „verbinde …“, „nicht
/// gefunden“ mit „Erneut versuchen“ oder „kein Gurt“. Ohne Gurt führt
/// „Gurt verbinden“ in die Geräteauswahl der Sensorverwaltung und danach
/// zurück in den Einstieg. Die Messung geht in jedem Stand, auch ohne Gurt.
class MorningBeltRow extends StatelessWidget {
  const MorningBeltRow({super.key, required this.manager});

  final SensorManager manager;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context).textTheme;
    final c = RamuriColors.of(context);
    return ListenableBuilder(
      listenable: manager,
      builder: (context, _) {
        final status = manager.connectionStatus;
        final connected = status == SensorConnectionStatus.connected;
        String? name;
        for (final e in manager.knownEntries) {
          if (e.state == SensorLinkState.connected) {
            name = e.name;
            break;
          }
        }
        final (text, note) = switch (status) {
          SensorConnectionStatus.connected => (
            name == null || name.isEmpty
                ? l10n.morningGurtConnectedNoName
                : l10n.morningGurtConnected(name),
            null,
          ),
          SensorConnectionStatus.bluetoothOff => (
            l10n.morningGurtBluetoothOff,
            l10n.morningGurtNoteBluetoothOff,
          ),
          SensorConnectionStatus.connecting => (
            l10n.morningGurtConnecting,
            l10n.morningGurtNoteConnecting,
          ),
          SensorConnectionStatus.notFound => (
            l10n.morningGurtNotFound,
            l10n.morningGurtNoteNotFound,
          ),
          SensorConnectionStatus.none => (
            l10n.morningGurtNone,
            l10n.morningGurtNoteNone,
          ),
        };
        final action = switch (status) {
          SensorConnectionStatus.bluetoothOff => _button(
            'morning_gurt_bluetooth',
            l10n.sensorsBluetoothEnable,
            manager.enableBluetooth,
          ),
          SensorConnectionStatus.notFound => _button(
            'morning_gurt_retry',
            l10n.sensorsRetry,
            // Derselbe Auslöser wie das Öffnen des Einstiegs.
            manager.connectBestKnown,
          ),
          SensorConnectionStatus.none => _button(
            'morning_gurt_pick',
            l10n.morningGurtPick,
            () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (_) => SensorsScreen(manager: manager),
              ),
            ),
          ),
          SensorConnectionStatus.connected ||
          SensorConnectionStatus.connecting => null,
        };
        return RestingCard(
          radius: 24,
          child: Column(
            key: const Key('morning_gurt'),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  ExcludeSemantics(
                    child: Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color: c.tint,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(
                        Icons.monitor_heart_outlined,
                        size: 20,
                        color: connected ? c.action : c.textMuted,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l10n.morningGurtLabel,
                          style: theme.labelSmall!.copyWith(color: c.textMuted),
                        ),
                        Semantics(
                          liveRegion: true,
                          child: Text(
                            text,
                            key: const Key('morning_gurt_text'),
                            style: theme.titleSmall,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (action != null) ...[
                    const SizedBox(width: 8),
                    // Längere Beschriftungen brechen um statt überzulaufen.
                    Flexible(child: action),
                  ],
                ],
              ),
              if (note != null) ...[
                const SizedBox(height: 8),
                Text(
                  note,
                  key: const Key('morning_gurt_note'),
                  style: theme.bodySmall,
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  /// Knopf rechts in der Zeile, Mindesthöhe 48.
  Widget _button(String key, String label, VoidCallback onPressed) =>
      ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: OutlinedButton(
          key: Key(key),
          onPressed: onPressed,
          child: Text(label, textAlign: TextAlign.center),
        ),
      );
}
