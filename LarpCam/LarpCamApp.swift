import SwiftUI

@main
struct LarpCamApp: App {
    init() {
        Typo.register()
        // GAIC zuerst, danach die Tiefe: beide braucht der erste Scan
        GAIC.shared.warmUp { ModelKit.shared.warmUp() }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .preferredColorScheme(.dark)
                .statusBarHidden(true)
        }
    }
}

struct RootView: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        if settings.onboarded {
            CameraScreen()
        } else {
            OnboardingView()
        }
    }
}

/// Neutrale Graphit-Rampe wie die Kamera-App, ein Akzent: das Kamera-Gelb
enum Palette {
    static let bg = Color.black
    static let s1 = Color(white: 0.11)
    static let s2 = Color(white: 0.17)
    static let ink = Color(white: 0.96)
    static let sec = Color(white: 0.74)
    static let mut = Color(white: 0.52)
    static let line = Color.white.opacity(0.08)
    static let acc = Color(red: 1.0, green: 0.839, blue: 0.039)
    static let onAcc = Color.black
    /// Nur für die laufende Videoaufnahme
    static let rec = Color(red: 1.0, green: 0.27, blue: 0.23)
}

enum Fmt {
    static func one(_ v: Double) -> String {
        String(format: "%.1f", v).replacingOccurrences(of: ".", with: ",")
    }
    static func zoom(_ v: CGFloat) -> String {
        let s = one(Double(v))
        return (s.hasSuffix(",0") ? String(s.dropLast(2)) : s) + "×"
    }
    static func signed(_ v: Double) -> String {
        (v >= 0 ? "+" : "−") + one(abs(v))
    }
    static func shutter(_ s: Double) -> String {
        s >= 0.5 ? one(s) + " s" : "1/\(Int((1 / max(s, 0.0001)).rounded()))"
    }
    /// Ästhetik-Wert (−1 bis 1) als Note von 0 bis 10
    static func score(_ s: Float?) -> String {
        guard let s else { return "–" }
        return one(Double(max(0, min(10, (s + 1) * 5))))
    }
}

/// Liquid Glass ab iOS 26, sonst Material
extension View {
    @ViewBuilder
    func glass<S: Shape>(_ shape: S, tint: Color? = nil) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            if let tint {
                self.glassEffect(.regular.tint(tint).interactive(), in: shape)
            } else {
                self.glassEffect(.regular.interactive(), in: shape)
            }
        } else {
            self.background(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.ultraThinMaterial), in: shape)
        }
        #else
        self.background(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.ultraThinMaterial), in: shape)
        #endif
    }
}

/// Runder Glasknopf mit SF Symbol, wie in der Kamera-App
struct GlassIcon: View {
    let symbol: String
    var active = false
    var size: CGFloat = 44
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(active ? Palette.acc : Palette.ink)
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(PressStyle())
        .glass(Circle())
    }
}

struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
