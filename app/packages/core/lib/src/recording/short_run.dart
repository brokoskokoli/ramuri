/// Gesamtzeit (FR-0052), unter der die App beim Beenden fragt, ob der Lauf
/// gelöscht werden soll (PAR-255, FR-0028).
const shortRunTotalTime = Duration(seconds: 60);

/// Ein beendeter Lauf mit dieser Gesamtzeit (inklusive Pausen) löst die
/// Frage nach dem Löschen aus (PAR-255); ab [shortRunTotalTime] nicht.
bool isShortRun(Duration totalTime) => totalTime < shortRunTotalTime;
