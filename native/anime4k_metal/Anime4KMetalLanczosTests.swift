// SPDX-License-Identifier: GPL-3.0-only
// Runs also on Linux without Metal. Verifies the exact production coefficient
// tables against an independent float64 convolution, not GPU speed or output.
import Foundation

@main
struct Anime4KMetalLanczosTests {
    static func main() throws {
        #if canImport(Metal)
        if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--emit-msl" {
            try VideoMetalResizer.source.write(toFile:CommandLine.arguments[2], atomically:true, encoding:.utf8)
            return
        }
        #endif
        func sample(_ input: [Float], to target: Int, ring: Float = 0.7) throws -> [Float] {
            let axis = try LanczosAxisTable(source: input.count, target: target)
            return (0..<target).map { x in
                let start = Int(axis.starts[x])
                func fetch(_ j: Int) -> Float { input[min(input.count - 1, max(0, j + start))] }
                var sum: Float = 0, dc: Float = 0
                for j in 0..<axis.taps {
                    let w = axis.weights[x * axis.taps + j]; sum += w * fetch(j); dc += w
                }
                precondition(abs(dc - 1) < 0.00001)
                let a = fetch(axis.taps / 2 - 1), b = fetch(axis.taps / 2)
                let clipped = min(max(a,b), max(min(a,b), sum))
                return sum + ring * (clipped - sum)
            }
        }
        let line: [Float] = [0.07,0.91,0.35,0.20,0.77,0.10]
        let independent: [[Float]] = [
            [0.45100567,0.38277183,0.36786816],
            [0.04560311,0.54872283,0.91094012,0.48122544,0.17365217,0.30151249,0.74639156,0.50217391,0.07962149],
        ]
        for wanted in independent {
            let actual = try sample(line, to: wanted.count)
            precondition(zip(actual, wanted).allSatisfy { abs($0 - $1) < 0.000002 })
        }
        for (src,dst) in [(1,7),(7,1),(3,3),(401,37),(34,200)] {
            let out = try sample(Array(repeating: Float(0.37), count: src),to:dst)
            precondition(out.allSatisfy { abs($0-0.37) < 0.00001 })
        }
        let edge = Array(repeating: Float(0),count:6) + Array(repeating: Float(1),count:6)
        let raw = try sample(edge,to:35,ring:0), bounded = try sample(edge,to:35)
        precondition(raw.max()! > 1.10 && bounded.max()! < 1.04 && bounded.min()! > -0.04)
        let alias = try sample((0..<252).map { Float($0 % 2) },to:36)
        precondition(alias.dropFirst(3).dropLast(3).allSatisfy { abs($0-0.5) < 0.001 })
        print("Lanczos3 coefficient, DC, border, antialias and halo tests passed")
    }
}
