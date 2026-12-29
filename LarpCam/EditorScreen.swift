import SwiftUI
import PhotosUI
import CoreImage

// MARK: Modell

final class EditorModel: ObservableObject {
    @Published var params: EditParams
    @Published var preview: UIImage?
    @Published var original: UIImage?
    @Published var report: AutoReport?
    @Published var analyzing = false
    @Published var lookThumbs: [FilmLook: UIImage] = [:]
    @Published var recipeThumbs: [String: UIImage] = [:]
    @Published var lutThumbs: [String: UIImage] = [:]
    /// Rahmen in der Vorschau zeigen (aus, solange im KI-Tab getippt und gemalt wird)
    @Published var showFrame = true { didSet { if showFrame != oldValue { render() } } }
    @Published var hasSky = false
    @Published var instanceCount = 0
    private var masks: AIMasks?
    private var masksKey = ""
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
    // Vorschau: immer nur eine Berechnung gleichzeitig, danach sofort die mit den neuesten Werten
    private var rendering = false
    private var renderAgain = false
    private let queue = DispatchQueue(label: "larpcam.editor", qos: .userInitiated)
    /// Kleine Vorschaubilder auf eigener Spur, damit die Regler nicht warten müssen
    private let thumbQ = DispatchQueue(label: "larpcam.editor.thumbs", qos: .utility)
    private var thumbRun = 0

    init(item: LibraryItem) {
        self.item = item
        self.params = item.params
        self.capturedKeystone = item.params.keystone
        if item.analyzed { aiCrop = item.params.crop }
    }

    /// `thumbs: false` lässt die Vorschaubilder aller Looks weg, für Blätter, die nur das fertige Bild brauchen
    func load(thumbs: Bool = true) {
        analyzing = !item.analyzed
        queue.async {
            guard let src = self.store.source(self.item) else { return }
            // Fest gerechnete Arbeitskopie: sonst entpackt jede Reglerbewegung das volle 48-MP-Original neu
            let proxy = Composer.baked(Composer.downscaled(Composer.origin(src), maxSide: 1600))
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
                        if thumbs { self.render() }
                        if thumbs { self.renderLookThumbs() }
                    }
                }
            } else {
                DispatchQueue.main.async {
                    if thumbs { self.render() }
                    if thumbs { self.renderLookThumbs() }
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

    private func geoKey(_ p: EditParams) -> String { "\(p.aspect.rawValue)\(p.crop)\(p.straighten)\(p.keystone ?? 0)" }

    private func needsMasks(_ p: EditParams) -> Bool {
        p.background != .keep || p.aiBlur > 0 || p.sky != .none || !p.selected.isEmpty || p.relights
    }

    /// KI-Masken für den aktuellen Ausschnitt, bei Bedarf berechnet (läuft auf `queue`)
    func masksFor(_ p: EditParams, geo: CIImage, force: Bool = false) -> AIMasks? {
        guard force || needsMasks(p) else { return nil }
        let key = geoKey(p)
        if key != masksKey || masks == nil {
            masks = AITools.masks(for: geo)
            masksKey = key
            let sky = masks?.sky != nil, count = masks?.instances.count ?? 0
            DispatchQueue.main.async { self.hasSky = sky; self.instanceCount = count }
        }
        if p.needsDepth, masks?.depth == nil, var mk = masks {
            AITools.addDepth(&mk, image: geo)
            masks = mk
        }
        return masks
    }

    /// Motiv unter dem Finger aus- oder abwählen
    func toggleInstance(at point: CGPoint) {
        let p0 = params
        queue.async {
            guard let proxy = self.proxy else { return }
            let geo = Develop.geometry(proxy, p0)
            guard let mk = self.masksFor(p0, geo: geo, force: true), let i = AITools.instance(at: point, in: mk) else { return }
            DispatchQueue.main.async {
                if let idx = self.params.selected.firstIndex(of: i) { self.params.selected.remove(at: idx) } else { self.params.selected.append(i) }
            }
        }
    }

    func prepareMasks() {
        let p0 = params
        ModelKit.shared.warmUp([.lama])
        queue.async {
            guard let proxy = self.proxy else { return }
            _ = self.masksFor(p0, geo: Develop.geometry(proxy, p0), force: true)
        }
    }

    /// Ein von Image Playground erzeugtes Bild als neues Foto in der Bibliothek
    func importGenerated(_ url: URL) {
        guard let data = try? Data(contentsOf: url) else { return }
        var p = EditParams()
        p.info.device = "KI-Bild"
        let item = store.add(original: data, raw: false, processed: nil, params: p)
        var copy = item
        copy.analyzed = true
        store.save(copy)
    }

    /// Ausgewähltes Motiv als PNG-Sticker
    func sticker() async -> Data? {
        let p = params
        return await withCheckedContinuation { cont in
            queue.async {
                guard let proxy = self.proxy else { cont.resume(returning: nil); return }
                let geo = Develop.geometry(proxy, p)
                guard let mk = self.masksFor(p, geo: geo, force: true) else { cont.resume(returning: nil); return }
                cont.resume(returning: AITools.sticker(geo, masks: mk, selected: p.selected))
            }
        }
    }

    /// Vorschau neu entwickeln. Läuft schon eine Berechnung, folgt direkt danach die mit dem neuesten Stand:
    /// so bewegt sich das Bild beim Ziehen am Regler mit, statt erst beim Loslassen.
    func render() {
        if rendering { renderAgain = true; return }
        rendering = true
        let p = params, framed = showFrame
        queue.async { [weak self] in
            guard let self else { return }
            let image = autoreleasepool { self.develop(p, framed: framed) }
            DispatchQueue.main.async {
                if let image { self.preview = image }
                self.rendering = false
                if self.renderAgain { self.renderAgain = false; self.render() }
            }
        }
    }

    /// Ein Vorschaubild (läuft auf `queue`)
    private func develop(_ p: EditParams, framed: Bool) -> UIImage? {
        guard let proxy else { return nil }
        let geo = Develop.geometry(proxy, p)
        let ai = AITools.apply(geo, p, masks: masksFor(p, geo: geo))
        // Apples Auto-Filter suchen Gesichter und messen das Bild: nur rechnen, wenn sie auch gebraucht werden
        let out = Develop.tone(ai, p, auto: p.auto ? filters(for: p, base: geo) : [])
        guard let cg = Composer.ctx.createCGImage(out, from: out.extent) else { return nil }
        var q = p
        if !framed { q.frame = .plain; q.dateStamp = false }
        return UIImage(cgImage: FrameComposer.compose(cg, q))
    }

    /// Jeder Look auf dem echten Foto
    func renderLookThumbs() {
        let base = params
        thumbRun += 1
        let run = thumbRun
        queue.async {
            guard let proxy = self.proxy else { return }
            let small = Composer.baked(Composer.downscaled(proxy, maxSide: 240))
            self.thumbQ.async {
            var out: [FilmLook: UIImage] = [:]
            var autoOnce: [CIFilter]?
            func auto(_ p: EditParams, _ geo: CIImage) -> [CIFilter] {
                guard p.auto else { return [] }
                if autoOnce == nil { autoOnce = geo.autoAdjustmentFilters(options: [.redEye: false]) }
                return autoOnce ?? []
            }
            // nur „Ohne“ wird noch gezeigt, die Looks kommen aus den Rezepten
            for l in [FilmLook.natural] {
                var p = base
                p.apply(l)
                p.frame = .plain
                p.dateStamp = false
                let geo = Develop.geometry(small, p)
                let img = Develop.tone(geo, p, auto: auto(p, geo))
                if let cg = Composer.ctx.createCGImage(img, from: img.extent) { out[l] = UIImage(cgImage: cg) }
            }
            var rec: [String: UIImage] = [:]
            for r in LookRecipe.all {
                var p = base
                r.apply(to: &p)
                p.frame = .plain
                p.dateStamp = false
                p.grain = 0
                let geo = Develop.geometry(small, p)
                let img = Develop.tone(geo, p, auto: auto(p, geo))
                if let cg = Composer.ctx.createCGImage(img, from: img.extent) { rec[r.name] = UIImage(cgImage: cg) }
            }
            DispatchQueue.main.async {
                guard run == self.thumbRun else { return }   // inzwischen neu angefordert
                self.lookThumbs = out
                self.recipeThumbs = rec
            }
            }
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
            p.pickedLook = nil; p.lut = nil   // neu entwickeln heißt: die Automatik darf wieder frei wählen
            let small = Composer.downscaled(proxy, maxSide: 600)
            let r = AutoRecipe.apply(to: &p, image: Develop.geometry(small, p), style: AppSettings.shared.editStyle)
            DispatchQueue.main.async {
                self.beforeAuto = p0
                self.params = p
                self.recipe = r
                self.renderLookThumbs()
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
                var geo = Develop.geometry(src, p)
                if p.upscale {
                    if let up = ModelKit.shared.upscale(Composer.origin(geo)) {
                        geo = up
                    } else {
                        geo = geo.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: 2.0, kCIInputAspectRatioKey: 1.0])
                    }
                }
                let auto = p.auto ? geo.autoAdjustmentFilters(options: [.redEye: false]) : []
                var proxyMasks: AIMasks?
                if let proxy = self.proxy { proxyMasks = self.masksFor(p, geo: Develop.geometry(proxy, p)) }
                let ai = AITools.apply(Composer.origin(geo), p, masks: proxyMasks)
                let out = Develop.tone(ai, p, auto: auto)
                guard let cg = Composer.ctx.createCGImage(out, from: out.extent, format: .RGBA8,
                                                          colorSpace: CGColorSpace(name: CGColorSpace.displayP3)) else {
                    cont.resume(returning: nil); return
                }
                var framed = FrameComposer.compose(cg, p)
                if story { framed = FrameComposer.story(framed, watermark: mark) }
                cont.resume(returning: self.store.encode(framed, for: self.item)
                    ?? UIImage(cgImage: framed).jpegData(compressionQuality: 0.95))
            }
        }
    }

    /// 9:16 für die Instagram-Story. Die Arbeitskopie reicht: die Story ist nur 1080 Punkte breit.
    func storyImage() async -> CGImage? {
        let p = params
        let mark = AppSettings.shared.watermark
        return await withCheckedContinuation { cont in
            queue.async {
                let cg = autoreleasepool { self.develop(p, framed: true)?.cgImage }
                cont.resume(returning: cg.map { FrameComposer.story($0, watermark: mark) })
            }
        }
    }

    // MARK: Verlauf

    @Published private(set) var undoStack: [EditParams] = []
    @Published private(set) var redoStack: [EditParams] = []
    private var stepping = false
    private var lastRecord = Date.distantPast

    /// Vorherigen Stand merken; schnelle Folgeänderungen (ein Reglerzug) zählen als ein Schritt
    func record(_ old: EditParams) {
        guard !stepping, !analyzing else { return }
        let now = Date()
        if now.timeIntervalSince(lastRecord) > 0.6 || undoStack.isEmpty {
            undoStack.append(old)
            if undoStack.count > 60 { undoStack.removeFirst() }
            redoStack.removeAll()
        }
        lastRecord = now
    }

    func undo() {
        guard let p = undoStack.popLast() else { return }
        stepping = true
        redoStack.append(params)
        params = p
        DispatchQueue.main.async { self.stepping = false }
    }

    func redo() {
        guard let p = redoStack.popLast() else { return }
        stepping = true
        undoStack.append(params)
        params = p
        DispatchQueue.main.async { self.stepping = false }
    }

    func deleteItem() {
        store.delete(item)
    }

    func saveEdit() {
        if let auto = params.autoLook {
            let kept = params.recipe ?? (params.lut.map { "LUT " + $0 } ?? params.look.rawValue)
            var moved: [String] = []
            if let d = params.dev {
                if abs(params.exposure - d.exposure) > 0.02 { moved.append("Belichtung") }
                if params.highlights != d.highlights { moved.append("Lichter") }
                if params.shadows != d.shadows { moved.append("Schatten") }
            }
            if params.contrast != 0 { moved.append("Kontrast") }
            if params.crop != aiCrop { moved.append("Zuschnitt") }
            if let ai = aiCrop, params.crop != ai { CropTaste.learn(chosen: params.crop, over: ai, subject: nil) }
            DevLog.shared.recordChoice(DevLog.Choice(labels: params.autoLabels ?? [], auto: auto, kept: kept, changedSliders: moved))
        }
        item.params = params
        let thumb = preview?.cgImage
        store.update(item, thumb: thumb)
    }
}

// MARK: Ansicht

struct EditorScreen: View {
    enum Tab: String, CaseIterable, Identifiable {
        case looks = "Looks", light = "Anpassen", color = "Farbe", effects = "Effekte", frame = "Rahmen", crop = "Zuschnitt", ai = "KI"
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .looks: return "film"
            case .ai: return "lasso"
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
    @State private var aiSub: AITool.Sub = .subject
    @State private var brush: Double = 0.03
    @State private var liveStroke: [CGPoint] = []
    @State private var lutMode = false
    @State private var confirmDelete = false
    @StateObject private var songs = SongSuggester()
    @State private var story = false
    @ObservedObject private var settings = AppSettings.shared

    init(item: LibraryItem, close: @escaping () -> Void) {
        self.close = close
        _m = StateObject(wrappedValue: EditorModel(item: item))
    }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                let img = showOriginal ? (m.original ?? m.preview) : m.preview
                let rect = fitRect(img?.size, in: CGSize(width: geo.size.width - 32, height: geo.size.height)).offsetBy(dx: 16, dy: 0)
                ZStack(alignment: .topLeading) {
                    if let img {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                            .frame(width: rect.width, height: rect.height)
                            .position(x: rect.midX, y: rect.midY)
                    } else {
                        ProgressView().tint(Palette.ink)
                            .position(x: geo.size.width / 2, y: geo.size.height / 2)
                    }
                    if !liveStroke.isEmpty {
                        Path { p in
                            p.addLines(liveStroke.map { CGPoint(x: rect.minX + $0.x * rect.width, y: rect.minY + $0.y * rect.height) })
                        }
                        .stroke(Palette.acc.opacity(0.6), style: StrokeStyle(lineWidth: brush * 2 * rect.width, lineCap: .round, lineJoin: .round))
                    }
                    if showOriginal {
                        Text("Original")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Palette.ink)
                            .padding(.horizontal, 12)
                            .frame(height: 28)
                            .glass(Capsule())
                            .position(x: geo.size.width / 2, y: 22)
                    }
                }
                .contentShape(Rectangle())
                .onLongPressGesture(minimumDuration: 0.12, maximumDistance: 40, perform: {}, onPressingChanged: { showOriginal = $0 })
                .overlay {
                    if tab == .ai && (aiSub == .remove || aiSub == .subject || aiSub == .background) {
                        Color.clear.contentShape(Rectangle()).gesture(imageGesture(rect))
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, 12)
            .overlay(alignment: .top) {
                if m.analyzing {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small).tint(Palette.ink)
                        Text("Wird entwickelt")
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Palette.ink)
                    .padding(.horizontal, 14)
                    .frame(height: 32)
                    .background(Color.black.opacity(0.6), in: Capsule())
                    .padding(.top, 20)
                }
            }

            if settings.songSuggest {
                SongLine(songs: songs, waiting: m.original == nil) { story = true }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
            }

            tabBar
                .padding(.horizontal, 16)
                .padding(.top, settings.songSuggest ? 8 : 16)

            toolArea
                .frame(maxWidth: .infinity)
                .frame(height: 176)
                .clipped()

            bottomBar
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
        }
        .onChange(of: m.params) { old, _ in m.record(old) }
        .confirmationDialog("Foto löschen?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Löschen", role: .destructive) {
                m.deleteItem()
                close()
            }
        }
        .background(Palette.bg.ignoresSafeArea())
        .onAppear { m.load() }
        .task(id: m.original == nil) {
            guard settings.songSuggest, let img = m.original.flatMap({ CIImage(image: $0) }) else { return }
            await songs.load(img, date: m.item.created)
        }
        .onDisappear { SongPlayer.shared.stop() }
        .task(id: story) {
            // auch ohne automatische Vorschläge: spätestens im Story-Blatt suchen
            guard story, let img = m.original.flatMap({ CIImage(image: $0) }) else { return }
            await songs.load(img, date: m.item.created)
        }
        .sheet(isPresented: $story) { StorySheet(songs: songs, render: { await m.storyImage() }) }
        .onChange(of: m.params) { _, _ in m.render() }
        .onChange(of: tab) { _, t in
            m.showFrame = t != .ai
            if t == .ai { m.prepareMasks() }
        }
        .sheet(item: Binding(get: { shareURL.map { ShareItem(url: $0) } }, set: { shareURL = $0?.url })) { s in
            ActivityView(items: [s.url])
                .presentationDetents([.medium, .large])
        }
    }

    private func fitRect(_ size: CGSize?, in box: CGSize) -> CGRect {
        guard let size, size.width > 0, size.height > 0, box.width > 0, box.height > 0 else { return CGRect(origin: .zero, size: box) }
        let k = min(box.width / size.width, box.height / size.height)
        let w = size.width * k, h = size.height * k
        return CGRect(x: (box.width - w) / 2, y: (box.height - h) / 2, width: w, height: h)
    }

    /// Im KI-Tab: Motive antippen oder Störendes übermalen. Sonst: gedrückt halten zeigt das Original.
    private func imageGesture(_ rect: CGRect) -> AnyGesture<Void> {
        func norm(_ p: CGPoint) -> CGPoint {
            CGPoint(x: min(1, max(0, (p.x - rect.minX) / rect.width)), y: min(1, max(0, (p.y - rect.minY) / rect.height)))
        }
        if tab == .ai && aiSub == .remove {
            return AnyGesture(DragGesture(minimumDistance: 0)
                .onChanged { v in liveStroke.append(norm(v.location)) }
                .onEnded { _ in
                    if !liveStroke.isEmpty { m.params.strokes.append(Stroke(points: liveStroke, radius: brush)) }
                    liveStroke = []
                }
                .map { _ in () })
        }
        return AnyGesture(SpatialTapGesture().onEnded { v in m.toggleInstance(at: norm(v.location)) }.map { _ in () })
    }

    // MARK: Kopf

    private var topBar: some View {
        HStack(spacing: 12) {
            Button { close() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                    .frame(width: 40, height: 40)
                    .background(Palette.s1, in: Circle())
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Verwerfen")

            Spacer()

            Menu {
                Button { share(story: false) } label: { Label("Foto teilen", systemImage: "photo") }
                Button { share(story: true) } label: { Label("Für TikTok und Reels (9:16)", systemImage: "rectangle.portrait") }
                Button { shareBeforeAfter() } label: { Label("Vorher/Nachher-Video", systemImage: "film") }
                Button { shareRecipe() } label: { Label("Rezept als QR-Code", systemImage: "qrcode") }
                Button { lens() } label: { Label("Bild im Web suchen", systemImage: "magnifyingglass") }
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Palette.ink)
                    .frame(width: 40, height: 40)
                    .background(Palette.s1, in: Circle())
                    .contentShape(Circle())
            }
            .accessibilityLabel("Teilen")

            Button {
                saveState = "Wird gesichert"
                Task {
                    guard let data = await m.export() else { saveState = "Fehler"; return }
                    AutoEdit.saveToPhotos(data, name: FileNamer.next(mode: m.item.mode)) { ok in saveState = ok ? "Gesichert" : "Kein Zugriff" }
                }
            } label: {
                Group {
                    if let st = saveState {
                        Text(st).font(.system(size: 14, weight: .medium)).padding(.horizontal, 14)
                    } else {
                        Image(systemName: "arrow.down.to.line").font(.system(size: 16, weight: .medium)).frame(width: 40)
                    }
                }
                .foregroundStyle(Palette.ink)
                .frame(height: 40)
                .background(Palette.s1, in: Capsule())
            }
            .buttonStyle(PressStyle())
            .disabled(saveState == "Wird gesichert")
            .accessibilityLabel("In Fotos sichern")

            Button {
                m.saveEdit()
                close()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark").font(.system(size: 14, weight: .bold))
                    Text("Fertig").font(.system(size: 16, weight: .semibold))
                }
                .foregroundStyle(Palette.onAcc)
                .padding(.horizontal, 16)
                .frame(height: 40)
                .background(Palette.acc, in: Capsule())
            }
            .buttonStyle(PressStyle())
        }
    }

    private func shareBeforeAfter() {
        saveState = "Video wird gebaut"
        Task {
            guard let data = await m.export(), let after = UIImage(data: data)?.cgImage,
                  let before = m.original?.cgImage,
                  let url = await BeforeAfter.make(before: before, after: after) else {
                saveState = nil
                return
            }
            await MainActor.run { saveState = nil; shareURL = url }
        }
    }

    private func shareRecipe() {
        guard let code = RecipeCode.encode(m.params), let img = RecipeCode.qr(code), let data = img.pngData() else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("LarpCam-Rezept.png")
        try? data.write(to: url)
        shareURL = url
    }

    /// Bild in die Zwischenablage und Google Lens öffnen, dort einfügen
    private func lens() {
        Task {
            guard let data = await m.export(), let img = UIImage(data: data) else { return }
            await MainActor.run {
                UIPasteboard.general.image = img
                if let u = URL(string: "https://lens.google.com/") { UIApplication.shared.open(u) }
            }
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

    private static let mainTabs: [Tab] = [.looks, .light, .effects, .frame]

    private var tabBar: some View {
        HStack(spacing: 0) {
            ForEach(Self.mainTabs) { t in
                Button { tab = t; if t == .looks { lutMode = false } } label: {
                    Text(t.rawValue)
                        .font(.system(size: 15, weight: tab == t ? .semibold : .medium))
                        .foregroundStyle(tab == t ? Palette.ink : Palette.mut)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(tab == t ? Palette.s2 : .clear, in: Capsule())
                        .overlay(alignment: .topTrailing) {
                            Circle().fill(Palette.acc).frame(width: 5, height: 5)
                                .opacity(changed(t) && tab != t ? 1 : 0)
                                .offset(x: -6, y: 6)
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(PressStyle())
            }
            Menu {
                Button { tab = .color } label: { Label("Farbe", systemImage: "paintpalette") }
                Button { tab = .crop } label: { Label("Zuschnitt", systemImage: "crop") }
                Button { tab = .ai } label: { Label("KI-Werkzeuge", systemImage: "lasso") }
                Button { tab = .looks; lutMode = true } label: { Label("LUTs", systemImage: "cube") }
                Button { m.autoEdit() } label: { Label("Neu entwickeln", systemImage: "wand.and.stars") }
                Divider()
                Button { story = true } label: { Label("Instagram-Story mit Song", systemImage: "music.note") }
                Button { share(story: false) } label: { Label("Foto teilen", systemImage: "square.and.arrow.up") }
                Button { share(story: true) } label: { Label("Für TikTok und Reels (9:16)", systemImage: "rectangle.portrait") }
                Button { shareBeforeAfter() } label: { Label("Vorher/Nachher-Video", systemImage: "film") }
                Button { shareRecipe() } label: { Label("Rezept als QR-Code", systemImage: "qrcode") }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Self.mainTabs.contains(tab) && !lutMode ? Palette.mut : Palette.ink)
                    .frame(width: 44, height: 40)
                    .background(Self.mainTabs.contains(tab) && !lutMode ? .clear : Palette.s2, in: Capsule())
                    .contentShape(Capsule())
            }
            .accessibilityLabel("Mehr")
        }
        .padding(4)
        .background(Palette.s1, in: Capsule())
    }

    /// Unten wie bei einer Dunkelkammer: verwerfen, zurück, vor, sichern
    private var bottomBar: some View {
        HStack(spacing: 0) {
            Button { confirmDelete = true } label: {
                Text("Löschen")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Palette.ink)
                    .padding(.horizontal, 22)
                    .frame(height: 48)
                    .background(Palette.s1, in: Capsule())
            }
            .buttonStyle(PressStyle())
            Spacer(minLength: 8)
            Button { m.undo() } label: {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 18, weight: .medium))
                    .frame(width: 48, height: 48)
            }
            .disabled(m.undoStack.isEmpty)
            .foregroundStyle(m.undoStack.isEmpty ? Palette.mut.opacity(0.5) : Palette.ink)
            .accessibilityLabel("Rückgängig")
            Button { m.redo() } label: {
                Image(systemName: "arrow.uturn.forward")
                    .font(.system(size: 18, weight: .medium))
                    .frame(width: 48, height: 48)
            }
            .disabled(m.redoStack.isEmpty)
            .foregroundStyle(m.redoStack.isEmpty ? Palette.mut.opacity(0.5) : Palette.ink)
            .accessibilityLabel("Wiederholen")
            Spacer(minLength: 8)
            Button {
                m.saveEdit()
                saveState = "Wird gesichert"
                Task {
                    if let data = await m.export() {
                        AutoEdit.saveToPhotos(data, name: FileNamer.next(mode: m.item.mode)) { _ in close() }
                    } else {
                        await MainActor.run { close() }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    if saveState != nil {
                        ProgressView().controlSize(.small).tint(Palette.onAcc)
                    } else {
                        Image(systemName: "checkmark").font(.system(size: 15, weight: .bold))
                    }
                    Text("Sichern").font(.system(size: 16, weight: .semibold))
                }
                .foregroundStyle(Palette.onAcc)
                .padding(.horizontal, 22)
                .frame(height: 48)
                .background(Palette.acc, in: Capsule())
            }
            .buttonStyle(PressStyle())
            .disabled(saveState != nil || m.analyzing)
        }
    }

    /// Gelber Punkt am Tab, wenn darin etwas verändert wurde
    private func changed(_ t: Tab) -> Bool {
        let p = m.params
        switch t {
        case .looks: return p.look != .natural || p.lut != nil || p.recipe != nil
        case .light: return ParamItem.light.contains { p[keyPath: $0.key] != 0 }
        case .color: return p.vibrance != 0 || p.saturation.contains { $0 != 0 } || p.hue.contains { $0 != 0 }
        case .effects: return ParamItem.effects.contains { p[keyPath: $0.key] != 0 }
        case .frame: return p.frame != .plain || p.dateStamp
        case .crop: return p.crop != Composer.full || p.straighten != 0
        case .ai: return p.aiBlur != 0 || !p.strokes.isEmpty || p.background != .keep || p.sky != .none || p.style != .none || p.upscale
        }
    }

    @ViewBuilder
    private var toolArea: some View {
        switch tab {
        case .looks: LooksTool(m: m, luts: $lutMode) { tab = .light }
        case .ai: AITool(m: m, sub: $aiSub, brush: $brush)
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

    var icon: String {
        switch name {
        case "Belichtung": return "plusminus.circle"
        case "Kontrast": return "circle.lefthalf.filled"
        case "Lichter": return "sun.max"
        case "Schatten": return "moon"
        case "Weiß": return "circle"
        case "Schwarz": return "circle.fill"
        case "Fade": return "aqi.low"
        case "Temperatur": return "thermometer.medium"
        case "Tönung": return "drop"
        case "Korn": return "circle.grid.3x3"
        case "Halation": return "sun.haze"
        case "Glow": return "sparkle"
        case "Lichteinfall": return "light.max"
        case "Kratzer": return "scribble"
        case "Staub": return "aqi.medium"
        case "Bewegung": return "wind"
        case "Vignette": return "camera.aperture"
        default: return "slider.horizontal.3"
        }
    }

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

/// Name und Wert, Strichskala, darunter runde Knöpfe je Regler. Doppeltippen setzt zurück.
struct ParamTool: View {
    @Binding var params: EditParams
    let items: [ParamItem]
    @State private var selected = 0

    var body: some View {
        let it = items[min(selected, items.count - 1)]
        let v = params[keyPath: it.key]
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Text(it.name)
                    .foregroundStyle(Palette.ink)
                Text("\(Int((v * 100).rounded()))")
                    .monospacedDigit()
                    .foregroundStyle(v == 0 ? Palette.mut : Palette.acc)
                    .contentTransition(.numericText())
            }
            .font(.system(size: 15, weight: .medium))
            RulerSlider(value: Binding(get: { params[keyPath: it.key] }, set: { params[keyPath: it.key] = $0 }), range: it.range)
                .padding(.horizontal, 24)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                        let on = selected == i
                        let val = params[keyPath: item.key]
                        Button { selected = i } label: {
                            VStack(spacing: 6) {
                                Image(systemName: item.icon)
                                    .font(.system(size: 17))
                                    .foregroundStyle(on ? Palette.acc : Palette.ink)
                                    .frame(width: 48, height: 48)
                                    .background(Palette.s1, in: Circle())
                                    .overlay(Circle().stroke(on ? Palette.acc : .clear, lineWidth: 1.5))
                                    .overlay(alignment: .topTrailing) {
                                        Circle().fill(Palette.acc).frame(width: 6, height: 6).opacity(val != 0 && !on ? 1 : 0)
                                    }
                                Text(item.name)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(on ? Palette.ink : Palette.mut)
                                    .lineLimit(1)
                            }
                            .frame(width: 64)
                        }
                        .buttonStyle(PressStyle())
                        .simultaneousGesture(TapGesture(count: 2).onEnded { params[keyPath: item.key] = 0 })
                    }
                }
                .padding(.horizontal, 16)
            }
            .mask(EdgeFade())
        }
        .padding(.top, 4)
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
    @Binding var luts: Bool
    var openAdjust: () -> Void = {}
    @AppStorage("lookTipSeen") private var tipSeen = false
    @ObservedObject private var store = LUTStore.shared
    @State private var category = LUTStore.shared.categories.first ?? ""
    @State private var importing = false
    @State private var message: String?
    @State private var styleItem: PhotosPickerItem?
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        VStack(spacing: 10) {
            if luts {
            HStack(spacing: 8) {
                Button { luts = false } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left").font(.system(size: 12, weight: .semibold))
                        Text("Looks").font(.system(size: 14, weight: .medium))
                    }
                    .foregroundStyle(Palette.ink)
                    .frame(height: 32)
                }
                Spacer()
                if let r = RecipeCode.decode(settings.scannedRecipe) {
                    Button { m.params = RecipeCode.apply(r, to: m.params) } label: {
                        Image(systemName: "qrcode").font(.system(size: 14, weight: .medium)).foregroundStyle(Palette.acc)
                            .frame(width: 32, height: 32)
                    }
                    .background(Palette.s1, in: Circle())
                    .accessibilityLabel("Gescanntes Rezept anwenden")
                }
                if luts {
                    PhotosPicker(selection: $styleItem, matching: .images) {
                        Image(systemName: "eyedropper").font(.system(size: 14, weight: .medium)).foregroundStyle(Palette.ink)
                            .frame(width: 32, height: 32)
                    }
                    .glass(Circle())
                    .accessibilityLabel("Stil aus Foto übernehmen")
                    GlassIcon(symbol: "square.and.arrow.down", size: 32) { importing = true }
                        .accessibilityLabel("LUT importieren")
                }
            }
            .padding(.horizontal, 16)
            }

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
                    HStack(spacing: 10) {
                        ForEach(LookRecipe.all) { r in
                            let on = m.params.recipe == r.name || (m.params.recipe == nil && r.name == "Natur" && m.params.look == .natural && m.params.lut == nil)
                            Button {
                                if on && r.name != "Natur" {
                                    tipSeen = true
                                    openAdjust()
                                } else {
                                    r.apply(to: &m.params)
                                    m.params.lut = nil
                                }
                            } label: {
                                VStack(spacing: 6) {
                                    Group {
                                        if let img = m.recipeThumbs[r.name] { Image(uiImage: img).resizable().scaledToFill() } else { Palette.s1 }
                                    }
                                    .frame(width: 76, height: 100)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(on ? Palette.acc : .clear, lineWidth: 2))
                                    .overlay {
                                        if on && r.name != "Natur" {
                                            Image(systemName: "slider.horizontal.3")
                                                .font(.system(size: 14, weight: .semibold))
                                                .foregroundStyle(.white)
                                                .frame(width: 30, height: 30)
                                                .background(Color.black.opacity(0.45), in: Circle())
                                        }
                                    }
                                    Text(r.name.uppercased())
                                        .font(.system(size: 11, weight: .semibold))
                                        .tracking(1)
                                        .foregroundStyle(on ? Palette.acc : Palette.sec)
                                        .lineLimit(1)
                                }
                            }
                            .buttonStyle(PressStyle())
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .frame(height: 128)
                .mask(EdgeFade())
                .overlay(alignment: .top) {
                    if !tipSeen && m.params.recipe != nil && m.params.recipe != "Natur" {
                        Text("Jeder Look besteht aus Reglern. Nochmal antippen zeigt sie.")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Palette.onAcc)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Palette.acc, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .padding(.horizontal, 32)
                            .offset(y: 28)
                            .onTapGesture { tipSeen = true }
                    }
                }
            }

            if luts && m.params.lut != nil {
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
        .onChange(of: styleItem) { _, item in
            guard let item else { return }
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self), let cg = UIImage(data: data)?.cgImage else { return }
                let f = DateFormatter()
                f.dateFormat = "d. MMM HH:mm"
                if let info = try? StyleTransfer.makeLUT(from: cg, name: "Stil vom " + f.string(from: Date())) {
                    await MainActor.run {
                        category = info.category
                        m.params.lut = info.id
                        m.params.lutAmount = 1
                        styleItem = nil
                    }
                }
            }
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
            if [.paper, .instant, .white].contains(params.frame) {
                TextField("Beschriftung", text: Binding(get: { params.caption ?? "" }, set: { params.caption = $0.isEmpty ? nil : $0 }))
                    .font(AppSettings.shared.captionStyle.font(20))
                    .foregroundStyle(Palette.ink)
                    .padding(.horizontal, 14)
                    .frame(height: 40)
                    .background(Palette.s1, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .padding(.horizontal, 24)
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
            case .instant: return (Color(red: 0.973, green: 0.965, blue: 0.945), 4, 16)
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
