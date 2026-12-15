import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let cubeLUT = UTType(filenameExtension: "cube") ?? .data
}

/// Liste aller LUTs mit Suche und Import. Für den Sucher.
struct LUTList: View {
    @Binding var selected: String?
    @ObservedObject private var store = LUTStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var importing = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { selected = nil; dismiss() } label: {
                        row("Ohne LUT", on: selected == nil)
                    }
                }
                ForEach(store.categories, id: \.self) { cat in
                    let items = store.all.filter { $0.category == cat && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)) }
                    if !items.isEmpty {
                        Section(cat) {
                            ForEach(items) { l in
                                Button { selected = l.id; dismiss() } label: { row(l.name, on: selected == l.id) }
                                    .swipeActions {
                                        if !l.builtIn {
                                            Button(role: .destructive) { store.delete(l) } label: { Label("Löschen", systemImage: "trash") }
                                        }
                                    }
                            }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.bg)
            .searchable(text: $query, prompt: "Suchen")
            .navigationTitle("Film-LUTs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Fertig") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { importing = true } label: { Label("Importieren", systemImage: "square.and.arrow.down") }
                }
            }
            .lutImporter(isPresented: $importing, message: $message) { selected = $0.id }
            .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK", role: .cancel) {}
            }
        }
        .tint(Palette.acc)
        .preferredColorScheme(.dark)
    }

    private func row(_ name: String, on: Bool) -> some View {
        HStack {
            Text(name).foregroundStyle(Palette.ink)
            Spacer()
            if on { Image(systemName: "checkmark").foregroundStyle(Palette.acc) }
        }
    }
}

extension View {
    /// Datei-Import für .cube und HaldCLUT-PNG, mehrere auf einmal
    func lutImporter(isPresented: Binding<Bool>, message: Binding<String?>, onLast: @escaping (LUTInfo) -> Void) -> some View {
        fileImporter(isPresented: isPresented, allowedContentTypes: [.cubeLUT, .png, .tiff], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            var ok = 0, failed = 0
            var last: LUTInfo?
            for u in urls {
                if let info = try? LUTStore.shared.importFile(u) { ok += 1; last = info } else { failed += 1 }
            }
            if let last { onLast(last) }
            if failed > 0 {
                message.wrappedValue = "\(ok) importiert, \(failed) nicht lesbar. Unterstützt werden 3D-.cube-Dateien und HaldCLUT-PNGs"
            }
        }
    }
}
