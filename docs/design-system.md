# Gestaltung

Zwei Welten. Die Werte stehen nur im Code.

| Welt | Wo | Farben | Schrift |
| --- | --- | --- | --- |
| Kamera, Editor, Bibliothek | dunkel | `Palette` in `LarpCamApp.swift` | System |
| Einstieg, Rollen | helles Papier | `Paper` in `Theme.swift` | `Typo.display`, `Typo.mono` |

- Ein Akzent: `Palette.acc` (Kamera-Gelb). `Palette.rec` nur bei laufender Videoaufnahme.
- Glas über `.glass(_:tint:)`: Liquid Glass ab iOS 26, sonst Material. Nie doppelt schichten.
- Bausteine: `GlassIcon` (44 pt), `PressStyle`, `InkButton`, `PageDots`, `Polaroid`, `RulerSlider`, `Callout`.
- Zahlen über `Fmt` (Komma, `×`, echtes Minus).
- Das Zeichen: vier Eckwinkel und ein Punkt (`Brand.swift`), dieselbe Form wie der Rahmen im Sucher.
- Texte: kurz, deutsch, Du.
- Symbole ohne Text brauchen ein `accessibilityLabel`.
