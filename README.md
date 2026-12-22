# LarpCam

Private Experiment: eine iOS-Kamera, die den Bildausschnitt findet, dich hinführt, auslöst und das Foto wie im Labor entwickelt. Inspiriert von den Apps Framed und Doka. Alle Texte, Looks, Posen und Grafiken sind eigene Umsetzungen.

**Download:** [neuester Build](https://github.com/noahschaefer44-wq/larpcam/releases/latest) als unsignierte IPA, zu installieren mit AltStore, Sideloadly oder TrollStore.

## Wie es arbeitet

1. **Scan** auf Knopfdruck: vier Bilder in gut einer halben Sekunde, gerechnet wird schon beim Sammeln. Apples Vision findet die Motive (Personen, Gesichter, Vordergrund-Masken), das Tiefenmodell sagt, was vorne liegt.
2. **GAIC** bewertet gut 300 Ausschnitte im gewählten Format, gemittelt über zwei Bilder. Regeln verhindern angeschnittene Gesichter und Motive am Rand, ein Horizont soll nicht mittig liegen.
3. **Apple Intelligence** (auf dem Gerät) wählt das Hauptmotiv, schreibt den Hinweis und schlägt eine Stimmung vor. Bei Uneinigkeit entscheiden die Regeln.
4. **Führung:** gelber Rahmen, am Motiv verankert, mit Bewegungssensor. Mittig gehalten zoomt die Kamera, vibriert und löst aus, bei Menschen erst mit offenen Augen.
5. **Entwickler:** Belichtung, Weißabgleich und Tonwerte, dann Farbe oder Schwarzweiß nach der Farbigkeit (Hasler und Süsstrunk), dann ein ruhiger Look. Hauttöne werden geschützt, dunkle Bilder vor dem Korn entrauscht.
6. **Look-Vorschläge:** Nach dem Scan zeigt der Sucher live bis zu vier passende Looks mit Begründung. Der gewählte Look geht so ins Foto.
7. **KI-Fotografen:** Paparazzo, Naturfilmer, Reporter, Foodblogger, Architekt und Flohmarktkamera bevorzugen andere Ausschnitte und Looks. Ein angetipptes Motiv hat Vorrang.
8. **KI-Retusche:** neues Licht (Blitz, Gegenlicht, Nebel und mehr) aus Tiefe und Motivmaske, als neues Foto. Gesichter und Formen bleiben unverändert.
9. **Lernen:** Jede Korrektur am Zuschnitt verschiebt einen kleinen, begrenzten Bonus zur GAIC-Wertung (paarweises Lernen auf dem Gerät).

## Training

`tools/train_gaic.py` stimmt den Bewertungskopf von GAIC nach. Der Bildleser bleibt unverändert. Ausgeliefert wird der neue Kopf nur, wenn er auf zurückgehaltenen Testbildern messbar besser ist. Das Ergebnis steht in den Release-Notizen jedes Builds.

| Quelle | Wofür | Lizenz |
| --- | --- | --- |
| [GAIC](https://github.com/HuiZeng/Grid-Anchor-based-Image-Cropping-Pytorch), Zeng, Li, Cao, Zhang, TPAMI 2020; Gewichte aus [GAIC-Pytorch](https://github.com/bo-zhang-cs/GAIC-Pytorch) | Netz und Ausgangsgewichte | MIT |
| [FCDB](https://github.com/yiling-chen/flickr-cropping-dataset), Chen et al., WACV 2017 | Rangurteile und beste Ausschnitte von Annotatoren (Training), Testsatz (Bewertung mit IoU und Randabweichung) | MIT, Bilder nur für Forschung |
| [Unsplash Lite](https://unsplash.com/data) | 2.500 beliebte Profi-Fotos: Rangverlust „Profi-Rahmen schlägt Ausschnitt“ (nach Chen et al. 2017, *Learning to Compose with Professional Photographs on the Web*); Helligkeitsziele für den Entwickler | Unsplash Dataset License |
| Hasler und Süsstrunk, *Measuring colourfulness in natural images*, 2003 | Farbigkeit für Farbe oder Schwarzweiß | Verfahren |

Weitere Modelle und Schriften (LaMa, Real-ESRGAN, Depth Anything V2, NIMA, Stable Diffusion, Instrument Serif, EB Garamond, Playfair Display, Courier Prime) stehen in der App unter Einstellungen → Lizenzen und Quellen.

## Bauen

GitHub Actions baut bei jedem Push auf `main`:

- `GAIC umwandeln` lädt Gewichte und Daten, trainiert, wandelt in Core ML und legt das Ergebnis in den Zweig `gaic-model`. Danach startet der App-Build automatisch.
- `IPA bauen` holt die Modelle (zwischengespeichert), baut ohne Signatur, prüft Bildverarbeitung und GAIC im Simulator gegen die Python-Referenz und veröffentlicht ein Release. Die letzten 8 Releases bleiben erhalten.
