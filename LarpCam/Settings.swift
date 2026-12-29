import SwiftUI

enum AIMode: String, CaseIterable, Identifiable {
    case ensemble, apple, nima
    var id: String { rawValue }
    var title: String {
        switch self {
        case .ensemble: return "Gründlich"
        case .apple: return "Sparsam"
        case .nima: return "Bildwirkung"
        }
    }
    var detail: String {
        switch self {
        case .ensemble:
            return "Den Ausschnitt wählt immer GAIC. Für die Bildwertung rechnen Apples Modell und NIMA zusammen. Am genauesten, etwas mehr Akku"
        case .apple:
            return "Den Ausschnitt wählt GAIC, die Bildwertung nur Apples Modell aus iOS. Erkennt Gebrauchsfotos wie Dokumente. Am sparsamsten"
        case .nima:
            return "Den Ausschnitt wählt GAIC, die Bildwertung NIMA (250.000 von Menschen bewertete Fotos): Bildwirkung, Schärfe, Rauschen"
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
    @Published var captionStyle: CaptionStyle { didSet { d.set(captionStyle.rawValue, forKey: "captionStyle") } }
    @Published var suggestPoses: Bool { didSet { d.set(suggestPoses, forKey: "suggestPoses") } }
    @Published var saveScan: Bool { didSet { d.set(saveScan, forKey: "saveScan") } }
    @Published var alsoPhotos: Bool { didSet { d.set(alsoPhotos, forKey: "alsoPhotos") } }
    @Published var keepRAW: Bool { didSet { d.set(keepRAW, forKey: "keepRAW") } }
    @Published var developFrame: String { didSet { d.set(developFrame, forKey: "developFrame") } }
    @Published var photographer: String { didSet { d.set(photographer, forKey: "photographer") } }
    @Published var lookPicks: Bool { didSet { d.set(lookPicks, forKey: "lookPicks") } }
    @Published var tapSubject: Bool { didSet { d.set(tapSubject, forKey: "tapSubject") } }
    @Published var tapShutter: Bool { didSet { d.set(tapShutter, forKey: "tapShutter") } }
    /// „Editor“ oder „Kamera“
    @Published var afterShot: String { didSet { d.set(afterShot, forKey: "afterShot") } }
    /// Schlüssel der Lieblingsfilter, siehe Grade.key
    @Published var favorites: [String] { didSet { d.set(favorites, forKey: "favoriteGrades") } }
    @Published var hintStyle: String { didSet { d.set(hintStyle, forKey: "hintStyle") } }

    /// Song zur Story
    @Published var songSuggest: Bool { didSet { d.set(songSuggest, forKey: "songSuggest") } }
    @Published var songTrend: Bool { didSet { d.set(songTrend, forKey: "songTrend") } }
    @Published var songPop: Bool { didSet { d.set(songPop, forKey: "songPop") } }
    @Published var songClassic: Bool { didSet { d.set(songClassic, forKey: "songClassic") } }
    @Published var songGerman: Bool { didSet { d.set(songGerman, forKey: "songGerman") } }
    @Published var songExplicit: Bool { didSet { d.set(songExplicit, forKey: "songExplicit") } }
    @Published var songArtists: String { didSet { d.set(songArtists, forKey: "songArtists") } }
    /// Nummer der eigenen App bei Meta, ohne sie nimmt Instagram keine Story von außen an
    @Published var metaAppID: String { didSet { d.set(metaAppID, forKey: "metaAppID") } }

    init() {
        d.register(defaults: ["aiMode": "ensemble", "autoScan": false, "autoCapture": true, "autoZoom": true,
                              "autoEdit": true, "editStyle": "natural", "haptics": true, "showLevel": true,
                              "defaultAspect": "3:4", "burst": true, "watermark": true,
                              "photoFormat": "HEIF", "resolution": 12, "peaking": true, "peakingColor": "Gelb", "zebra": false,
                              "zebraLevel": 0.95, "falseColor": false, "grid": "Aus", "gps": false, "artist": "",
                              "filePattern": "LarpCam_{datum}_{nr}", "brightnessBoost": false, "dimUI": false, "lensLock": false,
                              "shutterSound": "System", "disposableDay": "", "disposableUsed": 0,
                              "voice": false, "rgbHistogram": true, "videoQuality": "2160p60", "videoHUD": "Standard",
                              "videoStab": true, "videoAudio": true, "videoFollow": true, "videoTips": true, "timelapseEvery": 15, "speedRamp": false, "scannedRecipe": "", "challengeDone": "",
                              "captionStyle": "Editorial", "suggestPoses": true, "saveScan": true, "alsoPhotos": false, "keepRAW": true, "developFrame": "Daten", "hintStyle": "Mit Grund",
                              "photographer": "all", "lookPicks": true, "tapSubject": true, "tapShutter": false, "afterShot": "Editor",
                              "songSuggest": true, "songTrend": true, "songPop": true, "songClassic": true, "songGerman": true, "songExplicit": true, "songArtists": "", "metaAppID": ""])
        songSuggest = d.bool(forKey: "songSuggest")
        songTrend = d.bool(forKey: "songTrend")
        songPop = d.bool(forKey: "songPop")
        songClassic = d.bool(forKey: "songClassic")
        songGerman = d.bool(forKey: "songGerman")
        songExplicit = d.bool(forKey: "songExplicit")
        songArtists = d.string(forKey: "songArtists") ?? ""
        metaAppID = d.string(forKey: "metaAppID") ?? ""
        onboarded = d.bool(forKey: "onboarded")
        aiMode = AIMode(rawValue: d.string(forKey: "aiMode") ?? "") ?? .ensemble
        // Ab 3.1: Scan nur auf Knopfdruck, danach zoomt und löst LarpCam selbst aus
        if !d.bool(forKey: "flow31") {
            d.set(true, forKey: "flow31")
            d.set(false, forKey: "autoScan"); d.set(true, forKey: "autoZoom"); d.set(true, forKey: "autoCapture"); d.set(true, forKey: "autoEdit")
        }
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
        captionStyle = CaptionStyle(rawValue: d.string(forKey: "captionStyle") ?? "") ?? .editorial
        suggestPoses = d.bool(forKey: "suggestPoses")
        saveScan = d.bool(forKey: "saveScan")
        alsoPhotos = d.bool(forKey: "alsoPhotos")
        keepRAW = d.bool(forKey: "keepRAW")
        developFrame = d.string(forKey: "developFrame") ?? "Daten"
        hintStyle = d.string(forKey: "hintStyle") ?? "Mit Grund"
        photographer = d.string(forKey: "photographer") ?? "all"
        lookPicks = d.bool(forKey: "lookPicks")
        tapSubject = d.bool(forKey: "tapSubject")
        tapShutter = d.bool(forKey: "tapShutter")
        afterShot = d.string(forKey: "afterShot") ?? "Editor"
        favorites = d.stringArray(forKey: "favoriteGrades") ?? []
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

    @State private var storage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Raster", selection: $s.grid) {
                        ForEach(["Aus", "Drittel", "Goldener Schnitt", "Diagonalen", "Kreuz", "Quadrat"], id: \.self) { Text($0).tag($0) }
                    }
                    Toggle("Wasserwaage", isOn: $s.showLevel)
                    Picker("Auslöserton", selection: $s.shutterSound) {
                        ForEach(SoundKit.shutters, id: \.self) { Text($0).tag($0) }
                    }
                    Picker("Hinweise", selection: $s.hintStyle) {
                        ForEach(HintStyle.allCases) { Text($0.rawValue).tag($0.rawValue) }
                    }
                    Toggle("Rollen vorschlagen", isOn: $s.suggestPoses)
                    Toggle("Scan speichern", isOn: $s.saveScan)
                } header: { Text("Kamera") } footer: {
                    Text("Rollen vorschlagen wählt im Rollen-Modus eine Pose passend zur Szene. Scan speichern übernimmt den gelben Rahmen als Zuschnitt, wenn du vor dem Ziel auslöst.")
                }

                Section {
                    HStack(spacing: 8) {
                        ForEach(CaptionStyle.allCases) { c in
                            let on = s.captionStyle == c
                            Button { s.captionStyle = c } label: {
                                VStack(spacing: 8) {
                                    Text("Was ich sehe")
                                        .font(c.font(17))
                                        .foregroundStyle(on ? Palette.acc : Palette.ink)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.7)
                                    Text(c.rawValue)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(Palette.mut)
                                }
                                .frame(maxWidth: .infinity, minHeight: 76)
                                .background(Palette.s2, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(on ? Palette.acc : .clear, lineWidth: 1.5))
                            }
                            .buttonStyle(PressStyle())
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
                } header: { Text("Beschriftung") } footer: {
                    Text("Schrift für die Zeile unter dem Bild bei den Rahmen Papier, Sofort und Weiß.")
                }

                Section {
                    Toggle("Auch in Fotos sichern", isOn: $s.alsoPhotos)
                    Toggle("RAW-Originale behalten", isOn: $s.keepRAW)
                    Picker("Rahmen beim Entwickeln", selection: $s.developFrame) {
                        ForEach(FrameStyle.allCases) { Text($0.rawValue).tag($0.rawValue) }
                    }
                    HStack {
                        Text("Speicher")
                        Spacer()
                        Text(storage ?? "…")
                            .monospacedDigit()
                            .foregroundStyle(Palette.mut)
                    }
                } header: { Text("Mediathek") } footer: {
                    Text("Ohne RAW-Originale legt LarpCam nur das entwickelte Bild ab und spart etwa drei Viertel des Platzes.")
                }

                Section {
                    ForEach(AIMode.allCases) { m in
                        Button { s.aiMode = m } label: {
                            OptionRow(title: m.title, detail: m.detail, on: s.aiMode == m)
                        }
                    }
                } header: { Text("KI für die Bildwertung") } footer: {
                    Text("Motiv, Gesichter, Körperhaltung und Horizont erkennt immer Apples Vision. Alles läuft auf dem iPhone, kein Bild verlässt das Gerät.")
                }

                Section {
                    Picker("KI-Fotograf", selection: $s.photographer) {
                        ForEach(Photographer.all) { Text($0.title).tag($0.id) }
                    }
                    Toggle("Look nach dem Scan vorschlagen", isOn: $s.lookPicks)
                    Toggle("Antippen legt das Motiv fest", isOn: $s.tapSubject)
                    Toggle("Antippen löst aus", isOn: $s.tapShutter)
                    Picker("Nach dem Foto", selection: $s.afterShot) {
                        Text("Editor öffnen").tag("Editor")
                        Text("In der Kamera bleiben").tag("Kamera")
                    }
                } header: { Text("KI-Fotograf") } footer: {
                    Text("Der KI-Fotograf bestimmt, wie eng gerahmt wird und welche Looks zuerst kommen. Tippst du vor dem Scan auf ein Motiv, rahmt die KI genau dieses. Bleibst du in der Kamera, entwickelt LarpCam im Hintergrund.")
                }

                Section {
                    Toggle("Nach jedem Foto Songs vorschlagen", isOn: $s.songSuggest)
                    if s.songSuggest {
                        Toggle("Charts und TikTok-Trends", isOn: $s.songTrend)
                        Toggle("Pop und Indie", isOn: $s.songPop)
                        Toggle("Klassiker", isOn: $s.songClassic)
                        Toggle("Deutsche Songs", isOn: $s.songGerman)
                        Toggle("Explizite Texte erlauben", isOn: $s.songExplicit)
                        TextField("Lieblingskünstler, mit Komma getrennt", text: $s.songArtists)
                            .autocorrectionDisabled()
                    }
                } header: { Text("Song zur Story") } footer: {
                    Text("Die Songliste kommt jeden Morgen frisch aus den Apple-Music-Charts. Lieblingskünstler rutschen nach vorn, wenn einer ihrer Songs zum Foto passt.")
                }

                Section {
                    TextField("App-ID, nur Ziffern", text: $s.metaAppID)
                        .keyboardType(.numberPad)
                        .monospacedDigit()
                    Link("App-ID bei Meta anlegen", destination: URL(string: "https://developers.facebook.com/apps/")!)
                } header: { Text("Instagram-Story direkt öffnen") } footer: {
                    Text("Instagram nimmt Storys anderer Apps nur mit einer App-ID von Meta an. Sie ist kostenlos. Ohne ID teilt LarpCam über das normale Teilen-Menü, dort wählst du Instagram und dann Story.")
                }

                Section("Führung") {
                    Toggle("Automatisch scannen, wenn du still hältst", isOn: $s.autoScan)
                    Toggle("Automatisch zoomen", isOn: $s.autoZoom)
                    Toggle("Automatisch auslösen", isOn: $s.autoCapture)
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
                    Text("Zeitlupe nimmt mit bis zu 240 Bildern pro Sekunde in HD auf, Zeitraffer in 4K. Kino filmt in 4K mit 24 Bildern, quer gehalten mit Balken im Kinoformat 2,39:1. Mitziehen schneidet etwa ein Fünftel vom Rand ab, damit das Motiv im Bild bleibt.")
                }

                ModelSection()

                Section("Display und Akku") {
                    Toggle("Volle Helligkeit in der Kamera", isOn: $s.brightnessBoost)
                    Toggle("Akku sparen (30 Bilder pro Sekunde)", isOn: $s.dimUI)
                }

                DevSection()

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
            .safeAreaInset(edge: .top, spacing: 0) {
                HStack {
                    Text("Einstellungen")
                        .font(.system(size: 32, weight: .bold))
                        .foregroundStyle(Palette.ink)
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Palette.ink)
                            .frame(width: 40, height: 40)
                            .background(Palette.s2, in: Circle())
                    }
                    .accessibilityLabel("Schließen")
                }
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 8)
                .background(Palette.bg)
            }
            .toolbar(.hidden, for: .navigationBar)
            .task {
                let b = await Task.detached { LibraryStore.shared.storageBytes() }.value
                storage = ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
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
