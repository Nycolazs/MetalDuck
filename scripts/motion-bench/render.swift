// Draws the scenes for scripts/motion-bench/run.sh: large 3D figures that move far between frames,
// with a film camera's motion blur. For each scene it writes four captures (moments 0-3) and the true
// in-betweens at 1.25, 1.5 and 1.75, as 1792x1008 BGRA.
// Usage: render <folder holding bg0.png, bg1.png and bg2.png>
import AppKit
import Metal
import SceneKit

let width = 1792
let height = 1008
/// Pictures averaged into one frame, over half the time between captures.
let blurSamples = 8
let moments = [0.0, 1, 1.25, 1.5, 1.75, 2, 3]
let folder = URL(fileURLWithPath: CommandLine.arguments[1])
let device = MTLCreateSystemDefaultDevice()!
let queue = device.makeCommandQueue()!

// MARK: - Figures

func color(_ red: Double, _ green: Double, _ blue: Double) -> NSColor {
    NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
}

let plain = color(0.2, 0.35, 0.55)
let dark = color(0.09, 0.1, 0.13)
let skin = color(0.85, 0.63, 0.5)
let plaid = checks(color(0.75, 0.15, 0.13), color(0.35, 0.06, 0.08))

func checks(_ first: NSColor, _ second: NSColor) -> NSImage {
    NSImage(size: NSSize(width: 256, height: 256), flipped: false) { _ in
        for y in 0..<8 {
            for x in 0..<8 {
                ((x + y) % 2 == 0 ? first : second).setFill()
                NSRect(x: x * 32, y: y * 32, width: 32, height: 32).fill()
            }
        }
        return true
    }
}

func material(_ contents: Any) -> SCNMaterial {
    let material = SCNMaterial()
    material.lightingModel = .physicallyBased
    material.diffuse.contents = contents
    material.roughness.contents = 0.7
    return material
}

func background(_ index: Int) -> NSImage {
    NSImage(contentsOf: folder.appendingPathComponent("bg\(index).png"))!
}

/// A person about 800 px tall whose arms and legs `swing` moves.
func person(named name: String, shirt: Any, trousers: NSColor) -> SCNNode {
    let body = SCNNode()
    body.name = name
    func add(_ geometry: SCNGeometry, _ contents: Any, at position: SCNVector3, to parent: SCNNode) {
        geometry.materials = [material(contents)]
        let node = SCNNode(geometry: geometry)
        node.position = position
        parent.addChildNode(node)
    }
    func joint(_ name: String, at position: SCNVector3) -> SCNNode {
        let node = SCNNode()
        node.name = name
        node.position = position
        body.addChildNode(node)
        return node
    }
    add(SCNCapsule(capRadius: 0.95, height: 3.4), shirt, at: SCNVector3(0, 0.6, 0), to: body)
    add(SCNSphere(radius: 0.72), skin, at: SCNVector3(0, 3, 0), to: body)
    add(SCNSphere(radius: 0.76), color(0.2, 0.12, 0.07), at: SCNVector3(0, 3.2, -0.12), to: body)
    for (side, x) in [("left", -1.0), ("right", 1.0)] {
        let shoulder = joint("\(side) arm", at: SCNVector3(x * 1.1, 1.9, 0))
        add(SCNCapsule(capRadius: 0.32, height: 2.6), shirt, at: SCNVector3(0, -1.15, 0), to: shoulder)
        add(SCNSphere(radius: 0.36), skin, at: SCNVector3(0, -2.5, 0), to: shoulder)
        let hip = joint("\(side) leg", at: SCNVector3(x * 0.5, -0.9, 0))
        add(SCNCapsule(capRadius: 0.42, height: 3.6), trousers, at: SCNVector3(0, -1.6, 0), to: hip)
    }
    return body
}

func swing(_ person: SCNNode, _ angle: Double) {
    func set(_ joint: String, x: Double, z: Double) {
        person.childNode(withName: joint, recursively: true)!.eulerAngles = SCNVector3(x, 0, z)
    }
    set("left arm", x: angle, z: -0.35 - angle * 0.5)
    set("right arm", x: -angle, z: 0.35 - angle * 0.5)
    set("left leg", x: -angle * 0.8, z: -angle * 0.45)
    set("right leg", x: angle * 0.8, z: -angle * 0.45)
}

// MARK: - Scenes

struct Scene {
    let name: String
    let background: Int
    let figures: [SCNNode]
    /// Places the figures and the camera at a moment, counted in captures.
    let pose: (_ figures: [SCNNode], _ camera: SCNNode, _ moment: Double) -> Void
}

/// Someone crossing the picture, `speed` px from one capture to the next.
func crossing(_ name: String, speed: Double, background: Int, shirt: Any) -> Scene {
    Scene(name: name, background: background, figures: [person(named: "a", shirt: shirt, trousers: dark)]) { figures, _, moment in
        figures[0].position = SCNVector3((moment - 1.5) * speed / 100, -0.4, 0)
        swing(figures[0], 0.5 * sin(moment * 0.55))
    }
}

func box() -> SCNNode {
    let geometry = SCNBox(width: 4.6, height: 4.6, length: 4.6, chamferRadius: 0.5)
    geometry.materials = [material(background(1))]
    return SCNNode(geometry: geometry)
}

let scenes = [
    crossing("cross40", speed: 40, background: 0, shirt: plaid),
    crossing("cross120", speed: 120, background: 0, shirt: plaid),
    crossing("cross240", speed: 240, background: 1, shirt: plain),
    crossing("cross380", speed: 380, background: 0, shirt: plaid),
    crossing("dark120", speed: 120, background: 1, shirt: dark),
    Scene(name: "spin", background: 2, figures: [box()]) { figures, _, moment in
        figures[0].eulerAngles = SCNVector3(0.3, moment * 0.35, 0.1)
    },
    Scene(name: "approach", background: 0, figures: [person(named: "a", shirt: plaid, trousers: dark)]) { figures, _, moment in
        figures[0].position = SCNVector3(0.5, -0.5, -4 + moment * 2.2)
        swing(figures[0], 0.4 * sin(moment * 0.7))
    },
    // Two people passing in front of each other.
    Scene(name: "two", background: 2, figures: [
        person(named: "front", shirt: plaid, trousers: dark), person(named: "back", shirt: plain, trousers: .brown)
    ]) { figures, _, moment in
        figures[0].position = SCNVector3((moment - 1.5) * 1.1, -0.4, 1.2)
        figures[1].position = SCNVector3(-(moment - 1.5) * 1.1, -0.3, -1.2)
        swing(figures[0], 0.5 * sin(moment * 0.6))
        swing(figures[1], 0.5 * cos(moment * 0.6))
    },
    // The camera follows a walking person: the background flies past.
    Scene(name: "track", background: 1, figures: [person(named: "a", shirt: plaid, trousers: dark)]) { figures, camera, moment in
        camera.position.x = moment * 1.3
        figures[0].position = SCNVector3(moment * 1.3 - 0.6, -0.4, 0)
        swing(figures[0], 0.55 * sin(moment * 0.8))
    },
    Scene(name: "fight", background: 0, figures: [person(named: "a", shirt: plain, trousers: dark)]) { figures, _, moment in
        figures[0].position = SCNVector3(-1.5 + moment * 0.5, -0.4, 0)
        figures[0].eulerAngles.y = moment * 0.25
        swing(figures[0], 1.1 * sin(moment * 0.9))
    }
]

// MARK: - Drawing

func texture(_ format: MTLPixelFormat, samples: Int, _ usage: MTLTextureUsage) -> MTLTexture {
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
    descriptor.usage = usage
    descriptor.storageMode = samples > 1 ? .private : .shared
    if samples > 1 {
        descriptor.textureType = .type2DMultisample
        descriptor.sampleCount = samples
    }
    return device.makeTexture(descriptor: descriptor)!
}

let multisampled = texture(.bgra8Unorm_srgb, samples: 4, .renderTarget)
let depth = texture(.depth32Float, samples: 4, .renderTarget)
let picture = texture(.bgra8Unorm_srgb, samples: 1, [.renderTarget, .shaderRead])

func draw(_ scene: Scene) throws {
    let stage = SCNScene()
    let camera = SCNNode()
    camera.camera = SCNCamera()
    // 100 px per unit at the figures' distance.
    camera.camera!.fieldOfView = 2 * atan(5.04 / 16) * 180 / .pi
    camera.camera!.projectionDirection = .vertical
    camera.position = SCNVector3(0, 0, 16)
    stage.rootNode.addChildNode(camera)

    let wall = SCNPlane(width: 46, height: 26)
    wall.firstMaterial!.lightingModel = .constant
    wall.firstMaterial!.diffuse.contents = background(scene.background)
    wall.firstMaterial!.diffuse.mipFilter = .linear
    let wallNode = SCNNode(geometry: wall)
    wallNode.position = SCNVector3(2, 0, -9)
    stage.rootNode.addChildNode(wallNode)

    for (type, intensity) in [(SCNLight.LightType.directional, 900.0), (.ambient, 450)] {
        let light = SCNNode()
        light.light = SCNLight()
        light.light!.type = type
        light.light!.intensity = intensity
        light.eulerAngles = SCNVector3(-0.7, 0.6, 0)
        stage.rootNode.addChildNode(light)
    }
    scene.figures.forEach(stage.rootNode.addChildNode)

    let renderer = SCNRenderer(device: device, options: nil)
    renderer.scene = stage
    renderer.pointOfView = camera

    func frame(at moment: Double) -> Data {
        var sum = [UInt16](repeating: 0, count: width * height * 4)
        var bytes = [UInt8](repeating: 0, count: sum.count)
        for sample in 0..<blurSamples {
            scene.pose(scene.figures, camera, moment + (Double(sample) / Double(blurSamples) - 0.5) * 0.5)
            SCNTransaction.flush()
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = multisampled
            pass.colorAttachments[0].resolveTexture = picture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .multisampleResolve
            pass.depthAttachment.texture = depth
            pass.depthAttachment.loadAction = .clear
            pass.depthAttachment.clearDepth = 1
            let commandBuffer = queue.makeCommandBuffer()!
            renderer.render(
                atTime: 0, viewport: CGRect(x: 0, y: 0, width: width, height: height),
                commandBuffer: commandBuffer, passDescriptor: pass
            )
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
            picture.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            sum.withUnsafeMutableBufferPointer { sum in
                bytes.withUnsafeBufferPointer { bytes in
                    for index in bytes.indices { sum[index] &+= UInt16(bytes[index]) }
                }
            }
        }
        return Data(sum.map { UInt8($0 / UInt16(blurSamples)) })
    }

    // The first picture of a scene can miss its textures.
    _ = frame(at: 0)
    for moment in moments {
        try frame(at: moment).write(to: folder.appendingPathComponent("raw/\(scene.name)_\(Int(moment * 100)).raw"))
    }
}

try scenes.forEach(draw)
