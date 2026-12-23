// Compares the in-betweens in <folder>/out with the true ones in <folder>/raw, over the 16x16 blocks
// where anything changes between the two captures. Prints: scene, guard, moment (%), mean error (0-255),
// and the error 5 % of the blocks exceed. The last lines average each guard.
// Usage: score <folder>
import Foundation

let width = 1792
let height = 1008
let block = 16
let folder = URL(fileURLWithPath: CommandLine.arguments[1])

struct Score {
    let scene: String
    let level: String
    let moment: Int
    let mean: Double
    let worst: Double
}

func score(_ file: String) throws -> Score {
    let name = file.dropLast(4).split(separator: "_").map(String.init)
    let moment = Int(name[2])!
    let raw = { (time: Int) in try Data(contentsOf: folder.appendingPathComponent("raw/\(name[0])_\(time).raw")) }
    let result = try Data(contentsOf: folder.appendingPathComponent("out/\(file)"))
    let (truth, older, newer) = (try raw(100 + moment), try raw(100), try raw(200))

    var errors: [Double] = []
    result.withUnsafeBytes { result in truth.withUnsafeBytes { truth in older.withUnsafeBytes { older in newer.withUnsafeBytes { newer in
        for row in 0..<height / block {
            for column in 0..<width / block {
                var error = 0
                var change = 0
                for y in 0..<block {
                    for x in 0..<block {
                        let pixel = ((row * block + y) * width + column * block + x) * 4
                        for index in pixel..<pixel + 3 {
                            let expected = Int(truth[index])
                            error += abs(Int(result[index]) - expected)
                            change += max(abs(Int(older[index]) - expected), abs(Int(newer[index]) - expected))
                        }
                    }
                }
                let samples = block * block * 3
                if change > samples * 6 { errors.append(Double(error) / Double(samples)) }
            }
        }
    } } } }
    errors.sort()
    guard !errors.isEmpty else { return Score(scene: name[0], level: name[1], moment: moment, mean: 0, worst: 0) }
    return Score(
        scene: name[0], level: name[1], moment: moment,
        mean: errors.reduce(0, +) / Double(errors.count), worst: errors[Int(Double(errors.count) * 0.95)]
    )
}

let files = try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("out").path)
    .filter { $0.hasSuffix(".raw") }.sorted()
let scores = try files.map(score)
for score in scores {
    print(score.scene, score.level, score.moment, String(format: "%.2f %.1f", score.mean, score.worst))
}
for (level, group) in Dictionary(grouping: scores, by: \.level).sorted(by: { $0.key < $1.key }) {
    let count = Double(group.count)
    print("average", level, String(format: "%.2f %.1f", group.map(\.mean).reduce(0, +) / count, group.map(\.worst).reduce(0, +) / count))
}
