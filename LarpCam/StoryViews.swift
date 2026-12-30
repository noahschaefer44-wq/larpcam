import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

struct Cover: View {
    let song: Song
    var size: CGFloat = 44

    var body: some View {
        AsyncImage(url: song.art.flatMap(URL.init(string:))) { img in
            img.resizable().scaledToFill()
        } placeholder: {
            Palette.s2.overlay(Image(systemName: "music.note").font(.system(size: size * 0.36)).foregroundStyle(Palette.mut))
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size > 60 ? 8 : 4, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// Interpret und Zusatz in einer Zeile. Wird es eng, kürzt nur der Interpret.
private struct Byline: View {
    let artist: String
    let detail: String?

    var body: some View {
        HStack(spacing: 8) {
            Text(artist).truncationMode(.tail)
            if let detail { Text(detail).foregroundStyle(Palette.mut).layoutPriority(1) }
        }
        .font(.system(size: 13))
        .monospacedDigit()
        .foregroundStyle(Palette.sec)
        .lineLimit(1)
    }
}

private struct PlayButton: View {
    let song: Song
    @ObservedObject private var player = SongPlayer.shared

    var body: some View {
        Button { player.toggle(song) } label: {
            Image(systemName: player.playing == song.id ? "stop.fill" : "play.fill")
                .font(.system(size: 15))
                .foregroundStyle(Palette.ink)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .disabled(song.preview == nil)
        .opacity(song.preview == nil ? 0.3 : 1)
        .accessibilityLabel(player.playing == song.id ? "Stoppen" : "\(song.title) anhören")
    }
}

/// Der Vorschlag direkt unter dem Foto
struct SongLine: View {
    @ObservedObject var songs: SongSuggester
    let waiting: Bool
    let open: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: open) {
                HStack(spacing: 12) {
                    if let s = songs.chosen {
                        Cover(song: s, size: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.title).font(.system(size: 15, weight: .medium)).foregroundStyle(Palette.ink)
                            Byline(artist: s.artist, detail: s.passage)
                        }
                        .lineLimit(1)
                    } else {
                        Text(waiting || songs.loading ? "Sucht einen Song zum Foto" : "Kein passender Song gefunden")
                            .font(.system(size: 13)).foregroundStyle(Palette.mut)
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Öffnet alle Vorschläge und die Story")
            if let s = songs.chosen {
                PlayButton(song: s)
                Button(action: open) {
                    Text("Story")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Palette.acc)
                        .frame(minWidth: 52, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
            }
        }
        .disabled(songs.chosen == nil)
    }
}

/// Aus der Kamera oder Bibliothek heraus, ohne den Editor zu öffnen
struct StoryForItem: View {
    let item: LibraryItem
    @StateObject private var m: EditorModel
    @StateObject private var songs: SongSuggester

    init(item: LibraryItem, songs: SongSuggester? = nil) {
        self.item = item
        _m = StateObject(wrappedValue: EditorModel(item: item))
        _songs = StateObject(wrappedValue: songs ?? SongSuggester())
    }

    var body: some View {
        StorySheet(songs: songs, render: {
            // erst laden und entwickeln lassen
            for _ in 0..<150 {
                if m.original != nil && !m.analyzing { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            return await m.storyImage()
        })
        .onAppear { m.load(thumbs: false) }
        .task(id: m.original == nil) {
            guard let img = m.original.flatMap({ CIImage(image: $0) }) else { return }
            await songs.load(img, date: item.created)
        }
    }
}

struct StorySheet: View {
    @ObservedObject var songs: SongSuggester
    let render: () async -> CGImage?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var player = SongPlayer.shared
    @State private var image: CGImage?
    @State private var failed = false
    @State private var copied = false
    @State private var busy = false
    @State private var share: URL?
    @State private var picking = false
    @State private var own: OwnSong?
    @State private var problem: String?

    init(songs: SongSuggester, own: OwnSong? = nil, render: @escaping () async -> CGImage?) {
        self.songs = songs
        self.render = render
        _own = State(initialValue: own)
    }

    struct OwnSong: Equatable {
        var url: URL
        var name: String
        var duration: Double
        var start: Double
        var length = 15.0
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Story mit Song")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                Spacer()
                GlassIcon(symbol: "xmark") { dismiss() }
                    .accessibilityLabel("Schließen")
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    hero.padding(.horizontal, 20)
                    if own != nil { ownEditor.padding(.horizontal, 20) } else { moods; list }
                }
                .padding(.top, 12)
                .padding(.bottom, 20)
            }

            actions
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 8)
        }
        .background(Palette.bg.ignoresSafeArea())
        .task { image = await render(); failed = image == nil }
        .onDisappear { player.stop() }
        .onChange(of: phase) { _, p in if p == .background { player.stop() } }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.audio]) { r in
            if case .success(let u) = r { take(u) }
        }
        .sheet(item: Binding(get: { share.map { ShareItem(url: $0) } }, set: { share = $0?.url })) { s in
            ActivityView(items: [s.url]).presentationDetents([.medium, .large])
        }
    }

    // MARK: Foto und gewählter Song nebeneinander

    private var hero: some View {
        HStack(alignment: .bottom, spacing: 16) {
            Group {
                if let image {
                    Image(uiImage: UIImage(cgImage: image)).resizable().scaledToFit()
                } else {
                    Palette.s1.overlay { if failed { Image(systemName: "photo").foregroundStyle(Palette.mut) } else { ProgressView().tint(Palette.sec) } }
                }
            }
            .frame(width: 135, height: 240)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .accessibilityLabel("Vorschau der Story")

            if let s = songs.chosen, own == nil {
                VStack(alignment: .leading, spacing: 4) {
                    Cover(song: s, size: 88).padding(.bottom, 8)
                    Text(s.title)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                    Text(s.artist).font(.system(size: 15)).foregroundStyle(Palette.sec).lineLimit(1)
                    if let p = s.passage {
                        Text(p).font(.system(size: 15, weight: .medium)).monospacedDigit().foregroundStyle(Palette.acc)
                    }
                    HStack(spacing: 4) {
                        PlayButton(song: s)
                        Button { copy(s) } label: {
                            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(Palette.ink)
                                .contentTransition(.symbolEffect(.replace))
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PressStyle())
                        .accessibilityLabel(copied ? "Kopiert" : "Songname kopieren")
                        openMenu(s)
                    }
                    .padding(.leading, -12)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Spacer(minLength: 0)
            }
        }
    }

    private func openMenu(_ s: Song) -> some View {
        Menu {
            if let u = s.url.flatMap(URL.init(string:)) { Link("In Apple Music", destination: u) }
            if let u = Self.searchLink("https://soundcloud.com/search?q=", s.search) { Link("Auf SoundCloud suchen", destination: u) }
            if let u = Self.searchLink("https://open.spotify.com/search/", s.search) { Link("Auf Spotify suchen", destination: u) }
        } label: {
            Image(systemName: "arrow.up.right.square")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Palette.ink)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Song in einer Musik-App öffnen")
    }

    static func searchLink(_ base: String, _ text: String) -> URL? {
        var ok = CharacterSet.alphanumerics
        ok.insert(charactersIn: "-_.~")
        return text.addingPercentEncoding(withAllowedCharacters: ok).flatMap { URL(string: base + $0) }
    }

    // MARK: Stimmung

    private var moods: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(songs.vibes + Vibe.choices.filter { !songs.vibes.contains($0) }) { v in
                    let on = songs.manual == v || (songs.manual == nil && songs.vibes.contains(v))
                    Button { player.stop(); songs.use(v) } label: {
                        Text(v.title)
                            .font(.system(size: 15, weight: on ? .semibold : .regular))
                            .foregroundStyle(on ? Palette.ink : Palette.sec)
                            .padding(.horizontal, 14)
                            .frame(height: 36)
                            .background(on ? Palette.s2 : .clear, in: Capsule())
                            .overlay(Capsule().strokeBorder(Palette.line).opacity(on ? 0 : 1))
                            .frame(height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.horizontal, 20)
        }
    }

    private var list: some View {
        VStack(spacing: 0) {
            ForEach(songs.songs) { s in
                HStack(spacing: 0) {
                    Button { songs.chosen = s; copied = false } label: {
                        HStack(spacing: 12) {
                            Cover(song: s)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.title).font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(songs.chosen == s ? Palette.acc : Palette.ink)
                                Byline(artist: s.artist, detail: s.badge)
                            }
                            .lineLimit(1)
                            Spacer(minLength: 8)
                        }
                        .frame(minHeight: 60)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(songs.chosen == s ? .isSelected : [])
                    PlayButton(song: s)
                }
            }
            Button { player.stop(); songs.more() } label: {
                Label("Andere Songs", systemImage: "arrow.clockwise")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Palette.ink)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
        }
        .padding(.leading, 20)
        .padding(.trailing, 8)
    }

    // MARK: Eigener Song im Video

    @ViewBuilder
    private var ownEditor: some View {
        if let o = own {
            VStack(alignment: .leading, spacing: 12) {
                Text(o.name).font(.system(size: 17, weight: .semibold)).foregroundStyle(Palette.ink).lineLimit(2)
                HStack {
                    Text("Ausschnitt \(Song.clock(o.start)) bis \(Song.clock(min(o.duration, o.start + o.length)))")
                        .font(.system(size: 15)).monospacedDigit().foregroundStyle(Palette.sec)
                    Spacer()
                    Button { player.toggleFile(o.url, from: o.start, length: o.length) } label: {
                        Image(systemName: player.playing == o.url.absoluteString ? "stop.fill" : "play.fill")
                            .foregroundStyle(Palette.ink)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Ausschnitt anhören")
                }
                Slider(value: Binding(get: { o.start }, set: { own?.start = $0; player.stop() }), in: 0...max(1, o.duration - 3))
                    .tint(Palette.acc)
                    .accessibilityLabel("Beginn des Ausschnitts")
                Picker("Länge", selection: Binding(get: { o.length }, set: { own?.length = $0; player.stop() })) {
                    Text("10 s").tag(10.0); Text("15 s").tag(15.0); Text("20 s").tag(20.0)
                }
                .pickerStyle(.segmented)
                Button("Zurück zu den Vorschlägen") { player.stop(); own = nil }
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Palette.ink)
                    .frame(minHeight: 44)
            }
        }
    }

    private func take(_ u: URL) {
        let open = u.startAccessingSecurityScopedResource()
        defer { if open { u.stopAccessingSecurityScopedResource() } }
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("eigener-song." + (u.pathExtension.isEmpty ? "m4a" : u.pathExtension))
        try? FileManager.default.removeItem(at: copy)
        guard (try? FileManager.default.copyItem(at: u, to: copy)) != nil else { problem = "Die Datei ließ sich nicht öffnen."; return }
        player.stop()
        problem = nil
        busy = true
        Task {
            let d = (try? await AVURLAsset(url: copy).load(.duration).seconds) ?? 0
            let ok = ((try? await AVURLAsset(url: copy).loadTracks(withMediaType: .audio)) ?? []).isEmpty == false
            busy = false
            guard ok, d > 3 else { problem = "Diese Datei enthält keinen lesbaren Ton. Kopiergeschützte Songs gehen nicht."; return }
            own = OwnSong(url: copy, name: u.deletingPathExtension().lastPathComponent, duration: d, start: 0)
            own?.start = min(await StoryVideo.bestStart(copy, length: 15), max(0, d - 3))
        }
    }

    // MARK: Aktionen

    private var actions: some View {
        VStack(spacing: 4) {
            Text(problem ?? hint)
                .font(.system(size: 13))
                .monospacedDigit()
                .foregroundStyle(problem == nil ? Palette.sec : Palette.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 8)
            Button { Task { await send() } } label: {
                HStack(spacing: 8) {
                    if busy { ProgressView().controlSize(.small).tint(Palette.onAcc) }
                    Text(StoryShare.direct ? "In Instagram öffnen" : "Mit Instagram teilen")
                        .font(.system(size: 17, weight: .semibold))
                }
                .foregroundStyle(Palette.onAcc)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(Palette.acc, in: Capsule())
            }
            .buttonStyle(PressStyle())
            .disabled(image == nil || busy)
            .opacity(image == nil ? 0.5 : 1)
            if own == nil {
                Button { picking = true } label: {
                    Text("Video mit eigener Audiodatei")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Palette.ink)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .disabled(image == nil || busy)
            }
        }
    }

    private var hint: String {
        if own != nil { return "Der Ausschnitt steckt fest im Video. Startpunkt ist die lauteste Stelle, meist der Refrain." }
        guard let s = songs.chosen else { return "Ohne Song geht es auch, dann nur das Foto." }
        let to = s.chorus.map { " und auf \(Song.clock($0)) schieben" } ?? ""
        return "Der Songname wird kopiert. In Instagram: Sticker, Musik, einfügen\(to)."
    }

    private func copy(_ s: Song) {
        UIPasteboard.general.string = s.search
        copied = true
        Task { try? await Task.sleep(for: .seconds(1.6)); copied = false }
    }

    private func send() async {
        guard let image, !busy else { return }
        busy = true
        defer { busy = false }
        player.stop()
        problem = nil
        let dir = FileManager.default.temporaryDirectory
        if let o = own {
            guard let url = await StoryVideo.make(image, audio: o.url, start: o.start, length: o.length) else {
                problem = "Das Video konnte nicht gebaut werden."
                return
            }
            if StoryShare.direct, let d = try? Data(contentsOf: url) { StoryShare.open(video: d, song: nil) } else { share = url }
            return
        }
        guard let jpg = UIImage(cgImage: image).jpegData(compressionQuality: 0.92) else { return }
        if StoryShare.direct {
            StoryShare.open(image: jpg, song: songs.chosen)
        } else {
            if let s = songs.chosen { UIPasteboard.general.string = s.search }
            let url = dir.appendingPathComponent("LarpCam-Story.jpg")
            try? jpg.write(to: url)
            share = url
        }
    }
}

/// Öffnet die Story aus der laufenden Kamera
struct StoryFromCamera: ViewModifier {
    @ObservedObject var cam: CameraModel

    func body(content: Content) -> some View {
        content
            .onChange(of: cam.storyItem?.id) { _, id in id == nil ? cam.resume() : cam.pause() }
            .sheet(item: $cam.storyItem) { o in StoryForItem(item: o.item, songs: o.songs) }
    }
}

/// Song zum letzten Foto, während die Kamera offen bleibt
struct SongOfferPill: View {
    @ObservedObject var cam: CameraModel

    var body: some View {
        ZStack {
            if let o = cam.songOffer, cam.held == 0, cam.countdown == nil, let song = o.songs.chosen {
                Button { cam.songOffer = nil; cam.storyItem = o } label: { label(song) }
                    .buttonStyle(PressStyle())
                    .accessibilityLabel("Story mit \(song.title) von \(song.artist)")
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: cam.songOffer?.id)
    }

    private func label(_ song: Song) -> some View {
        HStack(spacing: 8) {
            Cover(song: song, size: 28)
            Text(song.title.count > 24 ? String(song.title.prefix(22)) + "…" : song.title)
            Text("Story").foregroundStyle(Palette.acc)
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(Palette.ink)
        .padding(.leading, 8)
        .padding(.trailing, 14)
        .frame(height: 44)
        .fixedSize()
        .glass(Capsule())
    }
}
