import SwiftUI

/// Das Zeichen von LarpCam: vier gelbe Eckwinkel, ein Punkt auf dem Drittel-Schnittpunkt.
/// Dieselbe Form wie der Rahmen im Sucher.
struct BrandMark: View {
    var size: CGFloat = 28

    var body: some View {
        Canvas { ctx, s in
            let m = s.width * 0.08, l = s.width * 0.26, t = s.width * 0.085
            let r = CGRect(x: m, y: m, width: s.width - m * 2, height: s.height - m * 2)
            var p = Path()
            for (a, dx, dy) in [(CGPoint(x: r.minX, y: r.minY), 1.0, 1.0), (CGPoint(x: r.maxX, y: r.minY), -1.0, 1.0),
                                (CGPoint(x: r.minX, y: r.maxY), 1.0, -1.0), (CGPoint(x: r.maxX, y: r.maxY), -1.0, -1.0)] {
                p.move(to: CGPoint(x: a.x, y: a.y + dy * l))
                p.addLine(to: a)
                p.addLine(to: CGPoint(x: a.x + dx * l, y: a.y))
            }
            ctx.stroke(p, with: .color(Palette.acc), style: StrokeStyle(lineWidth: t, lineCap: .round, lineJoin: .round))
            let d = s.width * 0.13
            let c = CGPoint(x: r.minX + r.width * 2 / 3, y: r.minY + r.height / 3)
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d)), with: .color(Palette.ink))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Wortmarke mit Zeichen
struct BrandWordmark: View {
    var size: CGFloat = 20

    var body: some View {
        HStack(spacing: size * 0.4) {
            BrandMark(size: size * 1.3)
            Text("LarpCam")
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(Palette.ink)
        }
    }
}

/// Über die App, mit den Lizenzen der KI-Modelle und LUTs
struct AboutView: View {
    @Environment(\.dismiss) private var dismiss

    private let blocks: [(String, String)] = [
        ("Was LarpCam macht",
         "LarpCam sucht im Sucher den Ausschnitt, der am stärksten wirkt, legt einen Rahmen darauf und führt dich hin. Danach entwickelst du das Foto wie einen Film. Du siehst aus wie ein Profi, LarpCam sagt dir nur vor."),
        ("Warum der Name",
         "LARP steht für Live Action Role Play. Auf TikTok heißt larpen: so tun, als ob. Genau das machst du hier, nur mit besseren Fotos."),
        ("KI auf dem Gerät",
         "Motiv, Gesichter, Körperhaltung und Horizont erkennt Apples Vision-Framework. Die Bildwertung kommt aus Apples Ästhetik-Modell und zwei NIMA-Modellen. Alles läuft auf der Neural Engine, kein Bild verlässt das iPhone."),
        ("NIMA",
         "Neural Image Assessment, MobileNet-Gewichte von idealo internet GmbH, Apache-Lizenz 2.0. Für LarpCam nach Core ML umgewandelt."),
        ("Film-LUTs",
         "347 Film-Simulationen als HaldCLUT von Pat David, Marc Roovers und Juan Melara, zusammengestellt in der Sammlung cyangraphics/clut. Lizenz: Creative Commons BY-SA 4.0. Filmnamen dienen nur der Beschreibung, es besteht keine Verbindung zu den Herstellern."),
        ("Rollen",
         "Die Posen-Figuren sind eigene Zeichnungen von LarpCam."),
        ("Eigene LUTs",
         "3D-LUTs als .cube oder HaldCLUT als PNG lassen sich im Editor unter Looks, LUTs hinzufügen. Stil-Klau erzeugt eine LUT per Farbtransfer nach Reinhard et al. (2001), eigene Umsetzung."),
        ("Zusätzliche KI-Modelle",
         "LaMa (Suvorov et al., Samsung AI), Apache 2.0, Core-ML-Umwandlung von Hugging Face. Real-ESRGAN (Xintao Wang), BSD-3-Clause, Core-ML-Umwandlung von john-rocky. Depth Anything V2 Small (Lihe Yang et al.), Apache 2.0, Core-ML-Umwandlung von Apple. Stable Diffusion 1.5 (Runway, Stability AI, CompVis) unter der CreativeML Open RAIL-M Lizenz, Core-ML-Umwandlung und Swift-Paket ml-stable-diffusion von Apple (MIT). Entpacken mit ZIPFoundation von Thomas Zoechling (MIT)."),
        ("Bildausschnitt (GAIC)",
         "Grid Anchor based Image Cropping, Hui Zeng, Lida Li, Zisheng Cao, Lei Zhang (TPAMI 2020), MIT-Lizenz. Gewichte aus der PyTorch-Fassung von Bo Zhang (GAIC-Pytorch, MIT). Nachtrainiert mit dem GAICD-Datensatz und Profi-Fotos aus dem Unsplash-Lite-Datensatz."),
        ("Schriften",
         "Instrument Serif (Rodrigo Fuenzalida, Jordan Egstad), Courier Prime (Alan Dague-Greene), EB Garamond (Georg Duffner, Octavio Pardo) und Playfair Display (Claus Eggers Sørensen), alle unter der SIL Open Font License 1.1, aus dem Google-Fonts-Archiv."),
        ("Gestaltung",
         "Aufbau und Bedienung sind an die Kamera-App Framed angelehnt. Texte, Looks, Posen und Grafiken sind eigene Umsetzungen von LarpCam."),
        ("Töne",
         "Auslösetöne und Lockrufe für Tiere werden in der App selbst erzeugt. Es sind keine Aufnahmen fremder Kameras enthalten."),
        ("Apple-Frameworks",
         "AVFoundation, Vision, Core ML, Core Image, Metal, VisionKit (Datenscanner), Speech (Sprachauslöser auf dem Gerät), Core Location, Foundation Models und Image Playground, soweit das iPhone sie anbietet."),
        ("Songvorschläge",
         "Charts, Cover und Hörproben stammen von Apple Music (Apple Inc.) und werden nur abgespielt, nie in Dateien geschrieben. Wo der Refrain beginnt, ist aus den Zeitstempeln von LRCLIB berechnet, Liedtexte speichert LarpCam nicht. Instagram ist eine Marke von Meta, keine Verbindung zu LarpCam."),
        ("Websuche",
         "„Bild im Web suchen“ kopiert das Foto und öffnet Google Lens im Browser. Google Lens ist eine Marke von Google LLC, keine Verbindung zu LarpCam."),
        ("Privates Experiment",
         "LarpCam ist ein privates Projekt ohne Vertrieb. Alle Rechte an den genannten Marken liegen bei ihren Inhabern.")
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack {
                    BrandWordmark(size: 24)
                    Spacer()
                    GlassIcon(symbol: "xmark", size: 40) { dismiss() }
                }
                Text("Version " + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"))
                    .font(.system(size: 13))
                    .monospacedDigit()
                    .foregroundStyle(Palette.mut)
                ForEach(blocks, id: \.0) { b in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(b.0)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Palette.ink)
                        Text(b.1)
                            .font(.system(size: 15))
                            .foregroundStyle(Palette.sec)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(24)
        }
        .background(Palette.bg.ignoresSafeArea())
    }
}

/// Histogramm der Helligkeit, live aus dem Sucher
struct Histogram: View {
    let bins: [Float]

    var body: some View {
        Canvas { ctx, s in
            guard bins.count > 1, let peak = bins.max(), peak > 0 else { return }
            var p = Path()
            p.move(to: CGPoint(x: 0, y: s.height))
            for (i, v) in bins.enumerated() {
                let x = s.width * CGFloat(i) / CGFloat(bins.count - 1)
                p.addLine(to: CGPoint(x: x, y: s.height - s.height * CGFloat(sqrt(v / peak))))
            }
            p.addLine(to: CGPoint(x: s.width, y: s.height))
            p.closeSubpath()
            ctx.fill(p, with: .color(Palette.ink.opacity(0.55)))
            // Ausgebrannte und abgesoffene Bereiche markieren
            if (bins.first ?? 0) / peak > 0.3 { ctx.fill(Path(CGRect(x: 0, y: 0, width: 2, height: s.height)), with: .color(Palette.acc)) }
            if (bins.last ?? 0) / peak > 0.3 { ctx.fill(Path(CGRect(x: s.width - 2, y: 0, width: 2, height: s.height)), with: .color(Palette.acc)) }
        }
    }
}
