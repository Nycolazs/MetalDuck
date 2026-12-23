import CoreMedia
import Foundation
import Metal
import MetalKit
import QuartzCore
import simd

private struct PresentUniforms {
    var contentScale: SIMD2<Float>
    var texelSize: SIMD2<Float>
    var sharpness: Float
}

struct RendererStats {
    var isRunning: Bool
    var frameGenerationEnabled: Bool
    var sourceFPS: Double
    var captureFPS: Double
    var presentFPS: Double
    var generatedFPS: Double
    var inputSize: CGSize
    var outputSize: CGSize
    var effectiveScale: Float
}

enum RendererCoordinatorError: Error {
    case shaderCompilationFailed
    case functionLookupFailed
    case pipelineCreationFailed
}

final class RendererCoordinator: NSObject {
    let settingsStore: SettingsStore
    var onStatsUpdate: ((RendererStats) -> Void)?
    var onGeometryUpdate: ((CGRect) -> Void)?
    var onError: ((Error) -> Void)?
    /// Called on the main thread when a session draws its first captured frame.
    var onFirstFrame: (@MainActor @Sendable () -> Void)?

    private let context: MetalContext
    private let captureService: FrameCaptureService

    private var captureConfiguration: CaptureConfiguration
    private var activeCaptureTarget: CaptureTarget

    private let upscaler: MetalFXSpatialUpscaler
    private let frameGenerationEngine: MetalFXFrameGenerationEngine
    /// Built on first use from the user's Lossless.dll; guarded by renderLock.
    private var losslessEngine: LosslessFrameGenerationEngine?
    private var losslessEngineLoading = false

    private weak var view: MTKView?


    private let statsLock = NSLock()
    private var rawCaptureFrameCounter: Int = 0
    private var presentFrameCounter: Int = 0
    private var generatedFrameCounter: Int = 0
    private var fpsWindowStart: CFTimeInterval = CACurrentMediaTime()

    private var upscaledScratchTexture: MTLTexture?
    private var currentFrameTexture: MTLTexture?

    /// A capture copied into a staging slot, kept so output can trail capture by a fixed delay.
    private struct BufferedFrame {
        let slot: Int
        let id: UInt64
        let time: CFTimeInterval
        let flowFrame: VisionFlowProvider.FlowFrame?
        /// First frame after a cut: nothing is built between it and the frame before.
        let newShot: Bool
    }

    private static let stagingSlots = 7
    /// Longer gaps mean the source was idle; only the last stretch of them is interpolated.
    private static let maxInterpolationSpan: Double = 0.1
    /// After a longer gap the source has moved on (it was paused, or macOS stalled), and motion
    /// between the two captures would be a guess. Animation held for three film frames is 125 ms.
    private static let longestBridgedGap: Double = 0.25
    private var stagedFrameTextures: [MTLTexture?] = Array(repeating: nil, count: stagingSlots)
    private var stagedFrameWriteIndex: Int = 0
    private var bufferedFrames: [BufferedFrame] = []
    private var nextFrameID: UInt64 = 0
    private var capturesThisSession = 0
    private var captureInterval: Double = 1.0 / 60.0
    private var recentCaptureIntervals: [Double] = []
    private var cadence = CadenceTracker()
    private var presentationDelay: Double = 0
    private var preferredScreenRate = 60
    /// When the frame being drawn will reach the screen.
    private var targetPresentTime: CFTimeInterval = 0

    /// Frames are drawn on a thread of their own, paced by a display link there. MTKView drew
    /// on the main thread and blocked there for a free drawable, about 8 of every 8.3 ms at
    /// 120 Hz, so any other main-thread work made the next frame miss its refresh.
    private let renderLock = NSLock()
    private var displayLink: CAMetalDisplayLink?
    private var firstFrameShown = false
    private var linkFrameRate = 0
    private var screenMaxFPS = 60
    private static let clearColor = MTLClearColor(red: 0.06, green: 0.07, blue: 0.08, alpha: 1.0)
    private var lastShownFrameID: UInt64?
    /// Frames whose pair with the frame before has been judged related or not, for the log.
    private var judgedPairs = Set<UInt64>()
    /// Frames whose pair with the frame before has had its difficulty logged.
    private var measuredPairs = Set<UInt64>()
    private var latestCaptureTime: CFTimeInterval = 0
    /// The source moment the frame being drawn depicts.
    private var presentedContentTime: CFTimeInterval = 0

    private var lastInputTexture: MTLTexture?
    private var lastOutputTexture: MTLTexture?
    private var lastEffectiveScale: Float = 1.0

    private var renderPipelineState: MTLRenderPipelineState
    private var linearSampler: MTLSamplerState
    private var nearestSampler: MTLSamplerState
    private var library: MTLLibrary

    private var running = false
    private var smoothedPresentFrameTime: Double = 1.0 / 60.0
    private var lastPresentHostTime: CFTimeInterval?
    private var dynamicScaleFactor: Float = 1.0
    private var loggedMetalFXFailure = false

    @MainActor
    init(
        view: MTKView,
        context: MetalContext,
        captureService: FrameCaptureService,
        captureConfiguration: CaptureConfiguration,
        settingsStore: SettingsStore,
        initialTarget: CaptureTarget
    ) throws {
        self.context = context
        self.captureService = captureService
        self.captureConfiguration = captureConfiguration
        self.settingsStore = settingsStore
        self.activeCaptureTarget = initialTarget

        self.upscaler = MetalFXSpatialUpscaler(device: context.device)
        let (pipelineState, linearSampler, nearestSampler, lib) = try Self.buildPresentationResources(
            device: context.device,
            pixelFormat: .bgra8Unorm
        )
        self.frameGenerationEngine = MetalFXFrameGenerationEngine(device: context.device, commandQueue: context.commandQueue, library: lib)

        self.renderPipelineState = pipelineState
        self.linearSampler = linearSampler
        self.nearestSampler = nearestSampler
        self.library = lib

        self.view = view

        super.init()

        configure(view: view)
        installCaptureCallbacks()
    }

    var isRunning: Bool {
        running
    }

    @MainActor
    func start() async throws {
        // Draw the clear colour while the stream spins up, as before.
        startDisplayLink()
        do {
            try await captureService.start()
        } catch {
            pauseDrawing()
            throw error
        }
        renderLock.withLock {
            running = true
            firstFrameShown = false
            resetFrameState()
            frameGenerationEngine.reset()
            losslessEngine?.reset()
            lastPresentHostTime = nil
            smoothedPresentFrameTime = 1.0 / 60.0
            dynamicScaleFactor = 1.0
        }
        let settings = settingsStore.snapshot()
        PipelineLog.shared.logSessionRunning(
            settings: settings,
            capture: captureConfiguration,
            target: activeCaptureTarget
        )
    }

    var capturedWindowID: CGWindowID? { captureService.capturedWindowID }

    @MainActor
    func stop() async {
        await captureService.stop()
        renderLock.withLock { running = false }
        let settings = settingsStore.snapshot()
        PipelineLog.shared.flush(
            reason: "session stopped",
            settings: settings,
            configuredCaptureFPS: captureConfiguration.framesPerSecond,
            targetPresentFPS: preferredPresentationFPS(for: settings)
        )
        renderLock.withLock {
            resetFrameState()
            frameGenerationEngine.reset()
            losslessEngine?.reset()
        }
        pauseDrawing()
    }

    /// The overlay is hidden whenever nothing runs, so its render loop stops too,
    /// instead of drawing the clear colour on the main thread at up to 120 fps.
    @MainActor
    private func pauseDrawing() {
        guard let link = displayLink, let layer = view?.layer as? CAMetalLayer else { return }
        displayLink = nil
        let parts = UncheckedBox((link, layer, context.commandQueue))
        RenderThread.shared.perform {
            let (link, layer, queue) = parts.value
            link.invalidate()
            // Leave a clear frame behind, so the next start does not flash the last picture.
            guard let drawable = layer.nextDrawable(),
                  let commandBuffer = queue.makeCommandBuffer() else { return }
            let pass = Self.renderPass(for: drawable)
            commandBuffer.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
            commandBuffer.present(drawable)
            commandBuffer.commit()
        }
    }

    @MainActor
    private func startDisplayLink() {
        guard displayLink == nil, let view, let layer = view.layer as? CAMetalLayer else { return }
        let screenFPS = view.window?.screen?.maximumFramesPerSecond ?? NSScreen.main?.maximumFramesPerSecond ?? 60
        renderLock.withLock {
            screenMaxFPS = screenFPS
            linkFrameRate = 0
        }
        updateDrawableSize()
        // CAMetalDisplayLink hands each callback a drawable and the exact time it will be on
        // screen, about 41 ms ahead here whatever latency it is asked for. A plain display
        // link with nextDrawable() got frames out 8 to 17 ms sooner, but blocked on the
        // drawable, let 4 to 17 frames a second slip, and timed motion 5 to 10 times worse.
        let link = CAMetalDisplayLink(metalLayer: layer)
        link.delegate = self
        link.preferredFrameLatency = 1
        Self.apply(frameRate: preferredPresentationFPS(for: settingsStore.snapshot()), to: link)
        displayLink = link
        let box = UncheckedBox(link)
        RenderThread.shared.perform {
            box.value.add(to: .current, forMode: .default)
        }
    }

    private static func apply(frameRate: Int, to link: CAMetalDisplayLink) {
        let rate = Float(max(frameRate, 1))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(rate, 30), maximum: rate, preferred: rate)
    }

    private static func renderPass(for drawable: CAMetalDrawable) -> MTLRenderPassDescriptor {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = clearColor
        pass.colorAttachments[0].storeAction = .store
        return pass
    }

    @MainActor
    func reconfigureCapture(target: CaptureTarget) async throws {
        activeCaptureTarget = target
        try await captureService.reconfigure(target: target)
    }

    @MainActor
    func reconfigureCapture(configuration: CaptureConfiguration) async throws {
        renderLock.withLock { captureConfiguration = configuration }
        try await captureService.reconfigure(configuration: configuration)
    }

    @MainActor
    private func configure(view: MTKView) {
        view.device = context.device
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = Self.clearColor
        view.framebufferOnly = false
        // The view only hosts the Metal layer and keeps its drawable sized to the window.
        // Frames come from the display link (`startDisplayLink`), never from MTKView itself.
        view.enableSetNeedsDisplay = false
        view.isPaused = true
        // MTKView only resizes its drawable while it draws itself. Paused, the drawable stayed
        // at its first size (2560x1600) and the layer stretched it to the window.
        view.autoResizeDrawable = false
        view.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(viewGeometryChanged(_:)),
            name: NSView.frameDidChangeNotification, object: view
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(viewGeometryChanged(_:)),
            name: NSWindow.didChangeBackingPropertiesNotification, object: nil
        )
        updateDrawableSize()
    }

    @MainActor @objc
    private func viewGeometryChanged(_ notification: Notification) {
        if let window = notification.object as? NSWindow, window !== view?.window {
            return
        }
        updateDrawableSize()
    }

    /// One drawable pixel per screen pixel of the overlay. Changed under the render lock, so a
    /// frame is never drawn halfway through a resize.
    @MainActor
    private func updateDrawableSize() {
        guard let view else { return }
        let backing = view.convertToBacking(view.bounds).size
        let size = CGSize(width: max(1, backing.width.rounded()), height: max(1, backing.height.rounded()))
        // Set on the layer itself: MTKView passes its own `drawableSize` on only when it draws.
        guard let layer = view.layer as? CAMetalLayer, layer.drawableSize != size else { return }
        renderLock.withLock { layer.drawableSize = size }
        if running {
            PipelineLog.shared.event("output", "drawable \(Int(size.width))x\(Int(size.height)), one pixel per screen pixel")
        }
    }

    private func installCaptureCallbacks() {
        captureService.onFrame = { [weak self] frame in
            guard let self else { return }

            let arrival = CACurrentMediaTime()
            self.statsLock.lock()
            self.rawCaptureFrameCounter += 1
            self.statsLock.unlock()

            self.onGeometryUpdate?(frame.targetRect)
            self.ingest(frame: frame, arrival: arrival)
        }

        captureService.onError = { [weak self] error in
            PipelineLog.shared.event("capture", "stream stopped with error: \(error.localizedDescription)")
            if let self {
                let settings = self.settingsStore.snapshot()
                PipelineLog.shared.flush(
                    reason: "capture error",
                    settings: settings,
                    configuredCaptureFPS: self.captureConfiguration.framesPerSecond,
                    targetPresentFPS: self.preferredPresentationFPS(for: settings)
                )
            }
            if let self {
                self.renderLock.withLock { self.running = false }
            }
            self?.onError?(error)
        }
    }

    /// Stages a captured frame as soon as it arrives, on the capture queue. Its optical flow
    /// then starts up to a refresh sooner than when frames waited for the next draw, and
    /// output can trail capture by that much less.
    private func ingest(frame: CapturedFrame, arrival: CFTimeInterval) {
        renderLock.lock()
        defer { renderLock.unlock() }
        guard running, let commandBuffer = context.commandQueue.makeCommandBuffer() else { return }
        let settings = settingsStore.snapshot()
        if stageCurrentFrameTexture(
            commandBuffer: commandBuffer,
            frame: frame,
            arrival: arrival,
            frameGenerationEnabled: settings.frameGenerationEnabled
        ) != nil {
            lastInputTexture = frame.texture
        }
        commandBuffer.commit()
    }

    private func resetFrameState() {
        upscaledScratchTexture = nil
        stagedFrameTextures = Array(repeating: nil, count: Self.stagingSlots)
        stagedFrameWriteIndex = 0
        bufferedFrames.removeAll()
        captureInterval = 1.0 / Double(max(captureConfiguration.framesPerSecond, 1))
        recentCaptureIntervals.removeAll()
        cadence.reset()
        presentationDelay = 0
        capturesThisSession = 0
        lastShownFrameID = nil
        currentFrameTexture = nil
        lastInputTexture = nil
        lastOutputTexture = nil
        lastEffectiveScale = 1.0

        statsLock.lock()
        rawCaptureFrameCounter = 0
        presentFrameCounter = 0
        generatedFrameCounter = 0
        fpsWindowStart = CACurrentMediaTime()
        statsLock.unlock()
    }

    private static func buildPresentationResources(
        device: MTLDevice,
        pixelFormat: MTLPixelFormat
    ) throws -> (MTLRenderPipelineState, MTLSamplerState, MTLSamplerState, MTLLibrary) {
        let source = try loadPresentShaderSource()

        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: source, options: nil)
        } catch {
            throw RendererCoordinatorError.shaderCompilationFailed
        }

        guard let vertexFunction = library.makeFunction(name: "vertexFullscreen"),
              let fragmentFunction = library.makeFunction(name: "fragmentPresent") else {
            throw RendererCoordinatorError.functionLookupFailed
        }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        descriptor.colorAttachments[0].pixelFormat = pixelFormat

        let pipelineState: MTLRenderPipelineState
        do {
            pipelineState = try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            throw RendererCoordinatorError.pipelineCreationFailed
        }

        let linearSamplerDescriptor = MTLSamplerDescriptor()
        linearSamplerDescriptor.minFilter = .linear
        linearSamplerDescriptor.magFilter = .linear
        linearSamplerDescriptor.mipFilter = .notMipmapped
        linearSamplerDescriptor.sAddressMode = .clampToEdge
        linearSamplerDescriptor.tAddressMode = .clampToEdge

        let nearestSamplerDescriptor = MTLSamplerDescriptor()
        nearestSamplerDescriptor.minFilter = .nearest
        nearestSamplerDescriptor.magFilter = .nearest
        nearestSamplerDescriptor.mipFilter = .notMipmapped
        nearestSamplerDescriptor.sAddressMode = .clampToEdge
        nearestSamplerDescriptor.tAddressMode = .clampToEdge

        guard let linearSampler = device.makeSamplerState(descriptor: linearSamplerDescriptor),
              let nearestSampler = device.makeSamplerState(descriptor: nearestSamplerDescriptor) else {
            throw RendererCoordinatorError.pipelineCreationFailed
        }

        return (pipelineState, linearSampler, nearestSampler, library)
    }

    private static func loadPresentShaderSource() throws -> String {
        let resourceLocations: [(name: String, subdirectory: String?)] = [
            ("Present", "Rendering/Shaders"),
            ("Present", "Shaders"),
            ("Present", nil)
        ]

        if let bundle = Bundle.safeModule {
            for location in resourceLocations {
                if let url = bundle.url(
                    forResource: location.name,
                    withExtension: "metal",
                    subdirectory: location.subdirectory
                ),
                   let source = try? String(contentsOf: url, encoding: .utf8) {
                    return source
                }
            }
        }

        // Guaranteed fallback to keep startup resilient when SPM resource path differs.
        return """
#include <metal_stdlib>
using namespace metal;

struct PresentUniforms {
    float2 contentScale;
    float2 texelSize;
    float sharpness;
};

struct VertexOut {
    float4 position [[position]];
    float2 uv;
};

vertex VertexOut vertexFullscreen(uint vertexID [[vertex_id]], constant PresentUniforms &uniforms [[buffer(0)]]) {
    constexpr float2 positions[3] = {
        float2(-1.0, -1.0),
        float2(3.0, -1.0),
        float2(-1.0, 3.0)
    };

    constexpr float2 uvs[3] = {
        float2(0.0, 1.0),
        float2(2.0, 1.0),
        float2(0.0, -1.0)
    };

    VertexOut out;
    float2 position = positions[vertexID];
    position *= uniforms.contentScale;
    out.position = float4(position, 0.0, 1.0);
    out.uv = uvs[vertexID];
    return out;
}

fragment float4 fragmentPresent(
    VertexOut in [[stage_in]],
    texture2d<float> source [[texture(0)]],
    sampler sourceSampler [[sampler(0)]],
    constant PresentUniforms &uniforms [[buffer(0)]]
) {
    float2 uv = saturate(in.uv);
    float3 center = source.sample(sourceSampler, uv).rgb;
    if (uniforms.sharpness <= 0.001) {
        return float4(center, 1.0);
    }

    float2 tx = uniforms.texelSize;
    float3 north = source.sample(sourceSampler, saturate(uv + float2(0.0, -tx.y))).rgb;
    float3 south = source.sample(sourceSampler, saturate(uv + float2(0.0, tx.y))).rgb;
    float3 east = source.sample(sourceSampler, saturate(uv + float2(tx.x, 0.0))).rgb;
    float3 west = source.sample(sourceSampler, saturate(uv + float2(-tx.x, 0.0))).rgb;
    float3 neighbors = (north + south + east + west) * 0.25;
    float amount = uniforms.sharpness * 1.35;
    float3 sharpened = center + (center - neighbors) * amount;
    return float4(clamp(sharpened, float3(0.0), float3(1.0)), 1.0);
}
"""
    }

    private func ensureReusableTexture(
        texture: inout MTLTexture?,
        width: Int,
        height: Int,
        pixelFormat: MTLPixelFormat
    ) -> MTLTexture? {
        if let texture,
           texture.width == width,
           texture.height == height,
           texture.pixelFormat == pixelFormat {
            return texture
        }

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
        descriptor.storageMode = .private

        texture = context.device.makeTexture(descriptor: descriptor)
        return texture
    }

    private func encodeTextureCopy(
        commandBuffer: MTLCommandBuffer,
        from sourceTexture: MTLTexture,
        to destinationTexture: MTLTexture
    ) {
        guard let blit = commandBuffer.makeBlitCommandEncoder() else {
            return
        }

        blit.copy(
            from: sourceTexture,
            sourceSlice: 0,
            sourceLevel: 0,
            sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
            sourceSize: MTLSize(width: sourceTexture.width, height: sourceTexture.height, depth: 1),
            to: destinationTexture,
            destinationSlice: 0,
            destinationLevel: 0,
            destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0)
        )

        blit.endEncoding()
    }

    private func encodeNativeResample(
        commandBuffer: MTLCommandBuffer,
        sourceTexture: MTLTexture,
        destinationTexture: MTLTexture,
        samplingMode: SamplingMode
    ) {
        let renderPass = MTLRenderPassDescriptor()
        renderPass.colorAttachments[0].texture = destinationTexture
        renderPass.colorAttachments[0].loadAction = .dontCare
        renderPass.colorAttachments[0].storeAction = .store

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPass) else {
            return
        }

        encoder.setRenderPipelineState(renderPipelineState)

        var uniforms = PresentUniforms(
            contentScale: SIMD2<Float>(1.0, 1.0),
            texelSize: SIMD2<Float>(
                1.0 / Float(max(1, sourceTexture.width)),
                1.0 / Float(max(1, sourceTexture.height))
            ),
            sharpness: 0.0
        )

        encoder.setVertexBytes(&uniforms, length: MemoryLayout<PresentUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<PresentUniforms>.stride, index: 0)
        encoder.setFragmentTexture(sourceTexture, index: 0)

        let sampler = samplingMode == .nearest ? nearestSampler : linearSampler
        encoder.setFragmentSamplerState(sampler, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    private func stageCurrentFrameTexture(
        commandBuffer: MTLCommandBuffer,
        frame: CapturedFrame,
        arrival: CFTimeInterval,
        frameGenerationEnabled: Bool
    ) -> MTLTexture? {
        let sourceTexture = frame.texture
        latestCaptureTime = captureTime(for: frame.timestamp, arrival: arrival)
        if !frameGenerationEnabled {
            currentFrameTexture = sourceTexture
            bufferedFrames.removeAll()
            return sourceTexture
        }

        let slot = stagedFrameWriteIndex
        bufferedFrames.removeAll { $0.slot == slot }
        if let newest = bufferedFrames.last,
           let newestTexture = stagedFrameTextures[newest.slot],
           newestTexture.width != sourceTexture.width ||
           newestTexture.height != sourceTexture.height ||
           newestTexture.pixelFormat != sourceTexture.pixelFormat {
            bufferedFrames.removeAll()
        }

        guard let writeTexture = ensureStagedTexture(
            index: slot,
            width: sourceTexture.width,
            height: sourceTexture.height,
            pixelFormat: sourceTexture.pixelFormat
        ) else {
            return nil
        }

        encodeTextureCopy(
            commandBuffer: commandBuffer,
            from: sourceTexture,
            to: writeTexture
        )

        var time = cadence.time(for: latestCaptureTime)
        PipelineLog.shared.noteTiming(
            cadence.isLocked ? "frame moved to beat" : "frame off beat",
            milliseconds: (latestCaptureTime - time) * 1000
        )
        PipelineLog.shared.noteTiming("picture behind source", milliseconds: presentationDelay * 1000)
        PipelineLog.shared.noteTiming("flow ready after frame", milliseconds: frameGenerationEngine.flowReadyLatency * 1000)
        if let newest = bufferedFrames.last {
            time = max(time, newest.time + 0.001)
            let delta = time - newest.time
            if delta < Self.maxInterpolationSpan * 2.5 {
                recentCaptureIntervals.append(delta)
                if recentCaptureIntervals.count > 24 {
                    recentCaptureIntervals.removeFirst(recentCaptureIntervals.count - 24)
                }
                // A high percentile, so the next capture has nearly always arrived by the
                // time output reaches it, even when the source cadence wobbles.
                let sorted = recentCaptureIntervals.sorted()
                let upper = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.85))]
                captureInterval = min(max(upper, 1.0 / 240.0), Self.maxInterpolationSpan)
            }
        }

        nextFrameID &+= 1
        capturesThisSession += 1
        let settings = settingsStore.snapshot()
        // Lossless FG finds its own motion, so flow and the network only serve MetalDuck's engine.
        let isLossless = losslessEngine != nil && settings.frameGenerationEngine == .lossless
        frameGenerationEngine.usesNetwork = !isLossless && settings.artifactGuard != .off
        let flowFrame = frameGenerationEngine.prepareFlowFrame(
            from: writeTexture,
            id: nextFrameID,
            time: time,
            commandBuffer: commandBuffer
        )
        if frame.startsNewShot {
            PipelineLog.shared.noteTiming("cuts between shots", milliseconds: 0)
        } else if !isLossless, let flowFrame, let previous = bufferedFrames.last, let previousFlowFrame = previous.flowFrame {
            frameGenerationEngine.requestFlow(
                previous: previousFlowFrame, next: flowFrame,
                moments: momentsToShow(from: previous.time, to: time), after: commandBuffer
            )
        }

        bufferedFrames.append(BufferedFrame(
            slot: slot,
            id: nextFrameID,
            time: time,
            flowFrame: flowFrame,
            newShot: frame.startsNewShot
        ))
        if bufferedFrames.count > Self.stagingSlots {
            bufferedFrames.removeFirst(bufferedFrames.count - Self.stagingSlots)
        }
        stagedFrameWriteIndex = (slot + 1) % Self.stagingSlots
        currentFrameTexture = writeTexture
        return writeTexture
    }

    /// The moments (0-1) between two captures at which output will draw, going by its present pace.
    private func momentsToShow(from older: CFTimeInterval, to newer: CFTimeInterval) -> [Double] {
        guard linkFrameRate > 0, presentationDelay > 0, targetPresentTime > 0 else { return [] }
        let start = max(older, newer - Self.maxInterpolationSpan)
        let tick = 1 / Double(min(linkFrameRate, screenMaxFPS))
        let shownNow = targetPresentTime - presentationDelay
        var moment = shownNow + max(((start - shownNow) / tick).rounded(.up), 0) * tick
        var moments: [Double] = []
        while moment < newer, moments.count < 12 {
            let t = (moment - start) / max(newer - start, 0.001)
            if t > 0.03, t < 0.97 { moments.append(t) }
            moment += tick
        }
        return moments
    }

    /// Capture time on the host clock. ScreenCaptureKit stamps frames with it; anything else
    /// that looks off falls back to when the frame reached us.
    private func captureTime(for timestamp: CMTime, arrival: CFTimeInterval) -> CFTimeInterval {
        let seconds = CMTimeGetSeconds(timestamp)
        if seconds.isFinite, abs(arrival - seconds) < 0.25 {
            return seconds
        }
        return arrival
    }

    private func ensureStagedTexture(
        index: Int,
        width: Int,
        height: Int,
        pixelFormat: MTLPixelFormat
    ) -> MTLTexture? {
        if let texture = stagedFrameTextures[index],
           texture.width == width,
           texture.height == height,
           texture.pixelFormat == pixelFormat {
            return texture
        }

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
        descriptor.storageMode = .private

        let texture = context.device.makeTexture(descriptor: descriptor)
        stagedFrameTextures[index] = texture
        return texture
    }

    private func presentationScale(
        sourceTexture: MTLTexture,
        drawableSize: CGSize
    ) -> SIMD2<Float> {
        let sourceAspect = Float(sourceTexture.width) / Float(max(1, sourceTexture.height))
        let drawableAspect = Float(drawableSize.width) / Float(max(1, drawableSize.height))

        // Fill output to avoid visible black bars; this crops the longer axis.
        if sourceAspect > drawableAspect {
            return SIMD2<Float>(sourceAspect / drawableAspect, 1.0)
        }

        return SIMD2<Float>(1.0, drawableAspect / sourceAspect)
    }

    private func updatePresentFrameTime() {
        let now = CACurrentMediaTime()
        if let lastPresentHostTime {
            let delta = max(1.0 / 240.0, now - lastPresentHostTime)
            smoothedPresentFrameTime = (smoothedPresentFrameTime * 0.9) + (delta * 0.1)
        }
        lastPresentHostTime = now
    }

    private func effectiveScale(
        for settings: RenderSettings,
        inputTexture: MTLTexture,
        drawableSize: CGSize
    ) -> Float {
        let manualScale = max(0.5, min(settings.outputScale, 3.0))
        let baseScale: Float

        if settings.matchOutputResolution {
            let drawableWidth = max(1.0, Float(drawableSize.width))
            let drawableHeight = max(1.0, Float(drawableSize.height))
            let scaleX = drawableWidth / Float(max(1, inputTexture.width))
            let scaleY = drawableHeight / Float(max(1, inputTexture.height))
            // In match mode, keep fit-to-window as the base and allow manualScale
            // as a multiplicative bias so user changes always have visible effect.
            let fitScale = max(0.5, min(min(scaleX, scaleY), 3.0))
            // The factor can lower the output below the fit (cheaper), but never above it:
            // pixels past the drawable are rendered, then thrown away when drawn. On a
            // full-screen 4× session that was about a third of the GPU's work per frame.
            baseScale = max(0.5, min(fitScale * manualScale, fitScale))
        } else {
            baseScale = manualScale
        }

        guard settings.dynamicResolutionEnabled else {
            dynamicScaleFactor = 1.0
            return baseScale
        }

        let targetFPS = Double(max(settings.targetPresentationFPS, 30))
        let targetFrameTime = 1.0 / targetFPS

        if smoothedPresentFrameTime > (targetFrameTime * 1.06) {
            dynamicScaleFactor -= 0.02
        } else if smoothedPresentFrameTime < (targetFrameTime * 0.92) {
            dynamicScaleFactor += 0.01
        }

        dynamicScaleFactor = max(settings.dynamicScaleMinimum, min(dynamicScaleFactor, settings.dynamicScaleMaximum))
        return baseScale * dynamicScaleFactor
    }

    private func preferredPresentationFPS(for settings: RenderSettings) -> Int {
        let userTarget = max(settings.targetPresentationFPS, 1)
        let configuredCaptureFPS = max(captureConfiguration.framesPerSecond, 1)

        guard settings.frameGenerationEnabled else {
            return userTarget
        }

        let multiplier: Int
        switch settings.frameGenerationMode {
        case .x2: multiplier = 2
        case .x3: multiplier = 3
        case .x4: multiplier = 4
        }
        
        let fgCeiling = configuredCaptureFPS * multiplier
        return min(userTarget, fgCeiling)
    }

    private func upscaleIfNeeded(
        commandBuffer: MTLCommandBuffer,
        inputTexture: MTLTexture,
        scratchBuffer: inout MTLTexture?,
        settings: RenderSettings,
        scale: Float
    ) -> (texture: MTLTexture, fellBack: Bool) {
        let outputWidth = max(1, Int(Float(inputTexture.width) * scale))
        let outputHeight = max(1, Int(Float(inputTexture.height) * scale))

        if outputWidth == inputTexture.width, outputHeight == inputTexture.height {
            return (inputTexture, false)
        }

        switch settings.upscalingAlgorithm {
        case .nativeLinear:
            guard let outputTexture = ensureReusableTexture(
                texture: &scratchBuffer,
                width: outputWidth,
                height: outputHeight,
                pixelFormat: inputTexture.pixelFormat
            ) else {
                return (inputTexture, false)
            }

            encodeNativeResample(
                commandBuffer: commandBuffer,
                sourceTexture: inputTexture,
                destinationTexture: outputTexture,
                samplingMode: settings.samplingMode
            )
            return (outputTexture, false)

        case .metalFXSpatial, .metalFXTemporal:
            guard let outputTexture = ensureReusableTexture(
                texture: &scratchBuffer,
                width: outputWidth,
                height: outputHeight,
                pixelFormat: inputTexture.pixelFormat
            ) else {
                return (inputTexture, true)
            }

            do {
                try upscaler.encode(
                    commandBuffer: commandBuffer,
                    inputTexture: inputTexture,
                    outputTexture: outputTexture
                )
                return (outputTexture, false)
            } catch {
                if !loggedMetalFXFailure {
                    loggedMetalFXFailure = true
                    PipelineLog.shared.event("upscale", "MetalFX failed: \(error.localizedDescription)")
                }
                return (inputTexture, true)
            }
        }
    }

    private func resolvePresentation(
        commandBuffer: MTLCommandBuffer,
        settings: RenderSettings
    ) -> (texture: MTLTexture, isGenerated: Bool)? {
        guard let currentTexture = currentFrameTexture else { return nil }
        presentedContentTime = latestCaptureTime

        guard settings.frameGenerationEnabled, bufferedFrames.count >= 2 else {
            PipelineLog.shared.notePresent(.passthrough)
            return (currentTexture, false)
        }

        // Output trails capture by one interval plus the time flow takes, so the pair around
        // the displayed moment is already captured and usually already has its own flow.
        // The ring only reaches a few captures back, which caps the delay.
        // Flow took 80-100 ms while a browser kept the GPU busy; waiting only 50 ms for it drew
        // most frames with the motion of the pair before. A new session has no measurement yet
        // and starts from a guess, since the delay can only drift afterwards.
        let measuredLatency = frameGenerationEngine.flowReadyLatency
        let flowLatency = measuredLatency > 0 ? min(measuredLatency, 0.09) : 0.06
        // The frame is timed for when it reaches the screen, which is this far from now.
        // Those captures do not exist yet, so the delay also covers the lead.
        let lead = min(max(targetPresentTime - CACurrentMediaTime(), 0), 0.1)
        let targetDelay = min(captureInterval + flowLatency + 0.004, captureInterval * Double(Self.stagingSlots - 2)) + lead
        // Any change in delay shows up as a change in speed, so it only drifts: up by at most
        // 3% of real time when frames are coming in late, down by 1% when there is room. A
        // jump, which the old rule made whenever the target moved 30 ms, is a visible skip.
        if presentationDelay == 0 || abs(targetDelay - presentationDelay) > 0.15 {
            presentationDelay = targetDelay
        } else {
            // A session's first moments show how long flow takes here; get there quickly.
            let isSettling = capturesThisSession < 45
            presentationDelay += min(max(targetDelay - presentationDelay, -0.0001), isSettling ? 0.0015 : 0.00025)
        }
        let displayTime = targetPresentTime - presentationDelay

        guard let index = bufferedFrames.lastIndex(where: { $0.time <= displayTime }),
              index < bufferedFrames.count - 1 else {
            let shown = displayTime < bufferedFrames[0].time ? bufferedFrames[0] : bufferedFrames[bufferedFrames.count - 1]
            presentedContentTime = shown.time
            return presentCapturedFrame(shown) ?? (currentTexture, false)
        }

        let older = bufferedFrames[index]
        let newer = bufferedFrames[index + 1]
        guard let olderTexture = stagedFrameTextures[older.slot],
              let newerTexture = stagedFrameTextures[newer.slot] else {
            PipelineLog.shared.notePresent(.passthrough)
            return (currentTexture, false)
        }

        // A cut, or two frames the motion search could not relate at all (a flash, a jump, a
        // cut the brightness check missed): hold the old picture until the new one's moment,
        // as the video itself does. Building frames between them only warps two unrelated
        // pictures into each other.
        if startsNewShot(older, newer) {
            presentedContentTime = older.time
            return presentCapturedFrame(older) ?? (olderTexture, false)
        }

        presentedContentTime = displayTime
        let start = max(older.time, newer.time - Self.maxInterpolationSpan)
        let t = Float(min(max((displayTime - start) / max(newer.time - start, 0.001), 0), 1))
        if t <= 0.02 {
            return presentCapturedFrame(older) ?? (olderTexture, false)
        }
        if t >= 0.98 {
            return presentCapturedFrame(newer) ?? (newerTexture, false)
        }
        lastShownFrameID = nil

        let previousFrame = GenerationFrame(texture: olderTexture, id: older.id)
        let nextFrame = GenerationFrame(texture: newerTexture, id: newer.id)
        let attempt: FrameInterpolationAttempt
        if settings.frameGenerationEngine == .lossless, let losslessEngine {
            attempt = losslessEngine.attemptInterpolation(
                commandBuffer: commandBuffer,
                previous: previousFrame,
                next: nextFrame,
                t: t,
                multiplier: settings.frameGenerationMode.multiplier,
                performance: settings.losslessPerformance,
                flowScale: settings.losslessFlowScale
            )
        } else {
            attempt = frameGenerationEngine.attemptInterpolation(
                commandBuffer: commandBuffer,
                previous: previousFrame,
                next: nextFrame,
                t: t,
                shotStartID: shotStart(atOrBefore: older.id),
                artifactGuard: settings.artifactGuard
            )
        }
        switch attempt {
        case .produced(let interpolated, let flowWidth, let flowHeight, let flowFrameID, let latestCaptureID):
            noteDifficulty(olderID: older.id, newerID: newer.id, artifactGuard: settings.artifactGuard)
            PipelineLog.shared.notePresent(.flow(
                t: t,
                flowWidth: flowWidth,
                flowHeight: flowHeight,
                flowFrameID: flowFrameID,
                latestCaptureID: latestCaptureID
            ))
            return (interpolated, true)
        case .failed(let reason):
            // No motion for this pair yet. Mixing the two captures showed everything that moves
            // twice, so show the nearer real one.
            PipelineLog.shared.noteTiming("no in-between: \(reason)", milliseconds: 0)
            let nearer = t < 0.5 ? older : newer
            presentedContentTime = nearer.time
            return presentCapturedFrame(nearer) ?? (olderTexture, false)
        }
    }

    /// Logs once per pair how much of it no motion fits, and how far the artifact guard drew
    /// its in-betweens toward the real frames (the shader applies the same curve).
    private func noteDifficulty(olderID: UInt64, newerID: UInt64, artifactGuard: ArtifactGuard) {
        guard !measuredPairs.contains(newerID),
              let share = frameGenerationEngine.pairDifficulty(previousID: olderID, nextID: newerID) else { return }
        measuredPairs.insert(newerID)
        if measuredPairs.count > 64 {
            measuredPairs.remove(measuredPairs.min()!)
        }
        PipelineLog.shared.noteTiming("hard-to-follow area %", milliseconds: share * 100)
        if let range = artifactGuard.calmRange {
            let x = min(max((share - Double(range.from)) / Double(range.full - range.from), 0), 1)
            PipelineLog.shared.noteTiming("calmed toward real frames %", milliseconds: x * x * (3 - 2 * x) * 100)
        }
    }

    private func startsNewShot(_ older: BufferedFrame, _ newer: BufferedFrame) -> Bool {
        if newer.newShot || newer.time - older.time > Self.longestBridgedGap {
            return true
        }
        let unrelated = frameGenerationEngine.framesUnrelated(previousID: older.id, nextID: newer.id)
        guard let unrelated else {
            return false
        }
        // Logged once per pair: this runs for every pair each time output looks for a shot start.
        if !judgedPairs.contains(newer.id) {
            judgedPairs.insert(newer.id)
            if judgedPairs.count > 64 {
                judgedPairs.remove(judgedPairs.min()!)
            }
            if let share = frameGenerationEngine.unmatchedShare(previousID: older.id, nextID: newer.id) {
                PipelineLog.shared.noteTiming("unmatched detail %", milliseconds: share * 100)
            }
            if unrelated {
                PipelineLog.shared.noteTiming("frames with nothing in common", milliseconds: 0)
            }
        }
        return unrelated
    }

    /// The first frame of the shot that `id` belongs to, so motion is never borrowed across a cut.
    private func shotStart(atOrBefore id: UInt64) -> UInt64 {
        var start: UInt64 = 0
        for index in bufferedFrames.indices.dropFirst() where bufferedFrames[index].id <= id {
            if startsNewShot(bufferedFrames[index - 1], bufferedFrames[index]) {
                start = bufferedFrames[index].id
            }
        }
        if let first = bufferedFrames.first, first.newShot, first.id <= id {
            start = max(start, first.id)
        }
        return start
    }

    private func presentCapturedFrame(
        _ frame: BufferedFrame
    ) -> (texture: MTLTexture, isGenerated: Bool)? {
        guard let texture = stagedFrameTextures[frame.slot] else { return nil }
        PipelineLog.shared.notePresent(lastShownFrameID == frame.id ? .repeated : .passthrough)
        lastShownFrameID = frame.id
        return (texture, false)
    }

    private func publishStatsIfNeeded(
        frameGenerationEnabled: Bool,
        isGeneratedFrame: Bool,
        inputTexture: MTLTexture,
        outputTexture: MTLTexture,
        effectiveScale: Float
    ) {
        let now = CACurrentMediaTime()

        statsLock.lock()
        presentFrameCounter += 1
        if isGeneratedFrame {
            generatedFrameCounter += 1
        }

        let elapsed = now - fpsWindowStart
        if elapsed >= 1.0 {
            let captureFPS = Double(rawCaptureFrameCounter) / elapsed
            let presentFPS = Double(presentFrameCounter) / elapsed
            let generatedFPS = Double(generatedFrameCounter) / elapsed
            let sourceFPS = captureFPS
            rawCaptureFrameCounter = 0
            presentFrameCounter = 0
            generatedFrameCounter = 0
            fpsWindowStart = now
            statsLock.unlock()

            onStatsUpdate?(RendererStats(
                isRunning: running,
                frameGenerationEnabled: frameGenerationEnabled,
                sourceFPS: sourceFPS,
                captureFPS: captureFPS,
                presentFPS: presentFPS,
                generatedFPS: generatedFPS,
                inputSize: CGSize(width: inputTexture.width, height: inputTexture.height),
                outputSize: CGSize(width: outputTexture.width, height: outputTexture.height),
                effectiveScale: effectiveScale
            ))

            return
        }

        statsLock.unlock()
    }
}

extension RendererCoordinator {
    /// Builds the Lossless FG engine from the imported Lossless.dll, off the main thread.
    /// Until it is ready (or if it fails) frame generation keeps using MetalDuck's engine.
    @MainActor
    func prepareLosslessEngine(completion: @escaping @MainActor (Result<Void, Error>) -> Void) {
        let ready = renderLock.withLock { () -> Bool? in
            if losslessEngine != nil { return true }
            if losslessEngineLoading { return nil }
            losslessEngineLoading = true
            return false
        }
        switch ready {
        case true?:
            completion(.success(()))
            return
        case nil:
            return
        case false?:
            break
        }

        let device = context.device
        let dllURL = LosslessScalingLibrary.installedURL
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) {
                Result<LosslessFrameGenerationEngine, Error> {
                    try LosslessFrameGenerationEngine(device: device, dllURL: dllURL)
                }
            }.value
            if case .failure(let error) = result {
                PipelineLog.shared.event("lossless", "engine unavailable: \(error.localizedDescription)")
            }
            renderLock.withLock {
                losslessEngineLoading = false
                if case .success(let engine) = result { losslessEngine = engine }
            }
            completion(result.map { _ in () })
        }
    }
}

extension RendererCoordinator: CAMetalDisplayLinkDelegate {
    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        renderLock.lock()
        defer { renderLock.unlock() }
        render(drawable: update.drawable, targetTime: update.targetPresentationTimestamp, link: link)
    }

    private func render(drawable: CAMetalDrawable, targetTime: CFTimeInterval, link: CAMetalDisplayLink) {
        let drawStart = CACurrentMediaTime()
        defer {
            if running {
                let settings = settingsStore.snapshot()
                PipelineLog.shared.finishFrame(
                    drawMilliseconds: (CACurrentMediaTime() - drawStart) * 1000,
                    settings: settings,
                    configuredCaptureFPS: captureConfiguration.framesPerSecond,
                    targetPresentFPS: preferredPresentationFPS(for: settings)
                )
            }
        }

        guard let commandBuffer = context.commandQueue.makeCommandBuffer() else {
            return
        }
        let renderPassDescriptor = Self.renderPass(for: drawable)
        let drawableSize = CGSize(width: drawable.texture.width, height: drawable.texture.height)
        targetPresentTime = targetTime
        if running {
            commandBuffer.addCompletedHandler { buffer in
                PipelineLog.shared.noteGPUTime(milliseconds: (buffer.gpuEndTime - buffer.gpuStartTime) * 1000)
            }
        }

        updatePresentFrameTime()

        guard running else {
            if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDescriptor) {
                encoder.endEncoding()
            }
            commandBuffer.present(drawable)
            commandBuffer.commit()
            return
        }

        let settings = settingsStore.snapshot()
        
        let targetFPS = preferredPresentationFPS(for: settings)
        if linkFrameRate != targetFPS {
            linkFrameRate = targetFPS
            Self.apply(frameRate: targetFPS, to: link)
        }

        guard let presentation = resolvePresentation(
            commandBuffer: commandBuffer,
            settings: settings
        ) else {
            PipelineLog.shared.notePresent(.noFrame)
            if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDescriptor) {
                encoder.endEncoding()
            }
            commandBuffer.present(drawable)
            commandBuffer.commit()
            return
        }

        if !firstFrameShown {
            firstFrameShown = true
            PipelineLog.shared.event("output", "first frame drawn, overlay shown")
            let callback = onFirstFrame
            Task { @MainActor in callback?() }
        }

        // Upscale what is shown, a real frame or one built in between.
        let scale = effectiveScale(
            for: settings,
            inputTexture: presentation.texture,
            drawableSize: drawableSize
        )
        lastEffectiveScale = scale
        
        let upscaled = upscaleIfNeeded(
            commandBuffer: commandBuffer,
            inputTexture: presentation.texture,
            scratchBuffer: &upscaledScratchTexture,
            settings: settings,
            scale: scale
        )
        let finalTexture = upscaled.texture

        let upscaleAlgorithm: String
        if !upscaled.fellBack,
           finalTexture.width == presentation.texture.width,
           finalTexture.height == presentation.texture.height {
            upscaleAlgorithm = "identity"
        } else {
            upscaleAlgorithm = settings.upscalingAlgorithm.rawValue
        }
        PipelineLog.shared.noteUpscale(
            algorithm: upscaleAlgorithm,
            inputWidth: presentation.texture.width,
            inputHeight: presentation.texture.height,
            outputWidth: finalTexture.width,
            outputHeight: finalTexture.height,
            fellBack: upscaled.fellBack
        )

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDescriptor) else {
            commandBuffer.present(drawable)
            commandBuffer.commit()
            return
        }

        encoder.setRenderPipelineState(renderPipelineState)
        lastOutputTexture = finalTexture

        var uniforms = PresentUniforms(
            contentScale: presentationScale(sourceTexture: finalTexture, drawableSize: drawableSize),
            texelSize: SIMD2<Float>(
                1.0 / Float(max(1, finalTexture.width)),
                1.0 / Float(max(1, finalTexture.height))
            ),
            sharpness: max(0.0, min(settings.sharpness, 1.0))
        )

        encoder.setVertexBytes(&uniforms, length: MemoryLayout<PresentUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<PresentUniforms>.stride, index: 0)
        encoder.setFragmentTexture(finalTexture, index: 0)

        let sampler = settings.samplingMode == .nearest ? nearestSampler : linearSampler
        encoder.setFragmentSamplerState(sampler, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()

        let inputForStats = lastInputTexture ?? presentation.texture
        let outputForStats = lastOutputTexture ?? presentation.texture
        publishStatsIfNeeded(
            frameGenerationEnabled: settings.frameGenerationEnabled,
            isGeneratedFrame: presentation.isGenerated,
            inputTexture: inputForStats,
            outputTexture: outputForStats,
            effectiveScale: lastEffectiveScale
        )

        let contentTime = presentedContentTime
        let screenFPS = screenMaxFPS
        preferredScreenRate = min(targetFPS, screenFPS)
        let expectedInterval = 1.0 / Double(max(1, preferredScreenRate))
        drawable.addPresentedHandler { presented in
            if presented.presentedTime > 0 {
                PipelineLog.shared.noteTiming("drawn to screen", milliseconds: (presented.presentedTime - drawStart) * 1000)
            }
            PipelineLog.shared.notePresented(
                presentedTime: presented.presentedTime,
                contentTime: contentTime,
                expectedInterval: expectedInterval
            )
        }
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}

/// One thread with a run loop, where the display link fires and frames are drawn.
private final class RenderThread: @unchecked Sendable {
    static let shared = RenderThread()

    private let runLoop: CFRunLoop

    private init() {
        final class Box: @unchecked Sendable { var loop: CFRunLoop? }
        let box = Box()
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread {
            box.loop = CFRunLoopGetCurrent()
            // A source with nothing to do keeps the run loop alive between display links.
            var context = CFRunLoopSourceContext()
            let keepAlive = CFRunLoopSourceCreate(nil, 0, &context)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), keepAlive, .defaultMode)
            ready.signal()
            while true {
                CFRunLoopRunInMode(.defaultMode, 1.0e10, false)
            }
        }
        thread.name = "MetalDuck render"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        runLoop = box.loop!
    }

    func perform(_ block: @escaping @Sendable () -> Void) {
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue, block)
        CFRunLoopWakeUp(runLoop)
    }
}

/// Hands Metal and Core Animation objects to the render thread. Each is used there only.
private final class UncheckedBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

/// Video plays at a fixed rate, but a browser puts its frames on screen a little early or late:
/// Firefox showed a 24 fps video 27 to 69 ms apart. Each frame still moves the picture by one
/// frame period, so timing frames by their capture stamps made the motion speed up and slow
/// down. While the stamps fit a steady beat, frames are placed on it instead, and the beat
/// follows the stamps slowly. Sources without a steady rate keep their own stamps.
struct CadenceTracker {
    private(set) var period: Double = 0
    private(set) var isLocked = false
    private var intervals: [Double] = []
    private var lastRaw: Double?
    private var lastTime: Double?

    mutating func reset() {
        self = CadenceTracker()
    }

    mutating func time(for raw: Double) -> Double {
        defer { lastRaw = raw }
        guard let previousRaw = lastRaw, let previousTime = lastTime else {
            lastTime = raw
            return raw
        }
        let interval = raw - previousRaw
        // A long gap means the source was idle; start the beat again from this frame.
        guard interval > 0, interval < 0.25 else {
            intervals.removeAll()
            isLocked = false
            lastTime = max(raw, previousTime + 0.001)
            return lastTime!
        }
        intervals.append(interval)
        if intervals.count > 48 {
            intervals.removeFirst(intervals.count - 48)
        }
        updatePeriod()

        guard isLocked else {
            lastTime = max(raw, previousTime + 0.001)
            return lastTime!
        }
        // Whole frame periods since the last frame. Up to 0.75 of a period late still counts
        // as the next frame; more than that means the source skipped one.
        let steps = max(1, ((raw - previousTime) / period + 0.25).rounded(.down))
        let predicted = previousTime + steps * period
        let error = raw - predicted
        var time = predicted + error * 0.1
        if error < -period * 0.5 {
            time = raw
        }
        time = max(time, previousTime + 0.001)
        lastTime = time
        return time
    }

    private mutating func updatePeriod() {
        guard intervals.count >= 8 else {
            isLocked = false
            return
        }
        let median = intervals.sorted()[intervals.count / 2]
        var total = 0.0
        var steps = 0.0
        for interval in intervals {
            total += interval
            steps += max(1, (interval / median + 0.25).rounded(.down))
        }
        let estimate = total / steps
        var deviation = 0.0
        for interval in intervals {
            let k = max(1, (interval / estimate + 0.25).rounded(.down))
            deviation += abs(interval - k * estimate)
        }
        let spread = deviation / Double(intervals.count) / estimate
        period = estimate
        // Hysteresis, so a source near the limit does not flip between the two timings.
        let limit = isLocked ? 0.3 : 0.22
        isLocked = spread < limit && estimate > 1.0 / 250.0 && estimate < 0.1
    }
}
