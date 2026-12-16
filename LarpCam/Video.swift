import AVFoundation
import AVKit
import CoreImage
import Photos
import SwiftUI
import Vision

/// Videoformate, die LarpCam anbietet
struct VideoQuality: Hashable, Identifiable {
    var width: Int        // Querformat-Breite des Sensors
    var height: Int
    var fps: Int
    var id: String { "\(height)p\(fps)" }
    var label: String { (height >= 2160 ? "4K" : "HD") + " · \(fps)" }
    var bitrate: Int {
        let base = height >= 2160 ? 40_000_000 : 12_000_000
        return base * max(1, fps) / 30
    }

    static let all: [VideoQuality] = [
        .init(width: 3840, height: 2160, fps: 24), .init(width: 3840, height: 2160, fps: 30), .init(width: 3840, height: 2160, fps: 60),
        .init(width: 1920, height: 1080, fps: 24), .init(width: 1920, height: 1080, fps: 30), .init(width: 1920, height: 1080, fps: 60)
    ]

    static func from(_ id: String) -> VideoQuality {
        all.first { $0.id == id } ?? .init(width: 3840, height: 2160, fps: 60)
    }
}

/// Bildbearbeitung für Video, live im Sucher und in der Datei: Look/LUT, Kino-Unschärfe, digitales Mitziehen
final class VideoFX {
    private let lock = NSLock()
    private var lut: CIFilter?
    private var lutKey = ""
    private var mask: CIImage?           // weiß = scharf, beliebige Größe, normalisiert gestreckt
    private var previousMask: CIImage?
    private var maskChanged = 0.0
    var blur: Double = 0.6               // 0 bis 1, Kino-Unschärfe
    var cinema = false
    var follow = false
    private var subject: CGRect?         // normalisiert, oben links
    private var crop = Composer.full     // normalisiert, oben links

    func setLook(_ look: FilmLook, lut id: String?) {
        let key = "\(look.rawValue)|\(id ?? "")"
        lock.lock(); defer { lock.unlock() }
        guard key != lutKey else { return }
        lutKey = key
        lut = id.flatMap { LUTStore.shared.filter($0) } ?? look.filter()
    }

    func setMask(_ m: CIImage?) {
        lock.lock()
        previousMask = mask
        mask = m
        maskChanged = CACurrentMediaTime()
        lock.unlock()
    }

    func setSubject(_ r: CGRect?) {
        lock.lock(); subject = r; lock.unlock()
    }

    func resetFollow() {
        lock.lock(); crop = Composer.full; lock.unlock()
    }

    /// Ausschnitt weich dem Motiv nachführen, einmal pro aufgenommenem Bild
    func stepFollow(fps: Double) {
        lock.lock(); defer { lock.unlock() }
        let size: CGFloat = 0.8
        var target = CGRect(x: 0.1, y: 0.1, width: size, height: size)
        if let s = subject {
            // Motiv leicht über der Mitte, wie beim Kameramann
            target.origin.x = min(max(s.midX - size / 2, 0), 1 - size)
            target.origin.y = min(max(s.midY - size * 0.45, 0), 1 - size)
        }
        let a = CGFloat(min(0.2, 2.2 / max(fps, 1)))
        crop = CGRect(x: crop.minX + (target.minX - crop.minX) * a, y: crop.minY + (target.minY - crop.minY) * a,
                      width: crop.width + (size - crop.width) * a, height: crop.height + (size - crop.height) * a)
    }

    func process(_ input: CIImage, look: Bool, following: Bool) -> CIImage {
        lock.lock()
        let m = mask, pm = previousMask, since = CACurrentMediaTime() - maskChanged
        let f = look ? lut : nil
        let c = crop
        let cin = cinema, b = blur
        lock.unlock()
        var img = Composer.origin(input)
        let e = img.extent
        if cin, let m {
            // weicher Übergang zwischen Masken, damit die Schärfe nicht springt
            var sharp = Self.fit(m, e)
            if let pm, since < 0.4 {
                sharp = sharp.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey: sharp, kCIInputImageKey: Self.fit(pm, e), kCIInputTimeKey: since / 0.4])
            }
            let blurMask = sharp.applyingFilter("CIColorInvert").clampedToExtent()
                .applyingGaussianBlur(sigma: Double(e.width) * 0.006).cropped(to: e)
            img = img.clampedToExtent().applyingFilter("CIMaskedVariableBlur", parameters: [
                "inputMask": blurMask, kCIInputRadiusKey: b * Double(e.width) * 0.018
            ]).cropped(to: e)
        }
        if let f {
            f.setValue(img, forKey: kCIInputImageKey)
            img = (f.outputImage ?? img).cropped(to: e)
        }
        if following && c.width < 0.999 {
            // oben links normalisiert → Core-Image-Koordinaten
            let r = CGRect(x: c.minX * e.width, y: (1 - c.maxY) * e.height, width: c.width * e.width, height: c.height * e.height)
            img = img.cropped(to: r)
                .transformed(by: CGAffineTransform(translationX: -r.minX, y: -r.minY))
                .transformed(by: CGAffineTransform(scaleX: e.width / r.width, y: e.height / r.height))
                .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: 1.0])
                .cropped(to: CGRect(origin: .zero, size: e.size))
        }
        return img
    }

    private static func fit(_ m: CIImage, _ e: CGRect) -> CIImage {
        let me = m.extent
        return m.transformed(by: CGAffineTransform(translationX: -me.minX, y: -me.minY))
            .transformed(by: CGAffineTransform(scaleX: e.width / me.width, y: e.height / me.height)).cropped(to: e)
    }

    /// Maske für den Kino-Modus: Personen, sonst das Objekt am Fokuspunkt
    static func cinemaMask(_ img: CIImage, focus: CGPoint?) -> CIImage? {
        let small = Composer.downscaled(Composer.origin(img), maxSide: 512)
        let handler = VNImageRequestHandler(ciImage: small, options: [:])
        if focus == nil {
            let person = VNGeneratePersonSegmentationRequest()
            person.qualityLevel = .balanced
            if (try? handler.perform([person])) != nil, let pb = person.results?.first?.pixelBuffer {
                let m = CIImage(cvPixelBuffer: pb)
                if Merge.meanLuma(m) > 0.02 { return m }
            }
        }
        let fg = VNGenerateForegroundInstanceMaskRequest()
        guard (try? handler.perform([fg])) != nil, let obs = fg.results?.first else { return nil }
        var pick = obs.allInstances
        if let f = focus {
            // Instanz unter dem Fokuspunkt
            let map = obs.instanceMask
            CVPixelBufferLockBaseAddress(map, .readOnly)
            let w = CVPixelBufferGetWidth(map), h = CVPixelBufferGetHeight(map), row = CVPixelBufferGetBytesPerRow(map)
            if let base = CVPixelBufferGetBaseAddress(map) {
                let x = min(w - 1, max(0, Int(f.x * CGFloat(w)))), y = min(h - 1, max(0, Int(f.y * CGFloat(h))))
                let v = base.advanced(by: y * row).assumingMemoryBound(to: UInt8.self)[x]
                if v > 0 { pick = IndexSet(integer: Int(v)) }
            }
            CVPixelBufferUnlockBaseAddress(map, .readOnly)
        }
        guard let pb = try? obs.generateScaledMaskForImage(forInstances: pick, from: handler) else { return nil }
        return CIImage(cvPixelBuffer: pb)
    }
}

/// Schreibt bearbeitete Bilder und Ton in eine HEVC-Datei
final class VideoRecorder {
    let url: URL
    let quality: VideoQuality
    private let timeScale: Double      // Zeitlupe: Wiedergabe so viel langsamer
    private let keepEvery: Int         // Zeitraffer: nur jedes n-te Bild
    private let withAudio: Bool
    private var writer: AVAssetWriter?
    private var videoIn: AVAssetWriterInput?
    private var audioIn: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var start: CMTime?
    private var frames = 0
    private var written = 0
    private(set) var lastTime = 0.0
    var audioHint: CMFormatDescription?
    private let ctx = CIContext(options: [.cacheIntermediates: false])

    // Speed-Ramp: Zeitlupe nur, solange `slow` an ist, weich ein- und ausgeblendet
    let ramp: Bool
    var slow = false
    var slowFactor = 4.0
    private var rampScale = 1.0
    private var lastIn: CMTime?
    private var outSeconds = 0.0

    init(quality: VideoQuality, timeScale: Double = 1, keepEvery: Int = 1, audio: Bool, ramp: Bool = false) {
        self.ramp = ramp
        self.quality = quality
        self.timeScale = timeScale
        self.keepEvery = max(1, keepEvery)
        self.withAudio = audio
        url = FileManager.default.temporaryDirectory.appendingPathComponent("LarpCam-\(UUID().uuidString).mov")
    }

    /// Länge des fertigen Clips in Sekunden
    var duration: Double { lastTime }

    private func setup(size: CGSize, at t: CMTime) -> Bool {
        guard let w = try? AVAssetWriter(outputURL: url, fileType: .mov) else { return false }
        let v = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: quality.bitrate,
                                              AVVideoExpectedSourceFrameRateKey: quality.fps]
        ])
        v.expectsMediaDataInRealTime = true
        let a = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: v, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height),
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ])
        guard w.canAdd(v) else { return false }
        w.add(v)
        if withAudio, let hint = audioHint {
            let desc = CMAudioFormatDescriptionGetStreamBasicDescription(hint)?.pointee
            let channels = Int(desc?.mChannelsPerFrame ?? 1)
            let ai = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: min(2, max(1, channels)),
                AVSampleRateKey: desc?.mSampleRate ?? 48_000, AVEncoderBitRateKey: 160_000
            ], sourceFormatHint: hint)
            ai.expectsMediaDataInRealTime = true
            if w.canAdd(ai) { w.add(ai); audioIn = ai }
        }
        guard w.startWriting() else { return false }
        w.startSession(atSourceTime: t)
        writer = w
        videoIn = v
        adaptor = a
        start = t
        return true
    }

    func append(_ img: CIImage, at t: CMTime) {
        frames += 1
        if keepEvery > 1 && (frames - 1) % keepEvery != 0 { return }
        if writer == nil { guard setup(size: img.extent.size, at: t) else { return } }
        guard let start, let v = videoIn, let a = adaptor, v.isReadyForMoreMediaData, let pool = a.pixelBufferPool else { return }
        var pb: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
        guard let pb else { return }
        ctx.render(img, to: pb, bounds: CGRect(origin: .zero, size: img.extent.size), colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        let out: CMTime
        if ramp {
            if let li = lastIn {
                let dt = max(0, (t - li).seconds)
                let target = slow ? slowFactor : 1
                rampScale += (target - rampScale) * min(1, dt / 0.25)
                outSeconds += dt * rampScale
            }
            lastIn = t
            out = start + CMTime(seconds: outSeconds, preferredTimescale: 600_000)
        } else if keepEvery > 1 {
            out = start + CMTime(value: CMTimeValue(written), timescale: 30)
        } else {
            out = start + CMTimeMultiplyByFloat64(t - start, multiplier: timeScale)
        }
        if a.append(pb, withPresentationTime: out) {
            written += 1
            lastTime = (out - start).seconds
        }
    }

    func append(audio sample: CMSampleBuffer) {
        guard let a = audioIn, let start, a.isReadyForMoreMediaData,
              CMSampleBufferGetPresentationTimeStamp(sample) >= start else { return }
        a.append(sample)
    }

    func finish(_ done: @escaping (URL?) -> Void) {
        guard let w = writer else { done(nil); return }
        videoIn?.markAsFinished()
        audioIn?.markAsFinished()
        w.finishWriting { done(w.status == .completed ? self.url : nil) }
    }
}

/// Ton-Pegel aus einem Audio-Sample, 0 bis 1
enum AudioMeter {
    static func level(_ sample: CMSampleBuffer) -> Float {
        var list = AudioBufferList()
        var block: CMBlockBuffer?
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sample, bufferListSizeNeededOut: nil, bufferListOut: &list,
                                                                      bufferListSize: MemoryLayout<AudioBufferList>.size, blockBufferAllocator: nil,
                                                                      blockBufferMemoryAllocator: nil, flags: 0, blockBufferOut: &block) == noErr,
              let data = list.mBuffers.mData else { return 0 }
        let n = Int(list.mBuffers.mDataByteSize) / 2
        guard n > 0 else { return 0 }
        let p = data.bindMemory(to: Int16.self, capacity: n)
        var sum: Float = 0
        for i in stride(from: 0, to: n, by: 4) { let v = Float(p[i]) / 32768; sum += v * v }
        let rms = sqrt(sum / Float(max(1, n / 4)))
        // dB auf 0 bis 1: -50 dB bis 0 dB
        let db = 20 * log10(max(rms, 1e-5))
        return max(0, min(1, (db + 50) / 50))
    }
}

/// Wiedergabe eines Clips aus der Bibliothek
struct VideoScreen: View {
    let item: LibraryItem
    let close: () -> Void
    @State private var player: AVPlayer?
    @State private var status: String?
    @State private var share = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                GlassIcon(symbol: "xmark", size: 40) { close() }
                Spacer()
                if let d = item.duration {
                    Text(VideoScreen.time(d))
                        .font(.system(size: 14, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Palette.sec)
                }
                Spacer()
                GlassIcon(symbol: "square.and.arrow.up", size: 40) { share = true }
            }
            .padding(.horizontal, 16)
            .frame(height: 56)
            VideoPlayer(player: player)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: 12) {
                if let status {
                    Text(status).font(.system(size: 14)).foregroundStyle(Palette.sec)
                }
                Spacer()
                Button { save() } label: {
                    Text("In Fotos sichern")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Palette.onAcc)
                        .padding(.horizontal, 20)
                        .frame(height: 44)
                        .background(Palette.acc, in: Capsule())
                }
                .buttonStyle(PressStyle())
            }
            .padding(16)
        }
        .background(Palette.bg.ignoresSafeArea())
        .onAppear {
            let p = AVPlayer(url: LibraryStore.shared.videoURL(item))
            player = p
            p.play()
        }
        .onDisappear { player?.pause() }
        .sheet(isPresented: $share) { ActivityView(items: [LibraryStore.shared.videoURL(item)]) }
    }

    private func save() {
        let url = LibraryStore.shared.videoURL(item)
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { s in
            guard s == .authorized || s == .limited else {
                DispatchQueue.main.async { status = "Kein Zugriff auf Fotos" }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                let o = PHAssetResourceCreationOptions()
                o.originalFilename = FileNamer.next(mode: item.mode) + "." + url.pathExtension
                PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: url, options: o)
            }) { ok, _ in
                DispatchQueue.main.async { status = ok ? "Gesichert" : "Sichern fehlgeschlagen" }
            }
        }
    }

    static func time(_ s: Double) -> String {
        let t = Int(s.rounded(.down))
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}
