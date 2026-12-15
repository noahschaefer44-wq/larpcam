# Bildsucher

iOS-Kamera-App: Sie erkennt, wo das Bild am schönsten wird, und führt dich mit Rahmen, Pfeil und Anweisungen dorthin. Danach stellt sie Zoom, Objektiv, Fokus, Belichtung und Blitz selbst ein. Voraussetzung ist iOS 18.

## Aufbau

| Baustein | Datei | Umsetzung |
|---|---|---|
| Kamera-Pipeline und Hardware | `CameraModel.swift` | AVFoundation mit Live-Pixelbuffer (YUV 4:2:0). Manuell einstellbar: ISO, Belichtungszeit, EV und Fokus. Objektivwechsel 0,5×, 1×, 2× und Tele über die virtuelle Mehrfachkamera |
| KI-Inferenz im Hintergrund | `CameraModel.swift` | Eigene Analyse-Queue, höchstens 15 Bilder pro Sekunde. Der Sucher läuft mit 60 Bildern pro Sekunde. Bei Wärme drosselt die App automatisch (`thermalState`) |
| Motiv und Saliency | `SceneAnalyzer.swift` | Vision auf der Neural Engine: Gesichter mit Blickrichtung, Personen, Körperpose (17 Gelenke), Saliency-Heatmap 68 × 68 und Bildsymmetrie |
| Ästhetik und Zuschnitt | `CropEngine.swift`, `Aesthetics.swift` | 140 Ausschnitte auf einem GAIC-Ankerraster (12 × 12), bewertet nach Drittelregel, Goldenem Schnitt, Symmetrie, Negativraum in Blickrichtung, Kopfraum, Gelenk-Anschnitten und Saliency-Anteil. Die besten 14 bewertet das Ästhetik-Modell |
| Zoom- und Bewegungsanweisung | `CameraScreen.swift` | Größe des Zielrahmens ergibt den Zoom, der Abstand der Mittelpunkte ergibt die Richtung |
| Sensorfusion | `CameraModel.swift` | CoreMotion-Gravitation für Roll (Wasserwaage) und Pitch. Stürzende Linien werden live gemeldet und im Foto per Perspektivkorrektur ausgeglichen (`Editor.swift`) |
| Licht und Belichtung | `ExposureMeter.swift` | Histogramm direkt auf der Y-Ebene: ausgebrannte Lichter, abgesoffene Schatten, Gegenlicht (Motiv gegen Umgebung). Daraus folgen eine EV-Empfehlung in Drittelstufen und eine Blitz-Empfehlung |
| Tracking und Glättung | `CameraModel.swift`, `Smoothing.swift` | `VNTrackObjectRequest` verfolgt das Motiv zwischen den Erkennungen. Ein Kalman-Filter mit konstanter Geschwindigkeit glättet Rahmen und Motivpunkt |
| GPU-Sucher und Looks | `Viewfinder.swift`, `Shaders.metal`, `Looks.swift` | MTKView: Das Kamerabild läuft mit einer 3D-LUT (25³) durch Core Image auf Metal. Rahmen, Raster, Pfeil und Wasserwaage zeichnet ein eigener Fragment-Shader |

## Funktionen wie Framed

- **Drei Modi:** Auto (KI findet den Ausschnitt), Rahmen (eigenen Ausschnitt ziehen, die App führt dich hin) und Pose (224 Posen mit Live-Abgleich der Gliedmaßen)
- **Rahmen anpassen:** Den Vorschlag verschieben oder per Zwei-Finger-Geste skalieren. Er wird danach verfolgt, „Lösen“ gibt ihn wieder frei
- **Sweet-Spot-Lock mit Hysterese:** Bei 85 % rastet der Rahmen ein und wird gelb, der Auslöser leuchtet auf, die Haptik meldet sich. Gelöst wird erst unter 78 %
- **Eine Anweisung zur Zeit**, Rangfolge: Horizont, Neigung, Objektiv oder Zoom, Position, Pose, Belichtung. Zum nächsten echten Objektiv lautet sie „Auf 2× wechseln“. EV-Empfehlungen und Objektive übernimmst du per Antippen
- **Aufnahme:** ProRAW auf Pro-Modellen, HEIC, Formate 3:4, 4:5, 1:1 und 9:16, Selfie-Kamera, Blitz, Tippen zum Fokussieren
- **Editor:** Looks auf dem echten Foto mit einstellbarer Stärke. Licht: Belichtung, Kontrast, Lichter, Schatten, Weiß, Schwarz, Fade, Temperatur, Tönung. Farbe: HSL-Mischer in 8 Farben, Color Grading, Gradationskurve, Kalibrierung, Dynamik. Effekte: Korn, Halation, Glow, Lichteinfall, Kratzer, Staub, Bewegung, Vignette. Rahmen: Ohne, Weiß, Papier, Schwarz, Negativ, Daten (Kamera, Brennweite, Blende, Zeit, ISO). Dazu ein Datumsstempel
- **Bibliothek:** Original plus Bearbeitung, jederzeit vom Original (auch RAW) neu bearbeitbar. Sichern in Fotos und Teilen, zum Beispiel zu Instagram

## KI-Ensemble

Die Bildwertung kommt aus drei Modellen auf der Neural Engine:
- Apples Ästhetik-Modell (`CalculateImageAestheticsScoresRequest`), Gewicht 45 %
- **NIMA Ästhetik**, Gewicht 40 %
- **NIMA Technik**, Gewicht 15 %. Es bewertet Schärfe, Rauschen und Belichtungsfehler.

Beide NIMA-Modelle stammen von [idealo/image-quality-assessment](https://github.com/idealo/image-quality-assessment) (MobileNet, Apache 2.0). Sie wurden mit `tools/nima_convert.py` aus den Keras-Gewichten nach PyTorch und weiter nach Core ML (FP16) umgewandelt. Geprüft gegen die Referenzwerte des Originals, zum Beispiel 6,47 statt 6,52 und 5,66 statt 5,58.

Schwache Szenen: Liegt die Wertung zweimal hintereinander unter 4 von 10 und ist kein Mensch im Bild, blendet die App Rahmen und Pfeil aus und schlägt einen anderen Blickwinkel vor.

## Film-LUTs

Mitgeliefert sind 347 Film-Simulationen aus [cyangraphics/clut](https://github.com/cyangraphics/clut) von Pat David, Marc Roovers und Juan Melara, unter CC BY-SA 4.0. `tools/hald2lut.py` rechnet die HaldCLUTs auf 33³ um. Eigene LUTs importierst du als 3D-`.cube` oder als HaldCLUT-PNG.

## IPA bauen ohne Mac

1. Lege auf GitHub ein neues Repository an und lade den Inhalt dieses Ordners hoch, auch den Ordner `.github`.
2. Öffne den Reiter **Actions**. Der Ablauf „IPA bauen“ startet von selbst und dauert etwa 5 Minuten.
3. Lade unter dem fertigen Lauf bei **Artifacts** die Datei `Bildsucher-ipa` herunter.
4. Installiere `Bildsucher.ipa` mit AltStore, Sideloadly oder TrollStore.

## Mit Mac

```
brew install xcodegen
xcodegen generate
open Bildsucher.xcodeproj
```
