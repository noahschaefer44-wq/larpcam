import CoreImage
import QuartzCore
import Vision
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Wie die Hinweise klingen
enum HintStyle: String, CaseIterable, Identifiable {
    case short = "Kurz", reason = "Mit Grund", teacher = "Fotolehrer"
    var id: String { rawValue }
}

/// Das Zusammenspiel beim Scan:
/// Apples Motiv-Erkennung weiß, *was* im Bild ist. GAIC bewertet, *wie* man es ausschneidet.
/// Regeln sorgen dafür, dass kein Gesicht und kein Motiv angeschnitten wird.
/// Apple Intelligence wählt das Hauptmotiv, schreibt den Hinweis und schlägt eine Stimmung vor.
/// Bei Uneinigkeit entscheiden die Regeln: Apple Intelligence gewinnt, solange ihr Ausschnitt
/// laut GAIC nicht deutlich schlechter ist als der beste.
enum ScanBrain {
    struct Subject {
        var box: CGRect
        var kind: SceneInfo.Kind
        var name: String?
        /// 0 fern … 1 nah, aus dem Tiefenmodell
        var near: Double?
    }

    struct Candidate {
        var rect: CGRect
        var score: Float
        var subject: Int?
    }

    struct Decision {
        var frame: CGRect?          // nil = Bild passt schon
        var subject: Int?
        var candidates: [Candidate]
        var full: Float
        var spread: Float
        var gaicMS: Double
        var hint: String?
        var look: String?
        var aiMS: Double?
        var aiNote: String?
    }

    /// Anteil der Motivbox im Ausschnitt
    static func inside(_ c: CGRect, _ b: CGRect) -> CGFloat {
        let i = c.intersection(b)
        return i.isNull ? 0 : (i.width * i.height) / max(b.width * b.height, 0.0001)
    }

    /// GAIC-Bewertung aller Ausschnitte mit den Regeln. Mehrere Bilder werden gemittelt, damit ein
    /// kurzes Wackeln den Vorschlag nicht kippt. Dazu: dein gelernter Geschmack und die Horizont-Regel.
    static func rank(_ image: CIImage, features: [GAIC.Features], subjects: [Subject], avoid: [CGRect] = [],
                     photographer: Photographer = Photographer.all[0]) -> (cands: [Candidate], full: Float, spread: Float, ms: Double)? {
        let t0 = CACurrentMediaTime()
        let ar = image.extent.width / max(image.extent.height, 1)
        // gleiches Seitenverhältnis wie der Sucher: ganzes Bild bis gut doppelter Zoom
        let rects = GAIC.anchors(aspect: ar, imageAspect: ar, steps: 9, minEdge: 0.45, positions: 6)
        var sum = [Float](repeating: 0, count: rects.count)
        var used = 0
        for F in features.suffix(2) {
            guard let sc = GAIC.shared.score(F, crops: rects) else { continue }
            for i in sum.indices { sum[i] += sc[i] }
            used += 1
        }
        guard used > 0 else { return nil }
        let scores = sum.map { $0 / Float(used) }
        let full = scores[0]
        let mean = scores.reduce(0, +) / Float(scores.count)
        let spread = max(0.01, (scores.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Float(scores.count)).squareRoot())
        let horizon = horizonRow(image)
        var out: [Candidate] = []
        for (r, s) in zip(rects, scores) {
            var ok = true
            var keeps: [Int] = []
            for (i, sub) in subjects.enumerated() {
                let k = inside(r, sub.box)
                if k >= 0.9 {
                    let cx = (sub.box.midX - r.minX) / r.width, cy = (sub.box.midY - r.minY) / r.height
                    if cx > 0.15 && cx < 0.85 && cy > 0.12 && cy < 0.88 { keeps.append(i) }
                } else if k > 0.15 && sub.kind != .object {
                    ok = false   // nie Gesichter oder Menschen anschneiden
                }
            }
            guard ok else { continue }
            if !subjects.isEmpty && keeps.isEmpty && r.width < 0.999 { continue }
            // Serie: schon fotografierte Rahmen nicht noch einmal vorschlagen
            if avoid.contains(where: { SceneAnalyzer.iou($0, r) > 0.55 }) { continue }
            // Hauptmotiv dieses Ausschnitts: Menschen vor Objekten, dann nah und groß
            let main = keeps.max { a, b in weight(subjects[a]) < weight(subjects[b]) }
            var total = s + CropTaste.bonus(r, subject: main.map { subjects[$0].box }) * max(1, spread / 0.1)
            total += photographer.bonus(r, subject: main.map { subjects[$0].box }) * spread
            if let h = horizon {
                // Horizont nicht durch die Mitte, lieber auf ein Drittel
                let y = (h - r.minY) / r.height
                if y > 0.43 && y < 0.57 { total -= 0.35 * spread }
                if abs(y - 1 / 3) < 0.05 || abs(y - 2 / 3) < 0.05 { total += 0.15 * spread }
            }
            out.append(Candidate(rect: r, score: total, subject: main))
        }
        if horizon != nil { DevLog.shared.log("regel", "Horizont bei \(String(format: "%.2f", horizon!)) der Höhe") }
        return (out, full, spread, (CACurrentMediaTime() - t0) * 1000)
    }

    private static func weight(_ s: Subject) -> Double {
        (s.kind == .object ? 0 : 2) + Double(s.box.width * s.box.height) * 2 + (s.near ?? 0.5)
    }

    /// Durchgehende waagrechte Kante (Horizont, Tischkante, Ufer), Höhe 0…1 von oben, sonst nil
    static func horizonRow(_ image: CIImage) -> CGFloat? {
        let w = 48, h = 64
        let e = image.extent
        let small = Composer.origin(image).transformed(by: CGAffineTransform(scaleX: CGFloat(w) / e.width, y: CGFloat(h) / e.height))
        var px = [UInt8](repeating: 0, count: w * h)
        Composer.ctx.render(small, toBitmap: &px, rowBytes: w, bounds: CGRect(x: 0, y: 0, width: w, height: h),
                            format: .L8, colorSpace: CGColorSpaceCreateDeviceGray())
        var best: (Int, Double)?
        for y in 6..<(h - 7) {
            var sum = 0.0, pos = 0, neg = 0
            for x in 0..<w {
                // Zeilen im Bitmap: CIImage hat den Ursprung unten, gerendert wird von oben
                let d = Double(px[(y + 1) * w + x]) - Double(px[y * w + x])
                sum += abs(d)
                if d > 4 { pos += 1 } else if d < -4 { neg += 1 }
            }
            let consistent = Double(max(pos, neg)) / Double(w)
            let strength = sum / Double(w) / 255
            if consistent > 0.75 && strength > 0.05, strength > (best?.1 ?? 0) { best = (y, strength) }
        }
        guard let b = best else { return nil }
        return (CGFloat(b.0) + 0.5) / CGFloat(h)
    }

    /// Nähe der Motive aus dem Tiefenmodell (hell = nah)
    static func depth(_ subjects: inout [Subject], in image: CIImage) {
        guard !subjects.isEmpty, let d = ModelKit.shared.depth(image) else { return }
        let w = 32, h = 32
        let e = d.extent
        let small = Composer.origin(d).transformed(by: CGAffineTransform(scaleX: CGFloat(w) / e.width, y: CGFloat(h) / e.height))
        var px = [UInt8](repeating: 0, count: w * h)
        Composer.ctx.render(small, toBitmap: &px, rowBytes: w, bounds: CGRect(x: 0, y: 0, width: w, height: h),
                            format: .L8, colorSpace: CGColorSpaceCreateDeviceGray())
        for i in subjects.indices {
            let b = subjects[i].box
            var sum = 0.0, n = 0.0
            for y in Int(b.minY * CGFloat(h))..<max(Int(b.minY * CGFloat(h)) + 1, Int(b.maxY * CGFloat(h))) where y >= 0 && y < h {
                for x in Int(b.minX * CGFloat(w))..<max(Int(b.minX * CGFloat(w)) + 1, Int(b.maxX * CGFloat(w))) where x >= 0 && x < w {
                    sum += Double(px[y * w + x]); n += 1
                }
            }
            if n > 0 { subjects[i].near = sum / n / 255 }
        }
    }

    /// Entscheidung ohne Apple Intelligence
    static func decide(_ ranked: (cands: [Candidate], full: Float, spread: Float, ms: Double), preferred: Int?) -> Decision {
        let best = ranked.cands.max { $0.score < $1.score }
        var pick = best
        var note: String?
        if let p = preferred, let mine = ranked.cands.filter({ $0.subject == p }).max(by: { $0.score < $1.score }), let b = best {
            // Regel: das gewünschte Motiv gewinnt, solange es höchstens eine halbe Streuung schlechter ist
            if mine.score >= b.score - 0.5 * ranked.spread {
                pick = mine
                note = "Hauptmotiv der KI übernommen (\(String(format: "%.2f", mine.score)) gegen bestes \(String(format: "%.2f", b.score)))"
            } else {
                note = "Hauptmotiv der KI verworfen, Ausschnitt zu schwach (\(String(format: "%.2f", mine.score)) gegen \(String(format: "%.2f", b.score)))"
            }
        }
        var frame: CGRect?
        if let p = pick, p.rect.width < 0.999, p.score > ranked.full + max(0.05, 0.35 * ranked.spread) {
            frame = p.rect
        }
        return Decision(frame: frame, subject: pick?.subject, candidates: ranked.cands, full: ranked.full, spread: ranked.spread,
                        gaicMS: ranked.ms, hint: nil, look: nil, aiMS: nil, aiNote: note)
    }

    /// Kann die Meinung der KI den Rahmen noch ändern? Nur wenn ein anderes Motiv fast so gut abschneidet.
    /// Sonst muss der Scan nicht auf sie warten, ihr Hinweis kommt dann nach.
    static func contested(_ ranked: (cands: [Candidate], full: Float, spread: Float, ms: Double)) -> Bool {
        guard let best = ranked.cands.max(by: { $0.score < $1.score }) else { return false }
        return ranked.cands.contains { $0.subject != nil && $0.subject != best.subject && $0.score >= best.score - 0.5 * ranked.spread }
    }

    /// Weitere gute Rahmen, die sich vom gewählten deutlich unterscheiden
    static func variants(_ ranked: (cands: [Candidate], full: Float, spread: Float, ms: Double), chosen: CGRect, limit: Int = 2) -> [Candidate] {
        var out: [Candidate] = []
        for c in ranked.cands.sorted(by: { $0.score > $1.score }) {
            guard c.score > ranked.full, c.rect.width < 0.999 else { continue }
            if SceneAnalyzer.iou(c.rect, chosen) > 0.55 || out.contains(where: { SceneAnalyzer.iou($0.rect, c.rect) > 0.55 }) { continue }
            out.append(c)
            if out.count == limit { break }
        }
        return out
    }

    /// Hinweis ohne Sprachmodell, aus Geometrie und Motivname
    static func fallbackHint(frame: CGRect?, subject: Subject?, style: HintStyle) -> String? {
        guard let f = frame else { return nil }
        let name = subject?.name ?? (subject?.kind == .object || subject == nil ? "Motiv" : "Person")
        let zoom = 1 / max(f.width, f.height)
        let dx = f.midX - 0.5
        let move = abs(dx) > 0.12 ? (dx > 0 ? "nach rechts" : "nach links") : nil
        switch style {
        case .short:
            return zoom > 1.15 ? "\(name): näher ran" : "\(name) \(move ?? "mittiger")"
        case .reason:
            return zoom > 1.15 ? "\(name): näher ran, der Rand lenkt ab" : "\(name) \(move ?? "mittiger"), für mehr Ruhe"
        case .teacher:
            return zoom > 1.15
                ? "\(name): näher ran. Ein Motiv, das das Bild füllt, wirkt stärker, leere Ränder nehmen ihm Kraft."
                : "\(name) \(move ?? "mittiger"). Ein ausgewogener Rand lässt das Motiv atmen."
        }
    }

    /// Namen der Motive über die Bildklassifikation ihres Ausschnitts
    static func name(_ subjects: inout [Subject], in image: CIImage) {
        for i in subjects.indices {
            if subjects[i].kind != .object { subjects[i].name = "Person"; continue }
            let b = subjects[i].box.insetBy(dx: -subjects[i].box.width * 0.1, dy: -subjects[i].box.height * 0.1)
                .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            let crop = Composer.crop(image, b)
            let req = VNClassifyImageRequest()
            try? VNImageRequestHandler(ciImage: crop, options: [:]).perform([req])
            subjects[i].name = SubjectNames.best(req.results ?? [])
        }
    }

    static func positionWords(_ b: CGRect) -> String {
        let h = b.midX < 0.36 ? "links" : (b.midX > 0.64 ? "rechts" : "mittig")
        let v = b.midY < 0.36 ? "oben" : (b.midY > 0.64 ? "unten" : "")
        return v.isEmpty ? h : "\(v) \(h)"
    }
}

// MARK: Apple Intelligence

#if canImport(FoundationModels)
@available(iOS 26.0, *)
@Generable
struct ScanAdvice {
    @Guide(description: "Nummer des Hauptmotivs aus der Liste, um das es im Foto gehen soll")
    var hauptmotiv: Int
    @Guide(description: "Ein Satz auf Deutsch, was der Fotograf jetzt tun soll, ohne Anführungszeichen")
    var hinweis: String
    @Guide(description: "Look, der zur Stimmung der Szene passt", .anyOf(["Natur", "Honig", "Terra", "Archiv", "Hafen", "Dämmer", "Kino", "Album", "Sofort", "Klar", "Nacht", "Mono", "Silber", "Presse", "Rauch"]))
    var look: String
}
#endif

enum ScanAdvisor {
    static var available: Bool { PromptOptimizer.languageModelAvailable }

    static func prewarm() {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *), available {
            Task.detached { _ = session(); }
        }
        #endif
    }

    #if canImport(FoundationModels)
    @available(iOS 26.0, *)
    private static func session() -> LanguageModelSession {
        LanguageModelSession(instructions: """
        Du bist ein erfahrener Fotograf, der neben jemandem steht und beim Fotografieren hilft. \
        Du bekommst eine Liste der Motive im Sucher mit Lage und Größe, die Szenen-Begriffe und, \
        welcher Ausschnitt laut einem Bewertungsnetz am besten ist. \
        Entscheide, welches Motiv das eigentliche ist: das, was ein Mensch hier fotografieren wollen würde. \
        Ablenkungen am Rand sind selten das Motiv. Menschen gehen meist vor Dingen. \
        Antworte knapp, freundlich und auf Deutsch, ohne Fachjargon.
        """)
    }
    #endif

    struct Answer { var subject: Int?; var hint: String?; var look: String?; var ms: Double }

    /// Fragt das Sprachmodell auf dem Gerät. Wartet höchstens `timeout` Sekunden.
    static func ask(subjects: [ScanBrain.Subject], labels: [String], best: ScanBrain.Candidate?, full: Float,
                    style: HintStyle, timeout: Double = 2.5, late: ((Answer) -> Void)? = nil) -> Answer? {
        #if canImport(FoundationModels)
        guard #available(iOS 26.0, *), available, !subjects.isEmpty else { return nil }
        var lines: [String] = []
        for (i, s) in subjects.enumerated() {
            let size = Int((s.box.width * s.box.height * 100).rounded())
            let kind = s.kind == .object ? (s.name ?? "Objekt") : "Person"
            let depthWord = s.near.map { $0 > 0.66 ? ", vorne" : ($0 < 0.33 ? ", hinten" : ", Mitte") } ?? ""
            lines.append("\(i): \(kind), \(ScanBrain.positionWords(s.box)), \(size) % der Bildfläche\(depthWord)")
        }
        var bestText = "Das ganze Bild ist laut Bewertung schon gut."
        if let b = best, b.rect.width < 0.999 {
            let zoom = String(format: "%.1f", 1 / max(b.rect.width, b.rect.height))
            bestText = "Bester Ausschnitt: \(zoom)-fach näher, Mitte \(ScanBrain.positionWords(b.rect))" +
                (b.subject.map { ", rund um Motiv \($0)" } ?? "")
        }
        let length: String
        switch style {
        case .short: length = "höchstens 5 Wörter"
        case .reason: length = "höchstens 11 Wörter, mit einem kurzen Grund"
        case .teacher: length = "höchstens 24 Wörter, nenne die Bildregel dahinter wie ein Fotolehrer"
        }
        let prompt = """
        Motive:
        \(lines.joined(separator: "\n"))
        Szene: \(labels.prefix(6).joined(separator: ", "))
        \(bestText)
        Hinweis: \(length).
        """
        final class Box: @unchecked Sendable { var a: Answer?; var timedOut = false; let lock = NSLock() }
        let box = Box()
        let sem = DispatchSemaphore(value: 0)
        let t0 = CACurrentMediaTime()
        Task.detached {
            do {
                let r = try await session().respond(to: prompt, generating: ScanAdvice.self)
                let c = r.content
                let idx = (0..<subjects.count).contains(c.hauptmotiv) ? c.hauptmotiv : nil
                let a = Answer(subject: idx, hint: c.hinweis.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "\"„“")),
                               look: c.look, ms: (CACurrentMediaTime() - t0) * 1000)
                box.lock.lock()
                let tooLate = box.timedOut
                box.a = a
                box.lock.unlock()
                if tooLate { late?(a) }
            } catch {
                DevLog.shared.log("ki", "Apple Intelligence Fehler: \(error)")
            }
            sem.signal()
        }
        if sem.wait(timeout: .now() + timeout) == .timedOut {
            box.lock.lock(); box.timedOut = true; let a = box.a; box.lock.unlock()
            if a == nil { DevLog.shared.log("ki", timeout > 0 ? "Apple Intelligence braucht länger als \(timeout) s, Rahmen kommt ohne sie" : "Motiv eindeutig, Hinweis von Apple Intelligence kommt nach") }
            return a
        }
        return box.a
        #else
        return nil
        #endif
    }
}
