import SwiftUI

enum AIMode: String, CaseIterable, Identifiable {
    case ensemble, apple, nima
    var id: String { rawValue }
    var title: String {
        switch self {
        case .ensemble: return "Alle drei Modelle"
        case .apple: return "Nur Apple"
        case .nima: return "Nur NIMA"
        }
    }
    var detail: String {
        switch self {
        case .ensemble:
            return "Apples Ästhetik-Modell, NIMA Ästhetik und NIMA Technik bewerten gemeinsam. Am genauesten, braucht etwas mehr Akku"
        case .apple:
            return "Apples eigenes Modell aus iOS. Bewertet Gesamteindruck und erkennt Gebrauchsfotos wie Dokumente. Am sparsamsten"
        case .nima:
            return "NIMA wurde mit über 250.000 von Menschen bewerteten Fotos trainiert. Es achtet auf Bildwirkung, Schärfe und Rauschen"
        }
    }
}

enum EditStyle: String, CaseIterable, Identifiable {
    case natural, vivid, film
    var id: String { rawValue }
    var title: String {
        switch self {
        case .natural: return "Natürlich"
        case .vivid: return "Kräftig"
        case .film: return "Film"
        }
    }
}

/// Alle Einstellungen, gespeichert in UserDefaults
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let d = UserDefaults.standard

    @Published var onboarded: Bool { didSet { d.set(onboarded, forKey: "onboarded") } }
    @Published var aiMode: AIMode { didSet { d.set(aiMode.rawValue, forKey: "aiMode") } }
    @Published var autoScan: Bool { didSet { d.set(autoScan, forKey: "autoScan") } }
    @Published var autoCapture: Bool { didSet { d.set(autoCapture, forKey: "autoCapture") } }
    @Published var autoZoom: Bool { didSet { d.set(autoZoom, forKey: "autoZoom") } }
    @Published var autoEdit: Bool { didSet { d.set(autoEdit, forKey: "autoEdit") } }
    @Published var editStyle: EditStyle { didSet { d.set(editStyle.rawValue, forKey: "editStyle") } }
    @Published var haptics: Bool { didSet { d.set(haptics, forKey: "haptics") } }
    @Published var showLevel: Bool { didSet { d.set(showLevel, forKey: "showLevel") } }
    @Published var defaultAspect: AspectRatio { didSet { d.set(defaultAspect.rawValue, forKey: "defaultAspect") } }
    @Published var burst: Bool { didSet { d.set(burst, forKey: "burst") } }
    @Published var watermark: Bool { didSet { d.set(watermark, forKey: "watermark") } }
    @Published var photoFormat: String { didSet { d.set(photoFormat, forKey: "photoFormat") } }
    @Published var resolution: Int { didSet { d.set(resolution, forKey: "resolution") } }
    @Published var peaking: Bool { didSet { d.set(peaking, forKey: "peaking") } }
    @Published var peakingColor: String { didSet { d.set(peakingColor, forKey: "peakingColor") } }
    @Published var zebra: Bool { didSet { d.set(zebra, forKey: "zebra") } }
    @Published var zebraLevel: Double { didSet { d.set(zebraLevel, forKey: "zebraLevel") } }
    @Published var falseColor: Bool { didSet { d.set(falseColor, forKey: "falseColor") } }
    @Published var grid: String { didSet { d.set(grid, forKey: "grid") } }
    @Published var gps: Bool { didSet { d.set(gps, forKey: "gps") } }
    @Published var artist: String { didSet { d.set(artist, forKey: "artist") } }
    @Published var filePattern: String { didSet { d.set(filePattern, forKey: "filePattern") } }
    @Published var brightnessBoost: Bool { didSet { d.set(brightnessBoost, forKey: "brightnessBoost") } }
    @Published var dimUI: Bool { didSet { d.set(dimUI, forKey: "dimUI") } }
    @Published var lensLock: Bool { didSet { d.set(lensLock, forKey: "lensLock") } }
    @Published var shutterSound: String { didSet { d.set(shutterSound, forKey: "shutterSound") } }
    @Published var disposableDay: String { didSet { d.set(disposableDay, forKey: "disposableDay") } }
    @Published var voice: Bool { didSet { d.set(voice, forKey: "voice") } }
    @Published var videoQuality: String { didSet { d.set(videoQuality, forKey: "videoQuality") } }
    @Published var videoHUD: String { didSet { d.set(videoHUD, forKey: "videoHUD") } }
    @Published var videoStab: Bool { didSet { d.set(videoStab, forKey: "videoStab") } }
    @Published var videoAudio: Bool { didSet { d.set(videoAudio, forKey: "videoAudio") } }
    @Published var videoFollow: Bool { didSet { d.set(videoFollow, forKey: "videoFollow") } }
    @Published var videoTips: Bool { didSet { d.set(videoTips, forKey: "videoTips") } }
    @Published var timelapseEvery: Int { didSet { d.set(timelapseEvery, forKey: "timelapseEvery") } }
    @Published var speedRamp: Bool { didSet { d.set(speedRamp, forKey: "speedRamp") } }
    @Published var rgbHistogram: Bool { didSet { d.set(rgbHistogram, forKey: "rgbHistogram") } }
    @Published var scannedRecipe: String { didSet { d.set(scannedRecipe, forKey: "scannedRecipe") } }
    @Published var challengeDone: String { didSet { d.set(challengeDone, forKey: "challengeDone") } }
    @Published var disposableUsed: Int { didSet { d.set(disposableUsed, forKey: "disposableUsed") } }

    init() {
        d.register(defaults: ["aiMode": "ensemble", "autoScan": true, "autoCapture": false, "autoZoom": false,
                              "autoEdit": true, "editStyle": "natural", "haptics": true, "showLevel": true,
                              "defaultAspect": "3:4", "burst": true, "watermark": true,
                              "photoFormat": "HEIF", "resolution": 12, "peaking": true, "peakingColor": "Gelb", "zebra": false,
                              "zebraLevel": 0.95, "falseColor": false, "grid": "Aus", "gps": false, "artist": "",
                              "filePattern": "LarpCam_{datum}_{nr}", "brightnessBoost": false, "dimUI": false, "lensLock": false,
                              "shutterSound": "System", "disposableDay": "", "disposableUsed": 0,
                              "voice": false, "rgbHistogram": true, "videoQuality": "2160p60", "videoHUD": "Standard",
                              "videoStab": true, "videoAudio": true, "videoFollow": true, "videoTips": true, "timelapseEvery": 15, "speedRamp": false, "scannedRecipe": "", "challengeDone": ""])
        onboarded = d.bool(forKey: "onboarded")
        aiMode = AIMode(rawValue: d.string(forKey: "aiMode") ?? "") ?? .ensemble
        autoScan = d.bool(forKey: "autoScan")
        autoCapture = d.bool(forKey: "autoCapture")
        autoZoom = d.bool(forKey: "autoZoom")
        autoEdit = d.bool(forKey: "autoEdit")
        editStyle = EditStyle(rawValue: d.string(forKey: "editStyle") ?? "") ?? .natural
        haptics = d.bool(forKey: "haptics")
        showLevel = d.bool(forKey: "showLevel")
        defaultAspect = AspectRatio(rawValue: d.string(forKey: "defaultAspect") ?? "") ?? .r3x4
        burst = d.bool(forKey: "burst")
        watermark = d.bool(forKey: "watermark")
        photoFormat = d.string(forKey: "photoFormat") ?? "HEIF"
        resolution = d.integer(forKey: "resolution")
        peaking = d.bool(forKey: "peaking")
        peakingColor = d.string(forKey: "peakingColor") ?? "Gelb"
        zebra = d.bool(forKey: "zebra")
        zebraLevel = d.double(forKey: "zebraLevel")
        falseColor = d.bool(forKey: "falseColor")
        grid = d.string(forKey: "grid") ?? "Aus"
        gps = d.bool(forKey: "gps")
        artist = d.string(forKey: "artist") ?? ""
        filePattern = d.string(forKey: "filePattern") ?? "LarpCam_{datum}_{nr}"
        brightnessBoost = d.bool(forKey: "brightnessBoost")
        dimUI = d.bool(forKey: "dimUI")
        lensLock = d.bool(forKey: "lensLock")
        shutterSound = d.string(forKey: "shutterSound") ?? "System"
        disposableDay = d.string(forKey: "disposableDay") ?? ""
        disposableUsed = d.integer(forKey: "disposableUsed")
        voice = d.bool(forKey: "voice")
        videoQuality = d.string(forKey: "videoQuality") ?? "2160p60"
        videoHUD = d.string(forKey: "videoHUD") ?? "Standard"
        videoStab = d.bool(forKey: "videoStab")
        videoAudio = d.bool(forKey: "videoAudio")
        videoFollow = d.bool(forKey: "videoFollow")
        videoTips = d.bool(forKey: "videoTips")
        timelapseEvery = d.integer(forKey: "timelapseEvery")
        speedRamp = d.bool(forKey: "speedRamp")
        rgbHistogram = d.bool(forKey: "rgbHistogram")
        scannedRecipe = d.string(forKey: "scannedRecipe") ?? ""
        challengeDone = d.string(forKey: "challengeDone") ?? ""
    }

    /// Für Hintergrund-Threads: direkt aus UserDefaults
    static var currentAIMode: AIMode { AIMode(rawValue: UserDefaults.standard.string(forKey: "aiMode") ?? "") ?? .ensemble }
}

// MARK: Einstellungen

struct SettingsScreen: View {
    var cam: CameraModel? = nil
    @ObservedObject private var s = AppSettings.shared
    @Environment(\.dismiss) private var dismiss
    @State private var licenses = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(AIMode.allCases) { m in
                        Button { s.aiMode = m } label: {
                            OptionRow(title: m.title, detail: m.detail, on: s.aiMode == m)
                        }
                    }
                } header: { Text("KI für die Bildwertung") } footer: {
                    Text("Motiv, Gesichter, Körperhaltung und Horizont erkennt immer Apples Vision. Alles läuft auf dem iPhone, kein Bild verlässt das Gerät.")
                }

                Section("Führung") {
                    Toggle("Automatisch scannen, wenn du still hältst", isOn: $s.autoScan)
                    Toggle("Automatisch zoomen", isOn: $s.autoZoom)
                    Toggle("Automatisch auslösen", isOn: $s.autoCapture)
                    Toggle("Wasserwaage", isOn: $s.showLevel)
                    Toggle("Haptik", isOn: $s.haptics)
                }

                Section {
                    Toggle("Nach der Aufnahme automatisch bearbeiten", isOn: $s.autoEdit)
                    Picker("Stil", selection: $s.editStyle) {
                        ForEach(EditStyle.allCases) { Text($0.title).tag($0) }
                    }
                } header: { Text("Bearbeitung") } footer: {
                    Text("Die App erkennt das Motiv, etwa Porträt, Landschaft, Architektur, Essen oder Nacht, und wählt Look, Licht und Farbe nach bewährten Regeln der Bildbearbeitung. Architektur ohne starke Farben wird zum Beispiel schwarzweiß.")
                }

                Section {
                    Picker("Format", selection: $s.defaultAspect) {
                        ForEach(AspectRatio.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Toggle("Serienbild bei Rollen", isOn: $s.burst)
                    Toggle("„Shot on LarpCam“ beim 9:16-Export", isOn: $s.watermark)
                    Picker("Dateiformat", selection: $s.photoFormat) {
                        ForEach(["HEIF", "JPEG", "TIFF"], id: \.self) { Text($0).tag($0) }
                    }
                    Picker("Auflösung", selection: $s.resolution) {
                        ForEach([12, 24, 48], id: \.self) { Text("\($0) MP").tag($0) }
                    }
                    Picker("Auslöseton", selection: $s.shutterSound) {
                        ForEach(SoundKit.shutters, id: \.self) { Text($0).tag($0) }
                    }
                    Toggle("Auslösen per Stimme („Cheese“)", isOn: $s.voice)
                    Toggle("Objektiv sperren", isOn: Binding(get: { s.lensLock }, set: { on in
                        if let cam { cam.setLensLock(on) } else { s.lensLock = on }
                    }))
                } header: { Text("Aufnahme") } footer: {
                    Text("Bei Rollen und Tieren macht LarpCam vier Bilder hintereinander und behält das beste. 24 und 48 MP gibt es nur auf Pro-Modellen, sonst nimmt LarpCam die höchste verfügbare Auflösung. Ob der Systemton stumm wird, entscheidet iOS je nach Land. Lautstärketasten und Kamerasteuerung lösen aus.")
                }

                Section {
                    Toggle("Fokus-Peaking", isOn: $s.peaking)
                    Picker("Peaking-Farbe", selection: $s.peakingColor) {
                        ForEach(["Gelb", "Rot", "Blau", "Weiß"], id: \.self) { Text($0).tag($0) }
                    }
                    Toggle("Zebra", isOn: $s.zebra)
                    if s.zebra {
                        Picker("Zebra ab", selection: $s.zebraLevel) {
                            ForEach([0.9, 0.95, 0.98], id: \.self) { Text("\(Int($0 * 100)) %").tag($0) }
                        }
                    }
                    Toggle("Falschfarben", isOn: $s.falseColor)
                    Toggle("RGB-Histogramm", isOn: $s.rgbHistogram)
                    Picker("Gitter", selection: $s.grid) {
                        ForEach(["Aus", "Drittel", "Goldener Schnitt", "Diagonalen", "Kreuz", "Quadrat"], id: \.self) { Text($0).tag($0) }
                    }
                } header: { Text("Sucher") } footer: {
                    Text("Peaking färbt scharfe Kanten, im Makro-Modus und beim manuellen Fokus. Zebra streift fast ausgefressene Stellen. Falschfarben: Lila zu dunkel, Grün Mitte, Rosa Hauttöne, Rot ausgefressen. Doppeltippen im Sucher blendet alles aus, langes Drücken sperrt Fokus und Belichtung.")
                }

                Section {
                    Toggle("Ort und Richtung speichern", isOn: $s.gps)
                    TextField("Urheber für Copyright", text: $s.artist)
                        .textInputAutocapitalization(.words)
                    TextField("Dateiname", text: $s.filePattern)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: { Text("Metadaten") } footer: {
                    Text("Platzhalter im Dateinamen: {datum}, {zeit}, {nr}, {modus}. Der Name gilt beim Sichern in Fotos.")
                }

                Section {
                    Picker("Qualität", selection: $s.videoQuality) {
                        ForEach(VideoQuality.all) { Text($0.label).tag($0.id) }
                    }
                    Picker("Anzeige beim Filmen", selection: $s.videoHUD) {
                        ForEach(HUDLevel.all, id: \.self) { Text($0).tag($0) }
                    }
                    Toggle("Stabilisierung", isOn: $s.videoStab)
                    Toggle("Ton aufnehmen", isOn: $s.videoAudio)
                    Toggle("Motiv digital mitziehen", isOn: $s.videoFollow)
                    Toggle("Live-Tipps beim Filmen", isOn: $s.videoTips)
                } header: { Text("Video") } footer: {
                    Text("Zeitlupe nimmt mit bis zu 240 Bildern pro Sekunde in HD auf, Zeitraffer in 4K. Kino filmt in HD mit 24 Bildern und macht den Hintergrund unscharf. Mitziehen schneidet etwa ein Fünftel vom Rand ab, damit das Motiv im Bild bleibt.")
                }

                ModelSection()

                Section("Display und Akku") {
                    Toggle("Volle Helligkeit in der Kamera", isOn: $s.brightnessBoost)
                    Toggle("Akku sparen (30 Bilder pro Sekunde)", isOn: $s.dimUI)
                }

                Section {
                    Button("Lizenzen und Quellen") { licenses = true }
                    Button("Einrichtung erneut starten") {
                        s.onboarded = false
                        dismiss()
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.bg)
            .navigationTitle("Einstellungen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Fertig") { dismiss() } }
            }
            .sheet(isPresented: $licenses) { AboutView() }
        }
        .tint(Palette.acc)
        .preferredColorScheme(.dark)
    }
}

struct OptionRow: View {
    let title: String
    let detail: String
    let on: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: on ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 20))
                .foregroundStyle(on ? Palette.acc : Palette.mut)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Palette.ink)
                Text(detail)
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.sec)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

// MARK: Einrichtung beim ersten Start

struct OnboardingView: View {
    @ObservedObject private var s = AppSettings.shared
    @State private var page = 0

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $page) {
                welcome.tag(0)
                ai.tag(1)
                guidance.tag(2)
                hud.tag(3)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))

            HStack(spacing: 8) {
                ForEach(0..<4, id: \.self) { i in
                    Capsule()
                        .fill(i == page ? Palette.acc : Palette.s2)
                        .frame(width: i == page ? 20 : 8, height: 8)
                }
            }
            .animation(.easeOut(duration: 0.2), value: page)
            .padding(.bottom, 20)

            Button {
                if page < 3 { withAnimation(.easeOut(duration: 0.25)) { page += 1 } } else { s.onboarded = true }
            } label: {
                Text(page < 3 ? "Weiter" : "Los geht’s")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Palette.onAcc)
                    .frame(maxWidth: .infinity, minHeight: 52)
            }
            .buttonStyle(PressStyle())
            .glass(Capsule(), tint: Palette.acc)
            .padding(.horizontal, 24)
            .padding(.bottom, 16)
        }
        .background(Palette.bg.ignoresSafeArea())
        .preferredColorScheme(.dark)
    }

    private var hud: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Wie viel beim Filmen?")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(Palette.ink)
                .padding(.top, 48)
            Text("Was im Sucher steht, während du filmst. Änderbar in den Einstellungen unter Video.")
                .font(.system(size: 15))
                .foregroundStyle(Palette.sec)
            ForEach(HUDLevel.all, id: \.self) { h in
                Button { s.videoHUD = h } label: {
                    OptionRow(title: h, detail: HUDLevel.detail(h), on: s.videoHUD == h)
                        .padding(16)
                        .background(Palette.s1, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(s.videoHUD == h ? Palette.acc : Palette.line, lineWidth: 1))
                }
                .buttonStyle(PressStyle())
            }
            Spacer()
        }
        .padding(.horizontal, 24)
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 20) {
            Spacer()
            BrandMark(size: 88)
            VStack(alignment: .leading, spacing: 6) {
                Text("LarpCam")
                    .font(.system(size: 40, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                Text("Fotografier, als wärst du Profi")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(Palette.acc)
            }
            Text("Halt die Kamera auf eine Szene. LarpCam findet das beste Bild, legt einen Rahmen drauf und führt dich hin. Den Rest larpst du.")
                .font(.system(size: 17))
                .foregroundStyle(Palette.sec)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Spacer()
        }
        .padding(.horizontal, 28)
    }

    private var ai: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Welche KI soll bewerten?")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(Palette.ink)
                .padding(.top, 48)
            Text("Sie entscheidet, welcher Ausschnitt am schönsten ist. Du kannst das später in den Einstellungen ändern.")
                .font(.system(size: 15))
                .foregroundStyle(Palette.sec)
            ForEach(AIMode.allCases) { m in
                Button { s.aiMode = m } label: {
                    OptionRow(title: m.title, detail: m.detail, on: s.aiMode == m)
                        .padding(16)
                        .background(Palette.s1, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(s.aiMode == m ? Palette.acc : Palette.line, lineWidth: 1))
                }
                .buttonStyle(PressStyle())
            }
            Spacer()
        }
        .padding(.horizontal, 24)
    }

    private var guidance: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Wie viel soll automatisch passieren?")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(Palette.ink)
                .padding(.top, 48)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                toggle("Automatisch scannen", "Sobald du still hältst, sucht die App das beste Bild", $s.autoScan)
                toggle("Automatisch zoomen", "Bist du am Rahmen, zoomt die Kamera selbst hinein", $s.autoZoom)
                toggle("Automatisch auslösen", "Passt alles, löst die Kamera nach einem kurzen Moment aus", $s.autoCapture)
                toggle("Automatisch bearbeiten", "Look, Licht und Farbe passend zum Motiv", $s.autoEdit)
            }
            .background(Palette.s1, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            Spacer()
        }
        .padding(.horizontal, 24)
    }

    private func toggle(_ t: String, _ d: String, _ b: Binding<Bool>) -> some View {
        Toggle(isOn: b) {
            VStack(alignment: .leading, spacing: 2) {
                Text(t).font(.system(size: 16, weight: .medium)).foregroundStyle(Palette.ink)
                Text(d).font(.system(size: 13)).foregroundStyle(Palette.sec)
            }
        }
        .tint(Palette.acc)
        .padding(16)
    }
}

/// Status der zusätzlichen KI-Modelle
struct ModelSection: View {
    @ObservedObject private var sd = Diffusion.shared
    @State private var confirm = false

    var body: some View {
        Section {
            row("Objekte entfernen", "LaMa", ModelKit.shared.available(.lama))
            row("Hochrechnen 4×", "Real-ESRGAN", ModelKit.shared.available(.esrgan))
            row("Tiefe für Porträt-Unschärfe", "Depth Anything V2", ModelKit.shared.available(.depth))
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Bilder erzeugen")
                    Text("Stable Diffusion 1.5, \(Diffusion.downloadSize)").font(.system(size: 12)).foregroundStyle(Palette.mut)
                }
                Spacer()
                switch sd.state {
                case .downloading(let p): Text("\(Int(p * 100)) %").monospacedDigit().foregroundStyle(Palette.sec)
                case .unpacking: ProgressView()
                default:
                    if sd.installed {
                        Button("Löschen", role: .destructive) { confirm = true }
                    } else {
                        Button("Laden") { sd.download() }
                    }
                }
            }
        } header: { Text("KI-Modelle") } footer: {
            Text("Die ersten drei sind in der App enthalten. Stable Diffusion lädst du einmal, am besten im WLAN. Alles rechnet auf dem iPhone.")
        }
        .confirmationDialog("Stable Diffusion löschen?", isPresented: $confirm) {
            Button("Löschen", role: .destructive) { sd.remove() }
        }
    }

    private func row(_ title: String, _ model: String, _ on: Bool) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(model).font(.system(size: 12)).foregroundStyle(Palette.mut)
            }
            Spacer()
            Text(on ? "Bereit" : "Fehlt").foregroundStyle(on ? Palette.acc : Palette.mut)
        }
    }
}

enum HUDLevel {
    static let all = ["Minimal", "Standard", "Profi"]
    static func detail(_ h: String) -> String {
        switch h {
        case "Minimal": return "Nur Aufnahmezeit"
        case "Profi": return "Dazu Histogramm, ISO, Zeit, Pegel, Zebra"
        default: return "Zeit, Format, Ton-Pegel, Restzeit, Tipps"
        }
    }
}
