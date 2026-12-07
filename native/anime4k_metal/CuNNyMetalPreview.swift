// SPDX-License-Identifier: GPL-3.0-only
import CoreGraphics
import CoreVideo
import Darwin
import Foundation
import ImageIO

/// An optional, bounded render of a comparison still. There is intentionally
/// no player handle, surface, frame callback, or playback setting in this ABI.
private struct CuNNyMetalPreviewRequest: Decodable {
    let inputPath: String
    let outputPath: String
    let modelPath: String
    let nativeResolutionDS: Bool
    let dsSharpness: CuNNyDsSharpness
    let hybridRestore: Bool?
    let adaptiveLines: Int?

    private enum CodingKeys: String, CodingKey {
        case inputPath, outputPath, modelPath, nativeResolutionDS, dsSharpness, hybridRestore, adaptiveLines
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        inputPath = try fields.decode(String.self, forKey: .inputPath)
        outputPath = try fields.decode(String.self, forKey: .outputPath)
        modelPath = try fields.decode(String.self, forKey: .modelPath)
        let hybrid = try fields.decodeIfPresent(Bool.self, forKey: .hybridRestore)
        hybridRestore = hybrid
        adaptiveLines = try fields.decodeIfPresent(Int.self, forKey: .adaptiveLines)
        // The shipping Hybrid request carries only the paths and hybridRestore.
        // Absent DS-only options mean neutral for Hybrid, not for older callers.
        // Decode any supplied value strictly (including null / unknown modes).
        func legacy<T: Decodable>(_ key: CodingKeys, neutral: T) throws -> T {
            if hybrid == true && !fields.contains(key) { return neutral }
            return try fields.decode(T.self, forKey: key)
        }
        nativeResolutionDS = try legacy(.nativeResolutionDS, neutral: false)
        dsSharpness = try legacy(.dsSharpness, neutral: .original)
    }
}

private enum CuNNyMetalPreview {
    private static let png = "public.png" as CFString
    private static let maxSide = 256
    private static let maxInputBytes = 8 * 1024 * 1024
    private static let workLock = NSLock()
    private static let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

    private final class Result {
        private var value: CVPixelBuffer?
        private let lock = NSLock()
        func set(_ buffer: CVPixelBuffer?) { lock.lock(); defer { lock.unlock() }; value = buffer }
        func get() -> CVPixelBuffer? { lock.lock(); defer { lock.unlock() }; return value }
    }

    private static func checkFile(_ url: URL, bytes: ClosedRange<Int>) throws {
        let v = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard v.isRegularFile == true, v.isSymbolicLink != true,
              let count = v.fileSize, bytes.contains(count) else { throw CuNNyError.unsupported }
    }

    private static func bitmap(_ b: CVPixelBuffer, space: CGColorSpace) -> CGContext? {
        guard let data = CVPixelBufferGetBaseAddress(b) else { return nil }
        return CGContext(data: data, width: CVPixelBufferGetWidth(b), height: CVPixelBufferGetHeight(b),
                         bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(b),
                         space: space, bitmapInfo: bitmapInfo)
    }

    private static func input(_ url: URL, space: CGColorSpace) throws -> CVPixelBuffer {
        try checkFile(url, bytes: 1...maxInputBytes)
        let inspect = [kCGImageSourceShouldCache as String: false] as CFDictionary
        // Check the codec, frame count and size before decoding/allocating pixels.
        guard let source = CGImageSourceCreateWithURL(url as CFURL, inspect),
              let type = CGImageSourceGetType(source), CFEqual(type, png),
              CGImageSourceGetCount(source) == 1,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let w = props[kCGImagePropertyPixelWidth as String] as? Int, (1...maxSide).contains(w),
              let h = props[kCGImagePropertyPixelHeight as String] as? Int, (1...maxSide).contains(h),
              (props[kCGImagePropertyOrientation as String] as? Int ?? 1) == 1,
              let image = CGImageSourceCreateImageAtIndex(source, 0, inspect),
              image.width == w, image.height == h else { throw CuNNyError.unsupported }

        let attrs: [String: Any] = [
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        ]
        var buffer: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &buffer)
                == kCVReturnSuccess, let b = buffer,
              CVPixelBufferLockBaseAddress(b, []) == kCVReturnSuccess else { throw CuNNyError.outOfMemory }
        defer { CVPixelBufferUnlockBaseAddress(b, []) }
        guard let ctx = bitmap(b, space: space) else { throw CuNNyError.outOfMemory }
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        ctx.fill(rect)  // Treat transparent sample pixels as opaque composited video.
        ctx.interpolationQuality = .none
        ctx.draw(image, in: rect)
        CVBufferSetAttachment(b, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
        CVBufferSetAttachment(b, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        return b
    }

    private static func write(_ b: CVPixelBuffer, space: CGColorSpace, url: URL) throws {
        // The CGImage and PNG writer consume pixels while the buffer is locked.
        // Never expose the temporary buffer to Dart or hold a playback buffer.
        guard CVPixelBufferLockBaseAddress(b, .readOnly) == kCVReturnSuccess else { throw CuNNyError.failedGPU }
        defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        let data = NSMutableData()
        guard let ctx = bitmap(b, space: space), let image = ctx.makeImage(),
              let destination = CGImageDestinationCreateWithData(data as CFMutableData, png, 1, nil) else {
            throw CuNNyError.outOfMemory
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CuNNyError.failedGPU }
        try data.write(to: url, options: .withoutOverwriting)
    }

    static func render(_ request: CuNNyMetalPreviewRequest) throws {
        guard !Thread.isMainThread, workLock.try() else { throw CuNNyError.unsupported }
        defer { workLock.unlock() }
        guard request.inputPath.hasPrefix("/"), request.outputPath.hasPrefix("/"), request.modelPath.hasPrefix("/"),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw CuNNyError.unsupported }
        let inputURL = URL(fileURLWithPath: request.inputPath)
        let outputURL = URL(fileURLWithPath: request.outputPath)
        let modelURL = URL(fileURLWithPath: request.modelPath)
        let name = modelURL.deletingPathExtension().lastPathComponent
        guard inputURL.pathExtension.lowercased() == "png",
              outputURL.pathExtension.lowercased() == "png",
              !FileManager.default.fileExists(atPath: outputURL.path),
              modelURL.pathExtension == "cny",
              name.hasSuffix("-DS") || (!request.nativeResolutionDS && request.dsSharpness == .original)
        else { throw CuNNyError.unsupported }

        let b = try input(inputURL, space: space)
        let w = CVPixelBufferGetWidth(b), h = CVPixelBufferGetHeight(b)
        let scale = request.nativeResolutionDS ? 1 : 2
        let config = CuNNyMetalConfiguration(modelPath: modelURL.path, sourceWidth: w, sourceHeight: h,
            outputWidth: w * scale, outputHeight: h * scale, colorMatrix: "bt.709", videoRange: "full",
            nativeResolutionDS: request.nativeResolutionDS, dsSharpness: request.dsSharpness,
            hybridRestore: request.hybridRestore, adaptiveLines: request.adaptiveLines)
        guard config.eligible else { throw CuNNyError.unsupported }
        try checkFile(modelURL, bytes: 8...524288)
        let weights = try CuNNyWeights(Data(contentsOf: modelURL))
        let goldenURL = modelURL.deletingLastPathComponent().appendingPathComponent("goldens.json")
        try checkFile(goldenURL, bytes: 1...65536)
        let golden = try JSONDecoder().decode(CuNNyGolden.self, from: Data(contentsOf: goldenURL))
        // Reuse compiled pipelines when a playback runtime already owns them,
        // but allocate a separate, short-lived inference plan and pixel pool.
        let program = try CuNNyMetalRegistry.shared.program()
        try golden.verify(program: program, weights: weights, model: name,
                          nativeResolutionDS: request.nativeResolutionDS, sharpness: request.dsSharpness,
                          hybridRestore: request.hybridRestore == true)
        let runtime = try CuNNyMetalRuntime(program: program, weights: weights, configuration: config)
        let done = DispatchSemaphore(value: 0)
        let result = Result()
        let submitted = try runtime.submit(b) { output in
            result.set(output)
            done.signal()
        }
        guard submitted, done.wait(timeout: .now() + 8) == .success,
              let output = result.get() else { throw CuNNyError.failedGPU }
        try write(output, space: space, url: outputURL)
    }
}

/// Private FFI from a Flutter worker isolate. A malformed/unsupported request
/// produces no preview; never change the selected engine or fake the result.
@_cdecl("animewitcher_cunny_metal_preview")
public func animewitcherCuNNyPreview(_ json: UnsafePointer<CChar>?) -> Int32 {
    guard !Thread.isMainThread, let json else { return 0 }
    let count = strnlen(json, 16 * 1024)
    guard count > 0, count < 16 * 1024 else { return 0 }
    do {
        try autoreleasepool {
            let request = try JSONDecoder().decode(CuNNyMetalPreviewRequest.self, from: Data(bytes: json, count: count))
            try CuNNyMetalPreview.render(request)
        }
        return 1
    } catch { return 0 }
}
