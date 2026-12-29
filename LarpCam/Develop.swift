import CoreImage
import UIKit

/// Entwickelt ein Foto aus Original + EditParams. Dieselbe Kette für Vorschau und Export.
enum Develop {
    /// Geometrie: stürzende Linien, Begradigen, Seitenverhältnis, Ausschnitt
    static func geometry(_ source: CIImage, _ p: EditParams) -> CIImage {
        var img = Composer.origin(source)
        if let k = p.keystone, let fov = p.fov {
            img = keystone(img, pitchDeg: k, fovDeg: fov, zoom: p.zoomFactor)
        }
        if p.straighten != 0 {
            let e = img.extent
            img = Composer.origin(img.applyingFilter("CIStraightenFilter", parameters: [kCIInputAngleKey: p.straighten * .pi / 180]).cropped(to: e))
        }
        let e = img.extent
        if !p.freeAspect {
            let ar = e.width / e.height
            if ar > 1 {
                // Querformat: dasselbe Seitenverhältnis, auf die Seite gelegt
                let v = p.aspect.visible(in: 1 / ar)
                img = Composer.crop(img, CGRect(x: v.minY, y: v.minX, width: v.height, height: v.width))
            } else {
                img = Composer.crop(img, p.aspect.visible(in: ar))
            }
        }
        if p.crop != Composer.full {
            img = Composer.crop(img, CropEngine.clamp(p.crop))
        }
        return img
    }

    /// Licht, Farbe und Effekte auf ein bereits zugeschnittenes Bild
    static func tone(_ input: CIImage, _ p: EditParams, auto: [CIFilter]) -> CIImage {
        var img = input
        let e = img.extent
        let m = min(e.width, e.height)

        // Erst entrauschen, später kommt das Korn: sieht nach Film aus statt nach Handyrauschen
        if let dn = p.denoise, dn > 0 {
            img = img.applyingFilter("CINoiseReduction", parameters: ["inputNoiseLevel": 0.01 + 0.035 * dn, "inputSharpness": 0.45])
                .cropped(to: e)
        }

        if p.auto {
            for f in auto {
                f.setValue(img, forKey: kCIInputImageKey)
                if let o = f.outputImage { img = o }
            }
        }
        if p.exposure != 0 {
            img = img.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: p.exposure * 2])
        }
        if p.highlights < 0 || p.shadows > 0 {
            img = img.applyingFilter("CIHighlightShadowAdjust", parameters: [
                "inputHighlightAmount": 1 + min(0, p.highlights) * 0.8,
                "inputShadowAmount": max(0, p.shadows) * 0.8,
                "inputRadius": m * 0.01
            ])
        }
        // Lichtkurve: Schwarz, Schatten, Lichter, Weiß, Fade
        let y0 = max(0, p.blacks * 0.1) + p.fade * 0.16
        let y1 = 0.25 + p.shadows * 0.08 + min(0, p.blacks) * 0.04 + p.fade * 0.06
        let y3 = 0.75 + p.highlights * 0.08 + max(0, p.whites) * 0.04
        let y4 = 1 + min(0, p.whites) * 0.12
        if y0 != 0 || y1 != 0.25 || y3 != 0.75 || y4 != 1 || p.blacks < 0 {
            let b0 = p.blacks < 0 ? -p.blacks * 0.06 : 0
            img = toneCurve(img, [(b0, y0 == 0 ? 0 : y0), (0.25, y1), (0.5, 0.5), (0.75, y3), (1, y4)])
        }
        if p.contrast != 0 {
            img = img.applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: 1 + p.contrast * 0.4])
        }
        if !ColorEngine.isIdentity(p), let cube = ColorEngine.cubeFilter(p) {
            cube.setValue(img, forKey: kCIInputImageKey)
            img = cube.outputImage ?? img
        }
        if p.lut != nil {
            img = LUTStore.shared.apply(p.lut, amount: p.lutAmount, to: img.cropped(to: e))
        }
        img = effects(img.cropped(to: e), p)
        return img.cropped(to: e)
    }

    static func render(_ source: CIImage, _ p: EditParams, auto: [CIFilter]) -> CIImage {
        tone(geometry(source, p), p, auto: auto)
    }

    // MARK: Effekte

    static func effects(_ input: CIImage, _ p: EditParams) -> CIImage {
        var img = input
        let e = img.extent
        let m = min(e.width, e.height)

        if p.motion > 0 {
            img = img.clampedToExtent().applyingFilter("CIMotionBlur", parameters: [
                kCIInputRadiusKey: p.motion * m * 0.03, kCIInputAngleKey: 0
            ]).cropped(to: e)
        }
        if p.glow > 0 || p.halation > 0 {
            // Maske nur der hellsten Stellen: Helligkeit über 0,75 (linear), weich auf 0…1 gestreckt
            let mask = img.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
                "inputGVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
                "inputBVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputBiasVector": CIVector(x: -0.75, y: -0.75, z: -0.75, w: 0)
            ])
            .applyingFilter("CIColorClamp", parameters: ["inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 1),
                                                         "inputMaxComponents": CIVector(x: 0.25, y: 0.25, z: 0.25, w: 1)])
            if p.glow > 0 {
                let soft = mask.clampedToExtent().applyingGaussianBlur(sigma: m * 0.03).cropped(to: e)
                let k = p.glow * 0.6 // Maske reicht bis 0,25, also höchstens +0,15
                img = scale(soft, r: k, g: k, b: k).applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: img])
            }
            if p.halation > 0 {
                // roter Saum um Lichter wie bei Film ohne Lichthofschutzschicht
                let soft = mask.clampedToExtent().applyingGaussianBlur(sigma: m * 0.008).cropped(to: e)
                let k = p.halation * 0.9
                let red = scale(soft, r: k, g: k * 0.3, b: k * 0.12)
                img = red.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: img])
            }
        }
        if p.leak > 0 {
            let a = CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": CIVector(x: e.minX, y: e.midY + e.height * 0.2),
                "inputRadius0": 0, "inputRadius1": m * 0.9,
                "inputColor0": CIColor(red: 1, green: 0.45, blue: 0.15, alpha: p.leak * 0.75),
                "inputColor1": CIColor(red: 1, green: 0.45, blue: 0.15, alpha: 0)
            ])?.outputImage?.cropped(to: e)
            let b = CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": CIVector(x: e.maxX, y: e.maxY),
                "inputRadius0": 0, "inputRadius1": m * 0.6,
                "inputColor0": CIColor(red: 1, green: 0.3, blue: 0.4, alpha: p.leak * 0.45),
                "inputColor1": CIColor(red: 1, green: 0.3, blue: 0.4, alpha: 0)
            ])?.outputImage?.cropped(to: e)
            for g in [a, b].compactMap({ $0 }) {
                img = g.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: img])
            }
        }
        if p.dust > 0, let d = Specks.image(.dust) {
            img = overlay(d, on: img, amount: p.dust)
        }
        if p.scratches > 0, let s = Specks.image(.scratches) {
            img = overlay(s, on: img, amount: p.scratches)
        }
        if p.vignette > 0 {
            img = img.applyingFilter("CIVignetteEffect", parameters: [
                kCIInputCenterKey: CIVector(x: e.midX, y: e.midY),
                kCIInputRadiusKey: hypot(e.width, e.height) * 0.45,
                kCIInputIntensityKey: p.vignette * 1.2,
                "inputFalloff": 0.6
            ])
        }
        if p.grain > 0, let noise = CIFilter(name: "CIRandomGenerator")?.outputImage {
            // Feines, einfarbiges Korn: Rauschen um 0 zentriert, Alpha 0, dann addiert.
            // Stärker in den Mitteltönen, wie bei echtem Film.
            let k = max(1, m / 1600)
            let a = p.grain * 0.14
            let grain = noise
                .transformed(by: CGAffineTransform(scaleX: k, y: k))
                .applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: a, y: 0, z: 0, w: 0),
                    "inputGVector": CIVector(x: a, y: 0, z: 0, w: 0),
                    "inputBVector": CIVector(x: a, y: 0, z: 0, w: 0),
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                    "inputBiasVector": CIVector(x: -a / 2, y: -a / 2, z: -a / 2, w: 0)
                ])
                .applyingGaussianBlur(sigma: 0.45 * k)
                .cropped(to: e)
            img = grain.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: img])
        }
        return img
    }

    static func toneCurve(_ img: CIImage, _ pts: [(Double, Double)]) -> CIImage {
        img.applyingFilter("CIToneCurve", parameters: [
            "inputPoint0": CIVector(x: pts[0].0, y: pts[0].1),
            "inputPoint1": CIVector(x: pts[1].0, y: pts[1].1),
            "inputPoint2": CIVector(x: pts[2].0, y: pts[2].1),
            "inputPoint3": CIVector(x: pts[3].0, y: pts[3].1),
            "inputPoint4": CIVector(x: pts[4].0, y: pts[4].1)
        ])
    }

    static func scale(_ img: CIImage, r: Double, g: Double, b: Double) -> CIImage {
        img.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: r, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: g, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: b, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)
        ])
    }

    static func overlay(_ layer: CIImage, on img: CIImage, amount: Double) -> CIImage {
        let e = img.extent
        let l = layer.extent
        let fitted = layer
            .transformed(by: CGAffineTransform(scaleX: e.width / l.width, y: e.height / l.height))
            .transformed(by: CGAffineTransform(translationX: e.minX, y: e.minY))
            .applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: amount)])
        return fitted.applyingFilter("CISourceOverCompositing", parameters: [kCIInputBackgroundImageKey: img])
    }

    /// Dreht das Bild virtuell um die Querachse zurück, bis senkrechte Linien parallel stehen
    static func keystone(_ img: CIImage, pitchDeg: Double, fovDeg: Double, zoom: Double) -> CIImage {
        let e = img.extent
        let w = Double(e.width), h = Double(e.height)
        let f = (h / 2) * max(1, zoom) / tan(fovDeg * .pi / 360)
        let a = -pitchDeg * .pi / 180
        func map(_ x: Double, _ y: Double) -> CGPoint {
            let u = x - w / 2, v = y - h / 2
            let y2 = v * cos(a) - f * sin(a)
            let z2 = v * sin(a) + f * cos(a)
            return CGPoint(x: f * u / z2 + w / 2, y: f * y2 / z2 + h / 2)
        }
        let tl = map(0, h), tr = map(w, h), bl = map(0, 0), br = map(w, 0)
        let out = img.applyingFilter("CIPerspectiveTransform", parameters: [
            "inputTopLeft": CIVector(cgPoint: tl), "inputTopRight": CIVector(cgPoint: tr),
            "inputBottomLeft": CIVector(cgPoint: bl), "inputBottomRight": CIVector(cgPoint: br)
        ])
        let left = max(tl.x, bl.x), right = min(tr.x, br.x)
        let bottom = max(bl.y, br.y), top = min(tl.y, tr.y)
        guard right > left, top > bottom else { return img }
        var rw = right - left, rh = top - bottom
        let aspect = e.width / e.height
        if rw / rh > aspect { rw = rh * aspect } else { rh = rw / aspect }
        let inner = CGRect(x: (left + right - rw) / 2, y: (bottom + top - rh) / 2, width: rw, height: rh)
        let k = e.width / rw
        return Composer.origin(out.cropped(to: inner)).transformed(by: CGAffineTransform(scaleX: k, y: k))
    }
}

/// Staub und Kratzer, einmal mit festem Zufall gezeichnet
enum Specks {
    enum Kind { case dust, scratches }
    private static var cache: [Bool: CIImage] = [:]
    private static let lock = NSLock()

    static func image(_ kind: Kind) -> CIImage? {
        let key = kind == .dust
        lock.lock(); defer { lock.unlock() }
        if let c = cache[key] { return c }
        let size = CGSize(width: 1024, height: 1024)
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        fmt.opaque = false
        var seed: UInt64 = key ? 7 : 13
        func rnd() -> CGFloat {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat(seed >> 33) / CGFloat(UInt32.max >> 1)
        }
        let ui = UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
            let c = ctx.cgContext
            c.setFillColor(UIColor(white: 1, alpha: 0.85).cgColor)
            c.setStrokeColor(UIColor(white: 1, alpha: 0.7).cgColor)
            if key {
                for _ in 0..<140 {
                    let r = 0.6 + rnd() * 2.2
                    c.fillEllipse(in: CGRect(x: rnd() * 1024, y: rnd() * 1024, width: r, height: r))
                }
                c.setLineWidth(1)
                for _ in 0..<14 {
                    let x = rnd() * 1024, y = rnd() * 1024
                    c.move(to: CGPoint(x: x, y: y))
                    c.addCurve(to: CGPoint(x: x + rnd() * 30 - 15, y: y + rnd() * 30 - 15),
                               control1: CGPoint(x: x + rnd() * 20 - 10, y: y + rnd() * 20),
                               control2: CGPoint(x: x + rnd() * 20, y: y + rnd() * 20 - 10))
                    c.strokePath()
                }
            } else {
                for _ in 0..<9 {
                    let x = rnd() * 1024
                    c.setLineWidth(0.6 + rnd())
                    c.move(to: CGPoint(x: x, y: rnd() * 300))
                    c.addLine(to: CGPoint(x: x + rnd() * 6 - 3, y: 400 + rnd() * 624))
                    c.strokePath()
                }
            }
        }
        guard let cg = ui.cgImage else { return nil }
        let img = CIImage(cgImage: cg)
        cache[key] = img
        return img
    }
}

/// Rahmen und Datumsstempel um das fertige Bild
enum FrameComposer {
    static func compose(_ photo: CGImage, _ p: EditParams) -> CGImage {
        let w = CGFloat(photo.width), h = CGFloat(photo.height), m = min(w, h)
        var top: CGFloat = 0, side: CGFloat = 0, bottom: CGFloat = 0
        var bg = UIColor.white
        switch p.frame {
        case .plain: break
        case .white: top = m * 0.045; side = top; bottom = top
        case .paper: top = m * 0.06; side = top; bottom = m * 0.22; bg = UIColor(red: 0.957, green: 0.937, blue: 0.902, alpha: 1)
        case .black: top = m * 0.035; side = top; bottom = top; bg = .black
        case .negative: top = m * 0.13; side = m * 0.025; bottom = top; bg = UIColor(white: 0.06, alpha: 1)
        case .specs: top = m * 0.045; side = top; bottom = m * 0.17
        case .instant: top = m * 0.055; side = top; bottom = m * 0.26; bg = UIColor(red: 0.973, green: 0.965, blue: 0.945, alpha: 1)
        }
        let caption = (p.caption ?? "").trimmingCharacters(in: .whitespaces)
        if p.frame == .white && !caption.isEmpty { bottom = m * 0.16 }
        if p.frame == .plain && !p.dateStamp { return photo }

        let size = CGSize(width: w + side * 2, height: h + top + bottom)
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        fmt.opaque = true
        let ui = UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
            let c = ctx.cgContext
            bg.setFill()
            c.fill(CGRect(origin: .zero, size: size))
            let photoRect = CGRect(x: side, y: top, width: w, height: h)
            UIImage(cgImage: photo).draw(in: photoRect)

            if p.dateStamp {
                let f = DateFormatter()
                f.dateFormat = "''yy MM dd"
                let text = f.string(from: p.info.date)
                let size = m * 0.038
                let color = UIColor(red: 1, green: 0.56, blue: 0.18, alpha: 0.92)
                let shadow = NSShadow()
                shadow.shadowColor = color.withAlphaComponent(0.6)
                shadow.shadowBlurRadius = m * 0.008
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.monospacedDigitSystemFont(ofSize: size, weight: .medium),
                    .foregroundColor: color, .shadow: shadow
                ]
                let s = NSAttributedString(string: text, attributes: attrs)
                let b = s.size()
                s.draw(at: CGPoint(x: photoRect.maxX - b.width - m * 0.045, y: photoRect.maxY - b.height - m * 0.04))
            }

            switch p.frame {
            case .negative:
                let hole = CGSize(width: m * 0.032, height: m * 0.05)
                let step = m * 0.075
                UIColor(white: 0.86, alpha: 1).setFill()
                var x = side + step * 0.3
                while x + hole.width < size.width - side {
                    for y in [top * 0.28, size.height - top * 0.28 - hole.height] {
                        UIBezierPath(roundedRect: CGRect(x: x, y: y, width: hole.width, height: hole.height), cornerRadius: hole.width * 0.2).fill()
                    }
                    x += step
                }
                let label: [NSAttributedString.Key: Any] = [
                    .font: UIFont.monospacedSystemFont(ofSize: m * 0.026, weight: .medium),
                    .foregroundColor: UIColor(red: 0.95, green: 0.6, blue: 0.2, alpha: 1)
                ]
                NSAttributedString(string: "LARPCAM 400", attributes: label).draw(at: CGPoint(x: side + m * 0.04, y: top - m * 0.042))
                NSAttributedString(string: "12  ▸ 12A", attributes: label).draw(at: CGPoint(x: size.width - side - m * 0.22, y: top + h + m * 0.012))
            case .specs:
                let main: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: m * 0.03, weight: .medium),
                    .foregroundColor: UIColor(white: 0.12, alpha: 1)
                ]
                let sub: [NSAttributedString.Key: Any] = [
                    .font: UIFont.monospacedDigitSystemFont(ofSize: m * 0.024, weight: .regular),
                    .foregroundColor: UIColor(white: 0.45, alpha: 1)
                ]
                let y = top + h + (bottom - m * 0.075) / 2
                NSAttributedString(string: p.info.device + "  ·  LarpCam", attributes: main).draw(at: CGPoint(x: side, y: y))
                let rest = [p.info.focal, p.info.aperture, p.info.shutter, p.info.iso].compactMap { $0 }.joined(separator: "   ")
                NSAttributedString(string: rest, attributes: sub).draw(at: CGPoint(x: side, y: y + m * 0.042))
                let df = DateFormatter()
                df.dateFormat = "dd.MM.yyyy"
                let ds = NSAttributedString(string: df.string(from: p.info.date), attributes: sub)
                ds.draw(at: CGPoint(x: size.width - side - ds.size().width, y: y + m * 0.042))
            default:
                break
            }

            if !caption.isEmpty && [.paper, .instant, .white].contains(p.frame) {
                let style = CaptionStyle(rawValue: UserDefaults.standard.string(forKey: "captionStyle") ?? "") ?? .editorial
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: style.uiFont(m * 0.07),
                    .foregroundColor: UIColor(red: 0.10, green: 0.09, blue: 0.08, alpha: 1)
                ]
                let s = NSAttributedString(string: caption, attributes: attrs)
                let b = s.size()
                let k = min(1, (size.width - side * 4) / max(b.width, 1))
                c.saveGState()
                let x = (size.width - b.width * k) / 2
                let y = top + h + (bottom - b.height * k) / 2
                c.translateBy(x: x, y: y)
                c.scaleBy(x: k, y: k)
                s.draw(at: .zero)
                c.restoreGState()
            }
        }
        return ui.cgImage ?? photo
    }

    /// Hochformat 9:16 für TikTok und Reels: Foto mittig auf seiner eigenen, unscharfen Fläche,
    /// darunter optional „Shot on LarpCam“
    static func story(_ photo: CGImage, watermark: Bool) -> CGImage {
        let size = CGSize(width: 1080, height: 1920)
        let src = CIImage(cgImage: photo)
        let e = src.extent
        let k = max(size.width / e.width, size.height / e.height)
        let bg = src.transformed(by: CGAffineTransform(scaleX: k, y: k))
            .transformed(by: CGAffineTransform(translationX: (size.width - e.width * k) / 2, y: (size.height - e.height * k) / 2))
            .clampedToExtent()
            .applyingGaussianBlur(sigma: 60)
            // abdunkeln durch Belichtung: Abziehen färbt dunkle Stellen und macht harte Ränder
            .applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: -1.1])
            .cropped(to: CGRect(origin: .zero, size: size))
        let bgCG = Composer.ctx.createCGImage(bg, from: CGRect(origin: .zero, size: size))
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        fmt.opaque = true
        let ui = UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
            UIColor.black.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            if let bgCG { UIImage(cgImage: bgCG).draw(in: CGRect(origin: .zero, size: size)) }
            let maxW = size.width - 120, maxH = size.height - 420
            let s = min(maxW / e.width, maxH / e.height)
            let w = e.width * s, h = e.height * s
            let r = CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2 - 40, width: w, height: h)
            let path = UIBezierPath(roundedRect: r, cornerRadius: 28)
            ctx.cgContext.saveGState()
            path.addClip()
            UIImage(cgImage: photo).draw(in: r)
            ctx.cgContext.restoreGState()
            if watermark {
                let label = NSAttributedString(string: "Shot on LarpCam", attributes: [
                    .font: UIFont.systemFont(ofSize: 34, weight: .semibold),
                    .foregroundColor: UIColor(white: 1, alpha: 0.9)
                ])
                let ls = label.size()
                let mark: CGFloat = 40, gap: CGFloat = 14
                let total = mark + gap + ls.width
                let x0 = (size.width - total) / 2, y0 = r.maxY + 70
                // Zeichen: gelbe Eckwinkel und weißer Punkt
                let c = ctx.cgContext
                c.setStrokeColor(UIColor(red: 1, green: 0.839, blue: 0.039, alpha: 1).cgColor)
                c.setLineWidth(5)
                c.setLineCap(.round)
                let mr = CGRect(x: x0, y: y0, width: mark, height: mark), l: CGFloat = 12
                for (a, dx, dy) in [(CGPoint(x: mr.minX, y: mr.minY), 1.0, 1.0), (CGPoint(x: mr.maxX, y: mr.minY), -1.0, 1.0),
                                    (CGPoint(x: mr.minX, y: mr.maxY), 1.0, -1.0), (CGPoint(x: mr.maxX, y: mr.maxY), -1.0, -1.0)] {
                    c.move(to: CGPoint(x: a.x, y: a.y + dy * l))
                    c.addLine(to: a)
                    c.addLine(to: CGPoint(x: a.x + dx * l, y: a.y))
                }
                c.strokePath()
                UIColor(white: 0.96, alpha: 1).setFill()
                c.fillEllipse(in: CGRect(x: mr.minX + mark * 2 / 3 - 5, y: mr.minY + mark / 3 - 5, width: 10, height: 10))
                label.draw(at: CGPoint(x: x0 + mark + gap, y: y0 + (mark - ls.height) / 2))
            }
        }
        return ui.cgImage ?? photo
    }
}
