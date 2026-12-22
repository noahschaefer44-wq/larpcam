import SwiftUI
import CoreImage

extension View {
    /// Bedienelemente drehen sich mit, wenn das iPhone quer gehalten wird
    func turned(_ held: Int) -> some View {
        rotationEffect(.degrees(Double(-held) * 90))
            .animation(.easeInOut(duration: 0.25), value: held)
    }
}

/// Kachel für Looks und Filter: Vorschau auf dem eigenen Bild, Name darunter
struct GradeTile: View {
    let name: String
    let image: UIImage?
    let on: Bool
    var favorite = false
    var held = 0
    let tap: () -> Void

    var body: some View {
        Button(action: tap) {
            VStack(spacing: 6) {
                Group {
                    if let image {
                        Image(uiImage: image).resizable().scaledToFill()
                    } else {
                        Palette.s1
                    }
                }
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(on ? Palette.acc : .clear, lineWidth: 2))
                .overlay(alignment: .topTrailing) {
                    if favorite {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(Palette.ink)
                            .padding(4)
                            .background(Color.black.opacity(0.5), in: Circle())
                            .padding(4)
                    }
                }
                .turned(held)
                Text(name)
                    .font(.system(size: 11, weight: on ? .semibold : .medium))
                    .foregroundStyle(on ? Palette.acc : Palette.sec)
                    .lineLimit(1)
                    .frame(width: 68)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(name)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Kachel mit Symbol statt Bild
struct IconTile: View {
    let name: String
    let symbol: String
    var on = false
    var held = 0
    let tap: () -> Void

    var body: some View {
        Button(action: tap) {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 18))
                    .foregroundStyle(on ? Palette.acc : Palette.ink)
                    .turned(held)
                    .frame(width: 48, height: 64)
                    .background(Palette.s1, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                Text(name)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(on ? Palette.acc : Palette.sec)
                    .lineLimit(1)
                    .frame(width: 52)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(name)
    }
}

/// Look-Vorschläge der KI nach dem Scan
struct PicksPanel: View {
    @ObservedObject var cam: CameraModel
    let more: () -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                IconTile(name: "Ende", symbol: "xmark", held: cam.held) { cam.endCompose() }
                IconTile(name: "Ohne", symbol: "circle.slash", on: cam.grade.isNone, held: cam.held) {
                    cam.grade = .none
                    cam.showNote(nil)
                }
                ForEach(cam.picks) { p in
                    GradeTile(name: p.title, image: p.thumb, on: cam.grade.key == p.grade.key, held: cam.held) { cam.choose(p) }
                }
                IconTile(name: "Alle", symbol: "camera.filters", held: cam.held, tap: more)
            }
            .padding(.horizontal, 20)
        }
        .frame(height: 88)
    }
}

/// Vorschaubilder der Filter auf dem Sucherbild
final class GradeThumbs: ObservableObject {
    @Published private(set) var images: [String: UIImage] = [:]
    private var base: CIImage?
    private var pending = Set<String>()
    private let queue = DispatchQueue(label: "larpcam.gradethumbs", qos: .userInitiated)

    func setBase(_ image: CIImage) {
        queue.async {
            let small = Composer.fixed(LookPicker.square(image), maxSide: 160)
            DispatchQueue.main.async {
                self.base = small
                self.images = [:]
                let again = self.pending
                self.pending = []
                again.forEach(self.request)
            }
        }
    }

    func request(_ key: String) {
        guard images[key] == nil, !pending.contains(key) else { return }
        pending.insert(key)
        guard let base else { return }   // wird nachgeholt, sobald das Bild da ist
        queue.async {
            let out = key == "none" ? base : (Grade(key: key)?.apply(to: base) ?? base)
            let img = Composer.ctx.createCGImage(out, from: out.extent).map { UIImage(cgImage: $0) }
            DispatchQueue.main.async {
                self.pending.remove(key)
                if let img { self.images[key] = img }
            }
        }
    }
}

/// Alle Filter live im Sucher: Favoriten, eigene Looks und Film-LUTs. Gedrückt halten merkt einen Filter.
struct FilterStrip: View {
    @ObservedObject var cam: CameraModel
    let close: () -> Void
    let openList: () -> Void
    @ObservedObject private var store = LUTStore.shared
    @ObservedObject private var settings = AppSettings.shared
    @StateObject private var thumbs = GradeThumbs()
    @State private var category = "Looks"

    private var categories: [String] {
        (settings.favorites.isEmpty ? [] : ["Favoriten"]) + ["Looks"] + store.categories
    }

    private var grades: [Grade] {
        switch category {
        case "Favoriten": return settings.favorites.compactMap(Grade.init(key:)).filter { $0.recipe.map { LookRecipe.named($0) != nil } ?? (store.info($0.lut) != nil) }
        case "Looks": return LookRecipe.all.map { Grade(recipe: $0.name) }
        default: return store.all.filter { $0.category == category }.map { Grade(lut: $0.id) }
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(categories, id: \.self) { c in
                                Button { category = c } label: {
                                    Text(c)
                                        .font(.system(size: 13, weight: category == c ? .semibold : .medium))
                                        .foregroundStyle(category == c ? Palette.acc : Palette.sec)
                                        .padding(.horizontal, 10)
                                        .frame(height: 32)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(PressStyle())
                                .id(c)
                            }
                        }
                        .padding(.horizontal, 12)
                    }
                    .mask(EdgeFade())
                    .onAppear {
                        if let id = cam.grade.lut, let l = store.info(id) { category = l.category }
                        proxy.scrollTo(category, anchor: .center)
                    }
                }
                Button(action: close) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.ink)
                        .frame(width: 44, height: 32)
                        .background(Palette.s1, in: Capsule())
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("Filter schließen")
                .padding(.trailing, 16)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) {
                    IconTile(name: "Ohne", symbol: "circle.slash", on: cam.grade.isNone, held: cam.held) { cam.grade = .none }
                    ForEach(grades, id: \.key) { g in
                        let key = g.key ?? ""
                        GradeTile(name: g.title, image: thumbs.images[key], on: cam.grade.key == g.key,
                                  favorite: settings.favorites.contains(key), held: cam.held) {
                            cam.grade = g
                            if settings.haptics { UISelectionFeedbackGenerator().selectionChanged() }
                        }
                        .onAppear { thumbs.request(key) }
                        .contextMenu {
                            Button { toggleFavorite(key) } label: {
                                settings.favorites.contains(key) ? Label("Aus Favoriten entfernen", systemImage: "heart.slash")
                                    : Label("Zu Favoriten", systemImage: "heart")
                            }
                        }
                    }
                    IconTile(name: "Import", symbol: "square.and.arrow.down", held: cam.held, tap: openList)
                }
                .padding(.horizontal, 20)
            }
            .frame(height: 88)
        }
        .onAppear { cam.snapshot { thumbs.setBase($0) } }
        .onChange(of: category) { _, _ in cam.snapshot { thumbs.setBase($0) } }
    }

    private func toggleFavorite(_ key: String) {
        if let i = settings.favorites.firstIndex(of: key) { settings.favorites.remove(at: i) } else { settings.favorites.insert(key, at: 0) }
        if settings.favorites.isEmpty && category == "Favoriten" { category = "Looks" }
    }
}

/// Stärke des Filters, liegt unten im Sucher
struct AmountSlider: View {
    @Binding var amount: Double

    var body: some View {
        HStack(spacing: 12) {
            Slider(value: $amount, in: 0...1)
                .tint(Palette.acc)
            Text("\(Int((amount * 100).rounded()))")
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Palette.ink)
                .frame(width: 32, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .background(Color.black.opacity(0.45), in: Capsule())
        .accessibilityLabel("Stärke des Filters")
    }
}
