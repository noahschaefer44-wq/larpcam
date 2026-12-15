import SwiftUI
import UIKit
#if canImport(FoundationModels)
import FoundationModels
#endif
#if canImport(ImagePlayground)
import ImagePlayground
#endif

// MARK: Prompt-Bibliothek

struct PromptTemplate: Identifiable, Hashable, Codable {
    var id = UUID().uuidString
    var title: String
    var category: String
    var text: String
}

/// Eigene Prompts von LarpCam, sortiert nach Rollen und Motiven
enum PromptLibrary {
    static let all: [PromptTemplate] = [
        // Larp-Klassiker
        .init(title: "Magazin-Cover", category: "Larp", text: "Mach aus meinem Foto das Titelbild eines Modemagazins mit großem Titel und drei kurzen Schlagzeilen"),
        .init(title: "Rockstar", category: "Larp", text: "Stell mich auf eine große Festivalbühne mit Lichtshow, Nebel und Publikum"),
        .init(title: "Filmplakat", category: "Larp", text: "Mach daraus ein Kinoplakat im Stil der 80er mit Filmtitel und Darstellerzeile"),
        .init(title: "Album-Cover", category: "Larp", text: "Gestalte ein Album-Cover mit meinem Foto, minimalistisch, mit Bandnamen und Albumtitel"),
        .init(title: "Superheld", category: "Larp", text: "Mach mich zu einem Superhelden mit Umhang auf einem Hochhausdach bei Sonnenuntergang"),
        .init(title: "Detektiv", category: "Larp", text: "Film-noir-Szene: ich als Detektiv im Regen unter einer Straßenlaterne, Schwarzweiß"),
        .init(title: "Red Carpet", category: "Larp", text: "Setz mich auf einen roten Teppich mit Blitzlichtern und Fotografen im Hintergrund"),
        .init(title: "Startup-Gründer", category: "Larp", text: "Mach daraus ein Pressefoto für ein Tech-Magazin, modernes Büro, selbstbewusste Haltung"),
        // Stil
        .init(title: "Anime", category: "Stil", text: "Verwandle das Foto in eine Szene aus einem Anime-Film"),
        .init(title: "3D-Animation", category: "Stil", text: "Mach mich zu einer 3D-Animationsfigur wie aus einem modernen Animationsfilm"),
        .init(title: "Comic", category: "Stil", text: "Zeichne das Foto als Superhelden-Comic-Panel mit Sprechblase"),
        .init(title: "Ölgemälde", category: "Stil", text: "Male das Foto als klassisches Ölgemälde in einem Goldrahmen"),
        .init(title: "Cyberpunk", category: "Stil", text: "Versetz die Szene in eine Cyberpunk-Stadt bei Nacht mit Neonlicht"),
        .init(title: "90er-Wegwerfkamera", category: "Stil", text: "Lass das Foto aussehen wie mit einer Wegwerfkamera aus den 90ern mit Blitz und Datumsstempel"),
        .init(title: "Lego", category: "Stil", text: "Bau die Szene aus bunten Klemmbausteinen nach, ich als Minifigur"),
        // Orte
        .init(title: "Amalfiküste", category: "Ort", text: "Setz mich an die Amalfiküste, gleiche Pose, gleiches Licht"),
        .init(title: "Tokio bei Nacht", category: "Ort", text: "Stell mich nach Shibuya in Tokio bei Nacht mit Leuchtreklamen"),
        .init(title: "Berggipfel", category: "Ort", text: "Setz mich auf einen Berggipfel über den Wolken bei Sonnenaufgang"),
        .init(title: "Pariser Café", category: "Ort", text: "Setz mich in ein Pariser Straßencafé mit Croissant und Kaffee"),
        // Saison
        .init(title: "Winter", category: "Saison", text: "Mach daraus eine Winterszene mit Schnee und warmem Gegenlicht"),
        .init(title: "Herbst", category: "Saison", text: "Herbststimmung mit goldenem Laub und tief stehender Sonne"),
        // Motive
        .init(title: "Kochbuch-Foto", category: "Motiv", text: "Mach daraus ein Foto für ein Kochbuch, Draufsicht, Holztisch, frische Zutaten daneben"),
        .init(title: "Werbefoto", category: "Motiv", text: "Inszeniere das Produkt als Werbefoto auf einem Sockel mit weichem Studiolicht"),
        .init(title: "Königliches Haustier", category: "Motiv", text: "Mal mein Haustier als königliches Porträt mit Krone und Samtmantel"),
        .init(title: "Blumen-Kunstdruck", category: "Motiv", text: "Mach aus der Blume eine botanische Illustration wie aus einem alten Naturbuch"),
        .init(title: "Architektur-Skizze", category: "Motiv", text: "Zeichne das Gebäude als Architektenskizze mit Bleistift und Aquarell")
    ]

    static var categories: [String] { ["Für dich", "Larp", "Stil", "Ort", "Saison", "Motiv", "Eigene"] }

    /// Vorschläge passend zum erkannten Motiv der Auto-Bearbeitung
    static func suggested(for recipe: String?) -> [PromptTemplate] {
        let map: [String: [String]] = [
            "Porträt": ["Magazin-Cover", "Red Carpet", "Anime", "Rockstar"],
            "Essen": ["Kochbuch-Foto", "Pariser Café", "Ölgemälde"],
            "Tier": ["Königliches Haustier", "3D-Animation", "Comic"],
            "Blumen und Pflanzen": ["Blumen-Kunstdruck", "Ölgemälde", "Herbst"],
            "Architektur": ["Architektur-Skizze", "Cyberpunk", "Detektiv"],
            "Fahrzeug": ["Filmplakat", "Cyberpunk", "Werbefoto"],
            "Landschaft": ["Winter", "Herbst", "Ölgemälde"],
            "Nacht": ["Tokio bei Nacht", "Cyberpunk", "Detektiv"],
            "Schwarzweiß": ["Detektiv", "Album-Cover", "Filmplakat"]
        ]
        let titles = map[recipe ?? ""] ?? ["Magazin-Cover", "Anime", "Filmplakat", "Amalfiküste"]
        return titles.compactMap { t in all.first { $0.title == t } }
    }

    // Eigene Prompts
    static func saved() -> [PromptTemplate] {
        guard let d = UserDefaults.standard.data(forKey: "savedPrompts"),
              let list = try? JSONDecoder().decode([PromptTemplate].self, from: d) else { return [] }
        return list
    }

    static func save(_ text: String) {
        var list = saved()
        list.insert(PromptTemplate(title: String(text.prefix(28)), category: "Eigene", text: text), at: 0)
        if let d = try? JSONEncoder().encode(Array(list.prefix(50))) { UserDefaults.standard.set(d, forKey: "savedPrompts") }
    }
}

// MARK: Ziele

enum PromptTarget: String, CaseIterable, Identifiable {
    case diffusion = "Stable Diffusion", playground = "Image Playground", chatgpt = "ChatGPT", gemini = "Gemini", claude = "Claude"
    var id: String { rawValue }

    var local: Bool { self == .playground || self == .diffusion }

    /// Web-Adresse mit vorausgefülltem Prompt, wo die Seite das unterstützt
    func url(_ prompt: String) -> URL? {
        let q = prompt.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        switch self {
        case .playground, .diffusion: return nil
        case .chatgpt: return URL(string: "https://chatgpt.com/?q=" + q)
        case .claude: return URL(string: "https://claude.ai/new?q=" + q)
        case .gemini: return URL(string: "https://gemini.google.com/app")
        }
    }
}

// MARK: Mini-KI: Prompts verbessern

struct PromptContext {
    var subject: String?          // z. B. "Porträt", "Essen"
    var hasPerson = false
    var aspect = "3:4"
}

/// Verbessert selbst geschriebene Prompts. Mit Apple Intelligence (ab iOS 26) schreibt Apples
/// Sprachmodell auf dem Gerät den Prompt neu; ohne greift ein Regelwerk, das Stil, Licht,
/// Bildaufbau und das Bewahren von Gesicht und Pose ergänzt.
enum PromptOptimizer {
    static var languageModelAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            if case .available = SystemLanguageModel.default.availability { return true }
        }
        #endif
        return false
    }

    static func improve(_ text: String, context: PromptContext, target: PromptTarget) async -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return text }
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *), languageModelAvailable {
            if let out = try? await improveWithModel(trimmed, context: context, target: target), !out.isEmpty { return out }
        }
        #endif
        return rules(trimmed, context: context, target: target)
    }

    #if canImport(FoundationModels)
    @available(iOS 26.0, *)
    private static func improveWithModel(_ text: String, context: PromptContext, target: PromptTarget) async throws -> String {
        let instructions = """
        Du bist Experte für Prompts von Bild-KIs. Der Nutzer will ein angehängtes Foto bearbeiten lassen.
        Verbessere seinen Prompt: Behalte die Absicht genau bei. Ergänze konkreten Stil, Licht, Farbstimmung,
        Bildaufbau und Details. Sag ausdrücklich, was vom Original erhalten bleiben soll (bei Personen: Gesicht,
        Gesichtszüge, Hautton, Frisur und Pose). Nenne, was vermieden werden soll. Schreibe auf Deutsch,
        höchstens 90 Wörter, nur den fertigen Prompt ohne Einleitung und ohne Anführungszeichen.
        """
        let session = LanguageModelSession(instructions: instructions)
        var ask = "Prompt des Nutzers: \(text)\nZiel: \(target.rawValue)\nFormat: \(context.aspect)"
        if let s = context.subject { ask += "\nErkanntes Motiv: \(s)" }
        if context.hasPerson { ask += "\nAuf dem Foto ist eine Person." }
        if target == .playground {
            ask += "\nGib stattdessen nur 2 bis 4 kurze Stichworte zurück, je höchstens vier Wörter, durch Kommas getrennt."
        }
        if target == .diffusion {
            ask += "\nDas Ziel ist Stable Diffusion 1.5. Antworte stattdessen auf ENGLISCH als Liste kurzer Begriffe, durch Kommas getrennt, höchstens 60 Wörter: Motiv, Stil, Licht, Farben, Kamera und Qualität. Keine ganzen Sätze."
        }
        let r = try await session.respond(to: ask)
        return r.content.trimmingCharacters(in: CharacterSet(charactersIn: "\"„“ \n"))
    }
    #endif

    private static let styles: [(keys: [String], text: String, drawn: Bool)] = [
        (["anime", "manga"], "im Stil eines japanischen Anime-Films, klare Konturen, weiche Cel-Schattierung, leuchtende Farben", true),
        (["pixar", "3d", "animation", "animationsfilm"], "als 3D-Animationsfigur wie aus einem modernen Animationsfilm, weiche Studiobeleuchtung, ausdrucksstarke Augen", true),
        (["comic", "superheld"], "als Comic-Panel mit kräftigen Tuschelinien, Rasterpunkten und dynamischer Perspektive", true),
        (["öl", "gemälde", "gemalt", "malerei"], "als Ölgemälde mit sichtbaren Pinselstrichen und warmem Galerielicht", true),
        (["aquarell"], "als Aquarell mit weichen Farbverläufen auf strukturiertem Papier", true),
        (["skizze", "bleistift", "zeichnung"], "als Bleistiftzeichnung mit feinen Schraffuren", true),
        (["lego", "klemmbaustein"], "aus Klemmbausteinen gebaut, Plastikglanz, Spielzeug-Makrofoto", true),
        (["cyberpunk", "neon"], "Cyberpunk-Stadt bei Nacht, Neonreklamen in Magenta und Cyan, nasse Straßen mit Spiegelungen", false),
        (["magazin", "cover", "titelbild"], "als Titelbild eines Hochglanzmagazins, Studiolicht, saubere Typografie mit Platz für Schlagzeilen", false),
        (["film", "kino", "plakat", "poster"], "als Kinoplakat mit dramatischem Licht, Filmtitel und Darstellerzeile", false),
        (["90er", "retro", "vintage", "wegwerf"], "wie mit einer Wegwerfkamera aus den 90ern: direkter Blitz, leichtes Korn, warme Farben, Datumsstempel", false),
        (["bühne", "konzert", "festival", "rockstar"], "große Bühne mit Gegenlicht, Lichtkegeln, Nebel und jubelndem Publikum", false),
        (["strand", "urlaub", "meer", "küste"], "sonniger Urlaubsort am Meer, goldenes Nachmittagslicht, türkises Wasser", false),
        (["winter", "schnee"], "verschneite Winterlandschaft, fallende Schneeflocken, warmes Gegenlicht", false),
        (["herbst"], "Herbststimmung mit goldenem Laub und tief stehender Sonne", false),
        (["nacht", "stadt"], "Stadt bei Nacht mit Bokeh-Lichtern im Hintergrund", false),
        (["noir", "detektiv"], "Film-noir-Ästhetik, harte Schatten, Regen, Schwarzweiß", false)
    ]

    /// Englische Begriffe für Stable Diffusion, das deutsche Sätze kaum versteht
    private static let english: [(keys: [String], text: String)] = [
        (["anime", "manga"], "anime style, cel shading, studio ghibli inspired, vibrant colors"),
        (["pixar", "3d", "animation"], "3d animated character, pixar style, soft studio lighting, expressive eyes"),
        (["comic", "superheld"], "comic book panel, bold ink lines, halftone dots, dynamic angle, superhero"),
        (["öl", "gemälde", "gemalt", "malerei"], "oil painting, visible brush strokes, warm gallery light"),
        (["aquarell"], "watercolor painting, soft gradients, textured paper"),
        (["skizze", "bleistift", "zeichnung"], "pencil sketch, fine hatching, graphite"),
        (["lego", "klemmbaustein"], "made of lego bricks, plastic toy, macro photo"),
        (["cyberpunk", "neon"], "cyberpunk city at night, neon signs, magenta and cyan, wet street reflections"),
        (["magazin", "cover", "titelbild"], "glossy magazine cover, studio lighting, fashion photography"),
        (["film", "kino", "plakat", "poster"], "cinematic movie poster, dramatic lighting, film still"),
        (["90er", "retro", "vintage", "wegwerf"], "90s disposable camera photo, direct flash, film grain, warm colors"),
        (["bühne", "konzert", "festival", "rockstar"], "rock star on a big stage, backlight, light beams, fog, crowd"),
        (["strand", "urlaub", "meer", "küste"], "sunny beach, golden afternoon light, turquoise water"),
        (["winter", "schnee"], "snowy winter landscape, falling snowflakes, warm backlight"),
        (["herbst"], "autumn, golden leaves, low sun"),
        (["nacht", "stadt"], "city at night, bokeh lights"),
        (["noir", "detektiv"], "film noir, hard shadows, rain, black and white"),
        (["model", "mode", "fashion"], "fashion editorial, model pose"),
        (["astronaut", "weltall", "space"], "astronaut, outer space, stars, earth in background"),
        (["fantasy", "elfe", "magie", "zauber"], "fantasy art, magical glow, enchanted forest"),
        (["porträt", "portrait"], "portrait, 85mm lens, shallow depth of field")
    ]

    static let negativeDiffusion = "lowres, blurry, deformed hands, extra fingers, extra limbs, bad anatomy, watermark, text, logo, jpeg artifacts, oversaturated"

    static func diffusionRules(_ text: String, context: PromptContext) -> String {
        let lower = text.lowercased()
        var parts = english.filter { e in e.keys.contains { lower.contains($0) } }.map(\.text)
        if parts.isEmpty { parts.append(text) }
        if context.hasPerson || context.subject == "Porträt" { parts.append("same person, detailed face") }
        parts.append("highly detailed, sharp focus, professional photography, beautiful lighting")
        return parts.joined(separator: ", ")
    }

    /// Regelwerk ohne Sprachmodell
    static func rules(_ text: String, context: PromptContext, target: PromptTarget) -> String {
        let lower = text.lowercased()
        let hits = styles.filter { s in s.keys.contains { lower.contains($0) } }
        let drawn = hits.contains { $0.drawn }
        if target == .diffusion { return diffusionRules(text, context: context) }
        if target == .playground {
            var concepts = [text]
            concepts += hits.prefix(2).map { $0.text.components(separatedBy: ",").first ?? $0.text }
            return concepts.joined(separator: ", ")
        }
        var parts: [String] = []
        var intent = text
        if let last = intent.last, ".!?".contains(last) { intent.removeLast() }
        parts.append("Bearbeite das angehängte Foto: " + intent)
        parts += hits.prefix(3).map { $0.text.prefix(1).uppercased() + $0.text.dropFirst() }
        if context.hasPerson || context.subject == "Porträt" {
            parts.append("Behalte Gesicht, Gesichtszüge, Hautton, Frisur und Pose der Person exakt bei, sie muss klar wiedererkennbar bleiben")
        } else if let s = context.subject {
            parts.append("Das Hauptmotiv (\(s)) bleibt in Form und Position erhalten")
        }
        parts.append(drawn ? "Stimmige Farbpalette, saubere Details, ausgewogener Bildaufbau"
                           : "Fotorealistisch, natürliches Licht passend zur Szene, hohe Detailtiefe, geringe Schärfentiefe")
        parts.append("Vermeide zusätzliche Personen, verformte Hände und Text, der nicht verlangt wurde")
        parts.append("Seitenverhältnis \(context.aspect)")
        return parts.joined(separator: ". ") + "."
    }
}

// MARK: Ansicht

struct PromptSheet: View {
    let image: UIImage?
    let context: PromptContext
    let recipe: String?
    var onGenerated: (URL) -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var target: PromptTarget = .chatgpt
    @State private var strength = 0.55
    @ObservedObject private var sd = Diffusion.shared
    @State private var category = "Für dich"
    @State private var improving = false
    @State private var playground = false
    @State private var share = false
    @State private var note: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    TextEditor(text: $text)
                        .font(.system(size: 16))
                        .scrollContentBackground(.hidden)
                        .padding(12)
                        .frame(minHeight: 120)
                        .background(Palette.s1, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(alignment: .topLeading) {
                            if text.isEmpty {
                                Text("Was soll mit dem Foto passieren?")
                                    .foregroundStyle(Palette.mut)
                                    .padding(.horizontal, 17)
                                    .padding(.vertical, 20)
                                    .allowsHitTesting(false)
                            }
                        }

                    HStack(spacing: 8) {
                        Button {
                            improving = true
                            Task {
                                text = await PromptOptimizer.improve(text, context: context, target: target)
                                improving = false
                            }
                        } label: {
                            HStack(spacing: 6) {
                                if improving { ProgressView().controlSize(.small).tint(Palette.onAcc) }
                                Text("Prompt verbessern")
                            }
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Palette.onAcc)
                            .padding(.horizontal, 16)
                            .frame(height: 40)
                        }
                        .buttonStyle(PressStyle())
                        .glass(Capsule(), tint: Palette.acc)
                        .disabled(text.isEmpty || improving)

                        Button("Speichern") {
                            PromptLibrary.save(text)
                            note = "Gespeichert unter Eigene"
                        }
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Palette.ink)
                        .padding(.horizontal, 16)
                        .frame(height: 40)
                        .glass(Capsule())
                        .disabled(text.isEmpty)
                    }
                    Text(PromptOptimizer.languageModelAvailable
                         ? "Verbessert mit Apple Intelligence auf dem iPhone"
                         : "Verbessert mit dem LarpCam-Regelwerk. Mit Apple Intelligence (iOS 26) schreibt eine KI auf dem iPhone mit")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.mut)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Senden an")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Palette.sec)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(PromptTarget.allCases) { t in
                                    Button { target = t } label: {
                                        Text(t.rawValue + (t.local ? " · lokal" : ""))
                                            .font(.system(size: 14, weight: .medium))
                                            .foregroundStyle(target == t ? Palette.acc : Palette.sec)
                                            .padding(.horizontal, 14)
                                            .frame(height: 34)
                                    }
                                    .glass(Capsule())
                                }
                            }
                        }
                        if target == .diffusion {
                            diffusionPanel
                        }
                        Button { send() } label: {
                            Text(target.local ? "Auf dem iPhone erzeugen" : "Foto und Prompt an \(target.rawValue)")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(Palette.onAcc)
                                .frame(maxWidth: .infinity, minHeight: 48)
                        }
                        .buttonStyle(PressStyle())
                        .glass(Capsule(), tint: Palette.acc)
                        .disabled(text.isEmpty || (target == .diffusion && !diffusionIdle))
                        if !target.local {
                            Button("Lieber über das Teilen-Menü an die App") { share = true }
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(Palette.ink)
                        }
                        Text(target == .diffusion
                             ? "Stable Diffusion rechnet auf dem iPhone, das Foto bleibt auf dem Gerät. Prompts auf Englisch wirken am besten, „Prompt verbessern“ übersetzt"
                             : target.local
                             ? "Image Playground rechnet auf dem iPhone, das Foto bleibt auf dem Gerät"
                             : "Das Foto verlässt dabei dein iPhone und geht an \(target.rawValue). Es liegt in der Zwischenablage, im Chat einfach einfügen")
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.mut)
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(PromptLibrary.categories, id: \.self) { c in
                                    Button { category = c } label: {
                                        Text(c)
                                            .font(.system(size: 13, weight: .medium))
                                            .foregroundStyle(category == c ? Palette.acc : Palette.mut)
                                            .padding(.horizontal, 10)
                                            .frame(height: 28)
                                    }
                                }
                            }
                        }
                        ForEach(list) { t in
                            Button { text = t.text } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(t.title).font(.system(size: 15, weight: .medium)).foregroundStyle(Palette.ink)
                                    Text(t.text).font(.system(size: 13)).foregroundStyle(Palette.sec).multilineTextAlignment(.leading)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(14)
                                .background(Palette.s1, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            .buttonStyle(PressStyle())
                        }
                    }
                }
                .padding(20)
            }
            .background(Palette.bg)
            .navigationTitle("Prompt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Fertig") { dismiss() } } }
            .sheet(isPresented: $share) {
                ActivityView(items: shareItems)
                    .presentationDetents([.medium, .large])
            }
            .alert(note ?? "", isPresented: Binding(get: { note != nil }, set: { if !$0 { note = nil } })) {
                Button("OK", role: .cancel) {}
            }
            .modifier(PlaygroundSheet(isPresented: $playground, concept: text, image: image, onCompletion: onGenerated))
        }
        .tint(Palette.acc)
        .preferredColorScheme(.dark)
    }

    private var shareItems: [Any] {
        var items: [Any] = [text]
        if let image { items.insert(image, at: 0) }
        return items
    }

    private var list: [PromptTemplate] {
        switch category {
        case "Für dich": return PromptLibrary.suggested(for: recipe)
        case "Eigene": return PromptLibrary.saved()
        default: return PromptLibrary.all.filter { $0.category == category }
        }
    }

    private var diffusionIdle: Bool {
        switch sd.state {
        case .ready, .failed: return sd.installed
        default: return false
        }
    }

    @ViewBuilder
    private var diffusionPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch sd.state {
            case .missing:
                Button { sd.download() } label: {
                    Text("KI-Paket laden (\(Diffusion.downloadSize), WLAN empfohlen)")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Palette.ink)
                        .padding(.horizontal, 14)
                        .frame(height: 36)
                }
                .glass(Capsule())
            case .downloading(let p):
                ProgressView(value: p) { Text("Lädt  \(Int(p * 100)) %").font(.system(size: 13)).foregroundStyle(Palette.sec) }
                Button("Abbrechen") { sd.cancel() }.font(.system(size: 13))
            case .unpacking:
                ProgressView { Text("Wird entpackt").font(.system(size: 13)).foregroundStyle(Palette.sec) }
            case .loading:
                ProgressView { Text("Modell startet, beim ersten Mal bis zu zwei Minuten").font(.system(size: 13)).foregroundStyle(Palette.sec) }
            case .generating(let p):
                ProgressView(value: p) { Text("Erzeugt  \(Int(p * 100)) %").font(.system(size: 13)).foregroundStyle(Palette.sec) }
            case .failed(let m):
                Text(m).font(.system(size: 13)).foregroundStyle(Palette.mut)
                if !sd.installed { Button("Erneut laden") { sd.download() }.font(.system(size: 13)) }
            case .ready:
                EmptyView()
            }
            if sd.installed && image != nil {
                HStack(spacing: 12) {
                    Text("Nah am Foto").font(.system(size: 13)).foregroundStyle(Palette.sec)
                    ValueSlider(value: $strength, range: 0.2...0.9)
                    Text("Frei").font(.system(size: 13)).foregroundStyle(Palette.sec)
                }
            }
        }
    }

    private func send() {
        UIPasteboard.general.string = text
        if target == .diffusion {
            let prompt = text, start = image, s = Float(strength)
            Task {
                if let url = await sd.generate(prompt: prompt, negative: PromptOptimizer.negativeDiffusion, start: start, strength: s) {
                    onGenerated(url)
                    note = "Fertig. Das Bild liegt in der Bibliothek"
                }
            }
            return
        }
        if target.local {
            if PlaygroundSheet.supported { playground = true } else {
                note = "Image Playground braucht ein iPhone mit Apple Intelligence. Wähle sonst eine Web-KI"
            }
            return
        }
        // In der App teilen klappt am besten: Foto und Text landen zusammen im neuen Chat.
        // Ohne App: Foto in die Zwischenablage, Seite mit Prompt öffnen, dort einfügen.
        if let img = image { UIPasteboard.general.image = img }
        guard let url = target.url(text) else { share = true; return }
        // Erst die App versuchen, sonst im Browser. Das Foto liegt in der Zwischenablage zum Einfügen.
        UIApplication.shared.open(url, options: [.universalLinksOnly: true]) { opened in
            if !opened { UIApplication.shared.open(url) }
        }
    }
}

/// Apples Image Playground als Blatt, nur wo verfügbar (iOS 18.1 mit Apple Intelligence)
struct PlaygroundSheet: ViewModifier {
    @Binding var isPresented: Bool
    let concept: String
    let image: UIImage?
    let onCompletion: (URL) -> Void

    static var supported: Bool {
        #if canImport(ImagePlayground)
        if #available(iOS 18.1, *) { return ImagePlaygroundViewController.isAvailable }
        #endif
        return false
    }

    func body(content: Content) -> some View {
        #if canImport(ImagePlayground)
        if #available(iOS 18.1, *) {
            content.imagePlaygroundSheet(isPresented: $isPresented,
                                         concepts: concept.split(separator: ",").map { ImagePlaygroundConcept.text(String($0).trimmingCharacters(in: .whitespaces)) },
                                         sourceImage: image.map { Image(uiImage: $0) },
                                         onCompletion: { url in onCompletion(url) },
                                         onCancellation: {})
        } else {
            content
        }
        #else
        content
        #endif
    }
}
