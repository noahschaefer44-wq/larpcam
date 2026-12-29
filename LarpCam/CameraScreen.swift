import SwiftUI
import AVFoundation

struct CameraScreen: View {
    @StateObject private var cam: CameraModel
    @ObservedObject private var settings = AppSettings.shared
    @AppStorage("devMode") private var devMode = false
    @State private var showSettings = false
    @ObservedObject private var library = LibraryStore.shared
    @State private var showControls = false
    @State private var param: CameraModel.Param = .ev
    @State private var showLibrary = false
    @State private var focusPoint: CGPoint?
    @State private var poseCategory = PoseLibrary.roles.first ?? "Model"
    @State private var showLUTs = false
    @State private var showFilters: Bool
    @State private var hud = true
    @State private var showScanner = false
    @StateObject private var voice = VoiceTrigger()
    @State private var savedBrightness: CGFloat?
    @State private var openTool: String?
    @State private var ideaPrompt = false
    @State private var idea = ""
    @State private var menu: TopMenu?
    @State private var showTools = false
    @State private var showPoses = false
    @State private var drawStart: CGPoint?
    @State private var drawRect: CGRect?
    @State private var pickedPose = false

    private enum TopMenu { case format, exposure }

    init(cam: @autoclosure @escaping () -> CameraModel = CameraModel(), filters: Bool = false) {
        _cam = StateObject(wrappedValue: cam())
        _showFilters = State(initialValue: filters)
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
                .padding(.horizontal, 12)
                .frame(height: 52)
                .opacity(hud ? 1 : 0)

            GeometryReader { geo in
                viewfinder(geo.size)
            }
            .aspectRatio(cam.aspect.value, contentMode: .fit)
            .overlay(alignment: .top) {
                Group {
                    if menu == .format { formatPanel } else if menu == .exposure { exposureStrip }
                }
                .padding(.top, 8)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
            .animation(.easeOut(duration: 0.25), value: cam.aspect)

            // Beim Filtern Platz sparen, damit der Sucher gleich groß bleibt
            if !showFilters {
                hintLine
                    .padding(.horizontal, 20)
                    .frame(height: 44)
                    .opacity(hud && cam.held == 0 ? 1 : 0)
            } else {
                Color.clear.frame(height: 8)
            }

            Spacer(minLength: 0)

            Group {
                if !hud || cam.controlsFullscreen {
                    EmptyView()
                } else if showControls {
                    controlsPanel
                } else if showFilters {
                    FilterStrip(cam: cam, close: { showFilters = false }, openList: { showLUTs = true })
                } else if picksVisible && !showTools {
                    PicksPanel(cam: cam) { showFilters = true }
                } else if showTools {
                    ToolDock(tools: tools, open: $openTool)
                } else {
                    iconRow
                }
            }
            .transition(.opacity.combined(with: .move(edge: .bottom)))
            .onChange(of: cam.mode) { _, _ in openTool = nil }

            // Filterleiste und Vorschläge brauchen den Platz der Modusleiste, sonst springt die Bildgröße
            if !(showFilters || (picksVisible && !showTools && !showControls)) || cam.controlsFullscreen {
                modeSwitcher
                    .padding(.top, 8)
                    .opacity(hud ? 1 : 0)
            }
            bottomRow
                .padding(.horizontal, 28)
                .padding(.top, 12)
                .padding(.bottom, 8)
                .overlay(alignment: calloutText == "Zum Scannen tippen" ? .topTrailing : .top) {
                    if let c = calloutText, hud {
                        Callout(text: c)
                            .offset(x: c == "Zum Scannen tippen" ? -2 : 0, y: -40)
                            .allowsHitTesting(false)
                            .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .bottom)))
                    }
                }
                .animation(.easeOut(duration: 0.2), value: calloutText)
        }
        .buttonStyle(PressStyle())
        .background(Palette.bg.ignoresSafeArea())
        .background(HardwareShutter { cam.trigger() })
        .onAppear {
            cam.start()
            applyAmbient(true)
        }
        .onDisappear { applyAmbient(false) }
        .onChange(of: showControls, initial: true) { _, on in cam.wantsHistogram = on }
        .onChange(of: settings.voice) { _, _ in applyAmbient(true) }
        .onChange(of: settings.gps) { _, on in on ? LocationService.shared.start() : LocationService.shared.stop() }
        .onChange(of: showScanner) { _, open in open ? cam.pause() : cam.resume() }
        .alert("Deine Szene", isPresented: $ideaPrompt) {
            TextField("z. B. Kaffee holen als Agentenfilm", text: $idea)
            Button("Planen") {
                let i = idea
                Task {
                    let plan = await SceneLibrary.custom(i)
                    await MainActor.run { cam.startScene(plan) }
                }
            }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("LarpCam schreibt eine Shotliste dazu")
        }
        .fullScreenCover(item: $cam.lastClipOpen) { item in
            VideoScreen(item: item) { cam.lastClipOpen = nil }
        }
        .sheet(isPresented: $showScanner) { TextScanSheet() }
        .onChange(of: cam.job?.id) { _, id in id == nil ? cam.resume() : cam.pause() }
        .onChange(of: showLibrary) { _, open in open ? cam.pause() : cam.resume() }
        .sensoryFeedback(.impact(weight: .light), trigger: cam.aligned) { _, now in now && settings.haptics }
        .fullScreenCover(item: $cam.job) { item in
            EditorScreen(item: item) { cam.job = nil }
        }
        .onChange(of: cam.storyItem?.id) { _, id in id == nil ? cam.resume() : cam.pause() }
        .sheet(item: $cam.storyItem) { o in StoryForItem(item: o.item, songs: o.songs) }
        .sheet(isPresented: $showLibrary) {
            LibraryScreen()
        }
        .sheet(isPresented: $showSettings) { SettingsScreen(cam: cam) }
        .sheet(isPresented: $showPoses) {
            PoseLibrarySheet(current: cam.pose) { p in
                if cam.mode != .pose { cam.setMode(.pose) }
                cam.setPose(p)
                pickedPose = true
            }
        }
        .onChange(of: showPoses) { _, open in open ? cam.pause() : cam.resume() }
        .onChange(of: cam.sceneRoles) { _, roles in
            // Rolle passend zur Szene vorschlagen, solange keine selbst gewählt ist
            guard settings.suggestPoses, cam.mode == .pose, !pickedPose, let r = roles.first,
                  cam.pose?.role != r, let p = PoseLibrary.all.first(where: { $0.role == r }) else { return }
            cam.setPose(p)
        }
        .animation(.easeOut(duration: 0.2), value: menu)
        .animation(.easeOut(duration: 0.2), value: showTools)
        .animation(.easeOut(duration: 0.2), value: showFilters)
        .animation(.easeOut(duration: 0.2), value: picksVisible)
        .sheet(isPresented: $showLUTs) {
            LUTList(selected: Binding(get: { cam.grade.lut }, set: { cam.grade = $0.map { Grade(lut: $0) } ?? .none }))
        }
        .animation(.easeOut(duration: 0.2), value: showControls)
        .animation(.easeOut(duration: 0.2), value: cam.mode)
    }

    // MARK: Oben

    private var topBar: some View {
        HStack(spacing: 4) {
            if cam.mode.isVideo {
                barButton(menu == nil ? nil : "xmark", text: cam.activeQuality.label, on: false) { menu = nil }
                    .opacity(cam.videoRecording ? 0 : 1)
            } else {
                barButton(cam.aspect == .r9x16 ? "rectangle.portrait" : "rectangle.portrait", text: cam.aspect.rawValue,
                          chevron: true, on: menu == .format) { menu = menu == .format ? nil : .format }
                    .accessibilityLabel("Format")
            }
            Spacer(minLength: 0)
            if cam.mode.isVideo {
                statusPill
            } else {
                barButton(flashIcon, on: cam.flash != .off) { cam.cycleFlash() }
                    .accessibilityLabel("Blitz")
                barButton("camera.aperture", chevron: true, on: menu == .exposure || cam.manual || abs(cam.bias) > 0.05) {
                    menu = menu == .exposure ? nil : .exposure
                }
                .accessibilityLabel("Belichtung")
            }
            Spacer(minLength: 0)
            barButton("ellipsis", on: showTools) {
                menu = nil
                showControls = false
                showTools.toggle()
            }
            .accessibilityLabel("Werkzeuge")
            .opacity(cam.videoRecording ? 0 : 1)
        }
    }

    private func barButton(_ symbol: String?, text: String? = nil, chevron: Bool = false, on: Bool,
                           _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).font(.system(size: 17, weight: .regular)).turned(cam.held) }
                if let text {
                    Text(text)
                        .font(.system(size: 16, weight: .semibold))
                        .monospacedDigit()
                }
                if chevron {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .bold))
                        .rotationEffect(.degrees(on ? 180 : 0))
                }
            }
            .foregroundStyle(on ? Palette.acc : Palette.ink)
            .padding(.horizontal, 12)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }

    /// Format, Ausrichtung und RAW
    private var formatPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Seitenverhältnis")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.mut)
            HStack(spacing: 8) {
                ForEach(AspectRatio.allCases) { a in
                    let on = cam.aspect == a
                    Button { cam.setAspect(a) } label: {
                        VStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 3)
                                .stroke(on ? Palette.acc : Palette.sec, lineWidth: 1.5)
                                .frame(width: 22 * min(1, a.value / 0.75), height: 22 / max(a.value, 0.75) * 0.75 + 6)
                                .frame(height: 34)
                            Text(a.rawValue)
                                .font(.system(size: 13, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(on ? Palette.acc : Palette.ink)
                        }
                        .frame(maxWidth: .infinity, minHeight: 64)
                        .background(on ? Palette.s2 : .clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(PressStyle())
                }
            }
            if cam.rawSupported {
                HStack {
                    Text("RAW")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Palette.ink)
                    Spacer()
                    Picker("RAW", selection: Binding(get: { cam.raw }, set: { if $0 != cam.raw { cam.toggleRAW() } })) {
                        Text("Aus").tag(false)
                        Text("An").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 140)
                }
            }
        }
        .padding(16)
        .frame(width: 300)
        .background(Palette.s1.opacity(0.96), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Palette.line))
    }

    /// Belichtungsleiste: Automatik, Zeit, ISO, Korrektur mit Skala
    private var exposureStrip: some View {
        VStack(spacing: 12) {
            HStack(spacing: 16) {
                Button { cam.setAuto() } label: {
                    Text("AUTO")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(cam.manual ? Palette.mut : Palette.acc)
                }
                Rectangle().fill(Palette.line).frame(width: 1, height: 16)
                Button { param = .shutter; showControls = true; menu = nil } label: {
                    Text(Fmt.shutter(cam.shutter)).monospacedDigit()
                }
                Button { param = .iso; showControls = true; menu = nil } label: {
                    Text("ISO \(Int(cam.iso.rounded()))").monospacedDigit()
                }
                Text(Fmt.signed(Double(cam.bias)))
                    .monospacedDigit()
                    .foregroundStyle(abs(cam.bias) > 0.05 ? Palette.acc : Palette.ink)
            }
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(Palette.ink)
            RulerSlider(value: Binding(get: { Double(cam.bias) }, set: { cam.setBias(Float(($0 * 10).rounded() / 10)) }),
                        range: -2...2, step: 0.1)
                .frame(height: 36)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(width: 320)
        .background(Palette.s1.opacity(0.96), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Palette.line))
    }

    /// Ein Wert in der Mitte beim Video: Format und Zeit
    @ViewBuilder
    private var statusPill: some View {
        HStack(spacing: 8) {
            if cam.videoRecording {
                Circle().fill(Palette.rec).frame(width: 8, height: 8)
                Text(VideoScreen.time(cam.videoTime))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                if settings.videoHUD != "Minimal" {
                    AudioBar(level: cam.audioLevel)
                }
            } else if settings.videoHUD != "Minimal", let m = cam.storageMinutes {
                Text("\(m) min frei")
                    .foregroundStyle(Palette.mut)
            }
        }
        .font(.system(size: 14, weight: .medium))
        .foregroundStyle(Palette.ink)
        .padding(.horizontal, 14)
        .frame(height: 36)
        .glass(Capsule(), tint: cam.videoRecording ? Palette.rec.opacity(0.25) : nil)
        .animation(.easeOut(duration: 0.2), value: cam.videoRecording)
    }

    /// Motiv und Zustand oben im Sucher
    private var subjectPill: some View {
        let ready = cam.aligned
        let state: String = {
            if cam.guide == .scanning { return "Sucht" }
            if ready { return "Bereit" }
            if cam.guide == .guiding { return "Ausrichten" }
            return Fmt.score(cam.liveScore)
        }()
        return HStack(spacing: 8) {
            Image(systemName: Photographer.named(settings.photographer).icon)
                .font(.system(size: 13))
                .foregroundStyle(Palette.acc)
            Text(cam.subject ?? (cam.mode == .auto ? Photographer.named(settings.photographer).title : cam.mode.rawValue))
                .lineLimit(1)
            if state != "–" {
                Rectangle().fill(Palette.ink.opacity(0.3)).frame(width: 1, height: 14)
                Text(state)
                    .monospacedDigit()
                    .foregroundStyle(ready ? Palette.acc : Palette.sec)
                    .contentTransition(.numericText())
            }
        }
        .font(.system(size: 14, weight: .medium))
        .foregroundStyle(Palette.ink)
        .padding(.horizontal, 14)
        .frame(height: 32)
        .background(Color.black.opacity(0.55), in: Capsule())
        .animation(.easeOut(duration: 0.2), value: state)
        .animation(.easeOut(duration: 0.2), value: cam.subject)
    }

    private func noteText(_ t: String) -> some View {
        Text(t)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(Palette.ink)
            .multilineTextAlignment(.center)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .frame(maxWidth: 300)
            .allowsHitTesting(false)
    }

    /// Text der aktuellen Anweisung, für die gedrehte Anzeige
    private var coachText: String {
        switch coach {
        case .text(let t), .scan(let t), .lens(_, let t), .zoom(let t), .exposure(let t), .done(let t): return t
        }
    }

    /// Anweisung unter dem Sucher, tippbar wenn sie etwas auslöst
    private var hintLine: some View {
        let c = coach
        let label: String
        var tappable = true
        var done = false
        switch c {
        case .text(let t): label = t; tappable = false
        case .scan(let t): label = t
        case .lens(_, let t): label = t
        case .zoom(let t): label = t
        case .exposure(let t): label = t
        case .done(let t): label = t; tappable = false; done = cam.aligned
        }
        return Button {
            switch c {
            case .lens(let l, _): cam.selectLens(l)
            case .zoom: cam.applySettings()
            case .exposure: cam.applyAdvice()
            case .scan: cam.scan()
            default: break
            }
        } label: {
            HStack(spacing: 8) {
                if cam.mode.guided && !cam.mode.isVideo && cam.guide == .idle && cam.userFrame == nil {
                    Image(systemName: "viewfinder")
                        .font(.system(size: 15))
                        .foregroundStyle(Palette.mut)
                }
                Text(label)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(done ? Palette.acc : tappable ? Palette.ink : Palette.sec)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .disabled(!tappable)
        .animation(.easeOut(duration: 0.2), value: label)
    }

    /// Schnellzugriff wenn die Werkzeuge zu sind: Timer, Rollen, eigener Rahmen
    private var iconRow: some View {
        HStack(spacing: 8) {
            if cam.mode != .disposable && cam.mode != .text && !cam.videoRecording {
                rowIcon("camera.filters", label: cam.grade.isNone ? nil : cam.grade.title, on: !cam.grade.isNone) { showFilters = true }
                    .accessibilityLabel("Filter")
            }
            if !cam.mode.isVideo && cam.mode != .booth && cam.mode != .text {
                rowIcon(cam.timer > 0 ? "timer" : "timer", label: cam.timer > 0 ? "\(cam.timer) s" : nil, on: cam.timer > 0) {
                    cam.timer = cam.timer == 0 ? 3 : cam.timer == 3 ? 10 : 0
                }
                .accessibilityLabel("Selbstauslöser")
            }
            if !cam.mode.isVideo {
                rowIcon("figure.stand", label: cam.mode == .pose ? cam.pose?.name : nil, on: cam.mode == .pose) { showPoses = true }
                    .accessibilityLabel("Rollen")
            }
            if cam.mode.isVideo || [.macro, .food, .pet, .longExposure, .double, .clone, .text].contains(cam.mode) {
                ForEach(tools.prefix(3)) { t in
                    rowIcon(t.icon, label: t.value, on: t.active) { showTools = true; openTool = t.id }
                }
            }
        }
        .frame(height: 48)
    }

    private func rowIcon(_ symbol: String, label: String? = nil, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 17)).turned(cam.held)
                if let label {
                    Text(label)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                        .frame(maxWidth: 120)
                }
            }
            .foregroundStyle(on ? Palette.acc : Palette.sec)
            .padding(.horizontal, label == nil ? 0 : 14)
            .frame(minWidth: 44, minHeight: 44)
            .background(Palette.s1, in: Capsule())
        }
        .buttonStyle(PressStyle())
    }

    /// Weiße Sprechblase über dem Auslöser
    private var calloutText: String? {
        if cam.mode.isVideo || cam.countdown != nil || cam.recording != nil || showTools || showControls { return nil }
        if cam.aligned && !settings.autoCapture { return "Jetzt auslösen" }
        return nil
    }

    // MARK: Werkzeuge je Modus

    private var tools: [Tool] {
        var t: [Tool] = []
        let m = cam.mode
        let rec = cam.videoRecording
        if m.isVideo {
            if m == .video && !rec {
                t.append(Tool(id: "Qualität", icon: "film", value: cam.activeQuality.label, kind: .choice(
                    VideoQuality.all.map(\.label), cam.activeQuality.label, { l in
                        if let q = VideoQuality.all.first(where: { $0.label == l }) {
                            settings.videoQuality = q.id
                            cam.switchCaptureMode(.video)
                        }
                    })))
            }
            if m == .timelapse && !rec {
                let speeds = ["15×", "30×", "60×", "120×"]
                t.append(Tool(id: "Tempo", icon: "speedometer", value: "\(settings.timelapseEvery)×", kind: .choice(
                    speeds, "\(settings.timelapseEvery)×", { s in settings.timelapseEvery = Int(s.dropLast()) ?? 15 })))
            }
            if m == .video || m == .slowmo {
                t.append(Tool(id: "Mitziehen", icon: "person.crop.rectangle", value: settings.videoFollow ? "An" : "Aus",
                              active: settings.videoFollow, kind: .toggle({ cam.setFollow(!settings.videoFollow) })))
            }
            if m == .video && !rec {
                t.append(Tool(id: "Szene", icon: "film.stack", value: cam.scenePlan == nil ? "Aus" : "Läuft", active: cam.scenePlan != nil, kind: .choice(
                    SceneLibrary.genres + ["Eigene Idee"], cam.scenePlan?.genre ?? "", { g in
                        openTool = nil
                        if g == "Eigene Idee" { ideaPrompt = true } else { cam.startScene(SceneLibrary.plan(g)) }
                    })))
                t.append(Tool(id: "Ramp", icon: "gauge.with.dots.needle.33percent", value: settings.speedRamp ? "An" : "Aus",
                              active: settings.speedRamp, kind: .toggle({ cam.setSpeedRamp(!settings.speedRamp) })))
                t.append(Tool(id: "Dolly", icon: "arrow.up.left.and.arrow.down.right", value: cam.dollyOn ? "An" : "Aus",
                              active: cam.dollyOn, kind: .toggle({ cam.setDolly(!cam.dollyOn) })))
                t.append(Tool(id: "Ton", icon: settings.videoAudio ? "mic" : "mic.slash", value: settings.videoAudio ? "An" : "Aus",
                              active: settings.videoAudio, kind: .toggle({
                                  settings.videoAudio.toggle()
                                  cam.switchCaptureMode(.video)
                              })))
                t.append(Tool(id: "Stabi", icon: "hand.raised", value: settings.videoStab ? "An" : "Aus",
                              active: settings.videoStab, kind: .toggle({
                                  settings.videoStab.toggle()
                                  cam.switchCaptureMode(.video)
                              })))
            }
        } else {
            switch m {
            case .auto:
                t.append(Tool(id: "Scannen", icon: "viewfinder", active: cam.guide == .scanning, kind: .action({ cam.scan() })))
            case .macro:
                t.append(Tool(id: "Fokusreihe", icon: "square.stack.3d.down.right", value: cam.stackFocus ? "An" : "Aus",
                              active: cam.stackFocus, kind: .toggle({ cam.stackFocus.toggle() })))
                t.append(Tool(id: "Peaking", icon: "scope", value: settings.peaking ? "An" : "Aus",
                              active: settings.peaking, kind: .toggle({ settings.peaking.toggle() })))
            case .food:
                t.append(Tool(id: "Winkel", icon: "angle", value: "\(Int(cam.foodTarget))°", kind: .choice(
                    ["90°", "45°"], "\(Int(cam.foodTarget))°", { s in cam.foodTarget = s == "90°" ? 90 : 45 })))
            case .pet:
                t.append(Tool(id: "Lockruf", icon: "speaker.wave.2", kind: .choice(
                    SoundKit.Call.allCases.map(\.rawValue), "", { s in
                        if let c = SoundKit.Call(rawValue: s) { cam.petSound(c) }
                    })))
                t.append(Tool(id: "Serie", icon: "square.stack", value: settings.burst ? "An" : "Aus",
                              active: settings.burst, kind: .toggle({ settings.burst.toggle() })))
            case .longExposure:
                t.append(Tool(id: "Art", icon: "sparkles.rectangle.stack", value: cam.trailsMax ? "Spuren" : "Wasser", kind: .choice(
                    ["Lichtspuren", "Seidiges Wasser"], cam.trailsMax ? "Lichtspuren" : "Seidiges Wasser", { s in cam.trailsMax = s == "Lichtspuren" })))
                t.append(Tool(id: "Dauer", icon: "clock", value: "\(Int(cam.exposureSeconds)) s", kind: .choice(
                    ["2 s", "4 s", "8 s", "15 s"], "\(Int(cam.exposureSeconds)) s", { s in cam.exposureSeconds = Double(s.dropLast(2)) ?? 4 })))
            case .double:
                t.append(Tool(id: "Mischen", icon: "square.on.square", value: cam.blend.rawValue, kind: .choice(
                    BlendMode.allCases.map(\.rawValue), cam.blend.rawValue, { s in if let b = BlendMode(rawValue: s) { cam.blend = b } })))
                if cam.doubleFirst != nil {
                    t.append(Tool(id: "Neu", icon: "arrow.counterclockwise", kind: .action({ cam.setMode(.auto); cam.setMode(.double) })))
                }
            case .clone:
                if cam.cloneCount >= 2 {
                    t.append(Tool(id: "Fertig", icon: "checkmark", active: true, kind: .action({ cam.finishClone() })))
                }
                if cam.cloneCount > 0 {
                    t.append(Tool(id: "Neu", icon: "arrow.counterclockwise", kind: .action({ cam.cancelClone() })))
                }
            case .text:
                t.append(Tool(id: "Scanner", icon: "text.viewfinder", active: true, kind: .action({ showScanner = true })))
            default:
                break
            }
            if m != .booth && m != .disposable && m != .text {
                t.append(Tool(id: "Format", icon: "aspectratio", value: cam.aspect.rawValue, kind: .choice(
                    AspectRatio.allCases.map(\.rawValue), cam.aspect.rawValue, { s in if let a = AspectRatio(rawValue: s) { cam.setAspect(a) } })))
            }
            if m != .booth && m != .text {
                t.append(Tool(id: "Timer", icon: "timer", value: cam.timer > 0 ? "\(cam.timer) s" : "Aus", active: cam.timer > 0, kind: .choice(
                    ["Aus", "3 s", "10 s"], cam.timer > 0 ? "\(cam.timer) s" : "Aus", { s in cam.timer = Int(s.dropLast(2)) ?? 0 })))
            }
            if cam.rawSupported && [.auto, .pose, .macro, .night].contains(m) {
                t.append(Tool(id: "RAW", icon: "r.square", value: cam.raw ? "An" : "Aus", active: cam.raw, kind: .toggle({ cam.toggleRAW() })))
            }
        }
        if m != .disposable && m != .text {
            t.append(Tool(id: "Filter", icon: "camera.filters", value: cam.grade.title, active: !cam.grade.isNone,
                          kind: .action({ showTools = false; showFilters = true })))
            t.append(Tool(id: "Belichtung", icon: "plusminus.circle", value: Fmt.signed(Double(cam.bias)), active: abs(cam.bias) > 0.05,
                          kind: .slider(-2...2, Double(cam.bias), { Fmt.signed($0) }, { cam.setBias(Float(($0 * 10).rounded() / 10)) })))
            t.append(Tool(id: "Profi", icon: "slider.horizontal.3", active: cam.manual, kind: .action({ showControls = true })))
        }
        t.append(Tool(id: "Einstellungen", icon: "gearshape", kind: .action({ showTools = false; showSettings = true })))
        return t
    }

    private func fNumber(_ blur: Double) -> String {
        let f = 8 - blur * 6.6
        return "f/" + Fmt.one(f)
    }

    private var divider: some View {
        Rectangle().fill(Palette.line).frame(width: 1, height: 16)
    }

    private var gridIndex: Int {
        ["Aus", "Drittel", "Goldener Schnitt", "Diagonalen", "Kreuz", "Quadrat"].firstIndex(of: settings.grid) ?? 0
    }

    private var peakingOn: Bool {
        settings.peaking && (cam.mode == .macro || (showControls && param == .focus) || cam.manual)
    }

    private var peakColor: CIColor {
        switch settings.peakingColor {
        case "Rot": return CIColor(red: 1, green: 0.2, blue: 0.2)
        case "Blau": return CIColor(red: 0.2, green: 0.6, blue: 1)
        case "Weiß": return CIColor(red: 1, green: 1, blue: 1)
        default: return CIColor(red: 1, green: 0.84, blue: 0.04)
        }
    }

    /// Helligkeit, Stimme und Ort nur solange die Kamera offen ist
    private func applyAmbient(_ on: Bool) {
        if on && settings.brightnessBoost {
            if savedBrightness == nil { savedBrightness = UIScreen.main.brightness }
            UIScreen.main.brightness = 1
        } else if let b = savedBrightness {
            UIScreen.main.brightness = b
            savedBrightness = nil
        }
        if on && settings.voice {
            voice.onTrigger = { cam.trigger() }
            voice.start()
        } else {
            voice.stop()
        }
        if on && settings.gps { LocationService.shared.start() } else { LocationService.shared.stop() }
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
                MetalViewfinder(renderer: r, plan: cam.plan, showLevel: cam.upright && settings.showLevel && hud && cam.guide != .guiding && cam.guide != .reached && cam.guide != .scanning,
                                grade: cam.grade, scanning: cam.guide == .scanning, aligned: cam.aligned,
                                grid: gridIndex, peaking: peakingOn, peakColor: peakColor,
                                zebra: settings.zebra, zebraLevel: settings.zebraLevel, falseColor: settings.falseColor,
                                fps: settings.dimUI ? 30 : 60)
            } else {
                Color.black
            }

            if devMode {
                DevScanOverlay()
                    .frame(width: size.width, height: size.height)
                DevHUD(score: cam.liveScore, subject: cam.subject)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.top, 44)
                    .padding(.leading, 6)
            }

            // Quer gehalten: Hinweis dort, wo beim Fotografieren oben ist, und lesbar gedreht
            if cam.held != 0 && hud && !cam.denied {
                noteText(cam.note ?? coachText)
                    .fixedSize()
                    .rotationEffect(.degrees(Double(-cam.held) * 90))
                    .position(x: cam.held < 0 ? size.width - 36 : 36, y: size.height / 2)
                    .allowsHitTesting(false)
            }

            if let first = cam.doubleFirst {
                Image(uiImage: first)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .clipped()
                    .opacity(0.4)
                    .blendMode(.screen)
                    .allowsHitTesting(false)
            }

            if cam.mode == .pet {
                ForEach(Array(cam.petEyes.enumerated()), id: \.offset) { _, e in
                    Circle()
                        .stroke(Palette.acc, lineWidth: 1.5)
                        .frame(width: 18, height: 18)
                        .position(x: e.x * size.width, y: e.y * size.height)
                }
                .allowsHitTesting(false)
                if cam.petEyes.isEmpty, let b = cam.petBox {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Palette.ink.opacity(0.6), lineWidth: 1)
                        .frame(width: b.width * size.width, height: b.height * size.height)
                        .position(x: b.midX * size.width, y: b.midY * size.height)
                        .allowsHitTesting(false)
                }
            }

            if cam.mode == .food {
                FoodAngle(angle: cam.downAngle, target: cam.foodTarget)
                    .allowsHitTesting(false)
            }

            if cam.mode == .text {
                Button { showScanner = true } label: {
                    VStack(spacing: 8) {
                        Image(systemName: "text.viewfinder").font(.system(size: 28, weight: .regular))
                        Text("Text, QR und Codes scannen")
                            .font(.system(size: 15, weight: .medium))
                    }
                    .foregroundStyle(Palette.ink)
                    .padding(20)
                }
                .buttonStyle(PressStyle())
                .glass(RoundedRectangle(cornerRadius: 20, style: .continuous))
            }

            if cam.mode == .pose, let p = cam.pose {
                PoseGhost(pose: p, fitted: cam.ghost, hints: cam.hints, ok: cam.poseResult?.ok ?? [])
                    .animation(.easeOut(duration: 0.15), value: cam.ghost)
            }

            if let c = cam.countdown {
                Text("\(c)")
                    .font(.system(size: 96, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Palette.ink)
                    .contentTransition(.numericText(countsDown: true))
                    .animation(.easeOut(duration: 0.2), value: c)
                    .allowsHitTesting(false)
            }

            if let r = drawRect {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Palette.acc, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                    .frame(width: r.width * size.width, height: r.height * size.height)
                    .position(x: r.midX * size.width, y: r.midY * size.height)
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

            VStack(spacing: 8) {
                if let plan = cam.scenePlan, plan.shots.indices.contains(cam.sceneIndex) {
                    SceneCard(plan: plan, index: cam.sceneIndex, hint: cam.sceneHint,
                              progress: cam.videoRecording ? min(1, cam.videoTime / plan.shots[cam.sceneIndex].seconds) : nil,
                              skip: { cam.skipShot() }, cancel: { cam.cancelScene() })
                } else if !cam.mode.isVideo && cam.mode.guided && cam.held == 0 {
                    Menu {
                        Picker("KI-Fotograf", selection: $settings.photographer) {
                            ForEach(Photographer.all) { p in
                                Label { Text(p.title); Text(p.detail) } icon: { Image(systemName: p.icon) }.tag(p.id)
                            }
                        }
                    } label: { subjectPill }
                    .accessibilityLabel("KI-Fotograf wählen")
                }
                if let n = cam.note, cam.held == 0, cam.countdown == nil {
                    noteText(n)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                if let t = cam.toast {
                    Text(t)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Palette.ink)
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .glass(Capsule())
                        .transition(.opacity)
                }
                if let o = cam.songOffer, cam.held == 0, cam.countdown == nil, let song = o.songs.chosen {
                    Button { cam.songOffer = nil; cam.storyItem = o } label: {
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
                        .glass(Capsule())
                    }
                    .buttonStyle(PressStyle())
                    .fixedSize()
                    .accessibilityLabel("Story mit \(song.title) von \(song.artist)")
                    .transition(.opacity)
                }
                if cam.aeLocked {
                    Text("AE/AF-Sperre")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Palette.onAcc)
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background(Palette.acc, in: Capsule())
                }
                if let s = cam.suggested, cam.mode == .auto {
                    Button { cam.setMode(s) } label: {
                        Text(s.rawValue + "-Modus?")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Palette.acc)
                            .padding(.horizontal, 12)
                            .frame(height: 28)
                    }
                    .buttonStyle(PressStyle())
                    .glass(Capsule())
                }
                Spacer()
                if cam.mode.isVideo, cam.videoRecording, settings.videoTips, let tip = cam.videoTip, settings.videoHUD != "Minimal" {
                    Text(tip)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Palette.ink)
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .glass(Capsule())
                        .transition(.opacity)
                }
                if cam.mode.isVideo, cam.videoRecording, settings.videoHUD == "Profi" {
                    HStack(spacing: 12) {
                        Text("ISO \(Int(cam.iso))")
                        Text(Fmt.shutter(cam.shutter))
                        RGBHistogram(channels: cam.rgbHist).frame(width: 72, height: 24)
                    }
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Palette.sec)
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .glass(Capsule())
                }
                if cam.mode.guided && !cam.mode.isVideo && !showFilters {
                    HStack(spacing: 8) {
                        if cam.guide == .guiding && cam.variantCount > 1 {
                            finderButton("rectangle.2.swap", cam.held == 0 ? "Variante \(cam.variantIndex + 1) von \(cam.variantCount)" : "") { cam.nextVariant() }
                        }
                        if cam.guide == .reached {
                            finderButton("plus.magnifyingglass", cam.held == 0 ? "Näher ran" : "") { cam.scan() }
                        }
                    }
                }
                if showFilters && !cam.grade.isNone {
                    AmountSlider(amount: Binding(get: { cam.grade.amount }, set: { cam.grade.amount = $0 }))
                } else {
                HStack(spacing: 8) {
                    lensRow
                    if !cam.videoRecording {
                        Button { cam.switchCamera() } label: {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(Palette.ink)
                                .frame(width: 40, height: 40)
                                .background(Color.black.opacity(0.35), in: Circle())
                        }
                        .buttonStyle(PressStyle())
                        .accessibilityLabel("Kamera wechseln")
                    }
                }
                .opacity(cam.videoRecording && settings.videoHUD == "Minimal" ? 0 : 1)
                }
            }
            .padding(12)
            .opacity(cam.denied || !hud ? 0 : 1)
            .animation(.easeOut(duration: 0.2), value: cam.toast)
            .animation(.easeOut(duration: 0.2), value: cam.songOffer?.id)
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { withAnimation(.easeOut(duration: 0.2)) { hud.toggle() } }
        .onLongPressGesture(minimumDuration: 0.5) {
            cam.toggleAELock()
        }
        .simultaneousGesture(DragGesture(minimumDistance: 16).onChanged { v in
            guard cam.mode.guided, !cam.mode.isVideo, cam.mode != .pose else { return }
            let a = CGPoint(x: v.startLocation.x / size.width, y: v.startLocation.y / size.height)
            let b = CGPoint(x: v.location.x / size.width, y: v.location.y / size.height)
            drawRect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
                .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        }.onEnded { _ in
            if let r = drawRect, r.width > 0.12, r.height > 0.12 { cam.setFrame(r) }
            drawRect = nil
        })
        .gesture(SpatialTapGesture().onEnded { v in
            if menu != nil { menu = nil; return }
            let p = CGPoint(x: v.location.x / size.width, y: v.location.y / size.height)
            cam.focusTap(at: p)
            cam.markSubject(at: p)
            if settings.tapShutter, !cam.mode.isVideo, cam.countdown == nil {
                // kurz warten, bis Fokus und Belichtung auf dem Punkt sitzen
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { cam.trigger() }
            }
            withAnimation(.easeOut(duration: 0.15)) { focusPoint = p }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                withAnimation(.easeOut(duration: 0.3)) { if focusPoint == p { focusPoint = nil } }
            }
        })
    }

    // MARK: Eine Anweisung nach fester Rangfolge

    private enum Coach {
        case text(String)
        case scan(String)
        case lens(CGFloat, String)
        case zoom(String)
        case exposure(String)
        case done(String)
    }

    private var coach: Coach {
        if cam.denied { return .text("Kein Zugriff auf die Kamera") }
        if let c = cam.countdown { return .text(cam.boothLeft > 0 ? "Bild \(5 - cam.boothLeft) von 4  ·  \(c)" : "Auslösen in \(c)") }
        if let r = cam.recording { return .text(cam.trailsMax ? "Lichtspuren sammeln  \(Int(r * 100)) %" : "Belichtet  \(Int(r * 100)) %") }
        if cam.faceDark && (cam.mode == .auto || cam.mode == .pose) { return .text("Gesicht im Schatten. Zum Licht drehen") }
        switch cam.mode {
        case .macro:
            return .text(cam.stackFocus ? "Nah ran. Löst eine Fokusreihe aus" : "Nah ran, Fokus antippen")
        case .food:
            let d = cam.foodTarget - cam.downAngle
            if abs(d) < 3 { return .done(cam.foodTarget == 90 ? "Draufsicht sitzt" : "45 Grad sitzt") }
            return .text("\(Int(cam.downAngle.rounded()))°  ·  " + (d > 0 ? "weiter nach unten kippen" : "weniger kippen"))
        case .pet:
            if cam.petEyes.isEmpty { return .text(cam.petBox == nil ? "Kein Tier im Bild" : "Augen suchen…") }
            return .done("Augen im Fokus")
        case .night:
            return cam.tripod ? .done("Stativ erkannt. Lange Belichtung") : .text("Abstützen für schärfere Nachtbilder")
        case .longExposure:
            return cam.tripod ? .done("Stativ erkannt") : .text(cam.trailsMax ? "Lichter bewegen sich, Kamera nicht" : "Ruhig halten, Bewegung wird weich")
        case .booth:
            return .text("4 Bilder, 3 Sekunden Abstand")
        case .double:
            return .text(cam.doubleFirst == nil ? "Erstes Motiv" : "Zweites Motiv  ·  " + cam.blend.rawValue)
        case .disposable:
            let left = max(0, 27 - settings.disposableUsed)
            return .text(left > 0 ? "\(left) Bilder übrig. Kein Zurück" : "Film voll. Morgen ab 8 Uhr")
        case .text:
            return .text("Text, Links und Codes erkennen")
        case .clone:
            return .text(cam.cloneCount == 0 ? "Du an Position 1" : "Kopie \(cam.cloneCount + 1): neue Position")
        default:
            break
        }
        if cam.mode == .pose {
            if settings.showLevel && cam.tilted { return .text("Handy gerade halten") }
            guard let r = cam.poseResult else { return .text("Stell dich ganz ins Bild") }
            if r.score < 0.8 { return .text("Rolle nachstellen  \(Int(r.score * 100)) %") }
            if settings.autoCapture { return .done("Halten, löst gleich aus") }
            return .done("Sitzt. Auslösen")
        }
        switch cam.guide {
        case .scanning: return .text("Suche den besten Shot")
        case .weak: return .scan("Nichts zu larpen. Anderer Winkel?")
        case .lost: return .scan("Rahmen weg, neu scannen")
        case .idle: return settings.autoScan ? .text("Kurz stillhalten") : .scan("Tippen zum Scannen")
        default: break
        }
        if settings.showLevel && cam.tilted { return .text("Handy gerade halten") }
        if !cam.front && cam.pitchCue != 0 {
            return .text(cam.pitchCue > 0 ? "Weniger nach oben kippen" : "Weniger nach unten kippen")
        }
        if cam.guide == .guiding, let p = cam.plan {
            // Richtungen so, wie das iPhone gerade gehalten wird
            let up = Held.toUpright(p.crop, cam.held)
            let dx = up.midX - 0.5, dy = up.midY - 0.5
            var dir: [String] = []
            if dx > 0.035 { dir.append("rechts") } else if dx < -0.035 { dir.append("links") }
            if dy > 0.035 { dir.append("tiefer") } else if dy < -0.035 { dir.append("höher") }
            if !dir.isEmpty { return .text(cam.scanHint ?? "Zum Rahmen: " + dir.joined(separator: " und ")) }
            if p.zoom > 1.08 {
                if settings.autoZoom { return .text("Zoomt rein") }
                let target = cam.zoom * p.zoom
                if let l = cam.lens(near: target) { return .lens(l, "Auf " + Fmt.zoom(l) + " wechseln") }
                return .zoom("Auf " + Fmt.zoom(target) + " zoomen")
            }
        }
        if let ev = cam.advice.evLabel, abs(cam.advice.ev) >= 0.5, Date() > cam.adviceMutedUntil {
            return .exposure((cam.advice.reason.map { $0 + "  " } ?? "") + ev)
        }
        if settings.autoCapture && cam.aligned { return .done("Stillhalten, löst gleich aus") }
        return .done(cam.aligned ? "Main-Character-Shot. Auslösen" : "Fast")
    }

    private var coachPill: some View {
        let c = coach
        let label: String
        var tappable = true
        var done = false
        switch c {
        case .text(let s): label = s; tappable = false
        case .scan(let s): label = s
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
            case .scan: cam.scan()
            default: break
            }
        } label: {
            HStack(spacing: 6) {
                Text(label)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if tappable {
                    Image(systemName: "hand.tap")
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.sec)
                }
            }
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(done ? Palette.onAcc : Palette.ink)
            .padding(.horizontal, 16)
            .frame(height: 36)
            .frame(maxWidth: 320)
        }
        .buttonStyle(PressStyle())
        .disabled(!tappable)
        .glass(Capsule(), tint: done ? Palette.acc : nil)
        .animation(.easeOut(duration: 0.2), value: label)
    }

    private func finderButton(_ symbol: String, _ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 13, weight: .medium)).turned(cam.held)
                if !title.isEmpty { Text(title).font(.system(size: 13, weight: .semibold)).monospacedDigit() }
            }
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 14)
            .frame(height: 36)
            .background(Color.black.opacity(0.5), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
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
                        .turned(cam.held)
                        .frame(width: on ? 40 : 32, height: on ? 40 : 32)
                        .background(Color.black.opacity(on ? 0.5 : 0.35), in: Circle())
                }
                .buttonStyle(PressStyle())
            }
        }
        .padding(4)
        .background(Color.black.opacity(0.35), in: Capsule())
        .animation(.easeOut(duration: 0.15), value: cam.zoom)
    }

    // MARK: Einstellungen

    private var controlsPanel: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Group {
                    if settings.rgbHistogram && !cam.rgbHist.isEmpty {
                        RGBHistogram(channels: cam.rgbHist)
                    } else {
                        Histogram(bins: cam.advice.hist)
                    }
                }
                .frame(width: 120, height: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text("ISO \(Int(cam.iso.rounded()))  ·  \(Fmt.shutter(cam.shutter))")
                    Text(cam.manual ? "Manuell" : "Automatik" + (cam.bias != 0 ? "  " + Fmt.signed(Double(cam.bias)) + " EV" : ""))
                        .foregroundStyle(Palette.mut)
                }
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(Palette.sec)
                Spacer()
            }
            .padding(.horizontal, 20)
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
        HStack(spacing: 12) {
            Button { showControls = false; showFilters = true } label: {
                HStack(spacing: 6) {
                    Image(systemName: "camera.filters").font(.system(size: 13))
                    Text(cam.grade.title).lineLimit(1)
                }
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(cam.grade.isNone ? Palette.ink : Palette.acc)
                .padding(.horizontal, 14)
                .frame(height: 36)
            }
            .glass(Capsule())
            if !cam.grade.isNone {
                Slider(value: Binding(get: { cam.grade.amount }, set: { cam.grade.amount = $0 }), in: 0...1).tint(Palette.acc)
            }
        }
        .padding(.horizontal, 24)
    }

    /// Vorschläge zeigen, solange die Führung zu ihnen gehört
    private var picksVisible: Bool {
        !cam.picks.isEmpty && cam.mode.guided && !cam.mode.isVideo && (cam.guide == .guiding || cam.guide == .reached || cam.guide == .idle)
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
            case .wb:
                Slider(value: Binding(get: { cam.wbKelvin }, set: { cam.setWhiteBalance(kelvin: ($0 / 50).rounded() * 50) }), in: 2500...9000)
                Button { cam.grayCard() } label: {
                    Image(systemName: "square.fill").foregroundStyle(Color.gray)
                }
                .accessibilityLabel("Graukarte")
                Button { cam.wbManual ? cam.autoWhiteBalance() : cam.setWhiteBalance() } label: {
                    Text(cam.wbManual ? "\(Int(cam.wbKelvin)) K" : "AWB")
                        .font(.system(size: 15, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(cam.wbManual ? Palette.acc : Palette.ink)
                        .frame(width: 72, alignment: .trailing)
                }
            case .bracket:
                ForEach([0, 3, 5, 7], id: \.self) { n in
                    Button { cam.bracket = n } label: {
                        Text(n == 0 ? "Aus" : "\(n) Bilder")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(cam.bracket == n ? Palette.onAcc : Palette.ink)
                            .padding(.horizontal, 12)
                            .frame(height: 32)
                    }
                    .glass(Capsule(), tint: cam.bracket == n ? Palette.acc : nil)
                }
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
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach((cam.sceneRoles.isEmpty ? [] : ["Hier passend"]) + PoseLibrary.roles, id: \.self) { c in
                        Button { poseCategory = c } label: {
                            Text(c)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(poseCategory == c ? Palette.acc : Palette.sec)
                                .padding(.horizontal, 12)
                                .frame(height: 28)
                        }
                        .glass(Capsule())
                    }
                }
                .padding(.horizontal, 16)
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 8) {
                        ForEach(PoseLibrary.all.filter { poseCategory == "Hier passend" ? cam.sceneRoles.contains($0.role) : $0.role == poseCategory }) { p in
                            let on = cam.pose?.id == p.id
                            Button { cam.setPose(p) } label: {
                                PoseThumb(pose: p, color: on ? Palette.acc : Palette.sec)
                                    .frame(width: 52, height: 68)
                                    .background(on ? Palette.s2 : Palette.s1, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(PressStyle())
                            .id(p.id)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .frame(height: 68)
                .onAppear { if let id = cam.pose?.id { proxy.scrollTo(id) } }
            }
            Text(cam.pose?.name ?? "")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Palette.mut)
                .lineLimit(1)
        }
    }

    // MARK: Modi und Auslöser

    private var modeSwitcher: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(CameraModel.Mode.allCases) { m in
                        Button {
                            cam.setMode(m)
                        } label: {
                            Text(m.rawValue)
                                .font(.system(size: 14, weight: cam.mode == m ? .semibold : .medium))
                                .foregroundStyle(cam.mode == m ? Palette.acc : Palette.sec)
                                .padding(.horizontal, 12)
                                .frame(height: 36)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PressStyle())
                        .id(m.id)
                    }
                }
                .scrollTargetLayout()
            }
            .safeAreaPadding(.horizontal, 160)
            .onAppear { proxy.scrollTo(cam.mode.id, anchor: .center) }
            .onChange(of: cam.mode) { _, m in withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(m.id, anchor: .center) } }
        }
        .frame(height: 36)
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.12),
                                     .init(color: .black, location: 0.88), .init(color: .clear, location: 1)],
                             startPoint: .leading, endPoint: .trailing))
    }

    private var bottomRow: some View {
        HStack {
            Button {
                if let c = cam.lastClip, library.items.first?.id == c.id { cam.lastClipOpen = c } else { showLibrary = true }
            } label: {
                Group {
                    if let first = library.items.first(where: { !$0.developing }), let img = library.thumbs[first.id] {
                        Image(uiImage: img).resizable().scaledToFill()
                    } else {
                        Palette.s1
                    }
                }
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Palette.line, lineWidth: 1))
                .turned(cam.held)
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Bibliothek")
            .frame(maxWidth: .infinity, alignment: .leading)

            Button { cam.trigger() } label: {
                ZStack {
                    Circle().stroke(cam.aligned ? Palette.acc : Palette.ink, lineWidth: 4)
                    if let r = cam.recording {
                        Circle()
                            .trim(from: 0, to: r)
                            .stroke(Palette.acc, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .padding(-8)
                    }
                    if cam.autoShot > 0 {
                        Circle()
                            .trim(from: 0, to: cam.autoShot)
                            .stroke(Palette.ink, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .padding(-8)
                    }
                    if cam.mode.isVideo {
                        // Aufnahme: roter Punkt wird zum Quadrat
                        RoundedRectangle(cornerRadius: cam.videoRecording ? 6 : 31, style: .continuous)
                            .fill(Palette.rec)
                            .padding(cam.videoRecording ? 24 : 8)
                    } else if cam.recording != nil {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Palette.acc)
                            .padding(24)
                    } else {
                        Circle()
                            .fill(cam.aligned || cam.mode == .disposable ? Palette.acc : Palette.ink)
                            .padding(cam.busyCapture ? 14 : 8)
                    }
                }
                .frame(width: 78, height: 78)
                .animation(.easeOut(duration: 0.2), value: cam.aligned)
                .animation(.easeOut(duration: 0.12), value: cam.busyCapture)
                .animation(.easeOut(duration: 0.2), value: cam.videoRecording)
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel(cam.mode.isVideo ? (cam.videoRecording ? "Aufnahme stoppen" : "Aufnahme starten") : "Auslösen")

            Group {
                if cam.videoRecording && settings.speedRamp && cam.mode == .video {
                    Text("Slow")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(cam.rampSlow ? Palette.onAcc : Palette.ink)
                        .frame(width: 64, height: 64)
                        .glass(Circle(), tint: cam.rampSlow ? Palette.acc : nil)
                        .gesture(DragGesture(minimumDistance: 0)
                            .onChanged { _ in cam.setRampSlow(true) }
                            .onEnded { _ in cam.setRampSlow(false) })
                        .accessibilityLabel("Gedrückt halten für Zeitlupe")
                } else if cam.userFrame != nil {
                    roundAction("xmark", tint: Palette.s2, fg: Palette.ink) { cam.clearFrame() }
                        .accessibilityLabel("Eigenen Rahmen entfernen")
                } else if (cam.mode.guided || cam.mode == .macro) && !cam.videoRecording {
                    roundAction(cam.guide == .guiding || cam.guide == .weak || cam.guide == .lost ? "arrow.clockwise" : "viewfinder",
                                tint: Palette.acc.opacity(cam.guide == .scanning ? 0.5 : 0.22), fg: Palette.acc) { cam.scan() }
                        .accessibilityLabel("Szene scannen")
                } else if cam.mode == .pose {
                    roundAction("figure.stand", tint: Palette.s2, fg: Palette.ink) { showPoses = true }
                        .accessibilityLabel("Rollen")
                } else {
                    Color.clear.frame(width: 52, height: 52)
                }
            }
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func roundAction(_ symbol: String, tint: Color, fg: Color, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(fg)
                .turned(cam.held)
                .frame(width: 52, height: 52)
                .background(tint, in: Circle())
        }
        .buttonStyle(PressStyle())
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

