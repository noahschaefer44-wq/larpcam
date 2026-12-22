import AVFoundation
import Foundation
import CoreImage
import UIKit
import ImageIO

struct LibraryItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var created = Date()
    var raw = false
    var ext = "heic"
    var params = EditParams()
    var analyzed = false
    var burstOf: Int?
    var mode: String?
    var note: String?
    var score: Float?
    /// Einwegkamera: erst ab diesem Zeitpunkt sichtbar
    var developAt: Date?

    var developing: Bool { (developAt ?? .distantPast) > Date() }
    /// Videoclip statt Foto
    var video: Bool?
    var duration: Double?
    var isVideo: Bool { video == true }
}

/// Eigene Bibliothek: Original (HEIC oder ProRAW), Bearbeitung als JSON und Vorschaubild.
/// Jede Bearbeitung lässt sich später vom Original aus ändern.
final class LibraryStore: ObservableObject {
    static let shared = LibraryStore()

    @Published private(set) var items: [LibraryItem] = []
    @Published private(set) var thumbs: [UUID: UIImage] = [:]

    private let root: URL
    private let thumbQ = DispatchQueue(label: "larpcam.thumbs", qos: .utility)

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        root = docs.appendingPathComponent("Bibliothek", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        load()
    }

    private static func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    /// Liest auch ältere Bearbeitungen: fehlende Felder bekommen ihren Standardwert
    static func decode(_ data: Data) -> LibraryItem? {
        if let item = try? JSONDecoder().decode(LibraryItem.self, from: data) { return item }
        guard var json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let defData = try? JSONEncoder().encode(EditParams()),
              var defaults = (try? JSONSerialization.jsonObject(with: defData)) as? [String: Any] else { return nil }
        if let old = json["params"] as? [String: Any] {
            for (k, v) in old { defaults[k] = v }
        }
        json["params"] = defaults
        guard let merged = try? JSONSerialization.data(withJSONObject: json) else { return nil }
        return try? JSONDecoder().decode(LibraryItem.self, from: merged)
    }

    /// Belegter Speicher aller Fotos und Videos in Bytes
    func storageBytes() -> Int64 {
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var sum: Int64 = 0
        for case let u as URL in e {
            sum += Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return sum
    }

    func dir(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }

    /// Im Hintergrund, damit die Kamera auch mit hunderten Fotos sofort da ist
    func load() {
        let root = self.root
        DispatchQueue.global(qos: .userInitiated).async {
            let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            var list: [LibraryItem] = []
            for d in dirs {
                guard let data = try? Data(contentsOf: d.appendingPathComponent("item.json")),
                      let item = LibraryStore.decode(data) else { continue }
                list.append(item)
            }
            let found = list.sorted { $0.created > $1.created }
            DispatchQueue.main.async {
                // inzwischen aufgenommene oder gelöschte Fotos nicht überschreiben
                let have = Set(self.items.map(\.id))
                let fresh = found.filter { !have.contains($0.id) && FileManager.default.fileExists(atPath: self.dir($0.id).path) }
                self.items = (self.items + fresh).sorted { $0.created > $1.created }
            }
            // Vorschaubilder in Portionen, die neuesten zuerst
            var batch: [UUID: UIImage] = [:]
            func flush() {
                let b = batch
                batch = [:]
                DispatchQueue.main.async { self.thumbs.merge(b) { now, _ in now } }
            }
            for item in found {
                let path = root.appendingPathComponent(item.id.uuidString).appendingPathComponent("thumb.jpg").path
                if let img = UIImage(contentsOfFile: path) { batch[item.id] = img.preparingForDisplay() ?? img }
                if batch.count >= 40 { flush() }
            }
            flush()
        }
    }

    /// Legt ein neues Foto an. `processed` ist das HEIC zu einem RAW, falls vorhanden.
    /// Darf (und soll) im Hintergrund laufen: ein ProRAW mit 75 MB zu schreiben hält sonst die Oberfläche an.
    @discardableResult
    func add(original: Data, raw: Bool, processed: Data?, params: EditParams, ext: String? = nil,
             note: String? = nil, mode: String? = nil, burstOf: Int? = nil, developAt: Date? = nil) -> LibraryItem {
        var item = LibraryItem()
        item.raw = raw
        item.ext = ext ?? (raw ? "dng" : "heic")
        item.params = params
        let d = dir(item.id)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try? original.write(to: d.appendingPathComponent("original." + item.ext), options: .atomic)
        if let processed { try? processed.write(to: d.appendingPathComponent("processed.heic"), options: .atomic) }
        item.note = note
        item.mode = mode
        item.burstOf = burstOf
        if let developAt { item.developAt = developAt; item.analyzed = true }
        save(item)
        let done = item
        LibraryStore.onMain { self.items.insert(done, at: 0) }
        if let src = source(item) { updateThumb(item, image: src) }
        return item
    }

    /// Kopie mit anderer Bearbeitung; das Original bleibt, wie es ist
    func duplicate(_ item: LibraryItem, params: EditParams, mode: String) -> LibraryItem? {
        var copy = item
        copy.id = UUID()
        copy.created = Date()
        copy.params = params
        copy.mode = mode
        copy.analyzed = true
        copy.score = nil
        guard (try? FileManager.default.copyItem(at: dir(item.id), to: dir(copy.id))) != nil else { return nil }
        save(copy)
        let done = copy
        LibraryStore.onMain { self.items.insert(done, at: 0) }
        return copy
    }

    /// Entwickelt ein Foto ohne Editor, für „In der Kamera bleiben“
    func develop(_ item: LibraryItem) async {
        guard let src = source(item) else { return }
        let proxy = Composer.baked(Composer.downscaled(Composer.origin(src), maxSide: 1200))
        let (p, _) = await AutoEdit.analyze(proxy, item.params)
        let geo = Develop.geometry(proxy, p)
        let out = Develop.tone(geo, p, auto: p.auto ? geo.autoAdjustmentFilters(options: [.redEye: false]) : [])
        let cg = Composer.ctx.createCGImage(out, from: out.extent)
        await MainActor.run {
            guard var now = self.items.first(where: { $0.id == item.id }), !now.analyzed else { return }
            now.params = p
            now.analyzed = true
            self.update(now, thumb: cg)
        }
    }

    func save(_ item: LibraryItem) {
        guard let data = try? JSONEncoder().encode(item) else { return }
        // atomar: wird die App mittendrin beendet, bleibt die alte Datei heil
        try? data.write(to: dir(item.id).appendingPathComponent("item.json"), options: .atomic)
        LibraryStore.onMain { if let i = self.items.firstIndex(where: { $0.id == item.id }) { self.items[i] = item } }
    }

    func update(_ item: LibraryItem, thumb: CGImage?) {
        save(item)
        if let thumb { setThumb(item.id, UIImage(cgImage: thumb)) }
    }

    func delete(_ item: LibraryItem) {
        try? FileManager.default.removeItem(at: dir(item.id))
        items.removeAll { $0.id == item.id }
        thumbs[item.id] = nil
    }

    /// Das Original als CIImage. ProRAW wird über CIRAWFilter entwickelt.
    func source(_ item: LibraryItem) -> CIImage? {
        let url = dir(item.id).appendingPathComponent("original." + item.ext)
        if item.raw, let f = CIRAWFilter(imageURL: url), let out = f.outputImage { return out }
        if item.raw, let img = CIImage(contentsOf: dir(item.id).appendingPathComponent("processed.heic"), options: [.applyOrientationProperty: true]) {
            return img
        }
        return CIImage(contentsOf: url, options: [.applyOrientationProperty: true])
    }

    /// EXIF-Daten für den Daten-Rahmen
    func properties(_ item: LibraryItem) -> [String: Any] {
        let raw = dir(item.id).appendingPathComponent("original." + item.ext)
        let heic = dir(item.id).appendingPathComponent("processed.heic")
        let url = item.raw && FileManager.default.fileExists(atPath: heic.path) ? heic : raw
        return CIImage(contentsOf: url)?.properties ?? [:]
    }

    /// Fertiges Bild als JPEG mit den Aufnahmedaten des Originals (Kamera, Zeit, Belichtung, Ort)
    func encode(_ cg: CGImage, for item: LibraryItem, quality: Double = 0.95) -> Data? {
        let src = properties(item)
        var meta: [String: Any] = [kCGImageDestinationLossyCompressionQuality as String: quality,
                                   kCGImagePropertyOrientation as String: 1]
        if var exif = src[kCGImagePropertyExifDictionary as String] as? [String: Any] {
            exif[kCGImagePropertyExifPixelXDimension as String] = cg.width
            exif[kCGImagePropertyExifPixelYDimension as String] = cg.height
            exif["MakerNote"] = nil
            meta[kCGImagePropertyExifDictionary as String] = exif
        }
        var tiff = src[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
        tiff[kCGImagePropertyTIFFOrientation as String] = 1
        tiff[kCGImagePropertyTIFFSoftware as String] = "LarpCam"
        meta[kCGImagePropertyTIFFDictionary as String] = tiff
        for k in [kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary] {
            if let d = src[k as String] { meta[k as String] = d }
        }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, cg, meta as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    /// Fertigen Clip in die Bibliothek verschieben, Vorschaubild aus dem ersten Drittel
    @discardableResult
    func addVideo(_ url: URL, mode: String, duration: Double) -> LibraryItem {
        var item = LibraryItem()
        item.video = true
        item.ext = url.pathExtension.isEmpty ? "mov" : url.pathExtension
        item.mode = mode
        item.duration = duration
        item.analyzed = true
        let d = dir(item.id)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try? FileManager.default.moveItem(at: url, to: videoURL(item))
        save(item)
        items.insert(item, at: 0)
        let asset = AVURLAsset(url: videoURL(item))
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 600, height: 600)
        gen.generateCGImageAsynchronously(for: CMTime(seconds: min(1, duration / 3), preferredTimescale: 600)) { cg, _, _ in
            guard let cg else { return }
            self.setThumb(item.id, UIImage(cgImage: cg))
        }
        return item
    }

    func videoURL(_ item: LibraryItem) -> URL { dir(item.id).appendingPathComponent("clip." + item.ext) }

    private func updateThumb(_ item: LibraryItem, image: CIImage) {
        let p = item.params
        DispatchQueue.global(qos: .utility).async {
            let small = Composer.downscaled(Composer.origin(image), maxSide: 600)
            let out = Develop.geometry(small, p)
            guard let cg = Composer.ctx.createCGImage(out, from: out.extent) else { return }
            self.setThumb(item.id, UIImage(cgImage: cg))
        }
    }

    private func setThumb(_ id: UUID, _ img: UIImage) {
        thumbQ.async {
            let small = img.preparingThumbnail(of: CGSize(width: 400, height: 400 * img.size.height / max(1, img.size.width))) ?? img
            DispatchQueue.main.async { self.thumbs[id] = small }
            if let data = small.jpegData(compressionQuality: 0.8) {
                try? data.write(to: self.dir(id).appendingPathComponent("thumb.jpg"), options: .atomic)
            }
        }
    }
}

extension ShotInfo {
    init(properties: [String: Any], date: Date) {
        self.init()
        self.date = date
        let exif = properties["{Exif}"] as? [String: Any] ?? [:]
        let tiff = properties["{TIFF}"] as? [String: Any] ?? [:]
        if let model = tiff["Model"] as? String { device = model }
        if let f = exif["FocalLenIn35mmFilm"] as? Int { focal = "\(f) mm" }
        if let a = exif["FNumber"] as? Double { aperture = "f/" + Fmt.one(a) }
        if let t = exif["ExposureTime"] as? Double {
            shutter = t >= 0.5 ? Fmt.one(t) + " s" : "1/\(Int((1 / t).rounded())) s"
        }
        if let iso = (exif["ISOSpeedRatings"] as? [Int])?.first { self.iso = "ISO \(iso)" }
    }
}
