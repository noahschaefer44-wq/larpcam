import SwiftUI

/// Ein Werkzeug in der Leiste über dem Auslöser
struct Tool: Identifiable {
    enum Kind {
        case toggle(() -> Void)
        case action(() -> Void)
        case choice([String], String, (String) -> Void)
        case slider(ClosedRange<Double>, Double, (Double) -> String, (Double) -> Void)
    }
    let id: String
    let icon: String
    var value: String? = nil
    var active = false
    let kind: Kind
}

/// Werkzeugleiste: nur die Tools des aktuellen Modus, Regler klappt direkt darüber auf.
/// Ohne Kasten drumherum, die Ränder blenden in den Hintergrund aus.
struct ToolDock: View {
    let tools: [Tool]
    @Binding var open: String?

    var body: some View {
        VStack(spacing: 12) {
            if let id = open, let t = tools.first(where: { $0.id == id }) {
                expanded(t)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(tools) { t in
                        chip(t)
                    }
                }
                .padding(.horizontal, 24)
                .frame(minWidth: UIScreen.main.bounds.width)
            }
            .mask(EdgeFade())
        }
        .animation(.easeOut(duration: 0.2), value: open)
        .onChange(of: tools.map(\.id)) { _, ids in
            if let o = open, !ids.contains(o) { open = nil }
        }
    }

    private func chip(_ t: Tool) -> some View {
        let isOpen = open == t.id
        return Button {
            switch t.kind {
            case .toggle(let f), .action(let f):
                open = nil
                f()
            case .choice, .slider:
                open = isOpen ? nil : t.id
            }
        } label: {
            VStack(spacing: 4) {
                Image(systemName: t.icon)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(t.active || isOpen ? Palette.acc : Palette.ink)
                    .frame(width: 40, height: 40)
                    .glass(Circle(), tint: isOpen ? Color.white.opacity(0.12) : nil)
                Text(t.value ?? t.id)
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .lineLimit(1)
                    .foregroundStyle(t.active ? Palette.acc : Palette.sec)
                    .frame(maxWidth: 64)
            }
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(t.id)
    }

    @ViewBuilder
    private func expanded(_ t: Tool) -> some View {
        switch t.kind {
        case .choice(let options, let selected, let pick):
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(options, id: \.self) { o in
                        Button {
                            pick(o)
                        } label: {
                            Text(o)
                                .font(.system(size: 14, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(o == selected ? Palette.onAcc : Palette.ink)
                                .padding(.horizontal, 14)
                                .frame(height: 36)
                        }
                        .buttonStyle(PressStyle())
                        .glass(Capsule(), tint: o == selected ? Palette.acc : nil)
                    }
                }
                .padding(.horizontal, 24)
                .frame(minWidth: UIScreen.main.bounds.width)
            }
            .mask(EdgeFade())
        case .slider(let range, let value, let label, let set):
            DockSlider(range: range, start: value, label: label, set: set)
                .padding(.horizontal, 24)
        default:
            EmptyView()
        }
    }
}

private struct DockSlider: View {
    let range: ClosedRange<Double>
    let start: Double
    let label: (Double) -> String
    let set: (Double) -> Void
    @State private var v: Double = 0

    var body: some View {
        HStack(spacing: 12) {
            Slider(value: $v, in: range)
                .tint(Palette.acc)
                .onChange(of: v) { _, n in set(n) }
            Text(label(v))
                .font(.system(size: 14, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(Palette.ink)
                .frame(width: 56, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .frame(height: 44)
        .glass(Capsule())
        .onAppear { v = start }
    }
}

/// Weiches Ausblenden links und rechts statt harter Kante
struct EdgeFade: View {
    var body: some View {
        LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.08),
                               .init(color: .black, location: 0.92), .init(color: .clear, location: 1)],
                       startPoint: .leading, endPoint: .trailing)
    }
}

/// Ton-Pegel als fünf kurze Balken
struct AudioBar: View {
    let level: Float

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(0..<5, id: \.self) { i in
                let on = level > Float(i) / 5 + 0.02
                RoundedRectangle(cornerRadius: 1)
                    .fill(on ? (i == 4 ? Palette.rec : Palette.ink) : Palette.mut.opacity(0.4))
                    .frame(width: 3, height: CGFloat(6 + i * 2))
            }
        }
        .animation(.easeOut(duration: 0.1), value: level)
        .accessibilityLabel("Ton-Pegel")
    }
}

/// Aktueller Shot im Szenen-Generator
struct SceneCard: View {
    let plan: ScenePlan
    let index: Int
    let hint: String?
    let progress: Double?
    let skip: () -> Void
    let cancel: () -> Void

    var body: some View {
        let shot = plan.shots[index]
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Shot \(index + 1) von \(plan.shots.count)")
                    .foregroundStyle(Palette.acc)
                Text("\(shot.framing.rawValue) · \(shot.angle.rawValue) · \(Int(shot.seconds)) s")
                    .foregroundStyle(Palette.sec)
                Spacer(minLength: 0)
                if progress == nil {
                    Button(action: skip) { Image(systemName: "forward.end") }
                        .accessibilityLabel("Shot überspringen")
                    Button(action: cancel) { Image(systemName: "xmark") }
                        .accessibilityLabel("Szene abbrechen")
                }
            }
            .font(.system(size: 12, weight: .medium))
            .monospacedDigit()
            Text(shot.title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Palette.ink)
            Text(shot.note)
                .font(.system(size: 14))
                .foregroundStyle(Palette.sec)
                .fixedSize(horizontal: false, vertical: true)
            if let progress {
                GeometryReader { g in
                    Capsule().fill(Palette.mut.opacity(0.3))
                        .overlay(alignment: .leading) {
                            Capsule().fill(Palette.rec).frame(width: g.size.width * progress)
                        }
                }
                .frame(height: 4)
            } else if let hint {
                Text(hint)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Palette.acc)
            } else {
                Text("Passt. Aufnahme starten")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Palette.ink)
            }
        }
        .foregroundStyle(Palette.ink)
        .padding(16)
        .frame(maxWidth: 360, alignment: .leading)
        .glass(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}
