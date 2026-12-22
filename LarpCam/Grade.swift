import CoreImage
import SwiftUI

/// Der Filter im Sucher: ein Regler-Look oder eine LUT, mit Stärke. Foto, Video und Vorschau benutzen dieselbe Rechnung.
struct Grade: Equatable {
    var recipe: String?
    var lut: String?
    var amount = 1.0
    /// vom Scan vorgeschlagen, nicht selbst gewählt
    var suggested = false

    static let none = Grade()
    var isNone: Bool { recipe == nil && lut == nil }
    /// Schlüssel für Favoriten und Vorschaubilder
    var key: String? { recipe.map { "r:" + $0 } ?? lut.map { "l:" + $0 } }

    init(recipe: String? = nil, lut: String? = nil, amount: Double = 1, suggested: Bool = false) {
        self.recipe = recipe; self.lut = lut; self.amount = amount; self.suggested = suggested
    }

    init?(key: String) {
        if key.hasPrefix("r:") { self.init(recipe: String(key.dropFirst(2))) }
        else if key.hasPrefix("l:") { self.init(lut: String(key.dropFirst(2))) }
        else { return nil }
    }

    var title: String {
        recipe ?? LUTStore.shared.info(lut)?.name ?? "Ohne"
    }

    /// Alles in einem Farbwürfel, damit der Sucher pro Bild nur einen Filter rechnet
    func filter() -> CIFilter? {
        if let recipe, let r = LookRecipe.named(recipe) {
            var p = EditParams()
            r.scaled(amount).apply(to: &p)
            return ColorEngine.cubeFilter(p)
        }
        guard let lut, let full = LUTStore.shared.cube(lut) else { return nil }
        return CIFilter(name: "CIColorCubeWithColorSpace", parameters: [
            "inputCubeDimension": LUTStore.size,
            "inputCubeData": amount > 0.999 ? full : Grade.mixed(full, amount),
            "inputColorSpace": CGColorSpace(name: CGColorSpace.sRGB)!
        ])
    }

    /// LUT mit der neutralen LUT mischen
    static func mixed(_ cube: Data, _ amount: Double) -> Data {
        let n = LUTStore.size, a = Float(max(0, min(1, amount)))
        var out = [Float](repeating: 1, count: n * n * n * 4)
        cube.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let src = raw.bindMemory(to: Float.self)
            guard src.count >= out.count else { return }
            let s = 1 / Float(n - 1)
            for b in 0..<n { for g in 0..<n { for r in 0..<n {
                let i = (b * n * n + g * n + r) * 4
                let base = (Float(r) * s, Float(g) * s, Float(b) * s)
                out[i] = base.0 + (src[i] - base.0) * a
                out[i + 1] = base.1 + (src[i + 1] - base.1) * a
                out[i + 2] = base.2 + (src[i + 2] - base.2) * a
            } } }
        }
        return out.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    func apply(to img: CIImage) -> CIImage {
        guard let f = filter() else { return img }
        f.setValue(img, forKey: kCIInputImageKey)
        return (f.outputImage ?? img).cropped(to: img.extent)
    }
}

/// KI-Fotografen: dieselbe KI, aber mit eigenem Blick. Jeder bevorzugt andere Ausschnitte und andere Looks.
struct Photographer: Identifiable, Equatable {
    let id: String
    let title: String
    let detail: String
    let icon: String
    /// Anteil, den das Motiv im Bild einnehmen soll; nil = keine Vorliebe
    var fill: Double?
    /// So klein darf der Ausschnitt höchstens werden (Kantenlänge)
    var minEdge: CGFloat = 0
    var looks: [String] = []
    /// Was der Blick für den Begleittext ausmacht
    var says: String = ""

    static let all: [Photographer] = [
        Photographer(id: "all", title: "Ich selbst", detail: "Für jede Szene, ohne Vorliebe", icon: "camera"),
        Photographer(id: "portrait", title: "Paparazzo", detail: "Porträts: nah dran, weiche Haut", icon: "person.crop.rectangle", fill: 0.45,
                     looks: ["Album", "Honig", "Silber"], says: "Nah am Menschen"),
        Photographer(id: "land", title: "Naturfilmer", detail: "Landschaft: weit und klar", icon: "mountain.2", minEdge: 0.72,
                     looks: ["Klar", "Hafen", "Dämmer"], says: "Viel Raum für die Weite"),
        Photographer(id: "street", title: "Reporter", detail: "Straße: Kontrast und Schwarzweiß", icon: "building.2", fill: 0.28,
                     looks: ["Mono", "Kino", "Presse"], says: "Klar und direkt"),
        Photographer(id: "food", title: "Foodblogger", detail: "Essen: dicht am Teller, warm", icon: "fork.knife", fill: 0.55,
                     looks: ["Honig", "Album", "Klar"], says: "Dicht dran macht Appetit"),
        Photographer(id: "minimal", title: "Architekt", detail: "Minimal: kleines Motiv, viel Luft", icon: "square.dashed", fill: 0.12,
                     looks: ["Rauch", "Natur", "Archiv"], says: "Die Leere gehört zum Bild"),
        Photographer(id: "analog", title: "Flohmarktkamera", detail: "Analog: wie vom Film", icon: "film",
                     looks: ["Archiv", "Sofort", "Terra"], says: "Ruhig wie auf Film")
    ]

    static func named(_ id: String) -> Photographer { all.first { $0.id == id } ?? all[0] }

    /// Zuschlag für einen Ausschnitt, in Einheiten der Bewertungsstreuung
    func bonus(_ r: CGRect, subject: CGRect?) -> Float {
        var v: Float = 0
        if let fill, let s = subject {
            let have = Double(s.width * s.height) / max(0.0001, Double(r.width * r.height))
            v -= Float(min(1, abs(have - fill) / max(fill, 0.2))) * 1.1
        }
        if minEdge > 0 && r.width < minEdge { v -= 3 }
        return v
    }
}

/// Look-Vorschlag nach dem Scan, mit Begründung
struct LookPick: Identifiable {
    let grade: Grade
    let title: String
    let reason: String
    var thumb: UIImage?
    var id: String { title }
}

enum LookPicker {
    /// Kurze Beschreibung der Wirkung
    static let effect: [String: String] = [
        "Natur": "zurückhaltend, wie du es siehst", "Honig": "warm wie spätes Licht", "Terra": "erdig, gedämpfte Farben",
        "Archiv": "matt wie ein alter Abzug", "Hafen": "kühl und klar", "Dämmer": "blaue Schatten, warme Lichter",
        "Kino": "leichte Kinofarben", "Album": "weich und freundlich", "Sofort": "blass wie ein Sofortbild",
        "Klar": "frische Farben, saubere Kontraste", "Nacht": "dunkle Schatten, geschützte Lichter",
        "Mono": "Schwarzweiß mit Kontrast", "Silber": "sanftes Schwarzweiß", "Presse": "hartes, körniges Schwarzweiß",
        "Rauch": "helles, nebliges Schwarzweiß"
    ]
    private static let second: [String: String] = [
        "Natur": "Kino", "Honig": "Album", "Terra": "Natur", "Archiv": "Dämmer", "Hafen": "Klar", "Klar": "Hafen", "Album": "Honig",
        "Nacht": "Dämmer", "Mono": "Presse", "Silber": "Mono", "Kino": "Natur", "Dämmer": "Kino", "Sofort": "Album", "Presse": "Mono", "Rauch": "Silber"
    ]

    /// Bis zu vier Vorschläge für den Bildausschnitt. Der erste kommt vom Entwickler (Messung und Motiv),
    /// dann Apple Intelligence und der gewählte Fotograf, am Ende eine Alternative.
    static func picks(for image: CIImage, ai: String?, photographer: Photographer, style: EditStyle) -> [LookPick] {
        var p = EditParams()
        let r = AutoRecipe.apply(to: &p, image: image, style: style, quiet: true)
        let short = r.reason.components(separatedBy: " · ").first ?? r.reason
        var names: [(String, String)] = []
        func add(_ n: String?, _ why: String) {
            guard let n, LookRecipe.named(n) != nil, !names.contains(where: { $0.0 == n }), names.count < 4 else { return }
            names.append((n, why))
        }
        let mono = LookRecipe.named(r.name)?.isMono ?? false
        // Der Fotograf darf den ersten Platz nehmen, außer die Messung verlangt Schwarzweiß
        if photographer.id != "all", let own = photographer.looks.first(where: { (LookRecipe.named($0)?.isMono ?? false) == mono }) ?? photographer.looks.first {
            add(own, "\(photographer.says): \(effect[own] ?? "")")
        }
        add(r.name, short)
        if let ai { add(ai, "Stimmung laut Apple Intelligence: \(effect[ai] ?? "")") }
        for l in photographer.looks { add(l, "\(photographer.title): \(effect[l] ?? "")") }
        let alt = second[r.name] ?? "Natur"
        add(alt, "Zum Vergleich: \(effect[alt] ?? "")")
        if mono { add("Natur", "Doch in Farbe: \(effect["Natur"] ?? "")") }
        if !mono { add("Mono", "Ohne Farbe: \(effect["Mono"] ?? "")") }
        let small = Composer.fixed(square(image), maxSide: 180)
        return names.map { n, why in
            let g = Grade(recipe: n)
            let out = g.apply(to: small)
            return LookPick(grade: g, title: n, reason: why.prefix(1).uppercased() + why.dropFirst(),
                            thumb: Composer.ctx.createCGImage(out, from: out.extent).map { UIImage(cgImage: $0) })
        }
    }

    static func square(_ image: CIImage) -> CIImage {
        let e = image.extent, s = min(e.width, e.height)
        return Composer.origin(image.cropped(to: CGRect(x: e.midX - s / 2, y: e.midY - s / 2, width: s, height: s)))
    }

    /// Ein Satz zum Bildaufbau, aus der Lage des Motivs im Ausschnitt
    static func composition(frame: CGRect, subject: CGRect?, name: String?) -> String? {
        guard let s = subject, frame.width > 0, frame.height > 0 else { return nil }
        let n = name ?? "Motiv"
        let x = (s.midX - frame.minX) / frame.width, y = (s.midY - frame.minY) / frame.height
        let fill = (s.width * s.height) / (frame.width * frame.height)
        if fill > 0.5 { return "\(n) füllt das Bild, nichts lenkt ab" }
        if abs(x - 0.5) < 0.07 { return abs(y - 0.5) < 0.09 ? "\(n) genau in der Mitte, ruhig und symmetrisch" : "\(n) mittig, \(y < 0.5 ? "unten" : "oben") bleibt Raum" }
        let side = x < 0.5 ? "links" : "rechts", other = x < 0.5 ? "rechts" : "links"
        return abs(x - 1.0 / 3) < 0.09 || abs(x - 2.0 / 3) < 0.09
            ? "Drittelregel: \(n) \(side), \(other) bleibt Luft"
            : "\(n) \(side), der Blick wandert nach \(other)"
    }
}
