import Vision
import CoreImage
import UIKit

/// Masken für die lokale KI-Bearbeitung, einmal pro Bildausschnitt berechnet.
/// Alle Masken sind Graustufen-CIImages in der Größe des zugeschnittenen Bildes (weiß = Motiv).
struct AIMasks {
    var person: CIImage?
    var instances: [Int] = []
    var instanceLabels: CVPixelBuffer?
    var foreground: VNInstanceMaskObservation?
    var handler: VNImageRequestHandler?
    var sky: CIImage?
    /// Relative Tiefe (hell = nah), nur mit Depth-Anything-Modell
    var depth: CIImage?
    var size: CGSize = .zero
}

/// Lokale KI-Werkzeuge: Motiv auswählen, Freisteller, Porträt-Unschärfe, Himmel tauschen,
/// Störendes entfernen, Stile. Alles auf dem iPhone, ohne Upload.
enum AITools {
    static func masks(for image: CIImage) -> AIMasks {
        var m = AIMasks()
        let img = Composer.origin(image)
        m.size = img.extent.size
        let handler = VNImageRequestHandler(ciImage: img, options: [:])
        let fg = VNGenerateForegroundInstanceMaskRequest()
        let person = VNGeneratePersonSegmentationRequest()
        person.qualityLevel = .accurate
        person.outputPixelFormat = kCVPixelFormatType_OneComponent8
        try? handler.perform([fg, person])
        if let obs = fg.results?.first {
            m.foreground = obs
            m.handler = handler
            m.instances = Array(obs.allInstances)
            m.instanceLabels = obs.instanceMask
        }
        if let pb = person.results?.first?.pixelBuffer {
            m.person = scaled(CIImage(cvPixelBuffer: pb), to: m.size)
        }
        m.sky = skyMask(img)
        return m
    }

    /// Tiefe nur bei Bedarf, sie braucht das größere Modell
    static func addDepth(_ m: inout AIMasks, image: CIImage) {
        guard m.depth == nil, ModelKit.shared.available(.depth) else { return }
        let img = Composer.origin(image)
        m.depth = ModelKit.shared.depth(img).map { scaled($0.transformed(by: CGAffineTransform(translationX: -$0.extent.minX, y: -$0.extent.minY)), to: m.size) }
    }

    static func scaled(_ mask: CIImage, to size: CGSize) -> CIImage {
        let e = mask.extent
        return mask.transformed(by: CGAffineTransform(scaleX: size.width / e.width, y: size.height / e.height))
    }

    /// Maske der ausgewählten Motive. Ohne Auswahl: alle Vordergrund-Motive.
    static func subjectMask(_ m: AIMasks, selected: [Int]) -> CIImage? {
        guard let obs = m.foreground, let h = m.handler else { return m.person }
        let set = IndexSet(selected.isEmpty ? m.instances : selected.filter { m.instances.contains($0) })
        guard !set.isEmpty, let pb = try? obs.generateScaledMaskForImage(forInstances: set, from: h) else { return m.person }
        return scaled(CIImage(cvPixelBuffer: pb), to: m.size)
    }

    /// Welches Motiv liegt unter dem Finger? Punkt normalisiert, oben links.
    static func instance(at p: CGPoint, in m: AIMasks) -> Int? {
        guard let pb = m.instanceLabels else { return nil }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), rb = CVPixelBufferGetBytesPerRow(pb)
        let x = min(w - 1, max(0, Int(p.x * CGFloat(w)))), y = min(h - 1, max(0, Int(p.y * CGFloat(h))))
        let v = Int(base.advanced(by: y * rb + x).assumingMemoryBound(to: UInt8.self).pointee)
        return v == 0 ? nil : v
    }

    // MARK: Himmel

    /// Himmel finden: helle oder blaue Flächen, von oben her zusammenhängend
    static func skyMask(_ image: CIImage) -> CIImage? {
        let n = 128
        let e = image.extent
        guard e.width > 0 else { return nil }
        let small = Composer.origin(image).transformed(by: CGAffineTransform(scaleX: CGFloat(n) / e.width, y: CGFloat(n) / e.height))
        var px = [UInt8](repeating: 0, count: n * n * 4)
        Composer.ctx.render(small, toBitmap: &px, rowBytes: n * 4, bounds: CGRect(x: 0, y: 0, width: n, height: n), format: .RGBA8, colorSpace: nil)
        // Bitmap-Zeile 0 ist oben
        func cand(_ x: Int, _ y: Int) -> Bool {
            let i = (y * n + x) * 4
            let r = Double(px[i]) / 255, g = Double(px[i + 1]) / 255, b = Double(px[i + 2]) / 255
            let l = 0.299 * r + 0.587 * g + 0.114 * b
            let mx = max(r, g, b), mn = min(r, g, b)
            let sat = mx > 0 ? (mx - mn) / mx : 0
            return (b > r && b >= g * 0.95 && l > 0.35) || (l > 0.72 && sat < 0.18)
        }
        var mask = [UInt8](repeating: 0, count: n * n)
        var stack: [(Int, Int)] = []
        for x in 0..<n where cand(x, 0) { stack.append((x, 0)); mask[x] = 255 }
        while let (x, y) = stack.popLast() {
            for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                let nx = x + dx, ny = y + dy
                guard nx >= 0, ny >= 0, nx < n, ny < Int(Double(n) * 0.8), mask[ny * n + nx] == 0, cand(nx, ny) else { continue }
                mask[ny * n + nx] = 255
                stack.append((nx, ny))
            }
        }
        let count = mask.filter { $0 > 0 }.count
        guard count > n * n / 20 else { return nil }
        guard let provider = CGDataProvider(data: Data(mask) as CFData),
              let cg = CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: n,
                               space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return scaled(CIImage(cgImage: cg), to: e.size).clampedToExtent().applyingGaussianBlur(sigma: Double(min(e.width, e.height)) * 0.01).cropped(to: CGRect(origin: .zero, size: e.size))
    }

    static func skyImage(_ preset: SkyPreset, size: CGSize) -> CIImage? {
        let colors: (CIColor, CIColor)
        switch preset {
        case .none: return nil
        case .blue: colors = (CIColor(red: 0.16, green: 0.42, blue: 0.82), CIColor(red: 0.62, green: 0.8, blue: 0.96))
        case .sunset: colors = (CIColor(red: 0.29, green: 0.2, blue: 0.48), CIColor(red: 1.0, green: 0.55, blue: 0.3))
        case .golden: colors = (CIColor(red: 0.55, green: 0.66, blue: 0.86), CIColor(red: 1.0, green: 0.82, blue: 0.55))
        case .storm: colors = (CIColor(red: 0.16, green: 0.18, blue: 0.22), CIColor(red: 0.45, green: 0.48, blue: 0.52))
        case .night: colors = (CIColor(red: 0.02, green: 0.03, blue: 0.09), CIColor(red: 0.12, green: 0.15, blue: 0.3))
        }
        let g = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: 0, y: size.height), "inputColor0": colors.0,
            "inputPoint1": CIVector(x: 0, y: size.height * 0.35), "inputColor1": colors.1
        ])?.outputImage?.cropped(to: CGRect(origin: .zero, size: size))
        guard var sky = g else { return nil }
        if preset == .night, let noise = CIFilter(name: "CIRandomGenerator")?.outputImage {
            // Sterne: wenige helle Punkte aus Rauschen
            let stars = noise.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 1, y: 0, z: 0, w: 0),
                "inputBVector": CIVector(x: 1, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: -0.985, y: -0.985, z: -0.985, w: 1)
            ]).applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 50, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 50, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 50, w: 0)
            ]).cropped(to: sky.extent)
            sky = stars.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: sky])
        }
        if preset == .storm || preset == .golden || preset == .blue, let noise = CIFilter(name: "CIRandomGenerator")?.outputImage {
            // Weiche Wolken aus stark weichgezeichnetem Rauschen
            let clouds = noise.transformed(by: CGAffineTransform(scaleX: 6, y: 3))
                .applyingGaussianBlur(sigma: Double(size.width) * 0.03)
                .applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: 0.6, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0.6, y: 0, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0.6, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                    "inputBiasVector": CIVector(x: -0.25, y: -0.25, z: -0.25, w: 1)
                ]).cropped(to: sky.extent)
            sky = clouds.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: sky])
        }
        return sky
    }

    // MARK: Entfernen

    static func strokeMask(_ strokes: [Stroke], size: CGSize) -> CIImage? {
        guard !strokes.isEmpty else { return nil }
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        let small = CGSize(width: 512, height: 512 * size.height / max(1, size.width))
        let ui = UIGraphicsImageRenderer(size: small, format: fmt).image { ctx in
            UIColor.black.setFill()
            ctx.fill(CGRect(origin: .zero, size: small))
            UIColor.white.setStroke()
            let c = ctx.cgContext
            c.setLineCap(.round)
            c.setLineJoin(.round)
            for s in strokes {
                c.setLineWidth(CGFloat(s.radius) * 2 * small.width)
                guard let f = s.points.first else { continue }
                c.move(to: CGPoint(x: f.x * small.width, y: f.y * small.height))
                for p in s.points.dropFirst() { c.addLine(to: CGPoint(x: p.x * small.width, y: p.y * small.height)) }
                if s.points.count == 1 { c.addLine(to: CGPoint(x: f.x * small.width + 0.1, y: f.y * small.height)) }
                c.strokePath()
            }
        }
        guard let cg = ui.cgImage else { return nil }
        return scaled(CIImage(cgImage: cg), to: size)
    }

    /// Füllt markierte Stellen aus der Umgebung auf (normalisierte Faltung über mehrere Radien).
    /// Gut für kleine Störungen wie Flecken, Kabel, Passanten am Rand.
    static func inpaint(_ img: CIImage, mask: CIImage) -> CIImage {
        let e = img.extent
        let m = mask.cropped(to: e)
        let keep = m.applyingFilter("CIColorInvert").cropped(to: e)
        // Normalisierte Faltung: Mittel der unmarkierten Umgebung, feiner Radius innen, grober als Reserve
        func estimate(_ r: Double) -> CIImage {
            let sigma = Double(min(e.width, e.height)) * r
            let num = img.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: keep])
                .clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: e)
            let den = keep.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: e)
                .applyingFilter("CIColorClamp", parameters: ["inputMinComponents": CIVector(x: 0.003, y: 0.003, z: 0.003, w: 1)])
            return den.applyingFilter("CIDivideBlendMode", parameters: [kCIInputBackgroundImageKey: num]).cropped(to: e)
        }
        let coarse = estimate(0.06)
        let fine = estimate(0.018)
        // Wo die feine Schätzung genug Umgebung hatte, gilt sie, sonst die grobe
        let support = keep.clampedToExtent().applyingGaussianBlur(sigma: Double(min(e.width, e.height)) * 0.018).cropped(to: e)
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 4, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 4, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 4, w: 0)
            ]).applyingFilter("CIColorClamp")
        let est = fine.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: coarse, kCIInputMaskImageKey: support])
        let soft = m.clampedToExtent().applyingGaussianBlur(sigma: 2).cropped(to: e)
        return est.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: img, kCIInputMaskImageKey: soft]).cropped(to: e)
    }

    // MARK: Anwenden

    /// KI-Schritte auf das zugeschnittene Bild: Entfernen, Himmel, Hintergrund, Unschärfe, Stil, Schärfe
    static func apply(_ input: CIImage, _ p: EditParams, masks: AIMasks?) -> CIImage {
        var img = input
        let e = img.extent
        let m = min(e.width, e.height)

        if let mask = strokeMask(p.strokes, size: e.size) {
            let mk = mask.transformed(by: CGAffineTransform(translationX: e.minX, y: e.minY))
            if ModelKit.shared.available(.lama), let out = ModelKit.shared.inpaint(img, mask: mk, key: "\(p.strokes.count)-\(p.strokes.last?.points.count ?? 0)-\(p.strokes.map(\.radius))") {
                img = out
            } else {
                img = inpaint(img, mask: mk)
            }
        }
        if p.sky != .none, let sm = masks?.sky, let sky = skyImage(p.sky, size: e.size) {
            let mk = scaled(sm, to: e.size).transformed(by: CGAffineTransform(translationX: e.minX, y: e.minY))
            let sk = sky.transformed(by: CGAffineTransform(translationX: e.minX, y: e.minY))
            img = sk.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: img, kCIInputMaskImageKey: mk]).cropped(to: e)
            if p.sky == .sunset || p.sky == .golden {
                img = img.applyingFilter("CITemperatureAndTint", parameters: [
                    "inputNeutral": CIVector(x: 6500, y: 0), "inputTargetNeutral": CIVector(x: 5200, y: 0)
                ])
            }
        }
        let needsSubject = p.background != .keep || p.aiBlur > 0
        // Leere Maske (kein Motiv gefunden): nichts freistellen, sonst verschwimmt das ganze Bild
        if needsSubject, let masks, let sub = subjectMask(masks, selected: p.selected), Merge.meanLuma(sub) > 0.008 {
            let mk = scaled(sub, to: e.size).transformed(by: CGAffineTransform(translationX: e.minX, y: e.minY))
            if p.aiBlur > 0 {
                var inv = mk.applyingFilter("CIColorInvert").clampedToExtent().applyingGaussianBlur(sigma: m * 0.004).cropped(to: e)
                if let d = masks.depth {
                    // Mit Tiefe: je weiter hinter dem Motiv, desto unschärfer, wie bei einem echten Objektiv
                    let dm = scaled(d, to: e.size).transformed(by: CGAffineTransform(translationX: e.minX, y: e.minY))
                    let ds = depthAt(dm, mask: mk)
                    let k = 3.0
                    let far = dm.applyingFilter("CIColorMatrix", parameters: [
                        "inputRVector": CIVector(x: -k, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: -k, y: 0, z: 0, w: 0),
                        "inputBVector": CIVector(x: -k, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                        "inputBiasVector": CIVector(x: k * ds - 0.05, y: k * ds - 0.05, z: k * ds - 0.05, w: 0)
                    ]).applyingFilter("CIColorClamp").clampedToExtent().applyingGaussianBlur(sigma: m * 0.003).cropped(to: e)
                    inv = far.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: inv]).cropped(to: e)
                }
                img = img.clampedToExtent().applyingFilter("CIMaskedVariableBlur", parameters: [
                    "inputMask": inv, kCIInputRadiusKey: p.aiBlur * m * 0.03
                ]).cropped(to: e)
            }
            if p.background != .keep {
                let color: CIColor
                switch p.background {
                case .white: color = CIColor(red: 1, green: 1, blue: 1)
                case .black: color = CIColor(red: 0.04, green: 0.04, blue: 0.04)
                case .sand: color = CIColor(red: 0.91, green: 0.86, blue: 0.78)
                case .grey: color = CIColor(red: 0.55, green: 0.55, blue: 0.56)
                case .keep: color = CIColor(red: 1, green: 1, blue: 1)
                }
                let bg = CIImage(color: color).cropped(to: e)
                img = img.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: bg, kCIInputMaskImageKey: mk]).cropped(to: e)
            }
        }
        if p.relights { img = relight(img, p, masks: masks) }
        img = stylize(img, p.style, m: m).cropped(to: e)
        if p.sharpen > 0 {
            img = img.applyingFilter("CISharpenLuminance", parameters: [kCIInputSharpnessKey: p.sharpen * 0.8, kCIInputRadiusKey: 1.5])
        }
        return img.cropped(to: e)
    }

    /// KI-Licht: Blitz trifft Nahes stark und Fernes kaum, Sonne scheint hinter dem Motiv hervor, Dunst liegt in der Ferne.
    /// Ändert nur Licht und Farbe, nie Formen oder Gesichter.
    static func relight(_ input: CIImage, _ p: EditParams, masks: AIMasks?) -> CIImage {
        var img = input
        let e = img.extent
        let m = min(e.width, e.height)
        func placed(_ i: CIImage) -> CIImage {
            scaled(Composer.origin(i), to: e.size).transformed(by: CGAffineTransform(translationX: e.minX, y: e.minY))
        }
        let subject = masks.flatMap { subjectMask($0, selected: p.selected) }.map(placed).flatMap { Merge.meanLuma($0) > 0.008 ? $0 : nil }
        let near = (masks?.depth.map(placed) ?? subject)?.clampedToExtent().applyingGaussianBlur(sigma: m * 0.006).cropped(to: e)
        if let f = p.flash, f > 0, let near {
            // Abfall wie bei echtem Blitz: steil hinter dem Motiv
            let fall = near.applyingFilter("CIGammaAdjust", parameters: ["inputPower": 1.6]).cropped(to: e)
            let lit = img.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: 0.75 * f])
                .applyingFilter("CIHighlightShadowAdjust", parameters: ["inputHighlightAmount": 1 - 0.35 * f, "inputShadowAmount": 0.35 * f]).cropped(to: e)
            let dark = img.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: -0.95 * f]).cropped(to: e)
            img = lit.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: dark, kCIInputMaskImageKey: fall]).cropped(to: e)
        }
        if let h = p.haze, h > 0, let depth = masks?.depth.map(placed) {
            // quadratisch: Nahes bleibt klar, erst die Ferne verschwindet
            let far = depth.applyingFilter("CIColorInvert").applyingFilter("CIGammaAdjust", parameters: ["inputPower": 2.2])
                .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0.42 * h, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0.42 * h, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 0.42 * h, w: 0)
            ]).clampedToExtent().applyingGaussianBlur(sigma: m * 0.012).cropped(to: e)
            let fog = CIImage(color: CIColor(red: 0.86, green: 0.88, blue: 0.9)).cropped(to: e)
            img = fog.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: img, kCIInputMaskImageKey: far]).cropped(to: e)
        }
        if let s = p.sun, s > 0,
           let glow = CIFilter(name: "CIRadialGradient", parameters: [
               "inputCenter": CIVector(x: e.minX + e.width * 0.78, y: e.minY + e.height * 0.86),
               "inputRadius0": m * 0.05, "inputRadius1": m * 0.95,
               "inputColor0": CIColor(red: s * 0.85, green: s * 0.55, blue: s * 0.25), "inputColor1": CIColor(red: 0, green: 0, blue: 0)
           ])?.outputImage?.cropped(to: e) {
            var light = glow
            if let subject {
                // Das Motiv steht davor und bekommt nur einen Rest des Scheins
                let behind = subject.applyingFilter("CIColorInvert").applyingFilter("CIColorClamp", parameters: [
                    "inputMinComponents": CIVector(x: 0.3, y: 0.3, z: 0.3, w: 1), "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)
                ]).clampedToExtent().applyingGaussianBlur(sigma: m * 0.008).cropped(to: e)
                light = glow.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: behind]).cropped(to: e)
            }
            img = light.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: img]).cropped(to: e)
        }
        return img
    }

    /// Mittlere Tiefe unter der Motivmaske
    static func depthAt(_ depth: CIImage, mask: CIImage) -> Double {
        let e = depth.extent
        let both = depth.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: mask]).cropped(to: e)
        func avg(_ i: CIImage) -> Double {
            guard let o = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: i, kCIInputExtentKey: CIVector(cgRect: e)])?.outputImage else { return 0 }
            var px = [Float](repeating: 0, count: 4)
            Composer.ctx.render(o, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBAf, colorSpace: nil)
            return Double(px[0])
        }
        let mm = avg(mask)
        return mm > 0.01 ? avg(both) / mm : 0.6
    }

    static func stylize(_ img: CIImage, _ s: StylePreset, m: CGFloat) -> CIImage {
        let e = img.extent
        switch s {
        case .none:
            return img
        case .comic:
            return img.applyingFilter("CIComicEffect")
        case .pencil:
            let lines = img.applyingFilter("CILineOverlay", parameters: [
                "inputNRNoiseLevel": 0.05, "inputEdgeIntensity": 1.2, "inputThreshold": 0.15, "inputContrast": 50
            ])
            return lines.applyingFilter("CISourceOverCompositing", parameters: [
                kCIInputBackgroundImageKey: CIImage(color: CIColor(red: 0.97, green: 0.96, blue: 0.93)).cropped(to: e)
            ])
        case .poster:
            return img.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.3, kCIInputContrastKey: 1.15])
                .applyingFilter("CIColorPosterize", parameters: ["inputLevels": 5])
        case .watercolor:
            let soft = img.applyingFilter("CIMedianFilter").applyingFilter("CIMedianFilter")
                .clampedToExtent().applyingGaussianBlur(sigma: m * 0.002).cropped(to: e)
                .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.15, kCIInputBrightnessKey: 0.04])
            let edges = img.applyingFilter("CIEdges", parameters: [kCIInputIntensityKey: 2]).applyingFilter("CIColorInvert")
                .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
            return edges.applyingFilter("CIMultiplyBlendMode", parameters: [kCIInputBackgroundImageKey: soft])
        case .halftone:
            return img.applyingFilter("CICMYKHalftone", parameters: ["inputWidth": max(6, m * 0.008), kCIInputCenterKey: CIVector(x: e.midX, y: e.midY)])
        case .pixel:
            return img.applyingFilter("CIPixellate", parameters: [kCIInputScaleKey: max(8, m * 0.02), kCIInputCenterKey: CIVector(x: e.midX, y: e.midY)])
        case .crystal:
            return img.applyingFilter("CICrystallize", parameters: [kCIInputRadiusKey: max(8, m * 0.015), kCIInputCenterKey: CIVector(x: e.midX, y: e.midY)])
        case .planet:
            return planet(img)
        }
    }

    /// Mini-Planet: Bild um einen Kreis wickeln, Boden innen, Himmel außen
    static func planet(_ img: CIImage) -> CIImage {
        let e = img.extent
        // auf Ursprung, vertikal spiegeln, damit der Boden in die Mitte kommt
        let base = img.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
            .transformed(by: CGAffineTransform(scaleX: 1, y: -1).translatedBy(x: 0, y: -e.height))
        let r = e.width * 0.04
        let c = CIVector(x: e.width / 2, y: e.height / 2)
        let wrapped = base.applyingFilter("CICircularWrap", parameters: [kCIInputCenterKey: c, kCIInputRadiusKey: r, kCIInputAngleKey: Double.pi / 2])
        let half = min(r + e.height, max(wrapped.extent.width, wrapped.extent.height) / 2)
        let square = CGRect(x: c.x - half, y: c.y - half, width: half * 2, height: half * 2)
        let avg = img.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: e)])
            .cropped(to: CGRect(x: e.minX, y: e.minY, width: 1, height: 1))
            .transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
            .applyingFilter("CIAffineClamp", parameters: [kCIInputTransformKey: NSValue(cgAffineTransform: .identity)])
        let filled = wrapped.composited(over: avg).cropped(to: square)
        let k = max(e.width, e.height) / square.width
        let scaled = filled.transformed(by: CGAffineTransform(translationX: -square.minX, y: -square.minY))
            .transformed(by: CGAffineTransform(scaleX: k, y: k))
        let s = scaled.extent
        return scaled.transformed(by: CGAffineTransform(translationX: e.midX - s.midX, y: e.midY - s.midY)).cropped(to: e)
    }

    /// Motiv als PNG mit transparentem Hintergrund
    static func sticker(_ image: CIImage, masks: AIMasks, selected: [Int]) -> Data? {
        guard let sub = subjectMask(masks, selected: selected) else { return nil }
        let e = image.extent
        let mk = scaled(sub, to: e.size).transformed(by: CGAffineTransform(translationX: e.minX, y: e.minY))
        let clear = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0)).cropped(to: e)
        let out = image.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: clear, kCIInputMaskImageKey: mk])
        return Composer.ctx.pngRepresentation(of: out, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    }
}
