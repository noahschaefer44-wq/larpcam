import UIKit
import CoreImage
import Photos
import Vision

struct EditResult {
    let original: UIImage
    let result: UIImage
    let jpeg: Data
    let before: Float?
    let after: Float?
    let zoom: CGFloat
    let angle: CGFloat
    let keystone: Double?
    let tried: Int
    let steps: [String]
    let exposure: ExposureAdvice
    let model: String
}

/// Fertiges Foto: Horizont, stürzende Linien, bester Ausschnitt nach Ästhetik-KI,
/// Licht und Farbe, Film-Look
enum Editor {
    static let names: [String: String] = [
        "CIFaceBalance": "Hauttöne",
        "CIVibrance": "Lebendigkeit",
        "CIToneCurve": "Tonwertkurve",
        "CIHighlightShadowAdjust": "Lichter und Schatten",
        "CITemperatureAndTint": "Weißabgleich",
        "CIExposureAdjust": "Belichtung"
    ]

    static func process(_ input: CIImage, meta: CaptureMeta) async -> EditResult? {
        let img = Composer.origin(input)
        let preview = Composer.downscaled(img, maxSide: 1024)
        let exposure = ExposureMeter.measure(preview)

        // 1 Stürzende Linien aus der Neigung beim Auslösen
        var work = img
        var keystone: Double?
        if let p = meta.pitch, let fov = meta.fov, abs(p) >= 1.5, abs(p) <= 20 {
            work = correctKeystone(work, pitchDeg: p, fovDeg: fov, zoom: meta.zoomFactor)
            keystone = p
        }

        // 2 Horizont
        let angle = horizon(Composer.downscaled(work, maxSide: 1024))
        if angle != 0 {
            let e = work.extent
            work = Composer.origin(work.applyingFilter("CIStraightenFilter", parameters: [kCIInputAngleKey: -angle]).cropped(to: e))
        }
        let small = Composer.downscaled(work, maxSide: 1024)

        // 3 Ausschnitt: Raster-Anker nach Regeln vorsortiert, die Ästhetik-KI entscheidet
        var cands: [(CGRect, CGFloat)] = [(Composer.full, 0)]
        if let info = SceneAnalyzer.analyze(small, pose: true) {
            cands = CropEngine.ranked(info, limit: 14).map { ($0, CropEngine.score($0, info)) }
            if !cands.contains(where: { $0.0 == Composer.full }) {
                cands.append((Composer.full, CropEngine.score(Composer.full, info)))
            }
        }
        let ruleMax = cands.map { $0.1 }.max() ?? 0
        var best = Composer.full
        var bestScore: Float = -10
        for (c, rule) in cands {
            let a = await Aesthetics.score(Composer.crop(small, c)) ?? -1
            let r = Float(max(-2, rule - ruleMax))
            let total = a + r * 0.15
            if total > bestScore { bestScore = total; best = c }
        }
        let cropped = Composer.crop(work, best)

        // 4 Licht und Farbe, nur wenn die KI das Ergebnis besser findet
        var enhanced = cropped
        var steps: [String] = []
        for f in cropped.autoAdjustmentFilters(options: [.redEye: false]) {
            f.setValue(enhanced, forKey: kCIInputImageKey)
            if let o = f.outputImage {
                enhanced = o
                steps.append(names[f.name] ?? f.name)
            }
        }
        let before = await Aesthetics.score(img)
        let plain = await Aesthetics.score(cropped)
        var output = enhanced
        var after = await Aesthetics.score(enhanced)
        if let p = plain, let a = after, a < p - 0.03 {
            output = cropped; after = plain; steps = []
        }

        // 5 Film-Look
        if meta.look != .natural {
            output = meta.look.apply(output)
            steps.append(meta.look.rawValue)
        }

        let fe = output.extent
        guard let cg = Composer.ctx.createCGImage(output, from: fe),
              let og = Composer.ctx.createCGImage(preview, from: preview.extent) else { return nil }
        let out = UIImage(cgImage: cg)
        guard let jpeg = out.jpegData(compressionQuality: 0.92) else { return nil }
        return EditResult(original: UIImage(cgImage: og), result: out, jpeg: jpeg,
                          before: before, after: after, zoom: 1 / best.width,
                          angle: angle * 180 / .pi, keystone: keystone, tried: cands.count,
                          steps: steps, exposure: exposure, model: Aesthetics.modelName)
    }

    static func horizon(_ image: CIImage) -> CGFloat {
        let req = VNDetectHorizonRequest()
        let handler = VNImageRequestHandler(ciImage: image, options: [:])
        do { try handler.perform([req]) } catch { return 0 }
        guard let a = req.results?.first?.angle else { return 0 }
        let deg = abs(a) * 180 / .pi
        return deg >= 0.6 && deg <= 15 ? a : 0
    }

    /// Dreht das Bild virtuell um die Querachse zurück, bis senkrechte Linien parallel stehen
    static func correctKeystone(_ img: CIImage, pitchDeg: Double, fovDeg: Double, zoom: Double) -> CIImage {
        let e = img.extent
        let w = Double(e.width), h = Double(e.height)
        let f = (h / 2) * max(1, zoom) / tan(fovDeg * .pi / 360)
        let a = -pitchDeg * .pi / 180
        func map(_ x: Double, _ y: Double) -> CGPoint {
            let u = x - w / 2, v = y - h / 2
            let y2 = v * cos(a) - f * sin(a)
            let z2 = v * sin(a) + f * cos(a)
            return CGPoint(x: f * u / z2 + w / 2, y: f * y2 / z2 + h / 2)
        }
        let tl = map(0, h), tr = map(w, h), bl = map(0, 0), br = map(w, 0)
        let out = img.applyingFilter("CIPerspectiveTransform", parameters: [
            "inputTopLeft": CIVector(cgPoint: tl), "inputTopRight": CIVector(cgPoint: tr),
            "inputBottomLeft": CIVector(cgPoint: bl), "inputBottomRight": CIVector(cgPoint: br)
        ])
        // Größtes Rechteck im ursprünglichen Seitenverhältnis innerhalb des Trapezes
        let left = max(tl.x, bl.x), right = min(tr.x, br.x)
        let bottom = max(bl.y, br.y), top = min(tl.y, tr.y)
        guard right > left, top > bottom else { return img }
        var rw = right - left, rh = top - bottom
        let aspect = e.width / e.height
        if rw / rh > aspect { rw = rh * aspect } else { rh = rw / aspect }
        let inner = CGRect(x: (left + right - rw) / 2, y: (bottom + top - rh) / 2, width: rw, height: rh)
        let k = e.width / rw
        return Composer.origin(out.cropped(to: inner)).transformed(by: CGAffineTransform(scaleX: k, y: k))
    }

    static func save(_ data: Data, done: @escaping (Bool) -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async { done(false) }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
            }) { ok, _ in
                DispatchQueue.main.async { done(ok) }
            }
        }
    }
}
