import SwiftUI
import VisionKit
import CoreImage

/// Live-Text, Links und Codes mit Apples Datenscanner. LarpCam-Rezepte aus QR-Codes werden übernommen.
struct TextScanSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var found: [String] = []
    @State private var recipeTaken = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
                    ScannerView { text in
                        if RecipeCode.decode(text) != nil {
                            AppSettings.shared.scannedRecipe = text
                            recipeTaken = true
                        }
                        if !found.contains(text) { found.insert(text, at: 0) }
                    }
                    .frame(maxHeight: .infinity)
                } else {
                    Text("Der Scanner braucht ein iPhone mit A12 oder neuer")
                        .foregroundStyle(Palette.mut)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if recipeTaken {
                    Text("Rezept übernommen. Im Editor unter Looks anwenden")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Palette.onAcc)
                        .padding(.horizontal, 12)
                        .frame(height: 32)
                        .background(Palette.acc, in: Capsule())
                        .padding(.top, 8)
                }
                List(found, id: \.self) { t in
                    HStack {
                        Text(t).lineLimit(2).font(.system(size: 15))
                        Spacer()
                        if let url = URL(string: t), url.scheme?.hasPrefix("http") == true {
                            Link(destination: url) { Image(systemName: "safari") }
                        }
                        Button { UIPasteboard.general.string = t } label: { Image(systemName: "doc.on.doc") }
                    }
                    .foregroundStyle(Palette.ink)
                    .listRowBackground(Palette.s1)
                }
                .scrollContentBackground(.hidden)
                .frame(height: 220)
            }
            .background(Palette.bg)
            .navigationTitle("Scannen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
    }
}

private struct ScannerView: UIViewControllerRepresentable {
    let onText: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(recognizedDataTypes: [.text(), .barcode()], qualityLevel: .balanced,
                                           recognizesMultipleItems: true, isHighFrameRateTrackingEnabled: false,
                                           isPinchToZoomEnabled: true, isGuidanceEnabled: true, isHighlightingEnabled: true)
        vc.delegate = context.coordinator
        try? vc.startScanning()
        return vc
    }

    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ vc: DataScannerViewController, coordinator: Coordinator) {
        vc.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(onText: onText) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onText: (String) -> Void
        init(onText: @escaping (String) -> Void) { self.onText = onText }

        func dataScanner(_ dataScanner: DataScannerViewController, didTapOn item: RecognizedItem) {
            report(item)
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for i in addedItems {
                if case .barcode = i { report(i) }
            }
        }

        private func report(_ item: RecognizedItem) {
            switch item {
            case .text(let t): onText(t.transcript)
            case .barcode(let b): if let s = b.payloadStringValue { onText(s) }
            @unknown default: break
            }
        }
    }
}

/// Bearbeitungsrezept als QR-Code: Looks, Licht, Farbe und Effekte, ohne Zuschnitt und KI-Masken
enum RecipeCode {
    static let prefix = "larpcam://rezept?d="

    static func encode(_ p: EditParams) -> String? {
        var r = p
        r.crop = Composer.full
        r.straighten = 0
        r.keystone = nil
        r.info = ShotInfo()
        r.strokes = []
        r.selected = []
        guard let json = try? JSONEncoder().encode(r),
              let z = try? (json as NSData).compressed(using: .zlib) as Data else { return nil }
        let b = z.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return prefix + b
    }

    static func decode(_ s: String) -> EditParams? {
        guard s.hasPrefix(prefix) else { return nil }
        var b = String(s.dropFirst(prefix.count)).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        guard let z = Data(base64Encoded: b),
              let json = try? (z as NSData).decompressed(using: .zlib) as Data else { return nil }
        if let p = try? JSONDecoder().decode(EditParams.self, from: json) { return p }
        // ältere Rezepte: fehlende Felder mit Standardwerten auffüllen
        let wrapper = try? JSONSerialization.data(withJSONObject: ["params": (try? JSONSerialization.jsonObject(with: json)) ?? [:]])
        return wrapper.flatMap(LibraryStore.decode)?.params
    }

    /// Wendet nur die Farb- und Lichtwerte eines Rezepts an, Zuschnitt und Inhalt bleiben
    static func apply(_ r: EditParams, to p: EditParams) -> EditParams {
        var out = r
        out.aspect = p.aspect
        out.freeAspect = p.freeAspect
        out.crop = p.crop
        out.straighten = p.straighten
        out.keystone = p.keystone
        out.info = p.info
        out.strokes = p.strokes
        out.selected = p.selected
        out.background = p.background
        out.aiBlur = p.aiBlur
        out.sky = p.sky
        return out
    }

    static func qr(_ text: String) -> UIImage? {
        guard let f = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        f.setValue(Data(text.utf8), forKey: "inputMessage")
        f.setValue("M", forKey: "inputCorrectionLevel")
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
              let cg = Composer.ctx.createCGImage(out, from: out.extent) else { return nil }
        let side = CGFloat(cg.width) + 160
        let r = UIGraphicsImageRenderer(size: CGSize(width: side, height: side + 90))
        return r.image { ctx in
            UIColor(red: 0.97, green: 0.96, blue: 0.93, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: side, height: side + 90))
            ctx.cgContext.interpolationQuality = .none
            UIImage(cgImage: cg).draw(in: CGRect(x: 80, y: 80, width: CGFloat(cg.width), height: CGFloat(cg.height)))
            let t = NSAttributedString(string: "LarpCam-Rezept", attributes: [
                .font: UIFont.systemFont(ofSize: 40, weight: .semibold), .foregroundColor: UIColor(white: 0.12, alpha: 1)
            ])
            t.draw(at: CGPoint(x: (side - t.size().width) / 2, y: side - 10))
        }
    }
}
