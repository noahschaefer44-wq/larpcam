import SwiftUI
import AVFoundation

struct CameraScreen: View {
    @StateObject private var cam = CameraModel()
    @ObservedObject private var library = LibraryStore.shared
    @State private var showControls = false
    @State private var param: CameraModel.Param = .ev
    @State private var showLibrary = false
    @State private var focusPoint: CGPoint?
    @State private var draft: CGRect?
    @State private var dragStart: CGPoint?
    @State private var dragOrigin: CGRect?
    @State private var pinchBase: CGRect?
    @State private var poseCategory = "Stehen"

    var body: some View {
        VStack(spacing: 0) {
            topBar
                .padding(.horizontal, 16)
                .frame(height: 56)

            GeometryReader { geo in
                viewfinder(geo.size)
            }
            .aspectRatio(cam.aspect.value, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .padding(.horizontal, 8)
            .animation(.easeOut(duration: 0.25), value: cam.aspect)

            Spacer(minLength: 8)

            Group {
                if showControls {
                    controlsPanel
                } else if cam.mode == .pose {
                    posePicker
                }
            }
            .transition(.opacity.combined(with: .move(edge: .bottom)))

            modeSwitcher
                .padding(.top, 12)
            bottomRow
                .padding(.horizontal, 28)
                .padding(.top, 16)
                .padding(.bottom, 8)
        }
        .background(Palette.bg.ignoresSafeArea())
        .onAppear { cam.start() }
        .sensoryFeedback(.impact(weight: .light), trigger: cam.aligned) { _, now in now }
        .fullScreenCover(item: $cam.job) { item in
            EditorScreen(item: item) { cam.job = nil }
        }
        .sheet(isPresented: $showLibrary) {
            LibraryScreen()
        }
        .animation(.easeOut(duration: 0.2), value: showControls)
        .animation(.easeOut(duration: 0.2), value: cam.mode)
    }

    // MARK: Oben

    private var topBar: some View {
        HStack(spacing: 12) {
            GlassIcon(symbol: flashIcon, active: cam.flash != .off) { cam.cycleFlash() }
                .accessibilityLabel("Blitz")
            Spacer()
            HStack(spacing: 0) {
                Button { cam.setAspect(cam.aspect.next) } label: {
                    Text(cam.aspect.rawValue)
                        .frame(minWidth: 52, minHeight: 36)
                }
                if cam.rawSupported {
                    Rectangle().fill(Palette.line).frame(width: 1, height: 16)
                    Button { cam.toggleRAW() } label: {
                        Text("RAW")
                            .foregroundStyle(cam.raw ? Palette.acc : Palette.sec)
                            .frame(minWidth: 52, minHeight: 36)
                    }
                }
                Rectangle().fill(Palette.line).frame(width: 1, height: 16)
                Text(Fmt.score(cam.liveScore))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(.easeOut(duration: 0.25), value: cam.liveScore)
                    .frame(minWidth: 52, minHeight: 36)
                    .accessibilityLabel("Bildwertung")
            }
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 4)
            .glass(Capsule())
            Spacer()
            GlassIcon(symbol: "slider.horizontal.3", active: showControls || cam.manual) { showControls.toggle() }
                .accessibilityLabel("Einstellungen")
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

    private func viewfinder(_ size: CGSize) -> some View {
        ZStack {
            if cam.denied {
                deniedView
            } else if let r = cam.renderer {
                MetalViewfinder(renderer: r, plan: cam.plan, roll: cam.roll, showLevel: !cam.flat,
                                look: cam.look, aligned: cam.aligned)
            } else {
                Color.black
            }

            if cam.mode == .pose, let p = cam.pose {
                PoseGhost(pose: p, person: cam.personBox, ok: cam.poseResult?.ok ?? [])
            }

            if let d = draft {
                Rectangle()
                    .stroke(Palette.acc, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .frame(width: d.width * size.width, height: d.height * size.height)
                    .position(x: d.midX * size.width, y: d.midY * size.height)
                    .allowsHitTesting(false)
            }

            if let f = focusPoint {
                RoundedRectangle(cornerRadius: 4)
                    .stroke(Palette.acc, lineWidth: 1.5)
                    .frame(width: 72, height: 72)
                    .position(x: f.x * size.width, y: f.y * size.height)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }

            VStack(spacing: 0) {
                HStack(alignment: .top) {
                    Spacer()
                    coachPill
                    Spacer()
                }
                .overlay(alignment: .topTrailing) {
                    if cam.userFrame != nil {
                        Button("Lösen") { cam.clearFrame() }
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Palette.ink)
                            .padding(.horizontal, 12)
                            .frame(height: 32)
                            .glass(Capsule())
                    }
                }
                Spacer()
                lensRow
            }
            .padding(12)
            .opacity(cam.denied ? 0 : 1)
        }
        .contentShape(Rectangle())
        .gesture(SpatialTapGesture().onEnded { v in
            let p = CGPoint(x: v.location.x / size.width, y: v.location.y / size.height)
            cam.focusTap(at: p)
            withAnimation(.easeOut(duration: 0.15)) { focusPoint = p }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                withAnimation(.easeOut(duration: 0.3)) { if focusPoint == p { focusPoint = nil } }
            }
        })
        .simultaneousGesture(dragGesture(size))
        .simultaneousGesture(pinchGesture)
    }

    private func dragGesture(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { v in
                let s = CGPoint(x: v.startLocation.x / size.width, y: v.startLocation.y / size.height)
                let c = CGPoint(x: v.location.x / size.width, y: v.location.y / size.height)
                if dragStart == nil {
                    dragStart = s
                    if let current = cam.plan?.crop, current.contains(s), cam.mode != .pose {
                        dragOrigin = current
                    } else {
                        dragOrigin = nil
                    }
                }
                if let o = dragOrigin {
                    draft = o.offsetBy(dx: c.x - s.x, dy: c.y - s.y)
                } else if cam.mode == .frame {
                    // Gleiches Seitenverhältnis wie der Sucher: gleiche normalisierte Kantenlänge
                    let side = max(abs(c.x - s.x), abs(c.y - s.y))
                    let x = c.x < s.x ? s.x - side : s.x
                    let y = c.y < s.y ? s.y - side : s.y
                    draft = CGRect(x: x, y: y, width: side, height: side)
                }
            }
            .onEnded { _ in
                if let d = draft, d.width > 0.08 { cam.setFrame(d) }
                draft = nil
                dragStart = nil
                dragOrigin = nil
            }
    }

    private var pinchGesture: some Gesture {
        MagnifyGesture()
            .onChanged { v in
                guard cam.mode != .pose, let base = pinchBase ?? cam.plan?.crop else { return }
                if pinchBase == nil { pinchBase = base }
                let w = min(1, max(0.15, base.width / v.magnification))
                draft = CGRect(x: base.midX - w / 2, y: base.midY - w / 2, width: w, height: w)
            }
            .onEnded { _ in
                if let d = draft { cam.setFrame(d) }
                draft = nil
                pinchBase = nil
            }
    }

    // MARK: Eine Anweisung nach fester Rangfolge

    private enum Coach {
        case text(String)
        case lens(CGFloat, String)
        case zoom(String)
        case exposure(String)
        case done(String)
    }

    private var coach: Coach {
        if cam.denied { return .text("Kein Zugriff auf die Kamera") }
        if !cam.flat && abs(cam.roll) > 1.5 { return .text("Handy gerade halten") }
        if !cam.flat && !cam.front && abs(cam.pitch) > 6 && abs(cam.pitch) < 25 {
            return .text(cam.pitch > 0 ? "Weniger nach oben kippen" : "Weniger nach unten kippen")
        }
        if cam.mode == .frame && cam.userFrame == nil { return .text("Zieh einen Rahmen um dein Motiv") }
        if let p = cam.plan {
            if p.zoom > 1.08 {
                let target = cam.zoom * p.zoom
                if let l = cam.lens(near: target) { return .lens(l, "Auf " + Fmt.zoom(l) + " wechseln") }
                return .zoom("Auf " + Fmt.zoom(target) + " zoomen")
            }
            let dx = p.crop.midX - 0.5, dy = p.crop.midY - 0.5
            var dir: [String] = []
            if dx > 0.03 { dir.append("rechts") } else if dx < -0.03 { dir.append("links") }
            if dy > 0.03 { dir.append("tiefer") } else if dy < -0.03 { dir.append("höher") }
            if !dir.isEmpty { return .text("Etwas " + dir.joined(separator: " und ")) }
        } else if cam.mode == .auto {
            return .text("Motiv suchen")
        }
        if cam.mode == .pose {
            guard let r = cam.poseResult else { return .text("Stell dich ganz ins Bild") }
            if r.score < 0.8 { return .text("Pose angleichen  \(Int(r.score * 100)) %") }
        }
        if let ev = cam.advice.evLabel {
            return .exposure((cam.advice.reason.map { $0 + "  " } ?? "") + ev)
        }
        return .done(cam.aligned ? "Perfekt, auslösen" : "Fast, ruhig halten")
    }

    private var coachPill: some View {
        let c = coach
        let label: String
        var tappable = true
        var done = false
        switch c {
        case .text(let s): label = s; tappable = false
        case .lens(_, let s): label = s
        case .zoom(let s): label = s
        case .exposure(let s): label = s
        case .done(let s): label = s; tappable = false; done = cam.aligned
        }
        return Button {
            switch c {
            case .lens(let l, _): cam.selectLens(l)
            case .zoom: cam.applySettings()
            case .exposure: cam.applyAdvice()
            default: break
            }
        } label: {
            HStack(spacing: 6) {
                Text(label)
                    .monospacedDigit()
                if tappable {
                    Image(systemName: "hand.tap")
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.sec)
                }
            }
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(done ? Palette.onAcc : Palette.ink)
            .padding(.horizontal, 16)
            .frame(height: 36)
        }
        .buttonStyle(PressStyle())
        .disabled(!tappable)
        .glass(Capsule(), tint: done ? Palette.acc : nil)
        .animation(.easeOut(duration: 0.2), value: label)
    }

    private var lensRow: some View {
        HStack(spacing: 4) {
            let active = cam.lenses.last(where: { $0 <= cam.zoom + 0.05 }) ?? cam.lenses.first
            ForEach(cam.lenses, id: \.self) { l in
                let on = l == active
                Button { cam.selectLens(l) } label: {
                    Text(on ? Fmt.zoom(cam.zoom) : Fmt.zoom(l).replacingOccurrences(of: "×", with: ""))
                        .font(.system(size: on ? 13 : 12, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(on ? Palette.acc : Palette.ink)
                        .frame(width: on ? 40 : 32, height: on ? 40 : 32)
                        .background(Color.black.opacity(on ? 0.5 : 0.35), in: Circle())
                }
                .buttonStyle(PressStyle())
            }
        }
        .padding(4)
        .glass(Capsule())
        .animation(.easeOut(duration: 0.15), value: cam.zoom)
    }

    // MARK: Einstellungen

    private var controlsPanel: some View {
        VStack(spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(CameraModel.Param.allCases) { p in
                        let on = param == p
                        Button { param = p } label: {
                            Text(p.rawValue)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(on ? Palette.acc : Palette.sec)
                                .padding(.horizontal, 14)
                                .frame(height: 32)
                        }
                        .glass(Capsule())
                    }
                    Button("Auto") { cam.setAuto() }
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(cam.manual || cam.bias != 0 ? Palette.ink : Palette.mut)
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                        .glass(Capsule())
                }
                .padding(.horizontal, 16)
            }
            Group {
                if param == .look {
                    lookRow
                } else {
                    slider(param).padding(.horizontal, 24)
                }
            }
            .frame(height: 40)
        }
    }

    private var lookRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(FilmLook.allCases) { l in
                    let on = cam.look == l
                    Button { cam.look = l } label: {
                        Text(l.rawValue)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(on ? Palette.onAcc : Palette.ink)
                            .padding(.horizontal, 14)
                            .frame(height: 36)
                    }
                    .glass(Capsule(), tint: on ? Palette.acc : nil)
                }
            }
            .padding(.horizontal, 16)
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
                value(Fmt.shutter(cam.shutter))
            case .ev:
                Slider(value: Binding(get: { cam.bias }, set: { cam.setBias(($0 * 3).rounded() / 3) }), in: -2...2)
                value(Fmt.signed(Double(cam.bias)) + " EV")
            case .focus:
                Slider(value: Binding(get: { cam.focus }, set: { cam.setFocus($0) }), in: 0...1)
                value(cam.focus < 0.05 ? "nah" : cam.focus > 0.95 ? "fern" : Fmt.one(Double(cam.focus * 10)))
            case .look:
                EmptyView()
            }
        }
        .tint(Palette.acc)
    }

    private func value(_ s: String) -> some View {
        Text(s)
            .font(.system(size: 15, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(Palette.ink)
            .frame(width: 84, alignment: .trailing)
    }

    // MARK: Posen

    private var posePicker: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                ForEach(PoseLibrary.categories, id: \.self) { c in
                    Button { poseCategory = c } label: {
                        Text(c)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(poseCategory == c ? Palette.acc : Palette.sec)
                            .padding(.horizontal, 12)
                            .frame(height: 28)
                    }
                    .glass(Capsule())
                }
                Spacer()
                Text(cam.pose?.name ?? "")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.mut)
                    .lineLimit(1)
            }
            .padding(.horizontal, 16)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 8) {
                        ForEach(PoseLibrary.all.filter { $0.category == poseCategory }) { p in
                            let on = cam.pose?.id == p.id
                            Button { cam.setPose(p) } label: {
                                PoseThumb(pose: p)
                                    .frame(width: 44, height: 60)
                                    .background(on ? Palette.s2 : Palette.s1, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .stroke(on ? Palette.acc : Color.clear, lineWidth: 1.5))
                            }
                            .id(p.id)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .frame(height: 60)
                .onAppear { if let id = cam.pose?.id { proxy.scrollTo(id) } }
            }
        }
    }

    // MARK: Modi und Auslöser

    private var modeSwitcher: some View {
        HStack(spacing: 4) {
            ForEach(CameraModel.Mode.allCases) { m in
                Button {
                    cam.mode = m
                    if m != .frame { cam.clearFrame() }
                } label: {
                    Text(m.rawValue)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(cam.mode == m ? Palette.acc : Palette.sec)
                        .padding(.horizontal, 16)
                        .frame(height: 36)
                        .background(cam.mode == m ? Color.white.opacity(0.1) : Color.clear, in: Capsule())
                }
            }
        }
        .padding(4)
        .glass(Capsule())
    }

    private var bottomRow: some View {
        HStack {
            Button { showLibrary = true } label: {
                Group {
                    if let first = library.items.first, let img = library.thumbs[first.id] {
                        Image(uiImage: img).resizable().scaledToFill()
                    } else {
                        Palette.s1
                    }
                }
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Palette.line, lineWidth: 1))
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Bibliothek")
            .frame(maxWidth: .infinity, alignment: .leading)

            Button { cam.capture() } label: {
                ZStack {
                    Circle().stroke(cam.aligned ? Palette.acc : Palette.ink, lineWidth: 4)
                    Circle()
                        .fill(cam.aligned ? Palette.acc : Palette.ink)
                        .padding(cam.busyCapture ? 14 : 8)
                }
                .frame(width: 78, height: 78)
                .animation(.easeOut(duration: 0.2), value: cam.aligned)
                .animation(.easeOut(duration: 0.12), value: cam.busyCapture)
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Auslösen")

            GlassIcon(symbol: "arrow.triangle.2.circlepath", size: 48) { cam.switchCamera() }
                .accessibilityLabel("Kamera wechseln")
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private var deniedView: some View {
        VStack(spacing: 12) {
            Text("Kein Zugriff auf die Kamera")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Palette.ink)
            Text("Erlaube den Zugriff in den Einstellungen")
                .font(.system(size: 15))
                .foregroundStyle(Palette.mut)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.s1)
    }
}

// MARK: Posen zeichnen

/// Zielpose als heller Umriss über dem Sucher. Passende Gliedmaßen werden gelb.
struct PoseGhost: View {
    let pose: Pose
    let person: CGRect?
    let ok: Set<String>

    var body: some View {
        Canvas { ctx, size in
            let box = person ?? CGRect(x: 0.3, y: 0.14, width: 0.4, height: 0.74)
            let h = box.height * size.height
            let cx = box.midX * size.width, top = box.minY * size.height
            func pt(_ k: String) -> CGPoint? {
                pose.joints[k].map { CGPoint(x: cx + ($0.x - 0.5) * h, y: top + $0.y * h) }
            }
            let limbFor: [String: String] = [
                "lS-lE": "lu", "lE-lW": "lf", "rS-rE": "ru", "rE-rW": "rf",
                "lH-lK": "lt", "lK-lA": "ls", "rH-rK": "rt", "rK-rA": "rs"
            ]
            for (a, b) in Pose.bones {
                guard let pa = pt(a), let pb = pt(b) else { continue }
                var path = Path()
                path.move(to: pa)
                path.addLine(to: pb)
                let good = limbFor[a + "-" + b].map { ok.contains($0) } ?? false
                ctx.stroke(path, with: .color(good ? Palette.acc : Color.white.opacity(0.7)),
                           style: StrokeStyle(lineWidth: 5, lineCap: .round))
            }
            if let head = pt("head") {
                let r = h * 0.055
                ctx.stroke(Path(ellipseIn: CGRect(x: head.x - r, y: head.y - r, width: r * 2, height: r * 2)),
                           with: .color(.white.opacity(0.7)), lineWidth: 4)
            }
        }
        .allowsHitTesting(false)
    }
}

struct PoseThumb: View {
    let pose: Pose

    var body: some View {
        Canvas { ctx, size in
            let h = size.height * 0.84
            let top = size.height * 0.08
            func pt(_ k: String) -> CGPoint? {
                pose.joints[k].map { CGPoint(x: size.width / 2 + ($0.x - 0.5) * h, y: top + $0.y * h) }
            }
            var path = Path()
            for (a, b) in Pose.bones {
                guard let pa = pt(a), let pb = pt(b) else { continue }
                path.move(to: pa)
                path.addLine(to: pb)
            }
            ctx.stroke(path, with: .color(Palette.ink), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            if let head = pt("head") {
                let r = h * 0.055
                ctx.fill(Path(ellipseIn: CGRect(x: head.x - r, y: head.y - r, width: r * 2, height: r * 2)), with: .color(Palette.ink))
            }
        }
    }
}
