// Copyright 2021 Yi Xie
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
//
// The mpv-style Anime4K shader parser & GLSL-to-MSL translation are derived
// from imxieyi/Anime4KMetal's Shared/MPVShader.swift (Apache-2.0), adapted to
// be independent of the demo player and reusable by AnimeWitcher.

import Foundation

enum Anime4KMetalPrecisionPolicy: String, CaseIterable {
    case fp32
    case mixedFP16

    fileprivate var colorScalar: String {
        self == .mixedFP16 ? "half" : "float"
    }

    fileprivate var vec3: String {
        self == .mixedFP16 ? "half3" : "float3"
    }

    fileprivate var vec4: String {
        self == .mixedFP16 ? "half4" : "float4"
    }

    fileprivate var mat3: String {
        self == .mixedFP16 ? "half3x3" : "float3x3"
    }

    fileprivate var mat4: String {
        self == .mixedFP16 ? "half4x4" : "float4x4"
    }
}

struct Anime4KMetalShader {
    var name: String
    var hook: String?
    var binds: [String]
    var save: String?
    var components: Int?
    var width: (String, Float)?
    var height: (String, Float)?
    var when: String?
    var sigma: Double?
    var code: [String]

    init(name: String) {
        self.name = name
        self.binds = []
        self.code = []
    }

    var functionName: String {
        let scalars = name.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) || $0 == "_"
        }
        let value = String(String.UnicodeScalarView(scalars))
        return value.isEmpty ? "Anime4KPass" : value
    }

    // mpv binds exactly the named inputs. BIND HOOKED additionally defines
    // the current stage's GLSL macros, but aliases the *same* texture slot.
    var inputTextureNames: [String] { binds }

    var outputTextureName: String {
        // An omitted SAVE overwrites the active hook, not the most recently
        // allocated texture. Named temporaries do not change the stage image.
        save ?? hook ?? "MAIN"
    }

    /// mpv registers passes in shader-file order, then visits each hook once.
    /// Clamp_Highlights is one file but its MAIN statistics and PREKERNEL
    /// clamp surround MAIN restoration/upscaling passes from *other* files.
    /// This stable partition runs at configuration, never on a frame tick.
    static func executionOrder<Pass>(
        _ registered: [Pass], hook: (Pass) -> String?
    ) throws -> [Pass] {
        var main: [Pass] = []
        var prekernel: [Pass] = []
        main.reserveCapacity(registered.count)
        for pass in registered {
            switch hook(pass) {
            case "MAIN": main.append(pass)
            case "PREKERNEL": prekernel.append(pass)
            case let stage:
                // This post-decode RGB runtime does not implement mpv's
                // arbitrary YUV hooks or its later linear-light output stages.
                throw Anime4KMetalShaderError.parseFailure(
                    "unsupported Metal hook: \(stage ?? "<missing>")"
                )
            }
        }
        main.append(contentsOf: prekernel)
        return main
    }

    /// Keep the historical property as the FP32 reference path. Mixed FP16 is
    /// explicitly selected so it cannot become the playback default before the
    /// real corpus and numerical tolerance gates are green.
    var metalSource: String {
        metalSource(precision: .fp32)
    }

    func metalSource(precision: Anime4KMetalPrecisionPolicy, manualFloatFiltering: Bool = false) -> String {
        // Old Apple GPUs cannot linearly filter an RGBA32Float texture. The
        // validation route emulates the exact normalized clamp-to-edge kernel
        // with float reads; production half sampling remains hardware-native.
        let manual = precision == .fp32 && manualFloatFiltering
        let inputAccess = manual ? "read" : "sample"
        let colorScalar = precision.colorScalar
        var header = """
        #include <metal_stdlib>
        using namespace metal;

        using vec2 = float2;
        using vec3 = \(precision.vec3);
        using vec4 = \(precision.vec4);
        using ivec2 = int2;
        using ivec3 = int3;
        using ivec4 = int4;
        using mat2 = float2x2;
        using mat3 = \(precision.mat3);
        using mat4 = \(precision.mat4);

        """

        if precision == .mixedFP16 {
            // Preserve explicitly-FP32 scalar math while allowing FP16 texture
            // samples to participate without ambiguous Metal overloads.
            header += """
            inline float min(float lhs, half rhs) {
                return metal::min(lhs, float(rhs));
            }

            """
        }

        if manual {
            header += """
            inline float4 awRefSample(texture2d<float, access::read> t, float2 uv) {
                int2 hi = int2(t.get_width(), t.get_height()) - 1;
                float2 pos = uv * float2(hi + 1) - 0.5f;
                int2 i = int2(floor(pos));
                float2 f = pos - floor(pos);
                int2 a = clamp(i, int2(0), hi), b = clamp(i + 1, int2(0), hi);
                return mix(mix(t.read(uint2(a)), t.read(uint2(b.x, a.y)), f.x),
                           mix(t.read(uint2(a.x, b.y)), t.read(uint2(b)), f.x), f.y);
            }

            """
        }

        for bind in binds {
            let sample = manual ? "awRefSample(\(bind), (pos))" : "\(bind).sample(textureSampler, pos)"
            header += """
            #define \(bind)_pos mtlPos
            #define \(bind)_size float2(\(bind).get_width(), \(bind).get_height())
            #define \(bind)_pt (vec2(1, 1) / \(bind)_size)
            #define \(bind)_tex(pos) \(sample)
            #define \(bind)_texOff(off) \(bind)_tex(\(bind)_pos + \(bind)_pt * vec2(off))

            """
        }

        if let hook, binds.contains("HOOKED"), !binds.contains(hook) {
            header += """
            #define \(hook)_pos HOOKED_pos
            #define \(hook)_size HOOKED_size
            #define \(hook)_pt HOOKED_pt
            #define \(hook)_tex(pos) HOOKED_tex(pos)
            #define \(hook)_texOff(off) HOOKED_texOff(off)

            """
        }

        var extraArgs = "float2 mtlPos, sampler textureSampler, "
        var extraCallArgs = "mtlPos, textureSampler, "
        var entryArgs = ""

        for (index, bind) in binds.enumerated() {
            extraArgs += "texture2d<\(colorScalar), access::\(inputAccess)> \(bind), "
            extraCallArgs += "\(bind), "
            entryArgs += "texture2d<\(colorScalar), access::\(inputAccess)> \(bind) [[texture(\(index))]], "
        }

        entryArgs += "texture2d<\(colorScalar), access::write> output [[texture(\(binds.count))]], "
        entryArgs += "uint2 gid [[thread_position_in_grid]], "
        entryArgs += "sampler textureSampler [[sampler(0)]]"

        var knownFunctions: [String] = []
        var currentFunction: String?
        var body = ""

        for originalLine in code {
            if currentFunction == nil {
                let matches = Self.matches(
                    pattern: "(\\w*\\s+)(\\w+)\\((.*)\\)(\\s+\\{)",
                    text: originalLine
                )
                if matches.count == 5 {
                    let returnType = matches[1]
                    let function = matches[2]
                    let args = matches[3]
                    let suffix = matches[4]
                    currentFunction = function
                    knownFunctions.append(function)
                    var injected = extraArgs
                    if args.isEmpty && injected.hasSuffix(", ") {
                        injected.removeLast(2)
                    }
                    body += returnType + function + "(" + injected + args + ")" + suffix + "\n"
                    continue
                }
            } else if originalLine == "}" {
                currentFunction = nil
            }

            var line = originalLine
            for function in knownFunctions {
                line = line.replacingOccurrences(
                    of: function + "(",
                    with: function + "(" + extraCallArgs
                )
                line = line.replacingOccurrences(of: ", )", with: ")")
            }
            body += line + "\n"
        }

        var hookArgs = extraCallArgs
        if hookArgs.hasSuffix(", ") {
            hookArgs.removeLast(2)
        }

        body += """

        kernel void \(functionName)(\(entryArgs)) {
            if (gid.x >= output.get_width() || gid.y >= output.get_height()) {
                return;
            }
            const float2 outputSize = float2(output.get_width(), output.get_height());
            // mpv interpolates normalized coordinates at output pixel centers, not edges.
            const float2 mtlPos = (float2(gid) + 0.5f) / outputSize;
            output.write(hook(\(hookArgs)), gid);
        }
        """

        return header + body
    }

    static func parse(_ glsl: String) throws -> [Anime4KMetalShader] {
        // `String.split(separator: "\n")` does not split CRLF text in Swift
        // because CRLF is treated as one extended grapheme cluster. Anime4K's
        // v4.0.1 release ZIP contains CRLF shaders even though the Git tree is
        // LF, so split using Foundation's newline character set instead.
        let lines = glsl
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

        var shaders: [Anime4KMetalShader] = []
        var current: Anime4KMetalShader?

        func requireCurrent(_ line: String) throws -> Anime4KMetalShader {
            guard let current else {
                throw Anime4KMetalShaderError.parseFailure(
                    "directive/code appears before //!DESC: \(line)"
                )
            }
            return current
        }

        for line in lines {
            if line.isEmpty { continue }

            if line.hasPrefix("//") {
                guard line.hasPrefix("//!") else { continue }

                let info = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                let parts = info.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                guard let directive = parts.first else { continue }

                if directive == "DESC" {
                    guard parts.count >= 2 else {
                        throw Anime4KMetalShaderError.parseFailure(line)
                    }
                    if let current { shaders.append(current) }
                    current = Anime4KMetalShader(name: parts.dropFirst().joined(separator: "-"))
                    continue
                }

                var shader = try requireCurrent(line)
                switch directive {
                case "HOOK":
                    // The pinned corpus attaches each pass to exactly one
                    // stage. Never silently replace an earlier hook when a
                    // different shader requests unsupported multi-stage reuse.
                    guard parts.count == 2, shader.hook == nil else {
                        throw Anime4KMetalShaderError.parseFailure(line)
                    }
                    shader.hook = parts[1]

                case "BIND":
                    guard parts.count == 2 else {
                        throw Anime4KMetalShaderError.parseFailure(line)
                    }
                    shader.binds.append(parts[1])

                case "SAVE":
                    guard parts.count == 2 else {
                        throw Anime4KMetalShaderError.parseFailure(line)
                    }
                    shader.save = parts[1]

                case "COMPONENTS":
                    guard parts.count == 2, let value = Int(parts[1]) else {
                        throw Anime4KMetalShaderError.parseFailure(line)
                    }
                    shader.components = value

                case "WIDTH":
                    shader.width = try parseDimension(parts: parts, line: line)

                case "HEIGHT":
                    shader.height = try parseDimension(parts: parts, line: line)

                case "WHEN":
                    shader.when = info

                default:
                    throw Anime4KMetalShaderError.parseFailure(line)
                }
                current = shader
                continue
            }

            var shader = try requireCurrent(line)

            if line.contains("#define SPATIAL_SIGMA") {
                let matches = matches(
                    pattern: "#define SPATIAL_SIGMA ([-+]?\\d*\\.?\\d+).*",
                    text: line
                )
                if matches.count == 2, let value = Double(matches[1]) {
                    shader.sigma = value
                }
            }

            if line.contains("#define KERNELSIZE int(max(int(SPATIAL_SIGMA), 1) * 2 + 1)"),
               let sigma = shader.sigma {
                shader.code.append(
                    "#define KERNELSIZE \(Int(max(Int(sigma), 1) * 2 + 1))"
                )
                current = shader
                continue
            }

            shader.code.append(line)
            current = shader
        }

        if let current { shaders.append(current) }
        guard !shaders.isEmpty else {
            throw Anime4KMetalShaderError.parseFailure("no //!DESC shader passes found")
        }
        for shader in shaders {
            guard shader.hook != nil else {
                throw Anime4KMetalShaderError.parseFailure(
                    "shader \(shader.name) has no //!HOOK"
                )
            }
            guard shader.code.contains(where: { $0.contains("hook(") }) else {
                throw Anime4KMetalShaderError.parseFailure(
                    "shader \(shader.name) has no hook() function"
                )
            }
        }
        return shaders
    }

    private static func parseDimension(
        parts: [String],
        line: String
    ) throws -> (String, Float) {
        guard parts.count == 2 || parts.count == 4 else {
            throw Anime4KMetalShaderError.parseFailure(line)
        }
        let baseParts = parts[1].split(separator: ".")
        guard let base = baseParts.first, !base.isEmpty else {
            throw Anime4KMetalShaderError.parseFailure(line)
        }
        if parts.count == 2 {
            return (String(base), 1)
        }
        guard let amount = Float(parts[2]), amount != 0 else {
            throw Anime4KMetalShaderError.parseFailure(line)
        }
        switch parts[3] {
        case "*":
            return (String(base), amount)
        case "/":
            return (String(base), 1 / amount)
        default:
            throw Anime4KMetalShaderError.parseFailure(line)
        }
    }

    private static func matches(pattern: String, text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return []
        }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range) else {
            return []
        }
        return (0..<match.numberOfRanges).map { index in
            let matchRange = match.range(at: index)
            guard let range = Range(matchRange, in: text) else { return "" }
            return String(text[range])
        }
    }
}

enum Anime4KMetalShaderError: Error, LocalizedError {
    case parseFailure(String)

    var errorDescription: String? {
        switch self {
        case .parseFailure(let message):
            return "Anime4K Metal shader parse failure: \(message)"
        }
    }
}
