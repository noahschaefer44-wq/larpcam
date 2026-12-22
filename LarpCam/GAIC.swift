import CoreML
import QuartzCore
import CoreImage
import CoreVideo
import Accelerate

/// GAIC: bewertet Bildausschnitte (Zeng, Li, Cao, Zhang: „Grid Anchor based Image Cropping“, TPAMI 2020, MIT).
/// Das Netz liest das Bild einmal (MobileNetV2 auf der Neural Engine) und bewertet danach beliebig viele
/// Ausschnitte über RoIAlign (was im Ausschnitt liegt) und RoDAlign (was weggeschnitten wird).
/// Beide Ausrichtungen rechnet diese Datei nach, genau wie die CPU-Fassung des Originals (tools/gaic_ops.py).
final class GAIC {
    static let shared = GAIC()

    private let lock = NSLock()
    private var backbone: MLModel?
    private var head: MLModel?
    private var tried = false
    private let warmLock = NSLock()
    private var warmed = false

    static let align = 9
    static let reddim = 16
    /// Eingangsgrößen, die das Modell kennt (Breite, Höhe)
    static let sizes: [(Int, Int)] = [(256, 352), (352, 256), (256, 256), (256, 448), (448, 256), (256, 320), (320, 256)]

    private func url(_ name: String) -> URL? {
        Bundle.main.url(forResource: name, withExtension: "mlmodelc")
            ?? Bundle.main.url(forResource: name, withExtension: "mlmodelc", subdirectory: "MLModels")
    }

    var available: Bool { url("GAIC") != nil && url("GAICHead") != nil }

    private func load() -> (MLModel, MLModel)? {
        lock.lock(); defer { lock.unlock() }
        if let b = backbone, let h = head { return (b, h) }
        guard !tried || backbone != nil else { return nil }
        tried = true
        guard let bu = url("GAIC"), let hu = url("GAICHead") else { return nil }
        let c = MLModelConfiguration()
        c.computeUnits = .all
        guard let b = try? MLModel(contentsOf: bu, configuration: c) else { return nil }
        // Kopf: Neural Engine oder Grafikchip, je nachdem was auf diesem iPhone schneller ist
        var best: (MLModel, Double)?
        for units in [MLComputeUnits.all, .cpuAndGPU] {
            let ch = MLModelConfiguration()
            ch.computeUnits = units
            guard let h = try? MLModel(contentsOf: hu, configuration: ch) else { continue }
            let t = GAIC.benchmark(h)
            DevLog.shared.log("gaic", "Kopf \(units == .all ? "Neural Engine" : "Grafikchip"): \(Int(t * 1000)) ms für 400 Ausschnitte")
            if best == nil || t < best!.1 { best = (h, t) }
        }
        guard let h = best?.0 else { return nil }
        backbone = b; head = h
        return (b, h)
    }

    private static func benchmark(_ h: MLModel) -> Double {
        guard let arr = try? MLMultiArray(shape: [400, NSNumber(value: 2 * reddim), NSNumber(value: align), NSNumber(value: align)], dataType: .float32),
              let input = try? MLDictionaryFeatureProvider(dictionary: ["rois": MLFeatureValue(multiArray: arr)]) else { return .infinity }
        _ = try? h.prediction(from: input)        // erster Lauf lädt
        let t0 = CACurrentMediaTime()
        _ = try? h.prediction(from: input)
        return CACurrentMediaTime() - t0
    }

    /// Beim App-Start: Modelle laden und einmal rechnen lassen, damit die Neural Engine ihr Programm
    /// schon übersetzt hat, bevor der erste Scan kommt (sonst dauert der erste Scan viele Sekunden)
    func warmUp(then: (() -> Void)? = nil) {
        warmLock.lock()
        let first = !warmed
        warmed = true
        warmLock.unlock()
        guard first else { then?(); return }
        DispatchQueue.global(qos: .userInitiated).async {
            defer { then?() }
            let t0 = CACurrentMediaTime()
            _ = self.load()
            let img = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: CGRect(x: 0, y: 0, width: 384, height: 512))
            if let F = self.features(img) {
                _ = self.score(F, crops: GAIC.anchors(aspect: 0.75, imageAspect: 0.75, steps: 3, minEdge: 0.6, positions: 3))
            }
            DevLog.shared.log("gaic", "aufgewärmt in \(Int((CACurrentMediaTime() - t0) * 1000)) ms")
        }
    }

    /// Passende Eingangsgröße zum Seitenverhältnis des Bildes
    static func inputSize(for e: CGRect) -> (Int, Int) {
        let ar = e.width / max(e.height, 1)
        return sizes.min { abs(log(CGFloat($0.0) / CGFloat($0.1) / ar)) < abs(log(CGFloat($1.0) / CGFloat($1.1) / ar)) }!
    }

    /// Merkmalskarte des Bildes (Kanäle × Höhe × Breite, Zeilen von oben)
    struct Features {
        let data: [Float]
        let c: Int, h: Int, w: Int
        let inW: Int, inH: Int
    }

    func features(_ image: CIImage) -> Features? {
        guard let (b, _) = load() else { return nil }
        let src = Composer.origin(image)
        let (w, h) = GAIC.inputSize(for: src.extent)
        let scaled = src.transformed(by: CGAffineTransform(scaleX: CGFloat(w) / src.extent.width, y: CGFloat(h) / src.extent.height))
        guard let pb = ModelKit.buffer(scaled, w, h),
              let out = try? b.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: pb)])),
              let arr = out.featureValue(for: "features")?.multiArrayValue else { return nil }
        let shape = arr.shape.map { $0.intValue }
        guard shape.count == 4 else { return nil }
        let (c, fh, fw) = (shape[1], shape[2], shape[3])
        let strides = arr.strides.map { $0.intValue }
        var data = [Float](repeating: 0, count: c * fh * fw)
        // Strides beachten: Core ML kann Zeilen auffüllen
        for ci in 0..<c {
            for y in 0..<fh {
                for x in 0..<fw {
                    let i = ci * strides[1] + y * strides[2] + x * strides[3]
                    data[(ci * fh + y) * fw + x] = arr.dataType == .float32
                        ? arr.dataPointer.assumingMemoryBound(to: Float.self)[i]
                        : arr[i].floatValue
                }
            }
        }
        return Features(data: data, c: c, h: fh, w: fw, inW: w, inH: h)
    }

    // MARK: RoIAlign und RoDAlign (wie die CPU-Fassung des Originals)

    @inline(__always)
    private static func bilinear(_ f: UnsafePointer<Float>, _ H: Int, _ W: Int, _ h: Float, _ w: Float) -> Float {
        let hs = min(Int(h.rounded(.down)), H - 2), ws = min(Int(w.rounded(.down)), W - 2)
        let hr = h - Float(hs), wr = w - Float(ws)
        let ul = f[hs * W + ws], ur = f[hs * W + ws + 1], dl = f[(hs + 1) * W + ws], dr = f[(hs + 1) * W + ws + 1]
        return ul * (1 - hr) * (1 - wr) + ur * (1 - hr) * wr + dl * hr * (1 - wr) + dr * hr * wr
    }

    /// Eingang für den Bewertungskopf, 2·C × 9 × 9, Box in Eingabepixeln (x1, y1, x2, y2)
    static func roiFeatures(_ F: Features, box: [Float], into out: UnsafeMutablePointer<Float>) {
        let n = align + 1
        let scale: Float = 1.0 / 16
        let x1 = box[0] * scale, y1 = box[1] * scale, x2 = box[2] * scale, y2 = box[3] * scale
        let rw = max(x2 - x1 + 1, 0), rh = max(y2 - y1 + 1, 0)
        let bh = rh / Float(n - 1), bw = rw / Float(n - 1)
        let dbh = Float(Double(F.h) - 1.001) / Float(n - 1), dbw = Float(Double(F.w) - 1.001) / Float(n - 1)
        var roi = [Float](repeating: 0, count: n * n), rod = [Float](repeating: 0, count: n * n)
        F.data.withUnsafeBufferPointer { buf in
            for c in 0..<F.c {
                let f = buf.baseAddress! + c * F.h * F.w
                for ph in 0..<n {
                    for pw in 0..<n {
                        let h = Float(ph) * bh + y1, w = Float(pw) * bw + x1
                        roi[ph * n + pw] = (h < 0 || h >= Float(F.h) || w < 0 || w >= Float(F.w)) ? 0 : bilinear(f, F.h, F.w, h, w)
                        let dh = Float(ph) * dbh, dw = Float(pw) * dbw
                        rod[ph * n + pw] = (dh >= y1 && dh <= y2 && dw >= x1 && dw <= x2) ? 0 : bilinear(f, F.h, F.w, dh, dw)
                    }
                }
                // 2×2-Mittelung auf 9 × 9
                for y in 0..<align {
                    for x in 0..<align {
                        let a = roi[y * n + x] + roi[(y + 1) * n + x] + roi[y * n + x + 1] + roi[(y + 1) * n + x + 1]
                        let b = rod[y * n + x] + rod[(y + 1) * n + x] + rod[y * n + x + 1] + rod[(y + 1) * n + x + 1]
                        out[(c * align + y) * align + x] = 0.25 * a
                        out[((F.c + c) * align + y) * align + x] = 0.25 * b
                    }
                }
            }
        }
    }

    /// Bewertet Ausschnitte (normalisiert, oben links). Höher ist besser; Werte sind relativ.
    func score(_ F: Features, crops: [CGRect]) -> [Float]? {
        guard let (_, h) = load(), !crops.isEmpty else { return nil }
        let per = 2 * F.c * GAIC.align * GAIC.align
        guard let arr = try? MLMultiArray(shape: [NSNumber(value: crops.count), NSNumber(value: 2 * F.c),
                                                  NSNumber(value: GAIC.align), NSNumber(value: GAIC.align)], dataType: .float32) else { return nil }
        let p = arr.dataPointer.assumingMemoryBound(to: Float.self)
        let W = Float(F.inW), H = Float(F.inH)
        // auf alle Kerne verteilt
        let base = UnsafeMutablePointer<Float>(p)
        DispatchQueue.concurrentPerform(iterations: crops.count) { i in
            let r = crops[i]
            // Wie im Original ganzzahlige Pixelkoordinaten, x2/y2 inklusive
            let box: [Float] = [(Float(r.minX) * W).rounded(), (Float(r.minY) * H).rounded(),
                                (Float(r.maxX) * W).rounded(), (Float(r.maxY) * H).rounded()]
            GAIC.roiFeatures(F, box: box, into: base + i * per)
        }
        guard let out = try? h.prediction(from: MLDictionaryFeatureProvider(dictionary: ["rois": MLFeatureValue(multiArray: arr)])),
              let s = out.featureValue(for: "scores")?.multiArrayValue else { return nil }
        return (0..<crops.count).map { s[$0].floatValue }
    }

    // MARK: Kandidaten

    /// Rasterkandidaten wie im Original (12 Felder, mindestens halbe Fläche), normalisiert
    static func anchors(bins: Int = 12) -> [CGRect] {
        var out: [CGRect] = []
        let b = CGFloat(bins)
        for x1 in 0..<(bins / 3) { for y1 in 0..<(bins / 3) {
            for x2 in (bins / 3 * 2)..<bins { for y2 in (bins / 3 * 2)..<bins {
                let area = CGFloat((x2 - x1) * (y2 - y1)) / (b * b)
                guard area > 0.4999 else { continue }
                out.append(CGRect(x: (0.5 + CGFloat(x1)) / b, y: (0.5 + CGFloat(y1)) / b,
                                  width: CGFloat(x2 - x1) / b, height: CGFloat(y2 - y1) / b))
            } }
        } }
        return out
    }

    /// Kandidaten in festem Seitenverhältnis (Breite/Höhe in Bildpixeln), Kantenlänge 100 % bis `minEdge`.
    /// Der erste Kandidat ist immer der größte mittige (bei gleichem Verhältnis: das ganze Bild).
    static func anchors(aspect: CGFloat, imageAspect: CGFloat, steps: Int = 9, minEdge: CGFloat = 0.6, positions: Int = 7) -> [CGRect] {
        var out: [CGRect] = []
        // relative Breite und Höhe für das Ziel-Seitenverhältnis bei voller Größe
        var fw: CGFloat = 1, fh: CGFloat = imageAspect / aspect
        if fh > 1 { fh = 1; fw = aspect / imageAspect }
        for s in 0..<steps {
            let k = 1 - CGFloat(s) * (1 - minEdge) / CGFloat(steps - 1)
            let w = fw * k, h = fh * k
            let nx = w > 0.999 ? 1 : positions, ny = h > 0.999 ? 1 : positions
            if s == 0 { out.append(CGRect(x: (1 - w) / 2, y: (1 - h) / 2, width: w, height: h)) }
            for i in 0..<nx { for j in 0..<ny {
                if s == 0 && (nx == 1 || i == nx / 2) && (ny == 1 || j == ny / 2) { continue }
                let x = nx == 1 ? (1 - w) / 2 : (1 - w) * CGFloat(i) / CGFloat(nx - 1)
                let y = ny == 1 ? (1 - h) / 2 : (1 - h) * CGFloat(j) / CGFloat(ny - 1)
                out.append(CGRect(x: x, y: y, width: w, height: h))
            } }
        }
        return out
    }
}
