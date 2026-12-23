import Testing
@testable import MetalDuck

struct FrameTimingTests {
    /// Feeds `seconds` of flows, 24 a second, with a latency that depends on the size in use.
    private func run(_ size: inout FlowSizeController, from start: Double, seconds: Double, latency: (Double) -> Double) -> Int {
        var changes = 0
        for frame in 0..<Int(seconds * 24) where size.note(latency: latency(size.size), at: start + Double(frame) / 24) { changes += 1 }
        return changes
    }

    @Test func flowShrinksWhileTheGPUIsBusyAndGrowsBack() {
        var size = FlowSizeController()
        _ = run(&size, from: 0, seconds: 10) { $0 > 600 ? 0.13 : 0.07 }
        #expect(size.size == 512)
        _ = run(&size, from: 10, seconds: 40) { _ in 0.035 }
        #expect(size.size == 800)
    }

    @Test func flowSizeDoesNotSwing() {
        var size = FlowSizeController()
        // Quick when small, late when any larger: the worst case for swinging.
        let changes = run(&size, from: 0, seconds: 300) { $0 > 600 ? 0.13 : 0.03 }
        #expect(changes < 16)
    }

    private func picture(_ value: (Int, Int) -> Int) -> [UInt32] {
        (0..<72).flatMap { row in (0..<128).map { column in let v = UInt32(value(column, row) & 0xFF); return v << 16 | v << 8 | v } }
    }

    @Test func brightnessJumpIsACutAndAPanIsNot() {
        var detector = ShotChangeDetector()
        let pan = (0..<8).map { step in picture { x, y in 60 + ((x + step * 3) * 5 + y * 3) % 90 } }
        for (before, after) in zip(pan, pan.dropFirst()) {
            let isCut = detector.isShotChange(from: before, to: after)
            #expect(!isCut)
        }
        let isCut = detector.isShotChange(from: pan[7], to: picture { x, y in 170 + (x * 7 + y) % 60 })
        #expect(isCut)
    }
}
