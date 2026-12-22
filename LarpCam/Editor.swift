import UIKit
import CoreImage
import Photos
import Vision

struct AutoReport: Equatable {
    var before: Float?
    var after: Float?
    var tried = 0
    var exposure = ExposureAdvice()
    var model = Aesthetics.modelName
    var recipe: AutoRecipe.Result?
    var beforeRecipe: EditParams?
}

/// KI-Auswertung nach der Aufnahme: Horizont, bester Ausschnitt nach Ästhetik-Modell,
/// automatische Licht- und Farbkorrektur nur, wenn sie das Bild besser macht
enum AutoEdit {
    static func analyze(_ source: CIImage, _ start: EditParams) async -> (EditParams, AutoReport) {
        let t0 = CACurrentMediaTime()
        defer { DevLog.shared.log("edit", "Analyse fertig in \(Int((CACurrentMediaTime() - t0) * 1000)) ms") }
        var p = start
        var report = AutoReport()
        let small = Composer.fixed(source, maxSide: 1024)
        report.exposure = ExposureMeter.measure(small)

        // Horizont auf dem bereits entzerrten Bild
        var probe = p
        probe.crop = Composer.full
        probe.straighten = 0
        let angle = horizon(Develop.geometry(small, probe))
        p.straighten = -Double(angle) * 180 / .pi

        // Ausschnitt: Raster-Anker vorsortiert, die KI entscheidet
        probe = p
        probe.crop = Composer.full
        let base = Composer.fixed(Develop.geometry(small, probe), maxSide: 1024)
        var cands: [(CGRect, CGFloat)] = [(Composer.full, 0)]
        if !GAIC.shared.available, let info = SceneAnalyzer.analyze(base, pose: true) {
            cands = CropEngine.ranked(info, limit: 14).map { ($0, CropEngine.score($0, info)) }
            if !cands.contains(where: { $0.0 == Composer.full }) {
                cands.append((Composer.full, CropEngine.score(Composer.full, info)))
            }
        }
        // Nur zuschneiden, wenn es deutlich besser wird und genug Bild bleibt.
        // Ein Rahmen aus dem Scan hat Vorrang, der Fotograf hat ihn schon bestätigt.
        let ruleMax = cands.map { $0.1 }.max() ?? 0
        var best = Composer.full
        var bestScore: Float = -10
        var fullScore: Float = -10
        let info = SceneAnalyzer.analyze(base, pose: true)
        if start.crop == Composer.full, GAIC.shared.available, let F = GAIC.shared.features(base) {
            // GAIC bewertet Ausschnitte im Seitenverhältnis des Fotos. Mutig: bis gut doppelter Zoom,
            // genommen wird, was klar besser ist als das ganze Bild. Gesichter und Menschen nie anschneiden.
            let ar = base.extent.width / max(base.extent.height, 1)
            let rects = GAIC.anchors(aspect: ar, imageAspect: ar, steps: 11, minEdge: 0.5, positions: 9)
            if let scores = GAIC.shared.score(F, crops: rects) {
                let full = scores[0]
                let mean = scores.reduce(0, +) / Float(scores.count)
                let spread = max(0.01, (scores.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Float(scores.count)).squareRoot())
                var bestI = 0
                for (i, r) in rects.enumerated() {
                    if let s = info, s.kind != .object {
                        let k = ScanBrain.inside(r, s.box)
                        if k < 0.95 { continue }
                    } else if let s = info, ScanBrain.inside(r, s.box) < 0.85 { continue }
                    if scores[i] + CropTaste.bonus(r, subject: info?.box) > scores[bestI] + CropTaste.bonus(rects[bestI], subject: info?.box) { bestI = i }
                }
                let gain = scores[bestI] - full
                best = gain > max(0.06, 0.5 * spread) ? rects[bestI] : Composer.full
                p.crop = best
                DevLog.shared.log("crop", "GAIC \(rects.count) Ausschnitte, ganzes Bild \(String(format: "%.2f", full)), bester \(String(format: "%.2f", scores[bestI])) (+\(String(format: "%.2f", gain)), Streuung \(String(format: "%.2f", spread))), gewählt \(best == Composer.full ? "ganzes Bild" : "Zuschnitt")")
            }
        } else if start.crop == Composer.full {
            for (c, rule) in cands {
                let a = await Aesthetics.score(Composer.crop(base, c)) ?? -1
                let total = a + Float(max(-2, rule - ruleMax)) * 0.15
                if c == Composer.full { fullScore = total }
                guard c == Composer.full || c.width * c.height >= 0.5 else { continue }
                if total > bestScore { bestScore = total; best = c }
            }
            if best != Composer.full && bestScore < fullScore + 0.25 { best = Composer.full }
            p.crop = best
            DevLog.shared.log("crop", "\(cands.count) Ausschnitte, voll \(String(format: "%.2f", fullScore)), bester \(String(format: "%.2f", bestScore)), gewählt \(best == Composer.full ? "ganzes Bild" : "\(best)")")
        }
        report.tried = cands.count
        // Entwickeln: Grundkorrektur und Look passend zum Motiv. Ersetzt Apples Auto-Korrektur, also gar nicht erst vergleichen.
        if AppSettings.shared.autoEdit {
            p.auto = false
            report.beforeRecipe = p
            report.recipe = AutoRecipe.apply(to: &p, image: Develop.geometry(small, p), style: AppSettings.shared.editStyle)
            return (p, report)
        }
        report.before = await Aesthetics.score(Develop.geometry(small, start))

        // Auto-Korrektur behalten, wenn sie die Bewertung nicht verschlechtert
        let cropped = Develop.geometry(small, p)
        let filters = cropped.autoAdjustmentFilters(options: [.redEye: false])
        var withAuto = p; withAuto.auto = true
        var without = p; without.auto = false
        let sA = await Aesthetics.score(Develop.tone(cropped, withAuto, auto: filters))
        let sB = await Aesthetics.score(Develop.tone(cropped, without, auto: []))
        if let a = sA, let b = sB, a < b - 0.03 {
            p.auto = false
            report.after = b
        } else {
            p.auto = true
            report.after = sA ?? sB
        }
        return (p, report)
    }

    static func horizon(_ image: CIImage) -> CGFloat {
        let req = VNDetectHorizonRequest()
        let handler = VNImageRequestHandler(ciImage: image, options: [:])
        do { try handler.perform([req]) } catch { return 0 }
        guard let a = req.results?.first?.angle else { return 0 }
        let deg = abs(a) * 180 / .pi
        return deg >= 0.6 && deg <= 15 ? a : 0
    }

    static func saveToPhotos(_ data: Data, name: String? = nil, done: @escaping (Bool) -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async { done(false) }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                let o = PHAssetResourceCreationOptions()
                if let name { o.originalFilename = name + ".jpg" }
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: o)
            }) { ok, _ in
                DispatchQueue.main.async { done(ok) }
            }
        }
    }
}
