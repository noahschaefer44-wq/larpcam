import Vision
import CoreImage
import CoreGraphics

/// Saliency-Karte von Vision (68 × 68), mit Integralbild für schnelle Flächensummen
struct Heatmap {
    let w: Int
    let h: Int
    private let integral: [Double]
    private let total: Double

    init?(_ pb: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_OneComponent32Float,
              let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), rb = CVPixelBufferGetBytesPerRow(pb)
        var ii = [Double](repeating: 0, count: (w + 1) * (h + 1))
        for y in 0..<h {
            let row = base.advanced(by: y * rb).assumingMemoryBound(to: Float.self)
            var acc = 0.0
            for x in 0..<w {
                acc += Double(max(0, row[x]))
                ii[(y + 1) * (w + 1) + x + 1] = ii[y * (w + 1) + x + 1] + acc
            }
        }
        self.w = w
        self.h = h
        self.integral = ii
        self.total = max(1e-6, ii[(h + 1) * (w + 1) - 1])
    }

    /// Anteil der Aufmerksamkeit innerhalb des Rechtecks (oben links normalisiert)
    func mass(_ r: CGRect) -> Double {
        let x0 = max(0, min(w, Int((r.minX * CGFloat(w)).rounded())))
        let x1 = max(0, min(w, Int((r.maxX * CGFloat(w)).rounded())))
        let y0 = max(0, min(h, Int((r.minY * CGFloat(h)).rounded())))
        let y1 = max(0, min(h, Int((r.maxY * CGFloat(h)).rounded())))
        let a = w + 1
        let s = integral[y1 * a + x1] - integral[y0 * a + x1] - integral[y1 * a + x0] + integral[y0 * a + x0]
        return s / total
    }
}

struct SceneInfo {
    enum Kind { case face, person, object }
    var kind: Kind
    var box: CGRect           // Motiv, oben links normalisiert
    var point: CGPoint        // Blickpunkt des Motivs
    var gaze: CGFloat         // −1 schaut nach links, +1 nach rechts, 0 frontal
    var joints: [CGPoint]
    var named: [String: CGPoint] = [:]
    var heat: Heatmap?
    var symmetry: CGFloat     // 0 bis 1
}

/// Motiv-Erkennung mit Vision: Gesichter samt Blickrichtung, Personen, Körperpose,
/// Aufmerksamkeits-Saliency und Bildsymmetrie
enum SceneAnalyzer {
    /// `live`: im Sucher wird die Symmetrie nicht gebraucht
    static func analyze(_ image: CIImage, pose: Bool, live: Bool = false) -> SceneInfo? {
        let attention = VNGenerateAttentionBasedSaliencyImageRequest()
        let faces = VNDetectFaceLandmarksRequest()
        let humans = VNDetectHumanRectanglesRequest()
        humans.upperBodyOnly = false
        let handler = VNImageRequestHandler(ciImage: image, options: [:])
        try? handler.perform([attention, faces, humans])

        let sal = attention.results?.first
        let heat = live ? nil : sal.flatMap { Heatmap($0.pixelBuffer) }
        let symmetry = live ? 0 : symmetryScore(image)

        func flip(_ b: CGRect) -> CGRect {
            CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
        }
        let people = (humans.results ?? []).filter { $0.confidence > 0.5 }.map { flip($0.boundingBox) }

        var info: SceneInfo?

        if let face = (faces.results ?? []).max(by: { area($0.boundingBox) < area($1.boundingBox) }),
           area(face.boundingBox) > 0.002 {
            let fb = flip(face.boundingBox)
            var gaze: CGFloat = 0
            if let nose = face.landmarks?.nose?.normalizedPoints, !nose.isEmpty {
                let nx = nose.map { CGFloat($0.x) }.reduce(0, +) / CGFloat(nose.count)
                let off = (nx - 0.5) * 6
                gaze = abs(off) > 0.35 ? max(-1, min(1, off)) : 0
            }
            let center = CGPoint(x: fb.midX, y: fb.midY)
            let body = people.first { $0.contains(center) }
                ?? CGRect(x: fb.midX - fb.width * 1.4, y: fb.minY - fb.height * 0.3,
                          width: fb.width * 2.8, height: fb.height * 3.6).intersection(Composer.full)
            info = SceneInfo(kind: .face, box: body.union(fb),
                             point: CGPoint(x: fb.midX, y: fb.minY + fb.height * 0.4),
                             gaze: gaze, joints: [], heat: heat, symmetry: symmetry)
        } else if let p = people.max(by: { area($0) < area($1) }), area(p) > 0.01 {
            info = SceneInfo(kind: .person, box: p, point: CGPoint(x: p.midX, y: p.minY + p.height * 0.18),
                             gaze: 0, joints: [], heat: heat, symmetry: symmetry)
        } else if let objs = sal?.salientObjects, !objs.isEmpty {
            let weight: (VNRectangleObservation) -> CGFloat = { CGFloat($0.confidence) * sqrt(area($0.boundingBox)) }
            if let top = objs.max(by: { weight($0) < weight($1) }) {
                let b = flip(top.boundingBox)
                info = SceneInfo(kind: .object, box: b, point: CGPoint(x: b.midX, y: b.midY),
                                 gaze: 0, joints: [], heat: heat, symmetry: symmetry)
            }
        }

        if pose, var i = info, i.kind != .object {
            let req = VNDetectHumanBodyPoseRequest()
            try? handler.perform([req])
            if let obs = req.results?.first, let pts = try? obs.recognizedPoints(.all) {
                i.joints = pts.values.filter { $0.confidence > 0.3 }.map { CGPoint(x: $0.location.x, y: 1 - $0.location.y) }
                let keys: [(VNHumanBodyPoseObservation.JointName, String)] = [
                    (.nose, "nose"), (.neck, "neck"),
                    (.leftShoulder, "LS"), (.rightShoulder, "RS"), (.leftElbow, "LE"), (.rightElbow, "RE"),
                    (.leftWrist, "LW"), (.rightWrist, "RW"), (.leftHip, "LH"), (.rightHip, "RH"),
                    (.leftKnee, "LK"), (.rightKnee, "RK"), (.leftAnkle, "LA"), (.rightAnkle, "RA")
                ]
                for (jn, key) in keys {
                    if let pt = pts[jn], pt.confidence > 0.3 {
                        i.named[key] = CGPoint(x: pt.location.x, y: 1 - pt.location.y)
                    }
                }
            }
            info = i
        }
        return info
    }

    static func area(_ r: CGRect) -> CGFloat { r.width * r.height }

    static func iou(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let i = a.intersection(b)
        guard !i.isNull else { return 0 }
        let ia = area(i)
        return ia / max(0.0001, area(a) + area(b) - ia)
    }

    /// Alle lohnenden Motive einer Szene: Gesichter, Personen und einzelne Objekte.
    /// Für den Scan, der daraus das beste Bild wählt (etwa eines von mehreren Autos).
    static func subjects(_ image: CIImage, precise: Bool = true) -> [SceneInfo] {
        let attention = VNGenerateAttentionBasedSaliencyImageRequest()
        let objectness = VNGenerateObjectnessBasedSaliencyImageRequest()
        let faces = VNDetectFaceLandmarksRequest()
        let humans = VNDetectHumanRectanglesRequest()
        humans.upperBodyOnly = false
        let handler = VNImageRequestHandler(ciImage: image, options: [:])
        try? handler.perform([attention, objectness, faces, humans])

        let heat = precise ? attention.results?.first.flatMap { Heatmap($0.pixelBuffer) } : nil
        let symmetry = precise ? symmetryScore(image) : 0
        func flip(_ b: CGRect) -> CGRect { CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height) }

        var out: [SceneInfo] = []
        let people = (humans.results ?? []).filter { $0.confidence > 0.5 }.map { flip($0.boundingBox) }
        for face in (faces.results ?? []).sorted(by: { area($0.boundingBox) > area($1.boundingBox) }).prefix(2) where area(face.boundingBox) > 0.002 {
            let fb = flip(face.boundingBox)
            var gaze: CGFloat = 0
            if let nose = face.landmarks?.nose?.normalizedPoints, !nose.isEmpty {
                let nx = nose.map { CGFloat($0.x) }.reduce(0, +) / CGFloat(nose.count)
                let off = (nx - 0.5) * 6
                gaze = abs(off) > 0.35 ? max(-1, min(1, off)) : 0
            }
            let center = CGPoint(x: fb.midX, y: fb.midY)
            let body = people.first { $0.contains(center) }
                ?? CGRect(x: fb.midX - fb.width * 1.4, y: fb.minY - fb.height * 0.3, width: fb.width * 2.8, height: fb.height * 3.6).intersection(Composer.full)
            out.append(SceneInfo(kind: .face, box: body.union(fb), point: CGPoint(x: fb.midX, y: fb.minY + fb.height * 0.4),
                                 gaze: gaze, joints: [], heat: heat, symmetry: symmetry))
        }
        for p in people.sorted(by: { area($0) > area($1) }).prefix(2) where area(p) > 0.01 {
            if out.contains(where: { iou($0.box, p) > 0.4 }) { continue }
            out.append(SceneInfo(kind: .person, box: p, point: CGPoint(x: p.midX, y: p.minY + p.height * 0.18),
                                 gaze: 0, joints: [], heat: heat, symmetry: symmetry))
        }
        // Genaue Objektumrisse aus Apples Vordergrund-Masken (iOS 17): pro Instanz die Box aus der Maske
        if precise, #available(iOS 17.0, *) {
            for b in foregroundBoxes(image) where area(b) > 0.004 && area(b) < 0.85 {
                if out.contains(where: { iou($0.box, b) > 0.45 }) { continue }
                out.append(SceneInfo(kind: .object, box: b, point: CGPoint(x: b.midX, y: b.midY),
                                     gaze: 0, joints: [], heat: heat, symmetry: symmetry))
                if out.count >= 4 { break }
            }
        }
        let objs = (objectness.results?.first?.salientObjects ?? []) + (attention.results?.first?.salientObjects ?? [])
        let ranked = objs.sorted { CGFloat($0.confidence) * sqrt(area($0.boundingBox)) > CGFloat($1.confidence) * sqrt(area($1.boundingBox)) }
        for o in ranked {
            let b = flip(o.boundingBox)
            guard area(b) > 0.004, area(b) < 0.85 else { continue }
            if out.contains(where: { iou($0.box, b) > 0.45 }) { continue }
            out.append(SceneInfo(kind: .object, box: b, point: CGPoint(x: b.midX, y: b.midY),
                                 gaze: 0, joints: [], heat: heat, symmetry: symmetry))
            if out.count >= 5 { break }
        }
        return out
    }

    /// Boxen der Vordergrund-Instanzen, oben links normalisiert, größte zuerst
    @available(iOS 17.0, *)
    static func foregroundBoxes(_ image: CIImage) -> [CGRect] {
        let req = VNGenerateForegroundInstanceMaskRequest()
        guard (try? VNImageRequestHandler(ciImage: image, options: [:]).perform([req])) != nil,
              let obs = req.results?.first else { return [] }
        let pb = obs.instanceMask
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return [] }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), row = CVPixelBufferGetBytesPerRow(pb)
        let p = base.assumingMemoryBound(to: UInt8.self)
        var minX = [Int: Int](), minY = [Int: Int](), maxX = [Int: Int](), maxY = [Int: Int](), count = [Int: Int]()
        for y in 0..<h {
            for x in 0..<w {
                let v = Int(p[y * row + x])
                guard v > 0 else { continue }
                minX[v] = min(minX[v] ?? x, x); maxX[v] = max(maxX[v] ?? x, x)
                minY[v] = min(minY[v] ?? y, y); maxY[v] = max(maxY[v] ?? y, y)
                count[v, default: 0] += 1
            }
        }
        // Vision-Maske hat den Ursprung oben links
        return count.keys.sorted { count[$0]! > count[$1]! }.compactMap { k in
            guard let x0 = minX[k], let x1 = maxX[k], let y0 = minY[k], let y1 = maxY[k] else { return nil }
            return CGRect(x: CGFloat(x0) / CGFloat(w), y: CGFloat(y0) / CGFloat(h),
                          width: CGFloat(x1 - x0 + 1) / CGFloat(w), height: CGFloat(y1 - y0 + 1) / CGFloat(h))
        }
    }

    /// Spiegelsymmetrie links/rechts auf einem 24 × 24 Helligkeitsraster
    static func symmetryScore(_ image: CIImage) -> CGFloat {
        let n = 24
        let e = image.extent
        guard e.width > 0, e.height > 0 else { return 0 }
        let small = image
            .transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
            .transformed(by: CGAffineTransform(scaleX: CGFloat(n) / e.width, y: CGFloat(n) / e.height))
        var px = [UInt8](repeating: 0, count: n * n * 4)
        Composer.ctx.render(small, toBitmap: &px, rowBytes: n * 4,
                            bounds: CGRect(x: 0, y: 0, width: n, height: n), format: .RGBA8, colorSpace: nil)
        var l = [Float](repeating: 0, count: n * n)
        var mean: Float = 0
        for i in 0..<(n * n) {
            l[i] = 0.299 * Float(px[i * 4]) + 0.587 * Float(px[i * 4 + 1]) + 0.114 * Float(px[i * 4 + 2])
            mean += l[i]
        }
        mean /= Float(n * n)
        var diff: Float = 0, spread: Float = 0
        for y in 0..<n {
            for x in 0..<n {
                diff += abs(l[y * n + x] - l[y * n + (n - 1 - x)])
                spread += abs(l[y * n + x] - mean)
            }
        }
        return CGFloat(max(0, min(1, 1 - diff / max(1, spread * 2))))
    }
}
