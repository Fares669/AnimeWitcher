// SPDX-License-Identifier: GPL-3.0-only
// Compile with the actual Apple SDK. Machine without an MTLDevice returns 77.
import CoreVideo
import Darwin
import Foundation
import Metal

private struct ColorFixture: Decodable {
    let model: String
    let width, height: Int
    let inputRGB: [UInt8]
    let inputAlpha: [UInt8]?
    struct Case: Decodable {
        let outputWidth, outputHeight: Int
        let colorMatrix, videoRange: String
        let rgb: [UInt8]
        let alpha: [UInt8]?
        let dsSharpness: CuNNyDsSharpness?
    }
    let tests: [Case]
    var hybridRestore: Bool? = nil
    var adaptiveLines: Int? = nil
}
private func makeInput(_ f: ColorFixture) throws -> CVPixelBuffer {
    let attrs: [String:Any] = [kCVPixelBufferMetalCompatibilityKey as String:true,
                                kCVPixelBufferIOSurfacePropertiesKey as String:[:] as [String:Any]]
    var b: CVPixelBuffer?
    guard CVPixelBufferCreate(nil,f.width,f.height,kCVPixelFormatType_32BGRA,attrs as CFDictionary,&b)
            == kCVReturnSuccess, let b, CVPixelBufferLockBaseAddress(b,[]) == kCVReturnSuccess
    else { throw CuNNyError.badGolden }
    defer { CVPixelBufferUnlockBaseAddress(b,[]) }
    guard let p = CVPixelBufferGetBaseAddress(b)?.assumingMemoryBound(to:UInt8.self) else { throw CuNNyError.badGolden }
    for y in 0..<f.height {
        for x in 0..<f.width {
            let i = y * CVPixelBufferGetBytesPerRow(b) + 4*x, j = y*f.width+x
            p[i] = f.inputRGB[3*j+2]; p[i+1] = f.inputRGB[3*j+1]; p[i+2] = f.inputRGB[3*j]
            p[i+3] = f.inputAlpha?[j] ?? 255
        }
    }
    return b
}
private func checkColor(_ f: ColorFixture, dir: URL, program: CuNNyMetalProgram) throws {
    let url = dir.appendingPathComponent(f.model + ".cny")
    let weights = try CuNNyWeights(Data(contentsOf:url))
    let input = try makeInput(f)
    for t in f.tests {
        let nativeDS = t.outputWidth == f.width && t.outputHeight == f.height
        if nativeDS { precondition(f.model.hasSuffix("-DS") && t.rgb != f.inputRGB) }
        let config = CuNNyMetalConfiguration(modelPath:url.path,sourceWidth:f.width,sourceHeight:f.height,
            outputWidth:t.outputWidth,outputHeight:t.outputHeight,colorMatrix:t.colorMatrix,videoRange:t.videoRange,
            nativeResolutionDS:nativeDS,dsSharpness:t.dsSharpness,hybridRestore:f.hybridRestore, adaptiveLines:f.adaptiveLines)
        let r = try CuNNyMetalRuntime(program:program,weights:weights,configuration:config)
        for _ in 0..<4 {
            let semaphore = DispatchSemaphore(value:0)
            let accepted = try r.submit(input) { out in
                defer { semaphore.signal() }
                guard let out, CVPixelBufferLockBaseAddress(out,.readOnly) == kCVReturnSuccess else { fatalError("no output") }
                defer { CVPixelBufferUnlockBaseAddress(out,.readOnly) }
                let base = CVPixelBufferGetBaseAddress(out)!.assumingMemoryBound(to:UInt8.self)
                precondition(CVPixelBufferGetWidth(out) == t.outputWidth && CVPixelBufferGetHeight(out) == t.outputHeight)
                var maximum = 0
                for y in 0..<t.outputHeight {
                    for x in 0..<t.outputWidth {
                        let j = y*t.outputWidth+x, i = y*CVPixelBufferGetBytesPerRow(out)+4*x
                        for c in 0...2 { maximum = max(maximum,abs(Int(base[i+2-c])-Int(t.rgb[3*j+c]))) }
                        let expectedAlpha = t.alpha?[j] ?? 255
                        precondition(abs(Int(base[i+3])-Int(expectedAlpha)) <= (t.alpha == nil ? 0 : 1))
                    }
                }
                precondition(maximum <= 2, "color / phase / resample mismatch: \(maximum)")
            }
            precondition(accepted && semaphore.wait(timeout:.now()+5) == .success)
        }
        // HDR metadata on even a BGRA buffer is never silently processed.
        CVBufferSetAttachment(input,kCVImageBufferTransferFunctionKey,kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ,.shouldPropagate)
        let result = try? r.submit(input) { _ in fatalError("processed HDR") }
        precondition(result == nil)
        CVBufferRemoveAttachment(input,kCVImageBufferTransferFunctionKey)
    }
}

private final class RedrawCount {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
    func record() { lock.lock(); value += 1; lock.unlock() }
}
@main struct CuNNyMetalTests {
    static func main() throws {
        if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--emit-msl" {
            let all = CuNNyMetalKernels.source + "\n" + CuNNyMetalHybrid.source
            try all.write(toFile:CommandLine.arguments[2],atomically:true,encoding:.utf8)
            return
        }
        guard let device = MTLCreateSystemDefaultDevice() else {
            print("SKIP: no Metal device; Apple GPU numerical gate was NOT run"); exit(77)
        }
        let dir = URL(fileURLWithPath:CommandLine.arguments[1])
        let p = try CuNNyMetalProgram(device)
        let test = try JSONDecoder().decode(CuNNyGolden.self,from:Data(contentsOf:dir.appendingPathComponent("goldens.json")))
        let files = try FileManager.default.contentsOfDirectory(at:dir,includingPropertiesForKeys:nil)
            .filter { $0.pathExtension == "cny" }.sorted { $0.path < $1.path }
        let nvlModels = ["veryfast", "faster", "fast", "4x12", "4x16"].map { "CuNNy2-\($0)-NVL" }
        let nvlRGB = Array(nvlModels.suffix(2))
        precondition(Set(files.filter { $0.lastPathComponent.hasSuffix("-NVL.cny") }
            .map { $0.deletingPathExtension().lastPathComponent }) == Set(nvlModels))
        precondition(Set(test.rgbExpected?.keys.map { $0 } ?? []) == Set(nvlRGB))
        precondition(Set(test.rgbFractionalExpected?.keys.map { $0 } ?? []) == Set(nvlRGB))
        precondition(files.filter { $0.lastPathComponent.hasSuffix("-DS.cny") }.count == 5)
        precondition(files.filter { $0.lastPathComponent.hasSuffix("-SOFT.cny") }.count == 5)
        for model in files {
            let w = try CuNNyWeights(Data(contentsOf:model))
            let id = model.deletingPathExtension().lastPathComponent
            try test.verify(program:p,weights:w,model:id)
            if nvlModels.contains(id) {
                try test.verify(program:p,weights:w,model:id,hybridRestore:true)
                print("PASS Restore CNN S → \(id) vs combined upstream FP32 witness")
            }
            if id.hasSuffix("-DS") {
                try test.verify(program:p,weights:w,model:id,nativeResolutionDS:true)
                print("PASS native-size DS Metal vs FP32 golden: \(model.lastPathComponent)")
                for sharpness in CuNNyDsSharpness.allCases where sharpness != .original {
                    try test.verify(program:p,weights:w,model:id,sharpness:sharpness)
                    try test.verify(program:p,weights:w,model:id,nativeResolutionDS:true,sharpness:sharpness)
                }
                print("PASS 1x and 2x DS four optional sharpening levels in Metal vs FP32 golden: \(model.lastPathComponent)")
            }
            print("PASS 2x Metal vs FP32 golden: \(model.lastPathComponent)")
        }
        func fixture(_ i: Int) throws -> ColorFixture {
            try JSONDecoder().decode(ColorFixture.self,from:Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[i])))
        }
        // This fixture contains chroma detail but no luma contrast. Comparing
        // all channels catches luma substitutions, output phase, and BGRA order.
        for nvl in nvlRGB {
            guard let input = test.rgbInput, let rgb2x = test.rgbExpected?[nvl],
                  let fractional = test.rgbFractionalExpected?[nvl] else { throw CuNNyError.badGolden }
            let rgbTests = [
                ColorFixture.Case(outputWidth: test.width*2, outputHeight: test.height*2, colorMatrix:"bt.601",
                    videoRange:"limited",rgb:rgb2x,alpha:nil,dsSharpness:nil),
                ColorFixture.Case(outputWidth:fractional.width,outputHeight:fractional.height,colorMatrix:"bt.709",
                    videoRange:"full",rgb:fractional.rgb,alpha:nil,dsSharpness:nil)
            ]
            let colored = ColorFixture(model:nvl,width:test.width,height:test.height,inputRGB:input,
                inputAlpha:(0..<(test.width*test.height)).map { UInt8(truncatingIfNeeded:$0*23) },tests:rgbTests)
            try checkColor(colored,dir:dir,program:p)
            print("PASS \(nvl) RGB 2x / fractional vs independent equal-luma chroma reference; opaque output; HDR bypass")
        }
        let hybridURL = URL(fileURLWithPath:CommandLine.arguments[4])
        let hybridCases = try JSONDecoder().decode([ColorFixture].self, from:Data(contentsOf:hybridURL))
        precondition(Set(hybridCases.map(\.model)) == Set(nvlModels))
        for f in hybridCases {
            precondition(f.hybridRestore == true)
            try checkColor(f,dir:dir,program:p)
        }
        print("PASS all Hybrid grades repeated, odd geometry, limited/601, full/709, fractional, alpha, HDR bypass")
        // Fused two-halo restore kernels must agree with the independently
        // executed GLSL pre-pass + Restore S + NVL, not just another Metal plan.
        struct AdaptiveFixture: Decodable {
            let width,height: Int
            let inputRGB: Data
            struct Reference: Decodable { let level: Int; let expectedRGB: Data }
            let tests: [Reference]
        }
        let adaptive = try JSONDecoder().decode(AdaptiveFixture.self, from:Data(contentsOf:
            URL(fileURLWithPath:CommandLine.arguments[5])))
        precondition(adaptive.tests.map(\.level) == Array(0...4))
        for test in adaptive.tests {
            let c = ColorFixture.Case(outputWidth:2*adaptive.width, outputHeight:2*adaptive.height,
                colorMatrix:"bt.709",videoRange:"full",rgb:Array(test.expectedRGB),alpha:nil,dsSharpness:nil)
            try checkColor(ColorFixture(model:"CuNNy2-fast-NVL",width:adaptive.width,height:adaptive.height,
                inputRGB:Array(adaptive.inputRGB),inputAlpha:nil,tests:[c],hybridRestore:true,adaptiveLines:test.level),
                dir:dir,program:p)
        }
        print("PASS fused adaptive levels 0...4 vs independent mpv GLSL; edges, fine details, HDR guard, reuse")
        let c = try fixture(2), ds = try fixture(3)
        try checkColor(c,dir:dir,program:p); try checkColor(ds,dir:dir,program:p)
        print("PASS native DS, fractional and 2x color/alpha fixtures with optional sharpening; repeated submissions; HDR bypass (\(device.name))")
        let h = OpaquePointer(bitPattern:UInt(2))!
        let surface = CuNNyMetalSurface()
        let key = UInt64(UInt(bitPattern:h))
        let cfg: [String:Any] = [
            "modelPath":dir.appendingPathComponent(c.model + ".cny").path,
            "sourceWidth":7,"sourceHeight":5,"outputWidth":14,"outputHeight":10,"colorMatrix":"bt.709","videoRange":"full"
        ]
        let json = String(decoding:try JSONSerialization.data(withJSONObject:cfg),as:UTF8.self)
        func nvlConfig(_ name: String, native: Bool = false, sharpness: String? = nil, hybrid: Bool = false, lines: Int? = nil) throws -> String {
            var value = cfg
            value["modelPath"] = dir.appendingPathComponent(name + ".cny").path
            if native {
                value["nativeResolutionDS"] = true
                value["outputWidth"] = cfg["sourceWidth"]; value["outputHeight"] = cfg["sourceHeight"]
            }
            value["dsSharpness"] = sharpness
            if hybrid { value["hybridRestore"] = true }
            value["adaptiveLines"] = lines
            return String(decoding:try JSONSerialization.data(withJSONObject:value),as:UTF8.self)
        }
        let nvl2x = try nvlModels.map { try nvlConfig($0) }
        let hybrid2x = try nvlModels.map { try nvlConfig($0, hybrid:true) }
        let darkHybrid = try (1...4).map { try nvlConfig(nvlModels[0], hybrid:true, lines:$0) }
        let invalidHybrid = try nvlConfig(ds.model, hybrid:true)
        let nvl1x = try nvlModels.map { try nvlConfig($0, native:true) }
        let nvlSharp = try nvlModels.map { try nvlConfig($0, sharpness:"medium") }

        var sharpSoft = cfg; sharpSoft["dsSharpness"] = "light"
        let invalidSharpSoft = String(decoding:try JSONSerialization.data(withJSONObject:sharpSoft),as:UTF8.self)
        var nativeCfg = cfg
        nativeCfg["nativeResolutionDS"] = true
        nativeCfg["outputWidth"] = cfg["sourceWidth"]; nativeCfg["outputHeight"] = cfg["sourceHeight"]
        let soft1x = String(decoding:try JSONSerialization.data(withJSONObject:nativeCfg),as:UTF8.self)
        nativeCfg["modelPath"] = dir.appendingPathComponent(ds.model + ".cny").path
        let ds1x = String(decoding:try JSONSerialization.data(withJSONObject:nativeCfg),as:UTF8.self)
        let dsSharpened: [String] = try CuNNyDsSharpness.allCases.filter { $0 != .original }.map { mode in
            var config = nativeCfg
            config["dsSharpness"] = mode.rawValue
            return String(decoding:try JSONSerialization.data(withJSONObject:config),as:UTF8.self)
        }
        nativeCfg["dsSharpness"] = "unknown"
        let invalidSharpDS = String(decoding:try JSONSerialization.data(withJSONObject:nativeCfg),as:UTF8.self)
        precondition(animewitcherCuNNyConfigure(key,json) == 0) // fake / SW handles have no lifecycle.
        precondition(animewitcherCuNNyHybridVersion() >= 1 && animewitcherCuNNyHybridSurface(key) == 0)
        let redraws = RedrawCount()
        CuNNyMetalRegistry.shared.attach(surface,h) { redraws.record() }
        precondition(animewitcherCuNNyHybridSurface(key) == 1)
        let done = DispatchSemaphore(value:0)
        DispatchQueue.global().async {
            for i in hybrid2x.indices {
                precondition(animewitcherCuNNyConfigure(key,nvl2x[i]) == 1)
                let bytes = surface.active!.estimatedImageBytes
                let before = redraws.count
                precondition(animewitcherCuNNyConfigure(key,hybrid2x[i]) == 1 && redraws.count == before + 1)
                precondition(surface.active!.estimatedImageBytes == bytes + 8 * 7 * 5)
                precondition(animewitcherCuNNyConfigure(key,hybrid2x[i]) == 1 && redraws.count == before + 1)
            }
            precondition(animewitcherCuNNyConfigure(key,hybrid2x[0]) == 1)
            let baseBytes = surface.active!.estimatedImageBytes
            for config in darkHybrid {
                let before = redraws.count
                precondition(animewitcherCuNNyConfigure(key,config) == 1 && redraws.count == before+1)
                precondition(animewitcherCuNNyConfigure(key,config) == 1 && redraws.count == before+1)
                precondition(surface.active!.estimatedImageBytes == baseBytes)
            }
            precondition(animewitcherCuNNyConfigure(key,invalidHybrid) == 0 && animewitcherCuNNyStatus(key) == 0)
            print("PASS switching NVL → Hybrid, single paused redraw, DS + Hybrid rejected, one source-sized extra texture")
            for _ in 0..<3 {
                // Changing the selected grade must replace the active plan
                // and request one redraw; reapplying it must not.
                for config in nvl2x {
                    let start = redraws.count
                    precondition(animewitcherCuNNyConfigure(key,config) == 1 && redraws.count == start + 1)
                    precondition(animewitcherCuNNyConfigure(key,config) == 1 && redraws.count == start + 1)
                }
                for i in nvl2x.indices {
                    // This includes luma NVL: they share CNY1 weights format
                    // with DS but cannot use its native-size/sharpen flags.
                    precondition(animewitcherCuNNyConfigure(key,nvl2x[i]) == 1)
                    let start = redraws.count
                    precondition(animewitcherCuNNyConfigure(key,nvl1x[i]) == 0 && redraws.count == start + 1)
                    animewitcherCuNNyDisable(key)
                    precondition(redraws.count == start + 1)
                    precondition(animewitcherCuNNyConfigure(key,nvl2x[i]) == 1)
                    precondition(animewitcherCuNNyConfigure(key,nvlSharp[i]) == 0)
                    precondition(animewitcherCuNNyStatus(key) == 0)
                }
                precondition(animewitcherCuNNyConfigure(key,nvl2x[0]) == 1)
                let start = redraws.count
                precondition(animewitcherCuNNyConfigure(key,json) == 1 && redraws.count == start + 1)
                precondition(animewitcherCuNNyStatus(key) == 1)
                precondition(animewitcherCuNNyConfigure(key,ds1x) == 1)
                precondition(animewitcherCuNNyStatus(key) == 1)
                for config in dsSharpened {
                    precondition(animewitcherCuNNyConfigure(key,config) == 1)
                }
                precondition(animewitcherCuNNyConfigure(key,invalidSharpDS) == 0)
                precondition(animewitcherCuNNyStatus(key) == 0)
                precondition(animewitcherCuNNyConfigure(key,ds1x) == 1)
                precondition(animewitcherCuNNyConfigure(key,invalidSharpSoft) == 0)
                precondition(animewitcherCuNNyStatus(key) == 0)
                precondition(animewitcherCuNNyConfigure(key,soft1x) == 0)
                precondition(animewitcherCuNNyStatus(key) == 0)
                precondition(animewitcherCuNNyConfigure(key,ds1x) == 1)
                animewitcherCuNNyDisable(key)
                precondition(animewitcherCuNNyStatus(key) == 0)
            }
            done.signal()
        }
        precondition(done.wait(timeout:.now()+120) == .success)
        CuNNyMetalRegistry.shared.detach(surface,h)
        precondition(animewitcherCuNNyHybridSurface(key) == 0)
        print("PASS real C ABI: 5 NVL grades, DS-only modes rejected, redraw on change only, SOFT 2x → DS 1x → all DS sharpening levels, disable/reopen and detached-handle fallback")
    }
}
