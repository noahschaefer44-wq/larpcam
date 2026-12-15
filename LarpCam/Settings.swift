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

    init() {
        d.register(defaults: ["aiMode": "ensemble", "autoScan": true, "autoCapture": false, "autoZoom": false,
                              "autoEdit": true, "editStyle": "natural", "haptics": true, "showLevel": true,
                              "defaultAspect": "3:4", "burst": true, "watermark": true])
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
    }

    /// Für Hintergrund-Threads: direkt aus UserDefaults
    static var currentAIMode: AIMode { AIMode(rawValue: UserDefaults.standard.string(forKey: "aiMode") ?? "") ?? .ensemble }
}

// MARK: Einstellungen

struct SettingsScreen: View {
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
                } header: { Text("Aufnahme") } footer: {
                    Text("Bei Rollen macht LarpCam vier Bilder hintereinander und behält das mit den offenen Augen und dem schärfsten Gesicht.")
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
            }
            .tabViewStyle(.page(indexDisplayMode: .never))

            HStack(spacing: 8) {
                ForEach(0..<3, id: \.self) { i in
                    Capsule()
                        .fill(i == page ? Palette.acc : Palette.s2)
                        .frame(width: i == page ? 20 : 8, height: 8)
                }
            }
            .animation(.easeOut(duration: 0.2), value: page)
            .padding(.bottom, 20)

            Button {
                if page < 2 { withAnimation(.easeOut(duration: 0.25)) { page += 1 } } else { s.onboarded = true }
            } label: {
                Text(page < 2 ? "Weiter" : "Los geht’s")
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
