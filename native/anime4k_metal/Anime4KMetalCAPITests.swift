import CoreGraphics
import CoreImage
import Foundation

@main
struct Anime4KMetalCAPITests {
    /// Exercise the shipped C ABI, including PNG encode/decode, rather than
    /// just checking that its configuration succeeded or that a file exists.
    private static func checkOpaqueSample(
        temporaryDirectory: URL,
        sample: URL,
        shaderDirectory: URL,
        identity: URL,
        context: CIContext,
        colorSpace: CGColorSpace
    ) throws {
        guard let jpeg = CIImage(contentsOf: sample) else {
            preconditionFailure("missing bundled anime sample")
        }
        let side = 256
        let input = temporaryDirectory.appendingPathComponent("anime-source.png")
        let scaled = jpeg.transformed(by: CGAffineTransform(
            scaleX: CGFloat(side) / jpeg.extent.width,
            y: CGFloat(side) / jpeg.extent.height
        )).cropped(to: CGRect(x: 0, y: 0, width: side, height: side))
        try context.writePNGRepresentation(
            of: scaled, to: input, format: .RGBA8, colorSpace: colorSpace, options: [:]
        )

        func render(_ label: String, _ shaders: [URL], scale: Int) throws -> [UInt8] {
            let size = side * scale
            let output = temporaryDirectory.appendingPathComponent(label + ".png")
            var config: [String: Any] = [
                "shaderPaths": shaders.map { $0.path }, "pipelineHash": label,
                "precision": "mixedFP16",
            ]
            if scale == 2 {
                config["outputWidth"] = size
                config["outputHeight"] = size
            }
            let json = String(decoding: try JSONSerialization.data(withJSONObject: config), as: UTF8.self)
            let status = input.path.withCString { src in
                output.path.withCString { dst in
                    json.withCString { animewitcherAnime4KMetalProcessPreview(src, dst, $0) }
                }
            }
            guard status == 1, let decoded = CIImage(contentsOf: output),
                  decoded.extent.size == CGSize(width: size, height: size) else {
                preconditionFailure("\(label): renderer must produce a correctly sized PNG")
            }
            var pixels = [UInt8](repeating: 0, count: size * size * 4)
            pixels.withUnsafeMutableBytes { raw in
                context.render(
                    decoded, toBitmap: raw.baseAddress!, rowBytes: size * 4,
                    bounds: decoded.extent, format: .RGBA8, colorSpace: colorSpace
                )
            }
            var minimum = 255
            var maximum = 0
            for i in stride(from: 0, to: pixels.count, by: 4) {
                precondition(pixels[i + 3] == 255, "\(label): unexpected transparency")
                let luma = (77 * Int(pixels[i]) + 150 * Int(pixels[i + 1]) + 29 * Int(pixels[i + 2])) >> 8
                minimum = min(minimum, luma)
                maximum = max(maximum, luma)
            }
            precondition(maximum - minimum > 12, "\(label): output must not be a blank frame")
            return pixels
        }

        let numeric = temporaryDirectory.appendingPathComponent("feature-lane.glsl")
        try """
        //!DESC Anime4K-Preview-Feature-Lane
        //!HOOK MAIN
        //!BIND MAIN
        vec4 hook() {
            return vec4(MAIN_tex(MAIN_pos).rgb, 0.25);
        }
        """.write(to: numeric, atomically: true, encoding: .utf8)
        let original = try render("identity-1x", [identity], scale: 1)
        let featureLane = try render("feature-lane", [numeric], scale: 1)
        precondition(featureLane == original, "dropping network alpha must preserve the exact RGB")

        let restore = shaderDirectory.appendingPathComponent("Anime4K_Restore_CNN_S.glsl")
        let restored = try render("restore-s-1x", [restore], scale: 1)
        precondition(restored != original, "Restore S must actually process the sample")
        // The exact Mode A / S chain: the repeated upscaler at the S floor is
        // deduplicated and the automatic downscalers skip at exactly 2×.
        let modeA = [
            "Anime4K_Clamp_Highlights.glsl", "Anime4K_Restore_CNN_S.glsl",
            "Anime4K_Upscale_CNN_x2_S.glsl", "Anime4K_AutoDownscalePre_x2.glsl",
            "Anime4K_AutoDownscalePre_x4.glsl",
        ].map { shaderDirectory.appendingPathComponent($0) }
        let plain2x = try render("identity-2x", [identity], scale: 2)
        let enhanced = try render("anime4k-mode-a-s-2x", modeA, scale: 2)
        precondition(enhanced != plain2x, "Mode A / S must actually process the sample")
        print("Anime4K settings preview: opaque PNG, exact RGB, real A/S 2× and Restore S 1× passed")
    }

    private static func checkHardwareSurfaceLifecycle() {
        let handleAddress: UInt64 = 0xA41E5
        let handle = OpaquePointer(bitPattern: UInt(handleAddress))!
        let first = NSObject(), second = NSObject()
        let bridge = Anime4KMediaKitBridge.shared
        precondition(animewitcherAnime4KMetalSurface(0) == 0)
        precondition(animewitcherAnime4KMetalSurface(handleAddress) == 0,
                     "unknown or software texture must not advertise hardware")
        bridge.registerRedrawObserver(handle: handle, owner: ObjectIdentifier(first)) {}
        precondition(animewitcherAnime4KMetalSurface(handleAddress) == 1,
                     "hardware surface must be visible even before configuration")
        bridge.registerRedrawObserver(handle: handle, owner: ObjectIdentifier(second)) {}
        bridge.unregisterRedrawObserver(handle: handle, owner: ObjectIdentifier(first))
        precondition(animewitcherAnime4KMetalSurface(handleAddress) == 1,
                     "an old renderer must not unregister its replacement")
        animewitcherAnime4KMetalDisable(handleAddress)
        precondition(animewitcherAnime4KMetalSurface(handleAddress) == 1,
                     "Off must not lose the renderer's hardware capability")
        bridge.unregisterRedrawObserver(handle: handle, owner: ObjectIdentifier(second))
        precondition(animewitcherAnime4KMetalSurface(handleAddress) == 0,
                     "disposed renderer must cease advertising hardware")
    }

    static func main() throws {
        checkHardwareSurfaceLifecycle()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "anime4k-capi-tests-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let shaderURL = root.appendingPathComponent("identity.glsl")
        try """
        //!DESC Anime4K-CAPI-Identity
        //!HOOK MAIN
        //!BIND MAIN
        vec4 hook() {
            return MAIN_tex(MAIN_pos);
        }
        """.write(to: shaderURL, atomically: true, encoding: .utf8)

        let handleAddress: UInt64 = 0xA41E4
        let configuration: [String: Any] = [
            "shaderPaths": [shaderURL.path],
            "pipelineHash": "capi-test",
            "sourceWidth": 8,
            "sourceHeight": 8,
            "outputWidth": 8,
            "outputHeight": 8,
            "precision": "mixedFP16",
        ]
        let data = try JSONSerialization.data(withJSONObject: configuration)
        let json = String(decoding: data, as: UTF8.self)

        func configureReady() {
            let configured = json.withCString { pointer in
                Anime4KMetalDartAPI.configure(
                    handleAddress: handleAddress,
                    configurationJSON: pointer
                )
            }
            precondition(
                configured == Anime4KMetalDartStatus.ready.rawValue,
                "valid per-player configuration must become ready"
            )
            precondition(
                Anime4KMetalDartAPI.status(handleAddress: handleAddress)
                    == Anime4KMetalDartStatus.ready.rawValue
            )
        }

        configureReady()

        let requiredBytes = Anime4KMetalDartAPI.telemetry(
            handleAddress: handleAddress,
            buffer: nil,
            capacity: 0
        )
        precondition(
            requiredBytes > 1,
            "configured runtime must expose NUL-terminated telemetry"
        )

        var telemetryBytes = [UInt8](
            repeating: 0,
            count: Int(requiredBytes)
        )
        let writtenBytes = telemetryBytes.withUnsafeMutableBufferPointer { buffer in
            Anime4KMetalDartAPI.telemetry(
                handleAddress: handleAddress,
                buffer: buffer.baseAddress,
                capacity: Int32(buffer.count)
            )
        }
        precondition(writtenBytes == requiredBytes)
        precondition(telemetryBytes.last == 0, "C ABI telemetry must be NUL terminated")

        let telemetryData = Data(telemetryBytes.dropLast())
        let telemetryObject = try JSONSerialization.jsonObject(with: telemetryData)
        guard let telemetry = telemetryObject as? [String: Any] else {
            preconditionFailure("telemetry must decode to a JSON object")
        }
        precondition(telemetry["averageFrameTimeMs"] is NSNumber)
        precondition(telemetry["p95FrameTimeMs"] is NSNumber)
        precondition((telemetry["processedFrames"] as? NSNumber)?.intValue == 0)
        precondition(telemetry["lateOrDroppedFrames"] is NSNumber)
        precondition((telemetry["inputWidth"] as? NSNumber)?.intValue == 8)
        precondition((telemetry["inputHeight"] as? NSNumber)?.intValue == 8)
        precondition((telemetry["processingWidth"] as? NSNumber)?.intValue == 8)
        precondition((telemetry["processingHeight"] as? NSNumber)?.intValue == 8)
        precondition(telemetry["lowPowerMode"] is Bool)
        let thermal = telemetry["thermalLevel"] as? String
        precondition(
            ["nominal", "fair", "serious", "critical"].contains(thermal ?? ""),
            "native thermal state must use the Dart policy vocabulary"
        )
        precondition(
            Anime4KMetalDartAPI.telemetry(
                handleAddress: 0,
                buffer: nil,
                capacity: 0
            ) == 0,
            "invalid handles must fail closed"
        )

        // The settings preview must exercise the same native Metal runtime as
        // playback without creating a Flutter external texture or second video
        // renderer. Use an actual PNG so this covers decode -> CVPixelBuffer ->
        // Metal -> CVPixelBuffer -> PNG end to end on Apple CI.
        let previewInputURL = root.appendingPathComponent("preview-input.png")
        let previewOutputURL = root.appendingPathComponent("preview-output.png")
        let previewContext = CIContext(options: nil)
        let previewBounds = CGRect(x: 0, y: 0, width: 16, height: 12)
        let previewSource = CIImage(
            color: CIColor(red: 0.25, green: 0.5, blue: 0.75, alpha: 1)
        ).cropped(to: previewBounds)
        let previewColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ??
            CGColorSpaceCreateDeviceRGB()
        try previewContext.writePNGRepresentation(
            of: previewSource,
            to: previewInputURL,
            format: .RGBA8,
            colorSpace: previewColorSpace,
            options: [:]
        )
        let previewConfiguration: [String: Any] = [
            "shaderPaths": [shaderURL.path],
            "pipelineHash": "preview-capi-test",
            "precision": "mixedFP16",
        ]
        let previewData = try JSONSerialization.data(
            withJSONObject: previewConfiguration
        )
        let previewJSON = String(decoding: previewData, as: UTF8.self)
        let previewResult = previewInputURL.path.withCString { inputPointer in
            previewOutputURL.path.withCString { outputPointer in
                previewJSON.withCString { jsonPointer in
                    animewitcherAnime4KMetalProcessPreview(
                        inputPointer,
                        outputPointer,
                        jsonPointer
                    )
                }
            }
        }
        precondition(previewResult == 1, "native one-shot preview must succeed")
        let previewAttributes = try FileManager.default.attributesOfItem(
            atPath: previewOutputURL.path
        )
        precondition(
            (previewAttributes[.size] as? NSNumber)?.intValue ?? 0 > 0,
            "native one-shot preview must write a non-empty PNG"
        )
        guard let previewOutput = CIImage(contentsOf: previewOutputURL) else {
            preconditionFailure("native one-shot preview PNG must be decodable")
        }
        precondition(Int(previewOutput.extent.width) == 16)
        precondition(Int(previewOutput.extent.height) == 12)

        func previewAtExtent(_ dimensions: [String: Int]) throws -> Int32 {
            let config = previewConfiguration.merging(dimensions) { _, rhs in rhs }
            let data = try JSONSerialization.data(withJSONObject: config)
            let json = String(decoding: data, as: UTF8.self)
            return previewInputURL.path.withCString { inputPointer in
                previewOutputURL.path.withCString { outputPointer in
                    json.withCString { jsonPointer in
                        animewitcherAnime4KMetalProcessPreview(
                            inputPointer, outputPointer, jsonPointer
                        )
                    }
                }
            }
        }
        let doubled = try previewAtExtent(["outputWidth": 32, "outputHeight": 24])
        precondition(doubled == 1, "comparison must run the same pipeline at 2×")
        let doubleOutput = CIImage(contentsOf: previewOutputURL)
        precondition(doubleOutput?.extent.size == CGSize(width: 32, height: 24))
        let incompleteExtent = try previewAtExtent(["outputWidth": 32])
        precondition(incompleteExtent == 0, "comparison requires both dimensions")
        let mismatched = try previewAtExtent(["outputWidth": 32, "outputHeight": 12])
        precondition(mismatched == 0, "comparison must keep the original aspect ratio")
        let missingInputResult = root.appendingPathComponent("missing.png").path
            .withCString { inputPointer in
                previewOutputURL.path.withCString { outputPointer in
                    previewJSON.withCString { jsonPointer in
                        animewitcherAnime4KMetalProcessPreview(
                            inputPointer,
                            outputPointer,
                            jsonPointer
                        )
                    }
                }
            }
        precondition(
            missingInputResult == 0,
            "one-shot preview must fail closed for an unreadable source"
        )

        if CommandLine.arguments.count == 3 {
            try checkOpaqueSample(
                temporaryDirectory: root,
                sample: URL(fileURLWithPath: CommandLine.arguments[1]),
                shaderDirectory: URL(fileURLWithPath: CommandLine.arguments[2]),
                identity: shaderURL, context: previewContext, colorSpace: previewColorSpace
            )
        }

        // Simulate a post-configure native failure/removal. The C API must not
        // keep reporting its cached configure-time `ready` value because Dart
        // relies on status polling to restore the exact mpv GLSL pipeline.
        guard let nativeHandle = OpaquePointer(bitPattern: UInt(handleAddress)) else {
            preconditionFailure("test handle must be representable")
        }
        Anime4KMediaKitBridge.shared.disable(handle: nativeHandle)
        precondition(
            Anime4KMetalDartAPI.status(handleAddress: handleAddress)
                == Anime4KMetalDartStatus.failed.rawValue,
            "runtime disappearing asynchronously must invalidate cached ready status"
        )

        // A subsequent explicit configuration can recover the same player.
        configureReady()

        Anime4KMetalDartAPI.disable(handleAddress: handleAddress)
        precondition(
            Anime4KMetalDartAPI.status(handleAddress: handleAddress)
                == Anime4KMetalDartStatus.disabled.rawValue,
            "explicit disable must clear the per-player Metal runtime"
        )

        let malformed = "{not-json".withCString { pointer in
            Anime4KMetalDartAPI.configure(
                handleAddress: handleAddress,
                configurationJSON: pointer
            )
        }
        precondition(
            malformed == Anime4KMetalDartStatus.failed.rawValue,
            "malformed configuration must fail closed"
        )
        precondition(
            Anime4KMetalDartAPI.status(handleAddress: handleAddress)
                == Anime4KMetalDartStatus.failed.rawValue
        )

        Anime4KMetalDartAPI.disable(handleAddress: handleAddress)
        print("Anime4KMetalCAPITests: PASS")
    }
}
