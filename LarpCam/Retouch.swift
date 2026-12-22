import SwiftUI
import CoreImage

/// KI-Retusche: neues Licht für ein fertiges Foto. Rechnet mit Tiefe und Motivmaske auf dem iPhone,
/// ändert Licht und Farbe, nie Gesichter oder Formen. Ergebnis ist ein neues Foto, das Original bleibt.
struct RetouchPreset: Identifiable {
    enum Kind: String, CaseIterable, Identifiable { case people = "Menschen", place = "Orte"; var id: String { rawValue } }
    let id: String
    let kind: Kind
    let detail: String
    let make: (inout EditParams) -> Void

    static let mode = "Retusche"

    private static func look(_ p: inout EditParams, _ name: String, _ amount: Double = 1) {
        LookRecipe.named(name)?.scaled(amount).apply(to: &p)
        p.autoLook = nil
    }
    private static func band(_ p: inout EditParams, _ b: ColorBand, hue: Double = 0, sat: Double = 0, lum: Double = 0) {
        p.hue[b.rawValue] += hue; p.saturation[b.rawValue] += sat; p.luminance[b.rawValue] += lum
    }

    static let all: [RetouchPreset] = [
        RetouchPreset(id: "Blitz", kind: .people, detail: "Direkt angeblitzt, Hintergrund fällt ab") { p in
            look(&p, "Klar"); p.flash = 0.75; p.vignette = 0.15; p.grain = 0.05
        },
        RetouchPreset(id: "Partyblitz", kind: .people, detail: "Harter Blitz, dunkler weicher Hintergrund") { p in
            look(&p, "Album"); p.flash = 1; p.aiBlur = 0.35; p.contrast = 0.12; p.grain = 0.12; p.vignette = 0.2
        },
        RetouchPreset(id: "Gegenlicht", kind: .people, detail: "Tiefe Sonne hinter dir") { p in
            look(&p, "Honig"); p.sun = 0.8; p.aiBlur = 0.2; p.exposure += 0.08; p.halation = 0.1
        },
        RetouchPreset(id: "Herbstgold", kind: .people, detail: "Grün wird Gold, warmes Licht") { p in
            look(&p, "Honig", 0.8); band(&p, .green, hue: -0.95, sat: 0.1); band(&p, .yellow, hue: -0.35, sat: 0.12); p.sun = 0.35
        },
        RetouchPreset(id: "Fensterlicht", kind: .people, detail: "Weich und hell, zarter Schein") { p in
            look(&p, "Album", 0.7); p.shadows += 0.3; p.highlights -= 0.2; p.glow = 0.35; p.flash = 0.25
        },
        RetouchPreset(id: "Goldene Stunde", kind: .place, detail: "Eine Stunde vor Sonnenuntergang") { p in
            look(&p, "Honig"); p.temperature += 0.25; p.sun = 0.6; p.shadows += 0.12
        },
        RetouchPreset(id: "Blaue Stunde", kind: .place, detail: "Kurz nach Sonnenuntergang") { p in
            look(&p, "Dämmer"); p.temperature -= 0.45; p.exposure -= 0.18; p.gradeShadowHue = 225; p.gradeShadowAmount = 0.45
        },
        RetouchPreset(id: "Morgennebel", kind: .place, detail: "Dunst liegt in der Ferne") { p in
            look(&p, "Archiv", 0.6); p.haze = 0.75; p.temperature -= 0.08
        },
        RetouchPreset(id: "Klarer Tag", kind: .place, detail: "Blauer Himmel, frische Farben") { p in
            look(&p, "Klar"); p.sky = .blue; p.contrast = 0.12; band(&p, .green, sat: 0.12)
        },
        RetouchPreset(id: "Gewitter", kind: .place, detail: "Dunkler Himmel, harte Kontraste") { p in
            look(&p, "Hafen"); p.sky = .storm; p.contrast = 0.22; p.exposure -= 0.12
            p.saturation = p.saturation.map { $0 - 0.18 }
        }
    ]

    /// Auf Grundlage der vorhandenen Bearbeitung: Zuschnitt und Grundkorrektur bleiben
    func params(from base: EditParams) -> EditParams {
        var p = base
        p.flash = nil; p.sun = nil; p.haze = nil; p.sky = .none; p.aiBlur = 0; p.background = .keep; p.style = .none
        p.lut = nil; p.glow = 0; p.leak = 0; p.pickedLook = nil; p.recipe = nil
        make(&p)
        p.auto = false
        p.recipe = nil
        return p
    }

    static func render(_ geo: CIImage, _ p: EditParams, masks: AIMasks) -> CGImage? {
        let out = Develop.tone(AITools.apply(geo, p, masks: masks), p, auto: [])
        return Composer.ctx.createCGImage(out, from: out.extent)
    }
}

final class RetouchModel: ObservableObject {
    @Published var item: LibraryItem
    @Published var before: UIImage?
    @Published var results: [String: UIImage] = [:]
    @Published var busy = false
    @Published var hasPerson: Bool?
    private let queue = DispatchQueue(label: "larpcam.retouch", qos: .userInitiated)
    private var run = 0

    init(item: LibraryItem) { self.item = item }

    /// Alle Vorschläge auf dem eigenen Foto rechnen, eine Maske für alle
    func load(_ it: LibraryItem, first: RetouchPreset.Kind) {
        run += 1
        let r = run
        item = it
        before = nil
        results = [:]
        queue.async {
            guard let src = LibraryStore.shared.source(it) else { return }
            var base = it.params
            base.frame = .plain
            base.dateStamp = false
            let geo = Composer.baked(Develop.geometry(Composer.downscaled(Composer.origin(src), maxSide: 900), base))
            let now = Develop.tone(geo, base, auto: base.auto ? geo.autoAdjustmentFilters(options: [.redEye: false]) : [])
            let b = Composer.ctx.createCGImage(now, from: now.extent).map { UIImage(cgImage: $0) }
            DispatchQueue.main.async { if r == self.run { self.before = b } }
            var masks = AITools.masks(for: geo)
            let person = masks.person.map { Merge.meanLuma($0) > 0.01 } ?? false
            DispatchQueue.main.async { if r == self.run { self.hasPerson = person } }
            AITools.addDepth(&masks, image: geo)
            let order = RetouchPreset.all.filter { $0.kind == first } + RetouchPreset.all.filter { $0.kind != first }
            for preset in order {
                guard r == self.run else { return }
                let img = autoreleasepool { RetouchPreset.render(geo, preset.params(from: base), masks: masks) }.map { UIImage(cgImage: $0) }
                DispatchQueue.main.async { if r == self.run { self.results[preset.id] = img } }
            }
        }
    }

    func apply(_ preset: RetouchPreset, done: @escaping (LibraryItem?) -> Void) {
        guard !busy else { return }
        busy = true
        let it = item, thumb = results[preset.id]?.cgImage
        queue.async {
            let copy = LibraryStore.shared.duplicate(it, params: preset.params(from: it.params), mode: RetouchPreset.mode)
            if let copy { LibraryStore.shared.update(copy, thumb: thumb) }
            DispatchQueue.main.async { self.busy = false; done(copy) }
        }
    }
}

struct RetouchSheet: View {
    let done: (LibraryItem) -> Void
    @ObservedObject private var store = LibraryStore.shared
    @StateObject private var m: RetouchModel
    @Environment(\.dismiss) private var dismiss
    @State private var kind: RetouchPreset.Kind = .people
    @State private var selected = ""
    @State private var showBefore = false
    @State private var failed = false

    init(item: LibraryItem, done: @escaping (LibraryItem) -> Void) {
        self.done = done
        _m = StateObject(wrappedValue: RetouchModel(item: item))
    }

    private var presets: [RetouchPreset] { RetouchPreset.all.filter { $0.kind == kind } }
    private var photos: [LibraryItem] { Array(store.items.filter { !$0.isVideo && !$0.developing && $0.mode != RetouchPreset.mode }.prefix(40)) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                ZStack {
                    if let img = showBefore ? m.before : (m.results[selected] ?? m.before) {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    } else {
                        ProgressView().tint(Palette.ink)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .top) {
                    if showBefore {
                        Text("Vorher")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Palette.ink)
                            .padding(.horizontal, 12)
                            .frame(height: 28)
                            .background(Color.black.opacity(0.6), in: Capsule())
                            .padding(.top, 12)
                    }
                }
                .contentShape(Rectangle())
                .onLongPressGesture(minimumDuration: 0.1, maximumDistance: 40, perform: {}, onPressingChanged: { showBefore = $0 })
                .padding(.horizontal, 16)

                Text(presets.first { $0.id == selected }?.detail ?? "Gedrückt halten zeigt das Original")
                    .font(.system(size: 14))
                    .foregroundStyle(Palette.sec)

                Picker("Art", selection: $kind) {
                    ForEach(RetouchPreset.Kind.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(presets) { p in
                            GradeTile(name: p.id, image: m.results[p.id], on: selected == p.id) { selected = p.id }
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .frame(height: 88)

                if photos.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 4) {
                            ForEach(photos) { it in
                                Button { m.load(it, first: kind) } label: {
                                    Group {
                                        if let t = store.thumbs[it.id] { Image(uiImage: t).resizable().scaledToFill() } else { Palette.s1 }
                                    }
                                    .frame(width: 44, height: 44)
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(m.item.id == it.id ? Palette.ink : .clear, lineWidth: 1.5))
                                }
                                .buttonStyle(PressStyle())
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                    .frame(height: 44)
                }

                Button {
                    guard let p = RetouchPreset.all.first(where: { $0.id == selected }) else { return }
                    m.apply(p) { item in if let item { done(item) } else { failed = true } }
                } label: {
                    Text(m.busy ? "Wird angelegt" : failed ? "Nicht genug Speicher" : "Als neues Foto sichern")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Palette.onAcc)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(Palette.acc, in: Capsule())
                }
                .buttonStyle(PressStyle())
                .disabled(m.busy || m.results[selected] == nil)
                .opacity(m.results[selected] == nil ? 0.5 : 1)
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
            }
            .background(Palette.bg.ignoresSafeArea())
            .navigationTitle("KI-Retusche")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Schließen") { dismiss() } } }
        }
        .tint(Palette.acc)
        .preferredColorScheme(.dark)
        .onAppear { m.load(m.item, first: kind) }
        .onChange(of: kind) { _, _ in selected = "" }
        .onChange(of: m.hasPerson) { _, p in if p == false && selected.isEmpty { kind = .place } }
    }
}
