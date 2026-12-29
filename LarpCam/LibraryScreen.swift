import SwiftUI
import AVFoundation
import PhotosUI

/// Eigene Bibliothek: jedes Foto mit seiner Bearbeitung, jederzeit neu bearbeitbar
struct LibraryScreen: View {
    @ObservedObject private var store = LibraryStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var open: LibraryItem?
    @State private var about = false
    @State private var autoEdit = false
    @State private var picked: [PhotosPickerItem] = []
    @State private var importing = false
    @State private var retouch: LibraryItem?
    @State private var story: LibraryItem?
    @State private var filter = "Alle"

    private var shown: [LibraryItem] {
        switch filter {
        case "Retusche": return store.items.filter { $0.mode == RetouchPreset.mode }
        case "Videos": return store.items.filter(\.isVideo)
        default: return store.items
        }
    }

    /// Reiter nur, wenn es auch etwas darin gibt
    private var filters: [String] {
        ["Alle"] + (store.items.contains { $0.mode == RetouchPreset.mode } ? ["Retusche"] : []) + (store.items.contains(where: \.isVideo) ? ["Videos"] : [])
    }

    private let columns = [GridItem(.flexible(), spacing: 2), GridItem(.flexible(), spacing: 2), GridItem(.flexible(), spacing: 2)]

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                BrandMark(size: 30)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Bibliothek")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(Palette.ink)
                    Text(store.items.count == 1 ? "1 Aufnahme" : "\(store.items.count) Aufnahmen")
                        .font(.system(size: 13))
                        .monospacedDigit()
                        .foregroundStyle(Palette.mut)
                }
                Spacer()
                PhotosPicker(selection: $picked, maxSelectionCount: 20, matching: .images) {
                    Group {
                        if importing { ProgressView().controlSize(.small).tint(Palette.ink) } else {
                            Image(systemName: "square.and.arrow.down").font(.system(size: 17, weight: .medium)).foregroundStyle(Palette.ink)
                        }
                    }
                    .frame(width: 40, height: 40)
                }
                .glass(Circle())
                .disabled(importing)
                .accessibilityLabel("Aus Fotos importieren")
                if let first = store.items.first(where: { !$0.isVideo && !$0.developing }) {
                    GlassIcon(symbol: "wand.and.stars", size: 40) { retouch = first }
                        .accessibilityLabel("KI-Retusche")
                }
                if store.items.contains(where: \.isVideo) {
                    GlassIcon(symbol: "scissors", size: 40) { autoEdit = true }
                        .accessibilityLabel("Auto-Edit")
                }
                GlassIcon(symbol: "info", size: 40) { about = true }
                    .accessibilityLabel("Über LarpCam")
                GlassIcon(symbol: "xmark", size: 40) { dismiss() }
                    .accessibilityLabel("Schließen")
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 16)

            ChallengeCard()
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
            if !Badges.earned(store.items).isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Badges.earned(store.items), id: \.self) { b in
                            HStack(spacing: 6) {
                                Circle().fill(Palette.acc).frame(width: 6, height: 6)
                                Text(b)
                            }
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Palette.ink)
                            .padding(.horizontal, 12)
                            .frame(height: 28)
                            .background(Palette.s1, in: Capsule())
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .padding(.bottom, 12)
            }

            if filters.count > 1 {
                Picker("Ansicht", selection: $filter) {
                    ForEach(filters, id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
            }

            if store.items.isEmpty {
                Spacer()
                VStack(spacing: 12) {
                    BrandMark(size: 56)
                    Text("Noch keine Fotos")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(Palette.ink)
                    Text("Alles, was du hier aufnimmst, landet mit seiner Bearbeitung in der Bibliothek")
                        .font(.system(size: 15))
                        .foregroundStyle(Palette.mut)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 40)
                }
                Spacer()
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 2) {
                        ForEach(shown) { item in
                            Button { if !item.developing { open = item } } label: {
                                Color.clear
                                    .aspectRatio(1, contentMode: .fit)
                                    .overlay {
                                        if item.developing {
                                            ZStack {
                                                Palette.s1
                                                VStack(spacing: 4) {
                                                    Image(systemName: "hourglass").font(.system(size: 16))
                                                    Text("ab 8 Uhr").font(.system(size: 11, weight: .medium))
                                                }
                                                .foregroundStyle(Palette.mut)
                                            }
                                        } else if let t = store.thumbs[item.id] {
                                            Image(uiImage: t).resizable().scaledToFill()
                                        } else {
                                            Palette.s1
                                        }
                                    }
                                    .clipped()
                                    .overlay(alignment: .bottomLeading) {
                                        if item.isVideo {
                                            Text(VideoScreen.time(item.duration ?? 0))
                                                .font(.system(size: 10, weight: .semibold))
                                                .monospacedDigit()
                                                .foregroundStyle(Palette.ink)
                                                .padding(.horizontal, 6)
                                                .frame(height: 18)
                                                .background(Color.black.opacity(0.5), in: Capsule())
                                                .padding(6)
                                        } else if let sc = item.score, sc >= 0.4, !item.developing {
                                            Text(Fmt.score(sc))
                                                .font(.system(size: 10, weight: .semibold))
                                                .monospacedDigit()
                                                .foregroundStyle(Palette.onAcc)
                                                .padding(.horizontal, 6)
                                                .frame(height: 18)
                                                .background(Palette.acc, in: Capsule())
                                                .padding(6)
                                        } else if item.raw {
                                            Text("RAW")
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundStyle(Palette.ink)
                                                .padding(.horizontal, 6)
                                                .frame(height: 18)
                                                .background(.black.opacity(0.55), in: Capsule())
                                                .padding(6)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                if !item.isVideo && !item.developing {
                                    Button { story = item } label: { Label("Instagram-Story mit Song", systemImage: "music.note") }
                                    Button { retouch = item } label: { Label("KI-Retusche", systemImage: "wand.and.stars") }
                                }
                                Button(role: .destructive) { store.delete(item) } label: {
                                    Label("Löschen", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
        }
        .background(Palette.bg.ignoresSafeArea())
        .task { await rateMissing() }
        .onChange(of: filters) { _, f in if !f.contains(filter) { filter = "Alle" } }
        .onChange(of: picked) { _, items in if !items.isEmpty { importPhotos(items) } }
        .sheet(item: $story) { StoryForItem(item: $0) }
        .sheet(item: $retouch) { item in
            RetouchSheet(item: item) { made in
                retouch = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { open = made }
            }
        }
        .sheet(isPresented: $autoEdit) {
            AutoEditSheet { item in
                autoEdit = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { open = item }
            }
        }
        .sheet(isPresented: $about) { AboutView() }
        .fullScreenCover(item: $open) { item in
            if item.isVideo {
                VideoScreen(item: item) { open = nil }
            } else {
                EditorScreen(item: item) { open = nil }
            }
        }
    }

    /// Fotos aus der Mediathek: Original kopieren, Seitenverhältnis behalten. Ein einzelnes Bild öffnet gleich den Editor.
    private func importPhotos(_ items: [PhotosPickerItem]) {
        importing = true
        Task.detached(priority: .userInitiated) {
            var made: [LibraryItem] = []
            for it in items {
                guard let data = try? await it.loadTransferable(type: Data.self), let img = CIImage(data: data) else { continue }
                var p = EditParams()
                p.freeAspect = true
                p.info = ShotInfo(properties: img.properties, date: Date())
                let ext = it.supportedContentTypes.compactMap(\.preferredFilenameExtension).first ?? "jpg"
                made.append(LibraryStore.shared.add(original: data, raw: ext.lowercased() == "dng", processed: nil, params: p, ext: ext, mode: "Import"))
            }
            let done = made
            await MainActor.run {
                importing = false
                picked = []
                if done.count == 1 { open = done[0] }
            }
        }
    }

    /// Wertung für Abzeichen nachtragen, aus dem Vorschaubild
    private func rateMissing() async {
        for item in store.items where item.score == nil && !item.developing && !item.isVideo {
            guard let cg = store.thumbs[item.id]?.cgImage, let r = await Aesthetics.evaluate(cg) else { continue }
            // aktueller Stand: das Foto kann inzwischen bearbeitet oder gelöscht sein
            guard var it = store.items.first(where: { $0.id == item.id }) else { continue }
            it.score = r.score
            store.save(it)
        }
    }
}

/// Abzeichen aus der eigenen Bibliothek
enum Badges {
    static func earned(_ items: [LibraryItem]) -> [String] {
        var out: [String] = []
        let scores = items.compactMap(\.score)
        if scores.contains(where: { $0 >= 0.4 }) { out.append("Main Character") }
        if scores.filter({ $0 >= 0.4 }).count >= 10 { out.append("Zehn starke Shots") }
        let modes = Set(items.compactMap(\.mode))
        if modes.count >= 5 { out.append("Alle Rollen gespielt") }
        if modes.contains(CameraModel.Mode.longExposure.rawValue) { out.append("Lichtmaler") }
        if modes.contains(CameraModel.Mode.disposable.rawValue) { out.append("Analog-Larp") }
        if modes.contains(CameraModel.Mode.booth.rawValue) { out.append("Fotoautomat") }
        if items.contains(where: { $0.raw }) { out.append("RAW-Profi") }
        let days = Set(items.map { Calendar.current.startOfDay(for: $0.created) })
        var streak = 0
        var d = Calendar.current.startOfDay(for: Date())
        while days.contains(d) { streak += 1; d = Calendar.current.date(byAdding: .day, value: -1, to: d) ?? d }
        if streak >= 3 { out.append("\(streak) Tage am Stück") }
        return out
    }
}

/// Tägliche Aufgabe, für alle gleich je Tag
struct ChallengeCard: View {
    @ObservedObject private var settings = AppSettings.shared
    static let list = [
        "Eine Spiegelung, Pfütze zählt", "Nur Dinge in Rot", "Von ganz unten fotografieren", "Ein Schatten als Hauptfigur",
        "Perfekte Symmetrie", "Etwas Kleines im Makro-Modus", "Ein Foto durch etwas hindurch", "Lichtspuren im Langzeit-Modus",
        "Dein Essen wie im Kochbuch", "Ein Porträt mit Gegenlicht", "Linien, die ins Bild führen", "Nur eine Farbe im ganzen Bild",
        "Ein Tier auf Augenhöhe", "Fotostreifen mit Freunden", "Etwas Alltägliches als Filmszene", "Doppelbelichtung: Mensch und Natur",
        "Ein Foto mit viel leerem Raum", "Muster, die sich wiederholen", "Die Stadt bei Nacht", "Ein Rahmen im Rahmen", "Hände erzählen etwas"
    ]

    private var key: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    private var today: String {
        let day = Calendar.current.ordinality(of: .day, in: .era, for: Date()) ?? 0
        return ChallengeCard.list[day % ChallengeCard.list.count]
    }

    var body: some View {
        let done = settings.challengeDone == key
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Heute")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.mut)
                Text(today)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Palette.ink)
            }
            Spacer()
            Button { settings.challengeDone = done ? "" : key } label: {
                Text(done ? "Erledigt" : "Abhaken")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(done ? Palette.onAcc : Palette.ink)
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .background(done ? Palette.acc : Palette.s2, in: Capsule())
            }
            .buttonStyle(PressStyle())
        }
        .padding(16)
        .background(Palette.s1, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// Auto-Edit: Clips wählen, Tempo und Musik, LarpCam schneidet
struct AutoEditSheet: View {
    let done: (LibraryItem) -> Void
    @ObservedObject private var store = LibraryStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var picked: Set<UUID> = []
    @State private var tempo: ClipEditor.Tempo = .medium
    @State private var length = 15.0
    @State private var music: URL?
    @State private var importing = false
    @State private var progress: Double?
    @State private var failed = false

    private var clips: [LibraryItem] { store.items.filter(\.isVideo) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    section("Clips") {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 4) {
                            ForEach(clips) { c in
                                Button { toggle(c.id) } label: {
                                    ZStack(alignment: .topTrailing) {
                                        Group {
                                            if let t = store.thumbs[c.id] { Image(uiImage: t).resizable().scaledToFill() } else { Palette.s1 }
                                        }
                                        .frame(height: 112)
                                        .clipped()
                                        Circle()
                                            .fill(picked.contains(c.id) ? Palette.acc : Color.black.opacity(0.4))
                                            .overlay(Circle().stroke(Palette.ink, lineWidth: 1.5))
                                            .frame(width: 20, height: 20)
                                            .padding(6)
                                    }
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                }
                                .buttonStyle(PressStyle())
                            }
                        }
                    }
                    section("Tempo") {
                        Picker("Tempo", selection: $tempo) {
                            ForEach(ClipEditor.Tempo.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                    section("Länge") {
                        Picker("Länge", selection: $length) {
                            Text("15 s").tag(15.0)
                            Text("30 s").tag(30.0)
                            Text("60 s").tag(60.0)
                        }
                        .pickerStyle(.segmented)
                    }
                    section("Musik") {
                        HStack {
                            Text(music?.lastPathComponent ?? "Originalton der Clips")
                                .foregroundStyle(music == nil ? Palette.sec : Palette.ink)
                                .lineLimit(1)
                            Spacer()
                            if music != nil {
                                Button("Entfernen") { music = nil }
                            }
                            Button("Song wählen") { importing = true }
                        }
                        .font(.system(size: 15))
                        Text("Mit Song schneidet LarpCam auf den Takt. Der Song kommt aus deinen Dateien.")
                            .font(.system(size: 13))
                            .foregroundStyle(Palette.mut)
                    }
                    if failed {
                        Text("Schneiden fehlgeschlagen. Andere Clips versuchen")
                            .font(.system(size: 14))
                            .foregroundStyle(Palette.sec)
                    }
                }
                .padding(20)
            }
            .safeAreaInset(edge: .bottom) {
                Button { run() } label: {
                    Group {
                        if let p = progress {
                            Text("Schneidet  \(Int(p * 100)) %").monospacedDigit()
                        } else {
                            Text(picked.isEmpty ? "Clips wählen" : "Schneiden")
                        }
                    }
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Palette.onAcc)
                    .frame(maxWidth: .infinity, minHeight: 52)
                }
                .buttonStyle(PressStyle())
                .glass(Capsule(), tint: Palette.acc)
                .disabled(picked.isEmpty || progress != nil)
                .opacity(picked.isEmpty ? 0.5 : 1)
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
            }
            .background(Palette.bg)
            .navigationTitle("Auto-Edit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Schließen") { dismiss() } } }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.audio]) { r in
                guard case .success(let url) = r else { return }
                // in den eigenen Ordner kopieren, der Zugriff auf Dateien gilt nur kurz
                let ok = url.startAccessingSecurityScopedResource()
                defer { if ok { url.stopAccessingSecurityScopedResource() } }
                let dst = FileManager.default.temporaryDirectory.appendingPathComponent(url.lastPathComponent)
                try? FileManager.default.removeItem(at: dst)
                if (try? FileManager.default.copyItem(at: url, to: dst)) != nil { music = dst }
            }
            .onAppear {
                // Standard: die Clips der letzten 24 Stunden
                let recent = clips.filter { $0.created > Date().addingTimeInterval(-86_400) }
                picked = Set((recent.isEmpty ? Array(clips.prefix(6)) : recent).map(\.id))
            }
        }
        .preferredColorScheme(.dark)
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.mut)
            c()
        }
    }

    private func toggle(_ id: UUID) {
        if picked.contains(id) { picked.remove(id) } else { picked.insert(id) }
    }

    private func run() {
        // älteste zuerst, so erzählt der Schnitt die Reihenfolge
        let urls = clips.filter { picked.contains($0.id) }.sorted { $0.created < $1.created }.map { store.videoURL($0) }
        failed = false
        progress = 0
        let m = music, t = tempo, l = length
        Task {
            let out = await ClipEditor.autoEdit(urls, music: m, tempo: t, length: l) { p in
                Task { @MainActor in progress = p }
            }
            await MainActor.run {
                progress = nil
                guard let out else { failed = true; return }
                let d = (try? AVURLAsset(url: out).duration.seconds) ?? 0
                var item = store.addVideo(out, mode: "Auto-Edit", duration: d)
                item.note = "Auto-Edit, \(urls.count) Clips"
                store.save(item)
                done(item)
            }
        }
    }
}
