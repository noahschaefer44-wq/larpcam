import SwiftUI

/// Editor-Tab „KI“: lokale Bildbearbeitung und Prompts für Bild-KIs
struct AITool: View {
    enum Sub: String, CaseIterable, Identifiable {
        case subject = "Motiv", background = "Hintergrund", sky = "Himmel", remove = "Entfernen", style = "Stil", prompt = "Prompt"
        var id: String { rawValue }
    }

    @ObservedObject var m: EditorModel
    @Binding var sub: Sub
    @Binding var brush: Double
    @State private var promptOpen = false
    @State private var stickerURL: URL?

    var body: some View {
        VStack(spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Sub.allCases) { s in
                        Button {
                            sub = s
                            if s == .prompt { promptOpen = true }
                        } label: {
                            Text(s.rawValue)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(sub == s ? Palette.acc : Palette.sec)
                                .padding(.horizontal, 12)
                                .frame(height: 30)
                        }
                        .glass(Capsule())
                    }
                }
                .padding(.horizontal, 16)
            }
            Group {
                switch sub {
                case .subject: subject
                case .background: background
                case .sky: sky
                case .remove: remove
                case .style: style
                case .prompt: promptInfo
                }
            }
            .padding(.horizontal, 20)
            Spacer(minLength: 0)
        }
        .padding(.top, 4)
        .sheet(isPresented: $promptOpen) {
            PromptSheet(image: m.preview, context: PromptContext(subject: m.recipe?.name, hasPerson: m.recipe?.name == "Porträt",
                                                                 aspect: m.params.aspect.rawValue),
                        recipe: m.recipe?.name) { url in m.importGenerated(url) }
        }
        .sheet(item: Binding(get: { stickerURL.map { ShareItem(url: $0) } }, set: { stickerURL = $0?.url })) { s in
            ActivityView(items: [s.url]).presentationDetents([.medium])
        }
    }

    private var subject: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(m.params.selected.isEmpty
                 ? "Tippe Motive im Bild an. Ohne Auswahl gelten alle \(m.instanceCount) erkannten"
                 : "\(m.params.selected.count) ausgewählt, erneut tippen hebt auf")
                .font(.system(size: 13))
                .foregroundStyle(Palette.sec)
            HStack(spacing: 8) {
                chip("Alle", on: m.params.selected.isEmpty) { m.params.selected = [] }
                chip("Als Sticker", on: false) {
                    Task {
                        guard let png = await m.sticker() else { return }
                        let url = FileManager.default.temporaryDirectory.appendingPathComponent("LarpCam-Sticker-\(Int(Date().timeIntervalSince1970)).png")
                        try? png.write(to: url)
                        stickerURL = url
                    }
                }
            }
            labeled("Hintergrund weich", value: $m.params.aiBlur)
        }
    }

    private var background: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(BackgroundMode.allCases) { b in
                        chip(b.rawValue, on: m.params.background == b) { m.params.background = b }
                    }
                }
            }
            labeled("Hintergrund weich", value: $m.params.aiBlur)
        }
    }

    private var sky: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !m.hasSky {
                Text("Kein Himmel erkannt. Das klappt bei Fotos mit offenem Himmel oben im Bild")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.sec)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(SkyPreset.allCases) { s in
                        chip(s.rawValue, on: m.params.sky == s) { m.params.sky = s }
                    }
                }
            }
            .disabled(!m.hasSky)
            .opacity(m.hasSky ? 1 : 0.4)
        }
    }

    private var remove: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Mal mit dem Finger über Störendes. Am besten für kleine Dinge wie Flecken, Kabel oder Leute am Rand")
                .font(.system(size: 13))
                .foregroundStyle(Palette.sec)
            HStack(spacing: 12) {
                Text("Pinsel").font(.system(size: 13)).foregroundStyle(Palette.sec)
                Slider(value: $brush, in: 0.01...0.08).tint(Palette.acc)
                Button("Zurück") { if !m.params.strokes.isEmpty { m.params.strokes.removeLast() } }
                    .disabled(m.params.strokes.isEmpty)
                Button("Alles") { m.params.strokes = [] }
                    .disabled(m.params.strokes.isEmpty)
            }
            .font(.system(size: 14, weight: .medium))
        }
    }

    private var style: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(StylePreset.allCases) { s in
                        chip(s.rawValue, on: m.params.style == s) { m.params.style = s }
                    }
                }
            }
            labeled("Schärfen", value: $m.params.sharpen)
            Toggle(isOn: $m.params.upscale) {
                Text(ModelKit.shared.available(.esrgan) ? "Beim Sichern mit KI hochrechnen (4×, bis 2400 px)" : "Beim Sichern auf doppelte Größe hochrechnen")
                    .font(.system(size: 14)).foregroundStyle(Palette.ink)
            }
            .tint(Palette.acc)
        }
    }

    private var promptInfo: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Schreib, was aus dem Foto werden soll. Die Mini-KI verbessert den Prompt, dann geht er an Stable Diffusion oder Image Playground auf dem iPhone oder an ChatGPT, Gemini oder Claude")
                .font(.system(size: 13))
                .foregroundStyle(Palette.sec)
            chip("Prompt öffnen", on: true) { promptOpen = true }
        }
    }

    private func labeled(_ title: String, value: Binding<Double>) -> some View {
        HStack(spacing: 12) {
            Text(title).font(.system(size: 13)).foregroundStyle(Palette.sec)
            ValueSlider(value: value, range: 0...1)
        }
    }

    private func chip(_ t: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(t)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(on ? Palette.onAcc : Palette.ink)
                .padding(.horizontal, 12)
                .frame(height: 32)
        }
        .glass(Capsule(), tint: on ? Palette.acc : nil)
    }
}
