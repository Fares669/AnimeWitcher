// Cross-renderer tests, not a Metal self-reference. The independent GLSL
// oracles are generated with tool/anime4k_parity/generate.py and real mpv.
// Inputs and expected outputs are top-down RGB8. Compare pixel bytes directly:
// no JPEG/YUV conversion, display color management or premultiplied alpha.
import CoreVideo
import Foundation
import Metal

@main
struct Anime4KMetalParityTests {
    private struct Fixture: Decodable {
        let sourceWidth, sourceHeight: Int
        let inputRGB: Data
        let inlineShaders: [String: String]
        let cases: [Vector]
    }

    private struct Vector: Decodable {
        let name: String
        let shaderFiles: [String]
        let width, height: Int
        let expectedRGB: Data
    }

    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ text: String) { description = text }
    }

    static func main() throws {
        guard CommandLine.arguments.count == 3 else {
            throw Failure("usage: Anime4KMetalParityTests EXTRACTED_SHADER_DIR FIXTURE_JSON")
        }
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw Failure("no Metal GPU: cross-renderer parity NOT tested")
        }
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf:
            URL(fileURLWithPath: CommandLine.arguments[2])))
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("anime4k-parity-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        for (name, source) in fixture.inlineShaders {
            try source.write(to: temp.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        let input = try makeInput(width: fixture.sourceWidth, height: fixture.sourceHeight, rgb: fixture.inputRGB)
        let runtime = try Anime4KMetalRuntime(device: device, maxInflightFrames: 1, opaqueOutput: true)
        for vector in fixture.cases {
            let paths = vector.shaderFiles.map { name in
                (fixture.inlineShaders[name] != nil ? temp : directory).appendingPathComponent(name).path
            }
            for precision in Anime4KMetalPrecisionPolicy.allCases {
                try runtime.configure(Anime4KMetalRuntimeConfiguration(
                    shaderPaths: paths, pipelineHash: vector.name,
                    sourceWidth: fixture.sourceWidth, sourceHeight: fixture.sourceHeight,
                    outputWidth: vector.width, outputHeight: vector.height, precision: precision))
                // Second frame is a fresh submission reusing the same scratch slot:
                // a stale generation or an accidental in-place statistics update
                // is not allowed to leak into the next frame.
                for copy in 1...2 {
                    let output = try render(runtime, input: input)
                    guard runtime.status == .ready,
                          CVPixelBufferGetWidth(output) == vector.width,
                          CVPixelBufferGetHeight(output) == vector.height else {
                        throw Failure("\(vector.name): Metal silently returned an unprocessed frame")
                    }
                    let actual = try getRGB(output)
                    try compare(actual, reference: vector.expectedRGB, vector: vector.name,
                                precision: precision, repeatIndex: copy)
                }
            }
        }
        print("Anime4K GLSL → Metal parity checks passed on \(device.name)")
    }

    private static func makeInput(width: Int, height: Int, rgb: Data) throws -> CVPixelBuffer {
        guard width > 0, height > 0, rgb.count == width * height * 3 else {
            throw Failure("invalid source geometry")
        }
        let attributes: [String: Any] = [
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        ]
        var value: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                                         attributes as CFDictionary, &value)
        guard status == kCVReturnSuccess, let value,
              CVPixelBufferLockBaseAddress(value, []) == kCVReturnSuccess else {
            throw Failure("unable to create/lock BGRA input (\(status))")
        }
        defer { CVPixelBufferUnlockBaseAddress(value, []) }
        guard let base = CVPixelBufferGetBaseAddress(value) else { throw Failure("missing input address") }
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(value)
        for y in 0..<height {
            for x in 0..<width {
                let s = 3 * (y * width + x)
                let t = y * stride + 4 * x
                bytes[t] = rgb[s + 2]
                bytes[t + 1] = rgb[s + 1]
                bytes[t + 2] = rgb[s]
                bytes[t + 3] = 255
            }
        }
        return value
    }

    private static func render(_ runtime: Anime4KMetalRuntime, input: CVPixelBuffer) throws -> CVPixelBuffer {
        var received: CVPixelBuffer?
        let completed = DispatchSemaphore(value: 0)
        let result = runtime.process(pixelBuffer: input) { buffer in
            received = buffer
            completed.signal()
        }
        guard result == .submitted, completed.wait(timeout: .now() + 10) == .success,
              let received else { throw Failure("frame was not rendered (\(result))") }
        return received
    }

    private static func getRGB(_ buffer: CVPixelBuffer) throws -> [UInt8] {
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else {
            throw Failure("could not lock Metal output")
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw Failure("missing output address") }
        let bgra = base.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        var rgb = [UInt8]()
        rgb.reserveCapacity(width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let s = y * stride + 4 * x
                guard bgra[s + 3] == 255 else { throw Failure("generated pixel unexpectedly transparent") }
                rgb.append(bgra[s + 2]); rgb.append(bgra[s + 1]); rgb.append(bgra[s])
            }
        }
        return rgb
    }

    private static func compare(_ actual: [UInt8], reference: Data, vector: String,
                                precision: Anime4KMetalPrecisionPolicy, repeatIndex: Int) throws {
        guard !actual.isEmpty, actual.count == reference.count else { throw Failure("pixel count mismatch") }
        var maximum = 0, total = 0, worst = 0
        for (i, ref) in reference.enumerated() {
            let delta = abs(Int(actual[i]) - Int(ref))
            if delta > maximum { maximum = delta; worst = i }
            total += delta
        }
        let mean = Double(total) / Double(actual.count)
        // Absolute RGB8 code values. The maximum catches a sparse halo or edge
        // shift, while the mean catches broad/low-level drift. Do not silently
        // regenerate the GLSL oracle from Metal when a threshold fails.
        let allowance = (vector == "post-restore-highlight-witness")
            ? (maximum: 2, mean: 0.35)
            : (precision == .fp32 ? (maximum: 3, mean: 0.5) : (maximum: 4, mean: 0.75))
        let report = "\(vector) \(precision.rawValue) render \(repeatIndex): RGB8 max=\(maximum) MAE=\(mean)"
        print(report)
        guard maximum <= allowance.maximum, mean <= allowance.mean else {
            throw Failure("\(report); worst RGB byte \(worst): Metal=\(actual[worst]) GLSL=\(reference[worst])")
        }
    }
}
