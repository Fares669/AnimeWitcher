// SPDX-License-Identifier: GPL-3.0-only
import CoreVideo
import Foundation
import Metal

// Only an actual hardware TextureHW registers. Software fallbacks, external
// VideoViews and iOS simulator renderers never acquire a configuration token.
// Never dereference a handle supplied by Dart: it is only a dictionary key.
final class CuNNyMetalRegistry {
    static let shared = CuNNyMetalRegistry()
    private let lock = NSLock()
    private struct WeakSurface {
        weak var value: CuNNyMetalSurface?
        let requestRedraw: (() -> Void)?
    }
    private var entries = [UInt:WeakSurface]()
    private weak var cachedProgram: CuNNyMetalProgram?
    private let compileLock = NSLock()

    func attach(_ surface: CuNNyMetalSurface, _ handle: OpaquePointer, requestRedraw: (() -> Void)? = nil) {
        lock.lock()
        entries[UInt(bitPattern:handle)] = WeakSurface(value:surface, requestRedraw:requestRedraw)
        lock.unlock()
    }
    func redrawIfChanged(_ surface: CuNNyMetalSurface, key: UInt, previous: UInt64?) {
        guard surface.activeRevision != previous else { return }
        lock.lock()
        let entry = entries[key]
        let request = entry?.value === surface ? entry?.requestRedraw : nil
        lock.unlock()
        request?()
    }
    func detach(_ surface: CuNNyMetalSurface, _ handle: OpaquePointer) {
        let key = UInt(bitPattern:handle)
        lock.lock()
        if entries[key]?.value === surface {
            entries.removeValue(forKey:key)
            // CuNNy uses the existing mpv frame-generation gate too; do not
            // strand its per-handle counters after the texture owner is gone.
            Anime4KFrameDedupRegistry.shared.reset(for:key)
        }
        lock.unlock()
        surface.disable()
    }
    func surface(_ key: UInt) -> CuNNyMetalSurface? {
        lock.lock(); defer { lock.unlock() }; return entries[key]?.value
    }
    func program() throws -> CuNNyMetalProgram {
        // Independent from frame/status locks; no render callback compiles.
        compileLock.lock(); defer { compileLock.unlock() }
        if let p = cachedProgram { return p }
        guard let d = MTLCreateSystemDefaultDevice() else { throw CuNNyError.unsupported }
        let p = try CuNNyMetalProgram(d)
        cachedProgram = p
        return p
    }
}

final class CuNNyMetalSurface {
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var runtime: CuNNyMetalRuntime?
    private var config: CuNNyMetalConfiguration?
    // One enhanced frame, paired to media_kit's *currently published* input.
    private var displayed: (CVPixelBuffer,CVPixelBuffer)?

    var active: CuNNyMetalRuntime? { lock.lock(); defer { lock.unlock() }; return runtime }
    /// Observing a change must not retain an obsolete, full-size GPU plan during a switch.
    var activeRevision: UInt64? { lock.lock(); defer { lock.unlock() }; return runtime == nil ? nil : generation }

    func enhanced(for source: CVPixelBuffer) -> CVPixelBuffer? {
        lock.lock(); defer { lock.unlock() }
        guard let pair = displayed, pair.0 === source else { return nil }; return pair.1
    }
    func publish(_ output: CVPixelBuffer?, for source: CVPixelBuffer, plan: CuNNyMetalRuntime) {
        lock.lock(); defer { lock.unlock() }
        guard runtime === plan else { return } // Switch, seek reconfigure, detach or failure.
        displayed = output.map { (source, $0) }
    }
    func disable() {
        lock.lock(); defer { lock.unlock() }
        generation &+= 1; runtime = nil; config = nil; displayed = nil
    }
    func fail(_ plan: CuNNyMetalRuntime) {
        lock.lock(); defer { lock.unlock() }
        guard runtime === plan else { return }
        generation &+= 1; runtime = nil; config = nil; displayed = nil
    }
    private func current(_ token: UInt64) -> Bool {
        lock.lock(); defer { lock.unlock() }; return token == generation
    }
    func configure(_ c: CuNNyMetalConfiguration) throws -> Bool {
        guard c.eligible, !Thread.isMainThread else { disable(); throw CuNNyError.unsupported }
        lock.lock()
        if config == c, runtime != nil { lock.unlock(); return true }
        generation &+= 1
        let token = generation
        let reusableProgram = runtime?.program
        config = nil; runtime = nil; displayed = nil
        lock.unlock()

        let url = URL(fileURLWithPath:c.modelPath)
        let modelName = url.deletingPathExtension().lastPathComponent
        guard url.pathExtension == "cny", let n = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize,
              (8...524288).contains(n) else { throw CuNNyError.invalidModel }
        let model = try CuNNyWeights(Data(contentsOf:url))
        guard current(token) else { return false }
        let p = try reusableProgram ?? CuNNyMetalRegistry.shared.program()
        let goldenURL = url.deletingLastPathComponent().appendingPathComponent("goldens.json")
        guard let bytes = try goldenURL.resourceValues(forKeys:[.fileSizeKey]).fileSize, bytes <= 65536
        else { throw CuNNyError.badGolden }
        let golden = try JSONDecoder().decode(CuNNyGolden.self, from:Data(contentsOf:goldenURL))
        guard current(token) else { return false }
        try golden.verify(program:p, weights:model, model:modelName,
            nativeResolutionDS:c.nativeResolutionDS == true, sharpness:c.sharpness, hybridRestore:c.hybridRestore == true)
        // Do not allocate a full-resolution working set after a route closes
        // while the actual-device probe was running.
        guard current(token) else { return false }
        let next = try CuNNyMetalRuntime(program:p, weights:model, configuration:c)
        lock.lock(); defer { lock.unlock() }
        guard generation == token else { return false }
        config = c; runtime = next; return true
    }
}

@_cdecl("animewitcher_cunny_metal_configure")
public func animewitcherCuNNyConfigure(_ key: UInt64, _ json: UnsafePointer<CChar>?) -> Int32 {
    let registry = CuNNyMetalRegistry.shared
    guard let s = registry.surface(UInt(key)) else { return 0 }
    let previous = s.activeRevision
    defer { registry.redrawIfChanged(s, key:UInt(key), previous:previous) }
    guard let json, let config = try? JSONDecoder().decode(CuNNyMetalConfiguration.self,
        from:Data(String(cString:json).utf8)) else { s.disable(); return 0 }
    do {
        let ready = try s.configure(config)
        return ready && CuNNyMetalRegistry.shared.surface(UInt(key)) === s ? 1 : 0
    } catch { return 0 }
}
@_cdecl("animewitcher_cunny_metal_disable")
public func animewitcherCuNNyDisable(_ key: UInt64) {
    let registry = CuNNyMetalRegistry.shared
    guard let s = registry.surface(UInt(key)) else { return }
    let previous = s.activeRevision
    s.disable()
    registry.redrawIfChanged(s, key:UInt(key), previous:previous)
}

@_cdecl("animewitcher_cunny_metal_status")
public func animewitcherCuNNyStatus(_ key: UInt64) -> Int32 {
    CuNNyMetalRegistry.shared.surface(UInt(key))?.active != nil ? 1 : 0
}

// Older plugins ignore unknown JSON fields. Dart consults this capability
// before dispatching Hybrid so a stale binary cannot show plain CuNNy2.
@_cdecl("animewitcher_cunny_metal_hybrid_version")
public func animewitcherCuNNyHybridVersion() -> Int32 { 2 }

// The classic Anime4K configure call can precompile absent any player surface.
// Source-size Hybrid still requires the actual media_kit hardware texture; this
// read-only query neither creates a device nor uploads neural model resources.
@_cdecl("animewitcher_cunny_metal_hybrid_surface")
public func animewitcherCuNNyHybridSurface(_ key: UInt64) -> Int32 {
    CuNNyMetalRegistry.shared.surface(UInt(key)) == nil ? 0 : 1
}
