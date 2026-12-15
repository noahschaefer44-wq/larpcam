import Vision
import CoreImage

/// Ein-Klick-Bearbeitung: erkennt das Motiv mit Apples Szenen-Klassifikation (über 1.000 Kategorien)
/// und wählt Look, Licht und Farbe nach bewährten Regeln der Bildbearbeitung.
/// Schwarzweiß etwa für Architektur und Straße mit wenig Farbe, Farbe dort, wo sie Information trägt
/// (Landschaft, Essen, Blumen).
enum AutoRecipe {
    struct Result: Equatable {
        var name: String
        var reason: String
    }

    private struct Rule {
        let name: String
        let why: String
        let keys: [String]
        let apply: (inout EditParams, Double) -> Void
    }

    static func classify(_ image: CIImage) -> [(String, Float)] {
        let req = VNClassifyImageRequest()
        try? VNImageRequestHandler(ciImage: image, options: [:]).perform([req])
        return (req.results ?? []).filter { $0.confidence > 0.15 }.map { ($0.identifier, $0.confidence) }
    }

    /// Farbigkeit und Kontrast des Bildes, 0 bis 1
    static func stats(_ image: CIImage) -> (colorfulness: Double, contrast: Double, mean: Double) {
        let n = 32
        let e = image.extent
        guard e.width > 0 else { return (0.3, 0.3, 0.5) }
        let small = Composer.origin(image).transformed(by: CGAffineTransform(scaleX: CGFloat(n) / e.width, y: CGFloat(n) / e.height))
        var px = [UInt8](repeating: 0, count: n * n * 4)
        Composer.ctx.render(small, toBitmap: &px, rowBytes: n * 4, bounds: CGRect(x: 0, y: 0, width: n, height: n), format: .RGBA8, colorSpace: nil)
        var sat = 0.0, lum: [Double] = []
        for i in 0..<(n * n) {
            let r = Double(px[i * 4]) / 255, g = Double(px[i * 4 + 1]) / 255, b = Double(px[i * 4 + 2]) / 255
            let mx = max(r, g, b), mn = min(r, g, b)
            sat += mx > 0 ? (mx - mn) / mx : 0
            lum.append(0.299 * r + 0.587 * g + 0.114 * b)
        }
        let mean = lum.reduce(0, +) / Double(lum.count)
        let sd = sqrt(lum.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(lum.count))
        return (sat / Double(n * n), min(1, sd * 3.5), mean)
    }

    private static let rules: [Rule] = [
        Rule(name: "Nacht", why: "Nachtszene: Schatten aufhellen, Lichter schützen, Korn wie bei hochempfindlichem Film", keys: ["night", "night_sky", "fireworks", "concert", "nightclub"]) { p, k in
            p.apply(.night); p.shadows = 0.25 * k; p.highlights = -0.2 * k
        },
        Rule(name: "Sonnenuntergang", why: "Sonnenuntergang: wärmer, Farben kräftiger, Himmel nicht ausbrennen lassen", keys: ["sunset_sunrise", "sunset", "sunrise", "dusk"]) { p, k in
            p.apply(.warm); p.temperature = 0.12 * k; p.vibrance = 0.2 * k; p.highlights = -0.3 * k
        },
        Rule(name: "Porträt", why: "Porträt: warme Hauttöne, weiche Lichter, Orange etwas zurück", keys: ["people", "portrait", "adult", "child", "baby", "selfie", "face", "teen", "wedding"]) { p, k in
            p.apply(.warm); p.lookAmount = 0.7; p.highlights = -0.2 * k; p.shadows = 0.1 * k; p.vibrance = 0.05 * k
            p.saturation[ColorBand.orange.rawValue] = -0.08 * k
        },
        Rule(name: "Essen", why: "Essen: warm, hell und satte Farben, damit es appetitlich wirkt", keys: ["food", "dessert", "drink", "meal", "baked_goods", "fruit", "coffee", "cake"]) { p, k in
            p.apply(.warm); p.lookAmount = 0.6; p.exposure = 0.08 * k; p.vibrance = 0.3 * k; p.highlights = -0.1 * k
        },
        Rule(name: "Blumen und Pflanzen", why: "Pflanzen: klarer Look, Farben und Grün kräftiger", keys: ["flower", "plant", "garden", "tree", "foliage", "leaf"]) { p, k in
            p.apply(.clear); p.vibrance = 0.3 * k; p.saturation[ColorBand.green.rawValue] = 0.1 * k
        },
        Rule(name: "Strand und Wasser", why: "Wasser und Strand: heller, etwas kühler, klare Farben", keys: ["beach", "ocean", "sea", "lake", "water", "waterways", "pool", "snow", "ice"]) { p, k in
            p.apply(.clear); p.exposure = 0.08 * k; p.vibrance = 0.2 * k; p.temperature = -0.05 * k
        },
        Rule(name: "Landschaft", why: "Landschaft: Himmel zurückholen, Schatten öffnen, mehr Farbe", keys: ["landscape", "mountain", "sky", "field", "forest", "hill", "desert", "canyon", "cloudy", "outdoor"]) { p, k in
            p.apply(.clear); p.vibrance = 0.25 * k; p.highlights = -0.35 * k; p.shadows = 0.2 * k; p.contrast = 0.1 * k
        },
        Rule(name: "Architektur", why: "Architektur mit Farbe: Kino-Look mit mehr Kontrast", keys: ["building", "architecture", "structure", "cityscape", "skyscraper", "bridge", "church", "street", "road", "tower"]) { p, k in
            p.apply(.cine); p.contrast = 0.12 * k; p.vignette = 0.15
        },
        Rule(name: "Fahrzeug", why: "Fahrzeug: Kino-Look, Kontrast und dunkle Ränder", keys: ["car", "vehicle", "automobile", "motorcycle", "sports_car"]) { p, k in
            p.apply(.cine); p.contrast = 0.15 * k; p.highlights = -0.15 * k; p.vignette = 0.2
        },
        Rule(name: "Tier", why: "Tier: warm, Fell und Augen klar", keys: ["animal", "dog", "cat", "bird", "pet", "horse", "mammal"]) { p, k in
            p.apply(.warm); p.lookAmount = 0.6; p.vibrance = 0.15 * k; p.shadows = 0.1 * k
        },
        Rule(name: "Innenraum", why: "Innenraum: heller, Schatten öffnen, leicht wärmer", keys: ["interior_room", "room", "living_room", "kitchen", "bedroom", "indoor", "furniture"]) { p, k in
            p.apply(.natural); p.exposure = 0.12 * k; p.shadows = 0.25 * k; p.temperature = 0.04 * k; p.vibrance = 0.1 * k
        }
    ]

    /// Wählt das Rezept und schreibt es in die Bearbeitung. Geometrie bleibt unverändert.
    static func apply(to p: inout EditParams, image: CIImage, style: EditStyle) -> Result {
        let labels = classify(image)
        let st = stats(image)
        let k: Double = style == .natural ? 0.6 : 1.0

        // Licht und Farbe zurücksetzen, Geometrie behalten
        var base = EditParams()
        base.aspect = p.aspect; base.crop = p.crop; base.straighten = p.straighten
        base.keystone = p.keystone; base.fov = p.fov; base.zoomFactor = p.zoomFactor
        base.auto = p.auto; base.info = p.info; base.frame = p.frame; base.dateStamp = p.dateStamp

        var best: (Rule, Float)?
        for r in rules {
            let score = labels.filter { l in r.keys.contains { l.0.contains($0) } }.map { $0.1 }.max() ?? 0
            if score > (best?.1 ?? 0.2) { best = (r, score) }
        }

        var result: Result
        // Wenig Farbe und viel Kontrast trägt in Schwarzweiß besser, vor allem bei Linien und Formen
        let monoCandidate = st.colorfulness < 0.16 && st.contrast > 0.45
        let lines = ["Architektur", "Fahrzeug", "Porträt"].contains(best?.0.name ?? "")
        if monoCandidate && (lines || best == nil) {
            base.apply(.silver)
            base.contrast = 0.15 * k
            base.vignette = 0.12
            result = Result(name: "Schwarzweiß", reason: "Wenig Farbe, viel Kontrast: Schwarzweiß betont Linien und Licht")
        } else if let b = best {
            b.0.apply(&base, k)
            result = Result(name: b.0.name, reason: b.0.why)
        } else {
            base.apply(.natural)
            base.vibrance = 0.12 * k
            if st.mean < 0.35 { base.exposure = 0.1 * k; base.shadows = 0.15 * k }
            result = Result(name: "Allgemein", reason: "Kein eindeutiges Motiv: natürliche Korrektur, etwas mehr Farbe")
        }

        switch style {
        case .natural:
            base.grain *= 0.4; base.halation *= 0.4; base.vignette *= 0.6; base.fade *= 0.5
            base.lookAmount = min(base.lookAmount, 0.6)
        case .vivid:
            base.grain = 0; base.halation *= 0.5; base.fade = 0
            base.vibrance += 0.1
        case .film:
            base.grain = max(base.grain, 0.15); base.halation = max(base.halation, 0.12)
        }
        p = base
        return result
    }
}
