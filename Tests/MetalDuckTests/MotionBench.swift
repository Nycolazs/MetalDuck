import Foundation
import Metal
import QuartzCore
import Testing
@testable import MetalDuck

/// Builds in-between frames of 3D scenes for `scripts/motion-bench/run.sh`, which compares them with
/// the renderer's own. Does nothing without the MOTION_BENCH folder it sets.
@Suite struct MotionBench {
    private let width = 1792
    private let height = 1008

    @Test func buildsInBetweens() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let root = environment["MOTION_BENCH"] else { return }
        let guards = (environment["GUARDS"] ?? "balanced").split(separator: ",").compactMap { name in
            ArtifactGuard.allCases.first { $0.rawValue.lowercased() == name }
        }
        let raw = URL(fileURLWithPath: root).appendingPathComponent("raw")
        let scenes = Set(try FileManager.default.contentsOfDirectory(atPath: raw.path).map { String($0.prefix { $0 != "_" }) }).sorted()
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let shader = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Sources/MetalDuck/Rendering/Shaders/Present.metal").standardized
        let library = try device.makeLibrary(source: String(contentsOf: shader, encoding: .utf8), options: nil)
        let engine = MetalFXFrameGenerationEngine(device: device, commandQueue: queue, library: library)
        // Loads the interpolation network for this picture size.
        let warmUp = try #require(queue.makeCommandBuffer())
        _ = engine.prepareFlowFrame(from: try texture(device, nil), id: 1000, time: 0, commandBuffer: warmUp)
        warmUp.commit()
        Thread.sleep(forTimeInterval: 4)

        let moments: [Float] = [0.25, 0.5, 0.75]
        for scene in scenes {
            engine.reset()
            var frames: [(texture: MTLTexture, flow: VisionFlowProvider.FlowFrame)] = []
            for index in 0..<4 {
                let picture = try texture(device, Data(contentsOf: raw.appendingPathComponent("\(scene)_\(index * 100).raw")))
                let commandBuffer = try #require(queue.makeCommandBuffer())
                let id = UInt64(index + 1)
                let flow = try #require(engine.prepareFlowFrame(from: picture, id: id, time: CACurrentMediaTime(), commandBuffer: commandBuffer))
                if let previous = frames.last {
                    engine.requestFlow(previous: previous.flow, next: flow, moments: moments.map(Double.init), after: commandBuffer)
                }
                commandBuffer.commit()
                commandBuffer.waitUntilCompleted()
                if index > 0 { wait { engine.visionFlowProvider.flow(previousID: id - 1, nextID: id) != nil } }
                if #available(macOS 26.0, *), index > 0 { wait { engine.guide?.guide(previousID: id - 1, nextID: id, t: 0.75) != nil } }
                frames.append((picture, flow))
            }
            for level in guards {
                // The pair before first: hard pairs carry over to the next one.
                for (pair, t) in [(1, Float(0.5))] + moments.map({ (2, $0) }) {
                    let commandBuffer = try #require(queue.makeCommandBuffer())
                    let attempt = engine.attemptInterpolation(
                        commandBuffer: commandBuffer,
                        previous: GenerationFrame(texture: frames[pair - 1].texture, id: UInt64(pair)),
                        next: GenerationFrame(texture: frames[pair].texture, id: UInt64(pair + 1)),
                        t: t, artifactGuard: level
                    )
                    guard case .produced(let result, _, _, _, _) = attempt else { continue }
                    let buffer = try #require(device.makeBuffer(length: width * height * 4))
                    let blit = try #require(commandBuffer.makeBlitCommandEncoder())
                    blit.copy(from: result, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: width, height: height, depth: 1),
                              to: buffer, destinationOffset: 0, destinationBytesPerRow: width * 4, destinationBytesPerImage: buffer.length)
                    blit.endEncoding()
                    commandBuffer.commit()
                    commandBuffer.waitUntilCompleted()
                    guard pair == 2 else { continue }
                    let name = "\(scene)_\(level.rawValue.lowercased())_\(Int(t * 100)).raw"
                    try Data(bytes: buffer.contents(), count: buffer.length).write(to: URL(fileURLWithPath: root).appendingPathComponent("out/\(name)"))
                }
            }
        }
        print("MotionBench: \(scenes.count) scenes")
    }

    private func texture(_ device: MTLDevice, _ data: Data?) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        data?.withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: width * 4)
        }
        return texture
    }

    private func wait(_ isReady: () -> Bool) {
        for _ in 0..<600 where !isReady() { usleep(1000) }
    }
}
