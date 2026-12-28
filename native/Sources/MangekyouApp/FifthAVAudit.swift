import Foundation
import AppKit
import MangekyouCore
import MangekyouMedia

struct FifthRouteTiming {
    var measuredMS: Int64 = 0
    var maximumNS: UInt64 = 0
    var counts: [String:Int] = [:]
    var lastReport: Int64 = 0

    mutating func record(kind: String, anchor: UInt64, ticks: Int32) throws {
        let now = DispatchTime.now().uptimeNanoseconds
        guard now >= anchor else { throw ResourceError.rejected("fifth_route_clock_reversed") }
        try record(kind: kind, gap: Double(now - anchor) / 1_000_000, ticks: ticks)
    }
    mutating func record(kind: String, gap: Double, ticks: Int32) throws {
        guard gap.isFinite, gap + 0.001 >= Double(ticks), (1...16).contains(ticks), gap <= 1000 else {
            FifthRoute.record("stall",["kind": kind, "ticks":ticks, "ms": gap])
            throw ResourceError.rejected("fifth_route_frame_time_outside_limit")
        }
        maximumNS = max(maximumNS,UInt64(gap * 1_000_000))
        measuredMS += Int64(ticks)
        counts[kind, default:0] += 1
        guard measuredMS <= 43_200_000 else { throw ResourceError.rejected("fifth_route_time_limit") }
        if measuredMS - lastReport >= 30_000 {
            lastReport = measuredMS
            report()
        }
    }
    func report() {
        FifthRoute.record("clock",["measuredMS": measuredMS, "maxFrameNS":maximumNS, "kinds":counts])
    }
}

/// Native canvas submissions and offscreen probes are accounted separately.
final class FifthCanvasCounter: @unchecked Sendable {
    static let shared = FifthCanvasCounter()
    private let lock = NSLock()
    private var submitted: UInt64 = 0
    private var step = -1
    private var stamp: UInt64 = 0
    func didDraw(_ current: Int, stamp: UInt64) {
        lock.lock()
        submitted += 1
        step = current
        self.stamp = stamp
        lock.unlock()
    }
    func read() -> (count: UInt64, step: Int, stamp: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        return (submitted,step,stamp)
    }
}

/// Spatial measurements stay in memory. Emit only statistics, references
/// and digests. An embedded thumbnail never supplies a player frame.
enum FifthAVAudit {
    static func rgb(_ image: CGImage, width: Int, height: Int) throws -> Data {
        guard (1...1280).contains(width), (1...720).contains(height),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:width*4,
                space:space,bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let pointer = ctx.data else { throw ResourceError.rejected("fifth_measure_surface_unavailable") }
        ctx.interpolationQuality = .high
        ctx.setFillColor(gray:0,alpha:1)
        ctx.fill(CGRect(x:0,y:0,width:width,height:height))
        ctx.draw(image,in:CGRect(x:0,y:0,width:width,height:height))
        let buf = pointer.assumingMemoryBound(to: UInt8.self)
        var bytes = Data(count:width*height*3)
        bytes.withUnsafeMutableBytes { raw in
            let dest = raw.bindMemory(to: UInt8.self)
            for i in 0..<(width*height) {
                dest[3*i] = buf[4*i];dest[3*i+1] = buf[4*i+1];dest[3*i+2] = buf[4*i+2]
            }
        }
        return bytes
    }

    static func compare(_ image: CGImage, to original: CGImage, scene: String, step: Int,
                        evidence: String, referenceSHA: String, independent: Bool) throws {
        let width = original.width, height = original.height
        let left = try rgb(image,width:width,height:height)
        let right = try rgb(original,width:width,height:height)
        let full = metrics(left,right,width:width,height:height)
        let upper = metrics(left,right,width:width,height:height*7/10)
        FifthRoute.record("reference", ["scene":scene,"step":step,"evidence":evidence,
            "sourceSHA":referenceSHA,"sourceRaster":right.sha256Hex,"playerRaster":left.sha256Hex,
            "width":width,"height":height,"full":full,"upper70":upper,"independent":independent])
    }

    // Keep the full-frame score intact. Per-band measurements and isolated
    // layers are diagnostics for distinguishing the scene from menu chrome.
    static func bands(_ image: CGImage, reference: CGImage) throws -> [[Double]] {
        let w = reference.width, h = reference.height
        let a = try rgb(image,width:w,height:h)
        let b = try rgb(reference,width:w,height:h)
        guard h >= 9 else { throw ResourceError.rejected("fifth_reference_dimensions") }
        return (0..<9).map { row in
            let low = row*h/9, high = (row+1)*h/9
            let range = (low*w*3)..<(high*w*3)
            let window = a.subdata(in:range), original = b.subdata(in:range)
            let score = metrics(window,original,width:w,height:high-low)
            return [score["mae"] ?? -1,score["ssim8"] ?? -1,
                    Double(window.reduce(0) { $0 + Int($1) }) / Double(window.count),
                    Double(original.reduce(0) { $0 + Int($1) }) / Double(original.count)]
        }
    }

    static func metrics(_ left: Data,_ right: Data,width: Int,height: Int) -> [String: Double] {
        let count = width * height
        var absError = 0, squared = 0, maxError = 0, within8 = 0
        var similarity = 0.0, blocks = 0
        left.withUnsafeBytes { a in
            right.withUnsafeBytes { b in
                let u = a.bindMemory(to: UInt8.self), v = b.bindMemory(to: UInt8.self)
                for y in stride(from:0,to:height,by:8) {
                    for x in stride(from:0,to:width,by:8) {
                        var s=0.0,t=0.0,ss=0.0,tt=0.0,st=0.0,m=0.0
                        for row in y..<min(y+8,height) {
                            for col in x..<min(x+8,width) {
                                let i = (row*width+col)*3
                                var worst = 0
                                for k in 0..<3 {
                                    let d = abs(Int(u[i+k])-Int(v[i+k]))
                                    absError += d
                                    squared += d*d
                                    worst = max(worst,d)
                                }
                                maxError = max(maxError,worst)
                                if worst <= 8 { within8 += 1 }
                                let p = 0.299*Double(u[i])+0.587*Double(u[i+1])+0.114*Double(u[i+2])
                                let q = 0.299*Double(v[i])+0.587*Double(v[i+1])+0.114*Double(v[i+2])
                                s += p;t += q;ss += p*p;tt += q*q;st += p*q;m += 1
                            }
                        }
                        s /= m;t /= m
                        let luminance = (2*s*t + 6.5025)/(s*s + t*t + 6.5025)
                        let structure = (2*(st/m-s*t) + 58.5225)/(ss/m-s*s+tt/m-t*t+58.5225)
                        similarity += luminance * structure
                        blocks += 1
                    }
                }
            }
        }
        return ["mae":Double(absError)/Double(3*count),"rms":sqrt(Double(squared)/Double(3*count)),
                "max":Double(maxError),"within8":Double(within8)/Double(count),"ssim8":similarity/Double(blocks)]
    }
}
