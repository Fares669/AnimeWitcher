// SPDX-License-Identifier: GPL-3.0-only
// The portable checks exercise the production coefficient tables and a CPU
// model of the local envelope. Apple hosts also check the emitted Metal kernel.
import Foundation
#if canImport(Metal)
import Metal
#endif

@main
struct Anime4KMetalLanczosTests {
    static func sample(_ input: [Float], to target: Int, ring: Float = 0.7,
                       legacy: Bool = false, alpha: Bool = false) throws -> [Float] {
        let axis = try LanczosAxisTable(source: input.count, target: target)
        let mid = axis.taps / 2
        return (0..<target).map { x in
            let start = Int(axis.starts[x])
            func fetch(_ j: Int) -> Float { input[min(input.count - 1, max(0, j + start))] }
            var sum: Float = 0, dc: Float = 0
            for j in 0..<axis.taps {
                let w = axis.weights[x * axis.taps + j]; sum += w * fetch(j); dc += w
            }
            precondition(abs(dc - 1) < 0.00001)
            let a = fetch(mid - 1), b = fetch(mid)
            var lo = min(a, b), hi = max(a, b)
            if axis.suppressesPlateauAliasing && !legacy && !alpha {
                let l = fetch(mid - 2), r = fetch(mid + 1)
                let margin = max(4 * (hi - lo), 32.0 / 255)
                lo -= max(lo - max(l, r) - margin, 0)
                hi += max(min(l, r) - hi - margin, 0)
            }
            let clipped = min(hi, max(lo, sum))
            return sum + ring * (clipped - sum)
        }
    }

    static func main() throws {
        #if canImport(Metal)
        if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--emit-msl" {
            try VideoMetalResizer.source.write(toFile:CommandLine.arguments[2], atomically:true, encoding:.utf8)
            return
        }
        #endif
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
        for shift in 0..<4 {
            let periodic: [Float] = [0, 0, 1, 1]
            let input = (0..<96).map { periodic[($0 + shift) % 4] }
            let current = try sample(input, to: 24)
            let legacy = try sample(input, to: 24, legacy: true)
            precondition(current.dropFirst(4).dropLast(4).allSatisfy { abs($0 - 0.5) < 0.002 })
            if shift % 2 == 1 { precondition(abs(legacy[12] - 0.5) > 0.34) }
        }
        // 0.4 cycles per source pixel is above the target Nyquist at 2:1.
        // This phase witnesses the failure without mistaking legitimate
        // target-Nyquist contrast for aliasing.
        let tone = (0..<120).map { Float(0.5 + 0.5 * sin(0.8 * .pi * Double($0) + 1)) }
        let toneOut = try sample(tone, to: 60), toneOld = try sample(tone, to: 60, legacy: true)
        func maximumResidual(_ signal: [Float]) -> Float {
            signal.dropFirst(4).dropLast(4).map { abs($0 - 0.5) }.max()!
        }
        precondition(maximumResidual(toneOut) < 0.006 && maximumResidual(toneOld) > 0.08)
        let triplets = (0..<99).map { $0 % 3 == 0 ? Float(0) : 1 }
        let tripletOut = try sample(triplets, to: 33), tripletOld = try sample(triplets, to: 33, legacy: true)
        precondition(abs(tripletOut[16] - 2.0 / 3) < 0.002 && tripletOld[16] > 0.89)
        let monotone = Array(repeating: Float(0), count: 40) + Array(repeating: Float(1), count: 41)
        let stepOut = try sample(monotone, to: 40), stepOld = try sample(monotone, to: 40, legacy: true)
        precondition(stepOut == stepOld) // no change to a normal long edge or halo suppression
        let control = (0..<48).map { Float(($0 * 101) % 251) / 255 }
        for target in [31, 48, 71] {
            let actual = try sample(control, to: target), legacy = try sample(control, to: target, legacy: true)
            precondition(actual == legacy)
        }
        print("Lanczos3 coefficient, DC, border, halo, plateau-phase and unchanged-path tests passed")
        #if canImport(Metal)
        if !CommandLine.arguments.contains("--cpu-only") {
            if let device = MTLCreateSystemDefaultDevice() { try verifyGPU(device) }
            else { print("SKIP: no Metal device for geometric pixel checks") }
        }
        #endif
    }

    #if canImport(Metal)
    private static func verifyGPU(_ device: MTLDevice) throws {
        let renderer = try VideoMetalResizer(device)
        guard let queue = device.makeCommandQueue() else { throw VideoResizeError.encoder }
        let input: [UInt8] = (0..<96).map { ($0 + 3) % 4 < 2 ? 0 : 255 }
        let rgba = input.flatMap { v -> [UInt8] in [v, 255 - v, 127, v] }
        func texture(_ width: Int, _ usage: MTLTextureUsage) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width,
                                                               height: 1, mipmapped: false)
            #if os(macOS)
            d.storageMode = device.hasUnifiedMemory ? .shared : .managed
            #else
            d.storageMode = .shared
            #endif
            d.usage = usage
            guard let t = device.makeTexture(descriptor: d) else { throw VideoResizeError.allocation }
            return t
        }
        let src = try texture(input.count, .shaderRead)
        rgba.withUnsafeBytes { bytes in
            src.replace(region: MTLRegionMake2D(0, 0, input.count, 1), mipmapLevel: 0,
                        withBytes: bytes.baseAddress!, bytesPerRow: rgba.count)
        }
        for (target, opaque) in [(24, false), (24, true), (48, false), (144, false)] {
            let dst = try texture(target, .shaderWrite)
            let plan = try VideoResizePlan(device, input.count, 1, target, 1)
            guard let cb = queue.makeCommandBuffer() else { throw VideoResizeError.encoder }
            try renderer.encode(plan, src: src, dst: dst, opaque: opaque, cb: cb)
            #if os(macOS)
            if dst.storageMode == .managed {
                guard let blit = cb.makeBlitCommandEncoder() else { throw VideoResizeError.encoder }
                blit.synchronize(resource: dst)
                blit.endEncoding()
            }
            #endif
            cb.commit(); cb.waitUntilCompleted()
            precondition(cb.status == .completed, "Lanczos Metal dispatch failed: \(String(describing: cb.error))")
            var actual = [UInt8](repeating: 0, count: target * 4)
            actual.withUnsafeMutableBytes { bytes in
                dst.getBytes(bytes.baseAddress!, bytesPerRow: target * 4,
                             from: MTLRegionMake2D(0, 0, target, 1), mipmapLevel: 0)
            }
            for channel in 0..<4 {
                let source = input.indices.map { Float(rgba[$0 * 4 + channel]) / 255 }
                let expected = try sample(source, to: target, alpha: channel == 3)
                for x in 0..<target {
                    let code = opaque && channel == 3 ? 255 : Int(round(min(1, max(0, expected[x])) * 255))
                    precondition(abs(Int(actual[x * 4 + channel]) - code) <= 1,
                                 "Metal Lanczos mismatch at pixel \(x), channel \(channel)")
                }
            }
        }
        print("Metal render passed: strong downscale RGB guard, alpha preservation/opacity, unchanged upscale")
    }
    #endif
}
