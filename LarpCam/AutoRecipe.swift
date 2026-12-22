import Vision
import CoreImage

/// Der Entwickler: liest das Foto wie ein Laborant und entscheidet in drei Schritten.
///
/// 1. Grundkorrektur. Belichtung auf eine Mitte, die zur Tonart der Szene passt (dunkle Szenen bleiben dunkel),
///    Lichter werden dabei geschützt. Weißabgleich nach der Grauwelt-Annahme in den Mitteltönen, aber nur zum Teil,
///    damit Kunstlicht und Abendlicht ihre Stimmung behalten. Schwarz- und Weißpunkt aus dem Histogramm.
/// 2. Farbe oder Schwarzweiß. Gemessen wird die Farbigkeit nach Hasler und Süsstrunk (2003) auf dem
///    neutralisierten Bild: ein gelber Farbstich ist keine Farbe des Motivs. Wenig echte Farbe plus kräftige
///    Tonwerte, Licht und Schatten, Linien oder Struktur ergeben Schwarzweiß. Gesichter, Essen, Blumen,
///    Sonnenuntergänge und Wasser leben von ihrer Farbe und bleiben farbig.
/// 3. Look nach Motiv und Licht, immer zurückhaltend.
/// Zielwerte, gemessen an Profi-Fotos (Unsplash Lite) beim Build; ohne Datei gelten erprobte Werte
struct DevTargets {
    var p50Normal = 0.46
    var p50LowKey = 0.3
    var colorful = 30.0
    var range = 0.6
    /// Profis lassen Schwarz leicht offen und Weiß unter dem Anschlag (Filmcharakter, keine ausgefressenen Lichter)
    var p1 = 0.06
    var p99 = 0.9

    static let shared: DevTargets = {
        guard let u = Bundle.main.url(forResource: "dev_targets", withExtension: "json")
                ?? Bundle.main.url(forResource: "dev_targets", withExtension: "json", subdirectory: "MLModels"),
              let d = try? Data(contentsOf: u),
              let raw = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return DevTargets() }
        var t = DevTargets()
        // nur übernehmen, was plausibel ist
        if let v = raw["p50Normal"] as? Double, (0.35...0.55).contains(v) { t.p50Normal = v }
        if let v = raw["p50LowKey"] as? Double, (0.15...0.32).contains(v) { t.p50LowKey = v }
        if let v = raw["colorful"] as? Double, (15...60).contains(v) { t.colorful = v }
        if let v = raw["range"] as? Double, (0.35...0.8).contains(v) { t.range = v }
        if let v = raw["p1"] as? Double, (0...0.12).contains(v) { t.p1 = v }
        if let v = raw["p99"] as? Double, (0.8...1).contains(v) { t.p99 = v }
        return t
    }()
}

enum AutoRecipe {
    struct Result: Equatable {
        var name: String
        var reason: String
    }

    struct Stats {
        var p1 = 0.0, p5 = 0.0, p50 = 0.5, p95 = 1.0, p99 = 1.0
        var clipped = 0.0
        var gains = (r: 1.0, g: 1.0, b: 1.0)
        /// Farbstich in Prozent Abweichung der Kanäle
        var cast = 0.0
        /// Farbigkeit nach Hasler und Süsstrunk, auf dem neutralisierten Bild, 0…~120
        var colorfulness = 0.0
        /// Anteil warmer Pixel (Rot bis Gelb), etwa für Sonnenuntergang
        var warmShare = 0.0
        var greenShare = 0.0
        var blueShare = 0.0
        var range: Double { p95 - p5 }
    }

    private static let lastLock = NSLock()
    private static var last: (time: Date, look: String, labels: Set<String>, colorfulness: Double)?

    static func classify(_ image: CIImage) -> [(String, Float)] {
        let req = VNClassifyImageRequest()
        try? VNImageRequestHandler(ciImage: image, options: [:]).perform([req])
        return (req.results ?? []).filter { $0.confidence > 0.12 }.map { ($0.identifier, $0.confidence) }
    }

    static func faceShare(_ image: CIImage) -> Double {
        let req = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(ciImage: image, options: [:]).perform([req])
        return (req.results ?? []).map { Double($0.boundingBox.width * $0.boundingBox.height) }.reduce(0, +)
    }

    static func measure(_ image: CIImage) -> Stats {
        let n = 64
        let e = image.extent
        guard e.width > 0 else { return Stats() }
        let small = Composer.origin(image).transformed(by: CGAffineTransform(scaleX: CGFloat(n) / e.width, y: CGFloat(n) / e.height))
        var px = [UInt8](repeating: 0, count: n * n * 4)
        Composer.ctx.render(small, toBitmap: &px, rowBytes: n * 4, bounds: CGRect(x: 0, y: 0, width: n, height: n),
                            format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        var st = Stats()
        var lum: [Double] = []
        lum.reserveCapacity(n * n)
        var sr = 0.0, sg = 0.0, sb = 0.0, cnt = 0.0
        var rgb: [(Double, Double, Double)] = []
        for i in 0..<(n * n) {
            let r = Double(px[i * 4]) / 255, g = Double(px[i * 4 + 1]) / 255, b = Double(px[i * 4 + 2]) / 255
            let l = 0.2126 * r + 0.7152 * g + 0.0722 * b
            lum.append(l)
            rgb.append((r, g, b))
            if max(r, g, b) > 0.98 { st.clipped += 1 }
            // Grauwelt nur in Mitteltönen, ohne ausgefressene oder sehr satte Pixel
            let mx = max(r, g, b), mn = min(r, g, b)
            if l > 0.12 && l < 0.9 && (mx - mn) < 0.45 {
                let lr = pow(r, 2.2), lg = pow(g, 2.2), lb = pow(b, 2.2)
                sr += lr; sg += lg; sb += lb; cnt += 1
            }
        }
        st.clipped /= Double(n * n)
        let sorted = lum.sorted()
        func q(_ f: Double) -> Double { sorted[min(sorted.count - 1, Int(f * Double(sorted.count)))] }
        st.p1 = q(0.01); st.p5 = q(0.05); st.p50 = q(0.5); st.p95 = q(0.95); st.p99 = q(0.99)
        if cnt > 40 {
            let avg = (sr + sg + sb) / 3
            st.gains = (avg / max(sr, 1e-4), avg / max(sg, 1e-4), avg / max(sb, 1e-4))
            st.cast = max(abs(st.gains.r - 1), abs(st.gains.b - 1), abs(st.gains.g - 1))
        }
        // Farbigkeit auf dem neutralisierten Bild
        var rgs: [Double] = [], ybs: [Double] = []
        var warm = 0.0, green = 0.0, blue = 0.0
        for (r0, g0, b0) in rgb {
            let r = min(1, pow(pow(r0, 2.2) * st.gains.r, 1 / 2.2)) * 255
            let g = min(1, pow(pow(g0, 2.2) * st.gains.g, 1 / 2.2)) * 255
            let b = min(1, pow(pow(b0, 2.2) * st.gains.b, 1 / 2.2)) * 255
            rgs.append(r - g)
            ybs.append(0.5 * (r + g) - b)
            let (h, s, l) = ColorEngine.rgbToHSL(r / 255, g / 255, b / 255)
            guard s > 0.25, l > 0.1, l < 0.92 else { continue }
            if h < 50 || h > 330 { warm += 1 } else if h < 160 { green += 1 } else if h < 260 { blue += 1 }
        }
        func ms(_ a: [Double]) -> (Double, Double) {
            let m = a.reduce(0, +) / Double(a.count)
            return (m, (a.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(a.count)).squareRoot())
        }
        let (mrg, srg) = ms(rgs), (myb, syb) = ms(ybs)
        st.colorfulness = (srg * srg + syb * syb).squareRoot() + 0.3 * (mrg * mrg + myb * myb).squareRoot()
        let total = Double(n * n)
        st.warmShare = warm / total; st.greenShare = green / total; st.blueShare = blue / total
        return st
    }

    /// Grundkorrektur aus den Messwerten. `lowKey` hält dunkle Szenen dunkel.
    static func base(_ st: Stats, lowKey: Bool, mono: Bool) -> DevBase {
        var d = DevBase()
        // Belichtung: Mitte auf das Ziel, in linearem Licht gerechnet, nur zu 70 % angewendet
        let target = lowKey ? DevTargets.shared.p50LowKey : DevTargets.shared.p50Normal
        let lin = { (v: Double) in pow(max(v, 0.004), 2.2) }
        var ev = log2(lin(target) / lin(st.p50)) * 0.7
        // Lichter schützen: das 99. Perzentil darf nicht über 0,97 wandern
        let roomUp = log2(lin(0.97) / lin(max(st.p99, 0.05)))
        if ev > 0 { ev = min(ev, max(0, roomUp)) }
        // Helle Szenen (Schnee, weiße Wand) nicht grau machen: abdunkeln nur wenig, außer Lichter brennen aus
        if ev < 0 { ev = max(ev, st.clipped > 0.03 ? -0.6 : -0.3) }
        ev = min(0.9, ev)
        d.exposure = (ev / 2 * 100).rounded() / 100
        let k = pow(2, ev / 2.2)
        if st.clipped > 0.02 { d.highlights = -min(0.35, st.clipped * 4) }
        if st.p5 * k < 0.04 && !lowKey && !mono { d.shadows = 0.12 }

        // Weißabgleich: Grauwelt stimmt nur bei wenig echter Farbe. Je bunter, desto weniger wird korrigiert,
        // und ein Rest Stimmung bleibt immer (Kunstlicht darf warm bleiben).
        let trust = max(0, 1 - st.colorfulness / 60)
        let amt = mono ? 1.0 : 0.5 * trust
        let R = pow(st.gains.r / st.gains.b, amt)
        let lim = mono ? 0.6 : 0.3
        d.temperature = max(-lim, min(lim, (R - 1) / (0.12 * (R + 1))))
        let gg = pow(st.gains.g / ((st.gains.r + st.gains.b) / 2), amt)
        d.tint = max(-lim, min(lim, (1 - gg) / 0.08 * 0.5))

        // Schwarz- und Weißpunkt nach der Belichtung
        // nur echte Lücken an den Enden schließen, nie die Belichtung wieder aufheben
        d.black = min(0.1, max(0, st.p1 * k - 0.015))
        let top = st.p99 * k
        d.white = top < 0.88 && ev >= 0 ? max(0.85, top + 0.03) : 1
        return d
    }

    private static func has(_ labels: [(String, Float)], _ keys: [String], min: Float = 0.2) -> Bool {
        labels.contains { l in l.1 >= min && keys.contains { l.0.contains($0) } }
    }

    /// Wählt Grundkorrektur und Look und schreibt beides in die Bearbeitung. Geometrie bleibt unverändert.
    static func apply(to p: inout EditParams, image: CIImage, style: EditStyle, quiet: Bool = false) -> Result {
        let labels = classify(image)
        let st = measure(image)
        let faces = faceShare(image)

        let night = (has(labels, ["night", "fireworks", "concert", "nightclub", "neon"], min: 0.3) && st.p50 < 0.32)
            || (st.p50 < 0.14 && st.p95 > 0.5)
        let sunset = has(labels, ["sunset", "sunrise", "dusk"], min: 0.25)
        let food = has(labels, ["food", "dessert", "drink", "meal", "baked", "fruit", "coffee", "cake", "pizza", "sushi"])
        let flowers = has(labels, ["flower", "blossom", "garden"])
        let plants = has(labels, ["plant", "tree", "foliage", "leaf", "forest", "grass"])
        let water = has(labels, ["beach", "ocean", "sea", "lake", "water", "pool", "snow", "sky", "cloud"])
        let people = faces > 0.01 || has(labels, ["people", "portrait", "adult", "child", "baby", "selfie", "face"], min: 0.35)
        let animal = has(labels, ["animal", "dog", "cat", "bird", "pet", "horse"])
        let lines = has(labels, ["building", "architecture", "structure", "cityscape", "skyscraper", "bridge", "street", "road",
                                 "tower", "stairs", "lamp", "light", "ceiling", "interior", "room", "indoor", "window", "shadow"], min: 0.15)

        // Farbe oder Schwarzweiß
        let colourMatters = food || flowers || sunset || (people && faces > 0.03) || (st.colorfulness > 38)
        let strongTones = st.range > 0.5 || (st.p99 > 0.9 && st.p5 < 0.12)
        let mixedLight = st.cast > 0.3
        var mono = false
        if !colourMatters {
            if st.colorfulness < 16 && strongTones { mono = true }
            if st.colorfulness < 24 && strongTones && (lines || mixedLight) { mono = true }
            if night && st.colorfulness < 20 { mono = true }
        }
        if style == .vivid && st.colorfulness > 12 { mono = false }

        let lowKey = (night || (mono && st.p50 < 0.3)) && st.p95 > 0.45
        var d = base(st, lowKey: lowKey, mono: mono)

        let look: String
        let why: String
        if mono {
            if st.range > 0.62 || night {
                look = "Mono"; why = "Kaum echte Farbe, starkes Licht und Schatten: Schwarzweiß mit Kontrast"
            } else if st.range < 0.4 {
                look = "Silber"; why = "Wenig Farbe, weiche Tonwerte: sanftes Schwarzweiß"
            } else {
                look = "Mono"; why = "Formen und Linien tragen das Bild: Schwarzweiß"
            }
        } else if night {
            look = "Nacht"; why = "Nachtlicht: Lichter schützen, Schatten bleiben dunkel"
        } else if sunset {
            look = "Honig"; why = "Abendlicht: warm lassen, Lichter weich"
        } else if food {
            look = st.p50 < 0.4 ? "Honig" : "Album"; why = "Essen: warm und hell, Farben appetitlich"
            d.exposure += 0.04
        } else if people {
            look = "Album"; why = "Menschen: weiche Lichter, natürliche Haut"
        } else if flowers || plants {
            look = st.range < 0.45 ? "Terra" : "Klar"; why = "Pflanzen: klare, ehrliche Farben"
        } else if water {
            look = st.colorfulness > 30 ? "Hafen" : "Klar"; why = "Wasser und Himmel: kühl und klar"
        } else if animal {
            look = "Album"; why = "Tier: warm und ruhig"
        } else if lines && st.colorfulness > 24 {
            look = "Kino"; why = "Stadt und Räume mit Farbe: leichte Kinofarben"
        } else if st.range < 0.38 {
            look = "Archiv"; why = "Flaches Licht: matter Film-Look statt erzwungenem Kontrast"
        } else {
            look = "Natur"; why = "Ausgeglichene Szene: natürlich entwickelt"
        }

        // Vorschlag von Apple Intelligence: zählt, solange er nicht gegen die Messung arbeitet.
        // Schwarzweiß gegen Farbe entscheiden die Regeln (Farbigkeit, Gesichter, Essen); innerhalb
        // von Farbe oder Schwarzweiß darf die KI den Look wählen.
        var lookName = look
        var aiNote = ""
        if let ai = p.aiLook, let r = LookRecipe.named(ai) {
            if r.isMono == mono {
                if ai != look { aiNote = " · Stimmung von Apple Intelligence: \(ai)" }
                lookName = ai
            } else if r.isMono && !colourMatters && st.colorfulness < 30 && strongTones {
                lookName = ai; aiNote = " · Apple Intelligence: Schwarzweiß, Regeln erlauben es"
                d = base(st, lowKey: lowKey, mono: true)
            } else {
                aiNote = " · Vorschlag \(ai) verworfen, die Messung spricht dagegen"
            }
        }

        // Licht und Farbe zurücksetzen, Geometrie behalten
        var out = EditParams()
        out.aspect = p.aspect; out.crop = p.crop; out.straighten = p.straighten
        out.keystone = p.keystone; out.fov = p.fov; out.zoomFactor = p.zoomFactor
        out.info = p.info; out.frame = p.frame; out.dateStamp = p.dateStamp; out.caption = p.caption; out.aiLook = p.aiLook
        out.dev = d
        var recipe = LookRecipe.named(lookName) ?? LookRecipe.all[0]
        switch style {
        case .natural:
            recipe.grain *= 0.5; recipe.halation *= 0.5; recipe.vignette *= 0.5
        case .vivid:
            recipe.vibrance += 0.08; recipe.grain = 0
        case .film:
            recipe.grain = max(recipe.grain, 0.12)
        }
        // Gelernt: hat der Nutzer diesen Look oft gegen einen anderen getauscht, den nehmen
        // Serie: gleiche Szene kurz hintereinander bekommt denselben Look, damit die Fotos zusammenpassen
        let labelSet = Set(labels.prefix(4).map { $0.0 })
        AutoRecipe.lastLock.lock()
        let last = AutoRecipe.last
        AutoRecipe.lastLock.unlock()
        var series = false
        var picked = false
        if let l = last, Date().timeIntervalSince(l.time) < 90, !l.labels.isDisjoint(with: labelSet),
           abs(l.colorfulness - st.colorfulness) < 15, let same = LookRecipe.named(l.look), same.isMono == recipe.isMono {
            recipe = same
            series = true
        }
        if let pref = DevLog.preferred(instead: recipe.name), !series, var alt = LookRecipe.named(pref) {
            alt.grain = min(alt.grain, recipe.grain + 0.05)
            recipe = alt
        }
        // Im Sucher gewählt: Der Fotograf hat das Bild schon mit diesem Look gesehen
        if let name = p.pickedLook, let mine = LookRecipe.named(name) {
            if mine.isMono != recipe.isMono { out.dev = base(st, lowKey: lowKey, mono: mine.isMono) }
            recipe = mine.scaled(p.pickedAmount ?? 1)
            series = false
            picked = true
        } else if p.lut != nil {
            // Eigene LUT: nur Grundkorrektur, den Look macht die LUT
            if recipe.isMono { out.dev = base(st, lowKey: lowKey, mono: false) }
            recipe = LookRecipe.all[0]
            picked = true
        }
        // An Profi-Fotos angepasst: Farbe und Kontrast zum Ziel hin schieben, nicht darüber hinaus
        let tg = DevTargets.shared
        if !recipe.isMono && !picked {
            let colourGap = (tg.colorful - st.colorfulness) / max(tg.colorful, 1)
            recipe.vibrance += max(-0.12, min(0.1, colourGap * 0.15))
            if st.range < tg.range * 0.8 { recipe.levels = min(1, recipe.levels + 0.25) }
        }
        recipe.apply(to: &out)
        if let own = p.lut { out.lut = own; out.lutAmount = p.lutAmount }
        out.pickedLook = p.pickedLook; out.pickedAmount = p.pickedAmount
        out.flash = p.flash; out.sun = p.sun; out.haze = p.haze
        if faces > 0.02 && !recipe.isMono && !picked { out.lookAmount = 0.8 }   // Porträts: Look etwas zurücknehmen
        if st.clipped > 0.004 { out.highlights = min(out.highlights, -0.15) }
        if !quiet && !picked {
            AutoRecipe.lastLock.lock()
            AutoRecipe.last = (Date(), recipe.name, labelSet, st.colorfulness)
            AutoRecipe.lastLock.unlock()
        }
        // Haut schützen, wenn Gesichter im Bild sind
        if faces > 0.005 { out.skinProtect = 0.7 }
        // Dunkle Szenen oder hohe ISO: vor dem Korn entrauschen
        let iso = Double(p.info.iso?.filter { $0.isNumber } ?? "") ?? 0
        if iso >= 800 || st.p50 < 0.18 { out.denoise = min(1, max(0.3, iso / 3200)) }
        out.autoLook = recipe.name
        out.autoLabels = labels.prefix(3).map { $0.0 }
        if DevLog.enabled && !quiet {
            var rec = DevLog.DevelopRecord()
            rec.labels = labels.prefix(6).map { "\($0.0) \(String(format: "%.2f", $0.1))" }
            rec.faces = faces
            rec.colorfulness = st.colorfulness; rec.cast = st.cast; rec.p1 = st.p1; rec.p50 = st.p50; rec.p99 = st.p99
            rec.range = st.range; rec.clipped = st.clipped
            rec.look = recipe.name; rec.reason = why + aiNote + (series ? " · wie das Foto davor (Serie)" : "")
            rec.exposure = d.exposure; rec.temperature = d.temperature; rec.tint = d.tint; rec.black = d.black; rec.white = d.white
            DevLog.shared.develop(rec)
        }
        let frame = AppSettings.shared.developFrame
        if let f = FrameStyle(rawValue: frame), p.frame == .plain { out.frame = f }
        p = out
        return Result(name: recipe.name, reason: picked ? "Im Sucher gewählt: \(out.lut != nil ? "eigene LUT" : recipe.name)" : why + aiNote)
    }
}
