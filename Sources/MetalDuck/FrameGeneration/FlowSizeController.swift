import Foundation

/// Picks how large a picture Vision gets. Full size follows motion best, but on a Mac whose GPU
/// is busy (a desktop full of windows, a browser) flow came 150 ms after its capture, and most
/// frames were drawn with the motion of an older pair. A smaller picture kept flow on time.
struct FlowSizeController {
    static let sizes: [Double] = [800, 640, 512]
    /// Later than this, output cannot wait for the flow.
    private static let lateLatency = 0.085
    /// Flow this quick leaves room for the next size up.
    private static let quickLatency = 0.045
    private static let measured = 12

    private(set) var level = 0
    private var latencies: [Double] = []
    private var quickSince: Double?
    /// How long flow has to stay quick before a larger size is tried. Doubles whenever that
    /// turned out too much, so the size does not swing back and forth.
    private var patience = 8.0
    private var grewAt: Double?

    /// While the interpolation network guides the in-betweens, flow only has to supply sharp pixels
    /// where it agrees with the network. On 3D test scenes 400 px did that as well as 800
    /// (error 5.39 against 5.33), and gave a video in a window its 120 fps back.
    static let guidedSize: Double = 400
    var isGuided = false {
        didSet { if isGuided != oldValue { latencies = []; quickSince = nil } }
    }

    var size: Double { isGuided ? Self.guidedSize : Self.sizes[level] }

    /// Takes one flow's latency, from capture until usable. Returns true when the size changed.
    mutating func note(latency: Double, at now: Double) -> Bool {
        guard !isGuided else { return false }
        latencies.append(latency)
        guard latencies.count >= Self.measured else { return false }
        latencies.removeFirst(latencies.count - Self.measured)
        let typical = latencies.sorted()[Self.measured / 2]

        if typical > Self.lateLatency, level < Self.sizes.count - 1 {
            if let grewAt, now - grewAt < 10 { patience = min(patience * 2, 120) }
            change(to: level + 1)
            return true
        }
        guard typical < Self.quickLatency, level > 0 else {
            quickSince = nil
            return false
        }
        let since = quickSince ?? now
        quickSince = since
        guard now - since > patience else { return false }
        change(to: level - 1)
        grewAt = now
        return true
    }

    private mutating func change(to level: Int) {
        self.level = level
        latencies = []
        quickSince = nil
    }
}
