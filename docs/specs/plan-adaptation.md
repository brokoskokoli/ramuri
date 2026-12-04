---
id: FEAT-016
title: Adaptive Anpassung des Trainingsplans
status: Approved
owner: TBD
source_refs: [SRC-001]
related_requirements: [FR-0156, FR-0157, FR-0158, FR-0159, FR-0160, FR-0161, FR-0162, FR-0163, FR-0164, FR-0165, FR-0166, FR-0167, FR-0168, FR-0169, FR-0170, FR-0203, FR-0216, FR-0225]
---

# Adaptive Anpassung des Trainingsplans

## Ziel
Der Plan folgt den tatsächlich absolvierten Einheiten, statt statisch zu bleiben.

**Entschieden:** Inhalt und Intensität künftiger Einheiten passt die App selbst an und begründet größere Änderungen. Termine ändert sie nur nach Bestätigung (OQ-0011). Sie bleibt dabei innerhalb der Trainingstage und der maximalen Zeit je Einheit (OQ-0005).

## Funktionale Anforderungen

### FR-0156 — Fortlaufende Anpassung
- **Status:** Approved | **Phase:** 2
- **Quelle:** SRC-001 §17, Z. 1055
- **Verwandt:** CON-0006, OQ-0005, OQ-0011, OQ-0060

Der Trainingsplan wird fortlaufend an tatsächlich absolvierte Trainingseinheiten angepasst.

**Akzeptanzkriterien:**
- [ ] Nach einem abgeschlossenen Lauf spiegelt der Plan das Ergebnis wider.
- [ ] Inhalt und Intensität künftiger Einheiten ändern sich ohne Bestätigung; Terminänderungen gelten erst nach Bestätigung (OQ-0011).
- [ ] Automatische Änderungen überschreiten nie die Trainingstage und die maximale Zeit pro Einheit des Nutzers (OQ-0005).
- [ ] Die App fragt alle 2 Wochen „zu leicht, passt oder zu schwer?“ und passt die Wochenzeit an (PAR-200).
- [ ] Von selbst nimmt die App nur zurück und steigert nie stärker als PAR-193 (PAR-201).
- [ ] Ein Lauf am Tag einer offenen Einheit zählt ohne Rückfrage als diese Einheit, auch wenn der Plan erst danach angelegt wurde (PAR-231).

### FR-0157 — Auslöser einer Neuberechnung
- **Status:** Approved | **Phase:** 2, 3 (Erholung)
- **Quelle:** SRC-001 §17.1, Z. 1059–1069; §25 Nr. 9, Z. 1404
- **Verwandt:** ACC-09, FR-0039, OQ-0022, OQ-0058, OQ-0059

Eine Neuberechnung kann ausgelöst werden durch: abgeschlossenen Lauf, ausgefallenes Training, zusätzliches Training, deutliche Änderung der Trainingsbelastung, Veränderungen der langfristigen Leistungsentwicklung, veränderten Erholungszustand, Änderungen des Trainingsziels, Änderungen der verfügbaren Trainingstage und Nutzerfeedback zu Schmerzen, Krankheit oder Überlastung.

**Akzeptanzkriterien:**
- [ ] Der Plan reagiert auf zusätzliche und auf ausgefallene Einheiten (ACC-09).
- [ ] Jeder genannte Auslöser kann eine Neuberechnung des Plans auslösen.
- [ ] Eine Neuberechnung wegen eines veränderten Erholungszustands ändert nur die intensive Einheit an dessen Tag (PAR-173, OQ-0058).
- [ ] Der Auslöser „veränderter Erholungszustand“ (Teil „3 (Erholung)“) gilt nur, wenn der Plan auf „adaptiv“ steht (FR-0216, K61); die übrigen Auslöser gelten immer.
- [ ] Eine deutlich längere oder härtere Einheit löst bei „adaptiv“ eine Neuberechnung der laufenden Woche aus (PAR-235).

### FR-0158 — Mindestens wöchentliche Überprüfung
- **Status:** Approved | **Phase:** 2, 3 (Erholung)
- **Quelle:** SRC-001 §17.2, Z. 1073–1084
- **Verwandt:** OQ-0005, OQ-0011

Die App überprüft den Plan mindestens wöchentlich. Ausgewertet werden geplanter und tatsächlicher Umfang, durchgeführte Trainingsarten, Belastungsentwicklung, Leistungsentwicklung, Konsistenz der Teilnahme und verfügbare Erholungsdaten. Daraufhin werden zukünftige Einheiten angepasst.

**Akzeptanzkriterien:**
- [ ] Bei aktivem Plan findet mindestens wöchentlich eine Prüfung statt.
- [ ] Bereits absolvierte Einheiten bleiben unverändert.
- [ ] Verfügbare Erholungsdaten (Teil „3 (Erholung)“) verändern den Plan nur, wenn er auf „adaptiv“ steht (FR-0216, K61); die übrige Prüfung findet immer statt.

### FR-0159 — Kurzfristige Empfehlung vor einer Einheit
- **Status:** Approved | **Phase:** 2
- **Quelle:** SRC-001 §17.3, Z. 1088–1090
- **Verwandt:** FR-0179

Vor einer geplanten Trainingseinheit kann die App eine erneute Empfehlung ausgeben.

**Akzeptanzkriterien:**
- [ ] Eine geänderte Empfehlung nennt die ursprüngliche Einheit und den Grund.

### FR-0160 — Anpassung bei hoher Belastung
- **Status:** Approved | **Phase:** 2
- **Quelle:** SRC-001 §17.3, Z. 1092–1096
- **Verwandt:** OQ-0028

Beispiel: Aus einem intensiven Intervalltraining wird ein lockerer Dauerlauf oder ein Ruhetag.

**Akzeptanzkriterien:**
- [ ] Bei hoher Belastung kann die App statt des Intervalltrainings einen lockeren Dauerlauf oder Ruhetag empfehlen.

### FR-0161 — Anpassung bei deutlich besserer Leistungsentwicklung
- **Status:** Approved | **Phase:** 2
- **Quelle:** SRC-001 §17.3, Z. 1098–1102
- **Verwandt:** FR-0165

Beispiel: Ein Dauerlauf mit älterem Zieltempo erhält einen moderat aktualisierten Zielbereich auf Grundlage mehrerer geeigneter Einheiten.

**Akzeptanzkriterien:**
- [ ] Der Zielbereich ändert sich erst nach mehreren geeigneten Einheiten (PAR-186).

### FR-0162 — Anpassung bei ausgefallenem Training
- **Status:** Approved | **Phase:** 2
- **Quelle:** SRC-001 §17.3, Z. 1104–1108
- **Verwandt:** FR-0164, OQ-0011

Beispiel: Fällt das Intervalltraining am Dienstag aus, wird die Woche neu verteilt, ohne automatisch sämtliche ausgefallenen Einheiten nachzuholen.

**Akzeptanzkriterien:**
- [ ] Nach einem Ausfall enthält die Woche nicht automatisch alle ausgefallenen Einheiten zusätzlich.
- [ ] Neue Termine gelten erst nach Bestätigung (OQ-0011).

### FR-0163 — Anpassung bei Beschwerden oder Krankheit
- **Status:** Approved | **Phase:** 2
- **Quelle:** SRC-001 §17.3, Z. 1110–1114
- **Verwandt:** FR-0118, OQ-0026, OQ-0048

Beispiel: Statt eines langen Dauerlaufs schlägt die App keine intensive Einheit vor; bei entsprechenden Warnsignalen empfiehlt sie eine Trainingspause und gegebenenfalls eine medizinische Abklärung.

**Akzeptanzkriterien:**
- [ ] Nach gemeldeten Beschwerden oder Krankheit wird keine intensive Einheit vorgeschlagen; bei einem Warnsignal gilt FR-0203.
- [ ] Warnsignale sind vom Nutzer gemeldete Schmerzen, Krankheit oder Überlastung; die App empfiehlt dann mit festem, neutralem Text Pause und gegebenenfalls ärztliche Abklärung (OQ-0026).
- [ ] Die App leitet aus Messwerten keine medizinische Bewertung ab (OQ-0026).

### FR-0203 — Warnsignal melden und aufheben
- **Status:** Approved | **Phase:** 2
- **Quelle:** SRC-001 §17.3, Z. 1110–1114; SRC-003 (OQ-0055)
- **Verwandt:** FR-0163, FR-0118, OQ-0026, OQ-0048, OQ-0055, OQ-0058

Der Nutzer kann Schmerzen, Krankheit oder Überlastung jederzeit im Plan melden und die Meldung wieder aufheben. Solange sie besteht, plant die App nur Ruhetage (OQ-0058). Nach 7 Tagen erinnert sie an die Meldung.

Fester Text, Wortlaut vorbehaltlich der rechtlichen Prüfung (OQ-0048):

- **Deutsch:** „Du hast Beschwerden gemeldet. Wir empfehlen dir, das Training zu pausieren. Wenn die Beschwerden anhalten oder stark sind, lass sie ärztlich abklären. Diese App stellt keine Diagnose.“
- **Englisch:** “You reported symptoms. We recommend pausing your training. If they persist or are severe, please see a doctor. This app does not provide a diagnosis.”

**Akzeptanzkriterien:**
- [ ] Die Meldung ist ohne Bezug zu einem Lauf möglich.
- [ ] Solange sie besteht, enthält der Plan nur Ruhetage, auch nach einer Neuberechnung.
- [ ] Nach 7 Tagen erinnert die App daran; die Meldung endet nur durch den Nutzer.

### FR-0216 — Plan „adaptiv“ oder „fix“
- **Status:** Approved | **Phase:** 3
- **Quelle:** SRC-003 (Maintainer 2026-11-13, K61/K62)
- **Verwandt:** FR-0156, FR-0157, FR-0158, FR-0203, FR-0108, FR-0215

Am Trainingsplan wählt der Nutzer, ob Gesundheitsdaten den Plan verändern: „adaptiv“ oder „fix“. Vorgabe ist „fix“. Bei „fix“ werden Gesundheitsdaten (Readiness, Schlaf, HRV, Ruhepuls) weiter erhoben und angezeigt, verändern den Plan aber nicht. Die Anpassungen aus Phase 2 (wöchentliche Prüfung, Rückmeldung „zu leicht, passt oder zu schwer?“, Pausen und Wiedereinstieg) gelten in beiden Fällen; das Warnsignal (FR-0203) wirkt immer. Bei „adaptiv“ gelten zusätzlich die erholungsbasierten Anpassungen aus FR-0157, FR-0158 und PAR-173 sowie die Lockerung nach Beintraining (PAR-241, FR-0224) und nach der Morgenfrage „Beine“ (PAR-244, FR-0225) (Entscheidung des Maintainers, K61).

**Akzeptanzkriterien:**
- [ ] Der Schalter steht am Trainingsplan; ein neuer Nutzer startet mit „fix“.
- [ ] Bei „fix“ erscheinen Readiness und Gesundheitsdaten wie bei „adaptiv“, aber keine Einheit wird ihretwegen geändert oder neu berechnet.
- [ ] Wochenprüfung, Rückmeldung und Pausenregeln aus Phase 2 wirken bei „fix“ und „adaptiv“ gleich.
- [ ] Ein gemeldetes Warnsignal führt bei „fix“ und „adaptiv“ zu FR-0203.
- [ ] Bei „adaptiv“ wird die intensive Einheit nach PAR-173 gelockert; der Wechsel des Schalters ändert bereits absolvierte Einheiten nicht.
- [ ] Bei „adaptiv“ wird die harte Einheit an einem Abstandstag nach PAR-241 gelockert, bei „fix“ erscheint nur der Hinweis.
- [ ] Auf Abweichungen vom Plan reagiert der Plan nur bei „adaptiv“ mit Umfang und Art (PAR-235); bei „fix“ wird höchstens die nächste intensive Einheit nach hinten getauscht.
- [ ] Bei „adaptiv“ kann die App bei Unterforderung eine Steigerung anbieten (PAR-236); bei „fix“ nie.

### FR-0225 — Morgenfrage „Beine“
- **Status:** Approved | **Phase:** 3
- **Quelle:** SRC-003 (Maintainer 2026-11-21, DEC-0077)
- **Verwandt:** FR-0216, FR-0203, FR-0163, PAR-243, PAR-244, DEC-0074, OQ-0006

Die App fragt täglich freiwillig, wie sich die Beine anfühlen (Muskelkater, Schwere), in 5 Stufen mit der Mitte „wie sonst“ (PAR-243). Die Frage braucht keine Tagesmessung, keine Kamera und keine Uhr. Die Angabe gilt nur für ihren Ortstag. Sie geht nicht in die Readiness ein, ist kein Warnsignal (FR-0203) und kürzt keine Woche. Sie erweitert E4 (DEC-0074, DEC-0077).

**Akzeptanzkriterien:**
- [ ] Die Frage steht auf „Heute“ zu jeder Uhrzeit, wenn ein Plan besteht und kein Warnsignal aktiv ist; eine Angabe ist bis zum Ende des Ortstags änderbar und abwählbar.
- [ ] Unter der Frage führt ein Weg zu „Beschwerden melden“ (FR-0203); die Angabe selbst ist nie ein Warnsignal.
- [ ] Die Angabe geht in keinen Teil der Readiness ein (PAR-169 bleibt).
- [ ] Die Angabe wird gespeichert, exportiert und wieder eingelesen.
- [ ] Angabe 4: Hinweis bei geplanter harter Einheit oder langem Lauf, in beiden Modi (PAR-244).
- [ ] Angabe 5: Bei „adaptiv“ wird die harte Einheit des Tages locker, mit Begründung; bei „fix“ erscheint nur ein Hinweis; der lange Lauf bekommt nur einen Hinweis (PAR-244, FR-0216).
- [ ] Die Wirkung gilt nur für den Ortstag der Angabe und folgt einer Änderung der Angabe.

## Planungsregeln

Die Quelle leitet FR-0164 bis FR-0170 mit „Folgende Regeln gelten grundsätzlich“ ein (Z. 1118). Sie gelten also als Grundsatz; Ausnahmen nennt die Quelle nicht.

### FR-0164 — Kontinuität vor exaktem Nachholen
- **Status:** Approved | **Phase:** 2
- **Quelle:** SRC-001 §17.4 Nr. 1, Z. 1118–1120

Langfristige Kontinuität ist wichtiger als das exakte Nachholen einzelner Einheiten.

**Akzeptanzkriterien:**
- [ ] Siehe FR-0162.

### FR-0165 — Keine starke Erhöhung nach einer einzelnen Messung
- **Status:** Approved | **Phase:** 2
- **Quelle:** SRC-001 §17.4 Nr. 2, Z. 1121

Die Trainingsbelastung soll nicht aufgrund einer einzelnen positiven Messung stark erhöht werden.

**Akzeptanzkriterien:**
- [ ] Ein einzelner sehr guter Lauf führt nicht zu einer starken Belastungserhöhung.

### FR-0166 — Konservative Anpassung bei Überlastungssignalen
- **Status:** Approved | **Phase:** 2
- **Quelle:** SRC-001 §17.4 Nr. 3, Z. 1122
- **Verwandt:** OQ-0026, OQ-0028

Deutliche Überlastungssignale sollen konservative Anpassungen auslösen.

**Akzeptanzkriterien:**
- [ ] Ein Überlastungssignal erhöht die geplante Belastung nicht.

### FR-0167 — Pausen und Wiedereinstiege berücksichtigen
- **Status:** Approved | **Phase:** 2
- **Quelle:** SRC-001 §17.4 Nr. 4, Z. 1123
- **Verwandt:** OQ-0028, OQ-0059, OQ-0060

Pausen und Wiedereinstiege werden berücksichtigt.

**Akzeptanzkriterien:**
- [ ] Nach einer längeren Pause setzt der Plan nicht unverändert auf dem vorherigen Belastungsniveau fort.
- [ ] Der Neustart folgt PAR-202.

### FR-0168 — Ziel nur mit Zustimmung ändern
- **Status:** Approved | **Phase:** 2
- **Quelle:** SRC-001 §17.4 Nr. 5, Z. 1124

Ein Trainingsziel wird nicht ohne Zustimmung des Nutzers verändert.

**Akzeptanzkriterien:**
- [ ] Ohne Zustimmung bleibt das Ziel nach jeder Neuberechnung unverändert.

### FR-0169 — Nutzer behält die Kontrolle über Termine
- **Status:** Approved | **Phase:** 2
- **Quelle:** SRC-001 §17.4 Nr. 6, Z. 1125
- **Verwandt:** FR-0176, OQ-0011

Der Nutzer behält die Kontrolle über die Trainingstermine.

**Akzeptanzkriterien:**
- [ ] Der Nutzer kann jeden geplanten Termin selbst ändern.

### FR-0170 — Größere Änderungen begründen
- **Status:** Approved | **Phase:** 2
- **Quelle:** SRC-001 §17.4 Nr. 7, Z. 1126; §25 Nr. 10, Z. 1405
- **Verwandt:** FR-0180, ACC-10, OQ-0028, OQ-0060

Größere Änderungen werden begründet.

**Akzeptanzkriterien:**
- [ ] Jede größere Planänderung zeigt eine Begründung (ACC-10).
- [ ] Als größere Änderung gilt, was PAR-204 nennt.

## Offene Fragen
<!-- BEGIN OQ -->
- OQ-0005
- OQ-0006
- OQ-0011
- OQ-0022
- OQ-0026
- OQ-0028
- OQ-0048
- OQ-0055
- OQ-0058
- OQ-0059
- OQ-0060
<!-- END OQ -->

## Quellen
- SRC-001: §17, Z. 1053–1126; §25 Nr. 9 und 10
