// Copyright 2026 AnimeWitcher contributors
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import CoreVideo
import Foundation
import Metal

/// Bounds complete Anime4K publications, not merely the compute command buffer.
///
/// The reservation spans the complete asynchronous Metal publication into
/// media_kit's destination IOSurface. It keeps per-player frame ownership bounded
/// while Flutter catches up with the texture registry.
struct Anime4KMetalPublicationLedger {
    private let capacity: Int
    private var inflightByRuntime: [UInt: Int] = [:]

    init(capacity: Int) {
        precondition(capacity > 0)
        self.capacity = capacity
    }

    mutating func reserve(for runtimeKey: UInt) -> Bool {
        let current = inflightByRuntime[runtimeKey, default: 0]
        guard current < capacity else { return false }
        inflightByRuntime[runtimeKey] = current + 1
        return true
    }

    mutating func release(for runtimeKey: UInt) {
        let current = inflightByRuntime[runtimeKey, default: 0]
        guard current > 0 else { return }
        if current == 1 {
            inflightByRuntime.removeValue(forKey: runtimeKey)
        } else {
            inflightByRuntime[runtimeKey] = current - 1
        }
    }

    func inflightCount(for runtimeKey: UInt) -> Int {
        inflightByRuntime[runtimeKey, default: 0]
    }
}

/// Connects media_kit's Apple TextureHW render path to the per-player Anime4K
/// Metal runtime. AKP-12 adds the Dart-facing configuration transport; until a
/// handle is configured this bridge deliberately returns `false` and media_kit
/// publishes the original mpv frame unchanged.
final class Anime4KMediaKitBridge {
    static let shared = Anime4KMediaKitBridge()

    private let lock = NSLock()
    private let device: MTLDevice?
    private var runtimes: [UInt: Anime4KMetalRuntime] = [:]
    private var configurations: [UInt: Anime4KMetalRuntimeConfiguration] = [:]
    private var publicationLedger = Anime4KMetalPublicationLedger(capacity: 3)
    private var redrawObservers: [UInt: (owner: ObjectIdentifier, request: () -> Void)] = [:]

    func registerRedrawObserver(
        handle: OpaquePointer,
        owner: ObjectIdentifier,
        request: @escaping () -> Void
    ) {
        lock.anime4kWithLock {
            redrawObservers[handleKey(handle)] = (owner, request)
        }
    }

    /// The Apple renderer registers this observer for an actual hardware
    /// texture only. It is intentionally independent of whether Anime4K is
    /// Off, ready, or has not yet been configured.
    func hasHardwareSurface(handle: OpaquePointer) -> Bool {
        guard device != nil else { return false }
        let key = handleKey(handle)
        return lock.anime4kWithLock { redrawObservers[key] != nil }
    }

    func unregisterRedrawObserver(handle: OpaquePointer, owner: ObjectIdentifier) {
        let key = handleKey(handle)
        lock.anime4kWithLock {
            if redrawObservers[key]?.owner == owner {
                redrawObservers.removeValue(forKey: key)
            }
        }
    }

    private init() {
        self.device = MTLCreateSystemDefaultDevice()
    }

    func configure(
        handle: OpaquePointer,
        configuration: Anime4KMetalRuntimeConfiguration
    ) throws {
        guard let device = device else {
            throw Anime4KMetalRuntimeError.commandQueueUnavailable
        }
        let key = handleKey(handle)
        let runtime: Anime4KMetalRuntime
        if let current = lock.anime4kWithLock({ runtimes[key] }) {
            runtime = current
        } else {
            // VideoOutput serializes/coalesces until presentation completes.
            // Retaining three independent CNN workspaces cannot improve that
            // path. Leave memory for the decoder, Flutter and other apps.
            let budget = min(ProcessInfo.processInfo.physicalMemory / 8, 768 * 1024 * 1024)
            // CNN lane four is not opacity. Source admission excludes video with alpha.
            runtime = try Anime4KMetalRuntime(device: device, maxInflightFrames: 1,
                                             opaqueOutput: true, liveWorkingSetLimit: budget)
        }
        do {
            try runtime.configure(configuration)
            let request = lock.anime4kWithLock { () -> (() -> Void)? in
                let changed = configurations[key] != configuration
                runtimes[key] = runtime
                configurations[key] = configuration
                return changed ? redrawObservers[key]?.request : nil
            }
            // Never call a render observer while holding the bridge lock.
            request?()
        } catch {
            disable(key: key)
            throw error
        }
    }

    func disable(handle: OpaquePointer) {
        disable(key: handleKey(handle))
    }

    /// Returns the live runtime state rather than a configure-time cached Dart
    /// status. C API polling uses this to detect asynchronous command-buffer or
    /// final-publication failures and restore the mpv fallback immediately.
    func runtimeStatus(handle: OpaquePointer) -> Anime4KMetalRuntimeStatus? {
        let key = handleKey(handle)
        let runtime = lock.anime4kWithLock { runtimes[key] }
        return runtime?.status
    }

    /// The decoded grid and the separately fitted physical display grid.
    func activeConfiguration(
        handle: OpaquePointer
    ) -> Anime4KMetalRuntimeConfiguration? {
        let key = handleKey(handle)
        return lock.anime4kWithLock { configurations[key] }
    }

    func telemetry(handle: OpaquePointer) -> Anime4KMetalRuntimeTelemetry? {
        let key = handleKey(handle)
        let runtime = lock.anime4kWithLock { runtimes[key] }
        return runtime?.telemetry
    }

    /// Returns true only when this bridge owns asynchronous frame publication.
    /// A false result means TextureHW must immediately publish the untouched
    /// mpv buffer itself.
    func process(
        handle: OpaquePointer,
        pixelBuffer: CVPixelBuffer,
        waitForProducer: () -> Void,
        completion: @escaping (CVPixelBuffer) -> Void
    ) -> Bool {
        let key = handleKey(handle)
        let inputWidth = CVPixelBufferGetWidth(pixelBuffer)
        let inputHeight = CVPixelBufferGetHeight(pixelBuffer)
        let prepared = lock.anime4kWithLock { () -> (
            runtime: Anime4KMetalRuntime, configuration: Anime4KMetalRuntimeConfiguration
        )? in
            // Never run the network on a scaled, letterboxed or stale FBO.
            // A stream/ABR change can reach the renderer before Dart admission.
            guard let runtime = runtimes[key], let config = configurations[key],
                  config.sourceWidth == inputWidth, config.sourceHeight == inputHeight
            else { return nil }
            guard publicationLedger.reserve(for: key) else {
                runtime.recordLateOrDroppedFrame()
                return nil
            }
            return (runtime, config)
        }
        guard let prepared else { return false }

        // mpv's GL producer and our Metal queue do not share an ordered queue.
        // The GL barrier runs on VideoOutput's worker, never the UI thread;
        // it is not invoked for Off, rejected geometry or a saturated engine.
        waitForProducer()
        let config = prepared.configuration
        let sameGrid = config.outputWidth == inputWidth && config.outputHeight == inputHeight
        let decisionLock = NSLock()
        var decision: Bool?
        var earlyOutput: CVPixelBuffer?

        let publish: (CVPixelBuffer) -> Void = { [self] output in
            releasePublication(for: key)
            completion(output)
        }
        let submission = prepared.runtime.process(
            pixelBuffer: pixelBuffer,
            destinationPixelBuffer: sameGrid ? pixelBuffer : nil,
            expectedConfiguration: config
        ) { output in
            // A setup failure is allowed to call back synchronously and return
            // .bypassed. In that case the caller retains sole publication rights.
            let accepted = decisionLock.anime4kWithLock { () -> Bool in
                if let decision { return decision }
                earlyOutput = output
                return false
            }
            if accepted { publish(output) }
        }
        let accepted = submission == .submitted
        let early = decisionLock.anime4kWithLock { () -> CVPixelBuffer? in
            decision = accepted
            return earlyOutput
        }
        guard accepted else {
            releasePublication(for: key)
            return false
        }
        if let early { publish(early) }
        return true
    }

    private func releasePublication(for key: UInt) {
        lock.anime4kWithLock { publicationLedger.release(for: key) }
    }

    private func disable(key: UInt) {
        let (runtime, request) = lock.anime4kWithLock {
            () -> (Anime4KMetalRuntime?, (() -> Void)?) in
            configurations.removeValue(forKey: key)
            let runtime = runtimes.removeValue(forKey: key)
            return (runtime, runtime == nil ? nil : redrawObservers[key]?.request)
        }
        runtime?.disable()
        request?()
    }

    private func handleKey(_ handle: OpaquePointer) -> UInt {
        UInt(bitPattern: Int(bitPattern: handle))
    }
}

private extension NSLock {
    func anime4kWithLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
