import SwiftUI
import UIKit
import AVFoundation
import CoreML
import Vision
import Metal
import ZIPFoundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Entwicklermodus: sammelt, was man von außen nicht sieht. Laufzeiten, Entscheidungen der KI,
/// Scan-Kandidaten mit Bewertungen, Modellstatus, Gerät, Wärme, Speicher. Alles bleibt auf dem Gerät,
/// bis man es selbst als ZIP teilt.
final class DevLog: ObservableObject {
    static let shared = DevLog()

    struct Event: Codable { var t: Double; var cat: String; var msg: String }

    struct ScanCandidate: Codable { var x, y, w, h: Double; var rule: Double; var score: Double? }
    struct ScanRecord: Codable {
        var time = Date()
        var ms = 0.0
        var frames = 0
        var subjects: [[Double]] = []      // x, y, w, h, Art (0 Objekt, 1 Person, 2 Gesicht)
        var candidates: [ScanCandidate] = []
        var fullScore: Double?
        var chosen: [Double]?
        var state = ""
    }

    struct DevelopRecord: Codable {
        var time = Date()
        var ms = 0.0
        var labels: [String] = []
        var faces = 0.0
        var colorfulness = 0.0, cast = 0.0, p1 = 0.0, p50 = 0.0, p99 = 0.0, range = 0.0, clipped = 0.0
        var look = "", reason = ""
        var exposure = 0.0, temperature = 0.0, tint = 0.0, black = 0.0, white = 1.0
        var cropTried = 0
        var cropChanged = false
        var scoreBefore: Double?, scoreAfter: Double?
    }

    /// Welchen Look die Automatik wollte und welchen der Mensch behalten hat
    struct Choice: Codable { var time = Date(); var labels: [String]; var auto: String; var kept: String; var changedSliders: [String] }

    private let lock = NSLock()
    private(set) var events: [Event] = []
    private(set) var scans: [ScanRecord] = []
    private(set) var develops: [DevelopRecord] = []
    private(set) var lastScanImage: CGImage?
    private let start = CACurrentMediaTime()

    // Live-Werte für das HUD
    @Published var hud = HUD()
    struct HUD {
        var previewFPS = 0.0, analysisFPS = 0.0, analysisMS = 0.0, scoreMS = 0.0
        var trackerConf: Double?
        var guide = ""
        var labels = ""
        var lastScan: ScanRecord?
    }

    private var previewCount = 0, analysisCount = 0
    private var analysisSum = 0.0
    private var lastTick = CACurrentMediaTime()

    static var enabled: Bool { UserDefaults.standard.bool(forKey: "devMode") }

    func log(_ cat: String, _ msg: String) {
        guard DevLog.enabled else { return }
        lock.lock()
        events.append(Event(t: CACurrentMediaTime() - start, cat: cat, msg: msg))
        if events.count > 2000 { events.removeFirst(500) }
        lock.unlock()
    }

    func previewFrame() {
        guard DevLog.enabled else { return }
        lock.lock(); previewCount += 1; lock.unlock()
        tick()
    }

    func analysis(ms: Double) {
        guard DevLog.enabled else { return }
        lock.lock(); analysisCount += 1; analysisSum += ms; lock.unlock()
    }

    private func tick() {
        let now = CACurrentMediaTime()
        lock.lock()
        let dt = now - lastTick
        guard dt >= 1 else { lock.unlock(); return }
        let pf = Double(previewCount) / dt, af = Double(analysisCount) / dt
        let am = analysisCount > 0 ? analysisSum / Double(analysisCount) : 0
        previewCount = 0; analysisCount = 0; analysisSum = 0; lastTick = now
        lock.unlock()
        DispatchQueue.main.async {
            self.hud.previewFPS = pf; self.hud.analysisFPS = af; self.hud.analysisMS = am
        }
    }

    func setLive(guide: String? = nil, tracker: Double?? = nil, labels: String? = nil, scoreMS: Double? = nil) {
        guard DevLog.enabled else { return }
        DispatchQueue.main.async {
            if let g = guide { self.hud.guide = g }
            if let t = tracker { self.hud.trackerConf = t }
            if let l = labels { self.hud.labels = l }
            if let s = scoreMS { self.hud.scoreMS = s }
        }
    }

    func scan(_ r: ScanRecord, image: CIImage?) {
        guard DevLog.enabled else { return }
        let cg = image.flatMap { Composer.ctx.createCGImage($0, from: $0.extent) }
        lock.lock()
        scans.append(r)
        if scans.count > 30 { scans.removeFirst() }
        if let cg { lastScanImage = cg }
        lock.unlock()
        log("scan", "\(r.state) in \(Int(r.ms)) ms, \(r.subjects.count) Motive, \(r.candidates.count) Kandidaten, voll \(r.fullScore.map { String(format: "%.2f", $0) } ?? "–")")
        DispatchQueue.main.async { self.hud.lastScan = r }
    }

    func develop(_ r: DevelopRecord) {
        guard DevLog.enabled else { return }
        lock.lock()
        develops.append(r)
        if develops.count > 30 { develops.removeFirst() }
        lock.unlock()
        log("develop", "\(r.look) | \(r.reason) | farbig \(Int(r.colorfulness)) | \(r.labels.prefix(3).joined(separator: ", "))")
    }

    // MARK: Lernen aus Entscheidungen

    private var choicesURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("choices.json")
    }

    func choices() -> [Choice] {
        (try? JSONDecoder().decode([Choice].self, from: Data(contentsOf: choicesURL))) ?? []
    }

    /// Wird immer gespeichert (auch ohne Entwicklermodus), damit die Automatik lernen kann
    func recordChoice(_ c: Choice) {
        var all = choices()
        all.append(c)
        if all.count > 500 { all.removeFirst(all.count - 500) }
        try? FileManager.default.createDirectory(at: choicesURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(all).write(to: choicesURL)
        log("choice", "Auto \(c.auto) → behalten \(c.kept)")
    }

    /// Hat der Nutzer einen Auto-Look oft durch denselben anderen ersetzt, nimmt die Automatik den
    static func preferred(instead auto: String) -> String? {
        let recent = shared.choices().suffix(200).filter { $0.auto == auto }
        guard recent.count >= 3 else { return nil }
        var counts: [String: Int] = [:]
        for c in recent where c.kept != auto { counts[c.kept, default: 0] += 1 }
        guard let best = counts.max(by: { $0.value < $1.value }), best.value >= 3,
              Double(best.value) / Double(recent.count) >= 0.6 else { return nil }
        return best.key
    }

    // MARK: Export

    func snapshot() -> (events: [Event], scans: [ScanRecord], develops: [DevelopRecord], image: CGImage?) {
        lock.lock(); defer { lock.unlock() }
        return (events, scans, develops, lastScanImage)
    }
}

// MARK: Selbsttest

enum DevSelfTest {
    struct Line: Codable, Identifiable { var id: String { name }; var name: String; var ok: Bool; var detail: String }

    static func run() async -> [Line] {
        var out: [Line] = []
        func add(_ n: String, _ ok: Bool, _ d: String) { out.append(Line(name: n, ok: ok, detail: d)) }
        func ms(_ t0: CFTimeInterval) -> String { "\(Int((CACurrentMediaTime() - t0) * 1000)) ms" }

        let sample = DevSelfTest.sample()
        let ci = CIImage(cgImage: sample)

        // Core-ML-Modelle
        for k in ModelKit.Kind.allCases {
            let t0 = CACurrentMediaTime()
            if let m = ModelKit.shared.model(k) {
                let ins = m.modelDescription.inputDescriptionsByName.map { "\($0.key)" }.joined(separator: ",")
                add("Modell \(k.rawValue)", true, "geladen in \(ms(t0)), Eingänge: \(ins)")
            } else {
                add("Modell \(k.rawValue)", false, ModelKit.shared.available(k) ? "Datei da, Laden fehlgeschlagen" : "nicht im Build")
            }
        }
        if ModelKit.shared.model(.depth) != nil {
            let t0 = CACurrentMediaTime()
            let d = ModelKit.shared.depth(ci)
            add("Tiefe rechnen", d != nil, ms(t0))
        }

        // GAIC
        var t0 = CACurrentMediaTime()
        if let F = GAIC.shared.features(ci) {
            let t1 = CACurrentMediaTime()
            let rects = GAIC.anchors(aspect: 0.75, imageAspect: 0.75, steps: 11, minEdge: 0.45, positions: 7)
            let s = GAIC.shared.score(F, crops: rects)
            add("GAIC Zuschnitt", s != nil, "Merkmale \(Int((t1 - t0) * 1000)) ms, \(rects.count) Ausschnitte \(ms(t1)), Eingang \(F.inW)×\(F.inH)")
        } else {
            add("GAIC Zuschnitt", false, GAIC.shared.available ? "Laden fehlgeschlagen" : "nicht im Build")
        }
        if ScanAdvisor.available {
            t0 = CACurrentMediaTime()
            let a = ScanAdvisor.ask(subjects: [ScanBrain.Subject(box: CGRect(x: 0.55, y: 0.37, width: 0.29, height: 0.21), kind: .object, name: "Ball")],
                                    labels: ["outdoor", "sky", "grass"], best: nil, full: 0, style: .reason, timeout: 8)
            add("Apple Intelligence Antwort", a != nil, a.map { "\(Int($0.ms)) ms: „\($0.hint ?? "")“, Look \($0.look ?? "–")" } ?? "keine Antwort in 8 s")
        }

        // Bildwertung
        t0 = CACurrentMediaTime()
        let a = await Aesthetics.evaluate(sample)
        add("Bildwertung (\(Aesthetics.modelName))", a != nil, "\(ms(t0)), Wert \(a.map { String(format: "%.2f", $0.score) } ?? "–")")
        add("NIMA Ästhetik", Aesthetics.nima != nil, Aesthetics.nima != nil ? "im Build" : "fehlt")
        add("NIMA Technik", Aesthetics.technical != nil, Aesthetics.technical != nil ? "im Build" : "fehlt")

        // Vision
        t0 = CACurrentMediaTime()
        let labels = AutoRecipe.classify(ci).prefix(5).map { "\($0.0) \(String(format: "%.2f", $0.1))" }
        add("Szenen-Klassifikation", !labels.isEmpty, "\(ms(t0)): \(labels.joined(separator: ", "))")
        t0 = CACurrentMediaTime()
        let subs = SceneAnalyzer.subjects(Composer.downscaled(ci, maxSide: 512))
        add("Motiv-Erkennung", true, "\(ms(t0)), \(subs.count) Motive")
        if #available(iOS 17.0, *) {
            t0 = CACurrentMediaTime()
            let req = VNGenerateForegroundInstanceMaskRequest()
            let ok = (try? VNImageRequestHandler(ciImage: ci).perform([req])) != nil
            add("Vordergrund-Masken", ok, "\(ms(t0)), \(req.results?.first?.allInstances.count ?? 0) Instanzen")
        }

        // Apple Intelligence
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            let av = SystemLanguageModel.default.availability
            if case .available = av { add("Apple Intelligence", true, "Sprachmodell verfügbar") }
            else { add("Apple Intelligence", false, "nicht verfügbar: \(av)") }
        } else { add("Apple Intelligence", false, "erst ab iOS 26") }
        #else
        add("Apple Intelligence", false, "nicht im Build")
        #endif

        // Stable Diffusion
        let sd = await MainActor.run { Diffusion.shared.state }
        add("Stable Diffusion", sd == .ready, "\(sd)")

        // Metal, Speicher, Wärme
        add("Metal", MTLCreateSystemDefaultDevice() != nil, MTLCreateSystemDefaultDevice()?.name ?? "kein Gerät")
        add("Arbeitsspeicher der App", true, DevInfo.memoryMB().map { "\($0) MB" } ?? "–")
        add("Wärme", ProcessInfo.processInfo.thermalState == .nominal, DevInfo.thermal())

        // Entwickler auf dem Testbild
        t0 = CACurrentMediaTime()
        var p = EditParams()
        let r = AutoRecipe.apply(to: &p, image: ci, style: .natural)
        add("Entwickler", true, "\(ms(t0)): \(r.name)")
        return out
    }

    /// Testbild mit Himmel, Wiese und rotem Motiv
    static func sample() -> CGImage {
        let f = UIGraphicsImageRendererFormat(); f.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 768, height: 1024), format: f).image { ctx in
            UIColor(red: 0.45, green: 0.65, blue: 0.9, alpha: 1).setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 768, height: 600))
            UIColor(red: 0.3, green: 0.5, blue: 0.22, alpha: 1).setFill(); ctx.fill(CGRect(x: 0, y: 600, width: 768, height: 424))
            UIColor(red: 0.85, green: 0.3, blue: 0.2, alpha: 1).setFill(); ctx.cgContext.fillEllipse(in: CGRect(x: 420, y: 380, width: 220, height: 220))
        }.cgImage!
    }
}

enum DevInfo {
    static func modelID() -> String {
        var s = utsname(); uname(&s)
        return withUnsafeBytes(of: &s.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    static func memoryMB() -> Int? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return r == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : nil
    }

    static func thermal() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "normal"
        case .fair: return "warm"
        case .serious: return "heiß"
        case .critical: return "kritisch"
        @unknown default: return "?"
        }
    }

    static func summary() -> [String: String] {
        let b = Bundle.main.infoDictionary
        let free = (try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
        return [
            "gerät": modelID(),
            "ios": UIDevice.current.systemVersion,
            "app": "\(b?["CFBundleShortVersionString"] ?? "?") (\(b?["CFBundleVersion"] ?? "?"))",
            "wärme": thermal(),
            "speicher_app_mb": memoryMB().map(String.init) ?? "?",
            "frei_gb": free.map { String(format: "%.1f", Double($0) / 1e9) } ?? "?",
            "kameras": AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera,
                                                                       .builtInTripleCamera, .builtInDualWideCamera, .builtInLiDARDepthCamera],
                                                         mediaType: .video, position: .unspecified).devices.map { $0.localizedName }.joined(separator: ", ")
        ]
    }
}

// MARK: Export als ZIP

enum DevExport {
    static func make(selfTest: [DevSelfTest.Line]) -> URL? {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("LarpCam-Diagnose-\(Int(Date().timeIntervalSince1970))")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let snap = DevLog.shared.snapshot()
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601

        var settings: [String: String] = [:]
        for (k, v) in UserDefaults.standard.dictionaryRepresentation() where !k.hasPrefix("Apple") && !k.hasPrefix("NS") && !k.hasPrefix("com.") {
            let s = "\(v)"
            if s.count < 200 { settings[k] = s }
        }
        struct Report: Encodable {
            var device: [String: String]
            var settings: [String: String]
            var selfTest: [DevSelfTest.Line]
            var scans: [DevLog.ScanRecord]
            var develops: [DevLog.DevelopRecord]
            var choices: [DevLog.Choice]
            var cropTaste: [String: Double]
            var cropTasteExamples: Int
        }
        let report = Report(device: DevInfo.summary(), settings: settings, selfTest: selfTest,
                            scans: snap.scans, develops: snap.develops, choices: DevLog.shared.choices(),
                            cropTaste: Dictionary(uniqueKeysWithValues: zip(CropTaste.names, CropTaste.weights)),
                            cropTasteExamples: CropTaste.examples)
        try? enc.encode(report).write(to: dir.appendingPathComponent("bericht.json"))
        let log = snap.events.map { String(format: "%8.2f  %-8@ %@", $0.t, $0.cat as NSString, $0.msg as NSString) }.joined(separator: "\n")
        try? log.write(to: dir.appendingPathComponent("protokoll.txt"), atomically: true, encoding: .utf8)

        // Letzter Scan mit allen Kandidaten eingezeichnet
        if let cg = snap.image, let last = snap.scans.last {
            let w = CGFloat(cg.width), h = CGFloat(cg.height)
            let f = UIGraphicsImageRendererFormat(); f.scale = 1
            let img = UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: f).image { ctx in
                UIImage(cgImage: cg).draw(in: CGRect(x: 0, y: 0, width: w, height: h))
                let c = ctx.cgContext
                func rect(_ a: [Double]) -> CGRect { CGRect(x: a[0] * w, y: a[1] * h, width: a[2] * w, height: a[3] * h) }
                c.setLineWidth(2)
                for s in last.subjects { c.setStrokeColor(UIColor.cyan.cgColor); c.stroke(rect(s)) }
                for k in last.candidates {
                    let r = CGRect(x: k.x * w, y: k.y * h, width: k.w * w, height: k.h * h)
                    c.setStrokeColor(UIColor.white.withAlphaComponent(0.6).cgColor); c.stroke(r)
                    (String(format: "%.2f", k.score ?? -9) as NSString).draw(at: CGPoint(x: r.minX + 3, y: r.minY + 2),
                        withAttributes: [.font: UIFont.monospacedSystemFont(ofSize: 11, weight: .semibold), .foregroundColor: UIColor.white])
                }
                if let ch = last.chosen { c.setLineWidth(4); c.setStrokeColor(UIColor.systemYellow.cgColor); c.stroke(rect(ch)) }
            }
            try? img.jpegData(compressionQuality: 0.85)?.write(to: dir.appendingPathComponent("letzter-scan.jpg"))
        }

        // Letztes Foto: Original klein und alle Looks als Kontaktbogen
        if let item = LibraryStore.shared.items.first, let src = LibraryStore.shared.source(item) {
            let img = Composer.downscaled(Composer.origin(src), maxSide: 480)
            if let cg = Composer.ctx.createCGImage(img, from: img.extent) {
                try? UIImage(cgImage: cg).jpegData(compressionQuality: 0.9)?.write(to: dir.appendingPathComponent("letztes-foto.jpg"))
            }
            var p = item.params
            if p.dev == nil { _ = AutoRecipe.apply(to: &p, image: img, style: .natural) }
            var tiles: [(String, CGImage)] = []
            var cur = item.params; cur.frame = .plain
            let o0 = Develop.tone(Develop.geometry(img, cur), cur, auto: [])
            if let cg = Composer.ctx.createCGImage(o0, from: o0.extent) { tiles.append(("Gespeichert: " + (cur.recipe ?? cur.look.rawValue), cg)) }
            for rec in LookRecipe.all {
                var q = p; rec.apply(to: &q); q.frame = .plain
                let o = Develop.tone(Develop.geometry(img, q), q, auto: [])
                if let cg = Composer.ctx.createCGImage(o, from: o.extent) { tiles.append((rec.name, cg)) }
            }
            if let first = tiles.first?.1 {
                let tw: CGFloat = 240, th = tw * CGFloat(first.height) / CGFloat(first.width)
                let cols = 4, rows = (tiles.count + cols - 1) / cols
                let f = UIGraphicsImageRendererFormat(); f.scale = 1
                let sheet = UIGraphicsImageRenderer(size: CGSize(width: CGFloat(cols) * tw, height: CGFloat(rows) * (th + 22)), format: f).image { ctx in
                    UIColor.black.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: CGFloat(cols) * tw, height: CGFloat(rows) * (th + 22)))
                    for (i, t) in tiles.enumerated() {
                        let x = CGFloat(i % cols) * tw, y = CGFloat(i / cols) * (th + 22)
                        UIImage(cgImage: t.1).draw(in: CGRect(x: x + 2, y: y + 2, width: tw - 4, height: th - 4))
                        (t.0 as NSString).draw(at: CGPoint(x: x + 4, y: y + th + 2),
                                               withAttributes: [.font: UIFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: UIColor.white])
                    }
                }
                try? sheet.jpegData(compressionQuality: 0.85)?.write(to: dir.appendingPathComponent("looks-letztes-foto.jpg"))
            }
        }

        let zip = fm.temporaryDirectory.appendingPathComponent(dir.lastPathComponent + ".zip")
        try? fm.removeItem(at: zip)
        do { try fm.zipItem(at: dir, to: zip) } catch { return nil }
        return zip
    }
}

// MARK: Ansichten

/// Kleines HUD oben links im Sucher
struct DevHUD: View {
    @ObservedObject var log = DevLog.shared
    let score: Float?
    let subject: String?

    var body: some View {
        let h = log.hud
        VStack(alignment: .leading, spacing: 2) {
            Text("Sucher \(Int(h.previewFPS)) fps · KI \(Int(h.analysisFPS)) fps · \(Int(h.analysisMS)) ms")
            Text("Führung \(h.guide) · Tracker \(h.trackerConf.map { String(format: "%.2f", $0) } ?? "–")")
            Text("Wertung \(score.map { String(format: "%.2f", $0) } ?? "–") · \(Int(h.scoreMS)) ms · \(subject ?? "–")")
            if let s = h.lastScan {
                Text("Scan \(Int(s.ms)) ms · \(s.subjects.count) Motive · \(s.candidates.count) Kand. · \(s.state)")
            }
            if !h.labels.isEmpty { Text(h.labels).lineLimit(1) }
            Text("RAM \(DevInfo.memoryMB() ?? 0) MB · \(DevInfo.thermal())")
        }
        .font(.system(size: 10, weight: .medium, design: .monospaced))
        .foregroundStyle(.white)
        .padding(6)
        .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
        .allowsHitTesting(false)
    }
}

/// Kandidaten des letzten Scans im Sucher: Motive türkis, Kandidaten weiß, Wahl gelb
struct DevScanOverlay: View {
    @ObservedObject var log = DevLog.shared

    var body: some View {
        GeometryReader { g in
            if let s = log.hud.lastScan, Date().timeIntervalSince(s.time) < 6 {
                ZStack(alignment: .topLeading) {
                    ForEach(Array(s.subjects.enumerated()), id: \.offset) { _, b in
                        Rectangle().stroke(Color.cyan, lineWidth: 1.5)
                            .frame(width: b[2] * g.size.width, height: b[3] * g.size.height)
                            .offset(x: b[0] * g.size.width, y: b[1] * g.size.height)
                    }
                    ForEach(Array(s.candidates.enumerated()), id: \.offset) { _, c in
                        Rectangle().stroke(Color.white.opacity(0.5), lineWidth: 1)
                            .frame(width: c.w * g.size.width, height: c.h * g.size.height)
                            .overlay(alignment: .topLeading) {
                                Text(c.score.map { String(format: "%.2f", $0) } ?? "–")
                                    .font(.system(size: 9, design: .monospaced)).foregroundStyle(.white).padding(2)
                            }
                            .offset(x: c.x * g.size.width, y: c.y * g.size.height)
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// Bereich in den Einstellungen
struct DevSection: View {
    @AppStorage("devMode") private var on = false
    @State private var running = false
    @State private var lines: [DevSelfTest.Line] = []
    @State private var share: URL?

    var body: some View {
        Section {
            Toggle("Entwicklermodus", isOn: $on)
            if on {
                Button(running ? "Selbsttest läuft …" : "Selbsttest starten") {
                    running = true
                    Task {
                        let r = await DevSelfTest.run()
                        await MainActor.run { lines = r; running = false }
                    }
                }
                .disabled(running)
                ForEach(lines) { l in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: l.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(l.ok ? Color.green : Color.red)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(l.name).font(.system(size: 14, weight: .medium))
                            Text(l.detail).font(.system(size: 12, design: .monospaced)).foregroundStyle(Palette.mut)
                        }
                    }
                }
                Button(running ? "Wird gepackt …" : "Diagnose teilen (ZIP)") {
                    running = true
                    Task {
                        let t = lines.isEmpty ? await DevSelfTest.run() : lines
                        let url = await Task.detached { DevExport.make(selfTest: t) }.value
                        await MainActor.run { lines = t; share = url; running = false }
                    }
                }
                .disabled(running)
            }
        } header: { Text("Entwickler") } footer: {
            Text("Zeigt im Sucher Bildraten, Rechenzeiten, Scan-Kandidaten mit Bewertung und den Zustand der KI. Die Diagnose enthält Gerät, Einstellungen, Selbsttest, Protokoll, den letzten Scan mit eingezeichneten Kandidaten und das letzte Foto mit allen Looks. Sie verlässt das Gerät nur, wenn du sie teilst.")
        }
        .sheet(item: Binding(get: { share.map { ShareItem(url: $0) } }, set: { share = $0?.url })) { s in
            ActivityView(items: [s.url])
        }
    }
}
