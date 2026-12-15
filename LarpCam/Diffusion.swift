import Foundation
import CoreML
import CoreImage
import UIKit
import StableDiffusion
import ZIPFoundation

/// Stable Diffusion 1.5 auf dem iPhone (Apples Core-ML-Umwandlung, 6-Bit, Neural Engine).
/// Das Paket ist 1,6 GB groß und wird einmal aus der App geladen, nicht mit dem IPA.
@MainActor
final class Diffusion: NSObject, ObservableObject {
    static let shared = Diffusion()

    enum State: Equatable {
        case missing
        case downloading(Double)
        case unpacking
        case ready
        case loading
        case generating(Double)
        case failed(String)
    }

    static let source = URL(string: "https://huggingface.co/apple/coreml-stable-diffusion-v1-5-palettized/resolve/main/coreml-stable-diffusion-v1-5-palettized_split_einsum_v2_compiled.zip")!
    static let downloadSize = "1,6 GB"

    @Published var state: State = .missing
    private var pipeline: StableDiffusionPipeline?
    private var task: URLSessionDownloadTask?
    private lazy var session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)

    private var root: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("StableDiffusion", isDirectory: true)
    }

    override init() {
        super.init()
        state = resources() != nil ? .ready : .missing
    }

    /// Ordner mit TextEncoder, Unet, VAEDecoder, vocab.json und merges.txt
    func resources() -> URL? {
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return nil }
        for case let u as URL in e where u.lastPathComponent == "merges.txt" {
            return u.deletingLastPathComponent()
        }
        return nil
    }

    var installed: Bool { resources() != nil }

    func download() {
        guard task == nil else { return }
        state = .downloading(0)
        let t = session.downloadTask(with: Diffusion.source)
        task = t
        t.resume()
    }

    func cancel() {
        task?.cancel()
        task = nil
        state = installed ? .ready : .missing
    }

    func remove() {
        pipeline = nil
        try? FileManager.default.removeItem(at: root)
        state = .missing
    }

    /// Bild aus Prompt, optional auf einem Ausgangsfoto (Bild-zu-Bild)
    func generate(prompt: String, negative: String, start: UIImage?, strength: Float, steps: Int = 20) async -> URL? {
        guard let res = resources() else { state = .missing; return nil }
        // Platz im Arbeitsspeicher schaffen, SD braucht ihn
        ModelKit.shared.unload()
        state = .loading
        let startCG = start.flatMap { Diffusion.square512($0) }
        let result: CGImage? = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            do {
                let pipe = try await MainActor.run { () throws -> StableDiffusionPipeline in
                    if let p = self.pipeline { return p }
                    let c = MLModelConfiguration()
                    c.computeUnits = .cpuAndNeuralEngine
                    let p = try StableDiffusionPipeline(resourcesAt: res, controlNet: [], configuration: c,
                                                        disableSafety: true, reduceMemory: true)
                    self.pipeline = p
                    return p
                }
                try pipe.loadResources()
                var cfg = StableDiffusionPipeline.Configuration(prompt: prompt)
                cfg.negativePrompt = negative
                cfg.stepCount = steps
                cfg.seed = UInt32.random(in: 0...UInt32.max)
                cfg.guidanceScale = 7.5
                cfg.disableSafety = true
                cfg.schedulerType = .dpmSolverMultistepScheduler
                if let startCG {
                    cfg.startingImage = startCG
                    cfg.strength = strength
                }
                let images = try pipe.generateImages(configuration: cfg) { progress in
                    let p = Double(progress.step + 1) / Double(max(1, progress.stepCount))
                    Task { @MainActor in self.state = .generating(p) }
                    return true
                }
                pipe.unloadResources()
                return images.compactMap { $0 }.first
            } catch {
                await MainActor.run { self.state = .failed(error.localizedDescription) }
                return nil
            }
        }.value
        guard let cg = result, let data = UIImage(cgImage: cg).pngData() else {
            if case .failed = state {} else { state = .ready }
            return nil
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("LarpCam-SD-\(Int(Date().timeIntervalSince1970)).png")
        try? data.write(to: url)
        state = .ready
        return url
    }

    /// Mittiger Ausschnitt auf 512 × 512, so erwartet es SD 1.5
    static func square512(_ img: UIImage) -> CGImage? {
        guard let cg = img.cgImage else { return nil }
        let w = CGFloat(cg.width), h = CGFloat(cg.height), s = min(w, h)
        guard let crop = cg.cropping(to: CGRect(x: (w - s) / 2, y: (h - s) / 2, width: s, height: s)) else { return nil }
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        fmt.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: 512, height: 512), format: fmt).image { _ in
            UIImage(cgImage: crop).draw(in: CGRect(x: 0, y: 0, width: 512, height: 512))
        }.cgImage
    }
}

extension Diffusion: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                                totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let p = totalBytesExpectedToWrite > 0 ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : 0
        Task { @MainActor in self.state = .downloading(p) }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // Die Datei verschwindet nach dieser Methode, also sofort verschieben und entpacken
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let root = base.appendingPathComponent("StableDiffusion", isDirectory: true)
        let zip = base.appendingPathComponent("sd.zip")
        try? fm.createDirectory(at: base, withIntermediateDirectories: true)
        try? fm.removeItem(at: zip)
        do {
            try fm.moveItem(at: location, to: zip)
        } catch {
            Task { @MainActor in self.task = nil; self.state = .failed("Download konnte nicht gesichert werden") }
            return
        }
        Task { @MainActor in self.state = .unpacking }
        do {
            try? fm.removeItem(at: root)
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            try fm.unzipItem(at: zip, to: root)
            try? fm.removeItem(at: zip)
            var r = root
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? r.setResourceValues(values)
            Task { @MainActor in
                self.task = nil
                self.state = self.installed ? .ready : .failed("Paket unvollständig")
            }
        } catch {
            try? fm.removeItem(at: zip)
            Task { @MainActor in self.task = nil; self.state = .failed("Entpacken fehlgeschlagen") }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, (error as NSError).code != NSURLErrorCancelled else { return }
        Task { @MainActor in self.task = nil; self.state = .failed(error.localizedDescription) }
    }
}
