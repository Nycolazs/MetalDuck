import CoreVideo

/// A sparse grid of a captured frame's pixels, for comparing frames cheaply.
enum PictureSamples {
    /// 128 x 72 pixels spread evenly over the frame, read straight from its surface. Points
    /// about 14 px apart on a 1821 px capture, so a small moving object still shows.
    static func read(_ pixelBuffer: CVPixelBuffer) -> [UInt32]? {
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else {
            return nil
        }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer), width >= 128, height >= 72 else {
            return nil
        }
        var samples = [UInt32](repeating: 0, count: 128 * 72)
        for row in 0..<72 {
            let line = base.advanced(by: ((row * 2 + 1) * height / 144) * rowBytes)
                .assumingMemoryBound(to: UInt32.self)
            for column in 0..<128 {
                samples[row * 128 + column] = line[(column * 2 + 1) * width / 256]
            }
        }
        return samples
    }

    /// Sample points where any colour channel moved by more than 3 of 255.
    static func changed(_ new: [UInt32], _ old: [UInt32]) -> Int {
        guard new.count == old.count else { return new.count }
        var changed = 0
        for index in new.indices where new[index] != old[index] {
            let a = new[index]
            let b = old[index]
            let blue = abs(Int(a & 0xFF) - Int(b & 0xFF))
            let green = abs(Int((a >> 8) & 0xFF) - Int((b >> 8) & 0xFF))
            let red = abs(Int((a >> 16) & 0xFF) - Int((b >> 16) & 0xFF))
            if max(blue, green, red) > 3 {
                changed += 1
            }
        }
        return changed
    }
}

/// Finds hard cuts between captured frames.
struct ShotChangeDetector {
    /// How much the picture changed between recent frames, to tell a cut from fast motion.
    private var recentPictureChange: [Double] = []

    /// A hard cut between shots. Building frames across one warps two unrelated pictures
    /// into each other. The brightness histogram of a cut jumps (0.20 to 0.54 of it moved in
    /// tests), and the picture changes far more than in the frames before it. A fast pan
    /// moves the histogram by 0.01 to 0.03 and a cross-fade by 0.08 to 0.16, and neither
    /// counted as a cut; over 3,400 frames of animated promo video, nothing did.
    mutating func isShotChange(from old: [UInt32], to new: [UInt32]) -> Bool {
        guard old.count == new.count, !new.isEmpty else { return false }
        var oldHistogram = [Int](repeating: 0, count: 32)
        var newHistogram = [Int](repeating: 0, count: 32)
        var difference = 0
        for index in new.indices {
            let before = Self.luma(old[index])
            let after = Self.luma(new[index])
            difference += abs(after - before)
            oldHistogram[before >> 3] += 1
            newHistogram[after >> 3] += 1
        }
        var moved = 0
        for bin in 0..<32 {
            moved += abs(oldHistogram[bin] - newHistogram[bin])
        }
        let histogramChange = Double(moved) / 2 / Double(new.count)
        let pictureChange = Double(difference) / Double(new.count)
        let typical = recentPictureChange.isEmpty
            ? pictureChange
            : recentPictureChange.sorted()[recentPictureChange.count / 2]
        let isCut = histogramChange > 0.35 ||
            (histogramChange > 0.18 && pictureChange > max(8, typical * 2.5))
        if !isCut {
            recentPictureChange.append(pictureChange)
            if recentPictureChange.count > 12 {
                recentPictureChange.removeFirst(recentPictureChange.count - 12)
            }
        }
        return isCut
    }

    fileprivate static func luma(_ pixel: UInt32) -> Int {
        let blue = Int(pixel & 0xFF)
        let green = Int((pixel >> 8) & 0xFF)
        let red = Int((pixel >> 16) & 0xFF)
        return (red * 77 + green * 150 + blue * 29) >> 8
    }
}
