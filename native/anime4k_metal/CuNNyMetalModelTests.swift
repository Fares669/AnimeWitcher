// SPDX-License-Identifier: GPL-3.0-only
import Foundation

@main struct CuNNyMetalModelTests {
    static func main() throws {
        let dir = URL(fileURLWithPath:CommandLine.arguments[1])
        let paths = try FileManager.default.contentsOfDirectory(at:dir, includingPropertiesForKeys:nil)
            .filter { $0.pathExtension == "cny" }
        let nvlShapes: [String: [Int]] = [
            "CuNNy2-veryfast-NVL.cny": [1, 8, 8, 4, 4],
            "CuNNy2-faster-NVL.cny": [1, 8, 8, 8, 4],
            "CuNNy2-fast-NVL.cny": [1, 12, 12, 8, 4],
            "CuNNy2-4x12-NVL.cny": [3, 12, 12, 12, 12, 12, 12],
            "CuNNy2-4x16-NVL.cny": [3, 16, 16, 16, 16, 16, 12],
        ]
        let nvlModels = paths.filter { $0.lastPathComponent.hasSuffix("-NVL.cny") }
        precondition(Set(nvlModels.map(\.lastPathComponent)) == Set(nvlShapes.keys))
        precondition(paths.filter { $0.lastPathComponent.hasSuffix("-DS.cny") }.count == 5)
        precondition(paths.filter { $0.lastPathComponent.hasSuffix("-SOFT.cny") }.count == 5)
        precondition(paths.count == 15)
        for file in paths {
            let data = try Data(contentsOf:file)
            let weights = try CuNNyWeights(data)
            let name = file.lastPathComponent
            let shape = nvlShapes[name]
            precondition(weights.relu == ["CuNNy-faster-DS.cny", "CuNNy-fast-DS.cny"].contains(name))
            precondition(weights.isRGB == (shape?.first == 3))
            precondition(weights.layers.first?.inputs == (weights.isRGB ? 3 : 1))
            precondition(weights.layers.last?.outputs == (weights.isRGB ? 12 : 4))
            if let shape {
                precondition([weights.layers[0].inputs] + weights.layers.map(\.outputs) == shape)
                precondition(data.prefix(4) == Data((weights.isRGB ? "CNY3" : "CNY1").utf8))
            }
            if weights.isRGB {
                precondition((try? CuNNyWeights(Data("CNY1".utf8) + data.dropFirst(4))) == nil)
                var bad = data
                bad[4] = 5 // Valid range for legacy luma, not this six-layer graph.
                precondition((try? CuNNyWeights(bad)) == nil)
                bad = data; bad[8] = 1
                precondition((try? CuNNyWeights(bad)) == nil)
                bad = data; bad[12] = 8 // An unrecognized RGB topology.
                precondition((try? CuNNyWeights(bad)) == nil)
                bad = data
                let width = weights.layers[0].outputs
                let nextOutputWord = 16 + 4 * (width + 9 * 3 * width) + 4
                bad[nextOutputWord] = width == 12 ? 16 : 12 // No mixed RGB widths.
                precondition((try? CuNNyWeights(bad)) == nil)
            } else {
                precondition((try? CuNNyWeights(Data("CNY3".utf8) + data.dropFirst(4))) == nil)
            }
            for l in weights.layers {
                precondition(l.bias.count == l.outputs && l.weights.count == l.inputs * l.outputs * 9)
            }
            precondition((try? CuNNyWeights(Data(data.dropLast()))) == nil)
            precondition((try? CuNNyWeights(data + Data([0]))) == nil)
            precondition((try? CuNNyWeights(Data("CNY0".utf8) + data.dropFirst(4))) == nil)
        }
        let eligible: (Int, Int, Int, Int, String, String) -> Bool = { w,h,ow,oh,m,r in
            CuNNyMetalConfiguration(modelPath:"unused", sourceWidth:w,sourceHeight:h,
                                    outputWidth:ow,outputHeight:oh,colorMatrix:m,videoRange:r).eligible
        }
        precondition(eligible(1280,720,1920,1080,"bt.709","limited"))
        precondition(!eligible(1280,720,1920,1200,"bt.709","limited"))
        precondition(!eligible(1280,720,1280,720,"bt.709","limited"))
        precondition(!eligible(10,10,13,13,"bt.601","full"))
        precondition(!eligible(10,10,20,20,"unknown","full"))
        precondition(!eligible(10,10,20,20,"bt.601","unknown"))
        precondition(!eligible(10000000,10,20,20,"bt.601","full"))
        let native: (Int, Int, Int, Int, String, String, String, Bool?) -> Bool = { w,h,ow,oh,m,r,name,allow in
            CuNNyMetalConfiguration(modelPath:name,sourceWidth:w,sourceHeight:h,outputWidth:ow,outputHeight:oh,
                colorMatrix:m,videoRange:r,nativeResolutionDS:allow).eligible
        }
        let ds = "/tmp/CuNNy-faster-DS.cny"
        precondition(native(1920,1080,1920,1080,"bt.709","limited",ds,true))
        precondition(!native(1920,1080,1920,1080,"bt.709","limited",ds,nil))
        precondition(!native(1920,1080,1920,1080,"bt.709","limited",ds,false))
        precondition(!native(1920,1080,1920,1080,"bt.709","limited","CuNNy-faster-SOFT.cny",true))
        for level in -1...5 {
            var c = CuNNyMetalConfiguration(modelPath:"CuNNy2-fast-NVL.cny",sourceWidth:13,sourceHeight:11,
                outputWidth:26,outputHeight:22,colorMatrix:"bt.709",videoRange:"full",hybridRestore:true,adaptiveLines:level)
            precondition(c.eligible == (0...4).contains(level))
            c.hybridRestore = false
            precondition(c.eligible == (level == 0))
        }
        for nvl in nvlShapes.keys {
            precondition(!native(1920,1080,1920,1080,"bt.709","limited",nvl,true))
            precondition(!native(1920,1080,1920,1080,"bt.709","limited",nvl,false))
            precondition(native(1280,720,1920,1080,"bt.709","limited",nvl,false))
        }
        precondition(!native(1920,1080,1920,1080,"bt.2020","limited",ds,true))
        precondition(!native(1920,1080,1920,1080,"bt.709","unknown",ds,true))
        precondition(!native(1920,1080,1920,1081,"bt.709","limited",ds,true))
        precondition(!native(1920,1080,1280,720,"bt.709","limited",ds,true))
        func sharp(_ mode: CuNNyDsSharpness?, _ name: String, _ w: Int, _ h: Int, native: Bool = false) -> CuNNyMetalConfiguration {
            CuNNyMetalConfiguration(modelPath:name,sourceWidth:13,sourceHeight:9,
                outputWidth:w,outputHeight:h,colorMatrix:"bt.709",videoRange:"full",nativeResolutionDS:native,dsSharpness:mode)
        }
        let soft = "CuNNy-fast-SOFT.cny"
        precondition(sharp(nil,soft,26,18).eligible && sharp(nil,soft,26,18).sharpness.parameters == nil)
        precondition(!sharp(.light,soft,26,18).eligible && !sharp(.medium,soft,13,9,native:true).eligible)
        for model in nvlShapes.keys {
            var c = sharp(nil,model,26,18)
            c.hybridRestore = true
            precondition(c.eligible)
            c.nativeResolutionDS = true
            precondition(!c.eligible)
            c.nativeResolutionDS = false; c.dsSharpness = .light
            precondition(!c.eligible)
        }
        for model in [soft, ds] {
            var c = sharp(nil,model,26,18)
            c.hybridRestore = true
            precondition(!c.eligible)
        }
        for mode in CuNNyDsSharpness.allCases where mode != .original {
            precondition(nvlShapes.keys.allSatisfy { !sharp(mode,$0,26,18).eligible })
            precondition(sharp(mode,ds,13,9,native:true).eligible)
            precondition(sharp(mode,ds,17,12).eligible)
            precondition(sharp(mode,ds,26,18).eligible)
            precondition(!sharp(mode,ds,27,19).eligible)
            precondition(!sharp(mode,ds,13,9).eligible)
        }
        precondition(CuNNyDsSharpness.light.parameters == SIMD2<Float>(0.30,0.025))
        precondition(CuNNyDsSharpness.medium.parameters == SIMD2<Float>(0.55,0.04))
        precondition(CuNNyDsSharpness.strong.parameters == SIMD2<Float>(0.85,0.06))
        precondition(CuNNyDsSharpness.veryStrong.parameters == SIMD2<Float>(1.20,0.085))
        print("PASS CNY1/CNY2/CNY3 strict parser (\(paths.count) models), native size, explicit DS-only sharpness, scale and color eligibility")
    }
}
