import SwiftUI
import CoreImage

struct EditorScreen: View {
    let job: EditJob
    let close: () -> Void

    @State private var result: EditResult?
    @State private var failed = false
    @State private var showOriginal = false
    @State private var saveState: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Schließen", action: close)
                    .foregroundStyle(Palette.sec)
                Spacer()
                if let r = result {
                    Button(saveState ?? "Sichern") {
                        saveState = "Wird gesichert"
                        Editor.save(r.jpeg) { ok in
                            saveState = ok ? "Gesichert" : "Kein Zugriff auf Fotos"
                        }
                    }
                    .fontWeight(.medium)
                    .foregroundStyle(Palette.onAcc)
                    .padding(.horizontal, 16)
                    .frame(height: 36)
                    .background(Palette.acc, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .disabled(saveState != nil)
                }
            }
            .font(.system(size: 16))
            .padding(.horizontal, 20)
            .padding(.vertical, 12)

            if let r = result {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        photo(r)
                        Text("Gedrückt halten für das Original")
                            .font(.system(size: 13))
                            .foregroundStyle(Palette.mut)
                            .padding(.top, 8)
                            .frame(maxWidth: .infinity)

                        scoreBlock(r)
                            .padding(.top, 24)

                        VStack(spacing: 0) {
                            row("Zoom", r.zoom > 1.04 ? Fmt.one(Double(r.zoom)) + "×" : "keiner")
                            row("Horizont", abs(r.angle) < 0.1 ? "gerade" : "um " + Fmt.one(Double(abs(r.angle))) + "° gedreht")
                            row("Stürzende Linien", r.keystone.map { "um " + Fmt.one(abs($0)) + "° ausgeglichen" } ?? "keine")
                            row("Belichtung", r.exposure.reason ?? "ausgewogen")
                            row("Licht und Farbe", r.steps.isEmpty ? "unverändert" : r.steps.joined(separator: ", "))
                            row("Geprüfte Ausschnitte", "\(r.tried)")
                            row("Bewertet von", r.model)
                        }
                        .padding(.top, 16)
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 32)
                }
            } else {
                Spacer()
                VStack(spacing: 12) {
                    if failed {
                        Text("Das Foto ließ sich nicht bearbeiten")
                            .foregroundStyle(Palette.sec)
                    } else {
                        ProgressView().tint(Palette.ink)
                        Text("Die KI prüft Ausschnitte, Horizont und Licht")
                            .font(.system(size: 15))
                            .foregroundStyle(Palette.mut)
                    }
                }
                Spacer()
            }
        }
        .background(Palette.bg.ignoresSafeArea())
        .task {
            if let r = await Editor.process(job.image, meta: job.meta) { result = r } else { failed = true }
        }
    }

    private func photo(_ r: EditResult) -> some View {
        Image(uiImage: showOriginal ? r.original : r.result)
            .resizable()
            .scaledToFit()
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .frame(maxWidth: .infinity)
            .onLongPressGesture(minimumDuration: 0.15, maximumDistance: 40, perform: {}, onPressingChanged: { showOriginal = $0 })
            .accessibilityLabel(showOriginal ? "Originalfoto" : "Bearbeitetes Foto")
    }

    private func scoreBlock(_ r: EditResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Bildwertung der KI")
                .font(.system(size: 15))
                .foregroundStyle(Palette.sec)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(Fmt.score(r.after))
                    .font(.system(size: 48, weight: .medium))
                    .foregroundStyle(Palette.ink)
                    .monospacedDigit()
                Text("von 10, vorher " + Fmt.score(r.before))
                    .font(.system(size: 15))
                    .foregroundStyle(Palette.mut)
            }
            GeometryReader { g in
                let w = g.size.width
                let b = CGFloat(max(0, min(1, ((r.before ?? -1) + 1) / 2)))
                let a = CGFloat(max(0, min(1, ((r.after ?? -1) + 1) / 2)))
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.s2)
                    Capsule().fill(Palette.acc).frame(width: w * a)
                    Rectangle().fill(Palette.ink).frame(width: 2, height: 12).offset(x: max(0, w * b - 1))
                }
            }
            .frame(height: 6)
            .padding(.top, 4)
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(k).foregroundStyle(Palette.sec)
            Spacer()
            Text(v)
                .foregroundStyle(Palette.ink)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
        }
        .font(.system(size: 16))
        .padding(.vertical, 12)
        .overlay(alignment: .bottom) { Rectangle().fill(Palette.line).frame(height: 1) }
    }
}
