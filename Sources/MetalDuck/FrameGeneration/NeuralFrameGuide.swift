import CoreMedia
import CoreVideo
import Foundation
import Metal
import VideoToolbox

/// Small in-between frames from Apple's low-latency interpolation network (VideoToolbox, macOS 26).
///
/// The network understands what large moving things are, where optical flow only matches pixels: a
/// person crossing the screen 120 px per frame came out with torn legs and holes from flow alone.
/// Its pictures are soft, though, so they are used as a guide: `guideInBetween` takes sharp pixels
/// from the captures and from the flow's own frame wherever they agree with it.
///
/// It runs on the Neural Engine, about 6 ms per frame at 800 px on an M1 Pro however busy the GPU
/// is. Loading the model takes a second or two, so it happens in the background; until then, and on
/// Macs without it, frames are built from flow alone.
@available(macOS 26.0, *)
final class NeuralFrameGuide: @unchecked Sendable {
    struct Guide: @unchecked Sendable {
        let luma: MTLTexture
        let chroma: MTLTexture
        /// The moment the network drew, which is only close to the one asked for.
        let phase: Float
        fileprivate let backing: [AnyObject]
    }

    /// The network draws moments an eighth of the way apart.
    static let phaseSteps = 8
    private static let width = 800
    private static let keptFrames = 8
    private static let keptPairs = 8
    /// More than this waiting means it cannot keep up; newer pairs are left to flow alone.
    private static let maxWaiting = 10

    private struct Picture: @unchecked Sendable {
        let id: UInt64
        let buffer: CVPixelBuffer
        let textures: (MTLTexture, MTLTexture)
        let backing: [AnyObject]
    }

    private struct PairGuides {
        let previousID: UInt64
        let nextID: UInt64
        var guides: [Guide] = []
    }

    /// One loaded model, for one picture size.
    private final class Session: @unchecked Sendable {
        let processor = VTFrameProcessor()
        let width: Int
        let height: Int
        let sourcePool: CVPixelBufferPool
        let destinationPool: CVPixelBufferPool

        init?(width: Int, height: Int) {
            guard let configuration = VTLowLatencyFrameInterpolationConfiguration(
                frameWidth: width, frameHeight: height, numberOfInterpolatedFrames: 3
            ),
                  let source = Self.pool(configuration.sourcePixelBufferAttributes),
                  let destination = Self.pool(configuration.destinationPixelBufferAttributes),
                  (try? processor.startSession(configuration: configuration)) != nil else { return nil }
            self.width = width
            self.height = height
            sourcePool = source
            destinationPool = destination
        }

        deinit { processor.endSession() }

        private static func pool(_ required: [String: Any]) -> CVPixelBufferPool? {
            var attributes = required
            attributes[kCVPixelBufferPixelFormatTypeKey as String] = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            attributes[kCVPixelBufferMetalCompatibilityKey as String] = true
            attributes[kCVPixelBufferIOSurfacePropertiesKey as String] = [:] as [String: Any]
            var pool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &pool)
            return pool
        }
    }

    private let toVideo: MTLComputePipelineState
    private let textureCache: CVMetalTextureCache
    private let loadQueue = DispatchQueue(label: "com.metalduck.neural-guide.load", qos: .userInitiated)
    private let workQueue = DispatchQueue(label: "com.metalduck.neural-guide", qos: .userInteractive)

    private let lock = NSLock()
    private var session: Session?
    private var loadingSize: (Int, Int)?
    private var pictures: [Picture] = []
    private var pairs: [PairGuides] = []
    private var waiting = 0
    private var generation: UInt64 = 0

    init?(device: MTLDevice, library: MTLLibrary) {
        guard VTLowLatencyFrameInterpolationConfiguration.isSupported,
              let function = library.makeFunction(name: "rgbToVideo"),
              let pipeline = try? device.makeComputePipelineState(function: function) else { return nil }
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
        guard let cache else { return nil }
        toVideo = pipeline
        textureCache = cache
        // The usual sizes of a full-screen film on a MacBook; another size loads when it is met.
        load(width: Self.width, height: Self.height(for: 16.0 / 10.0))
    }

    /// Encodes the small copy of a capture that the network reads. False while its model loads.
    func prepare(texture: MTLTexture, id: UInt64, commandBuffer: MTLCommandBuffer) -> Bool {
        let height = Self.height(for: Double(texture.width) / Double(max(texture.height, 1)))
        let current: Session? = lock.withLock {
            guard let session, session.width == Self.width, session.height == height else { return nil }
            return session
        }
        guard let current else {
            load(width: Self.width, height: height)
            return false
        }
        guard let (buffer, luma, chroma, backing) = makePicture(from: current.sourcePool),
              let encoder = commandBuffer.makeComputeCommandEncoder() else { return false }
        encoder.setComputePipelineState(toVideo)
        encoder.setTexture(texture, index: 0)
        encoder.setTexture(luma, index: 1)
        encoder.setTexture(chroma, index: 2)
        // One thread per chroma sample: it writes four luma samples as well.
        encoder.dispatchThreads(
            MTLSize(width: chroma.width, height: chroma.height, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 16, height: 8, depth: 1)
        )
        encoder.endEncoding()
        lock.withLock {
            pictures.append(Picture(id: id, buffer: buffer, textures: (luma, chroma), backing: backing))
            if pictures.count > Self.keptFrames { pictures.removeFirst(pictures.count - Self.keptFrames) }
        }
        return true
    }

    /// Starts the in-betweens of a pair, whose pictures `commandBuffer` writes, for the moments
    /// that will be shown (0-1).
    func request(previousID: UInt64, nextID: UInt64, moments: [Double], after commandBuffer: MTLCommandBuffer) {
        let steps = Set(moments.map { min(max(Int(($0 * Double(Self.phaseSteps)).rounded()), 1), Self.phaseSteps - 1) }).sorted()
        lock.lock()
        guard !steps.isEmpty, waiting + steps.count <= Self.maxWaiting, let session,
              let previous = pictures.first(where: { $0.id == previousID }),
              let next = pictures.first(where: { $0.id == nextID }) else {
            lock.unlock()
            return
        }
        waiting += steps.count
        pairs.append(PairGuides(previousID: previousID, nextID: nextID))
        if pairs.count > Self.keptPairs { pairs.removeFirst(pairs.count - Self.keptPairs) }
        let generation = generation
        lock.unlock()

        commandBuffer.addCompletedHandler { [weak self] _ in
            guard let self else { return }
            self.workQueue.async {
                for step in steps {
                    let guide = self.draw(session, previous, next, step: step, generation: generation)
                    self.lock.withLock {
                        self.waiting -= 1
                        guard let guide, generation == self.generation,
                              let index = self.pairs.firstIndex(where: { $0.previousID == previousID && $0.nextID == nextID }) else { return }
                        self.pairs[index].guides.append(guide)
                    }
                }
            }
        }
    }

    /// The finished in-between nearest to `t`, if one is close enough.
    func guide(previousID: UInt64, nextID: UInt64, t: Float) -> Guide? {
        let guides = lock.withLock { pairs.last { $0.previousID == previousID && $0.nextID == nextID }?.guides ?? [] }
        guard let nearest = guides.min(by: { abs($0.phase - t) < abs($1.phase - t) }), abs(nearest.phase - t) < 0.14 else { return nil }
        return nearest
    }

    func reset() {
        lock.withLock {
            pictures.removeAll()
            pairs.removeAll()
            generation &+= 1
        }
    }

    // MARK: - Private

    private static func height(for aspect: Double) -> Int {
        let height = Int((Double(width) / max(aspect, 0.4)).rounded())
        // In steps of 16, so a window dragged to size does not load a model per pixel.
        return min(max((height + 8) / 16 * 16, 160), 1280)
    }

    private func load(width: Int, height: Int) {
        let isNew: Bool = lock.withLock {
            if let loadingSize, loadingSize == (width, height) { return false }
            loadingSize = (width, height)
            return true
        }
        guard isNew else { return }
        loadQueue.async { [weak self] in
            guard let self, self.lock.withLock({ self.loadingSize.map { $0 == (width, height) } ?? false }) else { return }
            let started = Date()
            let session = Session(width: width, height: height)
            self.lock.withLock {
                guard let session else { return }
                self.session = session
                self.pictures.removeAll()
                self.pairs.removeAll()
            }
            PipelineLog.shared.event("generate", session == nil
                ? "interpolation network unavailable at \(width)x\(height); in-betweens come from optical flow alone"
                : String(format: "interpolation network ready at %dx%d in %.1f s, on the Neural Engine", width, height, -started.timeIntervalSinceNow))
        }
    }

    private func draw(_ session: Session, _ previous: Picture, _ next: Picture, step: Int, generation: UInt64) -> Guide? {
        guard lock.withLock({ generation == self.generation }),
              let (buffer, luma, chroma, backing) = makePicture(from: session.destinationPool) else { return nil }
        let phase = Float(step) / Float(Self.phaseSteps)
        let time = { (value: Double) in CMTime(seconds: value / 24, preferredTimescale: 24_000) }
        let start = Double(previous.id)
        guard let source = VTFrameProcessorFrame(buffer: next.buffer, presentationTimeStamp: time(start + 1)),
              let before = VTFrameProcessorFrame(buffer: previous.buffer, presentationTimeStamp: time(start)),
              let destination = VTFrameProcessorFrame(buffer: buffer, presentationTimeStamp: time(start + Double(phase))),
              let parameters = VTLowLatencyFrameInterpolationParameters(
                  sourceFrame: source, previousFrame: before, interpolationPhase: [phase], destinationFrames: [destination]
              ) else { return nil }
        let done = DispatchSemaphore(value: 0)
        final class Outcome: @unchecked Sendable { var error: Error? }
        let outcome = Outcome()
        let started = Date()
        session.processor.process(parameters: parameters) { _, error in
            outcome.error = error
            done.signal()
        }
        done.wait()
        if let error = outcome.error {
            PipelineLog.shared.noteTiming("network failed: \(error.localizedDescription)", milliseconds: 0)
            return nil
        }
        PipelineLog.shared.noteTiming("network in-between", milliseconds: -started.timeIntervalSinceNow * 1000)
        return Guide(luma: luma, chroma: chroma, phase: phase, backing: backing + [buffer])
    }

    private func makePicture(from pool: CVPixelBufferPool) -> (CVPixelBuffer, MTLTexture, MTLTexture, [AnyObject])? {
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer) == kCVReturnSuccess, let buffer else { return nil }
        let usage = [kCVMetalTextureUsage as String: MTLTextureUsage([.shaderRead, .shaderWrite]).rawValue] as CFDictionary
        func plane(_ index: Int, _ format: MTLPixelFormat) -> (CVMetalTexture, MTLTexture)? {
            var wrapped: CVMetalTexture?
            CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault, textureCache, buffer, usage, format,
                CVPixelBufferGetWidthOfPlane(buffer, index), CVPixelBufferGetHeightOfPlane(buffer, index), index, &wrapped
            )
            guard let wrapped, let texture = CVMetalTextureGetTexture(wrapped) else { return nil }
            return (wrapped, texture)
        }
        guard let luma = plane(0, .r8Unorm), let chroma = plane(1, .rg8Unorm) else { return nil }
        return (buffer, luma.1, chroma.1, [luma.0, chroma.0])
    }
}
