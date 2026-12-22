# LarpCam

iOS-Kamera, die den besten Bildausschnitt findet, dorthin führt, auslöst und das Foto entwickelt. Vorbild im Aufbau ist die App Framed, Texte und Grafiken sind eigene. Antworten, Commits und Oberfläche auf Deutsch.

## Fakten

- iOS 18.0, nur iPhone, Swift-5-Modus, SwiftUI mit `ObservableObject`. iOS-26-APIs nur hinter `#available`.
- Das Xcode-Projekt entsteht aus `project.yml` mit XcodeGen und liegt nicht im Repo. Schema: `LarpCam`.
- Pakete: StableDiffusion (Apple), ZIPFoundation. Keine neuen ohne Rückfrage.
- Core-ML-Modelle fehlen im Klon. Der Build lädt sie (`tools/fetch_models.py`, Zweig `gaic-model`).
- Ein Push auf `main` baut die IPA und veröffentlicht ein Release. Deshalb auf Zweigen arbeiten.

## Struktur

- `LarpCamApp.swift`: Einstieg, `Palette`, Glas-Stil. `RootView` zeigt `OnboardingView` oder `CameraScreen`.
- `CameraModel.swift`: Kamera, Scan, Führung, Auslösen, Video. `CameraScreen.swift`: Oberfläche dazu.
- `ScanBrain.swift`, `CropEngine.swift`, `GAIC.swift`, `SceneAnalyzer.swift`: Ausschnitt finden.
- `AutoRecipe.swift`, `Develop.swift`, `Looks.swift`, `ColorEngine.swift`: Foto entwickeln. `Grade.swift`, `FilterViews.swift`: Filter im Sucher, Look-Vorschläge, KI-Fotografen. `Retouch.swift`: neues Licht.
- `EditorScreen.swift`, `LibraryScreen.swift`, `Library.swift`: Bearbeiten und Speichern.

Mehr: docs/architecture.md. Wünsche, Fehlversuche und feste Regeln: docs/wissen.md, vor größeren Änderungen lesen.

## Regeln

- Farben aus `Palette` (Kamera) oder `Paper` (Einstieg, Rollen), Schriften aus `Typo`. Keine freien Farbwerte in Ansichten.
- Den Ausschnitt wählt GAIC. Apple Intelligence schlägt vor, bei Uneinigkeit entscheiden die Regeln in `ScanBrain`.
- Nichts Schweres auf dem Main-Thread oder auf `videoQ`. Zustand für die Oberfläche nur auf Main setzen.
- `OverlayUniforms` in `Viewfinder.swift` und `Shaders.metal` müssen gleich aufgebaut sein.
- Neue Gestaltung mit dem Skill `unslop`, falls er in der Sitzung verfügbar ist.

## Arbeitsweise

- `CameraModel`, `EditorScreen` und `CameraScreen` sind zusammen rund 260 KB. Nie ganz lesen: erst nach Symbol oder `// MARK:` suchen, dann nur den Bereich.
- Kleine Änderung direkt machen. Einen Agenten nur für eine abgegrenzte Aufgabe, zwei gleichzeitig nur ohne gemeinsame Dateien.
- Ohne Mac ist kein Build möglich. Dann einen Pull Request öffnen: `pr-check` baut, startet den Simulator und legt Bilder in den Zweig `pr-screens`.
- Oberfläche gilt erst als geprüft, wenn ein Bild davon angesehen wurde (Skill `visual-check`). Sucher, Fokus und Vibration prüft nur ein echtes iPhone.
- Sagen, was gelaufen ist und was nicht.

## Doku

docs/wissen.md · architecture.md · design-system.md · decisions.md · current-task.md · development-workflows.md · testing.md
