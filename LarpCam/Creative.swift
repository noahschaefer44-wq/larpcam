import AVFoundation
import CoreImage
import UIKit

/// Vorher/Nachher als kurzes Hochformat-Video: Original, Wischblende, Ergebnis
enum BeforeAfter {
    static func make(before: CGImage, after: CGImage) async -> URL? {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async { cont.resume(returning: render(before: before, after: after)) }
        }
    }

    private static func render(before: CGImage, after: CGImage) -> URL? {
        let W = 1080, H = 1920, fps: Int32 = 30, total = 120
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("LarpCam-vorher-nachher-\(Int(Date().timeIntervalSince1970)).mp4")
        try? FileManager.default.removeItem(at: url)
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return nil }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: W, AVVideoHeightKey: H,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 10_000_000]
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: W, kCVPixelBufferHeightKey as String: H
        ])
        guard writer.canAdd(input) else { return nil }
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        let size = CGSize(width: W, height: H)
        let b = fit(CIImage(cgImage: before), size)
        let a = fit(CIImage(cgImage: after), size)
        let bg = CIImage(color: CIColor(red: 0.07, green: 0.07, blue: 0.075)).cropped(to: CGRect(origin: .zero, size: size))
        let labelB = label("Vorher"), labelA = label("Nachher")
        let ctx = Composer.ctx

        for i in 0..<total {
            while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.005) }
            guard let pool = adaptor.pixelBufferPool else { break }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
            guard let pb else { break }
            // 0–1 s Vorher, 1–3 s Wischblende, 3–4 s Nachher
            let t = Double(i) / Double(fps)
            let p = min(1, max(0, (t - 1) / 2))
            let eased = p * p * (3 - 2 * p)
            let x = CGFloat(eased) * size.width
            let afterPart = a.cropped(to: CGRect(x: 0, y: 0, width: x, height: size.height))
            var frame = afterPart.composited(over: b.composited(over: bg))
            if p > 0 && p < 1 {
                let line = CIImage(color: CIColor(red: 1, green: 0.84, blue: 0.04)).cropped(to: CGRect(x: x - 3, y: 0, width: 6, height: size.height))
                frame = line.composited(over: frame)
            }
            let lab = (p < 0.5 ? labelB : labelA).transformed(by: CGAffineTransform(translationX: 60, y: size.height - 160))
            frame = lab.composited(over: frame)
            ctx.render(frame, to: pb, bounds: CGRect(origin: .zero, size: size), colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: fps))
        }
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        return writer.status == .completed ? url : nil
    }

    private static func fit(_ img: CIImage, _ size: CGSize) -> CIImage {
        let e = img.extent
        let k = min(size.width / e.width, size.height / e.height)
        let s = img.transformed(by: CGAffineTransform(scaleX: k, y: k))
        return s.transformed(by: CGAffineTransform(translationX: (size.width - s.extent.width) / 2 - s.extent.minX,
                                                   y: (size.height - s.extent.height) / 2 - s.extent.minY))
    }

    private static func label(_ text: String) -> CIImage {
        let r = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 80))
        let img = r.image { _ in
            let s = NSAttributedString(string: text, attributes: [
                .font: UIFont.systemFont(ofSize: 56, weight: .semibold), .foregroundColor: UIColor.white
            ])
            s.draw(at: .zero)
        }
        return img.cgImage.map { CIImage(cgImage: $0) } ?? CIImage.empty()
    }
}

/// Stil-Klau: Farbstimmung eines Referenzfotos als LUT (Farbtransfer nach Reinhard im Lab-Raum)
enum StyleTransfer {
    struct Stats { var mean: [Double]; var std: [Double] }

    static func stats(_ img: CGImage) -> Stats {
        let side = 128
        var px = [UInt8](repeating: 0, count: side * side * 4)
        px.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            ctx?.draw(img, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        var sum = [0.0, 0.0, 0.0], sq = [0.0, 0.0, 0.0]
        let n = Double(side * side)
        for i in 0..<(side * side) {
            let lab = toLab(Double(px[i * 4]) / 255, Double(px[i * 4 + 1]) / 255, Double(px[i * 4 + 2]) / 255)
            for c in 0..<3 { sum[c] += lab[c]; sq[c] += lab[c] * lab[c] }
        }
        let mean = sum.map { $0 / n }
        let std = (0..<3).map { sqrt(max(1e-6, sq[$0] / n - mean[$0] * mean[$0])) }
        return Stats(mean: mean, std: std)
    }

    /// Typische Werte natürlicher Fotos als neutraler Ausgangspunkt
    static let neutral = Stats(mean: [55, 1, 6], std: [24, 10, 14])

    /// Erzeugt eine 33er LUT und legt sie unter „Eigene“ ab
    static func makeLUT(from ref: CGImage, name: String, strength: Double = 0.75) throws -> LUTInfo {
        let r = stats(ref), s = neutral
        let n = LUTStore.size
        var out = [UInt8](repeating: 0, count: n * n * n * 3)
        LUTStore.resample(size: n, sample: { ri, gi, bi in
            let R = Double(ri) / Double(n - 1), G = Double(gi) / Double(n - 1), B = Double(bi) / Double(n - 1)
            let lab = toLab(R, G, B)
            var t = [0.0, 0.0, 0.0]
            for c in 0..<3 {
                // Helligkeit nur sanft angleichen, damit Bilder nicht kippen
                let k = c == 0 ? 0.5 : 1.0
                let scale = 1 + (r.std[c] / s.std[c] - 1) * k
                let moved = (lab[c] - s.mean[c]) * scale + s.mean[c] + (r.mean[c] - s.mean[c]) * k
                t[c] = lab[c] + (moved - lab[c]) * strength
            }
            let rgb = fromLab(t[0], t[1], t[2])
            return (rgb.0, rgb.1, rgb.2)
        }, into: &out)
        return try LUTStore.shared.addGenerated(name: name, rgb: out)
    }

    // sRGB <-> CIELab (D65)
    static func toLab(_ r: Double, _ g: Double, _ b: Double) -> [Double] {
        func lin(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let R = lin(r), G = lin(g), B = lin(b)
        let x = (0.4124 * R + 0.3576 * G + 0.1805 * B) / 0.95047
        let y = 0.2126 * R + 0.7152 * G + 0.0722 * B
        let z = (0.0193 * R + 0.1192 * G + 0.9505 * B) / 1.08883
        func f(_ t: Double) -> Double { t > 0.008856 ? cbrt(t) : 7.787 * t + 16.0 / 116 }
        let fx = f(x), fy = f(y), fz = f(z)
        return [116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz)]
    }

    static func fromLab(_ L: Double, _ a: Double, _ b: Double) -> (Double, Double, Double) {
        let fy = (L + 16) / 116, fx = fy + a / 500, fz = fy - b / 200
        func fi(_ t: Double) -> Double { let t3 = t * t * t; return t3 > 0.008856 ? t3 : (t - 16.0 / 116) / 7.787 }
        let x = fi(fx) * 0.95047, y = fi(fy), z = fi(fz) * 1.08883
        let R = 3.2406 * x - 1.5372 * y - 0.4986 * z
        let G = -0.9689 * x + 1.8758 * y + 0.0415 * z
        let B = 0.0557 * x - 0.2040 * y + 1.0570 * z
        func gam(_ c: Double) -> Double {
            let v = max(0, min(1, c))
            return v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055
        }
        return (gam(R), gam(G), gam(B))
    }
}

/// Dateinamen nach eigenem Muster: {datum} {zeit} {nr} {modus}
enum FileNamer {
    static func next(mode: String?) -> String {
        let d = UserDefaults.standard
        let nr = d.integer(forKey: "fileCounter") + 1
        d.set(nr, forKey: "fileCounter")
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd"
        let date = f.string(from: Date())
        f.dateFormat = "HHmmss"
        let time = f.string(from: Date())
        var name = AppSettings.shared.filePattern
        if name.trimmingCharacters(in: .whitespaces).isEmpty { name = "LarpCam_{datum}_{nr}" }
        name = name.replacingOccurrences(of: "{datum}", with: date)
            .replacingOccurrences(of: "{zeit}", with: time)
            .replacingOccurrences(of: "{nr}", with: String(format: "%04d", nr))
            .replacingOccurrences(of: "{modus}", with: mode ?? "Foto")
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-. "))
        return String(name.unicodeScalars.filter { allowed.contains($0) })
    }
}
