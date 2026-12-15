import Foundation
import CoreImage
import UIKit

struct LUTInfo: Codable, Identifiable, Hashable {
    let id: String
    var name: String
    var category: String
    var builtIn = true

    init(id: String, name: String, category: String, builtIn: Bool = true) {
        self.id = id; self.name = name; self.category = category; self.builtIn = builtIn
    }

    /// Fehlt `builtIn` in der Datei, gilt die LUT als mitgeliefert
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        category = try c.decode(String.self, forKey: .category)
        builtIn = try c.decodeIfPresent(Bool.self, forKey: .builtIn) ?? true
    }
}

/// 3D-LUTs: 347 mitgelieferte Film-LUTs und eigene, importierte .cube- oder HaldCLUT-Dateien.
/// Intern als 33³ RGB, 8 Bit pro Kanal.
final class LUTStore: ObservableObject {
    static let shared = LUTStore()
    static let size = 33
    static let importedCategory = "Eigene"

    @Published private(set) var all: [LUTInfo] = []
    private var cache: [String: Data] = [:]
    private let lock = NSLock()
    private let userDir: URL

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        userDir = docs.appendingPathComponent("LUTs", isDirectory: true)
        try? FileManager.default.createDirectory(at: userDir, withIntermediateDirectories: true)
        reload()
    }

    var categories: [String] {
        var seen: [String] = []
        for l in all where !seen.contains(l.category) { seen.append(l.category) }
        return seen
    }

    func info(_ id: String?) -> LUTInfo? { all.first { $0.id == id } }

    private func reload() {
        var list: [LUTInfo] = []
        if let url = Bundle.main.url(forResource: "index", withExtension: "json", subdirectory: "LUTs")
            ?? Bundle.main.url(forResource: "index", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let items = try? JSONDecoder().decode([LUTInfo].self, from: data) {
            list = items
        }
        if let data = try? Data(contentsOf: userDir.appendingPathComponent("index.json")),
           let mine = try? JSONDecoder().decode([LUTInfo].self, from: data) {
            list = mine + list
        }
        all = list
    }

    private func saveUserIndex() {
        let mine = all.filter { !$0.builtIn }
        if let data = try? JSONEncoder().encode(mine) {
            try? data.write(to: userDir.appendingPathComponent("index.json"))
        }
    }

    // MARK: Anwenden

    /// Float-Würfel für Core Image
    func cube(_ id: String) -> Data? {
        lock.lock()
        if let d = cache[id] { lock.unlock(); return d }
        lock.unlock()
        guard let info = info(id) else { return nil }
        let url = info.builtIn
            ? (Bundle.main.url(forResource: id, withExtension: "lut", subdirectory: "LUTs") ?? Bundle.main.url(forResource: id, withExtension: "lut"))
            : userDir.appendingPathComponent(id + ".lut")
        guard let url, let raw = try? Data(contentsOf: url) else { return nil }
        let n = LUTStore.size
        guard raw.count == n * n * n * 3 else { return nil }
        var floats = [Float](repeating: 1, count: n * n * n * 4)
        raw.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            for i in 0..<(n * n * n) {
                floats[i * 4] = Float(b[i * 3]) / 255
                floats[i * 4 + 1] = Float(b[i * 3 + 1]) / 255
                floats[i * 4 + 2] = Float(b[i * 3 + 2]) / 255
            }
        }
        let d = floats.withUnsafeBufferPointer { Data(buffer: $0) }
        lock.lock()
        if cache.count > 40 { cache.removeAll() }
        cache[id] = d
        lock.unlock()
        return d
    }

    func filter(_ id: String?) -> CIFilter? {
        guard let id, let data = cube(id) else { return nil }
        return CIFilter(name: "CIColorCubeWithColorSpace", parameters: [
            "inputCubeDimension": LUTStore.size,
            "inputCubeData": data,
            "inputColorSpace": CGColorSpace(name: CGColorSpace.sRGB)!
        ])
    }

    /// LUT mit Stärke anwenden
    func apply(_ id: String?, amount: Double, to image: CIImage) -> CIImage {
        guard amount > 0, let f = filter(id) else { return image }
        f.setValue(image, forKey: kCIInputImageKey)
        guard let out = f.outputImage else { return image }
        if amount >= 0.999 { return out }
        return out.applyingFilter("CIDissolveTransition", parameters: [
            kCIInputTargetImageKey: image, kCIInputTimeKey: 1 - amount
        ]).cropped(to: image.extent)
    }

    // MARK: Import

    enum ImportError: Error { case unreadable, unsupported }

    /// Importiert .cube (1D wird abgelehnt) oder eine HaldCLUT als PNG
    @discardableResult
    func importFile(_ url: URL) throws -> LUTInfo {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let ext = url.pathExtension.lowercased()
        let n = LUTStore.size
        var out = [UInt8](repeating: 0, count: n * n * n * 3)
        if ext == "cube" {
            guard let text = (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, encoding: .isoLatin1)) else { throw ImportError.unreadable }
            let (size, values, lo, hi) = try LUTStore.parseCube(text)
            LUTStore.resample(size: size, sample: { r, g, b in
                let i = (b * size * size + g * size + r) * 3
                return ((values[i] - lo[0]) / (hi[0] - lo[0]), (values[i + 1] - lo[1]) / (hi[1] - lo[1]), (values[i + 2] - lo[2]) / (hi[2] - lo[2]))
            }, into: &out)
        } else if ["png", "tif", "tiff"].contains(ext) {
            guard let img = UIImage(contentsOfFile: url.path)?.cgImage else { throw ImportError.unreadable }
            let side = img.width
            let level = Int((pow(Double(side), 1.0 / 3)).rounded())
            guard level * level * level == side, img.height == side else { throw ImportError.unsupported }
            var px = [UInt8](repeating: 0, count: side * side * 4)
            px.withUnsafeMutableBytes { buf in
                let ctx = CGContext(data: buf.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
                ctx?.draw(img, in: CGRect(x: 0, y: 0, width: side, height: side))
            }
            let m = level * level
            LUTStore.resample(size: m, sample: { r, g, b in
                let i = (b * m * m + g * m + r) * 4
                return (Double(px[i]) / 255, Double(px[i + 1]) / 255, Double(px[i + 2]) / 255)
            }, into: &out)
        } else {
            throw ImportError.unsupported
        }
        let info = LUTInfo(id: "user_" + UUID().uuidString, name: url.deletingPathExtension().lastPathComponent,
                           category: LUTStore.importedCategory, builtIn: false)
        try Data(out).write(to: userDir.appendingPathComponent(info.id + ".lut"))
        all.insert(info, at: 0)
        saveUserIndex()
        return info
    }

    /// Selbst erzeugte LUT (z. B. Stil aus einem Foto) ablegen
    @discardableResult
    func addGenerated(name: String, rgb: [UInt8]) throws -> LUTInfo {
        let info = LUTInfo(id: "user_" + UUID().uuidString, name: name, category: LUTStore.importedCategory, builtIn: false)
        try Data(rgb).write(to: userDir.appendingPathComponent(info.id + ".lut"))
        all.insert(info, at: 0)
        saveUserIndex()
        return info
    }

    func delete(_ info: LUTInfo) {
        guard !info.builtIn else { return }
        try? FileManager.default.removeItem(at: userDir.appendingPathComponent(info.id + ".lut"))
        all.removeAll { $0.id == info.id }
        saveUserIndex()
    }

    static func parseCube(_ text: String) throws -> (Int, [Double], [Double], [Double]) {
        var size = 0
        var values: [Double] = []
        var lo = [0.0, 0.0, 0.0], hi = [1.0, 1.0, 1.0]
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("TITLE") { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if line.hasPrefix("LUT_1D_SIZE") { throw ImportError.unsupported }
            if line.hasPrefix("LUT_3D_SIZE"), parts.count > 1 { size = Int(parts[1]) ?? 0; continue }
            if line.hasPrefix("DOMAIN_MIN"), parts.count > 3 { lo = parts[1...3].compactMap { Double($0) }; continue }
            if line.hasPrefix("DOMAIN_MAX"), parts.count > 3 { hi = parts[1...3].compactMap { Double($0) }; continue }
            if parts.count >= 3, let r = Double(parts[0]), let g = Double(parts[1]), let b = Double(parts[2]) {
                values.append(contentsOf: [r, g, b])
            }
        }
        guard size >= 2, values.count >= size * size * size * 3, lo.count == 3, hi.count == 3 else { throw ImportError.unreadable }
        return (size, values, lo, hi)
    }

    /// Trilineare Umrechnung auf 33³
    static func resample(size m: Int, sample: (Int, Int, Int) -> (Double, Double, Double), into out: inout [UInt8]) {
        let n = LUTStore.size
        for bi in 0..<n {
            for gi in 0..<n {
                for ri in 0..<n {
                    let fr = Double(ri) / Double(n - 1) * Double(m - 1)
                    let fg = Double(gi) / Double(n - 1) * Double(m - 1)
                    let fb = Double(bi) / Double(n - 1) * Double(m - 1)
                    let r0 = Int(fr), g0 = Int(fg), b0 = Int(fb)
                    let r1 = min(r0 + 1, m - 1), g1 = min(g0 + 1, m - 1), b1 = min(b0 + 1, m - 1)
                    let dr = fr - Double(r0), dg = fg - Double(g0), db = fb - Double(b0)
                    var acc = (0.0, 0.0, 0.0)
                    for (bb, wb) in [(b0, 1 - db), (b1, db)] where wb > 0 {
                        for (gg, wg) in [(g0, 1 - dg), (g1, dg)] where wg > 0 {
                            for (rr, wr) in [(r0, 1 - dr), (r1, dr)] where wr > 0 {
                                let v = sample(rr, gg, bb)
                                let w = wb * wg * wr
                                acc.0 += v.0 * w; acc.1 += v.1 * w; acc.2 += v.2 * w
                            }
                        }
                    }
                    let i = (bi * n * n + gi * n + ri) * 3
                    out[i] = UInt8(max(0, min(255, (acc.0 * 255).rounded())))
                    out[i + 1] = UInt8(max(0, min(255, (acc.1 * 255).rounded())))
                    out[i + 2] = UInt8(max(0, min(255, (acc.2 * 255).rounded())))
                }
            }
        }
    }
}
