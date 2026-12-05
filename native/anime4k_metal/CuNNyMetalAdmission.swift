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

    func verify(program: CuNNyMetalProgram, weights: CuNNyWeights, model: String,
                nativeResolutionDS: Bool = false, sharpness: CuNNyDsSharpness = .original) throws {
        let standard = nativeResolutionDS ? nativeExpected?[model] : expected[model]
        let sharpened = sharpExpected?[model]?[sharpness.rawValue]
        let expectedPixels = sharpness == .original ? standard :
            (nativeResolutionDS ? sharpened?.nativeSize : sharpened?.upscaled)
        guard schema == 1, (3...32).contains(width), (3...32).contains(height),
              input.count == width * height, let reference = expectedPixels else { throw CuNNyError.badGolden }
        let ow = nativeResolutionDS ? width : width * 2, oh = nativeResolutionDS ? height : height * 2
        guard reference.count == ow * oh else { throw CuNNyError.badGolden }
        let config = CuNNyMetalConfiguration(modelPath: model + ".cny", sourceWidth: width, sourceHeight: height,
            outputWidth: ow, outputHeight: oh, colorMatrix: "bt.709", videoRange: "full",
            nativeResolutionDS: nativeResolutionDS, dsSharpness: sharpness)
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
                    let v = input[y * width + x]
                    base[i] = v; base[i+1] = v; base[i+2] = v; base[i+3] = 255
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
                    let v = Int(reference[y * ow + x])
                    let i = y * stride + 4 * x
                    // All channels + alpha also catch BGRA channel/stride errors.
                    guard base[i+3] == 255 else { return }
                    for k in 0...2 { maxError = max(maxError, abs(v - Int(base[i+k]))) }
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
