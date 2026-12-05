// SPDX-License-Identifier: GPL-3.0-only
import Foundation

@main struct CuNNyMetalModelTests {
    static func main() throws {
        let dir = URL(fileURLWithPath:CommandLine.arguments[1])
        let paths = try FileManager.default.contentsOfDirectory(at:dir, includingPropertiesForKeys:nil)
            .filter { $0.pathExtension == "cny" }
        precondition(paths.count == 10)
        for file in paths {
            let data = try Data(contentsOf:file)
            let weights = try CuNNyWeights(data)
            precondition(weights.relu == ["CuNNy-faster-DS.cny", "CuNNy-fast-DS.cny"].contains(file.lastPathComponent))
            precondition(weights.layers.first?.inputs == 1 && weights.layers.last?.outputs == 4)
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
        precondition(!native(1920,1080,1920,1080,"bt.2020","limited",ds,true))
        precondition(!native(1920,1080,1920,1080,"bt.709","unknown",ds,true))
        precondition(!native(1920,1080,1920,1081,"bt.709","limited",ds,true))
        precondition(!native(1920,1080,1280,720,"bt.709","limited",ds,true))
        print("PASS CNY1/CNY2 strict parser (\(paths.count) models), explicit DS-only native size, scale and color eligibility")
    }
}
