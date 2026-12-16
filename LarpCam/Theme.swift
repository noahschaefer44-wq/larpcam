import SwiftUI
import CoreText

/// Helle Papierwelt für Einstieg und Rollen-Bibliothek, Schriften der App
enum Paper {
    static let bg = Color(red: 0.937, green: 0.922, blue: 0.894)       // #EFEBE4
    static let bgLight = Color(red: 0.973, green: 0.961, blue: 0.941)  // #F8F5F0
    static let card = Color(red: 0.976, green: 0.965, blue: 0.945)
    static let sheet = Color.white
    static let ink = Color(red: 0.102, green: 0.090, blue: 0.078)      // #1A1714
    static let sec = Color(red: 0.373, green: 0.349, blue: 0.322)
    static let mut = Color(red: 0.55, green: 0.53, blue: 0.50)
    static let line = Color.black.opacity(0.07)
    static let tan = Color(red: 0.773, green: 0.651, blue: 0.478)      // Ziffern im Einstieg
    static let rust = Color(red: 0.88, green: 0.40, blue: 0.20)        // Schreibmaschinen-Etikett
    static let figure = Color(red: 0.91, green: 0.86, blue: 0.77)      // Rollen-Figuren
    static let figureShade = Color(red: 0.80, green: 0.72, blue: 0.60)
}

enum Typo {
    /// Fonts aus dem Bundle registrieren, einmal beim Start
    static func register() {
        let names = ["InstrumentSerif-Regular", "InstrumentSerif-Italic", "CourierPrime-Regular", "EBGaramond-Italic", "PlayfairDisplay-Italic"]
        for n in names {
            guard let url = Bundle.main.url(forResource: n, withExtension: "ttf") else { continue }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }

    /// Schmale Serifenschrift für große Überschriften
    static func display(_ size: CGFloat) -> Font { .custom("InstrumentSerif-Regular", size: size) }
    static func displayItalic(_ size: CGFloat) -> Font { .custom("InstrumentSerif-Italic", size: size) }
    /// Schreibmaschine für Etiketten
    static func mono(_ size: CGFloat) -> Font { .custom("CourierPrime-Regular", size: size) }

    /// Gesperrte Großbuchstaben über Überschriften
    static func kicker(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 13, weight: .semibold))
            .tracking(3)
    }
}

/// Stil der Beschriftung auf Fotos
enum CaptionStyle: String, CaseIterable, Identifiable, Codable {
    case bold = "Fett", editorial = "Editorial", garamond = "Garamond"
    var id: String { rawValue }

    var postScript: String {
        switch self {
        case .bold: return "PlayfairDisplay-Italic"
        case .editorial: return "InstrumentSerif-Italic"
        case .garamond: return "EBGaramond-Italic"
        }
    }

    func font(_ size: CGFloat) -> Font {
        self == .bold ? Font.custom(postScript, size: size).weight(.heavy) : .custom(postScript, size: size)
    }

    func uiFont(_ size: CGFloat) -> UIFont {
        let base = UIFont(name: postScript, size: size) ?? UIFont.italicSystemFont(ofSize: size)
        guard self == .bold else { return base }
        // Playfair ist eine variable Schrift: kräftigen Schnitt wählen
        let d = base.fontDescriptor.addingAttributes([
            UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [2003265652: 800]
        ])
        return UIFont(descriptor: d, size: size)
    }
}

/// Großer schwarzer Knopf über die ganze Breite
struct InkButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Paper.bgLight)
                .frame(maxWidth: .infinity, minHeight: 56)
                .background(Paper.ink, in: Capsule())
        }
        .buttonStyle(PressStyle())
    }
}

/// Seitenpunkte: aktiver Punkt als kurze Linie
struct PageDots: View {
    let count: Int
    let index: Int
    var dark = false

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { i in
                Capsule()
                    .fill(i == index ? (dark ? Palette.ink : Paper.ink) : (dark ? Palette.mut : Paper.mut).opacity(0.45))
                    .frame(width: i == index ? 20 : 6, height: 6)
            }
        }
        .animation(.easeOut(duration: 0.2), value: index)
    }
}

/// Polaroid-Karte mit Schatten und optionaler Beschriftung
struct Polaroid<Content: View>: View {
    var caption: String? = nil
    var style: CaptionStyle = .editorial
    var tilt: Double = 0
    var dark = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            content()
                .clipped()
            if let caption {
                Text(caption)
                    .font(style.font(22))
                    .foregroundStyle(Paper.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .padding(.vertical, 10)
            }
        }
        .padding(10)
        .padding(.bottom, caption == nil ? 26 : 0)
        .background(dark ? Color(white: 0.16) : Paper.bgLight)
        .shadow(color: .black.opacity(0.14), radius: 18, y: 10)
        .rotationEffect(.degrees(tilt))
    }
}

/// Strichskala mit gelbem Zeiger in der Mitte, wie ein Objektivring
struct RulerSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 0.01
    var onEdit: () -> Void = {}
    @State private var start: Double?

    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            let span = range.upperBound - range.lowerBound
            let pos = (value - range.lowerBound) / span
            ZStack {
                Canvas { ctx, size in
                    let n = 40
                    for i in 0...n {
                        let x = CGFloat(i) / CGFloat(n) * (size.width - 2) + 1
                        let major = i % 10 == 0
                        let h: CGFloat = major ? 22 : 14
                        ctx.fill(Path(CGRect(x: x - 0.75, y: (size.height - h) / 2, width: 1.5, height: h)),
                                 with: .color(Palette.mut.opacity(major ? 0.9 : 0.6)))
                    }
                }
                RoundedRectangle(cornerRadius: 2)
                    .fill(Palette.acc)
                    .frame(width: 4, height: 30)
                    .position(x: 2 + CGFloat(pos) * (w - 4), y: g.size.height / 2)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { d in
                    if start == nil { start = value; onEdit() }
                    let delta = Double(d.translation.width / max(1, w)) * span
                    let v = min(max((start ?? value) + delta, range.lowerBound), range.upperBound)
                    value = (v / step).rounded() * step
                }
                .onEnded { _ in start = nil })
            .onTapGesture(count: 2) { value = min(max(0, range.lowerBound), range.upperBound) }
        }
        .frame(height: 36)
    }
}

/// Weiße Sprechblase mit Spitze nach unten, z. B. „Jetzt auslösen“
struct Callout: View {
    let text: String
    var fill: Color = .white
    var textColor: Color = .black

    var body: some View {
        VStack(spacing: 0) {
            Text(text)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(textColor)
                .padding(.horizontal, 22)
                .frame(height: 44)
                .background(fill, in: Capsule())
            Triangle()
                .fill(fill)
                .frame(width: 16, height: 8)
        }
    }
}

struct Triangle: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}
