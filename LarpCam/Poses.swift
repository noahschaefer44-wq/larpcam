import CoreGraphics
import Foundation

/// Eine Pose als Skelett. Seiten sind Bildseiten: l = links im Bild, r = rechts im Bild.
/// Koordinaten in Körperhöhen, Ursprung oben links.
struct Pose: Identifiable, Equatable {
    let id: Int
    let name: String
    let role: String
    let joints: [String: CGPoint]
    /// Einzeln, Paare oder Freunde
    var group: String = "Einzeln"
    /// Sie, Er (bei Einzelposen)
    var audience: Set<String> = ["Sie", "Er"]
    /// Stehend, Sitzend, Gehend, Nahaufnahmen
    var postures: Set<String> = ["Stehend"]
    /// weitere Personen derselben Pose, gleiche Koordinaten wie `joints`
    var others: [[String: CGPoint]] = []

    var figures: [[String: CGPoint]] { [joints] + others }

    /// Alle Figuren so in eine Fläche legen, dass sie hineinpassen
    func layout(in size: CGSize, fill: CGFloat = 0.88) -> (figures: [[String: CGPoint]], h: CGFloat) {
        let pts = figures.flatMap { $0.values }
        let minX = (pts.map(\.x).min() ?? 0) - 0.08, maxX = (pts.map(\.x).max() ?? 1) + 0.08
        let minY = (pts.map(\.y).min() ?? 0) - 0.07, maxY = (pts.map(\.y).max() ?? 1) + 0.03
        let w = maxX - minX, hgt = maxY - minY
        let k = min(size.height * fill / hgt, size.width * 0.94 / w)
        let ox = size.width / 2 - (minX + w / 2) * k
        let oy = size.height / 2 - (minY + hgt / 2) * k
        return (figures.map { $0.mapValues { CGPoint(x: ox + $0.x * k, y: oy + $0.y * k) } }, k)
    }

    static let limbs: [(String, String, String)] = [
        ("lu", "lS", "lE"), ("lf", "lE", "lW"), ("ru", "rS", "rE"), ("rf", "rE", "rW"),
        ("lt", "lH", "lK"), ("ls", "lK", "lA"), ("rt", "rH", "rK"), ("rs", "rK", "rA")
    ]
}

/// Rollen statt Posen: jede Pose einzeln gestaltet, sortiert nach Figuren, jeweils auch gespiegelt
enum PoseLibrary {
    /// Winkel in Grad, 0 = senkrecht nach unten, positiv = vom Körper weg. Längen als Faktor.
    private struct Limb {
        var a: Double, b: Double, la = 1.0, lb = 1.0
        init(_ a: Double, _ b: Double, _ la: Double = 1, _ lb: Double = 1) { self.a = a; self.b = b; self.la = la; self.lb = lb }
    }
    private struct Spec {
        let name: String, role: String
        var lArm: Limb, rArm: Limb, lLeg: Limb, rLeg: Limb
        var lean = 0.0, head = 0.0, drop = 0.0, shoulders = 1.0
        var postures: Set<String> = []
        var audience: Set<String> = ["Sie", "Er"]
    }

    /// Mehrere Personen: jede Figur mit Versatz in Körperhöhen und Größe
    private struct Group {
        let name: String, group: String, role: String
        var people: [(Spec, Double, Double)]
        var postures: Set<String>
    }

    // Arme
    private static let loose = Limb(8, 4), hip = Limb(40, -80), pocket = Limb(12, -25), wave = Limb(100, 165)
    private static let hair = Limb(150, -150), chin = Limb(-10, -170, 0.9, 1), crossed = Limb(-5, -95, 1, 0.9)
    private static let wide = Limb(80, 80), shoulder = Limb(25, -150), up = Limb(176, 178), vUp = Limb(150, 155)
    private static let flex = Limb(95, 178), behindHead = Limb(160, -110), down = Limb(35, 35)
    // Beine
    private static let straight = Limb(4, 4), relaxed = Limb(-6, 8), cross = Limb(-14, -12), stance = Limb(14, 12)
    private static let stepFwd = Limb(18, 6), stepBack = Limb(-4, 22, 1, 0.95), seated = Limb(8, 0, 0.35, 1)
    private static let crouch = Limb(42, -28, 0.55, 1), tuck = Limb(12, 150, 1, 0.5)

    private static let specs: [Spec] = [
        // Model
        Spec(name: "Hand an der Hüfte", role: "Model", lArm: loose, rArm: hip, lLeg: relaxed, rLeg: straight, lean: 3),
        Spec(name: "Beide Hände an der Hüfte", role: "Model", lArm: hip, rArm: hip, lLeg: Limb(8, 6), rLeg: Limb(8, 6)),
        Spec(name: "Hand im Haar", role: "Model", lArm: loose, rArm: hair, lLeg: relaxed, rLeg: straight, head: 8),
        Spec(name: "Haare zurück", role: "Model", lArm: Limb(140, -160), rArm: hair, lLeg: straight, rLeg: relaxed, head: -6),
        Spec(name: "Lässig gekreuzt", role: "Model", lArm: pocket, rArm: loose, lLeg: straight, rLeg: cross, lean: -4),
        Spec(name: "Blick über die Schulter", role: "Model", lArm: Limb(20, 10), rArm: Limb(-15, -20), lLeg: relaxed, rLeg: straight,
             lean: 8, head: 15, shoulders: 0.6),
        // Rockstar
        Spec(name: "Faust hoch", role: "Rockstar", lArm: loose, rArm: Limb(165, 175), lLeg: stance, rLeg: stance),
        Spec(name: "Luftgitarre", role: "Rockstar", lArm: Limb(-30, -95, 1, 0.9), rArm: Limb(35, -60), lLeg: Limb(18, 14), rLeg: Limb(18, 14),
             lean: -6, head: 10),
        Spec(name: "Mikro", role: "Rockstar", lArm: Limb(60, 70), rArm: Limb(-20, -165, 0.9, 1), lLeg: stepBack, rLeg: stepFwd, head: -8),
        Spec(name: "Rock-Sprung", role: "Rockstar", lArm: vUp, rArm: vUp, lLeg: Limb(15, 70, 1, 0.6), rLeg: Limb(15, 70, 1, 0.6), drop: -0.08),
        // Superheld
        Spec(name: "Heldenstand", role: "Superheld", lArm: Limb(45, -85), rArm: Limb(45, -85), lLeg: Limb(16, 12), rLeg: Limb(16, 12), head: -3),
        Spec(name: "Superhelden-Landung", role: "Superheld", lArm: Limb(-5, 0, 1, 1.05), rArm: Limb(70, 60), lLeg: Limb(35, -25, 0.6, 1),
             rLeg: Limb(-5, 80, 0.5, 0.6), lean: 6, drop: 0.2),
        Spec(name: "Abflug", role: "Superheld", lArm: Limb(15, 5), rArm: up, lLeg: straight, rLeg: Limb(-20, 30, 0.6, 1)),
        Spec(name: "Power-Pose", role: "Superheld", lArm: flex, rArm: flex, lLeg: stance, rLeg: stance),
        // Detektiv
        Spec(name: "Hand am Kinn", role: "Detektiv", lArm: crossed, rArm: chin, lLeg: relaxed, rLeg: straight, head: 6),
        Spec(name: "Arme verschränkt", role: "Detektiv", lArm: crossed, rArm: crossed, lLeg: straight, rLeg: straight, head: -4),
        Spec(name: "Lupe", role: "Detektiv", lArm: pocket, rArm: Limb(60, 100), lLeg: stepBack, rLeg: stepFwd, lean: 8, head: 10),
        Spec(name: "An die Wand gelehnt", role: "Detektiv", lArm: pocket, rArm: Limb(30, -30), lLeg: straight, rLeg: cross, lean: -8),
        // Influencer
        Spec(name: "Peace", role: "Influencer", lArm: hip, rArm: Limb(25, -165), lLeg: relaxed, rLeg: straight, head: 8),
        Spec(name: "Herz-Hände", role: "Influencer", lArm: Limb(-15, -120, 0.9, 0.8), rArm: Limb(-15, -120, 0.9, 0.8), lLeg: straight, rLeg: relaxed),
        Spec(name: "Sonnenbrille runter", role: "Influencer", lArm: pocket, rArm: Limb(10, -172, 0.95, 1), lLeg: straight, rLeg: relaxed, head: -8),
        Spec(name: "Selfie-Arm", role: "Influencer", lArm: hip, rArm: Limb(110, 120), lLeg: relaxed, rLeg: straight, lean: 4, head: 10),
        Spec(name: "Kusshand", role: "Influencer", lArm: loose, rArm: Limb(35, -150), lLeg: straight, rLeg: cross, head: 12),
        // Chill
        Spec(name: "Hände in den Taschen", role: "Chill", lArm: pocket, rArm: pocket, lLeg: relaxed, rLeg: straight),
        Spec(name: "Arme hinter dem Kopf", role: "Chill", lArm: behindHead, rArm: behindHead, lLeg: straight, rLeg: cross),
        Spec(name: "Schneidersitz", role: "Chill", lArm: Limb(20, 10), rArm: Limb(20, 10), lLeg: Limb(70, -60, 0.7, 0.8),
             rLeg: Limb(70, -60, 0.7, 0.8), drop: 0.28),
        Spec(name: "Lässig sitzen", role: "Chill", lArm: Limb(30, 40), rArm: Limb(15, -20), lLeg: seated, rLeg: seated, lean: -5),
        Spec(name: "Strecken", role: "Chill", lArm: up, rArm: up, lLeg: straight, rLeg: straight, head: -10),
        // Sport
        Spec(name: "Sprung", role: "Sport", lArm: Limb(155, 160), rArm: Limb(155, 160), lLeg: tuck, rLeg: tuck, drop: -0.1),
        Spec(name: "Siegerpose", role: "Sport", lArm: Limb(140, 150), rArm: Limb(140, 150), lLeg: stance, rLeg: stance, head: -8),
        Spec(name: "Laufen", role: "Sport", lArm: Limb(20, -120), rArm: Limb(-15, -30), lLeg: Limb(-15, 25, 0.6, 1), rLeg: Limb(8, 8)),
        Spec(name: "Flex", role: "Sport", lArm: flex, rArm: flex, lLeg: stance, rLeg: stance, head: -4),
        Spec(name: "Kick", role: "Sport", lArm: Limb(60, 40), rArm: Limb(40, 20), lLeg: straight, rLeg: Limb(75, 80), lean: -10),
        // Tanz
        Spec(name: "Disco", role: "Tanz", lArm: down, rArm: Limb(150, 150), lLeg: stepBack, rLeg: stepFwd, lean: 6),
        Spec(name: "Ballerina", role: "Tanz", lArm: Limb(160, -135), rArm: Limb(160, -135), lLeg: straight, rLeg: Limb(-6, -6)),
        Spec(name: "Twist", role: "Tanz", lArm: Limb(70, -40), rArm: Limb(70, -40), lLeg: Limb(-10, 15), rLeg: Limb(10, -15), lean: 5),
        // Sitzen
        Spec(name: "Gerade sitzen", role: "Sitzen", lArm: Limb(5, -10), rArm: Limb(5, -10), lLeg: seated, rLeg: seated),
        Spec(name: "Beine überschlagen", role: "Sitzen", lArm: Limb(20, -30), rArm: crossed, lLeg: Limb(6, 0, 0.35, 1),
             rLeg: Limb(-22, 10, 0.42, 1)),
        Spec(name: "Hocke", role: "Sitzen", lArm: Limb(30, -30), rArm: Limb(30, -30), lLeg: crouch, rLeg: crouch, drop: 0.12),
        Spec(name: "Ellbogen aufs Knie", role: "Sitzen", lArm: Limb(20, 10), rArm: Limb(40, -160), lLeg: Limb(30, -10, 0.5, 1),
             rLeg: Limb(10, 0, 0.4, 1), head: 6, drop: 0.2),
        // Alltag: gehen, lehnen, strecken
        Spec(name: "Weggehen", role: "Alltag", lArm: Limb(-14, -8), rArm: Limb(16, 10), lLeg: Limb(-16, 10), rLeg: Limb(14, 4), postures: ["Gehend"]),
        Spec(name: "Street-Walk", role: "Alltag", lArm: pocket, rArm: Limb(-12, -40), lLeg: Limb(18, 4), rLeg: Limb(-14, 18), head: 6, postures: ["Gehend"]),
        Spec(name: "Eleganter Gang", role: "Model", lArm: Limb(10, 18), rArm: Limb(-8, -4), lLeg: Limb(-4, 12), rLeg: Limb(12, -6, 1, 1),
             lean: 2, postures: ["Gehend"], audience: ["Sie"]),
        Spec(name: "Blick zurück im Gehen", role: "Model", lArm: Limb(20, 10), rArm: Limb(-10, -20), lLeg: Limb(-14, 16), rLeg: Limb(12, 2),
             head: -16, shoulders: 0.7, postures: ["Gehend"]),
        Spec(name: "Seitlich strecken", role: "Alltag", lArm: Limb(10, 0), rArm: Limb(160, -150), lLeg: Limb(18, 14), rLeg: Limb(18, 14), lean: -12),
        Spec(name: "Ferse hoch", role: "Model", lArm: loose, rArm: Limb(15, -150), lLeg: straight, rLeg: Limb(-10, 120, 1, 0.8), head: 6, audience: ["Sie"]),
        Spec(name: "Arm waagrecht", role: "Alltag", lArm: loose, rArm: Limb(90, 90), lLeg: relaxed, rLeg: straight),
        Spec(name: "Lässig anlehnen", role: "Chill", lArm: pocket, rArm: Limb(70, 10), lLeg: straight, rLeg: cross, lean: 10),
        Spec(name: "Ellbogen hoch", role: "Alltag", lArm: loose, rArm: Limb(150, -130), lLeg: relaxed, rLeg: straight, head: 6),
        Spec(name: "Auf den Stufen", role: "Chill", lArm: Limb(30, -20, 1, 0.8), rArm: Limb(30, -20, 1, 0.8), lLeg: Limb(55, -15, 0.55, 1),
             rLeg: Limb(45, -5, 0.55, 1), lean: 8, drop: 0.2, postures: ["Sitzend"]),
        Spec(name: "Kopf in der Hand", role: "Chill", lArm: Limb(20, 0), rArm: Limb(15, -165, 0.9, 0.9), lLeg: seated, rLeg: seated, head: 12,
             postures: ["Sitzend", "Nahaufnahmen"]),
        Spec(name: "Street-Hocke", role: "Alltag", lArm: Limb(30, -40), rArm: Limb(25, -170, 0.9, 0.9), lLeg: crouch, rLeg: Limb(50, -40, 0.55, 1),
             drop: 0.14, postures: ["Sitzend"]),
        Spec(name: "Cap richten", role: "Alltag", lArm: loose, rArm: Limb(150, -165, 0.9, 0.8), lLeg: relaxed, rLeg: straight, head: -4,
             postures: ["Stehend", "Nahaufnahmen"]),
        Spec(name: "Kinn hoch", role: "Model", lArm: crossed, rArm: Limb(-5, -160, 0.9, 0.9), lLeg: straight, rLeg: relaxed, head: -14,
             postures: ["Stehend", "Nahaufnahmen"])
    ]

    private static let groups: [Group] = {
        func S(_ l: Limb, _ r: Limb, _ ll: Limb = straight, _ rl: Limb = straight, lean: Double = 0, head: Double = 0, drop: Double = 0) -> Spec {
            Spec(name: "", role: "", lArm: l, rArm: r, lLeg: ll, rLeg: rl, lean: lean, head: head, drop: drop)
        }
        let walkA = S(Limb(-12, -6), Limb(25, 20), Limb(-14, 12), Limb(14, 4))
        let walkB = S(Limb(25, 20), Limb(14, 6), Limb(14, 4), Limb(-14, 12))
        let sitA = S(Limb(20, 10), Limb(45, 30), seated, seated), sitB = S(Limb(45, 30), Limb(20, 10), seated, seated)
        return [
            Group(name: "Hand in Hand gehen", group: "Paare", role: "Paare", people: [(walkA, -0.16, 1), (walkB, 0.16, 0.95)], postures: ["Gehend"]),
            Group(name: "Stirn an Stirn", group: "Paare", role: "Paare",
                  people: [(S(Limb(55, -80), Limb(65, -95), relaxed, straight, lean: 9, head: 12), -0.11, 1),
                           (S(Limb(65, -95), Limb(55, -80), straight, relaxed, lean: -9, head: -12), 0.11, 0.94)], postures: ["Stehend", "Nahaufnahmen"]),
            Group(name: "Rücken an Rücken", group: "Paare", role: "Paare",
                  people: [(S(crossed, crossed, straight, cross, lean: -4), -0.1, 1), (S(crossed, crossed, cross, straight, lean: 4), 0.1, 0.95)],
                  postures: ["Stehend"]),
            Group(name: "Von hinten umarmt", group: "Paare", role: "Paare",
                  people: [(S(Limb(70, -95, 1, 1.1), Limb(70, -95, 1, 1.1), stance, stance, head: -6), 0.03, 1.05), (S(loose, loose, relaxed, straight, head: 6), -0.03, 0.95)],
                  postures: ["Stehend"]),
            Group(name: "Die Drehung", group: "Paare", role: "Paare",
                  people: [(S(loose, Limb(150, 170), relaxed, straight), -0.2, 1), (S(Limb(165, 175), Limb(40, 70), Limb(-14, -12), Limb(30, 60, 1, 0.8), lean: -6), 0.16, 0.94)],
                  postures: ["Stehend"]),
            Group(name: "Huckepack", group: "Paare", role: "Paare",
                  people: [(S(Limb(-25, -70), Limb(-25, -70), stance, stance, lean: 6), -0.02, 1),
                           (S(Limb(110, 60), Limb(100, 40), Limb(80, 10, 0.6, 0.8), Limb(80, 10, 0.6, 0.8), lean: 6, drop: -0.28), 0.06, 0.95)],
                  postures: ["Stehend"]),
            Group(name: "Nebeneinander sitzen", group: "Paare", role: "Paare", people: [(sitA, -0.15, 1), (sitB, 0.15, 0.95)], postures: ["Sitzend"]),
            Group(name: "Wangenkuss", group: "Paare", role: "Paare",
                  people: [(S(loose, Limb(50, -60), relaxed, straight, lean: 10, head: 16), -0.1, 1), (S(Limb(40, -70), loose, straight, relaxed, head: 6), 0.1, 0.94)],
                  postures: ["Stehend", "Nahaufnahmen"]),
            Group(name: "Spaziergang eingehakt", group: "Paare", role: "Paare",
                  people: [(S(Limb(-10, -6), Limb(40, -60), Limb(-12, 14), Limb(12, 2)), -0.12, 1), (S(Limb(40, -50), Limb(12, 6), Limb(-12, 14), Limb(12, 2)), 0.12, 0.95)],
                  postures: ["Gehend"]),
            Group(name: "Herz zu zweit", group: "Paare", role: "Paare",
                  people: [(S(loose, Limb(120, -150, 1, 0.8), relaxed, straight), -0.17, 1), (S(Limb(120, -150, 1, 0.8), loose, straight, relaxed), 0.17, 0.95)],
                  postures: ["Stehend"]),
            Group(name: "In Formation", group: "Freunde", role: "Freunde",
                  people: [(S(hip, loose, Limb(10, 8), Limb(10, 8)), -0.3, 0.96), (S(crossed, crossed, stance, stance, head: -4), 0, 1.02),
                           (S(loose, hip, Limb(10, 8), Limb(10, 8)), 0.3, 0.97)], postures: ["Stehend"]),
            Group(name: "Arm in Arm", group: "Freunde", role: "Freunde",
                  people: [(S(loose, Limb(70, 85), relaxed, straight, lean: 4), -0.27, 1), (S(Limb(70, 85), Limb(70, 85), straight, straight), 0, 0.97),
                           (S(Limb(70, 85), loose, straight, relaxed, lean: -4), 0.27, 1.01)], postures: ["Stehend"]),
            Group(name: "Eingehakt", group: "Freunde", role: "Freunde",
                  people: [(S(Limb(-10, -6), Limb(40, -60), Limb(-12, 14), Limb(12, 2)), -0.12, 1), (S(Limb(40, -50), Limb(12, 6), Limb(-12, 14), Limb(12, 2)), 0.12, 0.98)],
                  postures: ["Gehend"]),
            Group(name: "Luftküsse", group: "Freunde", role: "Freunde",
                  people: [(S(loose, Limb(40, -150), relaxed, straight, lean: 5), -0.2, 1), (S(Limb(40, -150), loose, straight, relaxed, lean: -5), 0.2, 0.97)],
                  postures: ["Stehend", "Nahaufnahmen"]),
            Group(name: "Spiegelpaar", group: "Freunde", role: "Freunde",
                  people: [(S(hip, loose, straight, cross), -0.17, 1), (S(loose, hip, cross, straight), 0.17, 1)], postures: ["Stehend"]),
            Group(name: "Knie an Knie", group: "Freunde", role: "Freunde",
                  people: [(S(Limb(30, -20), Limb(30, -20), Limb(55, -15, 0.55, 1), Limb(45, -5, 0.55, 1), lean: 8, drop: 0.2), -0.16, 1),
                           (S(Limb(30, -20), Limb(30, -20), Limb(45, -5, 0.55, 1), Limb(55, -15, 0.55, 1), lean: -8, drop: 0.2), 0.16, 0.98)],
                  postures: ["Sitzend"]),
            Group(name: "Sprung zu dritt", group: "Freunde", role: "Freunde",
                  people: [(S(vUp, vUp, tuck, tuck, drop: -0.1), -0.3, 0.96), (S(up, up, Limb(15, 70, 1, 0.6), Limb(15, 70, 1, 0.6), drop: -0.14), 0, 1),
                           (S(vUp, vUp, tuck, tuck, drop: -0.08), 0.3, 0.98)], postures: ["Stehend"]),
            Group(name: "Selfie zu zweit", group: "Freunde", role: "Freunde",
                  people: [(S(loose, Limb(110, 120), relaxed, straight, lean: 6, head: 10), -0.1, 1), (S(Limb(60, 90), loose, straight, relaxed, lean: -4, head: -8), 0.12, 0.96)],
                  postures: ["Stehend", "Nahaufnahmen"])
        ]
    }()

    static let roles = ["Model", "Rockstar", "Superheld", "Detektiv", "Influencer", "Chill", "Sport", "Tanz", "Sitzen", "Alltag"]
    static let audiences = ["Sie", "Er", "Paare", "Freunde"]
    static let postures = ["Alle", "Stehend", "Sitzend", "Gehend", "Nahaufnahmen"]

    private static func tags(_ s: Spec) -> Set<String> {
        if !s.postures.isEmpty { return s.postures }
        var t: Set<String> = []
        let sitting = s.role == "Sitzen" || ["Schneidersitz", "Lässig sitzen", "Hocke"].contains(s.name)
        t.insert(sitting ? "Sitzend" : (s.name == "Laufen" ? "Gehend" : "Stehend"))
        if ["Kinn", "Haar", "Sonnenbrille", "Herz", "Kusshand", "Peace", "Schulter", "Mikro"].contains(where: { s.name.contains($0) }) {
            t.insert("Nahaufnahmen")
        }
        return t
    }

    static let all: [Pose] = {
        var out: [Pose] = []
        var id = 0
        for s in specs {
            for mirrored in [false, true] {
                var m = s
                if mirrored {
                    m.lArm = s.rArm; m.rArm = s.lArm; m.lLeg = s.rLeg; m.rLeg = s.lLeg
                    m.lean = -s.lean; m.head = -s.head
                }
                var aud = s.audience
                if ["Power-Pose", "Flex", "Heldenstand"].contains(s.name) { aud = ["Er"] }
                if ["Ballerina", "Kusshand", "Haare zurück"].contains(s.name) { aud = ["Sie"] }
                out.append(Pose(id: id, name: s.name + (mirrored ? ", gespiegelt" : ""), role: s.role, joints: build(m),
                                audience: aud, postures: tags(s)))
                id += 1
            }
        }
        for g in groups {
            let figs = g.people.map { spec, dx, scale in
                build(spec).mapValues { CGPoint(x: 0.5 + ($0.x - 0.5) * scale + dx, y: 1 - (1 - $0.y) * scale) }
            }
            out.append(Pose(id: id, name: g.name, role: g.role, joints: figs[0], group: g.group, audience: [g.group],
                            postures: g.postures, others: Array(figs.dropFirst())))
            id += 1
        }
        return out
    }()

    /// Filter für die Bibliothek
    static func filtered(audience: String, posture: String, role: String?) -> [Pose] {
        (all + CustomPoses.load()).filter { p in
            let who = audience == "Paare" || audience == "Freunde" ? p.group == audience : (p.group == "Einzeln" && p.audience.contains(audience))
            let pos = posture == "Alle" || p.postures.contains(posture)
            let r = role == nil || p.role == role
            return who && pos && r && !p.name.hasSuffix("gespiegelt")
        }
    }

    private static func build(_ s: Spec) -> [String: CGPoint] {
        func rot(_ v: CGPoint, _ deg: Double) -> CGPoint {
            let a = deg * .pi / 180
            return CGPoint(x: v.x * cos(a) - v.y * sin(a), y: v.x * sin(a) + v.y * cos(a))
        }
        func dir(_ deg: Double, _ side: Double) -> CGPoint {
            let a = deg * .pi / 180
            return CGPoint(x: side * sin(a), y: cos(a))
        }
        func add(_ p: CGPoint, _ d: CGPoint, _ k: Double) -> CGPoint { CGPoint(x: p.x + d.x * k, y: p.y + d.y * k) }

        var j: [String: CGPoint] = [:]
        let hipC = CGPoint(x: 0.5, y: 0.52 + s.drop)
        let neckV = rot(CGPoint(x: 0, y: -0.36), s.lean)
        let neck = add(hipC, neckV, 1)
        j["neck"] = neck
        j["head"] = add(neck, rot(CGPoint(x: 0, y: -0.09), s.lean + s.head), 1)
        let shoulderBase = add(neck, rot(CGPoint(x: 0, y: 0.03), s.lean), 1)
        for (side, key, arm, leg) in [(-1.0, "l", s.lArm, s.lLeg), (1.0, "r", s.rArm, s.rLeg)] {
            let sh = add(shoulderBase, rot(CGPoint(x: side * 0.105 * s.shoulders, y: 0), s.lean), 1)
            let e = add(sh, dir(arm.a, side), 0.16 * arm.la)
            let w = add(e, dir(arm.b, side), 0.15 * arm.lb)
            let h = CGPoint(x: hipC.x + side * 0.07, y: hipC.y)
            let k = add(h, dir(leg.a, side), 0.235 * leg.la)
            let a = add(k, dir(leg.b, side), 0.235 * leg.lb)
            j[key + "S"] = sh; j[key + "E"] = e; j[key + "W"] = w
            j[key + "H"] = h; j[key + "K"] = k; j[key + "A"] = a
        }
        // Auf Höhe 1 normalisieren, Kopf oben mit Platz für den Kopfumriss
        let ys = j.values.map { $0.y }, xs = j.values.map { $0.x }
        let minY = (ys.min() ?? 0) - 0.07, maxY = (ys.max() ?? 1) + 0.02
        let cx = ((xs.min() ?? 0) + (xs.max() ?? 1)) / 2
        let hgt = max(0.1, maxY - minY)
        return j.mapValues { CGPoint(x: 0.5 + ($0.x - cx) / hgt, y: ($0.y - minY) / hgt) }
    }
}

/// Vergleicht die erkannte Körperhaltung mit der Zielpose über die Winkel der Gliedmaßen
enum PoseMatcher {
    struct Result: Equatable {
        var score: Double
        var ok: Set<String>
    }

    /// `live` nutzt Vision-Namen aus Sicht der Person (LS = linke Schulter der Person)
    static func match(_ pose: Pose, live: [String: CGPoint], aspect: CGFloat = 1) -> Result? {
        guard let ls = live["LS"], let rs = live["RS"] else { return nil }
        let leftIsL = ls.x < rs.x
        func img(_ side: Character, _ part: Character) -> CGPoint? {
            let key = ((side == "l") == leftIsL ? "L" : "R") + String(part)
            return live[key].map { CGPoint(x: $0.x * aspect, y: $0.y) }
        }
        var diffs: [Double] = []
        var ok = Set<String>()
        for (limb, a, b) in Pose.limbs {
            guard let ta = pose.joints[a], let tb = pose.joints[b],
                  let la = img(a.first!, a.last!), let lb = img(b.first!, b.last!) else { continue }
            let d = angleDiff(CGPoint(x: tb.x - ta.x, y: tb.y - ta.y), CGPoint(x: lb.x - la.x, y: lb.y - la.y))
            diffs.append(abs(d))
            if abs(d) < 15 { ok.insert(limb) }
        }
        guard diffs.count >= 4 else { return nil }
        let mean = diffs.reduce(0, +) / Double(diffs.count)
        return Result(score: max(0, min(1, 1 - mean / 50)), ok: ok)
    }

    /// Vorzeichenbehafteter Winkel von `live` nach `target` in Grad (positiv = im Uhrzeigersinn auf dem Bildschirm)
    static func angleDiff(_ target: CGPoint, _ live: CGPoint) -> Double {
        let t = atan2(Double(target.y), Double(target.x)), l = atan2(Double(live.y), Double(live.x))
        var d = (t - l) * 180 / .pi
        while d > 180 { d -= 360 }
        while d < -180 { d += 360 }
        return d
    }
}

/// Legt die Zielpose auf die erkannte Person: Rumpf, Schultern und Hüften der Person,
/// Armlängen der Person, Winkel der Zielpose
enum PoseFit {
    struct Hint: Equatable {
        var point: CGPoint
        var clockwise: Bool
    }
    struct Fit: Equatable {
        var joints: [String: CGPoint]
        var hints: [Hint]
    }

    /// `live` in Sucher-Koordinaten (0…1), `aspect` = Breite / Höhe des Suchers
    static func fit(_ pose: Pose, live: [String: CGPoint], aspect ar: CGFloat) -> Fit? {
        guard let LS = live["LS"], let RS = live["RS"] else { return nil }
        let leftIsL = LS.x < RS.x
        func L(_ side: String, _ part: String) -> CGPoint? {
            let key = ((side == "l") == leftIsL ? "L" : "R") + part
            return live[key].map { CGPoint(x: $0.x * ar, y: $0.y) }
        }
        let t = pose.joints
        func tv(_ a: String, _ b: String) -> CGPoint { CGPoint(x: t[b]!.x - t[a]!.x, y: t[b]!.y - t[a]!.y) }
        func len(_ v: CGPoint) -> CGFloat { hypot(v.x, v.y) }
        func add(_ p: CGPoint, _ v: CGPoint, _ k: CGFloat) -> CGPoint { CGPoint(x: p.x + v.x * k, y: p.y + v.y * k) }
        func unit(_ v: CGPoint) -> CGPoint { let l = max(0.0001, len(v)); return CGPoint(x: v.x / l, y: v.y / l) }

        guard let lS = L("l", "S"), let rS = L("r", "S") else { return nil }
        let tShoulder = len(tv("lS", "rS"))
        var u = len(CGPoint(x: rS.x - lS.x, y: rS.y - lS.y)) / max(0.0001, tShoulder)
        let lH0 = L("l", "H"), rH0 = L("r", "H")
        if let lH = lH0, let rH = rH0 {
            let liveTorso = hypot((lH.x + rH.x - lS.x - rS.x) / 2, (lH.y + rH.y - lS.y - rS.y) / 2)
            let tTorso = hypot((t["lH"]!.x + t["rH"]!.x - t["lS"]!.x - t["rS"]!.x) / 2, (t["lH"]!.y + t["rH"]!.y - t["lS"]!.y - t["rS"]!.y) / 2)
            u = max(u, liveTorso / max(0.0001, tTorso))
        }

        var out: [String: CGPoint] = ["lS": lS, "rS": rS]
        out["lH"] = lH0 ?? add(lS, tv("lS", "lH"), u)
        out["rH"] = rH0 ?? add(rS, tv("rS", "rH"), u)
        let neck = live["neck"].map { CGPoint(x: $0.x * ar, y: $0.y) } ?? CGPoint(x: (lS.x + rS.x) / 2, y: (lS.y + rS.y) / 2)
        out["neck"] = neck
        out["head"] = add(neck, tv("neck", "head"), u)

        var hints: [Hint] = []
        for (side, chain) in [("l", ["S", "E", "W"]), ("r", ["S", "E", "W"]), ("l", ["H", "K", "A"]), ("r", ["H", "K", "A"])] {
            for i in 1..<3 {
                let a = side + chain[i - 1], b = side + chain[i]
                let from = out[a]!
                let tVec = tv(a, b)
                let liveA = L(side, chain[i - 1]), liveB = L(side, chain[i])
                let length = (liveA != nil && liveB != nil) ? len(CGPoint(x: liveB!.x - liveA!.x, y: liveB!.y - liveA!.y)) : len(tVec) * u
                out[b] = add(from, unit(tVec), length)
                if let la = liveA, let lb = liveB {
                    let d = PoseMatcher.angleDiff(tVec, CGPoint(x: lb.x - la.x, y: lb.y - la.y))
                    if abs(d) > 15 { hints.append(Hint(point: CGPoint(x: lb.x / ar, y: lb.y), clockwise: d > 0)) }
                }
            }
        }
        return Fit(joints: out.mapValues { CGPoint(x: $0.x / ar, y: $0.y) }, hints: hints)
    }

    /// Weiche Annäherung für das Morphen
    static func lerp(_ a: [String: CGPoint], _ b: [String: CGPoint], _ k: CGFloat) -> [String: CGPoint] {
        var out = b
        for (key, p) in b {
            if let q = a[key] { out[key] = CGPoint(x: q.x + (p.x - q.x) * k, y: q.y + (p.y - q.y) * k) }
        }
        return out
    }
}
