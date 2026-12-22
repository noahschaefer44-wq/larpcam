# Architektur

## Vom Kamerabild zum Foto

1. `CameraModel` hält die `AVCaptureSession`. Bilder kommen auf `larpcam.video` an.
2. `ViewfinderRenderer` (`Viewfinder.swift`) zeichnet Bild, LUT und Rahmen mit Metal.
3. `analyze(_:)` läuft gedrosselt auf `larpcam.analysis`. Nach Druck auf Scan sammelt es vier ruhige Bilder und gibt sie an `runScan` auf `larpcam.scan`.
4. `SceneAnalyzer` liefert Motive (Vision), `GAIC` bewertet Ausschnitte, `CropTaste` addiert den gelernten Bonus, `ScanBrain` entscheidet. Der gewählte `Photographer` verschiebt die Wertung.
5. Der Rahmen hängt am Motiv: Verfolgung über Vision, dazwischen Vorhersage aus dem Bewegungssensor. `Smoothing.swift` glättet.
6. Zustand der Führung: `CameraModel.Guide` (idle, scanning, guiding, reached, weak, lost).
7. `Grade` ist der Filter im Sucher (Look oder LUT mit Stärke). Foto, Video und Vorschau nutzen dieselbe Rechnung. `LookPicker` schlägt nach dem Scan Looks vor.
8. Nach dem Auslösen bestimmt `AutoRecipe` die `EditParams`, `Develop` rendert daraus Vorschau und Export über dieselbe Kette.

## Warteschlangen

| Name | Aufgabe |
| --- | --- |
| `larpcam.session` | Kamera starten, stoppen, umbauen |
| `larpcam.video` | Bilder entgegennehmen, nie blockieren |
| `larpcam.analysis` | laufende Analyse |
| `larpcam.scan` | Scan, unabhängig vom Sucher |
| `larpcam.trails` | Langzeit |
| `larpcam.editor`, `larpcam.editor.thumbs`, `larpcam.thumbs` | Editor und Vorschauen |
| `larpcam.gradethumbs` | Filter-Vorschauen im Sucher |
| `larpcam.retouch` | KI-Retusche |

## CameraModel nach Abschnitten

`rg -n "// MARK" LarpCam/CameraModel.swift` zeigt den Einstieg: Start, Eigener Rahmen, Objektiv und Zoom, Manuelle Steuerung, Ausrichtung, Auslösen, Analyse, Motiv-Modi, Kamerasteuerung, Video, Doppelgänger, Speed-Ramp, Szenen-Generator.

## Speicher

- `LibraryStore` legt pro Foto einen Ordner in Dokumente/Bibliothek an: `original.*`, bei RAW `processed.heic`, `item.json` mit `EditParams`, `thumb.jpg`.
- `AppSettings` schreibt in `UserDefaults`.

## Modelle

| Modell | Woher | Zweck |
| --- | --- | --- |
| GAIC, GAICHead | Zweig `gaic-model` | Ausschnitt |
| NIMA | im Repo | Bildwirkung |
| LaMa, Real-ESRGAN, Depth Anything V2 | Hugging Face beim Build | Entfernen, Vergrößern, Tiefe |
| Stable Diffusion 1.5 | Download in der App | Erzeugen |
| Foundation Models | iOS | Motiv, Hinweis, Stimmung |

## Bekannte Abweichung

README nennt sechs Bilder pro Scan, der Code sammelt vier (`analyze(_:)`).
