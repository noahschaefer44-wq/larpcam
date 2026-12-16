import AVFoundation
import CoreImage
import Vision
import UIKit
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Auto-Edit: beste Stellen aus Clips finden und im Takt schneiden
enum ClipEditor {
    struct Moment { let url: URL; let time: Double; let score: Double }
    struct Segment { let url: URL; let start: Double; let length: Double }

    enum Tempo: String, CaseIterable, Identifiable {
        case calm = "Ruhig", medium = "Mittel", fast = "Schnell"
        var id: String { rawValue }
        var beatsPerCut: Int { self == .calm ? 4 : self == .medium ? 2 : 1 }
    }

    // MARK: Bewerten

    /// Alle halbe Sekunde: Bildwertung, Gesichter, Bewegung
    static func moments(_ url: URL) async -> [Moment] {
        let asset = AVURLAsset(url: url)
        guard let dur = try? await asset.load(.duration).seconds, dur > 0.3 else { return [] }
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 360, height: 360)
        gen.requestedTimeToleranceBefore = CMTime(seconds: 0.1, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = CMTime(seconds: 0.1, preferredTimescale: 600)
        var out: [Moment] = []
        var previous: CIImage?
        var t = 0.2
        while t < dur - 0.1 {
            guard let cg = try? await gen.image(at: CMTime(seconds: t, preferredTimescale: 600)).image else { t += 0.5; continue }
            let img = CIImage(cgImage: cg)
            var score = Double(await Aesthetics.evaluate(cg)?.score ?? 0)
            let faces = VNDetectFaceRectanglesRequest()
            try? VNImageRequestHandler(cgImage: cg).perform([faces])
            if let f = faces.results, !f.isEmpty { score += 0.35 + 0.1 * Double(min(f.count, 3)) }
            if let p = previous {
                // Bewegung: mittlere Differenz zum letzten Bild
                let diff = img.applyingFilter("CIDifferenceBlendMode", parameters: [kCIInputBackgroundImageKey: p])
                let m = Double(Merge.meanLuma(diff))
                score += min(0.6, m * 4)
            }
            previous = img
            out.append(Moment(url: url, time: t, score: score))
            t += 0.5
        }
        return out
    }

    /// Wählt Abschnitte nach Wertung, behält die Reihenfolge der Aufnahme
    static func pick(_ moments: [[Moment]], cuts: [Double]) -> [Segment] {
        guard !cuts.isEmpty else { return [] }
        let perClip = max(1, Int(ceil(Double(cuts.count) / Double(max(1, moments.count)))) + 1)
        var used: [URL: [ClosedRange<Double>]] = [:]
        var count: [URL: Int] = [:]
        var chosen: [Moment] = []
        let ranked = moments.flatMap { $0 }.sorted { $0.score > $1.score }
        let maxLen = cuts.max() ?? 1
        for m in ranked where chosen.count < cuts.count {
            let r = (m.time - maxLen / 2)...(m.time + maxLen / 2)
            if count[m.url, default: 0] >= perClip { continue }
            if used[m.url, default: []].contains(where: { $0.overlaps(r) }) { continue }
            used[m.url, default: []].append(r)
            count[m.url, default: 0] += 1
            chosen.append(m)
        }
        let order = moments.compactMap { $0.first?.url }
        chosen.sort { a, b in
            let ia = order.firstIndex(of: a.url) ?? 0, ib = order.firstIndex(of: b.url) ?? 0
            return ia == ib ? a.time < b.time : ia < ib
        }
        return zip(chosen, cuts).map { m, len in Segment(url: m.url, start: max(0, m.time - len / 2), length: len) }
    }

    // MARK: Takt

    /// Schätzt Tempo und ersten Schlag eines Songs aus der Lautstärke-Hüllkurve
    static func beats(_ url: URL) async -> (period: Double, offset: Double)? {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
              let reader = try? AVAssetReader(asset: asset) else { return nil }
        let rate = 11_025.0
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false, AVNumberOfChannelsKey: 1, AVSampleRateKey: rate
        ])
        reader.add(out)
        reader.startReading()
        let hop = Int(rate / 100)      // 100 Werte pro Sekunde
        var env: [Float] = []
        var acc: Float = 0, n = 0
        while let sb = out.copyNextSampleBuffer(), env.count < 100 * 90 {
            guard let block = CMSampleBufferGetDataBuffer(sb) else { continue }
            var len = 0
            var ptr: UnsafeMutablePointer<CChar>?
            CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &len, dataPointerOut: &ptr)
            guard let ptr else { continue }
            let samples = UnsafeRawPointer(ptr).bindMemory(to: Int16.self, capacity: len / 2)
            for i in 0..<(len / 2) {
                let v = Float(samples[i]) / 32768
                acc += v * v
                n += 1
                if n == hop { env.append(sqrt(acc / Float(hop))); acc = 0; n = 0 }
            }
        }
        guard env.count > 400 else { return nil }
        // Anstiege der Lautstärke = Schläge
        var onset = [Float](repeating: 0, count: env.count)
        for i in 1..<env.count { onset[i] = max(0, env[i] - env[i - 1]) }
        var best = 50, bestV: Float = -1
        for lag in 30...100 {   // 60 bis 200 Schläge pro Minute
            var s: Float = 0
            for i in lag..<onset.count { s += onset[i] * onset[i - lag] }
            // leichte Vorliebe für 90 bis 130 BPM
            let bpm = 6000.0 / Float(lag)
            let w: Float = bpm > 85 && bpm < 135 ? 1.15 : 1
            if s * w > bestV { bestV = s * w; best = lag }
        }
        var bestPhase = 0, phaseV: Float = -1
        for ph in 0..<best {
            var s: Float = 0
            var i = ph
            while i < onset.count { s += onset[i]; i += best }
            if s > phaseV { phaseV = s; bestPhase = ph }
        }
        return (Double(best) / 100, Double(bestPhase) / 100)
    }

    /// Schnittlängen für die Ziel-Länge
    static func cuts(total: Double, period: Double, offset: Double, beatsPerCut: Int) -> [Double] {
        let len = period * Double(beatsPerCut)
        var out: [Double] = []
        var used = 0.0
        if offset > 0.15 { out.append(offset); used = offset }
        while used + len <= total + 0.01 { out.append(len); used += len }
        return out
    }

    // MARK: Zusammensetzen

    /// Hochformat 1080 × 1920, Musik ersetzt den Originalton
    static func compose(_ segments: [Segment], music: URL?, musicStart: Double = 0) async -> URL? {
        guard !segments.isEmpty else { return nil }
        let comp = AVMutableComposition()
        guard let vTrack = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
        let aTrack = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        let render = CGSize(width: 1080, height: 1920)
        var instructions: [AVMutableVideoCompositionInstruction] = []
        var cursor = CMTime.zero
        for seg in segments {
            let asset = AVURLAsset(url: seg.url)
            guard let src = try? await asset.loadTracks(withMediaType: .video).first,
                  let dur = try? await asset.load(.duration) else { continue }
            let start = CMTime(seconds: min(seg.start, max(0, dur.seconds - seg.length)), preferredTimescale: 600)
            let length = CMTime(seconds: min(seg.length, dur.seconds), preferredTimescale: 600)
            let range = CMTimeRange(start: start, duration: length)
            do { try vTrack.insertTimeRange(range, of: src, at: cursor) } catch { continue }
            if music == nil, let a = try? await asset.loadTracks(withMediaType: .audio).first {
                try? aTrack?.insertTimeRange(range, of: a, at: cursor)
            }
            // Jede Aufnahme auf 1080 × 1920 skalieren
            let natural = (try? await src.load(.naturalSize)) ?? render
            let transform = (try? await src.load(.preferredTransform)) ?? .identity
            let rect = CGRect(origin: .zero, size: natural).applying(transform)
            let k = max(render.width / abs(rect.width), render.height / abs(rect.height))
            var t = transform.concatenating(CGAffineTransform(scaleX: k, y: k))
            let placed = CGRect(origin: .zero, size: natural).applying(t)
            t = t.concatenating(CGAffineTransform(translationX: -placed.minX + (render.width - placed.width) / 2,
                                                  y: -placed.minY + (render.height - placed.height) / 2))
            let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: vTrack)
            layer.setTransform(t, at: cursor)
            let ins = AVMutableVideoCompositionInstruction()
            ins.timeRange = CMTimeRange(start: cursor, duration: length)
            ins.layerInstructions = [layer]
            instructions.append(ins)
            cursor = cursor + length
        }
        guard cursor > .zero else { return nil }
        if let music {
            let m = AVURLAsset(url: music)
            if let a = try? await m.loadTracks(withMediaType: .audio).first, let md = try? await m.load(.duration) {
                let s = CMTime(seconds: min(musicStart, max(0, md.seconds - 1)), preferredTimescale: 600)
                let len = CMTimeMinimum(cursor, md - s)
                try? aTrack?.insertTimeRange(CMTimeRange(start: s, duration: len), of: a, at: .zero)
            }
        }
        // leere Tonspur lässt den Export scheitern
        if let a = aTrack, a.segments.isEmpty { comp.removeTrack(a) }
        let vc = AVMutableVideoComposition()
        vc.renderSize = render
        vc.frameDuration = CMTime(value: 1, timescale: 30)
        vc.instructions = instructions
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("LarpCam-Edit-\(UUID().uuidString).mov")
        guard let export = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetHEVCHighestQuality) else { return nil }
        export.videoComposition = vc
        do {
            try await export.export(to: url, as: .mov)
            return url
        } catch {
            print("VIDEO Exportfehler", error)
            return nil
        }
    }

    /// Ganze Clips hintereinander, z. B. die Shots einer Szene
    static func concat(_ urls: [URL]) async -> URL? {
        var segs: [Segment] = []
        for u in urls {
            let d = (try? await AVURLAsset(url: u).load(.duration).seconds) ?? 0
            if d > 0.1 { segs.append(Segment(url: u, start: 0, length: d)) }
        }
        return await compose(segs, music: nil)
    }

    /// Kompletter Ablauf: bewerten, Takt finden, schneiden
    static func autoEdit(_ urls: [URL], music: URL?, tempo: Tempo, length: Double, progress: @escaping (Double) -> Void) async -> URL? {
        var all: [[Moment]] = []
        for (i, u) in urls.enumerated() {
            all.append(await moments(u))
            progress(Double(i + 1) / Double(urls.count) * 0.7)
        }
        var period = 0.5, offset = 0.0
        if let music, let b = await beats(music) { period = b.period; offset = b.offset }
        // nie länger als das Material hergibt
        let available = all.reduce(0.0) { $0 + Double($1.count) * 0.5 }
        let total = min(length, max(3, available * 0.6))
        let c = cuts(total: total, period: period, offset: offset, beatsPerCut: tempo.beatsPerCut)
        let segs = pick(all, cuts: c)
        progress(0.8)
        let out = await compose(segs, music: music)
        progress(1)
        return out
    }
}

// MARK: - Szenen-Generator

struct SceneShot: Codable, Hashable {
    enum Framing: String, Codable { case close = "Nah", medium = "Halbnah", wide = "Weit", detail = "Detail" }
    enum Angle: String, Codable { case eye = "Augenhöhe", low = "Von unten", high = "Von oben" }
    var title: String
    var framing: Framing
    var angle: Angle
    var seconds: Double
    var note: String

    /// Ziel-Höhe des Motivs im Bild (Anteil)
    var targetHeight: ClosedRange<CGFloat> {
        switch framing {
        case .detail: return 0.0...0.2
        case .close: return 0.3...0.6
        case .medium: return 0.5...0.85
        case .wide: return 0.15...0.45
        }
    }
}

struct ScenePlan: Codable, Hashable {
    var genre: String
    var shots: [SceneShot]
}

enum SceneLibrary {
    static let genres = ["Thriller", "Romcom", "Doku", "Anime-Opening", "Werbung", "Heist", "Vlog"]

    static func plan(_ genre: String) -> ScenePlan {
        let s: [SceneShot]
        switch genre {
        case "Thriller":
            s = [.init(title: "Schatten", framing: .wide, angle: .low, seconds: 3, note: "Figur im Gegenlicht, langsam auf die Kamera zu"),
                 .init(title: "Augen", framing: .detail, angle: .eye, seconds: 2, note: "Ganz nah an die Augen, Blick zur Seite"),
                 .init(title: "Hände", framing: .detail, angle: .high, seconds: 2, note: "Hände öffnen etwas, Tür, Brief, Handy"),
                 .init(title: "Umdrehen", framing: .medium, angle: .eye, seconds: 3, note: "Figur dreht sich plötzlich um"),
                 .init(title: "Flur", framing: .wide, angle: .eye, seconds: 3, note: "Leerer Gang oder Treppe, Kamera ruhig"),
                 .init(title: "Reaktion", framing: .close, angle: .low, seconds: 2, note: "Gesicht, Schreck, dann Stille")]
        case "Romcom":
            s = [.init(title: "Erster Blick", framing: .medium, angle: .eye, seconds: 3, note: "Durch die Menge schauen, lächeln"),
                 .init(title: "Zufall", framing: .detail, angle: .high, seconds: 2, note: "Zwei Hände greifen nach demselben Ding"),
                 .init(title: "Verlegen", framing: .close, angle: .eye, seconds: 2, note: "Haare hinters Ohr, Blick nach unten"),
                 .init(title: "Spaziergang", framing: .wide, angle: .eye, seconds: 4, note: "Nebeneinander gehen, Abendlicht"),
                 .init(title: "Lachen", framing: .close, angle: .eye, seconds: 3, note: "Echt lachen, Kopf leicht zurück")]
        case "Doku":
            s = [.init(title: "Ort", framing: .wide, angle: .eye, seconds: 4, note: "Totale vom Ort, Kamera ruhig halten"),
                 .init(title: "Detail", framing: .detail, angle: .high, seconds: 3, note: "Ein typisches Detail, Hände bei der Arbeit"),
                 .init(title: "Interview", framing: .medium, angle: .eye, seconds: 5, note: "Person spricht leicht neben der Kamera vorbei"),
                 .init(title: "Unterwegs", framing: .medium, angle: .eye, seconds: 3, note: "Person von hinten, folgt dem Weg"),
                 .init(title: "Ende", framing: .wide, angle: .low, seconds: 4, note: "Person geht aus dem Bild, Szene bleibt stehen")]
        case "Anime-Opening":
            s = [.init(title: "Himmel", framing: .wide, angle: .low, seconds: 2, note: "Schnell in den Himmel schwenken"),
                 .init(title: "Haare im Wind", framing: .close, angle: .eye, seconds: 2, note: "Profil, Haare wehen, Blick in die Ferne"),
                 .init(title: "Freunde", framing: .wide, angle: .eye, seconds: 2, note: "Alle nebeneinander, gleiche Pose"),
                 .init(title: "Sprint", framing: .medium, angle: .low, seconds: 2, note: "Auf die Kamera zu rennen"),
                 .init(title: "Umdrehen", framing: .close, angle: .eye, seconds: 2, note: "Über die Schulter schauen, lächeln"),
                 .init(title: "Titel", framing: .wide, angle: .high, seconds: 3, note: "Von oben, Figur breitet die Arme aus")]
        case "Werbung":
            s = [.init(title: "Produkt", framing: .detail, angle: .eye, seconds: 3, note: "Produkt langsam drehen, sauberer Hintergrund"),
                 .init(title: "Benutzen", framing: .medium, angle: .eye, seconds: 3, note: "Jemand benutzt es ganz selbstverständlich"),
                 .init(title: "Freude", framing: .close, angle: .eye, seconds: 2, note: "Ehrliches Lächeln in die Kamera"),
                 .init(title: "Packshot", framing: .detail, angle: .high, seconds: 3, note: "Produkt in der Mitte, ruhig, Platz für Text")]
        case "Heist":
            s = [.init(title: "Crew", framing: .wide, angle: .low, seconds: 3, note: "Alle laufen in Zeitlupe auf die Kamera zu"),
                 .init(title: "Plan", framing: .detail, angle: .high, seconds: 2, note: "Finger zeigt auf eine Karte oder ein Handy"),
                 .init(title: "Sonnenbrille", framing: .close, angle: .eye, seconds: 2, note: "Brille aufsetzen, cool nicken"),
                 .init(title: "Schleichen", framing: .medium, angle: .eye, seconds: 3, note: "An der Wand entlang, Blick zur Seite"),
                 .init(title: "Geschafft", framing: .medium, angle: .low, seconds: 3, note: "Weggehen, nicht umdrehen")]
        default:
            s = [.init(title: "Hallo", framing: .close, angle: .eye, seconds: 3, note: "In die Kamera sprechen, Arm ausgestreckt"),
                 .init(title: "Ort", framing: .wide, angle: .eye, seconds: 3, note: "Zeigen, wo du bist"),
                 .init(title: "Detail", framing: .detail, angle: .high, seconds: 2, note: "Essen, Ticket, Schuhe"),
                 .init(title: "Moment", framing: .medium, angle: .eye, seconds: 4, note: "Das Wichtigste des Tages"),
                 .init(title: "Tschüss", framing: .close, angle: .eye, seconds: 2, note: "Winken, Kamera runter")]
        }
        return ScenePlan(genre: genre, shots: s)
    }

    /// Eigene Idee: Apple Intelligence schreibt die Shotliste, sonst die passendste Vorlage
    static func custom(_ idea: String) async -> ScenePlan {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *), case .available = SystemLanguageModel.default.availability {
            let session = LanguageModelSession(instructions: """
            Du planst kurze Handy-Videos. Schreibe 4 bis 6 Shots, jeder in einer Zeile im Format:
            Titel | Nah oder Halbnah oder Weit oder Detail | Augenhöhe oder Von unten oder Von oben | Sekunden (2 bis 5) | Regieanweisung in höchstens 10 Wörtern
            Nur die Zeilen, nichts anderes.
            """)
            if let r = try? await session.respond(to: "Idee: \(idea)") {
                let shots = r.content.split(separator: "\n").compactMap { line -> SceneShot? in
                    let p = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                    guard p.count >= 5 else { return nil }
                    let title = p[0].trimmingCharacters(in: CharacterSet(charactersIn: "-•*0123456789. "))
                    return SceneShot(title: title, framing: SceneShot.Framing(rawValue: p[1]) ?? .medium,
                                     angle: SceneShot.Angle(rawValue: p[2]) ?? .eye,
                                     seconds: min(6, max(1.5, Double(p[3].filter { $0.isNumber || $0 == "." }) ?? 3)), note: p[4])
                }
                if shots.count >= 3 { return ScenePlan(genre: idea, shots: Array(shots.prefix(8))) }
            }
        }
        #endif
        let lower = idea.lowercased()
        let pickGenre = genres.first { lower.contains($0.lowercased()) }
            ?? (lower.contains("liebe") || lower.contains("date") ? "Romcom"
                : lower.contains("krimi") || lower.contains("horror") ? "Thriller"
                : lower.contains("anime") ? "Anime-Opening" : "Vlog")
        var p = plan(pickGenre)
        p.genre = idea
        return p
    }
}
