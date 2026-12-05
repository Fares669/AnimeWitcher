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

    /// Other opt-in engines on the same MediaKit hardware texture use the
    /// existing per-player worker/pause check, not a seek or a new observer.
    func requestCurrentFrameRedraw(handle: OpaquePointer) {
        let request = lock.anime4kWithLock { redrawObservers[handleKey(handle)]?.request }
        request?()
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
            runtime = try Anime4KMetalRuntime(device: device, maxInflightFrames: 3)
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

    /// Returns the configuration the native render path is actually using.
    /// Unlike the initial Dart estimate, output dimensions are retargeted to
    /// media_kit's live CVPixelBuffer size before a frame is processed.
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
        completion: @escaping () -> Void
    ) -> Bool {
        let key = handleKey(handle)
        guard let prepared = lock.anime4kWithLock({ () -> (
            runtime: Anime4KMetalRuntime,
            configuration: Anime4KMetalRuntimeConfiguration
        )? in
            guard let runtime = runtimes[key],
                  let configuration = configurations[key] else {
                return nil
            }
            return (runtime, configuration)
        }) else {
            return false
        }

        let frameWidth = CVPixelBufferGetWidth(pixelBuffer)
        let frameHeight = CVPixelBufferGetHeight(pixelBuffer)
        guard frameWidth > 0, frameHeight > 0 else { return false }

        if prepared.configuration.outputWidth != frameWidth ||
            prepared.configuration.outputHeight != frameHeight {
            let retargeted = Anime4KMetalRuntimeConfiguration(
                shaderPaths: prepared.configuration.shaderPaths,
                pipelineHash: prepared.configuration.pipelineHash,
                sourceWidth: prepared.configuration.sourceWidth,
                sourceHeight: prepared.configuration.sourceHeight,
                outputWidth: frameWidth,
                outputHeight: frameHeight,
                precision: prepared.configuration.precision
            )
            do {
                // Resize/reconfigure only when the real media_kit surface
                // changes. Identical frames keep the existing output pool and
                // intermediate texture working set untouched.
                try prepared.runtime.configure(retargeted)
                let stillCurrent = lock.anime4kWithLock { () -> Bool in
                    guard let current = runtimes[key], current === prepared.runtime else {
                        return false
                    }
                    configurations[key] = retargeted
                    return true
                }
                guard stillCurrent else { return false }
            } catch {
                disable(key: key)
                return false
            }
        }

        guard let runtime = lock.anime4kWithLock({ () -> Anime4KMetalRuntime? in
            guard let runtime = runtimes[key], runtime === prepared.runtime else {
                return nil
            }
            guard publicationLedger.reserve(for: key) else {
                runtime.recordLateOrDroppedFrame()
                return nil
            }
            return runtime
        }) else {
            // Saturation is non-blocking:
            // TextureHW immediately publishes the untouched mpv frame.
            return false
        }

        // The runtime final-writes directly into media_kit's owned destination.
        // The reservation remains held until that command buffer completes.
        let publicationCompletion: () -> Void = { [self] in
            releasePublication(for: key)
            completion()
        }

        // Anime4KMetalRuntime may call completion synchronously if setup fails
        // after reserving a slot. Gate the callback until we know whether the
        // submission was actually accepted, avoiding double publication when
        // TextureHW takes its immediate fallback path.
        let decisionLock = NSLock()
    var decisionKnown = false
    var accepted = false
    var completedBeforeDecision = false

    let submission = runtime.process(
        pixelBuffer: pixelBuffer,
        destinationPixelBuffer: pixelBuffer
    ) { _ in
        var shouldPublish = false
        decisionLock.lock()
        if decisionKnown {
            shouldPublish = accepted
        } else {
            completedBeforeDecision = true
        }
        decisionLock.unlock()

        if shouldPublish {
            publicationCompletion()
        }
    }

    decisionLock.lock()
    decisionKnown = true
    accepted = submission == .submitted
    let publishEarlyCompletion = accepted && completedBeforeDecision
    decisionLock.unlock()

    guard accepted else {
        releasePublication(for: key)
        return false
    }

    if publishEarlyCompletion {
        publicationCompletion()
    }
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
