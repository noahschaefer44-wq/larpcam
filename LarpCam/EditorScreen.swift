import SwiftUI
import CoreImage

// MARK: Modell

final class EditorModel: ObservableObject {
    @Published var params: EditParams
    @Published var preview: UIImage?
    @Published var original: UIImage?
    @Published var report: AutoReport?
    @Published var analyzing = false
    @Published var lookThumbs: [FilmLook: UIImage] = [:]
    @Published var lutThumbs: [String: UIImage] = [:]
    private var lutBase: CIImage?
    private var lutPending = Set<String>()
    @Published var aiCrop: CGRect?
    let capturedKeystone: Double?

    private(set) var item: LibraryItem
    private let store = LibraryStore.shared
    private var source: CIImage?
    private var proxy: CIImage?
    private var autoFilters: [CIFilter] = []
    private var autoKey = ""
    private var renderTask: Task<Void, Never>?
    private let queue = DispatchQueue(label: "larpcam.editor", qos: .userInitiated)

    init(item: LibraryItem) {
        self.item = item
        self.params = item.params
        self.capturedKeystone = item.params.keystone
        if item.analyzed { aiCrop = item.params.crop }
    }

    func load() {
        analyzing = !item.analyzed
        queue.async {
            guard let src = self.store.source(self.item) else { return }
            let proxy = Composer.downscaled(Composer.origin(src), maxSide: 1600)
            self.source = src
            self.proxy = proxy
            let og = Composer.ctx.createCGImage(Composer.downscaled(proxy, maxSide: 1200), from: Composer.downscaled(proxy, maxSide: 1200).extent)
            DispatchQueue.main.async { self.original = og.map { UIImage(cgImage: $0) } }
            if !self.item.analyzed {
                let start = self.item.params
                Task {
                    let (p, report) = await AutoEdit.analyze(proxy, start)
                    await MainActor.run {
                        self.params = p
                        self.report = report
                        self.recipe = report.recipe
                        self.beforeAuto = report.beforeRecipe
                        self.aiCrop = p.crop
                        self.analyzing = false
                        self.item.analyzed = true
                        self.item.params = p
                        self.store.save(self.item)
                        self.render()
                        self.renderLookThumbs()
                    }
                }
            } else {
                DispatchQueue.main.async {
                    self.render()
                    self.renderLookThumbs()
                }
            }
        }
    }

    private func filters(for p: EditParams, base: CIImage) -> [CIFilter] {
        let key = "\(p.aspect.rawValue)\(p.crop)\(p.straighten)\(p.keystone ?? 0)"
        if key != autoKey {
            autoKey = key
            autoFilters = base.autoAdjustmentFilters(options: [.redEye: false])
        }
        return autoFilters
    }

    /// Vorschau neu entwickeln, entprellt
    func render() {
        renderTask?.cancel()
        let p = params
        renderTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 30_000_000)
            guard let self, !Task.isCancelled else { return }
            let image: UIImage? = await withCheckedContinuation { cont in
                self.queue.async {
                    guard let proxy = self.proxy else { cont.resume(returning: nil); return }
                    let geo = Develop.geometry(proxy, p)
                    let out = Develop.tone(geo, p, auto: self.filters(for: p, base: geo))
                    guard let cg = Composer.ctx.createCGImage(out, from: out.extent) else { cont.resume(returning: nil); return }
                    cont.resume(returning: UIImage(cgImage: FrameComposer.compose(cg, p)))
                }
            }
            if !Task.isCancelled, let image {
                await MainActor.run { self.preview = image }
            }
        }
    }

    /// Jeder Look auf dem echten Foto
    func renderLookThumbs() {
        let base = params
        queue.async {
            guard let proxy = self.proxy else { return }
            let small = Composer.downscaled(proxy, maxSide: 240)
            var out: [FilmLook: UIImage] = [:]
            for l in FilmLook.allCases {
                var p = base
                p.apply(l)
                p.frame = .plain
                p.dateStamp = false
                let geo = Develop.geometry(small, p)
                let img = Develop.tone(geo, p, auto: p.auto ? geo.autoAdjustmentFilters(options: [.redEye: false]) : [])
                if let cg = Composer.ctx.createCGImage(img, from: img.extent) { out[l] = UIImage(cgImage: cg) }
            }
            DispatchQueue.main.async { self.lookThumbs = out }
        }
    }

    @Published var recipe: AutoRecipe.Result?
    /// Stand vor der Auto-Bearbeitung, für Rückgängig
    @Published var beforeAuto: EditParams?

    func undoAuto() {
        guard let b = beforeAuto else { return }
        params = b
        beforeAuto = nil
        recipe = nil
    }

    /// Ein Klick: Look, Licht und Farbe passend zum Motiv
    func autoEdit() {
        let p0 = params
        queue.async {
            guard let proxy = self.proxy else { return }
            var p = p0
            let small = Composer.downscaled(proxy, maxSide: 600)
            let r = AutoRecipe.apply(to: &p, image: Develop.geometry(small, p), style: AppSettings.shared.editStyle)
            DispatchQueue.main.async {
                self.beforeAuto = p0
                self.params = p
                self.recipe = r
            }
        }
    }

    /// Vorschaubild einer LUT auf dem echten Foto, wird bei Bedarf erzeugt
    func requestLUTThumb(_ id: String) {
        guard lutThumbs[id] == nil, !lutPending.contains(id) else { return }
        lutPending.insert(id)
        var p = params
        p.lut = nil
        p.look = .natural
        p.frame = .plain
        p.dateStamp = false
        queue.async {
            if self.lutBase == nil, let proxy = self.proxy {
                let small = Composer.downscaled(proxy, maxSide: 200)
                let geo = Develop.geometry(small, p)
                let base = Develop.tone(geo, p, auto: p.auto ? geo.autoAdjustmentFilters(options: [.redEye: false]) : [])
                if let cg = Composer.ctx.createCGImage(base, from: base.extent) { self.lutBase = CIImage(cgImage: cg) }
            }
            guard let base = self.lutBase else { return }
            let out = LUTStore.shared.apply(id, amount: 1, to: base)
            guard let cg = Composer.ctx.createCGImage(out, from: out.extent) else { return }
            DispatchQueue.main.async {
                self.lutThumbs[id] = UIImage(cgImage: cg)
                self.lutPending.remove(id)
            }
        }
    }

    /// Volle Auflösung inklusive Rahmen als JPEG, auf Wunsch als 9:16 für TikTok und Reels
    func export(story: Bool = false) async -> Data? {
        let p = params
        let mark = AppSettings.shared.watermark
        return await withCheckedContinuation { cont in
            queue.async {
                guard let src = self.source else { cont.resume(returning: nil); return }
                let geo = Develop.geometry(src, p)
                let auto = p.auto ? geo.autoAdjustmentFilters(options: [.redEye: false]) : []
                let out = Develop.tone(geo, p, auto: auto)
                guard let cg = Composer.ctx.createCGImage(out, from: out.extent, format: .RGBA8,
                                                          colorSpace: CGColorSpace(name: CGColorSpace.displayP3)) else {
                    cont.resume(returning: nil); return
                }
                var framed = FrameComposer.compose(cg, p)
                if story { framed = FrameComposer.story(framed, watermark: mark) }
                cont.resume(returning: UIImage(cgImage: framed).jpegData(compressionQuality: 0.93))
            }
        }
    }

    func saveEdit() {
        item.params = params
        let thumb = preview?.cgImage
        store.update(item, thumb: thumb)
    }
}

// MARK: Ansicht

struct EditorScreen: View {
    enum Tab: String, CaseIterable, Identifiable {
        case looks = "Looks", light = "Licht", color = "Farbe", effects = "Effekte", frame = "Rahmen", crop = "Zuschnitt"
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .looks: return "film"
            case .light: return "sun.max"
            case .color: return "paintpalette"
            case .effects: return "camera.filters"
            case .frame: return "square.dashed"
            case .crop: return "crop"
            }
        }
    }

    let close: () -> Void
    @StateObject private var m: EditorModel
    @State private var tab: Tab = .looks
    @State private var showOriginal = false
    @State private var saveState: String?
    @State private var shareURL: URL?

    init(item: LibraryItem, close: @escaping () -> Void) {
        self.close = close
        _m = StateObject(wrappedValue: EditorModel(item: item))
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
                .padding(.horizontal, 16)
                .frame(height: 56)

            ZStack {
                if let img = showOriginal ? (m.original ?? m.preview) : m.preview {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .padding(.horizontal, 16)
                } else {
                    ProgressView().tint(Palette.ink)
                }
                if showOriginal {
                    VStack {
                        Text("Original")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Palette.ink)
                            .padding(.horizontal, 12)
                            .frame(height: 28)
                            .glass(Capsule())
                        Spacer()
                    }
                    .padding(.top, 8)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onLongPressGesture(minimumDuration: 0.12, maximumDistance: 40, perform: {}, onPressingChanged: { showOriginal = $0 })

            status
                .frame(height: 44)

            toolArea
                .frame(maxWidth: .infinity)
                .frame(height: 180)
                .clipped()

            tabBar
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
        }
        .background(Palette.bg.ignoresSafeArea())
        .onAppear { m.load() }
        .onChange(of: m.params) { _, _ in m.render() }
        .sheet(item: Binding(get: { shareURL.map { ShareItem(url: $0) } }, set: { shareURL = $0?.url })) { s in
            ActivityView(items: [s.url])
                .presentationDetents([.medium, .large])
        }
    }

    // MARK: Kopf

    private var topBar: some View {
        HStack(spacing: 12) {
            Button("Fertig") {
                m.saveEdit()
                close()
            }
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 16)
            .frame(height: 40)
            .glass(Capsule())

            Spacer()

            Menu {
                Button { share(story: false) } label: { Label("Foto teilen", systemImage: "photo") }
                Button { share(story: true) } label: { Label("Für TikTok und Reels (9:16)", systemImage: "rectangle.portrait") }
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Palette.ink)
                    .frame(width: 40, height: 40)
                    .contentShape(Circle())
            }
            .glass(Circle())
            .accessibilityLabel("Teilen")

            Button {
                saveState = "Wird gesichert"
                Task {
                    guard let data = await m.export() else { saveState = "Fehler"; return }
                    AutoEdit.saveToPhotos(data) { ok in saveState = ok ? "Gesichert" : "Kein Zugriff" }
                }
            } label: {
                Text(saveState ?? "Sichern")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Palette.onAcc)
                    .padding(.horizontal, 16)
                    .frame(height: 40)
            }
            .buttonStyle(PressStyle())
            .glass(Capsule(), tint: Palette.acc)
            .disabled(saveState == "Wird gesichert")
        }
    }

    private func share(story: Bool) {
        Task {
            guard let data = await m.export(story: story) else { return }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("LarpCam-\(Int(Date().timeIntervalSince1970))\(story ? "-9x16" : "").jpg")
            try? data.write(to: url)
            await MainActor.run { shareURL = url }
        }
    }

    private var status: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                if m.analyzing {
                    ProgressView().controlSize(.small).tint(Palette.sec)
                    Text("Die KI sucht Ausschnitt, Horizont und Look")
                } else if let r = m.report {
                    Text("Bildwertung \(Fmt.score(r.after))")
                        .foregroundStyle(Palette.ink)
                    Text("vorher \(Fmt.score(r.before))" + (m.item.burstOf.map { " · bestes von \($0)" } ?? ""))
                } else {
                    Text("Gedrückt halten für das Original")
                }
            }
            if let rc = m.recipe {
                HStack(spacing: 8) {
                    Text(rc.reason)
                        .foregroundStyle(Palette.sec)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    if m.beforeAuto != nil {
                        Button("Rückgängig") { m.undoAuto() }
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Palette.acc)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .font(.system(size: 13))
        .monospacedDigit()
        .foregroundStyle(Palette.mut)
    }

    // MARK: Werkzeuge

    private var tabBar: some View {
        HStack(spacing: 0) {
            ForEach(Tab.allCases) { t in
                Button { tab = t } label: {
                    VStack(spacing: 4) {
                        Image(systemName: t.icon)
                            .font(.system(size: 17))
                        Text(t.rawValue)
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(tab == t ? Palette.acc : Palette.sec)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
            }
        }
        .padding(4)
        .glass(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    @ViewBuilder
    private var toolArea: some View {
        switch tab {
        case .looks: LooksTool(m: m)
        case .light: ParamTool(params: $m.params, items: ParamItem.light)
        case .color: ColorTool(params: $m.params)
        case .effects: ParamTool(params: $m.params, items: ParamItem.effects)
        case .frame: FrameTool(params: $m.params)
        case .crop: CropTool(params: $m.params, aiCrop: m.aiCrop, captured: m.item.params.keystone ?? m.capturedKeystone)
        }
    }
}

struct ShareItem: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

// MARK: Bausteine

struct ParamItem: Identifiable {
    let name: String
    let key: WritableKeyPath<EditParams, Double>
    var range: ClosedRange<Double> = -1...1
    var id: String { name }

    static let light: [ParamItem] = [
        ParamItem(name: "Belichtung", key: \.exposure),
        ParamItem(name: "Kontrast", key: \.contrast),
        ParamItem(name: "Lichter", key: \.highlights),
        ParamItem(name: "Schatten", key: \.shadows),
        ParamItem(name: "Weiß", key: \.whites),
        ParamItem(name: "Schwarz", key: \.blacks),
        ParamItem(name: "Fade", key: \.fade, range: 0...1),
        ParamItem(name: "Temperatur", key: \.temperature),
        ParamItem(name: "Tönung", key: \.tint)
    ]
    static let effects: [ParamItem] = [
        ParamItem(name: "Korn", key: \.grain, range: 0...1),
        ParamItem(name: "Halation", key: \.halation, range: 0...1),
        ParamItem(name: "Glow", key: \.glow, range: 0...1),
        ParamItem(name: "Lichteinfall", key: \.leak, range: 0...1),
        ParamItem(name: "Kratzer", key: \.scratches, range: 0...1),
        ParamItem(name: "Staub", key: \.dust, range: 0...1),
        ParamItem(name: "Bewegung", key: \.motion, range: 0...1),
        ParamItem(name: "Vignette", key: \.vignette, range: 0...1)
    ]
}

/// Chip-Reihe mit Wert, darunter ein Regler. Doppeltippen setzt zurück.
struct ParamTool: View {
    @Binding var params: EditParams
    let items: [ParamItem]
    @State private var selected = 0

    var body: some View {
        VStack(spacing: 16) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(items.enumerated()), id: \.offset) { i, it in
                        let v = params[keyPath: it.key]
                        Button { selected = i } label: {
                            VStack(spacing: 2) {
                                Text(it.name)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(selected == i ? Palette.acc : Palette.sec)
                                Text(v == 0 ? "–" : "\(Int((v * 100).rounded()))")
                                    .font(.system(size: 12))
                                    .monospacedDigit()
                                    .foregroundStyle(v == 0 ? Palette.mut : Palette.ink)
                            }
                            .padding(.horizontal, 12)
                            .frame(height: 48)
                        }
                        .simultaneousGesture(TapGesture(count: 2).onEnded { params[keyPath: it.key] = 0 })
                        .glass(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }
                .padding(.horizontal, 16)
            }
            let it = items[min(selected, items.count - 1)]
            ValueSlider(value: Binding(get: { params[keyPath: it.key] }, set: { params[keyPath: it.key] = $0 }), range: it.range)
                .padding(.horizontal, 24)
        }
        .padding(.top, 8)
    }
}

struct ValueSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>

    var body: some View {
        HStack(spacing: 12) {
            Slider(value: $value, in: range)
                .tint(Palette.acc)
            Text("\(Int((value * 100).rounded()))")
                .font(.system(size: 15, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(Palette.ink)
                .frame(width: 44, alignment: .trailing)
        }
    }
}

struct LooksTool: View {
    @ObservedObject var m: EditorModel
    @ObservedObject private var store = LUTStore.shared
    @State private var luts = false
    @State private var category = LUTStore.shared.categories.first ?? ""
    @State private var importing = false
    @State private var message: String?

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Button { m.autoEdit() } label: {
                    Text("Auto")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.onAcc)
                        .padding(.horizontal, 14)
                        .frame(height: 28)
                }
                .buttonStyle(PressStyle())
                .glass(Capsule(), tint: Palette.acc)
                .accessibilityLabel("Automatisch bearbeiten")
                segment("Looks", on: !luts) { luts = false }
                segment("LUTs", on: luts) { luts = true }
                Spacer()
                if luts {
                    GlassIcon(symbol: "square.and.arrow.down", size: 32) { importing = true }
                        .accessibilityLabel("LUT importieren")
                }
            }
            .padding(.horizontal, 16)

            if luts {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(store.categories, id: \.self) { c in
                            Button { category = c } label: {
                                Text(c)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(category == c ? Palette.acc : Palette.mut)
                                    .padding(.horizontal, 8)
                                    .frame(height: 22)
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 8) {
                        thumb(name: "Ohne", image: m.lookThumbs[.natural], on: m.params.lut == nil) { m.params.lut = nil }
                        ForEach(store.all.filter { $0.category == category }) { l in
                            thumb(name: l.name, image: m.lutThumbs[l.id], on: m.params.lut == l.id) {
                                m.params.lut = l.id
                                m.params.lutAmount = 1
                            }
                            .onAppear { m.requestLUTThumb(l.id) }
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .frame(height: 70)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(FilmLook.allCases) { l in
                            thumb(name: l.rawValue, image: m.lookThumbs[l], on: m.params.look == l) { m.params.apply(l) }
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .frame(height: 70)
            }

            if luts ? m.params.lut != nil : m.params.look != .natural {
                HStack(spacing: 12) {
                    Text("Stärke")
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.sec)
                    ValueSlider(value: luts ? $m.params.lutAmount : $m.params.lookAmount, range: 0...1)
                }
                .padding(.horizontal, 24)
            }
        }
        .lutImporter(isPresented: $importing, message: $message) { info in
            category = info.category
            m.params.lut = info.id
        }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        }
    }

    private func segment(_ t: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(t)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(on ? Palette.acc : Palette.sec)
                .padding(.horizontal, 12)
                .frame(height: 28)
        }
        .glass(Capsule())
    }

    private func thumb(name: String, image: UIImage?, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Group {
                    if let image { Image(uiImage: image).resizable().scaledToFill() } else { Palette.s1 }
                }
                .frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(on ? Palette.acc : Color.clear, lineWidth: 2))
                Text(name)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(on ? Palette.acc : Palette.sec)
                    .lineLimit(1)
                    .frame(width: 60)
            }
        }
        .buttonStyle(PressStyle())
    }
}

struct ColorTool: View {
    enum Section: String, CaseIterable, Identifiable {
        case hsl = "HSL", grading = "Grading", curve = "Kurve", calibration = "Kalibrierung", vibrance = "Dynamik"
        var id: String { rawValue }
    }
    @Binding var params: EditParams
    @State private var section: Section = .hsl
    @State private var band = 0
    @State private var hslPart = 0
    @State private var range = 0

    var body: some View {
        VStack(spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Section.allCases) { s in
                        Button { section = s } label: {
                            Text(s.rawValue)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(section == s ? Palette.acc : Palette.sec)
                                .padding(.horizontal, 12)
                                .frame(height: 28)
                        }
                        .glass(Capsule())
                    }
                }
                .padding(.horizontal, 16)
            }
            Group {
                switch section {
                case .hsl: hsl
                case .grading: grading
                case .curve: CurveEditor(curve: $params.curve).padding(.horizontal, 24)
                case .calibration:
                    ParamTool(params: $params, items: [
                        ParamItem(name: "Rot Farbton", key: \.calRedHue), ParamItem(name: "Rot Sättigung", key: \.calRedSat),
                        ParamItem(name: "Grün Farbton", key: \.calGreenHue), ParamItem(name: "Grün Sättigung", key: \.calGreenSat),
                        ParamItem(name: "Blau Farbton", key: \.calBlueHue), ParamItem(name: "Blau Sättigung", key: \.calBlueSat)
                    ])
                case .vibrance:
                    ValueSlider(value: $params.vibrance, range: -1...1).padding(.horizontal, 24).padding(.top, 24)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 4)
    }

    private var hsl: some View {
        VStack(spacing: 12) {
            HStack(spacing: 0) {
                ForEach(ColorBand.allCases) { b in
                    let c = ColorEngine.hueRGB(b.center)
                    Button { band = b.rawValue } label: {
                        Circle()
                            .fill(Color(red: c.0, green: c.1, blue: c.2))
                            .frame(width: 22, height: 22)
                            .padding(3)
                            .overlay(Circle().stroke(band == b.rawValue ? Palette.ink : Color.clear, lineWidth: 2))
                            .frame(maxWidth: .infinity)
                    }
                    .accessibilityLabel(b.name)
                }
            }
            .padding(.horizontal, 16)
            HStack(spacing: 8) {
                ForEach(Array(["Farbton", "Sättigung", "Luminanz"].enumerated()), id: \.offset) { i, n in
                    Button { hslPart = i } label: {
                        Text(n)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(hslPart == i ? Palette.acc : Palette.sec)
                            .padding(.horizontal, 10)
                            .frame(height: 24)
                    }
                }
            }
            ValueSlider(value: hslBinding, range: -1...1).padding(.horizontal, 24)
        }
    }

    private var hslBinding: Binding<Double> {
        let i = band
        switch hslPart {
        case 0: return Binding(get: { params.hue[i] }, set: { params.hue[i] = $0 })
        case 1: return Binding(get: { params.saturation[i] }, set: { params.saturation[i] = $0 })
        default: return Binding(get: { params.luminance[i] }, set: { params.luminance[i] = $0 })
        }
    }

    private var grading: some View {
        let keys: [(String, WritableKeyPath<EditParams, Double>, WritableKeyPath<EditParams, Double>)] = [
            ("Schatten", \.gradeShadowHue, \.gradeShadowAmount),
            ("Mitten", \.gradeMidHue, \.gradeMidAmount),
            ("Lichter", \.gradeHighHue, \.gradeHighAmount)
        ]
        let k = keys[range]
        return VStack(spacing: 8) {
            HStack(spacing: 4) {
                ForEach(Array(keys.enumerated()), id: \.offset) { i, key in
                    let c = ColorEngine.hueRGB(params[keyPath: key.1])
                    Button { range = i } label: {
                        HStack(spacing: 6) {
                            Circle().fill(Color(red: c.0, green: c.1, blue: c.2)).frame(width: 10, height: 10)
                                .opacity(0.3 + params[keyPath: key.2] * 0.7)
                            Text(key.0)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(range == i ? Palette.acc : Palette.sec)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                    }
                }
            }
            HStack(spacing: 12) {
                HueTrack(hue: Binding(get: { params[keyPath: k.1] }, set: { params[keyPath: k.1] = $0 }))
                    .frame(height: 28)
            }
            .padding(.horizontal, 24)
            ValueSlider(value: Binding(get: { params[keyPath: k.2] }, set: { params[keyPath: k.2] = $0 }), range: 0...1)
                .padding(.horizontal, 24)
        }
    }
}

/// Farbton-Leiste zum Ziehen
struct HueTrack: View {
    @Binding var hue: Double

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(LinearGradient(colors: stride(from: 0.0, through: 360, by: 30).map {
                        let c = ColorEngine.hueRGB($0); return Color(red: c.0, green: c.1, blue: c.2)
                    }, startPoint: .leading, endPoint: .trailing))
                    .frame(height: 8)
                Circle()
                    .stroke(Palette.ink, lineWidth: 2)
                    .frame(width: 20, height: 20)
                    .offset(x: g.size.width * hue / 360 - 10)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                hue = max(0, min(360, Double(v.location.x / g.size.width) * 360))
            })
        }
    }
}

/// Gradationskurve mit fünf Punkten
struct CurveEditor: View {
    @Binding var curve: [Double]

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let pts = curve.enumerated().map { CGPoint(x: Double($0.offset) / 4 * w, y: (1 - $0.element) * h) }
            ZStack {
                Path { p in
                    for i in 1..<4 {
                        p.move(to: CGPoint(x: w * Double(i) / 4, y: 0)); p.addLine(to: CGPoint(x: w * Double(i) / 4, y: h))
                        p.move(to: CGPoint(x: 0, y: h * Double(i) / 4)); p.addLine(to: CGPoint(x: w, y: h * Double(i) / 4))
                    }
                }
                .stroke(Palette.line, lineWidth: 1)
                Path { p in
                    p.move(to: CGPoint(x: 0, y: h)); p.addLine(to: CGPoint(x: w, y: 0))
                }
                .stroke(Palette.mut.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                Path { p in
                    p.move(to: pts[0])
                    for i in 1..<pts.count {
                        let a = pts[i - 1], b = pts[i]
                        p.addCurve(to: b, control1: CGPoint(x: (a.x + b.x) / 2, y: a.y), control2: CGPoint(x: (a.x + b.x) / 2, y: b.y))
                    }
                }
                .stroke(Palette.ink, lineWidth: 2)
                ForEach(0..<5, id: \.self) { i in
                    Circle()
                        .fill(Palette.acc)
                        .frame(width: 14, height: 14)
                        .position(pts[i])
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                let i = max(0, min(4, Int((v.location.x / w * 4).rounded())))
                curve[i] = max(0, min(1, 1 - Double(v.location.y / h)))
            })
            .onTapGesture(count: 2) { curve = [0, 0.25, 0.5, 0.75, 1] }
        }
        .frame(height: 100)
    }
}

struct FrameTool: View {
    @Binding var params: EditParams

    var body: some View {
        VStack(spacing: 16) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(FrameStyle.allCases) { f in
                        let on = params.frame == f
                        Button { params.frame = f } label: {
                            VStack(spacing: 6) {
                                FrameSwatch(style: f)
                                    .frame(width: 44, height: 54)
                                Text(f.rawValue)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(on ? Palette.acc : Palette.sec)
                            }
                            .padding(8)
                            .background(on ? Palette.s2 : Color.clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(PressStyle())
                    }
                }
                .padding(.horizontal, 16)
            }
            Toggle(isOn: $params.dateStamp) {
                Text("Datumsstempel")
                    .font(.system(size: 15))
                    .foregroundStyle(Palette.ink)
            }
            .tint(Palette.acc)
            .padding(.horizontal, 24)
        }
        .padding(.top, 4)
    }
}

/// Kleine Vorschau der Rahmenart
struct FrameSwatch: View {
    let style: FrameStyle

    var body: some View {
        let (bg, inset, bottom): (Color, CGFloat, CGFloat) = {
            switch style {
            case .plain: return (.clear, 0, 0)
            case .white: return (.white, 3, 3)
            case .paper: return (Color(red: 0.957, green: 0.937, blue: 0.902), 4, 12)
            case .black: return (.black, 3, 3)
            case .negative: return (Color(white: 0.08), 2, 8)
            case .specs: return (.white, 3, 10)
            }
        }()
        return ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: 3).fill(bg)
            RoundedRectangle(cornerRadius: 2)
                .fill(Palette.mut)
                .padding(.top, style == .negative ? 8 : inset)
                .padding(.horizontal, inset)
                .padding(.bottom, bottom)
        }
        .overlay(RoundedRectangle(cornerRadius: 3).stroke(Palette.line, lineWidth: 1))
    }
}

struct CropTool: View {
    @Binding var params: EditParams
    let aiCrop: CGRect?
    let captured: Double?

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                ForEach(AspectRatio.allCases) { a in
                    Button { params.aspect = a; params.crop = Composer.full } label: {
                        Text(a.rawValue)
                            .font(.system(size: 13, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(params.aspect == a ? Palette.acc : Palette.sec)
                            .padding(.horizontal, 12)
                            .frame(height: 32)
                    }
                    .glass(Capsule())
                }
            }
            HStack(spacing: 8) {
                chip("KI-Ausschnitt", on: aiCrop != nil && params.crop == aiCrop) {
                    if let c = aiCrop { params.crop = params.crop == c ? Composer.full : c }
                }
                chip("Auto-Licht", on: params.auto) { params.auto.toggle() }
                if let k = captured, params.fov != nil {
                    chip("Linien gerade", on: params.keystone != nil) {
                        params.keystone = params.keystone == nil ? k : nil
                    }
                }
            }
            HStack(spacing: 12) {
                Text("Drehen")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.sec)
                Slider(value: $params.straighten, in: -15...15)
                    .tint(Palette.acc)
                Text(Fmt.one(params.straighten) + "°")
                    .font(.system(size: 15, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Palette.ink)
                    .frame(width: 52, alignment: .trailing)
            }
            .padding(.horizontal, 24)
        }
        .padding(.top, 4)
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
