import SwiftUI
import AVFoundation

/// Gemalte Beispielszene für Einstieg und Mockups: Himmel, Meer, Sonne, Horizont
struct SceneArt: View {
    enum Kind { case day, dusk, night }
    var kind: Kind = .day

    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            let sky: [Color]
            let sea: [Color]
            switch kind {
            case .day:
                sky = [Color(red: 0.42, green: 0.62, blue: 0.80), Color(red: 0.86, green: 0.88, blue: 0.86)]
                sea = [Color(red: 0.16, green: 0.30, blue: 0.45), Color(red: 0.08, green: 0.16, blue: 0.27)]
            case .dusk:
                sky = [Color(red: 0.36, green: 0.40, blue: 0.58), Color(red: 0.98, green: 0.72, blue: 0.48)]
                sea = [Color(red: 0.32, green: 0.30, blue: 0.40), Color(red: 0.12, green: 0.12, blue: 0.20)]
            case .night:
                sky = [Color(red: 0.05, green: 0.07, blue: 0.14), Color(red: 0.20, green: 0.22, blue: 0.34)]
                sea = [Color(red: 0.08, green: 0.09, blue: 0.14), Color(red: 0.03, green: 0.03, blue: 0.06)]
            }
            let horizon = h * 0.62
            ctx.fill(Path(CGRect(x: 0, y: 0, width: w, height: horizon)),
                     with: .linearGradient(Gradient(colors: sky), startPoint: .zero, endPoint: CGPoint(x: 0, y: horizon)))
            ctx.fill(Path(CGRect(x: 0, y: horizon, width: w, height: h - horizon)),
                     with: .linearGradient(Gradient(colors: sea), startPoint: CGPoint(x: 0, y: horizon), endPoint: CGPoint(x: 0, y: h)))
            // Sonne und Spiegelung
            let sun = CGPoint(x: w * 0.68, y: horizon - h * 0.12)
            let sunColor = kind == .night ? Color(white: 0.92) : Color(red: 1, green: 0.93, blue: 0.78)
            ctx.fill(Path(ellipseIn: CGRect(x: sun.x - h * 0.05, y: sun.y - h * 0.05, width: h * 0.1, height: h * 0.1)), with: .color(sunColor))
            for i in 0..<6 {
                let y = horizon + CGFloat(i) * h * 0.04 + h * 0.02
                let ww = w * (0.16 - CGFloat(i) * 0.02)
                ctx.fill(Path(CGRect(x: sun.x - ww / 2, y: y, width: ww, height: h * 0.008)), with: .color(sunColor.opacity(0.5)))
            }
            // Landzunge
            var land = Path()
            land.move(to: CGPoint(x: 0, y: horizon))
            land.addQuadCurve(to: CGPoint(x: w * 0.42, y: horizon), control: CGPoint(x: w * 0.18, y: horizon - h * 0.07))
            land.addLine(to: CGPoint(x: 0, y: horizon))
            ctx.fill(land, with: .color(Color.black.opacity(0.35)))
        }
    }
}

/// Telefon mit gemaltem Inhalt
private struct PhoneMock<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .frame(width: 210, height: 440)
            .clipShape(RoundedRectangle(cornerRadius: 34, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 34, style: .continuous).stroke(Color(white: 0.1), lineWidth: 8))
            .shadow(color: .black.opacity(0.18), radius: 24, y: 14)
    }
}

/// Erster Start: hell wie Fotopapier, große Serifen-Überschriften, kurze Tour, dann Einrichtung
struct OnboardingView: View {
    @ObservedObject private var s = AppSettings.shared
    @State private var step = 0       // 0 Willkommen, 1–3 Tour, 4–7 Einrichtung

    var body: some View {
        ZStack {
            (step >= 4 ? Paper.bgLight : Paper.bg).ignoresSafeArea()
            switch step {
            case 0: welcome
            case 1...3: tour(step)
            default: setup(step - 4)
            }
        }
        .animation(.easeOut(duration: 0.25), value: step)
        .preferredColorScheme(.light)
    }

    // MARK: Willkommen

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 24)
            ZStack {
                Polaroid(tilt: -6, dark: false) {
                    SceneArt(kind: .dusk).frame(width: 150, height: 180)
                }
                .offset(x: -70, y: 10)
                Polaroid(caption: "was LarpCam sieht.", style: .editorial, tilt: 3) {
                    SceneArt(kind: .day)
                        .frame(width: 190, height: 220)
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Palette.acc, lineWidth: 3).padding(28))
                }
                .offset(x: 50)
            }
            .frame(maxWidth: .infinity)
            Spacer(minLength: 24)
            Typo.kicker("LarpCam").foregroundStyle(Paper.sec)
                .padding(.bottom, 12)
            Text("Sieh den\nShot.")
                .font(Typo.display(64))
                .lineSpacing(-8)
                .foregroundStyle(Paper.ink)
                .padding(.bottom, 16)
            Text("Eine Kamera, die Ausschnitt und Rolle findet, und eine Dunkelkammer zum Entwickeln. Den Rest larpst du.")
                .font(.system(size: 19))
                .foregroundStyle(Paper.sec)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 32)
            InkButton(title: "Zeig’s mir") { step = 1 }
                .padding(.bottom, 16)
        }
        .padding(.horizontal, 28)
    }

    // MARK: Tour

    private func tour(_ i: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("\(i) / 3")
                    .font(.system(size: 17, weight: .medium))
                    .monospacedDigit()
                    .tracking(2)
                    .foregroundStyle(Paper.sec)
                Spacer()
                Button("Überspringen") { step = 4 }
                    .font(.system(size: 18))
                    .foregroundStyle(Paper.sec)
            }
            .padding(.top, 8)
            Spacer(minLength: 16)
            Group {
                switch i {
                case 1: compositionArt
                case 2: peopleArt
                default: darkroomArt
                }
            }
            .frame(maxWidth: .infinity)
            Spacer(minLength: 24)
            let copy = [
                ("Komposition", "Finde\nden Ausschnitt.", "Tipp auf den Scan, und LarpCam liest die Szene und findet das Bild. Oder tipp irgendwo hin, und LarpCam zoomt dich zu deinem eigenen Rahmen."),
                ("Menschen", "Spiel\neine Rolle.", "LarpCam schlägt eine Pose für die Szene vor. Oder such dir eine aus der Bibliothek, allein, zu zweit oder als Gruppe, und stell sie nach."),
                ("Die Dunkelkammer", "Entwickle es\nwie Film.", "Starte mit einem Film-Look und geh so tief, wie du willst: Licht, Farbe, Korn, Rahmen, KI.")
            ][i - 1]
            Typo.kicker(copy.0).foregroundStyle(Paper.sec).padding(.bottom, 12)
            Text(copy.1)
                .font(Typo.display(58))
                .lineSpacing(-8)
                .foregroundStyle(Paper.ink)
                .padding(.bottom, 16)
            Text(copy.2)
                .font(.system(size: 18))
                .foregroundStyle(Paper.sec)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 28)
            InkButton(title: "Weiter") { step = i + 1 }
            PageDots(count: 3, index: i - 1)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
        }
        .padding(.horizontal, 28)
        .gesture(DragGesture().onEnded { v in
            if v.translation.width < -60 { step = i + 1 } else if v.translation.width > 60, i > 1 { step = i - 1 }
        })
    }

    private var compositionArt: some View {
        ZStack {
            PhoneMock {
                ZStack(alignment: .bottom) {
                    SceneArt(kind: .day)
                    RoundedRectangle(cornerRadius: 10).stroke(Palette.acc, lineWidth: 2.5)
                        .frame(width: 90, height: 130)
                        .offset(x: 18, y: -170)
                    VStack(spacing: 6) {
                        Text("Geh näher ran")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Palette.acc)
                        HStack(spacing: 4) {
                            ForEach([".5x", "1x", "2x", "5x"], id: \.self) { z in
                                Text(z).font(.system(size: 8, weight: .semibold)).foregroundStyle(z == "1x" ? Palette.acc : .white)
                                    .frame(width: 22, height: 22).background(Color.black.opacity(0.5), in: Circle())
                            }
                        }
                        Circle().stroke(.white, lineWidth: 2).frame(width: 34, height: 34).padding(.bottom, 14)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
                    .background(Color.black)
                }
            }
            HStack(spacing: 8) {
                Image(systemName: "viewfinder")
                Text("Oder tipp auf deinen eigenen")
            }
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(Paper.ink)
            .padding(.horizontal, 16)
            .frame(height: 44)
            .background(Paper.bgLight, in: Capsule())
            .shadow(color: .black.opacity(0.12), radius: 12, y: 6)
            .offset(x: 70, y: 70)
        }
    }

    private var peopleArt: some View {
        let picks = PoseLibrary.all
        let samples = [picks.first { $0.name == "Wangenkuss" }, picks.first { $0.name == "In Formation" },
                       picks.first { $0.name == "Superhelden-Landung" }, picks.first { $0.name == "Selfie zu zweit" }].compactMap { $0 }
        return ZStack {
            PhoneMock {
                ZStack(alignment: .top) {
                    SceneArt(kind: .dusk)
                    if let p = picks.first(where: { $0.name == "Arme verschränkt" }) {
                        PoseGhost(pose: p, fitted: nil, hints: [], ok: [])
                    }
                    Text(picks.first(where: { $0.name == "Arme verschränkt" })?.name ?? "")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .frame(height: 22)
                        .background(Color.black.opacity(0.45), in: Capsule())
                        .padding(.top, 18)
                }
            }
            ForEach(Array(samples.enumerated()), id: \.offset) { i, p in
                Polaroid(caption: p.name, style: .editorial, tilt: [-5, 4, 3, -4][i % 4]) {
                    PoseThumb(pose: p, color: Paper.figure, shade: Paper.figureShade)
                        .frame(width: 78, height: 96)
                        .background(Color(red: 0.17, green: 0.15, blue: 0.13))
                }
                .scaleEffect(0.82)
                .offset(x: i % 2 == 0 ? -128 : 128, y: i < 2 ? -110 : 110)
            }
        }
    }

    private var darkroomArt: some View {
        ZStack {
            PhoneMock {
                VStack(spacing: 10) {
                    SceneArt(kind: .day)
                        .frame(width: 168, height: 210)
                        .padding(4)
                        .background(Paper.bgLight)
                        .padding(.top, 30)
                    HStack(spacing: 6) {
                        ForEach(["Looks", "Anpassen", "Effekte", "Rahmen"], id: \.self) { t in
                            Text(t).font(.system(size: 7, weight: .semibold)).foregroundStyle(t == "Looks" ? .white : Palette.mut)
                        }
                    }
                    .padding(6)
                    .background(Color(white: 0.14), in: Capsule())
                    HStack(spacing: 6) {
                        ForEach([SceneArt.Kind.day, .dusk, .night], id: \.self) { k in
                            SceneArt(kind: k).frame(width: 40, height: 52).clipShape(RoundedRectangle(cornerRadius: 5))
                                .overlay(RoundedRectangle(cornerRadius: 5).stroke(k == .dusk ? Palette.acc : .clear, lineWidth: 2))
                        }
                    }
                    Spacer()
                    Text("✓ Fertig")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 14)
                        .frame(height: 24)
                        .background(Palette.acc, in: Capsule())
                        .padding(.bottom, 18)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)
            }
            Text("LOOK · BERNSTEIN")
                .font(Typo.mono(22))
                .foregroundStyle(Paper.rust)
                .padding(.horizontal, 18)
                .frame(height: 48)
                .background(Paper.bgLight)
                .shadow(color: .black.opacity(0.12), radius: 10, y: 6)
                .rotationEffect(.degrees(-2))
                .offset(x: -70, y: 70)
        }
    }

    // MARK: Einrichtung

    private func setup(_ i: Int) -> some View {
        let titles = ["Kamerazugriff", "Deine KI", "Automatik", "Beim Filmen"]
        let texts = [
            "LarpCam begleitet deine Komposition in Echtzeit. Erlaube den Kamerazugriff, um zu starten.",
            "Den Ausschnitt findet GAIC, ein Netz, das auf von Menschen bewerteten Bildausschnitten trainiert ist. Apple Intelligence wählt das Motiv und spricht mit dir. Hier wählst du nur, wie die Bildwertung rechnet.",
            "Wie viel LarpCam von selbst macht. Alles lässt sich später ändern.",
            "Was im Sucher steht, während du filmst."
        ]
        return VStack(alignment: .leading, spacing: 0) {
            Typo.kicker("LarpCam")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Paper.ink)
                .padding(.top, 40)
            Spacer()
            Text(String(format: "%02d", i + 1))
                .font(.system(size: 88, weight: .light))
                .foregroundStyle(Paper.tan)
                .padding(.bottom, 8)
            Text(titles[i])
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(Paper.ink)
                .padding(.bottom, 12)
            Text(texts[i])
                .font(.system(size: 18))
                .foregroundStyle(Paper.sec)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 20)
            Group {
                switch i {
                case 1:
                    ForEach(AIMode.allCases) { m in option(m.title, m.detail, s.aiMode == m) { s.aiMode = m } }
                case 2:
                    VStack(spacing: 0) {
                        toggle("Automatisch scannen", $s.autoScan)
                        toggle("Automatisch zoomen", $s.autoZoom)
                        toggle("Automatisch auslösen", $s.autoCapture)
                        toggle("Automatisch bearbeiten", $s.autoEdit)
                    }
                    .background(Paper.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Paper.line))
                case 3:
                    ForEach(HUDLevel.all, id: \.self) { h in option(h, HUDLevel.detail(h), s.videoHUD == h) { s.videoHUD = h } }
                default:
                    EmptyView()
                }
            }
            Spacer()
            PageDots(count: 4, index: i)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 20)
            Button {
                if i == 0 {
                    AVCaptureDevice.requestAccess(for: .video) { _ in DispatchQueue.main.async { step = 5 } }
                } else if i < 3 {
                    step += 1
                } else {
                    s.onboarded = true
                }
            } label: {
                Text(i == 3 ? "Los geht’s" : "Weiter")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Paper.bgLight)
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .background(Paper.ink, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .buttonStyle(PressStyle())
            .padding(.bottom, 16)
        }
        .padding(.horizontal, 28)
    }

    private func option(_ t: String, _ d: String, _ on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20))
                    .foregroundStyle(on ? Paper.ink : Paper.mut)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t).font(.system(size: 16, weight: .semibold)).foregroundStyle(Paper.ink)
                    Text(d).font(.system(size: 13)).foregroundStyle(Paper.sec).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(Paper.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(on ? Paper.ink : Paper.line, lineWidth: on ? 1.5 : 1))
        }
        .buttonStyle(PressStyle())
        .padding(.bottom, 8)
    }

    private func toggle(_ t: String, _ b: Binding<Bool>) -> some View {
        Toggle(t, isOn: b)
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(Paper.ink)
            .tint(Paper.ink)
            .padding(.horizontal, 16)
            .frame(height: 52)
    }
}
