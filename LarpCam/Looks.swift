import Foundation

/// Looks aus Reglern. Jeder Look ist nur eine Handvoll ruhiger Werte auf der Grundkorrektur des Entwicklers:
/// eine weiche Gradationskurve (Schulter in den Lichtern, leicht angehobener Fuß wie bei Negativfilm),
/// eine kleine Verschiebung der Farbtemperatur, Teiltonung und gedämpfte Sättigung.
/// Nichts davon soll das Bild umbauen, nur färben.
struct LookRecipe: Identifiable {
    let name: String
    var look: FilmLook = .natural
    /// Ausgabewerte der Kurve bei 0, ¼, ½, ¾ und 1
    var curve: [Double] = [0, 0.25, 0.5, 0.75, 1]
    var warm = 0.0, tint = 0.0, vibrance = 0.0, saturation = 0.0
    var shadowHue = 0.0, shadowAmt = 0.0, highHue = 0.0, highAmt = 0.0
    var grain = 0.0, halation = 0.0, vignette = 0.0
    /// Wie stark Schwarz- und Weißpunkt des Entwicklers angewendet werden
    var levels = 0.5
    /// Stärke der Farbabbildung, siehe `scaled`
    var strength = 1.0
    var id: String { name }
    var isMono: Bool { look == .mono || look == .silver }

    /// Derselbe Look, schwächer: 0 lässt nur die Grundkorrektur übrig
    func scaled(_ k: Double) -> LookRecipe {
        guard k < 0.999 else { return self }
        let k = max(0, k)
        var r = self
        r.strength = strength * k
        r.curve = zip(curve, [0, 0.25, 0.5, 0.75, 1]).map { $1 + ($0 - $1) * k }
        r.warm *= k; r.tint *= k; r.vibrance *= k; r.saturation *= k
        r.shadowAmt *= k; r.highAmt *= k
        r.grain *= k; r.halation *= k; r.vignette *= k
        return r
    }

    func apply(to p: inout EditParams) {
        let d = p.dev ?? DevBase()
        p.look = look
        p.lookAmount = strength
        p.lut = nil
        p.auto = false
        p.exposure = d.exposure
        p.highlights = d.highlights
        p.shadows = d.shadows
        p.whites = 0; p.blacks = 0; p.contrast = 0; p.fade = 0; p.glow = 0; p.leak = 0
        p.temperature = (isMono ? 0 : d.temperature) + warm
        p.tint = (isMono ? 0 : d.tint) + tint
        p.vibrance = vibrance
        p.saturation = Array(repeating: saturation, count: p.saturation.count)
        p.hue = Array(repeating: 0, count: p.hue.count)
        p.luminance = Array(repeating: 0, count: p.luminance.count)
        p.gradeShadowHue = shadowHue; p.gradeShadowAmount = shadowAmt
        p.gradeHighHue = highHue; p.gradeHighAmount = highAmt
        p.gradeMidAmount = 0
        p.grain = grain; p.halation = halation; p.vignette = vignette
        p.curve = LookRecipe.compose(curve, black: d.black, white: d.white, strength: levels)
        if !isMono && look != .night {
            // Schwarz leicht offen, Weiß knapp unter dem Anschlag, wie im Mittel der Profi-Fotos (halbe Stärke)
            let tg = DevTargets.shared
            let lo = min(0.05, tg.p1 * 0.5), hi = max(0.93, 1 - (1 - tg.p99) * 0.5)
            p.curve = p.curve.map { ((lo + $0 * (hi - lo)) * 1000).rounded() / 1000 }
        }
        p.recipe = name
    }

    /// Kurve des Looks hinter den Schwarz-/Weißpunkt des Entwicklers schalten
    static func compose(_ c: [Double], black: Double, white: Double, strength: Double) -> [Double] {
        let look = MonotoneCurve(ys: c)
        let w = max(black + 0.2, white)
        return [0, 0.25, 0.5, 0.75, 1].map { x in
            let lev = max(0, min(1, (x - black) / (w - black)))
            let v = x + (lev - x) * strength
            return (look.value(v) * 1000).rounded() / 1000
        }
    }

    static let all: [LookRecipe] = [
        LookRecipe(name: "Natur", curve: [0, 0.245, 0.5, 0.755, 0.995], levels: 0.4),
        LookRecipe(name: "Honig", look: .warm, curve: [0.02, 0.255, 0.51, 0.755, 0.975], warm: 0.1, tint: 0.03,
                   vibrance: -0.05, highHue: 42, highAmt: 0.25, grain: 0.06, halation: 0.06),
        LookRecipe(name: "Terra", look: .warm, curve: [0.03, 0.245, 0.5, 0.76, 0.965], warm: 0.06,
                   vibrance: -0.12, saturation: -0.08, shadowHue: 25, shadowAmt: 0.2, grain: 0.08),
        LookRecipe(name: "Archiv", look: .faded, curve: [0.06, 0.27, 0.5, 0.735, 0.94], warm: 0.03,
                   vibrance: -0.2, shadowHue: 190, shadowAmt: 0.18, highHue: 45, highAmt: 0.12, grain: 0.12, vignette: 0.06),
        LookRecipe(name: "Hafen", look: .clear, curve: [0, 0.235, 0.5, 0.765, 0.99], warm: -0.07,
                   vibrance: 0.05, shadowHue: 210, shadowAmt: 0.16, levels: 0.6),
        LookRecipe(name: "Dämmer", look: .cine, curve: [0.025, 0.235, 0.49, 0.76, 0.96], vibrance: -0.1,
                   shadowHue: 195, shadowAmt: 0.28, highHue: 35, highAmt: 0.2, halation: 0.08, vignette: 0.1),
        LookRecipe(name: "Kino", look: .cine, curve: [0.015, 0.24, 0.5, 0.76, 0.975], vibrance: -0.05,
                   shadowHue: 200, shadowAmt: 0.15, highHue: 38, highAmt: 0.1, vignette: 0.06),
        LookRecipe(name: "Album", look: .warm, curve: [0.035, 0.27, 0.52, 0.76, 0.97], warm: 0.04,
                   vibrance: -0.1, highHue: 50, highAmt: 0.1, grain: 0.06),
        LookRecipe(name: "Sofort", look: .faded, curve: [0.05, 0.275, 0.53, 0.765, 0.945], warm: 0.05, tint: 0.04,
                   vibrance: -0.12, highHue: 55, highAmt: 0.15, grain: 0.05, vignette: 0.08),
        LookRecipe(name: "Klar", look: .clear, curve: [0, 0.24, 0.5, 0.765, 1], vibrance: 0.1, levels: 0.7),
        LookRecipe(name: "Nacht", look: .night, curve: [0.01, 0.235, 0.49, 0.77, 0.985], vibrance: -0.05,
                   shadowHue: 205, shadowAmt: 0.18, grain: 0.1, halation: 0.12, levels: 0.6),
        // Schwarzweiß
        LookRecipe(name: "Mono", look: .mono, curve: [0, 0.19, 0.465, 0.785, 1], grain: 0.08, vignette: 0.05, levels: 1),
        LookRecipe(name: "Silber", look: .silver, curve: [0.025, 0.25, 0.51, 0.765, 0.975], grain: 0.1, levels: 0.8),
        LookRecipe(name: "Presse", look: .mono, curve: [0, 0.17, 0.5, 0.84, 1], grain: 0.22, vignette: 0.08, levels: 1),
        LookRecipe(name: "Rauch", look: .silver, curve: [0.08, 0.29, 0.5, 0.72, 0.92], grain: 0.14, levels: 0.6)
    ]

    static func named(_ n: String) -> LookRecipe? { all.first { $0.name == n } }
}
