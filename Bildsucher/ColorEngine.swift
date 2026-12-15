import CoreImage
import Foundation

/// Film-Looks. Jeder Look ist eine Farbabbildung plus Startwerte für Korn, Halation, Fade und Vignette.
enum FilmLook: String, Codable, CaseIterable, Identifiable {
    case natural = "Natur"
    case warm = "Warm 400"
    case clear = "Klar 160"
    case night = "Nacht 800"
    case faded = "Verblasst"
    case cine = "Kino"
    case silver = "Silber"

    var id: String { rawValue }

    struct Preset { var grain = 0.0, halation = 0.0, fade = 0.0, vignette = 0.0 }

    var preset: Preset {
        switch self {
        case .natural: return Preset()
        case .warm: return Preset(grain: 0.15, halation: 0.12, fade: 0.06, vignette: 0.1)
        case .clear: return Preset(grain: 0.05, halation: 0.03, fade: 0, vignette: 0.04)
        case .night: return Preset(grain: 0.3, halation: 0.25, fade: 0.03, vignette: 0.15)
        case .faded: return Preset(grain: 0.12, halation: 0.06, fade: 0.3, vignette: 0.06)
        case .cine: return Preset(grain: 0.1, halation: 0.18, fade: 0.05, vignette: 0.18)
        case .silver: return Preset(grain: 0.2, halation: 0, fade: 0.04, vignette: 0.12)
        }
    }

    /// Farbabbildung des Looks für einen Pixel (0…1)
    func map(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        func s(_ x: Double, _ amt: Double) -> Double { x + (x * x * (3 - 2 * x) - x) * amt }
        let l = 0.299 * r + 0.587 * g + 0.114 * b
        func sat(_ k: Double) -> (Double, Double, Double) { (l + (r - l) * k, l + (g - l) * k, l + (b - l) * k) }
        switch self {
        case .natural:
            return (r, g, b)
        case .warm:
            let (rr, gg, bb) = sat(0.9)
            return (s(rr, 0.35) * 1.04 + 0.015, s(gg, 0.35) * 1.0 + 0.005, s(bb, 0.35) * 0.9 + 0.02)
        case .clear:
            let (rr, gg, bb) = sat(1.05)
            return (s(rr, 0.45) * 0.97, s(gg, 0.45), s(bb, 0.45) * 1.03 + 0.01)
        case .night:
            let (rr, gg, bb) = sat(0.85)
            // Schatten ins Grünblau, Lichter warm
            return (s(rr, 0.5) + 0.04 * l, s(gg, 0.5) + 0.02 * (1 - l), s(bb, 0.5) + 0.05 * (1 - l))
        case .faded:
            let (rr, gg, bb) = sat(0.75)
            return (rr * 0.92 + 0.06, gg * 0.92 + 0.05, bb * 0.9 + 0.07)
        case .cine:
            let (rr, gg, bb) = sat(0.95)
            let shadow = 1 - l, light = l
            return (s(rr, 0.4) + 0.05 * light - 0.02 * shadow,
                    s(gg, 0.4) + 0.01 * shadow,
                    s(bb, 0.4) + 0.06 * shadow - 0.04 * light)
        case .silver:
            let v = s(l, 0.65)
            return (v, v, v * 0.985)
        }
    }

    /// Nur der Look als 3D-LUT, für den Sucher
    func filter() -> CIFilter? {
        guard self != .natural else { return nil }
        var p = EditParams()
        p.look = self
        return ColorEngine.cubeFilter(p)
    }
}

/// Baut alle Farbwerkzeuge in eine 3D-LUT (33³): Temperatur, Tönung, HSL-Mischer,
/// Kalibrierung, Color Grading, Dynamik und Film-Look
enum ColorEngine {
    static let size = 33
    private static var cache: [String: Data] = [:]
    private static let lock = NSLock()

    static func cubeFilter(_ p: EditParams) -> CIFilter? {
        CIFilter(name: "CIColorCubeWithColorSpace", parameters: [
            "inputCubeDimension": size,
            "inputCubeData": cube(p),
            "inputColorSpace": CGColorSpace(name: CGColorSpace.sRGB)!
        ])
    }

    static func isIdentity(_ p: EditParams) -> Bool {
        p.look == .natural && p.temperature == 0 && p.tint == 0 && p.vibrance == 0 &&
            p.gradeShadowAmount == 0 && p.gradeMidAmount == 0 && p.gradeHighAmount == 0 &&
            p.calRedHue == 0 && p.calRedSat == 0 && p.calGreenHue == 0 && p.calGreenSat == 0 &&
            p.calBlueHue == 0 && p.calBlueSat == 0 &&
            p.hue.allSatisfy { $0 == 0 } && p.saturation.allSatisfy { $0 == 0 } && p.luminance.allSatisfy { $0 == 0 }
    }

    static func cube(_ p: EditParams) -> Data {
        let key = p.colorKey
        lock.lock()
        if let d = cache[key] { lock.unlock(); return d }
        lock.unlock()

        let n = size
        var data = [Float](repeating: 0, count: n * n * n * 4)
        let sh = hueRGB(p.gradeShadowHue), mh = hueRGB(p.gradeMidHue), hh = hueRGB(p.gradeHighHue)
        for bi in 0..<n {
            for gi in 0..<n {
                for ri in 0..<n {
                    var r = Double(ri) / Double(n - 1), g = Double(gi) / Double(n - 1), b = Double(bi) / Double(n - 1)

                    // Temperatur und Tönung
                    r *= 1 + p.temperature * 0.12
                    b *= 1 - p.temperature * 0.12
                    g *= 1 - p.tint * 0.08

                    // Kalibrierung der Grundfarben
                    let mr = (r, g, b)
                    r = mr.0 * (1 + p.calRedSat * 0.2) - mr.1 * p.calGreenSat * 0.05 - mr.2 * p.calBlueSat * 0.05
                    g = mr.1 * (1 + p.calGreenSat * 0.2) + mr.0 * p.calRedHue * 0.08 - mr.2 * p.calBlueHue * 0.04
                    b = mr.2 * (1 + p.calBlueSat * 0.2) + mr.1 * p.calGreenHue * 0.08 + mr.0 * -p.calRedHue * 0.04

                    // HSL-Mischer
                    var (h, s, l) = rgbToHSL(clamp(r), clamp(g), clamp(b))
                    var dh = 0.0, ds = 0.0, dl = 0.0
                    for band in ColorBand.allCases {
                        let i = band.rawValue
                        guard p.hue[i] != 0 || p.saturation[i] != 0 || p.luminance[i] != 0 else { continue }
                        var d = abs(h - band.center)
                        d = min(d, 360 - d)
                        let w = max(0, 1 - d / 40)
                        dh += w * p.hue[i] * 30
                        ds += w * p.saturation[i]
                        dl += w * p.luminance[i] * 0.2 * s
                    }
                    if dh != 0 || ds != 0 || dl != 0 {
                        h = (h + dh + 360).truncatingRemainder(dividingBy: 360)
                        s = clamp(s * (1 + ds))
                        l = clamp(l + dl)
                        (r, g, b) = hslToRGB(h, s, l)
                    }

                    // Dynamik: hebt schwache Farben stärker an
                    if p.vibrance != 0 {
                        let lum = 0.299 * r + 0.587 * g + 0.114 * b
                        let k = 1 + p.vibrance * (1 - s) * 0.8
                        r = lum + (r - lum) * k; g = lum + (g - lum) * k; b = lum + (b - lum) * k
                    }

                    // Color Grading
                    let lum = clamp(0.299 * r + 0.587 * g + 0.114 * b)
                    let ws = (1 - lum) * (1 - lum), wh = lum * lum, wm = max(0, 1 - ws - wh)
                    r += ((sh.0 - 0.5) * ws * p.gradeShadowAmount + (mh.0 - 0.5) * wm * p.gradeMidAmount + (hh.0 - 0.5) * wh * p.gradeHighAmount) * 0.3
                    g += ((sh.1 - 0.5) * ws * p.gradeShadowAmount + (mh.1 - 0.5) * wm * p.gradeMidAmount + (hh.1 - 0.5) * wh * p.gradeHighAmount) * 0.3
                    b += ((sh.2 - 0.5) * ws * p.gradeShadowAmount + (mh.2 - 0.5) * wm * p.gradeMidAmount + (hh.2 - 0.5) * wh * p.gradeHighAmount) * 0.3

                    // Film-Look, Stärke einstellbar
                    if p.look != .natural && p.lookAmount > 0 {
                        let o = p.look.map(clamp(r), clamp(g), clamp(b))
                        r += (o.0 - r) * p.lookAmount
                        g += (o.1 - g) * p.lookAmount
                        b += (o.2 - b) * p.lookAmount
                    }

                    let i = (bi * n * n + gi * n + ri) * 4
                    data[i] = Float(clamp(r)); data[i + 1] = Float(clamp(g)); data[i + 2] = Float(clamp(b)); data[i + 3] = 1
                }
            }
        }
        let d = data.withUnsafeBufferPointer { Data(buffer: $0) }
        lock.lock()
        if cache.count > 24 { cache.removeAll() }
        cache[key] = d
        lock.unlock()
        return d
    }

    static func clamp(_ v: Double) -> Double { max(0, min(1, v)) }

    static func hueRGB(_ h: Double) -> (Double, Double, Double) { hslToRGB(h, 1, 0.5) }

    static func rgbToHSL(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        let mx = max(r, g, b), mn = min(r, g, b), l = (mx + mn) / 2
        guard mx != mn else { return (0, 0, l) }
        let d = mx - mn
        let s = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn)
        var h: Double
        if mx == r { h = (g - b) / d + (g < b ? 6 : 0) } else if mx == g { h = (b - r) / d + 2 } else { h = (r - g) / d + 4 }
        h *= 60
        return (h, s, l)
    }

    static func hslToRGB(_ h: Double, _ s: Double, _ l: Double) -> (Double, Double, Double) {
        guard s > 0 else { return (l, l, l) }
        let q = l < 0.5 ? l * (1 + s) : l + s - l * s
        let p = 2 * l - q
        func f(_ t0: Double) -> Double {
            var t = t0
            if t < 0 { t += 1 }
            if t > 1 { t -= 1 }
            if t < 1.0 / 6 { return p + (q - p) * 6 * t }
            if t < 0.5 { return q }
            if t < 2.0 / 3 { return p + (q - p) * (2.0 / 3 - t) * 6 }
            return p
        }
        let hh = h / 360
        return (f(hh + 1.0 / 3), f(hh), f(hh - 1.0 / 3))
    }
}
