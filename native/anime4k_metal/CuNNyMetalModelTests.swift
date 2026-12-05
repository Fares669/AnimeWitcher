// SPDX-License-Identifier: GPL-3.0-only
import Foundation

@main struct CuNNyMetalModelTests {
    static func main() throws {
        let dir = URL(fileURLWithPath:CommandLine.arguments[1])
        let paths = try FileManager.default.contentsOfDirectory(at:dir, includingPropertiesForKeys:nil)
            .filter { $0.pathExtension == "cny" }
        precondition(paths.count == 11)
        let nvl = "CuNNy2-4x16-NVL.cny"
        precondition(paths.contains { $0.lastPathComponent == nvl })
        for file in paths {
            let data = try Data(contentsOf:file)
            let weights = try CuNNyWeights(data)
            precondition(weights.relu == ["CuNNy-faster-DS.cny", "CuNNy-fast-DS.cny"].contains(file.lastPathComponent))
            precondition(weights.isRGB == (file.lastPathComponent == nvl))
            precondition(weights.layers.first?.inputs == (weights.isRGB ? 3 : 1))
            precondition(weights.layers.last?.outputs == (weights.isRGB ? 12 : 4))
            if weights.isRGB {
                precondition(weights.layers.map(\.outputs) == [16, 16, 16, 16, 16, 12])
                precondition((try? CuNNyWeights(Data("CNY1".utf8) + data.dropFirst(4))) == nil)
                var bad = data
                bad[4] = 5 // Valid range for legacy luma, not this six-layer graph.
                precondition((try? CuNNyWeights(bad)) == nil)
                bad = data; bad[8] = 1
                precondition((try? CuNNyWeights(bad)) == nil)
                bad = data; bad[12] = 12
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
        precondition(!native(1920,1080,1920,1080,"bt.709","limited",nvl,true))
        precondition(!native(1920,1080,1920,1080,"bt.709","limited",nvl,false))
        precondition(native(1280,720,1920,1080,"bt.709","limited",nvl,false))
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
        for mode in CuNNyDsSharpness.allCases where mode != .original {
            precondition(!sharp(mode,nvl,26,18).eligible)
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
