---
id: FEAT-002
title: Sensoren und Fitnessgeräte
status: Teilweise Approved
owner: TBD
source_refs: [SRC-001]
related_requirements: [FR-0007, FR-0008, FR-0009, FR-0010, FR-0011, FR-0012, FR-0013, FR-0014, FR-0015, FR-0016, FR-0017, FR-0018, FR-0019, FR-0020, FR-0021, FR-0213, FR-0226, FR-0227]
---

# Sensoren und Fitnessgeräte

## Ziel
Der Nutzer verwendet seine bevorzugten Herzfrequenzquellen ohne Bindung an einen Hersteller (CON-0003).

## Scope
- Direkte Herzfrequenzmessung und Sensorverwaltung
- Erweiterte Sensordaten, sofern das Gerät sie liefert

## Nicht im Scope
- Import aus Gesundheitsplattformen: siehe [health-import.md](health-import.md)

## Funktionale Anforderungen

### FR-0007 — Unterstützte Gerätekategorien
- **Status:** Approved | **Phase:** 1
- **Quelle:** SRC-001 §3 und §3.1, Z. 63–74
- **Verwandt:** CON-0003, OQ-0009, ACC-02

Die App unterstützt verschiedene Quellen für Herzfrequenzdaten: Bluetooth-Brustgurte, Bluetooth-Oberarmsensoren, Fitnessuhren mit Herzfrequenz-Broadcast, Fitnessarmbänder mit geeigneter Schnittstelle, Kopfhörer mit integrierter Herzfrequenzmessung und weitere kompatible Herzfrequenzsensoren.

Phase 1 nennt nur „kompatible Bluetooth-Pulssensoren“ (SRC-001 §24, Z. 1339).

**Akzeptanzkriterien:**
- [ ] Ein kompatibler Bluetooth-Pulssensor lässt sich verbinden und während eines Laufs live auslesen (ACC-02).

### FR-0008 — Automatische Erkennung standardisierter Geräte
- **Status:** Approved | **Phase:** 1
- **Quelle:** SRC-001 §3.1, Z. 76
- **Verwandt:** FR-0011

Die App soll standardisierte Bluetooth-Herzfrequenzgeräte automatisch erkennen können.

**Akzeptanzkriterien:**
- [ ] Ein standardisiertes Gerät in Reichweite erscheint ohne herstellerspezifische Einrichtung als verfügbares Gerät.

### FR-0009 — Ergänzende Uhrenanwendung
- **Status:** Draft | **Phase:** 4 (möglich)
- **Quelle:** SRC-001 §3.1, Z. 78
- **Verwandt:** OQ-0009, OQ-0017

Fitnessuhren ohne standardisierte Live-Übertragung sollen gegebenenfalls durch eine ergänzende Uhrenanwendung unterstützt werden können.

### FR-0010 — Herstellerspezifische Anbindungen sind optional
- **Status:** Draft | **Phase:** 4 (möglich)
- **Quelle:** SRC-001 §3.1, Z. 80
- **Verwandt:** CON-0003, OQ-0009, OQ-0017

Herstellerspezifische Anbindungen sind optionale Erweiterungen.

**Akzeptanzkriterien:**
- [ ] Grundfunktionen setzen keine herstellerspezifische Anbindung voraus.

### FR-0011 — Geräte suchen
- **Status:** Approved | **Phase:** 1
- **Quelle:** SRC-001 §3.2, Z. 84–86
- **Verwandt:** FR-0008

Der Nutzer kann verfügbare Geräte suchen.

**Akzeptanzkriterien:**
- [ ] Die Suche listet verfügbare kompatible Geräte auf.

### FR-0012 — Gerät verbinden und trennen
- **Status:** Approved | **Phase:** 1
- **Quelle:** SRC-001 §3.2, Z. 87
- **Verwandt:** ACC-02

Der Nutzer kann ein Gerät verbinden und trennen.

**Akzeptanzkriterien:**
- [ ] Nach dem Verbinden liefert das Gerät Werte; nach dem Trennen nicht mehr.

### FR-0013 — Mehrere bekannte Geräte speichern
- **Status:** Approved | **Phase:** 1
- **Quelle:** SRC-001 §3.2, Z. 88

Der Nutzer kann mehrere bekannte Geräte speichern.

**Akzeptanzkriterien:**
- [ ] Mindestens zwei Geräte bleiben als bekannt gespeichert.

### FR-0014 — Bevorzugtes Gerät festlegen
- **Status:** Approved | **Phase:** 1
- **Quelle:** SRC-001 §3.2, Z. 89
- **Verwandt:** FR-0019, FR-0227

Der Nutzer kann ein bevorzugtes Gerät festlegen.

**Akzeptanzkriterien:**
- [ ] Die Festlegung bleibt gespeichert und ist änderbar.

### FR-0015 — Aktuelle Herzfrequenz anzeigen
- **Status:** Approved | **Phase:** 1
- **Quelle:** SRC-001 §3.2, Z. 90

Die aktuelle Herzfrequenz eines verbundenen Geräts wird angezeigt.

**Akzeptanzkriterien:**
- [ ] Bei einem verbundenen Sensor ist der aktuelle Wert sichtbar.

### FR-0016 — Batteriestand anzeigen, sofern bereitgestellt
- **Status:** Approved | **Phase:** 1
- **Quelle:** SRC-001 §3.2, Z. 91

Der Batteriestand wird angezeigt, sofern das Gerät ihn bereitstellt.

**Akzeptanzkriterien:**
- [ ] Liefert das Gerät keinen Batteriestand, wird kein erfundener Wert angezeigt.

### FR-0017 — Verbindungsabbrüche erkennen
- **Status:** Approved | **Phase:** 1
- **Quelle:** SRC-001 §3.2, Z. 92
- **Verwandt:** FR-0036, FR-0056, ACC-03, FR-0226, PAR-250, OQ-0064

Verbindungsabbrüche werden erkannt.

**Akzeptanzkriterien:**
- [ ] Ein Abbruch ist im Sensorstatus sichtbar.
- [ ] Die Zeit ohne Werte wird nicht als Nullmessung gespeichert (FR-0056).
- [ ] Nach einem Abbruch verbindet die App dasselbe Gerät neu: während einer Aufzeichnung ohne Frist, sonst höchstens bis zum Ablauf der Frist PAR-250 nach dem Abbruch bzw. nach dem Ende der Aufzeichnung. Danach gilt das Gerät als nicht gefunden (FR-0226).

### FR-0018 — Datenquelle während des Trainings wechseln
- **Status:** Approved | **Phase:** 1
- **Quelle:** SRC-001 §3.2, Z. 93
- **Verwandt:** FR-0019, FR-0020, OQ-0018, OQ-0064

Der Nutzer kann während eines Trainings die Datenquelle wechseln.

**Akzeptanzkriterien:**
- [ ] Ein Wechsel unterbricht die laufende Aufzeichnung nicht.
- [ ] Während eines Laufs wechselt die App nicht automatisch zum bevorzugten Gerät zurück (OQ-0037).
- [ ] Nach dem Wechsel ist die Herkunft der Werte je Zeitabschnitt erkennbar.

### FR-0019 — Eindeutige Priorisierung ohne Vermischung
- **Status:** Approved | **Phase:** 1
- **Quelle:** SRC-001 §3.2, Z. 95
- **Verwandt:** FR-0014, OQ-0018

Bei mehreren aktiven Herzfrequenzquellen muss eine eindeutige Priorisierung erfolgen. Unterschiedliche Messwerte dürfen nicht unkontrolliert vermischt werden.

**Akzeptanzkriterien:**
- [ ] Bei zwei aktiven Quellen ist für jeden verwendeten Wert eindeutig, aus welcher Quelle er stammt; Werte werden nicht unkontrolliert vermischt.
- [ ] Das bevorzugte Gerät hat Vorrang; ein Wechsel erfolgt nur manuell oder nach einem Verbindungsabbruch (OQ-0018).

### FR-0020 — Herkunft der Messwerte dokumentieren
- **Status:** Approved | **Phase:** 1
- **Quelle:** SRC-001 §3.2, Z. 97
- **Verwandt:** SEC-0005

Die App dokumentiert, von welchem Gerät die Messwerte stammen.

**Akzeptanzkriterien:**
- [ ] Für einen gespeicherten Lauf ist das Quellgerät der Herzfrequenz abrufbar.

### FR-0226 — Bluetooth-Zustand prüfen und Verbindungsversuch begrenzen
- **Status:** Approved | **Phase:** 1
- **Quelle:** SRC-003 (Maintainer 2026-12-04)
- **Verwandt:** FR-0011, FR-0012, FR-0017, FR-0210, FR-0221, FR-0227, PAR-250, OQ-0064

Vor jeder Gerätesuche und vor jedem Verbindungsversuch prüft die App, ob Bluetooth eingeschaltet ist. Das gilt für das Verbinden und Suchen von Hand in der Sensorverwaltung, für das automatische Verbinden beim Öffnen von „Lauf vorbereiten“ (FR-0227) und der Tagesmessung und für das Neuverbinden nach einem Abbruch. Ist Bluetooth ausgeschaltet, beginnt die App weder Suche noch Versuch und zeigt statt „Verbindung wird aufgebaut“ den Hinweis „Bluetooth ist ausgeschaltet. Schalte Bluetooth ein, um den Pulssensor zu verbinden.“ mit dem Knopf „Bluetooth einschalten“. Ein Verbindungsversuch endet spätestens nach der Frist PAR-250; danach zeigt die App „Der Pulssensor wurde nicht gefunden. Prüfe, ob er angelegt und in der Nähe ist, und versuche es erneut.“

**Festlegungen:**
- Von Hand kommt zuerst die Bluetooth-Berechtigung (ADR-0006 Punkt 3), dann die Prüfung. Automatisch wird nur geprüft und verbunden, wenn ein Gerät gespeichert und die Berechtigung schon erteilt ist; sonst bleibt die Anzeige unverändert.
- Lässt sich der Zustand nicht lesen, gilt Bluetooth als eingeschaltet.
- Geht Bluetooth während einer Suche, eines Versuchs oder einer Verbindung aus, enden Suche und Versuch; es gilt der Hinweis „Bluetooth ist ausgeschaltet“, nicht „nicht gefunden“.
- „Bluetooth einschalten“ öffnet die Abfrage des Systems. Sobald Bluetooth eingeschaltet ist – über den Knopf oder anders –, holt die App den zurückgehaltenen Verbindungsversuch von selbst nach. Eine Suche startet der Nutzer neu.
- Der zurückgehaltene Versuch verfällt, wenn der Nutzer das Gerät trennt oder löscht, beim automatischen Verbinden außerdem, wenn die auslösende Seite ohne laufende Aufzeichnung geschlossen wird.
- Nach „nicht gefunden“ bleibt das Gerät gespeichert. Einen neuen Versuch gibt es erst durch den Nutzer oder beim nächsten Öffnen von „Lauf vorbereiten“ bzw. der Tagesmessung.
- Scheitert ein Versuch vor der Frist aus anderem Grund, bleibt es beim bisherigen Hinweis.
- Die Suche von „Automatisch“ (FR-0227) zählt als Versuch: Sie endet spätestens nach PAR-250 und zeigt bis dahin „verbindet“.

**Anzeige:** Den Stand des Verbindens – verbunden, Bluetooth aus, verbindet, nicht gefunden – zeigen außer der Sensorverwaltung auch die Gurtzeile der Tagesmessung, die Zeile „Pulssensor“ auf „Lauf vorbereiten“ (FR-0210) und der Sensorstatus im laufenden Lauf. Bei „Bluetooth aus“ steht dort „Bluetooth einschalten“, bei „nicht gefunden“ in der Tagesmessung und auf „Lauf vorbereiten“ „Erneut versuchen“; das startet denselben Versuch wie das Öffnen der Seite. Im laufenden Lauf gibt es „nicht gefunden“ nicht, weil die App dort ohne Frist neu verbindet (FR-0017). Tagesmessung und Lauf sind in jedem Stand ohne Sensor möglich (FR-0035); nur die andere Sportart bleibt ohne verbundenen Sensor gesperrt (FR-0221).

**Akzeptanzkriterien:**
- [ ] Bei ausgeschaltetem Bluetooth zeigt die Sensorverwaltung nach „Verbinden“ oder „Geräte suchen“ den Hinweis mit „Bluetooth einschalten“ und nie „Verbindung wird aufgebaut“.
- [ ] Nach dem Einschalten verbindet die App das gewählte Gerät, ohne dass der Nutzer erneut tippt.
- [ ] Ein Versuch zu einem nicht erreichbaren Gerät endet nach der Frist PAR-250 mit dem Hinweis „nicht gefunden“; danach läuft kein weiterer Versuch.
- [ ] Ohne gespeichertes Gerät oder ohne Bluetooth-Berechtigung liest die App den Bluetooth-Zustand nicht von selbst.
- [ ] Bei ausgeschaltetem Bluetooth zeigen Tagesmessung und „Lauf vorbereiten“ mit gespeichertem Gerät „Bluetooth aus“ mit „Bluetooth einschalten“ statt „verbinde …“; nach dem Einschalten verbindet die App von selbst.
- [ ] Ist das Gerät nicht erreichbar, zeigen beide nach der Frist PAR-250 „nicht gefunden“ mit „Erneut versuchen“.
- [ ] Wird Bluetooth während eines Laufs ausgeschaltet, zeigt der Sensorstatus „Bluetooth aus“; nach dem Einschalten liefert derselbe Sensor wieder Werte für diesen Lauf.

### FR-0227 — Pulssensor für den Lauf wählen
- **Status:** Approved | **Phase:** 1
- **Quelle:** SRC-003 (Maintainer 2026-12-13)
- **Verwandt:** FR-0013, FR-0014, FR-0019, FR-0210, FR-0226, PAR-250, PAR-256

Für den Lauf gilt eine Wahl des Pulssensors: „Automatisch“ oder ein bestimmtes gespeichertes Gerät. Gewählt wird auf „Lauf vorbereiten“ (FR-0210). Die Wahl bleibt gespeichert, bis der Nutzer sie ändert; ohne Wahl gilt „Automatisch“. Beim Öffnen von „Lauf vorbereiten“ und bei „Erneut versuchen“ verbindet die App höchstens ein Gerät.

**Festlegungen:**
- „Automatisch“: Ist schon ein gespeichertes Gerät verbunden, bleibt es. Sonst sucht die App kurz nach gespeicherten Pulssensoren in der Nähe und verbindet das erste gefundene in dieser Reihenfolge: das bevorzugte Gerät (FR-0014), dann die übrigen nach der letzten erfolgreichen Verbindung, die jüngste zuerst, dann Geräte ohne Verbindung, das zuletzt hinzugefügte zuerst. Wird zuerst ein Gerät gefunden, das nicht an erster Stelle steht, wartet die App höchstens PAR-256 auf ein früheres. Geräte außer Reichweite verzögern das Verbinden nicht.
- Findet die Suche innerhalb der Frist PAR-250 kein gespeichertes Gerät, zeigt die App „nicht gefunden“ (FR-0226). Ist keine Suche möglich, versucht die App direkt das erste Gerät der Reihenfolge.
- Bestimmtes Gerät: Die App verbindet nur dieses Gerät, ohne Suche, auch wenn andere gespeicherte Geräte erreichbar sind, und trennt ein anderes verbundenes Gerät. Erreicht sie es nicht innerhalb PAR-250, zeigt sie „nicht gefunden“; ein anderes Gerät verbindet sie nicht.
- Eine Änderung der Wahl wirkt sofort. Wird „Automatisch“ gewählt, bleibt ein verbundenes gespeichertes Gerät verbunden. Während einer Aufzeichnung wird nur die Wahl gespeichert; im Lauf gelten FR-0017 bis FR-0019.
- Wird das gewählte Gerät gelöscht, gilt wieder „Automatisch“.
- Bluetooth-Prüfung, Berechtigung und Zurückhalten bei ausgeschaltetem Bluetooth wie FR-0226. Die Tagesmessung verbindet weiter das zuletzt genutzte Gerät (FR-0226).

**Akzeptanzkriterien:**
- [ ] Mit zwei erreichbaren gespeicherten Geräten und „Automatisch“ verbindet die App nur eines, das bevorzugte bzw. zuletzt genutzte.
- [ ] Ist nur ein späteres Gerät der Reihenfolge erreichbar, verbindet die App es spätestens PAR-256 nach seinem Fund, ohne auf die Frist der übrigen zu warten.
- [ ] Mit einem gewählten Gerät verbindet die App nur dieses, auch wenn ein anderes gespeichertes erreichbar ist; ist es nicht erreichbar, zeigt sie nach PAR-250 „nicht gefunden“.
- [ ] Die Wahl bleibt nach einem Neustart erhalten.

### FR-0021 — Erweiterte Sensordaten aufzeichnen
- **Status:** Draft | **Phase:** 4
- **Quelle:** SRC-001 §3.3, Z. 101–109
- **Verwandt:** OQ-0013

Falls vorhanden, können zusätzlich RR-Intervalle, Herzfrequenzvariabilität (HRV), Laufkadenz, Laufleistung (Watt) und zusätzliche Bewegungsdaten aufgezeichnet werden. Die Verfügbarkeit ist geräteabhängig.

**Akzeptanzkriterien:**
- [ ] Ein Gerät ohne diese Daten führt zu keinem Fehler und zu keinen Ersatzwerten.

### FR-0213 — RR-Intervalle als Rohdaten speichern
- **Status:** Approved | **Phase:** 2
- **Quelle:** SRC-003 (Maintainer 2026-11-09)
- **Verwandt:** FR-0021, FR-0019, SEC-0001, DEC-0072

Sendet der Pulssensor RR-Intervalle in der Heart Rate Measurement (`0x2A37`), speichert die App sie während des Laufs als Rohdaten mit, zusammen mit Zeitbezug und Quellgerät. So lassen sich spätere Auswertungen (etwa Tagesmessung, DFA α1, Ermüdung im langen Lauf) rückwirkend auf alle Läufe anwenden. Phase 2 speichert nur; Auswertung und Anzeige gehören nicht dazu.

**Akzeptanzkriterien:**
- [ ] RR-Intervalle eines Geräts, das sie sendet, werden vollständig und in der empfangenen Auflösung (1/1024 s) gespeichert, je Wert mit Quellgerät und Zuordnung zum Empfangszeitpunkt.
- [ ] Ein Gerät ohne RR-Intervalle führt zu keinem Fehler und zu keinen Ersatzwerten; Puls und Aufzeichnung laufen unverändert.
- [ ] Die Daten sind Gesundheitsdaten (SEC-0001): verschlüsselt gespeichert, im Gesamtexport und Reimport enthalten, beim Löschen entfernt, nie in Logs.
- [ ] Die App zeigt in Phase 2 keine aus RR-Intervallen abgeleiteten Werte an.

Gespeichert werden nur die RR-Intervalle der aktiven Pulsquelle (wie der Puls, FR-0020); ein verbundener, nicht aktiver Gurt liefert keine. Bestätigt vom Maintainer am 2026-11-11 (K55).

## Abhängigkeiten
- Geräteschnittstelle: siehe [Verträge](../contracts/README.md)

## Offene Fragen
<!-- BEGIN OQ -->
- OQ-0009
- OQ-0013
- OQ-0017
- OQ-0018
- OQ-0064
<!-- END OQ -->

## Quellen
- SRC-001: §3 bis §3.3, Z. 61–109
