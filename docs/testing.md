# Tests

Ziel `LarpCamTests`, XCTest, Datei `PipelineTests.swift`. Bearbeitung, Looks, LUTs, Modelle, Video und GAIC gegen die Python-Referenz. Bei XCTest bleiben, solange das Ziel damit arbeitet.

Auf dem Mac, nach `xcodegen generate`:

```
scripts/xcb.sh -project LarpCam.xcodeproj -scheme LarpCam -destination 'platform=iOS Simulator,name=<iPhone>' -only-testing:LarpCamTests/CoreTests/testHeldMapsThereAndBack test
```

- Tests mit KI-Modellen brauchen gefüllte `LarpCam/MLModels`.
- In `build.yml` steht der Testschritt auf `continue-on-error`: rote Tests halten das Release nicht auf. Ergebnis immer im Log nachsehen.
- `pr-check.yml` prüft bei jedem Pull Request: baut, führt Tests ohne Modelle aus, fotografiert Einstieg und Kamera-Oberfläche. Das Kamerabild fehlt im Simulator.
- Nur auf dem iPhone prüfbar: Sucher, Schärfe, Zoom, Führung, Vibration, Auslösen, Apple Intelligence, Wärme, Tempo.
