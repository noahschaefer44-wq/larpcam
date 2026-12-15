import CoreGraphics
import Foundation

/// Eine Pose als Skelett. Seiten sind Bildseiten: l = links im Bild, r = rechts im Bild.
/// Koordinaten in Körperhöhen, Ursprung oben links.
struct Pose: Identifiable, Equatable {
    let id: Int
    let name: String
    let category: String
    let joints: [String: CGPoint]

    static let limbs: [(String, String, String)] = [
        ("lu", "lS", "lE"), ("lf", "lE", "lW"), ("ru", "rS", "rE"), ("rf", "rE", "rW"),
        ("lt", "lH", "lK"), ("ls", "lK", "lA"), ("rt", "rH", "rK"), ("rs", "rK", "rA")
    ]
    static let bones: [(String, String)] = [
        ("head", "neck"), ("neck", "lS"), ("neck", "rS"), ("lS", "lE"), ("lE", "lW"), ("rS", "rE"), ("rE", "rW"),
        ("lS", "lH"), ("rS", "rH"), ("lH", "rH"), ("lH", "lK"), ("lK", "lA"), ("rH", "rK"), ("rK", "rA")
    ]
}

/// Über 200 Posen, zusammengesetzt aus Arm- und Beinhaltungen, jeweils auch gespiegelt
enum PoseLibrary {
    private struct Arm { let name: String; let upper: Double; let fore: Double }
    private struct Leg { let upper: Double; let lower: Double; let scale: Double }
    private struct Legs { let name: String; let category: String; let left: Leg; let right: Leg; let hipY: Double }

    private static let arms: [String: Arm] = [
        "locker": Arm(name: "locker", upper: 8, fore: 4),
        "hüfte": Arm(name: "Hüfte", upper: 40, fore: -80),
        "tasche": Arm(name: "Tasche", upper: 12, fore: -25),
        "winken": Arm(name: "Winken", upper: 100, fore: 165),
        "haar": Arm(name: "Haar", upper: 150, fore: -150),
        "kinn": Arm(name: "Kinn", upper: -10, fore: -170),
        "kopf": Arm(name: "Kopf", upper: 160, fore: -110),
        "verschränkt": Arm(name: "verschränkt", upper: -5, fore: -95),
        "gestreckt": Arm(name: "gestreckt", upper: 80, fore: 80),
        "schulter": Arm(name: "Schulter", upper: 25, fore: -150)
    ]

    private static let armSets: [(String, String, String)] = [
        ("Entspannt", "locker", "locker"),
        ("Hand an der Hüfte", "locker", "hüfte"),
        ("Beide Hände an der Hüfte", "hüfte", "hüfte"),
        ("Hände in den Taschen", "tasche", "tasche"),
        ("Eine Hand in der Tasche", "locker", "tasche"),
        ("Hand im Haar", "locker", "haar"),
        ("Hand am Kinn", "locker", "kinn"),
        ("Winken", "locker", "winken"),
        ("Arme hinter dem Kopf", "kopf", "kopf"),
        ("Arme verschränkt", "verschränkt", "verschränkt"),
        ("Arme ausgebreitet", "gestreckt", "gestreckt"),
        ("Hand an der Schulter", "tasche", "schulter"),
        ("Haar und Hüfte", "hüfte", "haar"),
        ("Winken mit Hand an der Hüfte", "hüfte", "winken")
    ]

    private static let legSets: [Legs] = [
        Legs(name: "gerade", category: "Stehen", left: Leg(upper: 4, lower: 4, scale: 1), right: Leg(upper: 4, lower: 4, scale: 1), hipY: 0.52),
        Legs(name: "Spielbein", category: "Stehen", left: Leg(upper: -6, lower: 8, scale: 1), right: Leg(upper: 3, lower: 3, scale: 1), hipY: 0.52),
        Legs(name: "Beine gekreuzt", category: "Stehen", left: Leg(upper: 2, lower: 2, scale: 1), right: Leg(upper: -14, lower: -12, scale: 1), hipY: 0.52),
        Legs(name: "breiter Stand", category: "Stehen", left: Leg(upper: 14, lower: 12, scale: 1), right: Leg(upper: 14, lower: 12, scale: 1), hipY: 0.52),
        Legs(name: "Schritt", category: "Stehen", left: Leg(upper: -4, lower: 22, scale: 0.95), right: Leg(upper: 18, lower: 6, scale: 1), hipY: 0.52),
        Legs(name: "sitzend", category: "Sitzen", left: Leg(upper: 8, lower: 0, scale: 0.35), right: Leg(upper: 8, lower: 0, scale: 0.35), hipY: 0.56),
        Legs(name: "Beine überschlagen", category: "Sitzen", left: Leg(upper: 6, lower: 0, scale: 0.35), right: Leg(upper: -22, lower: 10, scale: 0.42), hipY: 0.56),
        Legs(name: "Hocke", category: "Hocke", left: Leg(upper: 42, lower: -28, scale: 0.55), right: Leg(upper: 42, lower: -28, scale: 0.55), hipY: 0.5)
    ]

    static let all: [Pose] = {
        var out: [Pose] = []
        var id = 0
        for legs in legSets {
            for (armName, l, r) in armSets {
                for mirrored in [false, true] {
                    let la = arms[mirrored ? r : l]!, ra = arms[mirrored ? l : r]!
                    let ll = mirrored ? legs.right : legs.left, rl = mirrored ? legs.left : legs.right
                    let name = armName + ", " + legs.name + (mirrored ? ", gespiegelt" : "")
                    out.append(Pose(id: id, name: name, category: legs.category,
                                    joints: build(la, ra, ll, rl, hipY: legs.hipY)))
                    id += 1
                }
            }
        }
        return out
    }()

    static var categories: [String] { ["Stehen", "Sitzen", "Hocke"] }

    private static func build(_ la: Arm, _ ra: Arm, _ ll: Leg, _ rl: Leg, hipY: Double) -> [String: CGPoint] {
        func dir(_ deg: Double, _ side: Double) -> CGPoint {
            let a = deg * .pi / 180
            return CGPoint(x: side * sin(a), y: cos(a))
        }
        func add(_ p: CGPoint, _ d: CGPoint, _ k: Double) -> CGPoint { CGPoint(x: p.x + d.x * k, y: p.y + d.y * k) }
        var j: [String: CGPoint] = [:]
        j["head"] = CGPoint(x: 0.5, y: 0.07)
        j["neck"] = CGPoint(x: 0.5, y: 0.16)
        for (side, key, arm, leg) in [(-1.0, "l", la, ll), (1.0, "r", ra, rl)] {
            let s = CGPoint(x: 0.5 + side * 0.105, y: 0.19)
            let e = add(s, dir(arm.upper, side), 0.16)
            let w = add(e, dir(arm.fore, side), 0.15)
            let h = CGPoint(x: 0.5 + side * 0.07, y: hipY)
            let k = add(h, dir(leg.upper, side), 0.23 * leg.scale)
            let a = add(k, dir(leg.lower, side), 0.23)
            j[key + "S"] = s; j[key + "E"] = e; j[key + "W"] = w
            j[key + "H"] = h; j[key + "K"] = k; j[key + "A"] = a
        }
        // Auf Höhe 1 normalisieren
        let ys = j.values.map { $0.y }, xs = j.values.map { $0.x }
        let minY = (ys.min() ?? 0) - 0.04, maxY = ys.max() ?? 1
        let cx = ((xs.min() ?? 0) + (xs.max() ?? 1)) / 2
        let hgt = max(0.1, maxY - minY)
        return j.mapValues { CGPoint(x: 0.5 + ($0.x - cx) / hgt, y: ($0.y - minY) / hgt) }
    }
}

/// Vergleicht die live erkannte Körperhaltung mit der Zielpose über die Winkel der Gliedmaßen
enum PoseMatcher {
    struct Result: Equatable {
        var score: Double
        var ok: Set<String>
    }

    /// `live` nutzt Vision-Namen aus Sicht der Person (LS = linke Schulter der Person)
    static func match(_ pose: Pose, live: [String: CGPoint]) -> Result? {
        guard let ls = live["LS"], let rs = live["RS"] else { return nil }
        // Linke Bildseite bestimmen: die Schulter mit dem kleineren x
        let personLeftIsImageLeft = ls.x < rs.x
        func img(_ side: String, _ part: String) -> CGPoint? {
            let personSide = (side == "l") == personLeftIsImageLeft ? "L" : "R"
            return live[personSide + part]
        }
        var diffs: [Double] = []
        var ok = Set<String>()
        for (limb, a, b) in Pose.limbs {
            guard let ta = pose.joints[a], let tb = pose.joints[b],
                  let la = img(String(a.prefix(1)), String(a.suffix(1))),
                  let lb = img(String(b.prefix(1)), String(b.suffix(1))) else { continue }
            let t = atan2(Double(tb.x - ta.x), Double(tb.y - ta.y))
            let l = atan2(Double(lb.x - la.x), Double(lb.y - la.y))
            var d = abs(t - l) * 180 / .pi
            if d > 180 { d = 360 - d }
            diffs.append(d)
            if d < 15 { ok.insert(limb) }
        }
        guard diffs.count >= 4 else { return nil }
        let mean = diffs.reduce(0, +) / Double(diffs.count)
        return Result(score: max(0, min(1, 1 - mean / 50)), ok: ok)
    }
}
