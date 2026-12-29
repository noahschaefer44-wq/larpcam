import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

/// Übergabe an Instagram. Dokumentiert unter developers.facebook.com, „Sharing to Stories“.
@MainActor
enum StoryShare {
    static var appID: String { AppSettings.shared.metaAppID.filter(\.isNumber) }
    static var link: URL? {
        guard appID.count >= 6 else { return nil }
        return URL(string: "instagram-stories://share?source_application=\(appID)")
    }
    /// Direkt in den Story-Editor geht nur mit App-ID und installiertem Instagram
    static var direct: Bool { link.map { UIApplication.shared.canOpenURL($0) } ?? false }

    /// Inhalt der Zwischenablage: das Bild oder Video für Instagram und der Songname zum Einfügen in der Musiksuche
    nonisolated static func payload(image: Data?, video: Data?, song: String?) -> [String: Any] {
        var d: [String: Any] = [:]
        if let image { d["com.instagram.sharedSticker.backgroundImage"] = image }
        if let video { d["com.instagram.sharedSticker.backgroundVideo"] = video }
        if let song { d[UTType.utf8PlainText.identifier] = song }
        return d
    }

    static func open(image: Data? = nil, video: Data? = nil, song: Song?) {
        guard let link else { return }
        UIPasteboard.general.setItems([payload(image: image, video: video, song: song?.search)],
                                      options: [.expirationDate: Date().addingTimeInterval(300)])
        UIApplication.shared.open(link)
    }
}

/// Kurzes Story-Video: das Foto als Standbild, dazu ein Ausschnitt aus einer eigenen Audiodatei
enum StoryVideo {
    static let maxLength = 20.0

    static func make(_ image: CGImage, audio: URL, start: Double, length: Double) async -> URL? {
        let len = min(max(3, length), maxLength)
        guard let still = await Task.detached(priority: .userInitiated, operation: { silent(image, seconds: len) }).value else { return nil }
        defer { try? FileManager.default.removeItem(at: still) }
        let v = AVURLAsset(url: still), a = AVURLAsset(url: audio)
        let comp = AVMutableComposition()
        guard let vs = try? await v.loadTracks(withMediaType: .video).first, let vd = try? await v.load(.duration),
              let vt = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let audioTrack = try? await a.loadTracks(withMediaType: .audio).first, let ad = try? await a.load(.duration),
              let at = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
        let s = CMTime(seconds: min(max(0, start), max(0, ad.seconds - 1)), preferredTimescale: 600)
        let part = CMTimeMinimum(vd, ad - s)
        do {
            try vt.insertTimeRange(CMTimeRange(start: .zero, duration: vd), of: vs, at: .zero)
            try at.insertTimeRange(CMTimeRange(start: s, duration: part), of: audioTrack, at: .zero)
        } catch { return nil }
        // Weich hinein und hinaus, sonst knackt der Schnitt
        let p = AVMutableAudioMixInputParameters(track: at)
        let fade = CMTime(seconds: 0.6, preferredTimescale: 600)
        p.setVolumeRamp(fromStartVolume: 0, toEndVolume: 1, timeRange: CMTimeRange(start: .zero, duration: CMTime(seconds: 0.15, preferredTimescale: 600)))
        p.setVolumeRamp(fromStartVolume: 1, toEndVolume: 0, timeRange: CMTimeRange(start: part - fade, duration: fade))
        let mix = AVMutableAudioMix()
        mix.inputParameters = [p]
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("LarpCam-Story-\(UUID().uuidString.prefix(8)).mp4")
        guard let ex = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetHighestQuality) else { return nil }
        ex.audioMix = mix
        ex.shouldOptimizeForNetworkUse = true
        do { try await ex.export(to: url, as: .mp4); return url } catch { print("STORY Exportfehler", error); return nil }
    }

    private static func silent(_ image: CGImage, seconds: Double) -> URL? {
        let W = 1080, H = 1920, fps: Int32 = 30
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("still-\(UUID().uuidString).mp4")
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return nil }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: W, AVVideoHeightKey: H,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 8_000_000]
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: W, kCVPixelBufferHeightKey as String: H
        ])
        guard writer.canAdd(input) else { return nil }
        writer.add(input)
        guard writer.startWriting() else { return nil }
        writer.startSession(atSourceTime: .zero)
        var pb: CVPixelBuffer?
        guard let pool = adaptor.pixelBufferPool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb) == kCVReturnSuccess, let pb else { return nil }
        let src = CIImage(cgImage: image)
        let k = max(CGFloat(W) / src.extent.width, CGFloat(H) / src.extent.height)
        Composer.ctx.render(src.transformed(by: CGAffineTransform(scaleX: k, y: k)), to: pb,
                            bounds: CGRect(x: 0, y: 0, width: W, height: H), colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        for i in 0..<Int(seconds * Double(fps)) {
            while !input.isReadyForMoreMediaData {
                if writer.status != .writing { return nil }
                Thread.sleep(forTimeInterval: 0.004)
            }
            guard adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: fps)) else { return nil }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(seconds: seconds, preferredTimescale: 600))
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        return writer.status == .completed ? url : nil
    }

    /// Lauteste Stelle einer eigenen Datei, das ist fast immer der Refrain. Beginnt auf einem Schlag, wenn das Tempo klar ist.
    static func bestStart(_ url: URL, length: Double) async -> Double {
        let env = await Task.detached(priority: .userInitiated) { await envelope(url) }.value
        guard let s = loudest(env, perSecond: 10, length: length) else { return 0 }
        guard let b = await ClipEditor.beats(url), b.period > 0.2 else { return s }
        return max(0, b.offset + ((s - b.offset) / b.period).rounded() * b.period)
    }

    static func loudest(_ env: [Float], perSecond: Double, length: Double) -> Double? {
        let n = Int(length * perSecond)
        guard n > 0, env.count > n else { return nil }
        var sums = [env[0..<n].reduce(0, +)]
        for i in n..<env.count { sums.append(sums[sums.count - 1] + env[i] - env[i - n]) }
        // die erste fast gleich laute Stelle, sonst gewinnt immer der letzte Refrain
        guard let top = sums.max(), let at = sums.firstIndex(where: { $0 >= top * 0.97 }) else { return nil }
        return Double(at) / perSecond
    }

    private static func envelope(_ url: URL) async -> [Float] {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first, let reader = try? AVAssetReader(asset: asset) else { return [] }
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false, AVNumberOfChannelsKey: 1, AVSampleRateKey: 11_025.0
        ])
        reader.add(out)
        reader.startReading()
        var env: [Float] = [], acc: Float = 0, n = 0
        while let sb = out.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sb) else { continue }
            var len = 0
            var ptr: UnsafeMutablePointer<CChar>?
            CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &len, dataPointerOut: &ptr)
            guard let ptr else { continue }
            let x = UnsafeRawPointer(ptr).bindMemory(to: Int16.self, capacity: len / 2)
            for i in 0..<(len / 2) {
                let v = Float(x[i]) / 32768
                acc += v * v; n += 1
                if n == 1102 { env.append(sqrt(acc / 1102)); acc = 0; n = 0 }
            }
        }
        return env
    }
}
