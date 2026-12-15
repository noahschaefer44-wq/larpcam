import CoreVideo
import CoreImage
import CoreGraphics

struct ExposureAdvice: Equatable {
    var mean: Float = 0.45
    var highlights: Float = 0     // Anteil ausgebrannter Pixel
    var shadows: Float = 0        // Anteil abgesoffener Pixel
    var backlit = false
    var flash = false
    var ev: Float = 0             // empfohlene Korrektur in Drittelstufen
    var hist: [Float] = []        // 64 Stufen

    var evLabel: String? {
        guard abs(ev) >= 0.3 else { return nil }
        return (ev > 0 ? "+" : "−") + Fmt.one(Double(abs(ev))) + " EV"
    }

    var reason: String? {
        if backlit { return "Gegenlicht" }
        if highlights > 0.02 { return "Lichter brennen aus" }
        if shadows > 0.1 { return "Schatten saufen ab" }
        if mean < 0.12 { return "Zu dunkel" }
        return nil
    }
}

/// Belichtungsanalyse direkt auf dem Luma-Kanal (Y-Ebene) des Kamerabildes
enum ExposureMeter {
    static func measure(_ pb: CVPixelBuffer, subject: CGRect?) -> ExposureAdvice {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard CVPixelBufferIsPlanar(pb), let base = CVPixelBufferGetBaseAddressOfPlane(pb, 0) else { return ExposureAdvice() }
        let w = CVPixelBufferGetWidthOfPlane(pb, 0), h = CVPixelBufferGetHeightOfPlane(pb, 0)
        let rb = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        let p = base.assumingMemoryBound(to: UInt8.self)

        var hist = [Int](repeating: 0, count: 256)
        var n = 0, sum = 0, sSum = 0, sN = 0
        let step = max(2, min(w, h) / 160)
        let sx0 = Int((subject?.minX ?? 2) * CGFloat(w)), sx1 = Int((subject?.maxX ?? -1) * CGFloat(w))
        let sy0 = Int((subject?.minY ?? 2) * CGFloat(h)), sy1 = Int((subject?.maxY ?? -1) * CGFloat(h))
        var y = 0
        while y < h {
            let row = p + y * rb
            var x = 0
            while x < w {
                let v = Int(row[x])
                hist[v] += 1; sum += v; n += 1
                if x >= sx0 && x <= sx1 && y >= sy0 && y <= sy1 { sSum += v; sN += 1 }
                x += step
            }
            y += step
        }
        let subjectMean: Float? = sN > 20 ? Float(sSum) / Float(sN) / 255 : nil
        return evaluate(hist: hist, n: n, sum: sum, subjectMean: subjectMean)
    }

    /// Dasselbe für ein fertiges Foto
    static func measure(_ image: CIImage) -> ExposureAdvice {
        let n = 96
        let e = image.extent
        guard e.width > 0 else { return ExposureAdvice() }
        let small = Composer.origin(image).transformed(by: CGAffineTransform(scaleX: CGFloat(n) / e.width, y: CGFloat(n) / e.height))
        var px = [UInt8](repeating: 0, count: n * n * 4)
        Composer.ctx.render(small, toBitmap: &px, rowBytes: n * 4, bounds: CGRect(x: 0, y: 0, width: n, height: n), format: .RGBA8, colorSpace: nil)
        var hist = [Int](repeating: 0, count: 256)
        var sum = 0
        for i in 0..<(n * n) {
            let l = Int(0.299 * Float(px[i * 4]) + 0.587 * Float(px[i * 4 + 1]) + 0.114 * Float(px[i * 4 + 2]))
            hist[min(255, l)] += 1; sum += l
        }
        return evaluate(hist: hist, n: n * n, sum: sum, subjectMean: nil)
    }

    static func evaluate(hist: [Int], n: Int, sum: Int, subjectMean: Float?) -> ExposureAdvice {
        guard n > 0 else { return ExposureAdvice() }
        var a = ExposureAdvice()
        a.mean = Float(sum) / Float(n) / 255
        a.highlights = Float(hist[250...].reduce(0, +)) / Float(n)
        a.shadows = Float(hist[...6].reduce(0, +)) / Float(n)

        var ev: Float = 0
        if a.highlights > 0.02 {
            ev = -min(1.3, 0.3 + a.highlights * 8)
        } else if a.shadows > 0.1 && a.highlights < 0.005 {
            ev = min(1.3, 0.3 + a.shadows * 2)
        } else {
            let k = log2(0.45 / max(0.03, a.mean)) * 0.5
            ev = abs(k) > 0.15 ? max(-0.7, min(0.7, k)) : 0
        }
        if let s = subjectMean, s < a.mean * 0.55, a.highlights > 0.005 {
            a.backlit = true
            a.flash = true
            ev = max(ev, 0.7)
        }
        if a.mean < 0.1 { a.flash = true }
        a.ev = (ev * 3).rounded() / 3
        a.hist = (0..<64).map { i in Float(hist[(i * 4)..<(i * 4 + 4)].reduce(0, +)) / Float(n) }
        return a
    }
}
