import Foundation
import CoreGraphics

/// Kalman-Filter mit konstanter Geschwindigkeit für einen Wert
struct Kalman1D {
    private var x = 0.0, v = 0.0
    private var p00 = 1.0, p01 = 0.0, p10 = 0.0, p11 = 1.0
    private let q: Double, r: Double
    private var started = false

    init(q: Double, r: Double) {
        self.q = q
        self.r = r
    }

    mutating func update(_ z: Double, dt: Double) -> Double {
        guard started else { x = z; v = 0; started = true; return x }
        x += v * dt
        p00 += dt * (p01 + p10) + dt * dt * p11 + q
        p01 += dt * p11
        p10 += dt * p11
        p11 += q
        let s = p00 + r, k0 = p00 / s, k1 = p10 / s, y = z - x
        x += k0 * y
        v += k1 * y
        let n00 = (1 - k0) * p00, n01 = (1 - k0) * p01
        let n10 = p10 - k1 * p00, n11 = p11 - k1 * p01
        p00 = n00; p01 = n01; p10 = n10; p11 = n11
        return x
    }

    mutating func reset() { started = false }
}

/// Glättet Rahmen und Motivpunkt, damit der Vorschlag bei Handzittern ruhig bleibt
struct PlanFilter {
    private var cx = Kalman1D(q: 0.0004, r: 0.003)
    private var cy = Kalman1D(q: 0.0004, r: 0.003)
    private var cw = Kalman1D(q: 0.0002, r: 0.004)
    private var sx = Kalman1D(q: 0.002, r: 0.002)
    private var sy = Kalman1D(q: 0.002, r: 0.002)

    mutating func update(_ p: Plan, dt: Double, clampCrop: Bool = true) -> Plan {
        let w = CGFloat(cw.update(Double(p.crop.width), dt: dt))
        let x = CGFloat(cx.update(Double(p.crop.midX), dt: dt))
        let y = CGFloat(cy.update(Double(p.crop.midY), dt: dt))
        let raw = CGRect(x: x - w / 2, y: y - w / 2, width: w, height: w)
        let crop = clampCrop ? CropEngine.clamp(raw) : raw
        let s = CGPoint(x: sx.update(Double(p.subject.x), dt: dt), y: sy.update(Double(p.subject.y), dt: dt))
        return CropEngine.plan(crop, subject: s)
    }

    mutating func reset() {
        cx.reset(); cy.reset(); cw.reset(); sx.reset(); sy.reset()
    }
}
