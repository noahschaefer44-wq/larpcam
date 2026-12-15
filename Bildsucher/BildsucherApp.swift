import SwiftUI

@main
struct BildsucherApp: App {
    var body: some Scene {
        WindowGroup {
            CameraScreen()
                .preferredColorScheme(.dark)
        }
    }
}

/// Eine neutrale Graphit-Rampe, ein Akzent in Dunkelkammer-Rot.
enum Palette {
    static let bg = Color(red: 0.059, green: 0.059, blue: 0.063)
    static let s1 = Color(red: 0.094, green: 0.094, blue: 0.102)
    static let s2 = Color(red: 0.141, green: 0.141, blue: 0.153)
    static let ink = Color(red: 0.949, green: 0.937, blue: 0.918)
    static let sec = Color(red: 0.769, green: 0.753, blue: 0.725)
    static let mut = Color(red: 0.561, green: 0.545, blue: 0.518)
    static let line = Color(red: 0.949, green: 0.937, blue: 0.918).opacity(0.09)
    static let acc = Color(red: 1.0, green: 0.357, blue: 0.227)
    static let onAcc = Color(red: 0.11, green: 0.04, blue: 0.02)
}

enum Fmt {
    static func one(_ v: Double) -> String {
        String(format: "%.1f", v).replacingOccurrences(of: ".", with: ",")
    }
    /// Apples Ästhetik-Wert (-1 bis 1) als Note von 0 bis 10
    static func score(_ s: Float?) -> String {
        guard let s else { return "–" }
        return one(Double(max(0, min(10, (s + 1) * 5))))
    }
}
