import SwiftUI

/// Zeichnet eine Pose als weichen, runden Körper: Rumpf mit Taille, Hals, Kopf,
/// sich verjüngende Arme und Beine, Hände und Füße
enum PoseFigure {
    private static let limbRadius: [String: (CGFloat, CGFloat)] = [
        "lu": (0.042, 0.033), "ru": (0.042, 0.033), "lf": (0.031, 0.024), "rf": (0.031, 0.024),
        "lt": (0.058, 0.042), "rt": (0.058, 0.042), "ls": (0.040, 0.028), "rs": (0.040, 0.028)
    ]

    static func draw(_ ctx: inout GraphicsContext, joints j: [String: CGPoint], h: CGFloat,
                     fill: Color, outline: Color? = nil, highlight: Color? = nil, ok: Set<String> = []) {
        var parts: [Path] = []
        var limbs: [String: Path] = [:]

        if let lS = j["lS"], let rS = j["rS"], let lH = j["lH"], let rH = j["rH"] {
            parts.append(torso(lS, rS, lH, rH, neck: j["neck"], h: h))
        }
        if let neck = j["neck"], let head = j["head"] {
            parts.append(tapered(neck, h * 0.03, CGPoint(x: (neck.x * 2 + head.x) / 3, y: (neck.y * 2 + head.y) / 3), h * 0.028))
            let angle = atan2(head.x - neck.x, -(head.y - neck.y))
            let e = Path(ellipseIn: CGRect(x: -h * 0.052, y: -h * 0.066, width: h * 0.104, height: h * 0.132))
            parts.append(e.applying(CGAffineTransform(translationX: head.x, y: head.y).rotated(by: angle)))
        }
        for (limb, a, b) in Pose.limbs {
            guard let pa = j[a], let pb = j[b], let r = limbRadius[limb] else { continue }
            limbs[limb] = tapered(pa, h * r.0, pb, h * r.1)
        }
        for side in ["l", "r"] {
            if let w = j[side + "W"], let e = j[side + "E"] {
                let ang = atan2(w.y - e.y, w.x - e.x)
                let hand = Path(ellipseIn: CGRect(x: -h * 0.006, y: -h * 0.019, width: h * 0.05, height: h * 0.038))
                parts.append(hand.applying(CGAffineTransform(translationX: w.x, y: w.y).rotated(by: ang)))
            }
            if let a = j[side + "A"] {
                let dir: CGFloat = side == "l" ? -1 : 1
                parts.append(Path(roundedRect: CGRect(x: a.x - h * 0.03 + dir * h * 0.014, y: a.y - h * 0.012, width: h * 0.06, height: h * 0.03),
                                  cornerRadius: h * 0.015))
            }
        }

        let all = parts + Array(limbs.values)
        if let outline {
            for p in all { ctx.stroke(p, with: .color(outline), style: StrokeStyle(lineWidth: max(1.5, h * 0.016), lineJoin: .round)) }
        }
        for p in all { ctx.fill(p, with: .color(fill)) }
        if let highlight {
            for (limb, p) in limbs where ok.contains(limb) { ctx.fill(p, with: .color(highlight)) }
        }
    }

    /// Glied, das sich von `ra` auf `rb` verjüngt, mit runden Enden (als Polygon, ohne Bogen-Richtungsfallen)
    static func tapered(_ a: CGPoint, _ ra: CGFloat, _ b: CGPoint, _ rb: CGFloat) -> Path {
        let d = atan2(b.y - a.y, b.x - a.x)
        var pts: [CGPoint] = []
        let steps = 10
        for i in 0...steps {
            let t = d - .pi / 2 + .pi * CGFloat(i) / CGFloat(steps)
            pts.append(CGPoint(x: b.x + cos(t) * rb, y: b.y + sin(t) * rb))
        }
        for i in 0...steps {
            let t = d + .pi / 2 + .pi * CGFloat(i) / CGFloat(steps)
            pts.append(CGPoint(x: a.x + cos(t) * ra, y: a.y + sin(t) * ra))
        }
        var p = Path()
        p.addLines(pts)
        p.closeSubpath()
        return p
    }

    /// Rumpf mit breiten Schultern, schmaler Taille und runden Hüften
    static func torso(_ lS: CGPoint, _ rS: CGPoint, _ lH: CGPoint, _ rH: CGPoint, neck: CGPoint?, h: CGFloat) -> Path {
        func out(_ p: CGPoint, from q: CGPoint, _ k: CGFloat) -> CGPoint {
            let dx = p.x - q.x, dy = p.y - q.y, l = max(0.001, hypot(dx, dy))
            return CGPoint(x: p.x + dx / l * k, y: p.y + dy / l * k)
        }
        let ls = out(lS, from: rS, h * 0.03), rs = out(rS, from: lS, h * 0.03)
        let lh = out(lH, from: rH, h * 0.03), rh = out(rH, from: lH, h * 0.03)
        let lw = CGPoint(x: (ls.x + lh.x) / 2 + (rs.x - ls.x) * 0.09, y: (ls.y + lh.y) / 2)
        let rw = CGPoint(x: (rs.x + rh.x) / 2 - (rs.x - ls.x) * 0.09, y: (rs.y + rh.y) / 2)
        let top = neck ?? CGPoint(x: (ls.x + rs.x) / 2, y: (ls.y + rs.y) / 2)
        var p = Path()
        p.move(to: ls)
        p.addQuadCurve(to: rs, control: CGPoint(x: top.x, y: min(ls.y, rs.y) - h * 0.03))
        p.addQuadCurve(to: rh, control: rw)
        p.addQuadCurve(to: lh, control: CGPoint(x: (lh.x + rh.x) / 2, y: max(lh.y, rh.y) + h * 0.05))
        p.addQuadCurve(to: ls, control: lw)
        p.closeSubpath()
        return p
    }

    /// Bogenpfeil, der zeigt, in welche Richtung ein Arm oder Bein gedreht werden soll
    static func hint(_ ctx: inout GraphicsContext, at c: CGPoint, clockwise: Bool, r: CGFloat, color: Color) {
        // Bildschirm: y nach unten, steigender Winkel = im Uhrzeigersinn
        let from: CGFloat = clockwise ? -0.9 : 0.9, to: CGFloat = clockwise ? 0.9 : -0.9
        var arc = Path()
        arc.addLines((0...12).map { i -> CGPoint in
            let t = from + (to - from) * CGFloat(i) / 12
            return CGPoint(x: c.x + cos(t) * r, y: c.y + sin(t) * r)
        })
        ctx.stroke(arc, with: .color(color), style: StrokeStyle(lineWidth: max(2, r * 0.18), lineCap: .round))
        let tip = CGPoint(x: c.x + cos(to) * r, y: c.y + sin(to) * r)
        let s: CGFloat = clockwise ? 1 : -1
        let tangent = CGPoint(x: -sin(to) * s, y: cos(to) * s)
        let nrm = CGPoint(x: cos(to), y: sin(to))
        let k = r * 0.45
        var head = Path()
        head.move(to: CGPoint(x: tip.x + tangent.x * k, y: tip.y + tangent.y * k))
        head.addLine(to: CGPoint(x: tip.x + nrm.x * k * 0.6, y: tip.y + nrm.y * k * 0.6))
        head.addLine(to: CGPoint(x: tip.x - nrm.x * k * 0.6, y: tip.y - nrm.y * k * 0.6))
        head.closeSubpath()
        ctx.fill(head, with: .color(color))
    }
}

/// Zielpose über dem Sucher. Erkennt die Kamera eine Person, legt sich die Figur
/// auf deren Körper; passende Arme und Beine werden gelb, Bogenpfeile zeigen die Drehrichtung.
struct PoseGhost: View {
    let pose: Pose
    let fitted: [String: CGPoint]?
    let hints: [PoseFit.Hint]
    let ok: Set<String>

    var body: some View {
        Canvas { ctx, size in
            var joints: [String: CGPoint]
            var h: CGFloat
            if let f = fitted {
                joints = f.mapValues { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
                let ys = joints.values.map { $0.y }
                h = max(40, (ys.max() ?? 0) - (ys.min() ?? 0)) * 1.08
            } else {
                let area = CGSize(width: size.width, height: size.height * 0.86)
                let lay = pose.layout(in: area)
                joints = lay.figures[0].mapValues { CGPoint(x: $0.x, y: $0.y + size.height * 0.1) }
                h = lay.h
                let others = lay.figures.dropFirst().map { $0.mapValues { CGPoint(x: $0.x, y: $0.y + size.height * 0.1) } }
                let hh0 = h
                ctx.drawLayer { layer in
                    layer.opacity = 0.35
                    for f in others { PoseFigure.draw(&layer, joints: f, h: hh0, fill: .white, outline: .black.opacity(0.6)) }
                }
            }
            let jj = joints, hh = h
            ctx.drawLayer { layer in
                layer.opacity = 0.5
                PoseFigure.draw(&layer, joints: jj, h: hh, fill: .white, outline: .black.opacity(0.7), highlight: Palette.acc, ok: ok)
            }
            for hint in hints {
                PoseFigure.hint(&ctx, at: CGPoint(x: hint.point.x * size.width, y: hint.point.y * size.height),
                                clockwise: hint.clockwise, r: hh * 0.06, color: Palette.acc)
            }
        }
        .allowsHitTesting(false)
    }
}

struct PoseThumb: View {
    let pose: Pose
    var color: Color = Palette.sec
    var shade: Color? = nil

    var body: some View {
        Canvas { ctx, size in
            let (figs, h) = pose.layout(in: size)
            // hintere Figuren zuerst, leicht dunkler
            for (i, f) in figs.enumerated().reversed() {
                PoseFigure.draw(&ctx, joints: f, h: h, fill: i == 0 ? color : (shade.map { _ in color.opacity(0.92) } ?? color),
                                outline: shade?.opacity(0.9))
            }
        }
    }
}
