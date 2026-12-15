import SwiftUI
import AVFoundation
import PhotosUI

struct CameraScreen: View {
    enum Tool: Hashable { case look, param(CameraModel.Param) }

    @StateObject private var cam = CameraModel()
    @State private var pick: PhotosPickerItem?
    @State private var tool: Tool = .look

    var body: some View {
        VStack(spacing: 0) {
            topBar
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 12)

            viewfinder
                .aspectRatio(3.0 / 4.0, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(.horizontal, 12)

            Text(hint)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(Palette.ink)
                .lineLimit(2)
                .frame(maxWidth: .infinity, minHeight: 52, alignment: .topLeading)
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .animation(.easeOut(duration: 0.2), value: hint)

            toolArea
                .padding(.top, 4)

            Spacer(minLength: 8)
            controls
                .padding(.horizontal, 24)
                .padding(.bottom, 12)
        }
        .background(Palette.bg.ignoresSafeArea())
        .onAppear { cam.start() }
        .onChange(of: pick) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let img = CIImage(data: data, options: [.applyOrientationProperty: true]) {
                    cam.job = EditJob(image: img, meta: CaptureMeta(look: cam.look))
                }
                pick = nil
            }
        }
        .fullScreenCover(item: $cam.job) { job in
            EditorScreen(job: job) { cam.job = nil }
        }
    }

    // MARK: Kopf

    private var topBar: some View {
        HStack(alignment: .center, spacing: 12) {
            Text("Bildsucher")
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(Palette.ink)
            Spacer()
            HStack(spacing: 6) {
                Text("Bildwertung").foregroundStyle(Palette.mut)
                Text(Fmt.score(cam.liveScore))
                    .foregroundStyle(Palette.ink)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(.easeOut(duration: 0.25), value: cam.liveScore)
            }
            .font(.system(size: 15))
            Button { cam.cycleFlash() } label: {
                Image(systemName: flashIcon)
                    .font(.system(size: 17))
                    .foregroundStyle(cam.flash == .off ? Palette.sec : Palette.acc)
                    .frame(width: 40, height: 40)
                    .background(Palette.s1, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .accessibilityLabel("Blitz")
        }
    }

    private var flashIcon: String {
        switch cam.flash {
        case .on: return "bolt.fill"
        case .auto: return "bolt.badge.automatic"
        default: return "bolt.slash"
        }
    }

    // MARK: Sucher

    private var viewfinder: some View {
        ZStack {
            if cam.denied {
                deniedView
            } else if let r = cam.renderer {
                MetalViewfinder(renderer: r, plan: cam.plan, roll: cam.roll, showLevel: !cam.flat, look: cam.look)
            } else {
                Color.black
            }
            VStack(spacing: 0) {
                HStack(alignment: .top) {
                    chip(readout, quiet: true)
                    Spacer()
                    VStack(alignment: .trailing, spacing: 6) {
                        if let r = cam.advice.reason { chip(r) }
                        if let ev = cam.advice.evLabel { chip(ev) }
                        if cam.advice.flash { chip("Blitz empfohlen") }
                    }
                }
                Spacer()
                lensRow
            }
            .padding(12)
            .opacity(cam.denied ? 0 : 1)
        }
    }

    private var readout: String {
        let s = cam.shutter
        let t = s >= 0.5 ? Fmt.one(s) + " s" : "1/\(Int((1 / max(s, 0.0001)).rounded())) s"
        return "ISO \(Int(cam.iso.rounded())) · " + t
    }

    private func chip(_ text: String, quiet: Bool = false) -> some View {
        Text(text)
            .font(.system(size: 13, weight: quiet ? .regular : .medium))
            .monospacedDigit()
            .foregroundStyle(quiet ? Palette.sec : Palette.ink)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(.black.opacity(0.55), in: Capsule())
    }

    private var lensRow: some View {
        HStack(spacing: 8) {
            ForEach(cam.lenses, id: \.self) { l in
                let on = abs(cam.zoom - l) < 0.05
                Button { cam.selectLens(l) } label: {
                    Text(on ? Fmt.one(Double(cam.zoom)).replacingOccurrences(of: ",0", with: "") + "×" : lensLabel(l))
                        .font(.system(size: 13, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(on ? Palette.bg : Palette.ink)
                        .frame(width: on ? 44 : 36, height: 36)
                        .background(on ? Palette.ink : Color.black.opacity(0.55), in: Circle())
                }
                .buttonStyle(PressStyle())
            }
        }
        .padding(4)
        .background(.black.opacity(0.3), in: Capsule())
        .animation(.easeOut(duration: 0.15), value: cam.zoom)
    }

    private func lensLabel(_ l: CGFloat) -> String {
        l < 1 ? Fmt.one(Double(l)) : Fmt.one(Double(l)).replacingOccurrences(of: ",0", with: "")
    }

    // MARK: Looks und manuelle Steuerung

    private var toolArea: some View {
        VStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    tab("Look", .look)
                    ForEach(CameraModel.Param.allCases) { p in tab(p.rawValue, .param(p)) }
                    Button("Auto") { cam.setAuto() }
                        .font(.system(size: 15))
                        .foregroundStyle(cam.manual ? Palette.ink : Palette.mut)
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                        .overlay(Capsule().stroke(Palette.line, lineWidth: 1))
                }
                .padding(.horizontal, 20)
            }
            Group {
                switch tool {
                case .look: lookRow
                case .param(let p): slider(p).padding(.horizontal, 20)
                }
            }
            .frame(height: 40)
        }
    }

    private func tab(_ title: String, _ t: Tool) -> some View {
        let on = tool == t
        return Button { tool = t } label: {
            Text(title)
                .font(.system(size: 15))
                .foregroundStyle(on ? Palette.ink : Palette.sec)
                .padding(.horizontal, 14)
                .frame(height: 32)
                .background(on ? Palette.s2 : Palette.s1, in: Capsule())
        }
    }

    private var lookRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Look.allCases) { l in
                    let on = cam.look == l
                    Button { cam.look = l } label: {
                        Text(l.rawValue)
                            .font(.system(size: 15, weight: on ? .medium : .regular))
                            .foregroundStyle(on ? Palette.onAcc : Palette.sec)
                            .padding(.horizontal, 14)
                            .frame(height: 36)
                            .background(on ? Palette.acc : Palette.s1, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }
            .padding(.horizontal, 20)
        }
    }

    @ViewBuilder
    private func slider(_ p: CameraModel.Param) -> some View {
        HStack(spacing: 12) {
            switch p {
            case .iso:
                Slider(value: Binding(get: { cam.iso }, set: { cam.setManualExposure(iso: $0) }), in: cam.isoRange)
                value("ISO \(Int(cam.iso.rounded()))")
            case .shutter:
                let lo = log(cam.shutterRange.lowerBound), hi = log(cam.shutterRange.upperBound)
                Slider(value: Binding(get: { log(max(cam.shutter, 1e-5)) }, set: { cam.setManualExposure(shutter: exp($0)) }), in: lo...hi)
                value(cam.shutter >= 0.5 ? Fmt.one(cam.shutter) + " s" : "1/\(Int((1 / max(cam.shutter, 0.0001)).rounded())) s")
            case .ev:
                Slider(value: Binding(get: { cam.bias }, set: { cam.setBias(($0 * 3).rounded() / 3) }), in: -2...2)
                value((cam.bias >= 0 ? "+" : "−") + Fmt.one(Double(abs(cam.bias))))
            case .focus:
                Slider(value: Binding(get: { cam.focus }, set: { cam.setFocus($0) }), in: 0...1)
                value(cam.focus < 0.05 ? "nah" : cam.focus > 0.95 ? "fern" : Fmt.one(Double(cam.focus * 10)))
            }
        }
        .tint(Palette.acc)
    }

    private func value(_ s: String) -> some View {
        Text(s)
            .font(.system(size: 15))
            .monospacedDigit()
            .foregroundStyle(Palette.ink)
            .frame(width: 76, alignment: .trailing)
    }

    // MARK: Auslöser

    private var controls: some View {
        HStack {
            PhotosPicker(selection: $pick, matching: .images) {
                Image(systemName: "photo.on.rectangle")
                    .font(.system(size: 18))
                    .foregroundStyle(Palette.sec)
                    .frame(width: 48, height: 48)
                    .background(Palette.s1, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .accessibilityLabel("Foto aus der Mediathek")
            .frame(maxWidth: .infinity, alignment: .leading)

            Button { cam.capture() } label: {
                Circle()
                    .fill(Palette.ink)
                    .padding(6)
                    .overlay(Circle().stroke(Palette.ink, lineWidth: 3))
                    .frame(width: 76, height: 76)
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Auslösen")

            Button { cam.applied ? cam.resetSettings() : cam.applySettings() } label: {
                VStack(spacing: 2) {
                    Text(cam.applied ? "Zurück" : "Einstellen")
                        .font(.system(size: 15, weight: .medium))
                    Text(settingsLine)
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(cam.applied ? Palette.onAcc.opacity(0.7) : Palette.mut)
                }
                .foregroundStyle(cam.applied ? Palette.onAcc : Palette.ink)
                .frame(width: 104, height: 48)
                .background(cam.applied ? Palette.acc : Palette.s1, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(PressStyle())
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private var settingsLine: String {
        if cam.applied { return Fmt.one(Double(cam.zoom)) + "× · " + (cam.bias >= 0 ? "+" : "−") + Fmt.one(Double(abs(cam.bias))) }
        var parts: [String] = []
        if let p = cam.plan, p.zoom > 1.08 { parts.append(Fmt.one(Double(cam.zoom * p.zoom)) + "×") }
        if let ev = cam.advice.evLabel { parts.append(ev) }
        return parts.isEmpty ? "Fokus, Licht" : parts.joined(separator: " · ")
    }

    private var deniedView: some View {
        VStack(spacing: 12) {
            Text("Kein Zugriff auf die Kamera")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Palette.ink)
            Text("Erlaube den Zugriff in den Einstellungen oder wähle ein Foto aus der Mediathek")
                .font(.system(size: 15))
                .foregroundStyle(Palette.mut)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.s1)
    }

    // MARK: Anweisung

    private var hint: String {
        if cam.denied { return "Foto aus der Mediathek wählen" }
        var parts: [String] = []
        if !cam.flat && abs(cam.roll) > 1.5 { parts.append("Handy gerade halten") }
        if !cam.flat && abs(cam.pitch) > 4 && abs(cam.pitch) < 25 {
            parts.append(cam.pitch > 0 ? "weniger nach oben kippen" : "weniger nach unten kippen")
        }
        if let p = cam.plan {
            let dx = p.crop.midX - 0.5, dy = p.crop.midY - 0.5
            var dir: [String] = []
            if dx > 0.04 { dir.append("rechts") } else if dx < -0.04 { dir.append("links") }
            if dy > 0.04 { dir.append("tiefer") } else if dy < -0.04 { dir.append("höher") }
            if !dir.isEmpty { parts.append("Kamera etwas " + dir.joined(separator: " und ")) }
            if p.zoom > 1.08 { parts.append("auf " + Fmt.one(Double(cam.zoom * p.zoom)) + "× zoomen") }
        } else if parts.isEmpty {
            return "Richte die Kamera auf ein Motiv"
        }
        if parts.isEmpty { return "Passt so, jetzt auslösen" }
        let s = parts.prefix(2).joined(separator: ", ")
        return s.prefix(1).uppercased() + s.dropFirst()
    }
}

struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
