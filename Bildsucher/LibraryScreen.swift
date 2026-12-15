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
                    .accessibilityLabel("Über Bildsucher")
                GlassIcon(symbol: "xmark", size: 40) { dismiss() }
                    .accessibilityLabel("Schließen")
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 16)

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
                            Button { open = item } label: {
                                Color.clear
                                    .aspectRatio(1, contentMode: .fit)
                                    .overlay {
                                        if let t = store.thumbs[item.id] {
                                            Image(uiImage: t).resizable().scaledToFill()
                                        } else {
                                            Palette.s1
                                        }
                                    }
                                    .clipped()
                                    .overlay(alignment: .bottomLeading) {
                                        if item.raw {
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
        .sheet(isPresented: $about) { AboutView() }
        .fullScreenCover(item: $open) { item in
            EditorScreen(item: item) { open = nil }
        }
    }
}
