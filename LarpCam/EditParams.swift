import Foundation
import CoreGraphics

enum AspectRatio: String, Codable, CaseIterable, Identifiable {
    case r3x4 = "3:4", r4x5 = "4:5", r1x1 = "1:1", r9x16 = "9:16"
    var id: String { rawValue }

    /// Breite durch Höhe im Hochformat
    var value: CGFloat {
        switch self {
        case .r3x4: return 3.0 / 4.0
        case .r4x5: return 4.0 / 5.0
        case .r1x1: return 1
        case .r9x16: return 9.0 / 16.0
        }
    }

    /// Sichtbarer Bereich eines Bildes mit Seitenverhältnis `frame`, normalisiert, oben links
    func visible(in frame: CGFloat) -> CGRect {
        if value > frame {
            let h = frame / value
            return CGRect(x: 0, y: (1 - h) / 2, width: 1, height: h)
        } else {
            let w = value / frame
            return CGRect(x: (1 - w) / 2, y: 0, width: w, height: 1)
        }
    }

    var next: AspectRatio {
        let all = AspectRatio.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }
}

enum FrameStyle: String, Codable, CaseIterable, Identifiable {
    case plain = "Ohne", white = "Weiß", paper = "Papier", instant = "Sofort", specs = "Daten", negative = "Negativ", black = "Schwarz"
    var id: String { rawValue }
}

/// Aufnahmedaten für den Daten-Rahmen
struct ShotInfo: Codable, Equatable {
    var device = "iPhone"
    var focal: String?
    var aperture: String?
    var shutter: String?
    var iso: String?
    var date = Date()

    var line: String {
        [device, focal, aperture, shutter, iso].compactMap { $0 }.joined(separator: "   ")
    }
}

/// Alle Einstellungen einer Bearbeitung. Wird pro Foto als JSON gespeichert,
/// damit jede Bearbeitung später vom Original aus geändert werden kann.
struct EditParams: Codable, Equatable {
    // Geometrie
    var aspect: AspectRatio = .r3x4
    var crop = CGRect(x: 0, y: 0, width: 1, height: 1)
    var straighten: Double = 0
    var keystone: Double?
    var fov: Double?
    var zoomFactor: Double = 1

    // KI-Korrektur
    var auto = true
    /// Seitenverhältnis des Originals behalten (Fotostreifen, Zusammenführungen)
    var freeAspect = false

    // Look
    var look: FilmLook = .natural
    var lookAmount: Double = 1
    var lut: String?
    var lutAmount: Double = 1

    // Licht (−1 bis 1)
    var exposure: Double = 0
    var contrast: Double = 0
    var highlights: Double = 0
    var shadows: Double = 0
    var whites: Double = 0
    var blacks: Double = 0
    var fade: Double = 0
    var temperature: Double = 0
    var tint: Double = 0

    // Farbe
    var hue = [Double](repeating: 0, count: 8)
    var saturation = [Double](repeating: 0, count: 8)
    var luminance = [Double](repeating: 0, count: 8)
    var gradeShadowHue: Double = 210
    var gradeShadowAmount: Double = 0
    var gradeMidHue: Double = 40
    var gradeMidAmount: Double = 0
    var gradeHighHue: Double = 45
    var gradeHighAmount: Double = 0
    var curve: [Double] = [0, 0.25, 0.5, 0.75, 1]
    var calRedHue: Double = 0
    var calRedSat: Double = 0
    var calGreenHue: Double = 0
    var calGreenSat: Double = 0
    var calBlueHue: Double = 0
    var calBlueSat: Double = 0
    var vibrance: Double = 0

    // Effekte (0 bis 1)
    var grain: Double = 0
    var halation: Double = 0
    var glow: Double = 0
    var leak: Double = 0
    var scratches: Double = 0
    var dust: Double = 0
    var motion: Double = 0
    var vignette: Double = 0

    // KI-Bearbeitung (lokal)
    var aiBlur: Double = 0
    var background: BackgroundMode = .keep
    var selected: [Int] = []
    var sky: SkyPreset = .none
    var strokes: [Stroke] = []
    var style: StylePreset = .none
    var sharpen: Double = 0
    var upscale = false

    // Abschluss
    var frame: FrameStyle = .plain
    var dateStamp = false
    var info = ShotInfo()
    /// Handschrift-Zeile unter dem Bild (Papier, Sofort, Weiß)
    var caption: String?
    /// Name des Regler-Looks, falls einer gewählt ist
    var recipe: String?
    /// Grundkorrektur des Entwicklers (Belichtung, Weißabgleich, Tonwerte), auf der alle Looks aufbauen
    var dev: DevBase?
    /// Look, den die Automatik gewählt hat (zum Lernen, welcher stattdessen behalten wird)
    var autoLook: String?
    var autoLabels: [String]?
    /// Stimmung, die Apple Intelligence beim Scan vorgeschlagen hat
    var aiLook: String?
    /// Look, der schon im Sucher an war: gilt vor der Automatik
    var pickedLook: String?
    var pickedAmount: Double?
    /// KI-Licht aus Tiefe und Motivmaske, 0…1: Blitz von vorn, Sonne von hinten, Dunst in der Ferne
    var flash: Double?
    var sun: Double?
    var haze: Double?
    var needsDepth: Bool { aiBlur > 0 || (flash ?? 0) > 0 || (haze ?? 0) > 0 }
    var relights: Bool { (flash ?? 0) > 0 || (sun ?? 0) > 0 || (haze ?? 0) > 0 }
    /// Haut vor Farbverschiebungen des Looks schützen, 0…1
    var skinProtect: Double?
    /// Entrauschen vor dem Korn, 0…1
    var denoise: Double?

    /// Setzt einen Look als Startpunkt, alle Werte bleiben danach einstellbar
    mutating func apply(_ l: FilmLook) {
        recipe = nil
        look = l
        lookAmount = 1
        let p = l.preset
        grain = p.grain
        halation = p.halation
        fade = p.fade
        vignette = p.vignette
    }

    var colorKey: String {
        let skin: Double = skinProtect ?? 0
        var parts: [Double] = [temperature, tint, vibrance, gradeShadowHue, gradeShadowAmount, gradeMidHue, gradeMidAmount,
                               gradeHighHue, gradeHighAmount, calRedHue, calRedSat, calGreenHue, calGreenSat,
                               calBlueHue, calBlueSat, lookAmount, skin]
        parts += hue
        parts += saturation
        parts += luminance
        parts += curve
        return look.rawValue + parts.map { String(format: "%.3f", $0) }.joined(separator: ",")
    }
}

enum ColorBand: Int, CaseIterable, Identifiable {
    case red, orange, yellow, green, aqua, blue, purple, magenta
    var id: Int { rawValue }
    var name: String {
        ["Rot", "Orange", "Gelb", "Grün", "Türkis", "Blau", "Lila", "Magenta"][rawValue]
    }
    var center: Double { [0, 30, 60, 120, 180, 220, 270, 310][rawValue] }
}

enum BackgroundMode: String, Codable, CaseIterable, Identifiable {
    case keep = "Original", white = "Weiß", black = "Schwarz", sand = "Sand", grey = "Grau"
    var id: String { rawValue }
}

enum SkyPreset: String, Codable, CaseIterable, Identifiable {
    case none = "Original", blue = "Blau", sunset = "Sonnenuntergang", golden = "Goldene Stunde", storm = "Gewitter", night = "Nacht"
    var id: String { rawValue }
}

enum StylePreset: String, Codable, CaseIterable, Identifiable {
    case none = "Ohne", comic = "Comic", pencil = "Bleistift", poster = "Poster", watercolor = "Aquarell",
         halftone = "Raster", pixel = "Pixel", crystal = "Mosaik", planet = "Mini-Planet"
    var id: String { rawValue }
}

/// Pinselstrich zum Entfernen, normalisiert im zugeschnittenen Bild
struct Stroke: Codable, Equatable {
    var points: [CGPoint]
    var radius: Double
}

/// Was der Entwickler am Bild selbst korrigiert, unabhängig vom Look
struct DevBase: Codable, Equatable {
    var exposure = 0.0
    var temperature = 0.0
    var tint = 0.0
    var highlights = 0.0
    var shadows = 0.0
    /// Schwarz- und Weißpunkt nach der Belichtung, sRGB 0…1
    var black = 0.0
    var white = 1.0
}
