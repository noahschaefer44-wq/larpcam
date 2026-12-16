import CoreImage
import Vision
import UIKit

enum BlendMode: String, CaseIterable, Identifiable {
    case screen = "Aufhellen", add = "Addieren", multiply = "Multiplizieren", darken = "Abdunkeln", lighten = "Hellere Farbe"
    var id: String { rawValue }
    var filter: String {
        switch self {
        case .screen: return "CIScreenBlendMode"
        case .add: return "CIAdditionCompositing"
        case .multiply: return "CIMultiplyBlendMode"
        case .darken: return "CIDarkenBlendMode"
        case .lighten: return "CILightenBlendMode"
        }
    }
}

/// Mehrere Aufnahmen zu einem Bild: ausrichten, Fokus-Stacking, Belichtungsreihe, Mehrfachbelichtung, Fotostreifen
enum Merge {
    static func image(_ data: Data) -> CIImage? {
        CIImage(data: data, options: [.applyOrientationProperty: true]).map(Composer.origin)
    }

    /// Verschiebt `img` so, dass es deckungsgleich mit `ref` liegt (Vision, Translation)
    static func align(_ img: CIImage, to ref: CIImage) -> CIImage {
        let small = 640 / max(ref.extent.width, ref.extent.height)
        let a = ref.transformed(by: CGAffineTransform(scaleX: small, y: small))
        let b = img.transformed(by: CGAffineTransform(scaleX: small, y: small))
        let req = VNTranslationalImageRegistrationRequest(targetedCIImage: b, options: [:])
        try? VNImageRequestHandler(ciImage: a, options: [:]).perform([req])
        guard let t = req.results?.first?.alignmentTransform else { return img }
        return img.transformed(by: CGAffineTransform(translationX: t.tx / small, y: t.ty / small)).cropped(to: ref.extent)
    }

    static func luma(_ img: CIImage) -> CIImage {
        img.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0.299, y: 0.587, z: 0.114, w: 0),
            "inputGVector": CIVector(x: 0.299, y: 0.587, z: 0.114, w: 0),
            "inputBVector": CIVector(x: 0.299, y: 0.587, z: 0.114, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)
        ])
    }

    /// Schärfekarte: Kanten der Helligkeit, weichgezeichnet
    static func sharpness(_ img: CIImage) -> CIImage {
        let e = img.extent
        return luma(img).applyingFilter("CIEdges", parameters: [kCIInputIntensityKey: 6])
            .clampedToExtent().applyingGaussianBlur(sigma: Double(min(e.width, e.height)) * 0.006).cropped(to: e)
    }

    /// Fokus-Stacking: pro Stelle das schärfste Bild
    static func focusStack(_ list: [CIImage]) -> CIImage? {
        guard let first = list.first else { return nil }
        var result = first
        var best = sharpness(first)
        for raw in list.dropFirst() {
            let img = align(raw, to: first)
            let s = sharpness(img)
            // Maske: wo dieses Bild schärfer ist als das bisher beste
            let diff = best.applyingFilter("CISubtractBlendMode", parameters: [kCIInputBackgroundImageKey: s])
                .applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: 25, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 25, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: 25, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)
                ])
                .applyingFilter("CIColorClamp")
                .clampedToExtent().applyingGaussianBlur(sigma: 2).cropped(to: first.extent)
            result = img.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: result, kCIInputMaskImageKey: diff])
            best = s.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: best])
        }
        return result.cropped(to: first.extent)
    }

    /// Belichtungsreihe zu einem Bild mit mehr Dynamik: Schatten aus der hellen,
    /// Lichter aus der dunklen Aufnahme
    static func exposureFuse(_ list: [CIImage]) -> CIImage? {
        guard list.count >= 2 else { return list.first }
        let ref = list[list.count / 2]
        let aligned = list.map { align($0, to: ref) }
        let byBrightness = aligned.sorted { meanLuma($0) < meanLuma($1) }
        let dark = byBrightness.first!, bright = byBrightness.last!
        let e = ref.extent
        let blur = Double(min(e.width, e.height)) * 0.02
        let l = luma(ref).clampedToExtent().applyingGaussianBlur(sigma: blur).cropped(to: e)
        let shadowMask = l.applyingFilter("CIColorInvert")
            .applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: 0.8, y: 0, z: 0, w: 0),
                                                         "inputGVector": CIVector(x: 0, y: 0.8, z: 0, w: 0),
                                                         "inputBVector": CIVector(x: 0, y: 0, z: 0.8, w: 0)])
        let highMask = l.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 1.6, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 1.6, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 1.6, w: 0), "inputBiasVector": CIVector(x: -0.7, y: -0.7, z: -0.7, w: 0)
        ]).applyingFilter("CIColorClamp")
        var out = bright.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: ref, kCIInputMaskImageKey: shadowMask])
        out = dark.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: out, kCIInputMaskImageKey: highMask])
        return out.cropped(to: e)
    }

    static func meanLuma(_ img: CIImage) -> Float {
        guard let f = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: img, kCIInputExtentKey: CIVector(cgRect: img.extent)]),
              let o = f.outputImage else { return 0.5 }
        var px = [UInt8](repeating: 0, count: 4)
        Composer.ctx.render(o, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
        return (0.299 * Float(px[0]) + 0.587 * Float(px[1]) + 0.114 * Float(px[2])) / 255
    }

    /// Doppelgänger: Personen aus allen Aufnahmen auf den Hintergrund der letzten setzen
    static func clones(_ shots: [CIImage]) -> CIImage? {
        guard let base = shots.last else { return nil }
        var out = base
        let e = base.extent
        for raw in shots.dropLast() {
            let img = align(raw, to: base)
            guard let mask = personMask(img) else { continue }
            let soft = mask.clampedToExtent().applyingGaussianBlur(sigma: Double(min(e.width, e.height)) * 0.003).cropped(to: e)
            out = img.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: out, kCIInputMaskImageKey: soft]).cropped(to: e)
        }
        return out
    }

    /// Personen-Maske in Bildgröße, genaue Stufe
    static func personMask(_ img: CIImage) -> CIImage? {
        let e = img.extent
        let small = downscaledForVision(img)
        let req = VNGeneratePersonSegmentationRequest()
        req.qualityLevel = .accurate
        try? VNImageRequestHandler(ciImage: small, options: [:]).perform([req])
        guard let pb = req.results?.first?.pixelBuffer else { return nil }
        let m = CIImage(cvPixelBuffer: pb)
        let me = m.extent
        return m.transformed(by: CGAffineTransform(scaleX: e.width / me.width, y: e.height / me.height))
            .transformed(by: CGAffineTransform(translationX: e.minX, y: e.minY)).cropped(to: e)
    }

    private static func downscaledForVision(_ img: CIImage) -> CIImage {
        let e = img.extent
        let k = min(1, 2048 / max(e.width, e.height))
        return img.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY)).transformed(by: CGAffineTransform(scaleX: k, y: k))
    }

    /// Mehrfachbelichtung zweier Aufnahmen
    static func double(_ a: CIImage, _ b: CIImage, mode: BlendMode) -> CIImage {
        let bb = b.transformed(by: CGAffineTransform(scaleX: a.extent.width / b.extent.width, y: a.extent.height / b.extent.height))
        return bb.applyingFilter(mode.filter, parameters: [kCIInputBackgroundImageKey: a]).cropped(to: a.extent)
    }

    /// Fotostreifen wie aus dem Fotoautomaten: vier Bilder untereinander auf Papier
    static func strip(_ photos: [CGImage]) -> CGImage? {
        guard !photos.isEmpty else { return nil }
        let w: CGFloat = 1000, pad: CGFloat = 50
        let cellW = w - pad * 2, cellH = cellW * 0.75
        let footer: CGFloat = 170
        let size = CGSize(width: w, height: pad + CGFloat(photos.count) * (cellH + pad * 0.6) + footer)
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        fmt.opaque = true
        let ui = UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
            UIColor(red: 0.97, green: 0.96, blue: 0.93, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            for (i, cg) in photos.enumerated() {
                let r = CGRect(x: pad, y: pad + CGFloat(i) * (cellH + pad * 0.6), width: cellW, height: cellH)
                // Mittig zuschneiden auf 4:3 quer
                let iw = CGFloat(cg.width), ih = CGFloat(cg.height)
                let k = max(cellW / iw, cellH / ih)
                ctx.cgContext.saveGState()
                ctx.cgContext.clip(to: r)
                UIImage(cgImage: cg).draw(in: CGRect(x: r.midX - iw * k / 2, y: r.midY - ih * k / 2, width: iw * k, height: ih * k))
                ctx.cgContext.restoreGState()
            }
            let df = DateFormatter()
            df.dateFormat = "dd.MM.yyyy"
            let title = NSAttributedString(string: "LarpCam", attributes: [
                .font: UIFont.systemFont(ofSize: 44, weight: .semibold), .foregroundColor: UIColor(white: 0.12, alpha: 1)
            ])
            let date = NSAttributedString(string: df.string(from: Date()), attributes: [
                .font: UIFont.monospacedDigitSystemFont(ofSize: 28, weight: .regular), .foregroundColor: UIColor(white: 0.45, alpha: 1)
            ])
            let y = size.height - footer + 40
            title.draw(at: CGPoint(x: (w - title.size().width) / 2, y: y))
            date.draw(at: CGPoint(x: (w - date.size().width) / 2, y: y + 60))
        }
        return ui.cgImage
    }

    static func jpeg(_ img: CIImage) -> Data? {
        Composer.ctx.jpegRepresentation(of: img, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!,
                                        options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.93])
    }
}
