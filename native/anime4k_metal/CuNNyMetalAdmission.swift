// SPDX-License-Identifier: GPL-3.0-only
import CoreVideo
import Foundation

/// A one-shot, model-specific numerical gate. Deliberately separate from
/// playback: the only CPU-visible pixels are generated test data, never video.
/// Called on the configuration isolate, never from the render callback.
struct CuNNyGolden: Decodable {
    struct Sharp: Decodable {
        let nativeSize, upscaled: [UInt8]
    }

    let schema, width, height: Int
    let input: [UInt8]
    let expected: [String: [UInt8]]
    let nativeExpected: [String: [UInt8]]?
    let sharpExpected: [String: [String: Sharp]]?
    // Interleaved R,G,B: a gray-only witness would not detect a luma
    // substitution, a BGRA swizzle, or crossed RGB residual channels.
    let rgbInput: [UInt8]?
    let rgbExpected: [String: [UInt8]]?
    struct RGBFractional: Decodable {
        let width, height: Int
        let rgb: [UInt8]
    }
    let rgbFractionalExpected: [String: RGBFractional]?

    func verify(program: CuNNyMetalProgram, weights: CuNNyWeights, model: String,
                nativeResolutionDS: Bool = false, sharpness: CuNNyDsSharpness = .original,
                hybridRestore: Bool = false) throws {
        // The completed Hybrid graph gets its own colored upstream FP32 witness
        // (also for the luma NVLs). A plain-NVL admission cannot catch bypass,
        // reversed stages, or using the un-restored source for the residual.
        let rgb = weights.isRGB || hybridRestore
        let channels = rgb ? 3 : 1
        let standard = hybridRestore ? CuNNyMetalHybridTables.reference(model) :
            (rgb ? rgbExpected?[model] : (nativeResolutionDS ? nativeExpected?[model] : expected[model]))
        let sharpened = sharpExpected?[model]?[sharpness.rawValue]
        let expectedPixels = sharpness == .original ? standard :
            (nativeResolutionDS ? sharpened?.nativeSize : sharpened?.upscaled)
        guard schema == 1, (3...32).contains(width), (3...32).contains(height),
              !rgb || (!nativeResolutionDS && sharpness == .original),
              let samples = rgb ? rgbInput : input,
              samples.count == width * height * channels, let reference = expectedPixels else { throw CuNNyError.badGolden }
        let ow = nativeResolutionDS ? width : width * 2, oh = nativeResolutionDS ? height : height * 2
        guard reference.count == ow * oh * channels else { throw CuNNyError.badGolden }
        let config = CuNNyMetalConfiguration(modelPath: model + ".cny", sourceWidth: width, sourceHeight: height,
            outputWidth: ow, outputHeight: oh, colorMatrix: "bt.709", videoRange: "full",
            nativeResolutionDS: nativeResolutionDS, dsSharpness: sharpness, hybridRestore: hybridRestore)
        let runtime = try CuNNyMetalRuntime(program: program, weights: weights, configuration: config)
        var buffer: CVPixelBuffer?
        let attrs: [String: Any] = [kCVPixelBufferMetalCompatibilityKey as String: true,
                                    kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String:Any]]
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary,
                                  &buffer) == kCVReturnSuccess, let b = buffer,
              CVPixelBufferLockBaseAddress(b, []) == kCVReturnSuccess else { throw CuNNyError.badGolden }
        do {
            defer { CVPixelBufferUnlockBaseAddress(b, []) }
            guard let base = CVPixelBufferGetBaseAddress(b)?.assumingMemoryBound(to: UInt8.self)
            else { throw CuNNyError.badGolden }
            for y in 0..<height {
                for x in 0..<width {
                    let i = y * CVPixelBufferGetBytesPerRow(b) + 4 * x
                    let j = (y * width + x) * channels
                    base[i] = samples[j + (rgb ? 2 : 0)]
                    base[i+1] = samples[j + (rgb ? 1 : 0)]
                    base[i+2] = samples[j]
                    base[i+3] = 255
                }
            }
        }
        let ready = DispatchSemaphore(value: 0)
        let result = CuNNyGoldenResult()
        let submitted = try runtime.submit(b) { output in
            defer { ready.signal() }
            guard let out = output, CVPixelBufferLockBaseAddress(out, .readOnly) == kCVReturnSuccess else { return }
            defer { CVPixelBufferUnlockBaseAddress(out, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(out)?.assumingMemoryBound(to: UInt8.self) else { return }
            var maxError = 0
            let stride = CVPixelBufferGetBytesPerRow(out)
            guard CVPixelBufferGetWidth(out) == ow, CVPixelBufferGetHeight(out) == oh else { return }
            for y in 0..<oh {
                for x in 0..<ow {
                    let j = (y * ow + x) * channels, i = y * stride + 4 * x
                    guard base[i+3] == 255 else { return }
                    for k in 0...2 {
                        let v = Int(reference[j + (rgb ? k : 0)])
                        maxError = max(maxError, abs(v - Int(base[i+2-k])))
                    }
                }
            }
            result.set(maxError)
        }
        guard submitted, ready.wait(timeout: .now()+5) == .success,
              let maxError = result.get(), maxError <= 2 else { throw CuNNyError.badGolden }
    }
}

private final class CuNNyGoldenResult {
    private let lock = NSLock()
    private var error: Int?
    func set(_ v: Int) { lock.lock(); error = v; lock.unlock() }
    func get() -> Int? { lock.lock(); defer { lock.unlock() }; return error }
}
