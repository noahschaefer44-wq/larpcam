import CoreImage
import CoreGraphics

/// Ein Bildvorschlag. Alle Werte normalisiert (0…1), Ursprung oben links.
struct Plan: Equatable {
    var crop: CGRect
    var subject: CGPoint
    var target: CGPoint
    var zoom: CGFloat { 1 / max(0.01, crop.width) }
}

/// Gemeinsame Bild-Helfer
enum Composer {
    static let ctx = CIContext(options: [.cacheIntermediates: false])
    static let full = CGRect(x: 0, y: 0, width: 1, height: 1)

    static func downscaled(_ image: CIImage, maxSide: CGFloat) -> CIImage {
        let e = image.extent
        let k = min(1, maxSide / max(e.width, e.height))
        return k < 1 ? image.transformed(by: CGAffineTransform(scaleX: k, y: k)) : image
    }

    /// Schneidet mit oben-links-normalisiertem Rechteck und setzt den Ursprung auf 0
    static func crop(_ image: CIImage, _ r: CGRect) -> CIImage {
        let e = image.extent
        let rect = CGRect(x: e.minX + r.minX * e.width,
                          y: e.minY + (1 - r.maxY) * e.height,
                          width: r.width * e.width,
                          height: r.height * e.height).integral
        return image.cropped(to: rect).transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
    }

    static func origin(_ image: CIImage) -> CIImage {
        image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
    }

    /// Verkleinert und sofort in einen eigenen Puffer gerechnet. Core Image rechnet sonst erst bei jedem Zugriff
    /// (also für jede Erkennung neu) und hält so lange den Kamerapuffer fest: gehen die aus, friert der Sucher ein.
    static func fixed(_ image: CIImage, maxSide: CGFloat) -> CIImage {
        let s = origin(downscaled(image, maxSide: maxSide))
        let w = max(1, Int(s.extent.width.rounded())), h = max(1, Int(s.extent.height.rounded()))
        guard let pb = ModelKit.buffer(s.clampedToExtent(), w, h) else { return s }
        return CIImage(cvPixelBuffer: pb, options: [.colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
    }

    /// Einmal fest gerechnet, mit vollem Farbumfang (16 Bit): für die Arbeitskopie im Editor
    static func baked(_ image: CIImage) -> CIImage {
        guard let space = CGColorSpace(name: CGColorSpace.extendedSRGB),
              let cg = ctx.createCGImage(image, from: image.extent, format: .RGBAh, colorSpace: space, deferred: false) else { return image }
        return CIImage(cgImage: cg)
    }
}

/// Wie das iPhone gehalten wird. Der Sucher bleibt immer hochkant; für die Erkennung und das fertige Foto
/// zählt aber, wo oben ist. Vierteldrehungen: 0 hochkant, −1 Oberkante links, +1 Oberkante rechts.
enum Held {
    /// Bild aus dem Sucher aufrecht stellen
    static func upright(_ image: CIImage, _ q: Int) -> CIImage {
        q == 0 ? image : Composer.origin(image.oriented(q < 0 ? .left : .right))
    }
    /// Rahmen aus Sucher-Koordinaten in das aufrechte Bild (beide oben links, 0…1)
    static func toUpright(_ r: CGRect, _ q: Int) -> CGRect {
        switch q {
        case 0: return r
        case ..<0: return CGRect(x: r.minY, y: 1 - r.maxX, width: r.height, height: r.width)
        default: return CGRect(x: 1 - r.maxY, y: r.minX, width: r.height, height: r.width)
        }
    }
    /// und zurück
    static func toFinder(_ r: CGRect, _ q: Int) -> CGRect {
        switch q {
        case 0: return r
        case ..<0: return CGRect(x: 1 - r.maxY, y: r.minX, width: r.height, height: r.width)
        default: return CGRect(x: r.minY, y: 1 - r.maxX, width: r.height, height: r.width)
        }
    }
}

/// Zuschnitt-Engine nach dem GAIC-Prinzip (Grid Anchor based Image Cropping):
/// Kandidaten liegen auf einem 12 × 12-Ankerraster und werden nach gelernten
/// Gestaltungsregeln bewertet. Die Feinauswahl übernimmt das Ästhetik-Modell.
enum CropEngine {
    static let grid = 12
    static let thirds: [CGPoint] = [
        CGPoint(x: 1.0 / 3, y: 1.0 / 3), CGPoint(x: 2.0 / 3, y: 1.0 / 3),
        CGPoint(x: 1.0 / 3, y: 2.0 / 3), CGPoint(x: 2.0 / 3, y: 2.0 / 3)
    ]
    static let golden: [CGPoint] = [
        CGPoint(x: 0.382, y: 0.382), CGPoint(x: 0.618, y: 0.382),
        CGPoint(x: 0.382, y: 0.618), CGPoint(x: 0.618, y: 0.618)
    ]

    /// Alle Anker-Ausschnitte im Seitenverhältnis des Bildes, 50 bis 100 % Kantenlänge (140 Stück)
    static let anchors: [CGRect] = {
        var out: [CGRect] = []
        let g = CGFloat(grid)
        for k in stride(from: grid, through: grid / 2, by: -1) {
            let s = CGFloat(k) / g
            for i in 0...(grid - k) {
                for j in 0...(grid - k) {
                    out.append(CGRect(x: CGFloat(i) / g, y: CGFloat(j) / g, width: s, height: s))
                }
            }
        }
        return out
    }()

    /// Bewertung nach Drittelregel, Goldenem Schnitt, Symmetrie, Negativraum,
    /// vollständigem Motiv, Saliency-Anteil und Gelenk-Anschnitten
    static func score(_ c: CGRect, _ s: SceneInfo) -> CGFloat {
        let u = (s.point.x - c.minX) / c.width, v = (s.point.y - c.minY) / c.height
        guard u > 0.06, u < 0.94, v > 0.06, v < 0.94 else { return -10 }

        let dThird = thirds.map { hypot(u - $0.x, v - $0.y) }.min() ?? 1
        let dGold = golden.map { hypot(u - $0.x, v - $0.y) }.min() ?? 1
        var comp = -min(dThird, dGold * 1.05) * 1.6
        if s.symmetry > 0.8 && abs(s.point.x - 0.5) < 0.12 {
            comp = max(comp, -abs(u - 0.5) * 1.6 - abs(v - 0.45) * 0.6 + 0.05)
        }
        var sc = comp

        let inter = c.intersection(s.box)
        let boxArea = max(0.0001, s.box.width * s.box.height)
        sc += (inter.isNull ? 0 : inter.width * inter.height / boxArea) * 1.2

        if let h = s.heat { sc += CGFloat(h.mass(c)) * 0.6 }

        let fill = min(1, boxArea / (c.width * c.height))
        let ideal: CGFloat = s.kind == .face ? 0.35 : 0.28
        sc -= abs(fill - ideal) * 0.5

        if s.gaze != 0 {
            let front = s.gaze > 0 ? 1 - u : u
            sc += (front - 0.5) * 0.7 * abs(s.gaze)
        }

        if s.kind == .face && v > 0.45 { sc -= (v - 0.45) * 1.2 }

        for j in s.joints {
            let ins = c.contains(j)
            let edge = min(abs(j.x - c.minX), abs(j.x - c.maxX), abs(j.y - c.minY), abs(j.y - c.maxY))
            if edge < 0.03 { sc -= ins ? 0.15 : 0.1 }
        }

        sc -= (1 - c.width) * 0.15
        return sc
    }

    static func ranked(_ s: SceneInfo, limit: Int) -> [CGRect] {
        Array(anchors.map { ($0, score($0, s)) }
            .filter { $0.1 > -9 }
            .sorted { $0.1 > $1.1 }
            .prefix(limit)
            .map { $0.0 })
    }

    static func plan(_ c: CGRect, subject p: CGPoint) -> Plan {
        let u = (p.x - c.minX) / c.width, v = (p.y - c.minY) / c.height
        let t = thirds.min { hypot(u - $0.x, v - $0.y) < hypot(u - $1.x, v - $1.y) } ?? thirds[0]
        return Plan(crop: c, subject: p, target: CGPoint(x: c.minX + c.width * t.x, y: c.minY + c.height * t.y))
    }

    static func clamp(_ c: CGRect) -> CGRect {
        let w = min(1, c.width), h = min(1, c.height)
        return CGRect(x: min(max(0, c.minX), 1 - w), y: min(max(0, c.minY), 1 - h), width: w, height: h)
    }
}
