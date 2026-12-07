// SPDX-License-Identifier: GPL-3.0-only
import Foundation

enum CuNNyError: Error { case invalidModel, unsupported, outOfMemory, failedGPU, badGolden }

enum CuNNyDsSharpness: String, Decodable, Equatable, CaseIterable {
    case original, light, medium, strong, veryStrong

    // Amount and maximum correction in the same normalized luma space as
    // the DS output. Never sharpen chroma or invent a second scaling stage.
    var parameters: SIMD2<Float>? {
        switch self {
        case .original: return nil
        case .light: return SIMD2(0.30, 0.025)
        case .medium: return SIMD2(0.55, 0.04)
        case .strong: return SIMD2(0.85, 0.06)
        case .veryStrong: return SIMD2(1.20, 0.085)
        }
    }
}

struct CuNNyMetalConfiguration: Decodable, Equatable {
    let modelPath: String
    let sourceWidth, sourceHeight, outputWidth, outputHeight: Int
    let colorMatrix, videoRange: String
    // Absent in older requests. Only an explicit native-size DS plan may
    // bypass upstream's scale threshold; never reinterpret an undersized SOFT.
    var nativeResolutionDS: Bool? = nil
    var dsSharpness: CuNNyDsSharpness? = nil
    // Optional on the wire, so older DS clients retain exactly their prior path.
    // A native-sized Hybrid is routed to the original Restore-only engine.
    var hybridRestore: Bool? = nil
    var adaptiveLines: Int? = nil
    var sharpness: CuNNyDsSharpness { dsSharpness ?? .original }

    var color: SIMD4<Float>? {
        let k: SIMD3<Float>
        switch colorMatrix {
        case "bt.601": k = SIMD3(0.299, 0.587, 0.114)
        case "bt.709": k = SIMD3(0.2126, 0.7152, 0.0722)
        default: return nil
        }
        let limited = videoRange == "limited"
        guard limited || videoRange == "full" else { return nil }
        return SIMD4(k * (limited ? Float(219)/255 : 1), limited ? Float(16)/255 : 0)
    }

    var eligible: Bool {
        guard (0...4).contains(adaptiveLines ?? 0), (adaptiveLines ?? 0) == 0 || hybridRestore == true,
              color != nil, [sourceWidth, sourceHeight, outputWidth, outputHeight]
            .allSatisfy({ (1...8192).contains($0) }) else { return false }
        let isDS = modelPath.hasSuffix("-DS.cny")
        if hybridRestore == true {
            let model = URL(fileURLWithPath: modelPath).lastPathComponent
            guard model.hasPrefix("CuNNy2-"), model.hasSuffix("-NVL.cny"),
                  nativeResolutionDS != true && sharpness == .original else { return false }
        }
        if sharpness != .original && (!isDS || outputWidth > 2 * sourceWidth || outputHeight > 2 * sourceHeight) {
            return false
        }
        if nativeResolutionDS == true {
            return outputWidth == sourceWidth && outputHeight == sourceHeight && isDS
        }
        // Match upstream's strict two-axis WHEN threshold for 2x inference.
        return 10 * outputWidth > 13 * sourceWidth &&
            10 * outputHeight > 13 * sourceHeight &&
            abs(outputWidth * sourceHeight - outputHeight * sourceWidth) <= max(sourceWidth, sourceHeight)
    }
}

/// Whole buffers are no more than a few hundred kilobytes. Validate all sizes
/// before allocating any GPU storage and never execute shader text from files.
struct CuNNyWeights {
    struct Layer {
        let inputs, outputs: Int
        let bias, weights: [Float]
    }
    let layers: [Layer]
    // CNY1 encodes clipped hidden layers. Some original DS models (faster
    // and fast) instead use an unbounded ReLU; CNY2 encodes that distinction
    // without promoting or requantizing any of the original coefficients.
    let relu: Bool
    // CNY3 is a six-layer CuNNy2 NVL RGB graph, with uniform 12 or 16
    // hidden channels and 4 output phases per color. The lighter NVL
    // networks are luma models and use the original CNY1 layout.
    let isRGB: Bool

    init(_ data: Data) throws {
        guard data.count >= 8, data.count <= 512 * 1024 else { throw CuNNyError.invalidModel }
        switch String(decoding: data.prefix(4), as: UTF8.self) {
        case "CNY1": isRGB = false; relu = false
        case "CNY2": isRGB = false; relu = true
        case "CNY3": isRGB = true; relu = false
        default: throw CuNNyError.invalidModel
        }
        let bytes = [UInt8](data)
        var at = 4
        func word() throws -> UInt32 {
            guard at <= bytes.count - 4 else { throw CuNNyError.invalidModel }
            defer { at += 4 }
            return UInt32(bytes[at]) | (UInt32(bytes[at+1]) << 8) |
                (UInt32(bytes[at+2]) << 16) | (UInt32(bytes[at+3]) << 24)
        }
        func values(_ count: Int) throws -> [Float] {
            guard count <= (bytes.count - at)/4 else { throw CuNNyError.invalidModel }
            var v = [Float]()
            v.reserveCapacity(count)
            for _ in 0..<count {
                let x = Float(bitPattern: try word())
                guard x.isFinite else { throw CuNNyError.invalidModel }
                v.append(x)
            }
            return v
        }
        let count = Int(try word())
        guard (2...12).contains(count), !isRGB || count == 6 else { throw CuNNyError.invalidModel }
        var result = [Layer]()
        for i in 0..<count {
            let ins = Int(try word()), outs = Int(try word())
            let last = i == count - 1
            guard ins == (result.last?.outputs ?? (isRGB ? 3 : 1)),
                  (4...32).contains(outs), outs % 4 == 0,
                  !last || outs == (isRGB ? 12 : 4) else { throw CuNNyError.invalidModel }
            if isRGB && !last {
                // RGB weights share the kernel with generic hidden groups,
                // but admission only recognizes the two shipped topologies.
                let expected = result.first?.outputs ?? outs
                guard (expected == 12 || expected == 16), outs == expected
                else { throw CuNNyError.invalidModel }
            }
            result.append(Layer(inputs: ins, outputs: outs, bias: try values(outs),
                                weights: try values(9 * ins * outs)))
        }
        guard at == bytes.count else { throw CuNNyError.invalidModel }
        layers = result
    }
}
