import CoreML
import CoreImage
import CoreVideo
import Accelerate
import UIKit

/// Zusätzliche KI-Modelle, die der Build von Hugging Face lädt und als .mlmodelc beilegt:
/// LaMa (Objekte entfernen), Real-ESRGAN (4× hochrechnen), Depth Anything V2 (Tiefe).
/// Die Ein- und Ausgaben werden zur Laufzeit aus der Modellbeschreibung gelesen,
/// damit leicht unterschiedliche Umwandlungen ohne Codeänderung laufen.
final class ModelKit {
    static let shared = ModelKit()

    enum Kind: String, CaseIterable { case lama = "LaMa", esrgan = "ESRGAN", depth = "Depth" }

    private var models: [Kind: MLModel] = [:]
    private let lock = NSLock()
    /// Eigene Sperre je Modell: ein großes Modell, das gerade lädt, darf den Scan nicht aufhalten
    private let loading: [Kind: NSLock] = Dictionary(uniqueKeysWithValues: Kind.allCases.map { ($0, NSLock()) })
    private var inpaintCache: (key: String, image: CIImage)?

    init() {
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil) { [weak self] _ in
            self?.unload([.lama, .esrgan])
            ColorEngine.trim()
            DevLog.shared.log("speicher", "Warnung vom System, große Modelle entladen")
        }
    }

    func url(_ k: Kind) -> URL? {
        Bundle.main.url(forResource: k.rawValue, withExtension: "mlmodelc")
            ?? Bundle.main.url(forResource: k.rawValue, withExtension: "mlmodelc", subdirectory: "MLModels")
    }

    func available(_ k: Kind) -> Bool { url(k) != nil }

    static var debug = false
    static func log(_ s: String) { if debug { print("PROBE", s) } }

    func model(_ k: Kind) -> MLModel? {
        let gate = loading[k]!
        gate.lock(); defer { gate.unlock() }
        lock.lock()
        let have = models[k]
        lock.unlock()
        if let have { return have }
        guard let u = url(k) else { return nil }
        let c = MLModelConfiguration()
        c.computeUnits = .all
        guard let m = try? MLModel(contentsOf: u, configuration: c) else { return nil }
        lock.lock(); models[k] = m; lock.unlock()
        return m
    }

    /// Modelle im Hintergrund vorladen. Beim Start nur, was der Scan braucht; die großen Editor-Modelle
    /// kommen erst, wenn der KI-Bereich aufgeht (spart mehrere hundert MB und die Neural Engine beim Start).
    func warmUp(_ kinds: [Kind] = [.depth]) {
        DispatchQueue.global(qos: .utility).async {
            for k in kinds where self.available(k) { _ = self.model(k) }
        }
    }

    /// Speicher freigeben, z. B. wenn der Editor schließt
    func unload() {
        unload(Kind.allCases)
    }

    func unload(_ kinds: [Kind]) {
        lock.lock()
        for k in kinds { models[k] = nil }
        inpaintCache = nil
        lock.unlock()
    }

    // MARK: Objekte entfernen

    /// LaMa auf einem quadratischen Ausschnitt um die Pinselstriche, danach weich zurückgesetzt
    func inpaint(_ img: CIImage, mask: CIImage, key: String) -> CIImage? {
        let e = img.extent
        let fullKey = key + "\(e)"
        lock.lock()
        if let c = inpaintCache, c.key == fullKey { lock.unlock(); return c.image }
        lock.unlock()
        guard let m = model(.lama) else { return nil }
        let inputs = m.modelDescription.inputDescriptionsByName
        guard let maskName = inputs.keys.first(where: { $0.lowercased().contains("mask") }),
              let imageName = inputs.keys.first(where: { $0 != maskName }) else { return nil }
        let side = ModelKit.inputSide(inputs[imageName]!) ?? 512

        // Bereich der Striche finden
        guard let box = ModelKit.maskBounds(mask.cropped(to: e)) else { ModelKit.log("inpaint: leere Maske"); return img }
        let pad = max(box.width, box.height) * 0.6 + 32
        var region = box.insetBy(dx: -pad, dy: -pad)
        let s = min(max(region.width, region.height, CGFloat(side)), min(e.width, e.height))
        region = CGRect(x: region.midX - s / 2, y: region.midY - s / 2, width: s, height: s)
        region.origin.x = min(max(region.minX, e.minX), e.maxX - s)
        region.origin.y = min(max(region.minY, e.minY), e.maxY - s)

        let k = CGFloat(side) / s
        let toModel = CGAffineTransform(translationX: -region.minX, y: -region.minY).scaledBy(x: 1, y: 1)
        let crop = img.cropped(to: region).transformed(by: toModel).transformed(by: CGAffineTransform(scaleX: k, y: k))
        let mcrop = mask.cropped(to: region).transformed(by: toModel).transformed(by: CGAffineTransform(scaleX: k, y: k))
            .applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: 4])
            .cropped(to: CGRect(x: 0, y: 0, width: side, height: side))
        guard let fi = ModelKit.feature(inputs[imageName]!, crop, gray: false),
              let fm = ModelKit.feature(inputs[maskName]!, mcrop, gray: true),
              let provider = try? MLDictionaryFeatureProvider(dictionary: [imageName: fi, maskName: fm]),
              let out = try? m.prediction(from: provider),
              let name = m.modelDescription.outputDescriptionsByName.keys.first,
              let value = out.featureValue(for: name),
              var result = ModelKit.image(value, normalize: false) else { ModelKit.log("inpaint: Vorhersage fehlgeschlagen"); return nil }
        ModelKit.log("inpaint box \(box) region \(region) mask \(mask.extent) img \(e)")
        if ModelKit.debug, let ma = fm.multiArrayValue, let ia = fi.multiArrayValue {
            let mp = ma.dataPointer.bindMemory(to: Float.self, capacity: ma.count)
            let ip = ia.dataPointer.bindMemory(to: Float.self, capacity: ia.count)
            var sum: Float = 0
            for i in 0..<ma.count { sum += mp[i] }
            // Mitte der Box in Modell-Pixeln (Zeile von oben)
            let cx = Int((box.midX - region.minX) * k), cy = side - 1 - Int((box.midY - region.minY) * k)
            ModelKit.log("inpaint maskSum \(sum) maskAtCenter \(mp[cy * side + cx]) imgAtCenter \(ip[cy * side + cx]) resultExtent \(result.extent) type \(ma.dataType.rawValue) \(ia.dataType.rawValue)")
            if let o = value.multiArrayValue {
                let op = o.dataPointer.bindMemory(to: Float.self, capacity: o.count)
                ModelKit.log("inpaint outAtCenter \(op[cy * side + cx]) \(op[side * side + cy * side + cx])")
            }
        }
        let r = result.extent
        result = result.transformed(by: CGAffineTransform(scaleX: s / r.width, y: s / r.height))
            .transformed(by: CGAffineTransform(translationX: region.minX, y: region.minY))
        let soft = mask.applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: 3])
            .clampedToExtent().applyingGaussianBlur(sigma: 3).cropped(to: e)
        let merged = result.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: img, kCIInputMaskImageKey: soft]).cropped(to: e)
        // fest rendern, damit die Vorhersage nicht bei jedem Zeichnen neu läuft
        guard let cg = Composer.ctx.createCGImage(merged, from: e) else { return merged }
        let fixed = CIImage(cgImage: cg).transformed(by: CGAffineTransform(translationX: e.minX, y: e.minY))
        lock.lock(); inpaintCache = (fullKey, fixed); lock.unlock()
        return fixed
    }

    // MARK: Hochrechnen

    /// Real-ESRGAN in Kacheln. Nur für Bilder bis etwa 2400 Pixel, sonst wird es zu groß.
    func upscale(_ img: CIImage) -> CIImage? {
        guard let m = model(.esrgan) else { return nil }
        let e = img.extent
        guard max(e.width, e.height) <= 2400 else { return nil }
        let inputs = m.modelDescription.inputDescriptionsByName
        guard let first = inputs.first, let tile = ModelKit.inputSide(first.value),
              let outName = m.modelDescription.outputDescriptionsByName.keys.first else { return nil }
        let inName = first.key, inDesc = first.value
        let base = img.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
        let clamped = base.clampedToExtent()
        let overlap = 16
        let step = tile - overlap * 2
        let W = Int(e.width.rounded()), H = Int(e.height.rounded())
        var scale = 4
        var pieces: [(CIImage, CGRect)] = []
        var y = 0
        while y < H {
            var x = 0
            while x < W {
                let src = CGRect(x: x - overlap, y: y - overlap, width: tile, height: tile)
                let input = clamped.cropped(to: src).transformed(by: CGAffineTransform(translationX: -src.minX, y: -src.minY))
                guard let f = ModelKit.feature(inDesc, input, gray: false),
                      let p = try? MLDictionaryFeatureProvider(dictionary: [inName: f]),
                      let o = try? m.prediction(from: p), let v = o.featureValue(for: outName),
                      let out = ModelKit.image(v, normalize: false) else { return nil }
                scale = max(1, Int((out.extent.width / CGFloat(tile)).rounded()))
                // Rand der Kachel abschneiden, nur das Innere übernehmen
                let inner = CGRect(x: overlap * scale, y: overlap * scale, width: min(step, W - x) * scale, height: min(step, H - y) * scale)
                let placed = out.cropped(to: inner).transformed(by: CGAffineTransform(translationX: CGFloat(x * scale - overlap * scale), y: CGFloat(y * scale - overlap * scale)))
                pieces.append((placed, CGRect(x: x * scale, y: y * scale, width: Int(inner.width), height: Int(inner.height))))
                x += step
            }
            y += step
        }
        var canvas = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: W * scale, height: H * scale))
        for (p, r) in pieces { canvas = p.cropped(to: r).composited(over: canvas) }
        return canvas
    }

    // MARK: Tiefe

    /// Relative Tiefe als Graustufenbild in der Größe des Eingangs: hell = nah
    func depth(_ img: CIImage) -> CIImage? {
        guard let m = model(.depth) else { return nil }
        let e = img.extent
        guard let first = m.modelDescription.inputDescriptionsByName.first,
              let outName = m.modelDescription.outputDescriptionsByName.keys.first else { return nil }
        let inName = first.key, inDesc = first.value
        let size = ModelKit.inputSize(inDesc) ?? CGSize(width: 518, height: 392)
        let input = img.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
            .transformed(by: CGAffineTransform(scaleX: size.width / e.width, y: size.height / e.height))
        guard let f = ModelKit.feature(inDesc, input, gray: false),
              let p = try? MLDictionaryFeatureProvider(dictionary: [inName: f]),
              let o = try? m.prediction(from: p), let v = o.featureValue(for: outName),
              let d = ModelKit.image(v, normalize: true) else { return nil }
        let de = d.extent
        return d.transformed(by: CGAffineTransform(scaleX: e.width / de.width, y: e.height / de.height))
            .transformed(by: CGAffineTransform(translationX: e.minX, y: e.minY))
    }

    // MARK: Helfer für beliebige Modelle

    static func inputSize(_ d: MLFeatureDescription) -> CGSize? {
        if let c = d.imageConstraint {
            if c.pixelsWide > 0 && c.pixelsHigh > 0 { return CGSize(width: c.pixelsWide, height: c.pixelsHigh) }
            if let s = c.sizeConstraint.enumeratedImageSizes.first { return CGSize(width: s.pixelsWide, height: s.pixelsHigh) }
            return nil
        }
        if let c = d.multiArrayConstraint {
            let sh = c.shape.map(\.intValue)
            if sh.count >= 2, sh[sh.count - 1] > 1 { return CGSize(width: sh[sh.count - 1], height: sh[sh.count - 2]) }
        }
        return nil
    }

    static func inputSide(_ d: MLFeatureDescription) -> Int? {
        inputSize(d).map { Int(max($0.width, $0.height)) }
    }

    static func maskBounds(_ mask: CIImage) -> CGRect? {
        let e = mask.extent
        let k: CGFloat = 256 / max(e.width, e.height)
        let w = max(1, Int(e.width * k)), h = max(1, Int(e.height * k))
        let small = mask.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY)).transformed(by: CGAffineTransform(scaleX: k, y: k))
        guard let pb = buffer(small, w, h) else { return nil }
        let px = bytes(pb)
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h { for x in 0..<w where px[(y * w + x) * 4 + 2] > 20 {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        } }
        guard maxX >= 0 else { return nil }
        // Pixelpuffer-Zeilen laufen von oben, Core Image von unten
        return CGRect(x: e.minX + CGFloat(minX) / k, y: e.minY + CGFloat(h - 1 - maxY) / k,
                      width: CGFloat(maxX - minX + 1) / k, height: CGFloat(maxY - minY + 1) / k)
    }

    /// Rendert in einen BGRA-Pixelpuffer. Core Image kennt dessen Ausrichtung, daher kein Kippen.
    static func buffer(_ img: CIImage, _ w: Int, _ h: Int) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, attrs, &pb)
        guard let pb else { return nil }
        Composer.ctx.render(img, to: pb, bounds: CGRect(x: 0, y: 0, width: w, height: h), colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return pb
    }

    /// Bytes eines BGRA-Puffers, dicht gepackt, Zeile 0 oben
    static func bytes(_ pb: CVPixelBuffer) -> [UInt8] {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), row = CVPixelBufferGetBytesPerRow(pb)
        var out = [UInt8](repeating: 0, count: w * h * 4)
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return out }
        out.withUnsafeMutableBytes { dst in
            for y in 0..<h { memcpy(dst.baseAddress!.advanced(by: y * w * 4), base.advanced(by: y * row), w * 4) }
        }
        return out
    }

    /// Bild als Modell-Eingabe: Pixelpuffer oder MLMultiArray (1×3×H×W bzw. 1×1×H×W, Werte 0 bis 1)
    static func feature(_ d: MLFeatureDescription, _ image: CIImage, gray: Bool) -> MLFeatureValue? {
        guard let size = inputSize(d) else { return nil }
        let w = Int(size.width), h = Int(size.height)
        let e = image.extent
        let fitted = image.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
            .transformed(by: CGAffineTransform(scaleX: CGFloat(w) / e.width, y: CGFloat(h) / e.height))
            .cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        if let c = d.imageConstraint {
            let fmt = c.pixelFormatType
            var pb: CVPixelBuffer?
            let attrs = [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary
            CVPixelBufferCreate(nil, w, h, fmt, attrs, &pb)
            guard let pb else { return nil }
            Composer.ctx.render(fitted, to: pb, bounds: CGRect(x: 0, y: 0, width: w, height: h),
                                colorSpace: fmt == kCVPixelFormatType_OneComponent8 ? nil : CGColorSpace(name: CGColorSpace.sRGB))
            return MLFeatureValue(pixelBuffer: pb)
        }
        guard let c = d.multiArrayConstraint else { return nil }
        let shape = c.shape.map(\.intValue)
        let channels = shape.count >= 3 ? shape[shape.count - 3] : 1
        guard let src = buffer(fitted, w, h) else { return nil }
        let px = bytes(src)
        // BGRA: Kanal r = 2, g = 1, b = 0
        let order = [2, 1, 0]
        let type: MLMultiArrayDataType = c.dataType == .float16 ? .float16 : .float32
        guard let arr = try? MLMultiArray(shape: c.shape, dataType: type) else { return nil }
        let strides = arr.strides.map(\.intValue)
        let cs = strides.count >= 3 ? strides[strides.count - 3] : 0
        let ys = strides[strides.count - 2], xs = strides[strides.count - 1]
        let count = arr.count
        if type == .float16 {
            let ptr = arr.dataPointer.bindMemory(to: Float16.self, capacity: count)
            for ch in 0..<channels { for y in 0..<h { for x in 0..<w {
                let i = (y * w + x) * 4
                let v = gray || channels == 1 ? Float(px[i + 2]) / 255 : Float(px[i + order[min(ch, 2)]]) / 255
                ptr[ch * cs + y * ys + x * xs] = Float16(v)
            } } }
        } else {
            let ptr = arr.dataPointer.bindMemory(to: Float.self, capacity: count)
            for ch in 0..<channels { for y in 0..<h { for x in 0..<w {
                let i = (y * w + x) * 4
                ptr[ch * cs + y * ys + x * xs] = gray || channels == 1 ? Float(px[i + 2]) / 255 : Float(px[i + order[min(ch, 2)]]) / 255
            } } }
        }
        return MLFeatureValue(multiArray: arr)
    }

    /// Modell-Ausgabe zurück in ein Bild. `normalize` streckt Werte auf 0 bis 1 (für Tiefe).
    static func image(_ v: MLFeatureValue, normalize: Bool) -> CIImage? {
        if let pb = v.imageBufferValue {
            let fmt = CVPixelBufferGetPixelFormatType(pb)
            if !normalize && (fmt == kCVPixelFormatType_32BGRA || fmt == kCVPixelFormatType_32ARGB || fmt == kCVPixelFormatType_32RGBA) {
                return CIImage(cvPixelBuffer: pb)
            }
            return grayFromBuffer(pb, normalize: normalize)
        }
        guard let arr = v.multiArrayValue else { return nil }
        let shape = arr.shape.map(\.intValue)
        guard shape.count >= 2 else { return nil }
        let h = shape[shape.count - 2], w = shape[shape.count - 1]
        let channels = shape.count >= 3 ? shape[shape.count - 3] : 1
        let strides = arr.strides.map(\.intValue)
        let cs = strides.count >= 3 ? strides[strides.count - 3] : 0
        let ys = strides[strides.count - 2], xs = strides[strides.count - 1]
        var vals = [Float](repeating: 0, count: w * h * min(3, channels))
        let nc = min(3, channels)
        func read(_ idx: Int) -> Float {
            switch arr.dataType {
            case .float16: return Float(arr.dataPointer.bindMemory(to: Float16.self, capacity: arr.count)[idx])
            case .double: return Float(arr.dataPointer.bindMemory(to: Double.self, capacity: arr.count)[idx])
            case .int32: return Float(arr.dataPointer.bindMemory(to: Int32.self, capacity: arr.count)[idx])
            default: return arr.dataPointer.bindMemory(to: Float.self, capacity: arr.count)[idx]
            }
        }
        var lo = Float.greatestFiniteMagnitude, hi = -Float.greatestFiniteMagnitude
        for ch in 0..<nc { for y in 0..<h { for x in 0..<w {
            let v = read(ch * cs + y * ys + x * xs)
            vals[(y * w + x) * nc + ch] = v
            lo = min(lo, v); hi = max(hi, v)
        } } }
        var scale: Float = 1, offset: Float = 0
        if normalize { offset = lo; scale = hi > lo ? 1 / (hi - lo) : 1 }
        else if hi > 1.5 { scale = 1 / 255 }
        else if lo < -0.2 { offset = -1; scale = 0.5 }
        var px = [UInt8](repeating: 255, count: w * h * 4)
        for i in 0..<(w * h) {
            for c in 0..<3 {
                let v = vals[i * nc + min(c, nc - 1)]
                // RGB nach BGRA
                px[i * 4 + (2 - c)] = UInt8(max(0, min(255, (v - offset) * scale * 255)))
            }
        }
        return bgra(px, w, h)
    }

    private static func grayFromBuffer(_ pb: CVPixelBuffer, normalize: Bool) -> CIImage? {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), row = CVPixelBufferGetBytesPerRow(pb)
        let fmt = CVPixelBufferGetPixelFormatType(pb)
        var vals = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            let line = base.advanced(by: y * row)
            for x in 0..<w {
                let v: Float
                switch fmt {
                case kCVPixelFormatType_OneComponent16Half: v = Float(line.assumingMemoryBound(to: Float16.self)[x])
                case kCVPixelFormatType_OneComponent32Float: v = line.assumingMemoryBound(to: Float.self)[x]
                case kCVPixelFormatType_OneComponent16: v = Float(line.assumingMemoryBound(to: UInt16.self)[x]) / 65535
                case kCVPixelFormatType_32BGRA, kCVPixelFormatType_32ARGB: v = Float(line.assumingMemoryBound(to: UInt8.self)[x * 4 + 1]) / 255
                default: v = Float(line.assumingMemoryBound(to: UInt8.self)[x]) / 255
                }
                vals[y * w + x] = v
            }
        }
        var lo: Float = 0, hi: Float = 1
        if normalize, let mn = vals.min(), let mx = vals.max(), mx > mn { lo = mn; hi = mx }
        var px = [UInt8](repeating: 255, count: w * h * 4)
        for i in 0..<(w * h) {
            let g = UInt8(max(0, min(255, (vals[i] - lo) / (hi - lo) * 255)))
            px[i * 4] = g; px[i * 4 + 1] = g; px[i * 4 + 2] = g
        }
        return bgra(px, w, h)
    }

    /// Dicht gepackte BGRA-Bytes (Zeile 0 oben) als CIImage über einen Pixelpuffer
    private static func bgra(_ px: [UInt8], _ w: Int, _ h: Int) -> CIImage? {
        var pb: CVPixelBuffer?
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, attrs, &pb)
        guard let pb else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        if let base = CVPixelBufferGetBaseAddress(pb) {
            let row = CVPixelBufferGetBytesPerRow(pb)
            px.withUnsafeBytes { src in
                for y in 0..<h { memcpy(base.advanced(by: y * row), src.baseAddress!.advanced(by: y * w * 4), w * 4) }
            }
        }
        CVPixelBufferUnlockBaseAddress(pb, [])
        let img = CIImage(cvPixelBuffer: pb, options: [.colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
        // Puffer behalten, solange das Bild lebt: einmal fest rendern
        guard let cg = Composer.ctx.createCGImage(img, from: img.extent) else { return img }
        return CIImage(cgImage: cg)
    }
}
