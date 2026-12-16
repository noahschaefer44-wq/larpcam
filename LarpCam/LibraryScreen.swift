import SwiftUI

/// Eigene Bibliothek: jedes Foto mit seiner Bearbeitung, jederzeit neu bearbeitbar
struct LibraryScreen: View {
    @ObservedObject private var store = LibraryStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var open: LibraryItem?
    @State private var about = false

    private let columns = [GridItem(.flexible(), spacing: 2), GridItem(.flexible(), spacing: 2), GridItem(.flexible(), spacing: 2)]

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                BrandMark(size: 30)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Bibliothek")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(Palette.ink)
                    Text(store.items.count == 1 ? "1 Foto" : "\(store.items.count) Fotos")
                        .font(.system(size: 13))
                        .monospacedDigit()
                        .foregroundStyle(Palette.mut)
                }
                Spacer()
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
                        ForEach(store.items) { item in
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
        .sheet(isPresented: $about) { AboutView() }
        .fullScreenCover(item: $open) { item in
            if item.isVideo {
                VideoScreen(item: item) { open = nil }
            } else {
                EditorScreen(item: item) { open = nil }
            }
        }
    }

    /// Wertung für Abzeichen nachtragen, aus dem Vorschaubild
    private func rateMissing() async {
        for item in store.items where item.score == nil && !item.developing && !item.isVideo {
            guard let cg = store.thumbs[item.id]?.cgImage, let r = await Aesthetics.evaluate(cg) else { continue }
            var it = item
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
