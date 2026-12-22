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
    case mono = "Mono"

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
        case .silver: return Preset(grain: 0.12, halation: 0, fade: 0.02, vignette: 0.06)
        case .mono: return Preset(grain: 0.1, halation: 0, fade: 0, vignette: 0.05)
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
            let (rr, gg, bb) = sat(0.94)
            return (s(rr, 0.12) * 1.02 + 0.008, s(gg, 0.12) + 0.004, s(bb, 0.12) * 0.95 + 0.012)
        case .clear:
            let (rr, gg, bb) = sat(1.03)
            return (s(rr, 0.15) * 0.985, s(gg, 0.15), s(bb, 0.15) * 1.015 + 0.005)
        case .night:
            let (rr, gg, bb) = sat(0.9)
            return (s(rr, 0.18) + 0.02 * l, s(gg, 0.18) + 0.01 * (1 - l), s(bb, 0.18) + 0.03 * (1 - l))
        case .faded:
            let (rr, gg, bb) = sat(0.82)
            return (rr * 0.95 + 0.035, gg * 0.95 + 0.03, bb * 0.94 + 0.04)
        case .cine:
            let (rr, gg, bb) = sat(0.94)
            let shadow = (1 - l) * (1 - l), light = l * l
            return (s(rr, 0.12) + 0.03 * light - 0.012 * shadow,
                    s(gg, 0.12) + 0.006 * shadow,
                    s(bb, 0.12) + 0.035 * shadow - 0.025 * light)
        case .silver:
            // weiches Schwarzweiß, minimal warm getont wie Barytpapier
            let v = 0.30 * r + 0.59 * g + 0.11 * b
            return (v * 1.006, v, v * 0.982)
        case .mono:
            // panchromatisch mit leichtem Gelbfilter: Himmel etwas dunkler, Haut etwas heller
            let v = 0.36 * r + 0.56 * g + 0.08 * b
            return (v, v, v)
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
        p.curve == [0, 0.25, 0.5, 0.75, 1] && p.look == .natural && p.temperature == 0 && p.tint == 0 && p.vibrance == 0 &&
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
        let curveOn = p.curve != [0, 0.25, 0.5, 0.75, 1]
        let skin = (p.look == .mono || p.look == .silver) ? 0 : (p.skinProtect ?? 0)
        let spline = MonotoneCurve(ys: p.curve)
        func curveMap(_ x: Double) -> Double { spline.value(x) }
        let mixerOn = ColorBand.allCases.contains { p.hue[$0.rawValue] != 0 || p.saturation[$0.rawValue] != 0 || p.luminance[$0.rawValue] != 0 }
        // 36 000 Farben, auf alle Kerne verteilt: beim Ziehen am Regler zählt jede Millisekunde
        data.withUnsafeMutableBufferPointer { buf in
        let out = buf.baseAddress!
        DispatchQueue.concurrentPerform(iterations: n) { bi in
            for gi in 0..<n {
                for ri in 0..<n {
                    var r = Double(ri) / Double(n - 1), g = Double(gi) / Double(n - 1), b = Double(bi) / Double(n - 1)

                    // Temperatur und Tönung
                    r *= 1 + p.temperature * 0.12
                    b *= 1 - p.temperature * 0.12
                    g *= 1 - p.tint * 0.08

                    // Hauttöne nach dem Weißabgleich merken, damit der Look sie nicht verfärbt
                    let skinBase = (r, g, b)
                    var skinW = 0.0
                    if skin > 0 {
                        let (hh, ss, ll) = rgbToHSL(clamp(r), clamp(g), clamp(b))
                        let hueW = hh < 50 ? max(0, min(1, (hh + 5) / 10)) * max(0, min(1, (50 - hh) / 12)) : (hh > 345 ? (hh - 345) / 15 : 0)
                        let satW = max(0, min(1, (ss - 0.1) / 0.08)) * max(0, min(1, (0.7 - ss) / 0.12))
                        let lumW = max(0, min(1, (ll - 0.18) / 0.1)) * max(0, min(1, (0.9 - ll) / 0.1))
                        skinW = hueW * satW * lumW * skin
                    }

                    // Kalibrierung der Grundfarben
                    let mr = (r, g, b)
                    r = mr.0 * (1 + p.calRedSat * 0.2) - mr.1 * p.calGreenSat * 0.05 - mr.2 * p.calBlueSat * 0.05
                    g = mr.1 * (1 + p.calGreenSat * 0.2) + mr.0 * p.calRedHue * 0.08 - mr.2 * p.calBlueHue * 0.04
                    b = mr.2 * (1 + p.calBlueSat * 0.2) + mr.1 * p.calGreenHue * 0.08 + mr.0 * -p.calRedHue * 0.04

                    // HSL-Mischer
                    var (h, s, l) = rgbToHSL(clamp(r), clamp(g), clamp(b))
                    var dh = 0.0, ds = 0.0, dl = 0.0
                    if mixerOn { for band in ColorBand.allCases {
                        let i = band.rawValue
                        guard p.hue[i] != 0 || p.saturation[i] != 0 || p.luminance[i] != 0 else { continue }
                        var d = abs(h - band.center)
                        d = min(d, 360 - d)
                        let w = max(0, 1 - d / 40)
                        dh += w * p.hue[i] * 30
                        ds += w * p.saturation[i]
                        dl += w * p.luminance[i] * 0.2 * s
                    } }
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

                    // Haut: Helligkeit vom Look, Farbe vom Original
                    if skinW > 0 {
                        let nl = 0.299 * r + 0.587 * g + 0.114 * b
                        let bl = 0.299 * skinBase.0 + 0.587 * skinBase.1 + 0.114 * skinBase.2
                        r += (nl + skinBase.0 - bl - r) * skinW
                        g += (nl + skinBase.1 - bl - g) * skinW
                        b += (nl + skinBase.2 - bl - b) * skinW
                    }

                    // Gradationskurve im sRGB-Raum, monoton und weich
                    if curveOn {
                        r = curveMap(clamp(r)); g = curveMap(clamp(g)); b = curveMap(clamp(b))
                    }

                    let i = (bi * n * n + gi * n + ri) * 4
                    out[i] = Float(clamp(r)); out[i + 1] = Float(clamp(g)); out[i + 2] = Float(clamp(b)); out[i + 3] = 1
                }
            }
        }
        }
        let d = data.withUnsafeBufferPointer { Data(buffer: $0) }
        lock.lock()
        if cache.count > 48 { cache.removeAll() }
        cache[key] = d
        lock.unlock()
        return d
    }

    /// Bei Speicherwarnung
    static func trim() { lock.lock(); cache.removeAll(); lock.unlock() }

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

/// Monotone kubische Kurve durch fünf Punkte bei 0, ¼, ½, ¾ und 1 (Fritsch-Carlson), ohne Überschwinger
struct MonotoneCurve {
    private let xs: [Double] = [0, 0.25, 0.5, 0.75, 1]
    private let ys: [Double]
    private let m: [Double]

    init(ys: [Double]) {
        let y = ys.count == 5 ? ys : [0, 0.25, 0.5, 0.75, 1]
        self.ys = y
        var d = [Double](repeating: 0, count: 4)
        for i in 0..<4 { d[i] = (y[i + 1] - y[i]) / 0.25 }
        var t = [Double](repeating: 0, count: 5)
        t[0] = d[0]; t[4] = d[3]
        for i in 1..<4 { t[i] = d[i - 1] * d[i] <= 0 ? 0 : (d[i - 1] + d[i]) / 2 }
        for i in 0..<4 where d[i] == 0 { t[i] = 0; t[i + 1] = 0 }
        for i in 0..<4 where d[i] != 0 {
            let a = t[i] / d[i], b = t[i + 1] / d[i]
            let h = a * a + b * b
            if h > 9 {
                let k = 3 / h.squareRoot()
                t[i] = k * a * d[i]; t[i + 1] = k * b * d[i]
            }
        }
        m = t
    }

    func value(_ x0: Double) -> Double {
        let x = max(0, min(1, x0))
        let i = min(3, Int(x / 0.25))
        let h = 0.25, u = (x - xs[i]) / h
        let h00 = 2 * u * u * u - 3 * u * u + 1, h10 = u * u * u - 2 * u * u + u
        let h01 = -2 * u * u * u + 3 * u * u, h11 = u * u * u - u * u
        return max(0, min(1, h00 * ys[i] + h10 * h * m[i] + h01 * ys[i + 1] + h11 * h * m[i + 1]))
    }
}
