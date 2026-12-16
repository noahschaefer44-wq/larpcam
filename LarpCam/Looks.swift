import Foundation

/// Looks aus Reglern: ein Film-Grundlook plus feste Werte, danach frei weiter einstellbar
struct LookRecipe: Identifiable {
    let name: String
    let base: FilmLook
    let set: (inout EditParams) -> Void
    var id: String { name }

    func apply(to p: inout EditParams) {
        p.apply(base)
        for k in LookRecipe.resetKeys { p[keyPath: k] = 0 }
        p.grain = base.preset.grain
        p.halation = base.preset.halation
        p.fade = base.preset.fade
        p.vignette = base.preset.vignette
        set(&p)
        p.recipe = name
    }

    private static let resetKeys: [WritableKeyPath<EditParams, Double>] = [
        \.exposure, \.contrast, \.highlights, \.shadows, \.whites, \.blacks, \.temperature, \.tint, \.vibrance, \.glow, \.leak
    ]

    static let all: [LookRecipe] = [
        LookRecipe(name: "Natur", base: .natural) { _ in },
        LookRecipe(name: "Honig", base: .warm) { p in
            p.temperature = 0.25; p.highlights = -0.15; p.fade = 0.08; p.halation = 0.15
        },
        LookRecipe(name: "Terra", base: .warm) { p in
            p.contrast = 0.2; p.temperature = 0.15; p.tint = 0.05; p.shadows = -0.1; p.vibrance = -0.1
        },
        LookRecipe(name: "Archiv", base: .faded) { p in
            p.contrast = -0.1; p.fade = 0.32; p.grain = 0.22; p.temperature = 0.08; p.vibrance = -0.25
        },
        LookRecipe(name: "Hafen", base: .clear) { p in
            p.temperature = -0.2; p.tint = -0.05; p.contrast = 0.12; p.shadows = 0.1
        },
        LookRecipe(name: "Dämmer", base: .cine) { p in
            p.exposure = -0.15; p.shadows = 0.2; p.temperature = -0.1; p.halation = 0.22; p.vignette = 0.2
        },
        LookRecipe(name: "Presse", base: .silver) { p in
            p.contrast = 0.35; p.grain = 0.28; p.blacks = -0.15
        },
        LookRecipe(name: "Album", base: .faded) { p in
            p.temperature = 0.12; p.fade = 0.18; p.vignette = 0.15; p.grain = 0.12
        },
        LookRecipe(name: "Kino", base: .cine) { _ in },
        LookRecipe(name: "Silber", base: .silver) { _ in },
        LookRecipe(name: "Nacht", base: .night) { p in p.shadows = 0.15 },
        LookRecipe(name: "Sofort", base: .warm) { p in
            p.fade = 0.2; p.highlights = -0.2; p.vignette = 0.2; p.halation = 0.1; p.contrast = -0.05
        },
        LookRecipe(name: "Klar", base: .clear) { p in p.contrast = 0.08; p.vibrance = 0.15 },
        LookRecipe(name: "Rauch", base: .silver) { p in p.fade = 0.22; p.contrast = -0.1; p.grain = 0.18 }
    ]
}
