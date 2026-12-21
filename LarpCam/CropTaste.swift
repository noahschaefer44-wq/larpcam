import CoreGraphics
import Foundation

/// Lernt deinen Geschmack beim Zuschnitt. Zu jeder GAIC-Wertung kommt ein kleiner Bonus aus wenigen
/// verständlichen Merkmalen (Zoom, Lage, wie viel Bild das Motiv füllt, Drittel, Kopfraum).
/// Jede Korrektur ist ein Vergleich „dieser Ausschnitt statt jenem“; daraus lernt ein paarweises
/// logistisches Modell (wie RankNet) auf dem Gerät. Der Bonus ist begrenzt, GAIC bleibt die Basis.
enum CropTaste {
    private static let key = "cropTaste"
    static let names = ["Zoom", "Abstand Mitte waagrecht", "Abstand Mitte senkrecht", "Motiv füllt", "Motiv auf Drittel", "Kopfraum"]
    private static let lock = NSLock()

    static var weights: [Double] {
        get { (UserDefaults.standard.array(forKey: key) as? [Double]).flatMap { $0.count == names.count ? $0 : nil } ?? Array(repeating: 0, count: names.count) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
    static var examples: Int {
        get { UserDefaults.standard.integer(forKey: key + "N") }
        set { UserDefaults.standard.set(newValue, forKey: key + "N") }
    }

    static func features(_ c: CGRect, subject s: CGRect?) -> [Double] {
        let zoom = Double(1 / max(c.width, c.height)) - 1
        var f = [zoom, Double(abs(c.midX - 0.5)) * 2, Double(abs(c.midY - 0.5)) * 2, 0, 0, 0]
        if let s, c.width > 0, c.height > 0 {
            f[3] = Double((s.width * s.height) / (c.width * c.height))
            let cx = (s.midX - c.minX) / c.width, cy = (s.midY - c.minY) / c.height
            f[4] = 1 - Double(min(abs(cx - 1 / 3), abs(cx - 2 / 3), abs(cx - 0.5)) * 3)
            f[5] = Double((s.minY - c.minY) / c.height)
            _ = cy
        }
        return f
    }

    /// Bonus in GAIC-Einheiten, höchstens ±0,25
    static func bonus(_ c: CGRect, subject: CGRect?) -> Float {
        let w = weights
        guard examples > 0 else { return 0 }
        let v = zip(w, features(c, subject: subject)).map { $0 * $1 }.reduce(0, +)
        return Float(max(-0.25, min(0.25, v)))
    }

    /// Der Mensch hat `chosen` statt `other` genommen
    static func learn(chosen: CGRect, over other: CGRect, subject: CGRect?, strength: Double = 1) {
        guard chosen != other else { return }
        lock.lock(); defer { lock.unlock() }
        let a = features(chosen, subject: subject), b = features(other, subject: subject)
        var w = weights
        let diff = zip(a, b).map { $0 - $1 }
        let margin = zip(w, diff).map { $0 * $1 }.reduce(0, +)
        let p = 1 / (1 + exp(-margin * 8))        // Wahrscheinlichkeit, dass das Modell schon richtig liegt
        let lr = 0.04 * strength
        for i in w.indices { w[i] = max(-0.6, min(0.6, w[i] + lr * (1 - p) * diff[i] - 0.002 * w[i])) }
        weights = w
        examples += 1
        DevLog.shared.log("geschmack", "gelernt (\(examples) Beispiele): " + zip(names, w).map { "\($0) \(String(format: "%+.2f", $1))" }.joined(separator: ", "))
    }

    static func reset() { weights = Array(repeating: 0, count: names.count); examples = 0 }
}
