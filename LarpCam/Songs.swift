import AVFoundation
import CoreImage
import SwiftUI
import Vision

/// Stimmungen, nach denen Fotos und Songs zusammenfinden. Die Namen stehen genauso in songs.json.
enum Vibe: String, CaseIterable, Identifiable, Codable {
    case nacht, party, freunde, liebe, stadt, auto, reise, strand, sommer, sonne, sonnenuntergang, natur, berge, blumen
    case herbst, winter, regen, gemuetlich, drinnen, kaffee, essen, tier, sport, konzert, selfie, outfit
    case selbstbewusst, vertraeumt, ruhig, traurig, retro, weihnachten, silvester

    var id: String { rawValue }
    var title: String {
        switch self {
        case .gemuetlich: return "Gemütlich"
        case .vertraeumt: return "Verträumt"
        default: return rawValue.prefix(1).uppercased() + rawValue.dropFirst()
        }
    }
    /// Zum Umschalten im Story-Blatt, wenn die Erkennung danebenliegt
    static let choices: [Vibe] = [.party, .freunde, .liebe, .nacht, .sommer, .sonnenuntergang, .stadt, .auto, .reise, .natur, .outfit,
                                  .selfie, .selbstbewusst, .vertraeumt, .ruhig, .traurig, .retro, .kaffee, .essen, .tier, .sport]
}

struct Song: Codable, Identifiable, Equatable {
    var id: String
    var title: String
    var artist: String
    var art: String?
    var preview: String?
    var url: String?
    var ms: Int
    var kind: String
    var tags: [String]
    var explicit: Bool?
    var chorus: Double?
    var rank: Int?
    var rankUS: Int?

    /// „Refrain ab 0:48“, nur wenn die Stelle bekannt ist
    var passage: String? { chorus.map { "Refrain ab " + Song.clock($0) } }
    var search: String { "\(title) \(artist)" }

    static func clock(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }

    var badge: String? {
        if let r = rank { return "Platz \(r) in Deutschland" }
        if let r = rankUS { return "Platz \(r) in den USA" }
        return nil
    }
}

/// Die Songliste. Sie wird jeden Morgen auf GitHub aus den aktuellen Charts gebaut und liegt für den Offline-Fall auch in der App.
final class SongBook {
    static let shared = SongBook()
    static let remote = URL(string: "https://raw.githubusercontent.com/noahschaefer44-wq/larpcam/songs/songs.json")!

    struct File: Codable { var updated: String; var songs: [Song] }

    private let lock = NSLock()
    private var file: File
    private var checked = Date.distantPast
    private static var cache: URL { FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("songs.json") }

    var songs: [Song] { lock.withLock { file.songs } }
    var updated: String { lock.withLock { file.updated } }

    init() {
        func read(_ u: URL?) -> File? { u.flatMap { try? Data(contentsOf: $0) }.flatMap(SongBook.parse) }
        let own = read(Bundle.main.url(forResource: "songs", withExtension: "json"))
        let cached = read(SongBook.cache)
        // Datum als JJJJ-MM-TT lässt sich als Text vergleichen
        let best = [own, cached].compactMap { $0 }.max { $0.updated < $1.updated }
        file = best ?? File(updated: "", songs: [])
    }

    static func parse(_ data: Data) -> File? {
        guard let f = try? JSONDecoder().decode(File.self, from: data), !f.songs.isEmpty else { return nil }
        return f
    }

    /// Höchstens alle sechs Stunden nachsehen, ob es eine neue Liste gibt
    func refresh() async {
        let due = lock.withLock { () -> Bool in
            guard Date().timeIntervalSince(checked) > 6 * 3600 else { return false }
            checked = Date()
            return true
        }
        guard due else { return }
        var req = URLRequest(url: SongBook.remote, cachePolicy: .reloadRevalidatingCacheData, timeoutInterval: 8)
        req.setValue("LarpCam", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200,
              let new = SongBook.parse(data) else {
            lock.withLock { checked = Date().addingTimeInterval(-5.9 * 3600) }   // offline: in ein paar Minuten noch einmal
            return
        }
        lock.withLock { if new.updated >= file.updated { file = new } }
        try? data.write(to: SongBook.cache, options: .atomic)
    }
}

/// Liest die Stimmung aus dem Foto und sucht dazu Songs
enum SongMatcher {
    /// Wörter aus Apples Bilderkennung → Stimmungen
    private static let words: [String: [Vibe]] = [
        "beach": [.strand, .sommer], "ocean": [.strand], "shore": [.strand], "sand": [.strand], "surfboard": [.strand, .sommer], "swimsuit": [.strand, .sommer],
        "pool": [.sommer, .freunde], "swimming": [.sommer, .sport], "palm": [.strand, .reise], "boat": [.reise, .sommer], "sailboat": [.reise, .strand],
        "lake": [.natur, .ruhig], "river": [.natur, .ruhig], "waterfall": [.natur, .vertraeumt], "forest": [.natur, .ruhig], "tree": [.natur], "grass": [.natur], "park": [.natur, .freunde],
        "mountain": [.berge, .natur, .reise], "hill": [.berge, .natur], "cliff": [.berge, .reise], "sunset": [.sonnenuntergang, .vertraeumt], "sunrise": [.sonnenuntergang, .ruhig],
        "night": [.nacht], "moon": [.nacht, .vertraeumt], "fireworks": [.silvester, .nacht, .party], "sparkler": [.silvester, .freunde],
        "snow": [.winter], "ice": [.winter], "ski": [.winter, .sport, .berge], "snowman": [.winter, .weihnachten], "christmas": [.weihnachten], "ornament": [.weihnachten],
        "rain": [.regen], "umbrella": [.regen, .stadt], "fog": [.regen, .vertraeumt], "flower": [.blumen, .liebe], "blossom": [.blumen], "bouquet": [.blumen, .liebe], "rose": [.blumen, .liebe], "sunflower": [.blumen, .sommer],
        "food": [.essen], "dessert": [.essen, .gemuetlich], "cake": [.essen, .party], "pizza": [.essen, .freunde], "pasta": [.essen], "fruit": [.essen, .sommer], "bread": [.essen], "meal": [.essen], "restaurant": [.essen, .liebe],
        "coffee": [.kaffee, .gemuetlich], "tea": [.kaffee, .gemuetlich], "mug": [.kaffee, .gemuetlich], "wine": [.freunde, .liebe], "beer": [.freunde, .party], "cocktail": [.party, .freunde], "liquor": [.party],
        "dog": [.tier], "puppy": [.tier], "cat": [.tier, .gemuetlich], "kitten": [.tier, .gemuetlich], "animal": [.tier], "bird": [.tier, .natur], "horse": [.tier, .natur],
        "car": [.auto], "automobile": [.auto], "motorcycle": [.auto, .selbstbewusst], "vehicle": [.auto], "road": [.auto, .reise], "highway": [.auto, .reise], "train": [.reise, .stadt], "airplane": [.reise], "airport": [.reise], "suitcase": [.reise],
        "city": [.stadt], "cityscape": [.stadt], "skyscraper": [.stadt], "street": [.stadt], "building": [.stadt], "bridge": [.stadt, .reise], "neon": [.nacht, .stadt, .party], "graffiti": [.stadt, .selbstbewusst],
        "crowd": [.konzert, .freunde], "concert": [.konzert, .party], "stage": [.konzert], "dancing": [.party, .freunde], "party": [.party, .freunde], "nightclub": [.party, .nacht], "balloon": [.party, .freunde], "wedding": [.liebe, .party],
        "people": [.freunde], "baby": [.liebe, .ruhig], "sunglasses": [.outfit, .sommer], "jewelry": [.outfit], "dress": [.outfit], "clothing": [.outfit], "shoes": [.outfit], "handbag": [.outfit], "mirror": [.selfie, .outfit],
        "gym": [.sport], "sport": [.sport], "sports": [.sport], "ball": [.sport], "soccer": [.sport], "basketball": [.sport], "bicycle": [.sport, .natur], "running": [.sport],
        "bed": [.gemuetlich, .drinnen], "couch": [.gemuetlich, .drinnen], "sofa": [.gemuetlich, .drinnen], "candle": [.gemuetlich, .liebe], "fireplace": [.gemuetlich, .winter], "book": [.ruhig, .gemuetlich],
        "interior": [.drinnen], "room": [.drinnen], "furniture": [.drinnen], "lamp": [.drinnen, .gemuetlich], "computer": [.drinnen], "desk": [.drinnen]
    ]

    /// Gewicht je Stimmung, aus Erkennung, Licht, Farbe, Gesichtern, Uhrzeit und Jahreszeit
    static func vibes(labels: [(String, Float)], stats: AutoRecipe.Stats, faces: Double, faceCount: Int, date: Date, calendar: Calendar = .current) -> [Vibe: Double] {
        var w: [Vibe: Double] = [:]
        for (name, conf) in labels {
            for part in Set(name.lowercased().split(separator: "_").map(String.init)) {
                for (i, v) in (words[part] ?? []).enumerated() { w[v] = max(w[v] ?? 0, Double(conf) * (i == 0 ? 1.6 : 0.8)) }
            }
        }
        func add(_ v: Vibe, _ x: Double) { w[v, default: 0] += x }

        if faceCount == 1 {
            add(faces > 0.05 ? .selfie : .outfit, 0.9)
            add(.selbstbewusst, 0.4)
        } else if faceCount == 2 {
            add(.liebe, 0.4); add(.freunde, 0.7)
        } else if faceCount > 2 {
            add(.freunde, 1.2); add(.party, 0.4)
        }

        let hour = calendar.component(.hour, from: date), month = calendar.component(.month, from: date), day = calendar.component(.day, from: date)
        if stats.p50 < 0.22 {
            add(.nacht, hour >= 19 || hour < 6 ? 1.0 : 0.4)
        } else if stats.p50 > 0.5 && stats.colorfulness > 35 && hour >= 8 && hour < 20 && (w[.drinnen] ?? 0) < 0.4 {
            add(.sonne, 0.6)
        }
        if stats.warmShare > 0.45 && (w[.sonnenuntergang] ?? 0) > 0 { add(.sonnenuntergang, 0.4) }
        if stats.colorfulness < 18 { add(.ruhig, 0.4); add(.vertraeumt, 0.3) }
        if stats.colorfulness > 60 { add(.party, 0.2); add(.sommer, 0.2) }

        switch month {
        case 6...8: add(.sommer, 0.35)
        case 9...11: add(.herbst, 0.25)
        case 12, 1, 2: add(.winter, 0.2); w[.sommer] = (w[.sommer] ?? 0) * 0.5
        default: add(.sonne, 0.1)
        }
        if christmas(month, day) { add(.weihnachten, (w[.weihnachten] ?? 0) > 0 ? 0.6 : 0.25) } else { w[.weihnachten] = nil }
        if newYear(month, day) { add(.silvester, 0.5) } else if (w[.silvester] ?? 0) > 0 { w[.silvester] = nil }
        if w.values.allSatisfy({ $0 < 0.35 }) { add(.vertraeumt, 0.4); add(.ruhig, 0.3) }
        return w.filter { $0.value > 0.05 }
    }

    private static func christmas(_ m: Int, _ d: Int) -> Bool { (m == 11 && d >= 25) || (m == 12 && d <= 26) }
    private static func newYear(_ m: Int, _ d: Int) -> Bool { (m == 12 && d >= 30) || (m == 1 && d == 1) }

    static func read(_ image: CIImage, date: Date) -> [Vibe: Double] {
        let small = Composer.downscaled(Composer.origin(image), maxSide: 640)
        let req = VNFaces.count(small)
        return vibes(labels: AutoRecipe.classify(small), stats: AutoRecipe.measure(small), faces: req.share, faceCount: req.count, date: date)
    }

    /// Was aus den Einstellungen kommt
    struct Taste {
        var kinds: Set<String> = ["trend", "pop", "klassiker", "deutsch"]
        var artists: [String] = []
        var explicit = true

        static var current: Taste {
            let s = AppSettings.shared
            var k: Set<String> = []
            if s.songTrend { k.insert("trend") }
            if s.songPop { k.insert("pop") }
            if s.songClassic { k.insert("klassiker") }
            if s.songGerman { k.insert("deutsch") }
            return Taste(kinds: k.isEmpty ? ["trend", "pop", "klassiker", "deutsch"] : k,
                         artists: s.songArtists.split(separator: ",").map { fold(String($0)) }.filter { $0.count > 1 },
                         explicit: s.songExplicit)
        }
    }

    static func fold(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "de")).trimmingCharacters(in: .whitespaces)
    }

    static func score(_ s: Song, _ w: [Vibe: Double], taste: Taste) -> Double {
        let tags = s.tags.compactMap(Vibe.init(rawValue:))
        guard !tags.isEmpty else { return 0 }
        var v = tags.reduce(0) { $0 + (w[$1] ?? 0) } / Double(tags.count).squareRoot()
        // Trends zählen nur mit, wenn der Song auch zum Bild passt
        if v > 0.1 {
            if let r = s.rank { v += 0.45 * (1 - Double(r) / 60) } else if let r = s.rankUS { v += 0.3 * (1 - Double(r) / 60) }
            if s.kind == "trend" { v += 0.15 }
            let a = fold(s.artist)
            if taste.artists.contains(where: { a.contains($0) }) { v += 0.5 }
        }
        return v
    }

    /// Eine gemischte Auswahl: kein Interpret doppelt, möglichst ein Trend, ein Klassiker und ein deutscher Song dabei
    static func pick(_ w: [Vibe: Double], from songs: [Song], taste: Taste, count: Int = 6, avoid: [String] = [], seed: UInt64 = 0) -> [Song] {
        var rng = SplitMix(state: seed &+ 0x9E37)
        let seasonal: Set<String> = Set([Vibe.weihnachten, .silvester].filter { (w[$0] ?? 0) <= 0 }.map(\.rawValue))
        let ranked = songs.filter { s in
            // Weihnachtslieder stehen auch danach noch in den Charts, passen dann aber nicht mehr
            taste.kinds.contains(s.kind) && (taste.explicit || s.explicit != true) && !s.tags.contains(where: seasonal.contains)
        }.map { s -> (Song, Double) in
            let jitter = Double(rng.next() % 1000) / 1000 * 0.25
            return (s, score(s, w, taste: taste) + jitter - (avoid.contains(s.id) ? 0.6 : 0))
        }.sorted { $0.1 > $1.1 }.map(\.0)

        var out: [Song] = []
        func artistFree(_ s: Song) -> Bool {
            let a = fold(s.artist)
            return !out.contains { let b = fold($0.artist); return a.contains(b) || b.contains(a) }
        }
        for s in ranked where out.count < count && artistFree(s) { out.append(s) }
        // Fehlt eine gewünschte Sorte ganz, ersetzt ihr bester Song einen der hinteren Plätze
        var slot = out.count - 1
        for k in ["trend", "klassiker", "deutsch"] where taste.kinds.contains(k) && slot >= 2 {
            if out.contains(where: { $0.kind == k || (k == "trend" && ($0.rank ?? $0.rankUS) != nil) }) { continue }
            while slot >= 2, ["trend", "klassiker", "deutsch"].contains(out[slot].kind), out.filter({ $0.kind == out[slot].kind }).count == 1 { slot -= 1 }
            guard slot >= 2, let s = ranked.first(where: { $0.kind == k && artistFree($0) }) else { continue }
            out[slot] = s
            slot -= 1
        }
        return out
    }

    struct SplitMix {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }
}


enum VNFaces {
    static func count(_ image: CIImage) -> (count: Int, share: Double) {
        let req = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(ciImage: image, options: [:]).perform([req])
        let big = (req.results ?? []).map { Double($0.boundingBox.width * $0.boundingBox.height) }.filter { $0 > 0.0015 }
        return (big.count, big.max() ?? 0)
    }
}

/// Vorschläge zu einem Foto
@MainActor
final class SongSuggester: ObservableObject {
    @Published private(set) var songs: [Song] = []
    @Published private(set) var vibes: [Vibe] = []
    @Published private(set) var loading = false
    @Published var chosen: Song?
    /// Von Hand gewählte Stimmung statt der erkannten
    @Published private(set) var manual: Vibe?

    private var weights: [Vibe: Double] = [:]
    private var round: UInt64 = 0
    private var shown: [String] = []
    private static var recent: [String] = []

    func load(_ image: CIImage, date: Date) async {
        guard weights.isEmpty, !loading else { return }
        loading = true
        async let fresh: Void = SongBook.shared.refresh()
        weights = await Task.detached(priority: .userInitiated) { SongMatcher.read(image, date: date) }.value
        vibes = weights.sorted { $0.value > $1.value }.prefix(3).map(\.key)
        round = UInt64(abs(date.timeIntervalSince1970))
        choose()               // sofort mit der vorhandenen Liste
        loading = false
        let before = SongBook.shared.updated
        await fresh
        if SongBook.shared.updated != before, chosen == songs.first, manual == nil { choose() }
    }

    func use(_ v: Vibe?) {
        manual = v == manual ? nil : v
        choose()
    }

    func more() {
        shown += songs.map(\.id)
        round &+= 1
        choose()
    }

    private func choose() {
        var w = weights
        if let m = manual { w = w.mapValues { $0 * 0.25 }; w[m] = 2 }
        songs = SongMatcher.pick(w, from: SongBook.shared.songs, taste: .current, avoid: shown + SongSuggester.recent, seed: round)
        chosen = songs.first
        if let f = songs.first { SongSuggester.recent = Array((SongSuggester.recent + [f.id]).suffix(12)) }
    }

    /// Für Bildschirmfotos im Test
    func stage(_ s: [Song], _ v: [Vibe]) { songs = s; vibes = v; chosen = s.first; weights = [.ruhig: 1] }
}

/// Spielt die 30-Sekunden-Hörprobe von Apple. Sie bleibt in der App, exportiert wird sie nie.
@MainActor
final class SongPlayer: ObservableObject {
    static let shared = SongPlayer()
    @Published private(set) var playing: String?
    private var player: AVPlayer?
    private var end: NSObjectProtocol?

    func toggle(_ s: Song) {
        if playing == s.id { stop(); return }
        guard let u = s.preview.flatMap(URL.init(string:)) else { stop(); return }
        play(u, id: s.id, from: 0, length: nil)
    }

    /// Eigene Datei ab einer Stelle anspielen
    func toggleFile(_ url: URL, from start: Double, length: Double) {
        if playing == url.absoluteString { stop(); return }
        play(url, id: url.absoluteString, from: start, length: length)
    }

    private func play(_ u: URL, id: String, from start: Double, length: Double?) {
        stop()
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        try? AVAudioSession.sharedInstance().setActive(true)
        let item = AVPlayerItem(url: u)
        if let length { item.forwardPlaybackEndTime = CMTime(seconds: start + length, preferredTimescale: 600) }
        let p = AVPlayer(playerItem: item)
        if start > 0 { p.seek(to: CMTime(seconds: start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) }
        end = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.stop() }
        }
        player = p
        playing = id
        p.play()
    }

    func stop() {
        guard player != nil else { return }
        player?.pause()
        player = nil
        if let e = end { NotificationCenter.default.removeObserver(e); end = nil }
        playing = nil
        // Pausierte Musik anderer Apps darf weiterlaufen
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        try? AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])
    }
}
