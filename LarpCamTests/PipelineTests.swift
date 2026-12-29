import XCTest
import AVFoundation
import CoreImage
import UIKit
import SwiftUI
@testable import LarpCam

/// Prüft die Bildbearbeitung ohne Kamera im Simulator: Editor, Looks, LUTs, KI-Modelle.
final class PipelineTests: XCTestCase {

    /// Testbild: Verlauf als Himmel, Boden, Kreis als Motiv, kleines Quadrat als Störer
    static func sample(_ w: CGFloat = 1200, _ h: CGFloat = 900) -> UIImage {
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: fmt).image { ctx in
            let c = ctx.cgContext
            let colors = [UIColor(red: 0.35, green: 0.6, blue: 0.95, alpha: 1).cgColor, UIColor(red: 0.85, green: 0.9, blue: 1, alpha: 1).cgColor] as CFArray
            let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
            c.drawLinearGradient(g, start: .zero, end: CGPoint(x: 0, y: h * 0.6), options: [])
            UIColor(red: 0.3, green: 0.45, blue: 0.2, alpha: 1).setFill()
            c.fill(CGRect(x: 0, y: h * 0.6, width: w, height: h * 0.4))
            UIColor(red: 0.85, green: 0.35, blue: 0.25, alpha: 1).setFill()
            c.fillEllipse(in: CGRect(x: w * 0.35, y: h * 0.3, width: w * 0.3, height: w * 0.3))
            UIColor.black.setFill()
            c.fill(CGRect(x: w * 0.1, y: h * 0.15, width: 60, height: 60))
        }
    }

    static func stats(_ img: CIImage) -> (mean: Float, r: Float, g: Float, b: Float) {
        let e = img.extent
        let o = img.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: e)])
        var px = [Float](repeating: 0, count: 4)
        Composer.ctx.render(o, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBAf, colorSpace: nil)
        return ((px[0] + px[1] + px[2]) / 3, px[0], px[1], px[2])
    }

    func testEditorRendersAndReactsToEdits() throws {
        let data = try XCTUnwrap(PipelineTests.sample().jpegData(compressionQuality: 0.9))
        let item = LibraryStore.shared.add(original: data, raw: false, processed: nil, params: EditParams(), ext: "jpg")
        let m = EditorModel(item: item)
        m.load()
        let deadline = Date().addingTimeInterval(60)
        while m.preview == nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        let first = try XCTUnwrap(m.preview?.cgImage, "Editor zeigt kein Bild")
        let a = PipelineTests.stats(CIImage(cgImage: first))
        print("EDITOR start", a)
        XCTAssertGreaterThan(a.mean, 0.05, "Vorschau ist schwarz")

        m.params.exposure = 0.8
        m.params.apply(.warm)
        m.render()
        var changed = false
        let d2 = Date().addingTimeInterval(30)
        while Date() < d2 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            if let p = m.preview?.cgImage, p !== first { changed = true; break }
        }
        XCTAssertTrue(changed, "Vorschau ändert sich nach Bearbeitung nicht")
        if let p = m.preview?.cgImage {
            let b = PipelineTests.stats(CIImage(cgImage: p))
            print("EDITOR nach Belichtung", b)
            XCTAssertGreaterThan(b.mean, a.mean, "Belichtung wirkt nicht")
        }
        LibraryStore.shared.delete(m.item)
    }

    func testLooksAndLUTs() throws {
        let img = CIImage(image: PipelineTests.sample())!
        var p = EditParams()
        p.auto = false
        let base = PipelineTests.stats(Develop.tone(img, p, auto: []))
        for l in FilmLook.allCases {
            var q = p; q.apply(l)
            let s = PipelineTests.stats(Develop.tone(img, q, auto: []))
            print("LOOK", l.rawValue, s)
            XCTAssertGreaterThan(s.mean, 0.05, "Look \(l.rawValue) macht das Bild schwarz")
        }
        let luts = LUTStore.shared.all.prefix(5)
        XCTAssertFalse(luts.isEmpty, "Keine LUTs im Bundle")
        for l in luts {
            var q = p; q.lut = l.id
            let s = PipelineTests.stats(Develop.tone(img, q, auto: []))
            print("LUT", l.name, s)
            XCTAssertGreaterThan(s.mean, 0.05)
            XCTAssertNotEqual(s.mean, base.mean, accuracy: 0.0001)
        }
    }

    func testRemoveWithLaMa() throws {
        XCTAssertTrue(ModelKit.shared.available(.lama), "LaMa fehlt im Bundle")
        let img = CIImage(image: PipelineTests.sample())!
        var p = EditParams()
        // Strich über das schwarze Quadrat (oben links, Koordinaten oben links normalisiert)
        p.strokes = [Stroke(points: [CGPoint(x: 0.1, y: 0.2), CGPoint(x: 0.16, y: 0.2), CGPoint(x: 0.13, y: 0.22)], radius: 0.05)]
        ModelKit.debug = true
        if let mk = AITools.strokeMask(p.strokes, size: img.extent.size) {
            print("PROBE strokeMask", mk.extent, "bounds", ModelKit.maskBounds(mk) as Any, "stats", PipelineTests.stats(mk))
        }
        let t = Date()
        let out = AITools.apply(img, p, masks: nil)
        print("LAMA Zeit", Date().timeIntervalSince(t))
        // Bereich des Quadrats: in Core-Image-Koordinaten unten links
        let e = img.extent
        let square = CGRect(x: e.width * 0.1 + 10, y: e.height - e.height * 0.15 - 50, width: 40, height: 40)
        let before = PipelineTests.stats(img.cropped(to: square))
        let after = PipelineTests.stats(out.cropped(to: square))
        let whole = PipelineTests.stats(out)
        print("LAMA vorher", before, "nachher", after, "ganz", whole)
        XCTAssertGreaterThan(after.mean, before.mean + 0.2, "Quadrat wurde nicht entfernt")
        XCTAssertGreaterThan(whole.mean, 0.2)
    }

    func testUpscaleWithESRGAN() throws {
        XCTAssertTrue(ModelKit.shared.available(.esrgan), "Real-ESRGAN fehlt im Bundle")
        let img = CIImage(image: PipelineTests.sample(300, 225))!
        let t = Date()
        let out = try XCTUnwrap(ModelKit.shared.upscale(img), "Hochrechnen liefert nichts")
        print("ESRGAN Zeit", Date().timeIntervalSince(t), "Größe", out.extent)
        XCTAssertEqual(out.extent.width, 1200, accuracy: 4)
        let a = PipelineTests.stats(img), b = PipelineTests.stats(out)
        print("ESRGAN vorher", a, "nachher", b)
        XCTAssertEqual(a.mean, b.mean, accuracy: 0.12, "Farben nach dem Hochrechnen falsch")
    }

    func testDepthAndPortraitBlur() throws {
        XCTAssertTrue(ModelKit.shared.available(.depth), "Depth fehlt im Bundle")
        let img = CIImage(image: PipelineTests.sample())!
        let d = try XCTUnwrap(ModelKit.shared.depth(img), "Keine Tiefe")
        let top = PipelineTests.stats(d.cropped(to: CGRect(x: 0, y: d.extent.height * 0.85, width: d.extent.width, height: d.extent.height * 0.15)))
        let bottom = PipelineTests.stats(d.cropped(to: CGRect(x: 0, y: 0, width: d.extent.width, height: d.extent.height * 0.15)))
        print("DEPTH oben", top, "unten", bottom, "Größe", d.extent)
        XCTAssertEqual(d.extent.size, img.extent.size)
        let masks = AITools.masks(for: img)
        print("MASKS person", masks.person != nil, "instances", masks.instances, "sky", masks.sky != nil, "depth", masks.depth != nil)
        var p = EditParams()
        p.aiBlur = 1
        let out = AITools.apply(img, p, masks: masks)
        XCTAssertGreaterThan(PipelineTests.stats(out).mean, 0.1)
    }

    func testMerges() throws {
        let a = CIImage(image: PipelineTests.sample())!
        let b = a.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 8]).cropped(to: a.extent)
        let stack = try XCTUnwrap(Merge.focusStack([b, a]))
        print("STACK", PipelineTests.stats(stack))
        let fuse = try XCTUnwrap(Merge.exposureFuse([a.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: -1]), a, a.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: 1])]))
        print("FUSE", PipelineTests.stats(fuse))
        XCTAssertNotNil(Merge.jpeg(fuse))
        let planet = AITools.planet(a)
        print("PLANET", PipelineTests.stats(planet), planet.extent)
        XCTAssertEqual(planet.extent, a.extent)
    }
}

import CoreML

final class LaMaProbe: XCTestCase {
    /// Direkt am Modell: welche Maskenwerte und Farbbereiche erwartet LaMa?
    func testProbe() throws {
        let m = try XCTUnwrap(ModelKit.shared.model(.lama))
        let side = 512
        // Bild: grau mit schwarzem Quadrat in der Mitte
        let img = CIImage(color: CIColor(red: 0.5, green: 0.6, blue: 0.8)).cropped(to: CGRect(x: 0, y: 0, width: side, height: side))
        let sq = CIImage(color: .black).cropped(to: CGRect(x: 216, y: 216, width: 80, height: 80))
        let input = sq.composited(over: img)
        let maskImg = CIImage(color: .white).cropped(to: CGRect(x: 196, y: 196, width: 120, height: 120))
            .composited(over: CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: side, height: side)))
        let d = m.modelDescription
        for (k, v) in d.inputDescriptionsByName { print("PROBE in", k, v.multiArrayConstraint?.shape ?? [], v.type.rawValue) }
        for (k, v) in d.outputDescriptionsByName { print("PROBE out", k, v.multiArrayConstraint?.shape ?? [], v.type.rawValue) }
        guard d.inputDescriptionsByName["image"]?.multiArrayConstraint != nil, d.inputDescriptionsByName["mask"] != nil else {
            print("PROBE anderes Format, nur Gesamtweg")
            return
        }
        let fi = try XCTUnwrap(ModelKit.feature(d.inputDescriptionsByName["image"]!, input, gray: false))
        for scale in [1.0, 255.0] {
            let fm = try XCTUnwrap(ModelKit.feature(d.inputDescriptionsByName["mask"]!, maskImg, gray: true))
            let arr = fm.multiArrayValue!
            var sum = 0.0
            let p = arr.dataPointer.bindMemory(to: Float.self, capacity: arr.count)
            for i in 0..<arr.count { p[i] = p[i] * Float(scale); sum += Double(p[i]) }
            let ia = fi.multiArrayValue!
            let ip = ia.dataPointer.bindMemory(to: Float.self, capacity: ia.count)
            var lo: Float = 9, hi: Float = -9
            for i in 0..<ia.count { lo = min(lo, ip[i]); hi = max(hi, ip[i]) }
            let out = try m.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": fi, "mask": fm]))
            let o = out.featureValue(for: d.outputDescriptionsByName.keys.first!)!.multiArrayValue!
            let op = o.dataPointer.bindMemory(to: Float.self, capacity: o.count)
            var olo: Float = 1e9, ohi: Float = -1e9
            for i in 0..<o.count { olo = min(olo, op[i]); ohi = max(ohi, op[i]) }
            // Mitte des Quadrats, Kanal 0
            let st = o.strides.map(\.intValue)
            let center = op[256 * st[2] + 256 * st[3]]
            let corner = op[20 * st[2] + 20 * st[3]]
            print("PROBE scale", scale, "maskSum", sum, "imgRange", lo, hi, "outRange", olo, ohi, "center", center, "corner", corner)
            let ci = try XCTUnwrap(ModelKit.image(out.featureValue(for: d.outputDescriptionsByName.keys.first!)!, normalize: false))
            print("PROBE ci center", PipelineTests.stats(ci.cropped(to: CGRect(x: 236, y: 236, width: 40, height: 40))), "corner", PipelineTests.stats(ci.cropped(to: CGRect(x: 0, y: 0, width: 40, height: 40))))
        }
        // Asymmetrisch: Quadrat oben links (Core Image: y hoch), Maske darüber
        do {
            let sq2 = CIImage(color: .black).cropped(to: CGRect(x: 60, y: 380, width: 60, height: 60)).composited(over: img)
            let mk2 = CIImage(color: .white).cropped(to: CGRect(x: 40, y: 360, width: 100, height: 100))
                .composited(over: CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: side, height: side)))
            let a = try XCTUnwrap(ModelKit.feature(d.inputDescriptionsByName["image"]!, sq2, gray: false))
            let b = try XCTUnwrap(ModelKit.feature(d.inputDescriptionsByName["mask"]!, mk2, gray: true))
            let ia = a.multiArrayValue!, ma = b.multiArrayValue!
            let ip = ia.dataPointer.bindMemory(to: Float.self, capacity: ia.count)
            let mp = ma.dataPointer.bindMemory(to: Float.self, capacity: ma.count)
            // Zeile 100 von oben, Spalte 90: dort sollte das Quadrat liegen
            print("PROBE2 in img top(100,90)", ip[100 * 512 + 90], "bottom(411,90)", ip[411 * 512 + 90], "mask top", mp[100 * 512 + 90], "mask bottom", mp[411 * 512 + 90])
            let o = try m.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": a, "mask": b]))
            let ov = o.featureValue(for: d.outputDescriptionsByName.keys.first!)!
            let op = ov.multiArrayValue!.dataPointer.bindMemory(to: Float.self, capacity: ov.multiArrayValue!.count)
            print("PROBE2 out top", op[100 * 512 + 90], "bottom", op[411 * 512 + 90])
            let ci = try XCTUnwrap(ModelKit.image(ov, normalize: false))
            print("PROBE2 ci at square", PipelineTests.stats(ci.cropped(to: CGRect(x: 70, y: 390, width: 40, height: 40))), "mirrored", PipelineTests.stats(ci.cropped(to: CGRect(x: 70, y: 82, width: 40, height: 40))))
        }
        // Gesamter Weg über ModelKit
        let big = CIImage(color: CIColor(red: 0.5, green: 0.6, blue: 0.8)).cropped(to: CGRect(x: 0, y: 0, width: 1200, height: 900))
        let bigIn = CIImage(color: .black).cropped(to: CGRect(x: 500, y: 400, width: 80, height: 80)).composited(over: big)
        let bigMask = CIImage(color: .white).cropped(to: CGRect(x: 480, y: 380, width: 120, height: 120))
            .composited(over: CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 1200, height: 900)))
        print("PROBE bounds", ModelKit.maskBounds(bigMask) as Any)
        let r = try XCTUnwrap(ModelKit.shared.inpaint(bigIn, mask: bigMask, key: "probe"))
        print("PROBE full center", PipelineTests.stats(r.cropped(to: CGRect(x: 520, y: 420, width: 40, height: 40))), "extent", r.extent)
    }
}

import AVFoundation

final class VideoTests: XCTestCase {
    func testRecorderWritesClipWithFXAndSlowmo() throws {
        let fx = VideoFX()
        fx.setGrade(Grade(recipe: "Honig"))
        fx.bars = true
        fx.follow = true
        fx.setSubject(CGRect(x: 0.6, y: 0.3, width: 0.2, height: 0.2))
        let base = CIImage(image: PipelineTests.sample(540, 960))!
        for scale in [1.0, 4.0] {
            let rec = VideoRecorder(quality: VideoQuality(width: 960, height: 540, fps: 30), timeScale: scale, audio: false)
            rec.waits = true
            rec.turn = scale > 1 ? -1 : 0
            for i in 0..<30 {
                fx.stepFollow(fps: 30)
                let img = fx.process(base, look: true, following: true)
                XCTAssertEqual(img.extent.size, base.extent.size)
                rec.append(img, at: CMTime(value: CMTimeValue(i), timescale: 30))
                Thread.sleep(forTimeInterval: 0.01)
            }
            let done = expectation(description: "fertig")
            var out: URL?
            rec.finish { url in out = url; done.fulfill() }
            wait(for: [done], timeout: 30)
            let url = try XCTUnwrap(out, "Kein Clip geschrieben")
            let asset = AVURLAsset(url: url)
            let dur = asset.duration.seconds
            print("VIDEO scale", scale, "Dauer", dur, "Größe", (try? Data(contentsOf: url).count) ?? 0)
            XCTAssertGreaterThan(dur, 0.8 * scale)
            // quer gefilmt: Breite und Höhe tauschen beim Abspielen
            if let t = asset.tracks(withMediaType: .video).first {
                let r = CGRect(origin: .zero, size: t.naturalSize).applying(t.preferredTransform)
                print("VIDEO abgespielt", r.width, r.height)
                XCTAssertEqual(r.width > r.height, scale > 1)
            }
        }
    }
}

/// Halterichtung, feste Puffer, Querformat und Aufnahmedaten
final class CoreTests: XCTestCase {
    func testHeldMapsThereAndBack() {
        let r = CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.5)
        for q in [-1, 0, 1] {
            let b = Held.toFinder(Held.toUpright(r, q), q)
            for (x, y) in [(b.minX, r.minX), (b.minY, r.minY), (b.width, r.width), (b.height, r.height)] { XCTAssertEqual(x, y, accuracy: 1e-9) }
        }
    }

    /// Rahmen und Bild müssen sich gleich drehen: ein heller Fleck bleibt in seinem Rahmen
    func testHeldImageAndRectAgree() {
        let base = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 300, height: 400))
        // oben links normalisiert: x 0,1–0,3, y 0,1–0,2
        let box = CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.1)
        let img = CIImage(color: .white).cropped(to: CGRect(x: 30, y: 320, width: 60, height: 40)).composited(over: base)
        for q in [-1, 0, 1] {
            let up = Held.upright(img, q)
            XCTAssertEqual(up.extent.width > up.extent.height, q != 0)
            let m = PipelineTests.stats(Composer.crop(up, Held.toUpright(box, q))).mean
            XCTAssertGreaterThan(m, 0.95, "Drehung \(q)")
        }
    }

    func testFixedKeepsImage() {
        let src = CIImage(image: PipelineTests.sample(1200, 1600))!
        let f = Composer.fixed(src, maxSide: 512)
        XCTAssertEqual(max(f.extent.width, f.extent.height), 512, accuracy: 1)
        XCTAssertEqual(PipelineTests.stats(f).mean, PipelineTests.stats(src).mean, accuracy: 0.02)
        let b = Composer.baked(f)
        XCTAssertEqual(PipelineTests.stats(b).mean, PipelineTests.stats(src).mean, accuracy: 0.02)
    }

    func testLandscapeKeepsAspect() {
        var p = EditParams()
        p.aspect = .r9x16
        let wide = CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 1600, height: 1200))
        let g = Develop.geometry(wide, p).extent
        XCTAssertEqual(g.width / g.height, 16.0 / 9.0, accuracy: 0.02)
        let tall = CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 1200, height: 1600))
        let t = Develop.geometry(tall, p).extent
        XCTAssertEqual(t.width / t.height, 9.0 / 16.0, accuracy: 0.02)
    }

    func testExportKeepsMetadata() throws {
        // JPEG mit Aufnahmedaten in die Bibliothek legen und fertig entwickelt wieder auslesen
        let cg = try XCTUnwrap(PipelineTests.sample().cgImage)
        let raw = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(raw, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cg, ["{Exif}": ["ExposureTime": 0.01, "FNumber": 1.8] as [String: Any], "{TIFF}": ["Model": "Testkamera"] as [String: Any]] as [String: Any] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        let item = LibraryStore.shared.add(original: raw as Data, raw: false, processed: nil, params: EditParams(), ext: "jpg")
        defer { LibraryStore.shared.delete(item) }
        let data = try XCTUnwrap(LibraryStore.shared.encode(cg, for: item))
        let props = try XCTUnwrap(CIImage(data: data)?.properties)
        XCTAssertEqual((props["{TIFF}"] as? [String: Any])?["Model"] as? String, "Testkamera")
        XCTAssertEqual((props["{Exif}"] as? [String: Any])?["FNumber"] as? Double ?? 0, 1.8, accuracy: 0.01)
    }

    func testSpeed() {
        var p = EditParams()
        p.look = .warm; p.vibrance = 0.123; p.temperature = 0.1
        var t = CACurrentMediaTime()
        _ = ColorEngine.cube(p)
        print("DEV Farbwürfel \(Int((CACurrentMediaTime() - t) * 1000)) ms")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("gross.jpg")
        try? PipelineTests.sample(4000, 6000).jpegData(compressionQuality: 0.9)?.write(to: file)
        let big = CIImage(contentsOf: file)!
        let lazyProxy = Composer.downscaled(big, maxSide: 1600), baked = Composer.baked(lazyProxy)
        for (name, img) in [("bisher", lazyProxy), ("fest", baked)] {
            _ = Composer.ctx.createCGImage(Develop.tone(img, p, auto: []), from: img.extent)
            t = CACurrentMediaTime()
            for i in 0..<5 {
                p.exposure = Double(i) * 0.05
                _ = Composer.ctx.createCGImage(Develop.tone(img, p, auto: []), from: img.extent)
            }
            print("DEV Vorschau \(name): \(Int((CACurrentMediaTime() - t) * 200)) ms je Bild")
        }
    }
}

final class CreativeTests: XCTestCase {
    /// Kleiner Testclip aus dem Testbild, leicht wandernd
    func makeClip(seconds: Int, ramp: Bool = false) throws -> URL {
        let base = CIImage(image: PipelineTests.sample(540, 960))!
        let rec = VideoRecorder(quality: VideoQuality(width: 960, height: 540, fps: 30), audio: false, ramp: ramp)
        rec.waits = true
        for i in 0..<(seconds * 30) {
            if ramp { rec.slow = i > 15 && i < 30 }
            let img = base.transformed(by: CGAffineTransform(translationX: CGFloat(i % 20), y: 0)).cropped(to: base.extent)
            rec.append(img, at: CMTime(value: CMTimeValue(i), timescale: 30))
            Thread.sleep(forTimeInterval: 0.005)
        }
        let done = expectation(description: "clip")
        var out: URL?
        print("VIDEO makeClip ramp", ramp, "lastTime", rec.duration)
        rec.finish { out = $0; done.fulfill() }
        wait(for: [done], timeout: 30)
        return try XCTUnwrap(out)
    }

    func testSpeedRampMakesClipLonger() throws {
        let u = try makeClip(seconds: 2, ramp: true)
        let d = AVURLAsset(url: u).duration.seconds
        print("VIDEO ramp Dauer", d)
        XCTAssertGreaterThan(d, 2.5)
    }

    func testAutoEditAndConcat() async throws {
        let a = try makeClip(seconds: 3), b = try makeClip(seconds: 3)
        let out = await ClipEditor.autoEdit([a, b], music: nil, tempo: .medium, length: 4) { _ in }
        let url = try XCTUnwrap(out, "Auto-Edit liefert nichts")
        let asset = AVURLAsset(url: url)
        let d = try await asset.load(.duration).seconds
        let size = try await asset.loadTracks(withMediaType: .video).first?.load(.naturalSize)
        print("VIDEO autoedit Dauer", d, "Größe", size as Any)
        XCTAssertGreaterThan(d, 1)
        XCTAssertEqual(size?.width ?? 0, 1080, accuracy: 2)
        let c = await ClipEditor.concat([a, b])
        let cd = try await AVURLAsset(url: try XCTUnwrap(c)).load(.duration).seconds
        print("VIDEO concat Dauer", cd)
        XCTAssertEqual(cd, 6, accuracy: 0.5)
    }

    func testBeatDetection() async throws {
        // Klick-Spur mit 120 BPM
        let rate = 44_100.0
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("beat.caf")
        try? FileManager.default.removeItem(at: url)
        let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let file = try AVAudioFile(forWriting: url, settings: fmt.settings)
        let frames = AVAudioFrameCount(rate * 12)
        let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frames)!
        buf.frameLength = frames
        let p = buf.floatChannelData![0]
        for i in 0..<Int(frames) {
            let t = Double(i) / rate
            let phase = (t - 0.1).truncatingRemainder(dividingBy: 0.5)
            p[i] = t >= 0.1 && phase < 0.03 ? Float(sin(t * 2 * .pi * 1000) * exp(-phase * 80)) : 0
        }
        try file.write(from: buf)
        let b = try await XCTUnwrapAsync(await ClipEditor.beats(url))
        print("VIDEO beat", b)
        XCTAssertEqual(b.period, 0.5, accuracy: 0.03)
    }

    func XCTUnwrapAsync<T>(_ v: T?) async throws -> T { try XCTUnwrap(v) }

    func testClones() throws {
        let a = CIImage(image: PipelineTests.sample())!
        let out = try XCTUnwrap(Merge.clones([a, a]))
        XCTAssertEqual(out.extent, a.extent)
        print("VIDEO clones", PipelineTests.stats(out))
    }

    func testScenePlans() {
        for g in SceneLibrary.genres {
            let p = SceneLibrary.plan(g)
            XCTAssertGreaterThanOrEqual(p.shots.count, 4)
        }
        let shot = SceneLibrary.plan("Thriller").shots[1]
        XCTAssertNil(CameraModel.framingHint(shot, subject: nil, pitch: 0))
        let close = SceneShot(title: "x", framing: .close, angle: .eye, seconds: 2, note: "")
        XCTAssertEqual(CameraModel.framingHint(close, subject: CGRect(x: 0.4, y: 0.4, width: 0.1, height: 0.1), pitch: 0), "Näher ran")
    }
}

/// Entwickelt echte Fotos mit allen Looks und legt Kontaktbögen ab, damit man sie ansehen kann
final class DevelopGalleryTests: XCTestCase {
    func testDevelopGallery() throws {
        let names = ["zimmer", "fruits", "building", "home", "orange", "baboon"]
        let out = URL(fileURLWithPath: "/tmp/larpcam-looks")
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        for n in names {
            guard let url = Bundle(for: Self.self).url(forResource: n, withExtension: "jpg"),
                  let src = CIImage(contentsOf: url) else { print("DEV fehlt", n); continue }
            let img = Composer.downscaled(Composer.origin(src), maxSide: 480)
            var p = EditParams()
            let r = AutoRecipe.apply(to: &p, image: img, style: .natural)
            let st = AutoRecipe.measure(img)
            let labels = AutoRecipe.classify(img).prefix(4).map { "\($0.0) \(String(format: "%.2f", $0.1))" }.joined(separator: ", ")
            print("DEV \(n): [\(labels)] \(r.name) | \(r.reason) | farbig \(Int(st.colorfulness)) stich \(String(format: "%.2f", st.cast)) p50 \(String(format: "%.2f", st.p50)) range \(String(format: "%.2f", st.range)) ev \(p.dev?.exposure ?? 0) temp \(String(format: "%.2f", p.dev?.temperature ?? 0)) curve \(p.curve)")

            var tiles: [(String, CGImage)] = []
            if let cg = Composer.ctx.createCGImage(img, from: img.extent) { tiles.append(("Original", cg)) }
            var auto = p; auto.frame = .plain
            let a = Develop.tone(Develop.geometry(img, auto), auto, auto: [])
            if let cg = Composer.ctx.createCGImage(a, from: a.extent) { tiles.append(("AUTO " + r.name, cg)) }
            for rec in LookRecipe.all {
                var q = p
                rec.apply(to: &q)
                q.frame = .plain
                let o = Develop.tone(Develop.geometry(img, q), q, auto: [])
                if let cg = Composer.ctx.createCGImage(o, from: o.extent) { tiles.append((rec.name, cg)) }
                let s = PipelineTests.stats(o)
                XCTAssertLessThan(s.mean, 0.93, "\(rec.name) auf \(n) ist fast weiß")
            }
            // Kontaktbogen: 6 Spalten
            let tw: CGFloat = 240, th = tw * img.extent.height / img.extent.width
            let cols = 6, rows = (tiles.count + cols - 1) / cols
            let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
            let sheet = UIGraphicsImageRenderer(size: CGSize(width: CGFloat(cols) * tw, height: CGFloat(rows) * (th + 24)), format: fmt).image { ctx in
                UIColor.black.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: CGFloat(cols) * tw, height: CGFloat(rows) * (th + 24)))
                for (i, t) in tiles.enumerated() {
                    let x = CGFloat(i % cols) * tw, y = CGFloat(i / cols) * (th + 24)
                    UIImage(cgImage: t.1).draw(in: CGRect(x: x + 2, y: y + 2, width: tw - 4, height: th - 4))
                    (t.0 as NSString).draw(at: CGPoint(x: x + 4, y: y + th + 2), withAttributes: [.font: UIFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: UIColor.white])
                }
            }
            try sheet.jpegData(compressionQuality: 0.85)?.write(to: out.appendingPathComponent(n + ".jpg"))
        }
    }
}

/// Filter, Vorschläge, Retusche und Bildschirmfotos der Kamera
final class StudioTests: XCTestCase {
    static let out = URL(fileURLWithPath: "/tmp/larpcam-looks")

    static func photo(_ n: String, _ side: CGFloat = 900) -> CIImage? {
        Bundle(for: StudioTests.self).url(forResource: n, withExtension: "jpg").flatMap { CIImage(contentsOf: $0) }
            .map { Composer.fixed($0, maxSide: side) }
    }

    func testGradeAmount() throws {
        let img = try XCTUnwrap(StudioTests.photo("fruits", 300))
        let base = PipelineTests.stats(img)
        for key in ["r:Mono", "l:" + (LUTStore.shared.all.first?.id ?? "")] {
            var g = try XCTUnwrap(Grade(key: key))
            func diff(_ a: Double) -> Float {
                g.amount = a
                let s = PipelineTests.stats(g.apply(to: img))
                return abs(s.r - base.r) + abs(s.g - base.g) + abs(s.b - base.b)
            }
            let none = diff(0), half = diff(0.5), full = diff(1)
            print("DEV Stärke \(key): 0 → \(none), 50 → \(half), 100 → \(full)")
            XCTAssertLessThan(none, 0.03)
            XCTAssertGreaterThan(full, half)
        }
    }

    func testPicksHaveReasons() throws {
        for n in ["zimmer", "fruits", "building", "home"] {
            let img = try XCTUnwrap(StudioTests.photo(n))
            for who in Photographer.all {
                let p = LookPicker.picks(for: img, ai: nil, photographer: who, style: .natural)
                XCTAssertGreaterThanOrEqual(p.count, 2)
                XCTAssertEqual(Set(p.map(\.id)).count, p.count)
                XCTAssertTrue(p.allSatisfy { $0.thumb != nil && !$0.reason.isEmpty })
                if who.id == "all" { print("DEV Vorschläge \(n): " + p.map { "\($0.title) (\($0.reason))" }.joined(separator: " | ")) }
            }
        }
    }

    /// Der im Sucher gewählte Look muss auch im Foto landen, eine eigene LUT ebenso
    func testPickedLookSurvivesDevelop() throws {
        let img = try XCTUnwrap(StudioTests.photo("fruits"))
        var p = EditParams()
        p.pickedLook = "Hafen"; p.pickedAmount = 1
        XCTAssertEqual(AutoRecipe.apply(to: &p, image: img, style: .natural).name, "Hafen")
        XCTAssertEqual(p.recipe, "Hafen")
        var q = EditParams()
        q.lut = LUTStore.shared.all.first?.id
        _ = AutoRecipe.apply(to: &q, image: img, style: .natural)
        XCTAssertEqual(q.lut, LUTStore.shared.all.first?.id)
    }

    func testPhotographerChangesFrame() {
        let s = CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2)
        let tight = CGRect(x: 0.35, y: 0.35, width: 0.3, height: 0.3), wide = CGRect(x: 0, y: 0, width: 1, height: 1)
        let food = Photographer.named("food"), minimal = Photographer.named("minimal")
        XCTAssertGreaterThan(food.bonus(tight, subject: s), food.bonus(wide, subject: s))
        XCTAssertGreaterThan(minimal.bonus(wide, subject: s), minimal.bonus(tight, subject: s))
        XCTAssertLessThan(Photographer.named("land").bonus(tight, subject: s), 0)
    }

    func testRetouchGallery() throws {
        try? FileManager.default.createDirectory(at: StudioTests.out, withIntermediateDirectories: true)
        for n in ["zimmer", "home"] {
            let img = try XCTUnwrap(StudioTests.photo(n, 480))
            var masks = AITools.masks(for: img)
            AITools.addDepth(&masks, image: img)
            print("DEV Retusche \(n): Tiefe \(masks.depth != nil), Himmel \(masks.sky != nil), Motive \(masks.instances.count)")
            var base = EditParams()
            base.freeAspect = true
            _ = AutoRecipe.apply(to: &base, image: img, style: .natural)
            base.frame = .plain
            var tiles: [(String, CGImage)] = [("Vorher", try XCTUnwrap(Composer.ctx.createCGImage(img, from: img.extent)))]
            for r in RetouchPreset.all {
                let cg = try XCTUnwrap(RetouchPreset.render(img, r.params(from: base), masks: masks))
                XCTAssertEqual(CGFloat(cg.width), img.extent.width, accuracy: 2)
                let m = PipelineTests.stats(CIImage(cgImage: cg)).mean
                XCTAssertGreaterThan(m, 0.02, r.id); XCTAssertLessThan(m, 0.93, r.id)
                tiles.append((r.id, cg))
            }
            let tw: CGFloat = 300, th = tw * img.extent.height / img.extent.width, cols = 4, rows = (tiles.count + 3) / 4
            let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
            let sheet = UIGraphicsImageRenderer(size: CGSize(width: CGFloat(cols) * tw, height: CGFloat(rows) * (th + 24)), format: fmt).image { _ in
                for (i, t) in tiles.enumerated() {
                    let x = CGFloat(i % cols) * tw, y = CGFloat(i / cols) * (th + 24)
                    UIImage(cgImage: t.1).draw(in: CGRect(x: x + 2, y: y + 2, width: tw - 4, height: th - 4))
                    (t.0 as NSString).draw(at: CGPoint(x: x + 4, y: y + th + 2), withAttributes: [.font: UIFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: UIColor.white])
                }
            }
            try sheet.jpegData(compressionQuality: 0.85)?.write(to: StudioTests.out.appendingPathComponent("retusche-\(n).jpg"))
        }
    }

    /// Bildschirmfotos der Kamera in den wichtigsten Zuständen, zum Ansehen
    @MainActor
    func testScreens() throws {
        try? FileManager.default.createDirectory(at: StudioTests.out, withIntermediateDirectories: true)
        let still = try XCTUnwrap(StudioTests.photo("zimmer", 1200))
        CameraModel.staged = true
        CameraModel.stagedImage = still
        defer { CameraModel.staged = false; CameraModel.stagedImage = nil }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        func shot(_ name: String, filters: Bool = false, _ setup: (CameraModel) -> Void) throws {
            let cam = CameraModel()
            setup(cam)
            cam.renderer?.push(still)
            let w = UIWindow(windowScene: scene)
            w.overrideUserInterfaceStyle = .dark
            w.rootViewController = UIHostingController(rootView: CameraScreen(cam: cam, filters: filters).preferredColorScheme(.dark))
            w.makeKeyAndVisible()
            for _ in 0..<12 {
                cam.renderer?.push(still)
                RunLoop.main.run(until: Date().addingTimeInterval(0.15))
            }
            let img = UIGraphicsImageRenderer(bounds: w.bounds).image { _ in w.drawHierarchy(in: w.bounds, afterScreenUpdates: true) }
            try img.pngData()?.write(to: StudioTests.out.appendingPathComponent("ui-\(name).png"))
            w.isHidden = true
        }
        let picks = LookPicker.picks(for: still, ai: nil, photographer: Photographer.all[0], style: .natural)
        let frame = CGRect(x: 0.3, y: 0.28, width: 0.6, height: 0.6)
        try shot("1-start") { _ in }
        try shot("2-scan") { $0.guide = .scanning }
        try shot("3-fuehren") { c in
            c.guide = .guiding; c.plan = c.guidePlan(frame); c.picks = picks; c.grade = picks[0].grade
            c.variantCount = 3; c.scanHint = "Lampe nach rechts, für mehr Ruhe"
        }
        try shot("4-ziel") { c in
            c.guide = .reached; c.plan = c.guidePlan(Composer.full); c.picks = picks; c.grade = picks[0].grade; c.aligned = true
            c.note = "\(picks[0].title): \(picks[0].reason)"
        }
        try shot("5-filter", filters: true) { $0.grade = Grade(recipe: "Kino", amount: 0.7) }
        try shot("6-quer") { c in
            c.stage(held: -1); c.guide = .guiding; c.plan = c.guidePlan(frame); c.picks = picks; c.variantCount = 2
            c.scanHint = "Näher ran, der Rand lenkt ab"
        }
    }
}

/// Songvorschläge und Story
final class SongTests: XCTestCase {
    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
    }
    private func dark() -> AutoRecipe.Stats { var s = AutoRecipe.Stats(); s.p50 = 0.12; s.colorfulness = 30; return s }
    private func bright() -> AutoRecipe.Stats { var s = AutoRecipe.Stats(); s.p50 = 0.6; s.colorfulness = 50; return s }

    func testBundledList() throws {
        let songs = SongBook.shared.songs
        print("SONG Liste vom \(SongBook.shared.updated): \(songs.count) Songs, \(songs.filter { $0.chorus != nil }.count) mit Refrain")
        XCTAssertGreaterThan(songs.count, 150)
        XCTAssertGreaterThan(songs.filter { $0.chorus != nil }.count, 80)
        for s in songs {
            XCTAssertFalse(s.tags.compactMap(Vibe.init(rawValue:)).isEmpty, "\(s.title) ohne bekannte Stimmung")
            if let c = s.chorus { XCTAssertLessThan(c * 1000, Double(s.ms), s.title) }
        }
    }

    func testMatching() throws {
        let songs = SongBook.shared.songs
        let cases: [(String, [(String, Float)], AutoRecipe.Stats, Double, Int, Date, [Vibe])] = [
            ("Strand im Juli", [("beach", 0.9), ("ocean", 0.8)], bright(), 0, 0, date(2026, 7, 10, 15), [.strand, .sommer]),
            ("Party nachts", [("nightclub", 0.7), ("people", 0.9)], dark(), 0.03, 4, date(2026, 10, 3, 23), [.party, .freunde, .nacht]),
            ("Kaffee", [("coffee", 0.8), ("mug", 0.7)], bright(), 0, 0, date(2026, 3, 3, 10), [.kaffee, .gemuetlich]),
            ("Hund", [("dog", 0.95)], bright(), 0, 0, date(2026, 5, 3, 12), [.tier]),
            ("Auto nachts", [("car", 0.8), ("road", 0.5)], dark(), 0, 0, date(2026, 11, 3, 22), [.auto, .nacht]),
            ("Selfie", [("people", 0.6)], bright(), 0.2, 1, date(2026, 12, 29, 14), [.selfie, .selbstbewusst])
        ]
        let taste = SongMatcher.Taste()
        for c in cases {
            let w = SongMatcher.vibes(labels: c.1, stats: c.2, faces: c.3, faceCount: c.4, date: c.5)
            let p = SongMatcher.pick(w, from: songs, taste: taste, seed: 7)
            print("SONG \(c.0) [\(w.sorted { $0.value > $1.value }.prefix(4).map { $0.key.rawValue }.joined(separator: ", "))]: " + p.map { "\($0.artist) – \($0.title)" }.joined(separator: " | "))
            XCTAssertEqual(p.count, 6, c.0)
            XCTAssertTrue(p[0].tags.contains { t in c.6.contains { $0.rawValue == t } }, "\(c.0): \(p[0].title) passt nicht")
            XCTAssertEqual(Set(p.map(\.artist)).count, 6)
            XCTAssertFalse(p.contains { $0.tags.contains("weihnachten") }, "\(c.0): Weihnachtslied außerhalb der Saison")
            for k in ["klassiker", "deutsch"] { XCTAssertTrue(p.contains { $0.kind == k }, "\(c.0): kein \(k)") }
            XCTAssertTrue(p.contains { $0.kind == "trend" || ($0.rank ?? $0.rankUS) != nil }, "\(c.0): kein Trend")
        }
        let xmas = SongMatcher.vibes(labels: [("christmas_tree", 0.9)], stats: dark(), faces: 0, faceCount: 0, date: date(2026, 12, 23, 20))
        XCTAssertTrue(SongMatcher.pick(xmas, from: songs, taste: taste)[0].tags.contains("weihnachten"))
        var only = SongMatcher.Taste(); only.kinds = ["deutsch"]
        XCTAssertTrue(SongMatcher.pick(xmas, from: songs, taste: only).allSatisfy { $0.kind == "deutsch" })
    }

    func testLoudestAndPayload() {
        var env = [Float](repeating: 0.1, count: 1800)
        for i in 480..<680 { env[i] = 0.5 }
        for i in 1200..<1400 { env[i] = 0.505 }
        XCTAssertEqual(StoryVideo.loudest(env, perSecond: 10, length: 15) ?? -1, 48, accuracy: 5.1)
        XCTAssertNil(StoryVideo.loudest([0.1], perSecond: 10, length: 15))
        let d = StoryShare.payload(image: Data([1]), video: nil, song: "Titel Interpret")
        XCTAssertEqual(Set(d.keys), ["com.instagram.sharedSticker.backgroundImage", "public.utf8-plain-text"])
        XCTAssertEqual(StorySheet.searchLink("https://soundcloud.com/search?q=", "Man I Need & Ä")?.absoluteString, "https://soundcloud.com/search?q=Man%20I%20Need%20%26%20%C3%84")
        let schemes = Bundle.main.object(forInfoDictionaryKey: "LSApplicationQueriesSchemes") as? [String]
        XCTAssertEqual(schemes, ["instagram-stories"])
        print("SONG Version", Bundle.main.infoDictionary?["CFBundleShortVersionString"] ?? "?", Bundle.main.infoDictionary?["CFBundleVersion"] ?? "?", Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") ?? "KAMERATEXT FEHLT")
        XCTAssertNotNil(Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription"))
    }

    /// 40 Sekunden Testton, ab 20 s laut: das Video muss 9:16 sein, Ton haben und genau so lang sein wie gewünscht
    func testStoryVideo() async throws {
        let audio = FileManager.default.temporaryDirectory.appendingPathComponent("ton.wav")
        try? FileManager.default.removeItem(at: audio)
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        do {
            let f = try AVAudioFile(forWriting: audio, settings: fmt.settings)
            let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 44_100 * 40)!
            buf.frameLength = buf.frameCapacity
            for i in 0..<Int(buf.frameLength) { buf.floatChannelData![0][i] = sin(Float(i) * 0.06) * (i > 44_100 * 20 ? 0.6 : 0.1) }
            try f.write(from: buf)
        }
        let start = await StoryVideo.bestStart(audio, length: 10)
        XCTAssertEqual(start, 20, accuracy: 1.5)
        let photo = try XCTUnwrap(StudioTests.photo("zimmer", 1200))
        let cg = try XCTUnwrap(Composer.ctx.createCGImage(photo, from: photo.extent))
        let story = FrameComposer.story(cg, watermark: true)
        XCTAssertEqual(story.width, 1080); XCTAssertEqual(story.height, 1920)
        let made = await StoryVideo.make(story, audio: audio, start: start, length: 10)
        let url = try XCTUnwrap(made)
        let a = AVURLAsset(url: url)
        let dur = try await a.load(.duration).seconds
        XCTAssertEqual(dur, 10, accuracy: 0.2)
        let v = try await a.loadTracks(withMediaType: .video), s = try await a.loadTracks(withMediaType: .audio)
        let size = try await v[0].load(.naturalSize)
        XCTAssertEqual(size, CGSize(width: 1080, height: 1920)); XCTAssertEqual(s.count, 1)
        let bytes = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        print("SONG Video \(dur) s, \(bytes / 1024) KB, Start \(start)")
        XCTAssertLessThan(bytes, 50_000_000)
    }

    @MainActor
    func testScreens() async throws {
        try? FileManager.default.createDirectory(at: StudioTests.out, withIntermediateDirectories: true)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        func shot<V: View>(_ name: String, seconds: Double, _ view: V) async throws {
            let w = UIWindow(windowScene: scene)
            w.overrideUserInterfaceStyle = .dark
            w.rootViewController = UIHostingController(rootView: view.preferredColorScheme(.dark))
            w.makeKeyAndVisible()
            try await Task.sleep(for: .seconds(seconds))
            let img = UIGraphicsImageRenderer(bounds: w.bounds).image { _ in w.drawHierarchy(in: w.bounds, afterScreenUpdates: true) }
            try img.pngData()?.write(to: StudioTests.out.appendingPathComponent("ui-\(name).png"))
            w.isHidden = true
        }
        let photo = try XCTUnwrap(StudioTests.photo("zimmer", 1600))
        let cg = try XCTUnwrap(Composer.ctx.createCGImage(photo, from: photo.extent))
        let jpg = try XCTUnwrap(UIImage(cgImage: cg).jpegData(compressionQuality: 0.9))
        let item = LibraryStore.shared.add(original: jpg, raw: false, processed: nil, params: EditParams())
        await LibraryStore.shared.develop(item)
        let now = LibraryStore.shared.items.first { $0.id == item.id } ?? item
        let m = EditorModel(item: now)
        m.load(thumbs: false)
        for _ in 0..<300 where m.original == nil { try await Task.sleep(for: .milliseconds(100)) }
        let t0 = CACurrentMediaTime()
        let made = await m.storyImage()
        XCTAssertEqual(made?.width, 1080)
        print(String(format: "SONG Story-Bild in %.2f s", CACurrentMediaTime() - t0))
        try await shot("8-story", seconds: 25, StoryForItem(item: now))
        try await shot("7-editor-song", seconds: 40, EditorScreen(item: now) {})
        let s = SongSuggester()
        await s.load(photo, date: Date())
        XCTAssertNotNil(s.chosen)
        let story = FrameComposer.story(cg, watermark: true)
        let own = StorySheet.OwnSong(url: URL(fileURLWithPath: "/tmp/x.m4a"), name: "Mein Song (Live im Wohnzimmer)", duration: 201, start: 48)
        try await shot("10-story-eigener-song", seconds: 3, StorySheet(songs: s, own: own) { story })
        CameraModel.staged = true; CameraModel.stagedImage = photo
        defer { CameraModel.staged = false; CameraModel.stagedImage = nil }
        let cam = CameraModel()
        cam.songOffer = .init(item: now, songs: s)
        cam.renderer?.push(photo)
        try await shot("9-kamera-song", seconds: 2, CameraScreen(cam: cam, filters: false))
    }
}

final class DevModeTests: XCTestCase {
    func testSelfTestAndExport() async throws {
        UserDefaults.standard.set(true, forKey: "devMode")
        let lines = await DevSelfTest.run()
        for l in lines { print("SELF \(l.ok ? "ok  " : "FEHL") \(l.name): \(l.detail)") }
        XCTAssertFalse(lines.isEmpty)
        DevLog.shared.log("test", "Eintrag")
        let zip = DevExport.make(selfTest: lines)
        XCTAssertNotNil(zip, "Diagnose-ZIP wurde nicht erstellt")
        if let z = zip { print("SELF zip \((try? FileManager.default.attributesOfItem(atPath: z.path)[.size]) ?? 0) Bytes") }
    }
}

/// Prüft die Swift-Fassung von GAIC gegen die Python-Referenz
final class GAICTests: XCTestCase {
    func testMatchesReference() throws {
        guard let url = Bundle(for: Self.self).url(forResource: "gaic_ref", withExtension: "json"),
              let ref = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: [String: Any]] else {
            print("GAIC keine Referenz"); return
        }
        XCTAssertTrue(GAIC.shared.available, "GAIC-Modelle fehlen im Build")
        print("GAIC Referenz mit \(ref.count) Bildern")
        for (name, r) in ref.sorted(by: { $0.key < $1.key }) {
            guard let img = Bundle(for: Self.self).url(forResource: name, withExtension: "jpg").flatMap({ CIImage(contentsOf: $0) }) else {
                print("GAIC \(name): Bild fehlt"); continue
            }
            guard let size = (r["size"] as? [NSNumber])?.map({ $0.intValue }),
                  let anchors = (r["anchors"] as? [[NSNumber]])?.map({ $0.map { $0.intValue } }),
                  let refScores = (r["scores"] as? [NSNumber])?.map({ $0.doubleValue }) else {
                print("GAIC \(name): Referenz unlesbar \(r.keys)"); continue
            }
            let t0 = CACurrentMediaTime()
            guard let F = GAIC.shared.features(img) else { XCTFail("GAIC \(name): keine Merkmale"); continue }
            let t1 = CACurrentMediaTime()
            // Referenz-Anker in die Eingangsgröße der App umrechnen
            let crops = anchors.map { a in
                CGRect(x: CGFloat(a[0]) / CGFloat(size[0]), y: CGFloat(a[1]) / CGFloat(size[1]),
                       width: CGFloat(a[2] - a[0]) / CGFloat(size[0]), height: CGFloat(a[3] - a[1]) / CGFloat(size[1]))
            }
            guard let s = GAIC.shared.score(F, crops: crops) else { XCTFail("GAIC \(name): keine Werte"); continue }
            let t2 = CACurrentMediaTime()
            let corr = GAICTests.spearman(s.map(Double.init), refScores)
            let mine = s.indices.max { s[$0] < s[$1] }!, theirs = refScores.indices.max { refScores[$0] < refScores[$1] }!
            let sameSize = F.inW == size[0] && F.inH == size[1]
            print("GAIC \(name): Eingang \(F.inW)x\(F.inH) (Ref \(size[0])x\(size[1])), Rangkorrelation \(String(format: "%.3f", corr)), beste \(mine) vs \(theirs), Merkmale \(Int((t1 - t0) * 1000)) ms, Kopf \(crops.count) Ausschnitte \(Int((t2 - t1) * 1000)) ms")
            XCTAssertGreaterThan(corr, sameSize ? 0.9 : 0.6, "GAIC \(name) weicht von der Referenz ab")
        }
    }

    static func spearman(_ a: [Double], _ b: [Double]) -> Double {
        func ranks(_ x: [Double]) -> [Double] {
            var r = [Double](repeating: 0, count: x.count)
            for (k, i) in x.indices.sorted(by: { x[$0] < x[$1] }).enumerated() { r[i] = Double(k) }
            return r
        }
        let ra = ranks(a), rb = ranks(b)
        let n = Double(a.count), ma = ra.reduce(0, +) / n, mb = rb.reduce(0, +) / n
        var num = 0.0, da = 0.0, db = 0.0
        for i in 0..<a.count { num += (ra[i] - ma) * (rb[i] - mb); da += (ra[i] - ma) * (ra[i] - ma); db += (rb[i] - mb) * (rb[i] - mb) }
        return num / max(1e-9, (da * db).squareRoot())
    }
}
