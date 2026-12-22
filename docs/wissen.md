# Wissen aus den bisherigen Chats

Was Noah will und was beim Bauen gelernt wurde. Zusammengetragen aus gespeicherten Notizen, 55 Commits, Release-Notizen und Code. Vor größeren Änderungen lesen. Neues hier eintragen, nicht in der `CLAUDE.md`.

## Was die App sein soll

- Kamera wie die App Framed: Aufbau, Farben, Schrift und Funktionen dürfen ähneln, Inhalte sind eigene.
- Ablauf: Scan auf Knopfdruck, automatisch heranzoomen, auslösen, Foto sofort fertig entwickelt.
- Gründlicher Scan, ein einziger Rahmen, mutiger Zuschnitt. Der Hinweis-Stil ist wählbar (kurz, mit Grund, Fotolehrer).
- Kein eigener Rahmen-Modus.
- Name immer „LarpCam“: großes L, großes C, der Rest klein. Früher Bildsucher. Anspielung auf „larpen“.
- Gestaltung darf nicht nach KI aussehen.

## Wie gearbeitet wird

- Noah testet jeden Build selbst auf einem iPhone mit Apple Intelligence und schickt Screenshots oder die Diagnose-ZIP aus dem Entwicklermodus. Diese zuerst auswerten, dann ändern.
- Auslieferung ist eine unsignierte IPA als GitHub-Release.
- Das Repo ist öffentlich, damit die Actions-Minuten reichen. Nichts Privates hineinlegen.

## Was schon versucht wurde

Nicht ohne neuen Grund wiederholen.

| Versucht | Ergebnis |
| --- | --- |
| Hintergrund-Unschärfe im Kino-Modus automatisch | Entfernt, Segmentierung nicht sauber genug |
| Scan läuft von selbst | Ersetzt durch Knopfdruck. `autoScan` ist als Einstellung noch da, Standard aus |
| Auslösen, sobald der Rahmen passt | Nur noch nach echter Führung, bei Menschen wartet die App höchstens zwei Sekunden auf offene Augen |
| Scan und Apple Intelligence hintereinander | Sucher fror ein. Jetzt eigene Warteschlange, ihr Hinweis kommt notfalls nach |
| KI-Bilder über Bitmaps ein- und ausgeben | LaMa lag versetzt. Jetzt über Pixelpuffer |
| GAIC mit Profi-Fotos nachtrainiert | Auf dem Testsatz nicht besser (IoU 0,680 vorher und nachher). Original wird ausgeliefert |
| Training mit dem ganzen Bild als Vergleich | Das Netz fand eine Abkürzung. Jetzt Profi-Rahmen als Vergleich |
| Halation und Glow auf das ganze Bild | Nur noch auf echten Lichtern |
| Starker Weißabgleich | Nur zum Teil, damit Abend- und Kunstlicht ihre Stimmung behalten |

## Regeln beim Ausschnitt

- Menschen und Gesichter nie anschneiden.
- Horizont nicht durch die Mitte, lieber auf ein Drittel.
- Hauptmotiv: Menschen vor Objekten, dann nah und groß.
- Serie: ein schon fotografierter Rahmen wird nicht noch einmal vorgeschlagen.
- Schwache Szenen ehrlich melden (`Guide.weak`) statt etwas zu erfinden.

## Regeln beim Entwickeln

- Looks bleiben ruhig: färben, nicht umbauen. Lichter und Hauttöne schützen.
- Dunkle Szenen bleiben dunkel. Erst entrauschen, dann Korn.
- Schwarzweiß nur bei wenig echter Farbe und kräftigen Tonwerten. Gesichter, Essen, Blumen und Sonnenuntergänge bleiben farbig.
- Gleiche Szene kurz hintereinander bekommt denselben Look.
- KI-Retusche ändert Licht und Farbe, nie Gesichter oder Formen. Das Original bleibt immer erhalten.

## Verlauf

| Stand | Inhalt |
| --- | --- |
| 15.12.2026 | Start als Bildsucher, Editor, Bibliothek, Posen, LUTs, KI-Modelle, Motiv-Modi |
| 16.12.2026 | Video-Modi, neues Design nach Framed, Entwickler neu, Entwicklermodus |
| 17.12.2026 | GAIC zusammen mit Apple Intelligence |
| 21.12.2026 | Training, gelernter Geschmack, schneller Scan, Serien |
| 22.12.2026 | Tempo und Querformat, danach Version 4.0 mit Look-Vorschlägen, Filterleiste, KI-Fotografen und KI-Retusche |
