import Vision
import CoreML
import CoreImage

/// Bewertet, wie schön ein Bild ist: −1 (misslungen) bis 1 (sehr schön)
protocol AestheticScorer {
    func score(_ image: CGImage) async -> Float?
}

/// Apples Ästhetik-Modell aus Vision, läuft auf der Neural Engine
struct AppleScorer: AestheticScorer {
    func score(_ image: CGImage) async -> Float? {
        let req = CalculateImageAestheticsScoresRequest()
        return try? await req.perform(on: image).overallScore
    }
}

/// Eigenes NIMA-Modell (Neural Image Assessment) als Core-ML-Datei.
/// Liegt `NIMA.mlmodel` im Projekt, wird es statt Apples Modell benutzt.
/// Erwartet ein Bild als Eingabe und 10 Wahrscheinlichkeiten (Noten 1 bis 10) als Ausgabe.
final class NIMAScorer: AestheticScorer {
    private let model: VNCoreMLModel

    init?() {
        guard let url = Bundle.main.url(forResource: "NIMA", withExtension: "mlmodelc") else { return nil }
        let config = MLModelConfiguration()
        config.computeUnits = .all
        guard let ml = try? MLModel(contentsOf: url, configuration: config),
              let vn = try? VNCoreMLModel(for: ml) else { return nil }
        model = vn
    }

    func score(_ image: CGImage) async -> Float? {
        let req = VNCoreMLRequest(model: model)
        req.imageCropAndScaleOption = .scaleFill
        try? VNImageRequestHandler(cgImage: image, options: [:]).perform([req])
        guard let obs = req.results?.first as? VNCoreMLFeatureValueObservation,
              let arr = obs.featureValue.multiArrayValue, arr.count >= 10 else { return nil }
        var mean: Float = 0, sum: Float = 0
        for i in 0..<10 {
            let p = arr[i].floatValue
            mean += p * Float(i + 1)
            sum += p
        }
        mean /= max(1e-6, sum)
        return (mean - 5.5) / 4.5
    }
}

enum Aesthetics {
    static let scorer: AestheticScorer = (NIMAScorer() as AestheticScorer?) ?? AppleScorer()
    static var modelName: String { scorer is NIMAScorer ? "NIMA" : "Apple Vision" }

    static func score(_ image: CIImage) async -> Float? {
        let small = Composer.downscaled(Composer.origin(image), maxSide: 512)
        guard let cg = Composer.ctx.createCGImage(small, from: small.extent) else { return nil }
        return await scorer.score(cg)
    }

    static func score(_ cg: CGImage) async -> Float? {
        await scorer.score(cg)
    }
}
