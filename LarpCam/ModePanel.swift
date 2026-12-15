import SwiftUI

/// Leiste unter dem Sucher mit den Reglern des jeweiligen Motiv-Modus
struct ModePanel: View {
    @ObservedObject var cam: CameraModel
    @ObservedObject private var settings = AppSettings.shared
    let scan: () -> Void

    var body: some View {
        Group {
            switch cam.mode {
            case .macro:
                row {
                    chip("Fokusreihe", on: cam.stackFocus) { cam.stackFocus.toggle() }
                    chip("Peaking", on: settings.peaking) { settings.peaking.toggle() }
                }
            case .food:
                row {
                    chip("Draufsicht 90°", on: cam.foodTarget == 90) { cam.foodTarget = 90 }
                    chip("Schräg 45°", on: cam.foodTarget == 45) { cam.foodTarget = 45 }
                }
            case .pet:
                row {
                    ForEach(SoundKit.Call.allCases) { c in
                        chip(c.rawValue, on: false, symbol: "speaker.wave.2") { cam.petSound(c) }
                    }
                    chip("Serie", on: settings.burst) { settings.burst.toggle() }
                }
            case .night:
                row {
                    label(cam.tripod ? "Stativ: bis 1 s belichten" : "Aus der Hand: Nachtverarbeitung")
                }
            case .longExposure:
                VStack(spacing: 8) {
                    row {
                        chip("Lichtspuren", on: cam.trailsMax) { cam.trailsMax = true }
                        chip("Seidiges Wasser", on: !cam.trailsMax) { cam.trailsMax = false }
                    }
                    row {
                        ForEach([2.0, 4.0, 8.0, 15.0], id: \.self) { s in
                            chip("\(Int(s)) s", on: cam.exposureSeconds == s) { cam.exposureSeconds = s }
                        }
                    }
                }
            case .double:
                row {
                    ForEach(BlendMode.allCases) { b in
                        chip(b.rawValue, on: cam.blend == b) { cam.blend = b }
                    }
                    if cam.doubleFirst != nil {
                        chip("Neu", on: false, symbol: "arrow.counterclockwise") { cam.setMode(.auto); cam.setMode(.double) }
                    }
                }
            case .booth:
                row { label("Auslöser drücken, dann posen") }
            case .disposable:
                row { label("Blitz an, Film zufällig. Entwickelt wird morgen") }
            case .text:
                row { chip("Scanner öffnen", on: true, symbol: "text.viewfinder") { scan() } }
            default:
                EmptyView()
            }
        }
        .frame(minHeight: 0)
    }

    private func row<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) { c() }
                .padding(.horizontal, 16)
        }
        .frame(height: 40)
    }

    private func chip(_ text: String, on: Bool, symbol: String? = nil, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).font(.system(size: 13)) }
                Text(text)
            }
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(on ? Palette.onAcc : Palette.ink)
            .padding(.horizontal, 14)
            .frame(height: 36)
        }
        .buttonStyle(PressStyle())
        .glass(Capsule(), tint: on ? Palette.acc : nil)
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Palette.mut)
            .frame(height: 36)
    }
}

/// Winkelanzeige für Essen von oben oder schräg
struct FoodAngle: View {
    let angle: Double
    let target: Double

    var body: some View {
        let on = abs(target - angle) < 3
        ZStack {
            Circle()
                .stroke(Palette.ink.opacity(0.5), lineWidth: 1)
                .frame(width: 64, height: 64)
            Circle()
                .fill(on ? Palette.acc : Palette.ink)
                .frame(width: 10, height: 10)
                .offset(y: CGFloat(max(-30, min(30, (target - angle) * 1.2))))
            Rectangle().fill(Palette.ink.opacity(0.5)).frame(width: 20, height: 1)
        }
        .animation(.easeOut(duration: 0.1), value: angle)
    }
}

struct RGBHistogram: View {
    let channels: [[Float]]

    var body: some View {
        Canvas { ctx, size in
            let colors: [Color] = [Color(red: 1, green: 0.3, blue: 0.3), Color(red: 0.3, green: 0.9, blue: 0.4), Color(red: 0.35, green: 0.55, blue: 1)]
            for (i, ch) in channels.enumerated() where i < 3 && ch.count > 1 {
                var p = Path()
                p.move(to: CGPoint(x: 0, y: size.height))
                for (j, v) in ch.enumerated() {
                    p.addLine(to: CGPoint(x: size.width * CGFloat(j) / CGFloat(ch.count - 1), y: size.height * (1 - CGFloat(v))))
                }
                p.addLine(to: CGPoint(x: size.width, y: size.height))
                p.closeSubpath()
                ctx.blendMode = .plusLighter
                ctx.fill(p, with: .color(colors[i].opacity(0.55)))
            }
        }
        .background(Palette.s1, in: RoundedRectangle(cornerRadius: 6))
    }
}
