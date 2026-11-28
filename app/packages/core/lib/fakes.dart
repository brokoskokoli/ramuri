/// Fakes der Ports für Tests und den Debug-Einstieg (`app/lib/main_debug.dart`,
/// `app/lib/debug/`). Nie im Produktionscode: Die Architekturprüfung
/// (`tool/check_architecture.py`) macht jeden Import außerhalb davon rot.
library;

export 'fakes/fake_archive_crypto.dart';
export 'fakes/fake_archive_sink.dart';
export 'fakes/fake_archive_source.dart';
export 'fakes/fake_cadence_sensor.dart';
export 'fakes/fake_clock.dart';
export 'fakes/fake_consented_source.dart';
export 'fakes/fake_database_files.dart';
export 'fakes/fake_file_handoff.dart';
export 'fakes/fake_health_connect.dart';
export 'fakes/fake_health_import_store.dart';
export 'fakes/fake_heart_rate_sensor.dart';
export 'fakes/fake_key_store.dart';
export 'fakes/fake_location_access.dart';
export 'fakes/fake_location_source.dart';
export 'fakes/fake_permission_status.dart';
export 'fakes/fake_ppg_camera.dart';
export 'fakes/fake_recording_service.dart';
export 'fakes/fake_reminder_scheduler.dart';
export 'fakes/fake_storage.dart';
export 'fakes/fake_storage_data.dart';
export 'fakes/fake_voice.dart';
