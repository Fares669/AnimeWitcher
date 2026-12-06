// SPDX-License-Identifier: GPL-3.0-only
// One-shot PNG → native inference → PNG, through the same ABI as Flutter.
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import Metal

@main struct CuNNyMetalPreviewTests {
    private static let rgbaInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue

    private static func writeInput(_ golden: CuNNyGolden, to url: URL, space: CGColorSpace, rgb: Bool = false) {
        let count = golden.width * golden.height
        var bytes = [UInt8](repeating: 255, count: count * 4)
        if rgb, let input = golden.rgbInput {
            precondition(input.count == count * 3)
            for i in 0..<count {
                let src = i * 3
                let dst = i * 4
                bytes[dst] = input[src]
                bytes[dst + 1] = input[src + 1]
                bytes[dst + 2] = input[src + 2]
            }
        } else {
            for i in 0..<count {
                let dst = i * 4
                let y = golden.input[i]
                bytes[dst] = y
                bytes[dst + 1] = y
                bytes[dst + 2] = y
            }
        }
        let rgba = Data(bytes)
        guard let provider = CGDataProvider(data: rgba as CFData),
              let image = CGImage(width: golden.width, height: golden.height, bitsPerComponent: 8,
                  bitsPerPixel: 32, bytesPerRow: 4 * golden.width, space: space,
                  bitmapInfo: CGBitmapInfo(rawValue: rgbaInfo), provider: provider,
                  decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let dst = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)
        else { fatalError("cannot create smoke input PNG") }
        CGImageDestinationAddImage(dst, image, nil)
        precondition(CGImageDestinationFinalize(dst))
    }

    private static func compare(_ url: URL, width: Int, height: Int, expected: [UInt8], space: CGColorSpace) -> [UInt8] {
        let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
        let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
        let count = width * height
        let channels = expected.count == count * 3 ? 3 : 1
        precondition(image.width == width && image.height == height && expected.count == count * channels)
        var rgba = [UInt8](repeating: 0, count: 4 * width * height)
        rgba.withUnsafeMutableBytes { p in
            let ctx = CGContext(data:p.baseAddress, width:width, height:height, bitsPerComponent:8,
                                bytesPerRow:4 * width, space:space, bitmapInfo:rgbaInfo)!
            ctx.interpolationQuality = .none
            ctx.setBlendMode(.copy)
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        var maxDiff = 0
        for ix in 0..<count {
            precondition(rgba[4 * ix + 3] == 255, "unexpected transparency")
            for c in 0...2 {
                let reference = expected[ix * channels + (channels == 1 ? 0 : c)]
                maxDiff = max(maxDiff, abs(Int(reference) - Int(rgba[4 * ix + c])))
            }
        }
        precondition(maxDiff <= 2, "Metal preview PNG differs from independent FP32 golden (\(maxDiff))")
        return rgba
    }

    static func main() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { exit(77) }
        let models = URL(fileURLWithPath: CommandLine.arguments[1])
        let tmp = URL(fileURLWithPath: CommandLine.arguments[2])
        let packagedNVL = URL(fileURLWithPath: CommandLine.arguments[3])
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let golden = try JSONDecoder().decode(CuNNyGolden.self, from: Data(contentsOf: models.appendingPathComponent("goldens.json")))
        let png = tmp.appendingPathComponent("sample.png")
        writeInput(golden, to: png, space: space)
        _ = compare(png, width: golden.width, height: golden.height, expected: golden.input, space: space)

        let ds = "CuNNy-4x12-DS", soft = "CuNNy-fast-SOFT"
        let nvlModels = ["veryfast", "faster", "fast", "4x12", "4x16"].map { "CuNNy2-\($0)-NVL" }
        let cachedFiles = try FileManager.default.contentsOfDirectory(atPath: packagedNVL.path)
        precondition(Set(cachedFiles) == Set(nvlModels.map { $0 + ".cny" } + ["goldens.json"]))
        let rgbPng = tmp.appendingPathComponent("rgb.png")
        writeInput(golden, to:rgbPng, space:space, rgb:true)
        _ = compare(rgbPng, width:golden.width, height:golden.height, expected:golden.rgbInput!, space:space)
        var previewCases: [(String, Bool, String, [UInt8])] = [
            (soft, false, "original", golden.expected[soft]!),
            (ds, false, "original", golden.expected[ds]!),
            (ds, true, "original", golden.nativeExpected![ds]!),
        ]
        for mode in CuNNyDsSharpness.allCases where mode != .original {
            let expected = golden.sharpExpected![ds]![mode.rawValue]!
            previewCases.append((ds, false, mode.rawValue, expected.upscaled))
            previewCases.append((ds, true, mode.rawValue, expected.nativeSize))
        }
        let cases = previewCases
        let worker = DispatchQueue.global(qos: .userInitiated)
        let done = DispatchSemaphore(value: 0)
        // Observe an already opened real surface; preview must not switch,
        // resize, disable or clear its configured plan.
        let handle = OpaquePointer(bitPattern: UInt(37))!
        let key = UInt64(UInt(bitPattern: handle))
        let surface = CuNNyMetalSurface()
        CuNNyMetalRegistry.shared.attach(surface, handle)
        defer { CuNNyMetalRegistry.shared.detach(surface, handle) }
        worker.async {
            defer { done.signal() }
            let live = CuNNyMetalConfiguration(modelPath: models.appendingPathComponent(soft + ".cny").path,
                sourceWidth: golden.width, sourceHeight: golden.height, outputWidth: 2 * golden.width,
                outputHeight: 2 * golden.height, colorMatrix: "bt.709", videoRange: "full")
            precondition((try? surface.configure(live)) == true && animewitcherCuNNyStatus(key) == 1)
            let previous = surface.active
            func send(_ request: [String: Any]) -> Int32 {
                let json = String(decoding: try! JSONSerialization.data(withJSONObject: request), as: UTF8.self)
                return json.withCString { animewitcherCuNNyPreview($0) }
            }
            func invoke(input: URL, output: URL, model: String, native: Bool, sharpness: String, hybrid: Bool = false) -> Int32 {
                var request: [String: Any] = [
                    "inputPath": input.path, "outputPath": output.path,
                    "modelPath": models.appendingPathComponent(model + ".cny").path,
                    "nativeResolutionDS": native, "dsSharpness": sharpness,
                ]
                if hybrid { request["hybridRestore"] = true }
                return send(request)
            }
            var lastNative: [UInt8]?
            for (i, (model, native, sharpness, expected)) in cases.enumerated() {
                let out = tmp.appendingPathComponent("sample-\(i).png")
                precondition(invoke(input: png, output: out, model: model, native: native, sharpness: sharpness) == 1)
                let scale = native ? 1 : 2
                let pixels = compare(out, width: golden.width * scale, height: golden.height * scale,
                                     expected: expected, space: space)
                if native {
                    precondition(pixels != lastNative, "DS native-size sharpness did not affect the rendered sample")
                    lastNative = pixels
                }
                let saved = try! Data(contentsOf: out)
                precondition(invoke(input: png, output: out, model: model, native: native, sharpness: sharpness) == 0)
                precondition((try! Data(contentsOf: out)) == saved, "existing output was overwritten")
                precondition(surface.active === previous)
            }

            let rejected = tmp.appendingPathComponent("rejected.png")
            func hybridPayload(model: String, output: URL) -> [String: Any] {
                // Exact four keys sent by renderCunnyMetalPreview() in Flutter.
                ["inputPath": rgbPng.path, "outputPath": output.path,
                 "modelPath": packagedNVL.appendingPathComponent(model + ".cny").path,
                 "hybridRestore": true]
            }
            for nvl in nvlModels {
                let out = tmp.appendingPathComponent(nvl + ".png")
                let combined = tmp.appendingPathComponent("Hybrid-" + nvl + ".png")
                precondition(send(hybridPayload(model: nvl, output: combined)) == 1, "Flutter Hybrid payload failed: \(nvl)")
                _ = compare(combined, width:golden.width*2, height:golden.height*2,
                            expected:CuNNyMetalHybridTables.reference(nvl)!, space:space)
                let rgbExpected = golden.rgbExpected?[nvl]
                let source = rgbExpected == nil ? png : rgbPng
                let expected = rgbExpected ?? golden.expected[nvl]!
                precondition(invoke(input:source, output:out, model:nvl, native:false, sharpness:"original") == 1)
                _ = compare(out, width:golden.width*2, height:golden.height*2, expected:expected, space:space)
                precondition(surface.active === previous)
                precondition(invoke(input:source, output:rejected, model:nvl, native:true, sharpness:"original") == 0)
                precondition(invoke(input:source, output:rejected, model:nvl, native:false, sharpness:"strong") == 0)
            }
            // Explicit legacy options still enforce their old type and range:
            // do not silently turn an invalid request into a plausible image.
            let badFields: [[String: Any]] = [
                ["nativeResolutionDS": true], ["dsSharpness": "strong"],
                ["nativeResolutionDS": "false"], ["dsSharpness": "unknown"],
                ["nativeResolutionDS": NSNull()], ["dsSharpness": NSNull()],
                ["hybridRestore": false],
            ]
            for fields in badFields {
                let request = hybridPayload(model: nvlModels[0], output: rejected).merging(fields) { _, rhs in rhs }
                precondition(send(request) == 0)
            }
            let compatible = tmp.appendingPathComponent("legacy-hybrid.png")
            precondition(invoke(input: rgbPng, output: compatible, model: nvlModels[0], native: false,
                                sharpness: "original", hybrid: true) == 1)
            precondition(invoke(input: png, output: rejected, model: ds, native: false, sharpness: "original", hybrid: true) == 0)
            precondition(invoke(input: png, output: rejected, model: soft, native: true, sharpness: "original") == 0)
            precondition(invoke(input: png, output: rejected, model: soft, native: false, sharpness: "light") == 0)
            precondition(invoke(input: png, output: rejected, model: ds, native: false, sharpness: "invalid") == 0)
            let malformed = tmp.appendingPathComponent("malformed.png")
            try! Data("not a PNG".utf8).write(to: malformed)
            precondition(invoke(input: malformed, output: rejected, model: ds, native: true, sharpness: "light") == 0)
            precondition(!FileManager.default.fileExists(atPath: rejected.path))
            precondition(surface.active === previous)
        }
        precondition(done.wait(timeout: .now() + 100) == .success)
        print("PASS one-shot CuNNy Metal PNG vs FP32: all 5 Hybrid and plain NVL 2x grades, SOFT 2x, DS 1x and 2x sharpness, no player mutation or overwrite")
    }
}
