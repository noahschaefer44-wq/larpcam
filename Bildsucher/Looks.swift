import CoreImage

/// Film-Looks als 3D-LUTs (25³), im Sucher per Metal und im Foto gleich angewendet
enum Look: String, CaseIterable, Identifiable {
    case natural = "Natur"
    case warm = "Warmer Film"
    case cool = "Klar und kühl"
    case silver = "Silber"

    var id: String { rawValue }

    private static var cache: [Look: Data] = [:]
    private static let lock = NSLock()
    static let size = 25

    func filter() -> CIFilter? {
        guard self != .natural else { return nil }
        return CIFilter(name: "CIColorCubeWithColorSpace", parameters: [
            "inputCubeDimension": Look.size,
            "inputCubeData": cube(),
            "inputColorSpace": CGColorSpace(name: CGColorSpace.sRGB)!
        ])
    }

    func apply(_ image: CIImage) -> CIImage {
        guard let f = filter() else { return image }
        f.setValue(image, forKey: kCIInputImageKey)
        return f.outputImage ?? image
    }

    private func cube() -> Data {
        Look.lock.lock()
        defer { Look.lock.unlock() }
        if let d = Look.cache[self] { return d }
        let n = Look.size
        var data = [Float](repeating: 0, count: n * n * n * 4)
        for b in 0..<n {
            for g in 0..<n {
                for r in 0..<n {
                    let i = (b * n * n + g * n + r) * 4
                    let o = map(Float(r) / Float(n - 1), Float(g) / Float(n - 1), Float(b) / Float(n - 1))
                    data[i] = o.0; data[i + 1] = o.1; data[i + 2] = o.2; data[i + 3] = 1
                }
            }
        }
        let d = data.withUnsafeBufferPointer { Data(buffer: $0) }
        Look.cache[self] = d
        return d
    }

    private func map(_ r: Float, _ g: Float, _ b: Float) -> (Float, Float, Float) {
        func c(_ v: Float) -> Float { max(0, min(1, v)) }
        func s(_ x: Float, _ amt: Float) -> Float { x + (x * x * (3 - 2 * x) - x) * amt }
        let l = 0.299 * r + 0.587 * g + 0.114 * b
        switch self {
        case .natural:
            return (r, g, b)
        case .warm:
            let sat: Float = 0.88
            let rr = l + (r - l) * sat, gg = l + (g - l) * sat, bb = l + (b - l) * sat
            return (c(0.035 + 0.93 * s(rr, 0.35) * 1.04 + 0.01),
                    c(0.03 + 0.93 * s(gg, 0.35)),
                    c(0.045 + 0.9 * s(bb, 0.35) * 0.93))
        case .cool:
            return (c(s(r, 0.5) * 0.96), c(s(g, 0.5)), c(s(b, 0.5) * 1.04 + 0.01))
        case .silver:
            let v = c(s(l, 0.7) * 1.02 - 0.01)
            return (v, v, c(v * 0.985))
        }
    }
}
