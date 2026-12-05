// SPDX-License-Identifier: GPL-3.0-only
// Test-only executable (never installed in the plugin). The build script
// adds a timestamp observer to private copies of the production completions.
import CoreVideo
import Darwin
import Foundation
import Metal

enum CuNNyBenchClock {
    private static let lock = NSLock()
    private static var pending: Double?
    static func record(_ b: MTLCommandBuffer) {
        let start = b.gpuStartTime, end = b.gpuEndTime
        lock.lock(); defer { lock.unlock() }
        pending = b.status == .completed && start.isFinite && end.isFinite && end > start && start > 0
            ? 1000 * (end - start) : nil
    }
    static func take() -> Double? {
        lock.lock(); defer { lock.unlock() }
        let ms = pending; pending = nil; return ms
    }
}

private func cpuSeconds() -> Double {
    var r = rusage()
    guard getrusage(RUSAGE_SELF, &r) == 0 else { return .nan }
    return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) +
        Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6
}

@main struct CuNNyMetalBenchmark {
    static func main() throws {
        let a = CommandLine.arguments
        guard a.count >= 10, ["anime4k","cunny","hybrid"].contains(a[1]),
              let width = Int(a[3]), let height = Int(a[4]), let ow = Int(a[5]), let oh = Int(a[6]),
              [width,height,ow,oh].allSatisfy({ (1...8192).contains($0) }),
              let d = MTLCreateSystemDefaultDevice() else { throw CuNNyError.unsupported }
        let variant = a[1], model = URL(fileURLWithPath:a[9])
        let cfg = CuNNyMetalConfiguration(modelPath:model.path,sourceWidth:width,sourceHeight:height,
            outputWidth:ow,outputHeight:oh,colorMatrix:a[7],videoRange:a[8],hybridRestore:variant == "hybrid")
        guard cfg.eligible else { throw CuNNyError.unsupported }
        typealias Submit = (CVPixelBuffer, @escaping (CVPixelBuffer?) -> Void) throws -> Bool
        let submit: Submit
        var estimatedImageBytes: Int?
        switch variant {
        case "cunny", "hybrid":
            let p = try CuNNyMetalProgram(d)
            let weights = try CuNNyWeights(Data(contentsOf:model))
            let golden = try JSONDecoder().decode(CuNNyGolden.self,from:Data(contentsOf:
                model.deletingLastPathComponent().appendingPathComponent("goldens.json")))
            try golden.verify(program:p, weights:weights, model:model.deletingPathExtension().lastPathComponent,
                              hybridRestore:variant == "hybrid")
            let runtime = try CuNNyMetalRuntime(program:p,weights:weights,configuration:cfg)
            estimatedImageBytes = runtime.estimatedImageBytes
            submit = { source,done in try runtime.submit(source,completion:done) }
        default:
            let runtime = try Anime4KMetalRuntime(device:d,maxInflightFrames:1)
            let paths = Array(a[9...])
            try runtime.configure(Anime4KMetalRuntimeConfiguration(shaderPaths:paths,pipelineHash:paths.joined(),
                sourceWidth:width,sourceHeight:height,outputWidth:ow,outputHeight:oh,precision:.mixedFP16))
            submit = { source,done in
                runtime.process(pixelBuffer:source) { output in done(runtime.status == .ready ? output : nil) } == .submitted
            }
        }
        let bytes = width * height * 4
        let url = URL(fileURLWithPath:a[2]), handle = try FileHandle(forReadingFrom:url)
        defer { try? handle.close() }
        let length = try handle.seekToEnd()
        guard length % UInt64(bytes) == 0, length / UInt64(bytes) >= 16 else { throw CuNNyError.unsupported }
        let frames = Int(length / UInt64(bytes))
        var source: CVPixelBuffer?
        let attrs: [String:Any] = [kCVPixelBufferMetalCompatibilityKey as String:true,
                                  kCVPixelBufferIOSurfacePropertiesKey as String:[:] as [String:Any]]
        guard CVPixelBufferCreate(nil,width,height,kCVPixelFormatType_32BGRA,attrs as CFDictionary,&source)
                == kCVReturnSuccess, let src = source else { throw CuNNyError.outOfMemory }
        var times = [Double](), cpu = 0.0, wall = 0.0, allocated = 0
        let warmup = 8, startThermal = ProcessInfo.processInfo.thermalState.rawValue
        for n in -warmup..<frames {
            if n == -warmup || n == 0 { try handle.seek(toOffset:0) }
            try autoreleasepool {
                guard let frame = try handle.read(upToCount:bytes), frame.count == bytes,
                      CVPixelBufferLockBaseAddress(src,[]) == kCVReturnSuccess else { throw CuNNyError.unsupported }
                do {
                    defer { CVPixelBufferUnlockBaseAddress(src,[]) }
                    guard let dst = CVPixelBufferGetBaseAddress(src) else { throw CuNNyError.unsupported }
                    let row = CVPixelBufferGetBytesPerRow(src)
                    frame.withUnsafeBytes { p in
                        for y in 0..<height {
                            memcpy(dst.advanced(by:row*y),p.baseAddress!.advanced(by:width*4*y),width*4)
                        }
                    }
                }
                let done = DispatchSemaphore(value:0), start = ProcessInfo.processInfo.systemUptime, c = cpuSeconds()
                guard try submit(src,{ out in
                    precondition(out != nil, "invalid GPU submission"); done.signal()
                }), done.wait(timeout:.now()+20) == .success else { throw CuNNyError.failedGPU }
                let cpuDelta = cpuSeconds()-c, delta = ProcessInfo.processInfo.systemUptime-start
                guard let t = CuNNyBenchClock.take() else {
                    print("SKIP GPU timings: Metal command buffer completed, but device exposes no usable timestamps")
                    exit(77)
                }
                if n >= 0 {
                    times.append(t); cpu += cpuDelta; wall += delta
                    allocated = max(allocated,d.currentAllocatedSize)
                }
            }
        }
        let sorted = times.sorted()
        var usage = rusage()
        guard getrusage(RUSAGE_SELF,&usage) == 0 else { throw CuNNyError.unsupported }
        var out: [String:Any] = [
            "scope":"offscreen native compute; excludes Flutter, mpv decode, display and GL handoff",
            "device":d.name,"os":ProcessInfo.processInfo.operatingSystemVersionString,"variant":variant,
            "modelOrChain":Array(a[9...]).map { URL(fileURLWithPath:$0).lastPathComponent },
            "clip":url.lastPathComponent,"input":[width,height],"output":[ow,oh],"color":[cfg.colorMatrix,cfg.videoRange],
            "frames":frames,"warmupExcluded":warmup,"gpuMeanMs":times.reduce(0,+)/Double(frames),
            "gpuMedianMs":(sorted[(frames-1)/2] + sorted[frames/2])/2,
            "gpuP95Ms":sorted[Int(ceil(0.95 * Double(frames)))-1],"gpuMs":times,
            "processCpuSecondsDuringSubmissions":cpu,"wallSecondsDuringSubmissions":wall,
            "oneCorePercentDuringSubmissions":100*cpu/wall,"processPeakRSSBytesIncludesWarmup":usage.ru_maxrss,
            "metalCurrentAllocatedPeakSampleBytes":allocated,"thermalStateRawAtStart":startThermal,
            "thermalStateRawAtEnd":ProcessInfo.processInfo.thermalState.rawValue,
            "notMeasured":["electrical power","viewer frame pacing","playback drops","system GPU resident bytes"],
        ]
        if let n = estimatedImageBytes { out["estimatedAdmittedTextureBytes"] = n }
        let json = try JSONSerialization.data(withJSONObject:out,options:[.sortedKeys])
        print(String(decoding:json,as:UTF8.self))
    }
}
