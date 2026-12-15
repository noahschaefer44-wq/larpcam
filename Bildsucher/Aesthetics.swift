import Vision
import CoreML
import CoreImage

/// Ergebnis des KI-Ensembles. Alle Werte −1 (misslungen) bis 1 (sehr schön).
struct AestheticResult: Equatable {
    var score: Float
    var apple: Float?
    var nima: Float?
    var technical: Float?
    /// Apple hält das Bild für ein reines Gebrauchsfoto (Dokument, Quittung, Bildschirm)
    var utility = false
}

/// NIMA (Neural Image Assessment, MobileNet) als Core-ML-Modell auf der Neural Engine.
/// Gibt 10 Wahrscheinlichkeiten für die Noten 1 bis 10 aus.
final class NIMAModel {
    private let model: VNCoreMLModel

    init?(_ name: String) {
        guard let url = Bundle.main.url(forResource: name, withExtension: "mlmodelc") else { return nil }
        let config = MLModelConfiguration()
        config.computeUnits = .all
        guard let ml = try? MLModel(contentsOf: url, configuration: config),
              let vn = try? VNCoreMLModel(for: ml) else { return nil }
        model = vn
    }

    /// Mittlere Note 1 bis 10
    func mean(_ image: CGImage) -> Float? {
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
        return mean / max(1e-6, sum)
    }
}

/// Drei Modelle bewerten gemeinsam: Apples Ästhetik-Modell, NIMA Ästhetik und NIMA Technik
/// (Schärfe, Rauschen, Belichtungsfehler)
enum Aesthetics {
    static let nima = NIMAModel("NIMA")
    static let technical = NIMAModel("NIMATechnical")

    static var modelName: String {
        switch AppSettings.currentAIMode {
        case .apple: return "Apple"
        case .nima: return nima != nil ? "NIMA" : "Apple"
        case .ensemble: return nima != nil ? "Apple + NIMA" : "Apple"
        }
    }

    /// Bewertung synchron, für Hintergrund-Queues
    static func evaluateSync(_ cg: CGImage) -> AestheticResult? {
        final class Box: @unchecked Sendable { var value: AestheticResult? }
        let sem = DispatchSemaphore(value: 0)
        let box = Box()
        Task.detached {
            box.value = await evaluate(cg)
            sem.signal()
        }
        sem.wait()
        return box.value
    }

    /// NIMA-Noten liegen meist zwischen 3,5 und 6,5, daher auf −1 bis 1 gestreckt
    private static func norm(_ mean: Float) -> Float { max(-1, min(1, (mean - 5) / 1.5)) }

    static func evaluate(_ cg: CGImage) async -> AestheticResult? {
        let mode = AppSettings.currentAIMode
        var apple: Float?
        var utility = false
        if mode != .nima || nima == nil {
            let req = CalculateImageAestheticsScoresRequest()
            if let r = try? await req.perform(on: cg) {
                apple = r.overallScore
                utility = r.isUtility
            }
        }
        let n = mode == .apple ? nil : nima?.mean(cg).map(norm)
        let t = mode == .apple ? nil : technical?.mean(cg).map(norm)
        var parts: [(Float, Float)] = []
        if let apple { parts.append((apple, 0.45)) }
        if let n { parts.append((n, 0.4)) }
        if let t { parts.append((t, 0.15)) }
        guard !parts.isEmpty else { return nil }
        let w = parts.map { $0.1 }.reduce(0, +)
        let s = parts.map { $0.0 * $0.1 }.reduce(0, +) / w
        return AestheticResult(score: s, apple: apple, nima: n, technical: t, utility: utility)
    }

    static func score(_ image: CIImage) async -> Float? {
        let small = Composer.downscaled(Composer.origin(image), maxSide: 512)
        guard let cg = Composer.ctx.createCGImage(small, from: small.extent) else { return nil }
        return await evaluate(cg)?.score
    }

    static func score(_ cg: CGImage) async -> Float? {
        await evaluate(cg)?.score
    }
}
