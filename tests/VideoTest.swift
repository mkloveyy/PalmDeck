import Foundation
import Metal
import CoreImage
import VideoToolbox

// 只编码测试生成的像素，不打开屏幕采集或访问真实桌面。
@main
enum VideoTest {
    static func checkOrientation() {
        guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory else { return }
        let queue = device.makeCommandQueue()!
        let context = CIContext(mtlCommandQueue: queue, options: [.cacheIntermediates:false])
        var src: CVPixelBuffer?
        precondition(CVPixelBufferCreate(nil,64,64,kCVPixelFormatType_32BGRA,[kCVPixelBufferIOSurfacePropertiesKey:[:]] as CFDictionary,&src) == noErr)
        let pixels = src!
        CVPixelBufferLockBaseAddress(pixels,[])
        let stride = CVPixelBufferGetBytesPerRow(pixels)
        for r in 0..<64 {
            let p = CVPixelBufferGetBaseAddress(pixels)!.advanced(by:r*stride).assumingMemoryBound(to:UInt32.self)
            for i in 0..<64 { p[i] = r < 32 ? 0xffff0000 : 0xff0000ff }
        }
        CVPixelBufferUnlockBaseAddress(pixels,[])
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:64,height:64,mipmapped:false)
        desc.usage=[.shaderWrite,.shaderRead,.renderTarget]
        desc.storageMode = .shared
        let tex = device.makeTexture(descriptor:desc)!
        let cmd = queue.makeCommandBuffer()!
        let image = ViewerFrame.metalImage(pixels)
        context.render(image, to:tex, commandBuffer:cmd, bounds:image.extent,colorSpace:CGColorSpace(name:CGColorSpace.sRGB)!)
        cmd.commit();cmd.waitUntilCompleted()
        var result = [UInt32](repeating:0,count:4096)
        tex.getBytes(&result,bytesPerRow:256,from:MTLRegionMake2D(0,0,64,64),mipmapLevel:0)
        precondition(result.first == 0xffff0000 && result.last == 0xff0000ff)
        print("PASS Metal 合成色块方向及颜色")
    }

    static func main() throws {
        checkOrientation()
        let preview = VideoProfile(hd:false,h264:false,preview:true)
        precondition(preview.fps == 3 && preview.longest == 960 && preview.bitrate == 800_000)
        var trend = MacAdaptation()
        for i in 0...12 {
            precondition(trend.sample(elapsed:0.028,bytes:2000,queued:0,now:Double(i)/60) == nil)
        }
        for i in 1...4 {
            precondition(trend.sample(elapsed:0.115,bytes:2000,queued:0,now:1+Double(i)/60) == nil)
        }
        precondition(trend.sample(elapsed:0.115,bytes:2000,queued:0,now:1.1)?.mbps == 10)
        for i in 1...100 {
            precondition(trend.sample(elapsed:0.115,bytes:2000,queued:0,now:10+Double(i)/60) == nil)
        }
        var queueControl = MacAdaptation()
        for _ in 0..<5 { _ = queueControl.sample(elapsed:0.04,bytes:2000,queued:110000,now:1) }
        precondition(queueControl.current.mbps == 10)
        print("PASS Mac 延迟持续升高、队列提前降档、空闲后重新学习基线")
        var mac = MacAdaptation()
        for _ in 0..<20 { precondition(mac.sample(elapsed: 0.23, bytes: 250000, queued: 0, now: 0) == nil) }
        for step in 0..<4 {
            for _ in 0..<5 {
                _ = mac.sample(elapsed: step == 0 ? 0.03 : 0.4, bytes: 500, queued: step == 0 ? 300000 : 0, now: Double(step*2))
            }
            precondition(mac.current.mbps == [10,7,4,2][step] && mac.current.width == [2560,2560,2560,1920][step])
        }
        for step in 1...4 {
            for _ in 0..<30 { _ = mac.sample(elapsed: 0.04, bytes: 100, queued: 0, now: Double(6 + step*8)) }
            precondition(mac.current.mbps == [4,7,10,12][step-1])
        }
        print("PASS Mac 单帧发送耗时补偿、积压降档和恢复")
        let highRate = MacStream(12,60,2560)!
        precondition(highRate.legacy == MacStream(10,45,2560)!)
        precondition(VideoProfile(hd:false,h264:true,mac:highRate).fps == 60)
        let upper = MacStream(15,60,3456)!
        precondition(upper.capped(at: .standard) == highRate && upper.legacy == highRate.legacy)
        precondition(MacStream(15,60,3458) == nil && MacStream(15,45,3024) != nil)
        precondition(!MacStream.validSize(3456, 2234, limit: 2560))
        precondition(!MacStream.validSize(3456, 2562, limit: 3456))
        precondition(MacStream.validSize(2234, 3456, limit: 3456))
        precondition(VideoProfile(hd:false,h264:true,mac:upper).bitrate == 13_500_000)
        for cap in [upper, .native, MacStream(6,24,1600)!, MacStream(1,15,1280)!] {
            var control = MacAdaptation(ceiling:cap)
            precondition(control.current == cap)
            for step in 0..<6 {
                for _ in 0..<5 { _ = control.sample(elapsed:0.4,bytes:100,queued:0,now:Double(step*2)) }
                precondition(control.current == control.current.capped(at:cap))
                if cap == upper && step == 0 { precondition(control.current == MacStream(12,45,3456)) }
            }
            precondition(control.current == MacStream(2,15,1920)!.capped(at:cap))
            for step in 1...6 {
                for _ in 0..<30 { _ = control.sample(elapsed:0.04,bytes:100,queued:0,now:Double(12+step*8)) }
                precondition(control.current == control.current.capped(at:cap))
            }
            precondition(control.current == cap)
        }
        print("PASS 原生尺寸、可调上限、低档去重及自动退档恢复")
        var burst = MotionBurst()
        for i in 0..<7 { precondition(!burst.record(Double(i)/60)) }
        precondition(!burst.record(1))
        for i in 1..<7 { precondition(!burst.record(1 + Double(i)/60)) }
        precondition(burst.record(1.12))
        var dynamic = MacAdaptation(ceiling:upper)
        precondition(dynamic.motion(true) == MacStream(15,60,3024))
        precondition(dynamic.motion(true) == nil && dynamic.motion(false) == upper)
        let maxRate = MacStream(30,60,3456)!
        precondition(maxRate.compatible(clarity:true,wide:false,expanded:true) == .clarity)
        precondition(maxRate.compatible(clarity:false,wide:false,expanded:true) == .standard)
        precondition(maxRate.compatible(clarity:false,wide:false,expanded:false) == highRate.legacy)
        var wide = MacAdaptation(ceiling:maxRate)
        for (step,rate) in [25,20,15,12,10].enumerated() {
            for _ in 0..<5 { _ = wide.sample(elapsed:0.35,bytes:800,queued:0,now:Double(2*step)) }
            precondition(wide.current.mbps == rate)
        }
        precondition(wide.motion(true) == nil && wide.motion(false) == nil && wide.current.width == 2560)
        print("PASS 持续滚动、静止恢复、拥塞保护和 30 Mbps 逐级回退")
        var boost = MacAdaptation()
        precondition(boost.current == highRate && mac.current == highRate)
        for t in 1...4 { _ = boost.sample(elapsed:0.30,bytes:12000,queued:360000,now:Double(t)/30) }
        precondition(boost.current == highRate)
        _ = boost.sample(elapsed:0.30,bytes:12000,queued:360000,now:1)
        precondition(boost.current == highRate.legacy)
        for t in 1...40 { _ = boost.sample(elapsed:0.045,bytes:2000,queued:0,now:3 + Double(t)/30) }
        precondition(boost.current == highRate.legacy)
        precondition(boost.sample(elapsed:0.045,bytes:2000,queued:0,now:9) == highRate)
        var window = MacFrameWindow()
        for _ in 0..<4 { window.observe(fps:60,elapsed:0.041,queued:0) }
        precondition(window.limit == 3)
        window.observe(fps:60,elapsed:0.041,queued:10000)
        precondition(window.limit == 2)
        for _ in 0..<4 { window.observe(fps:60,elapsed:0.056,queued:0) }
        precondition(window.limit == 3)
        window.observe(fps:60,elapsed:0.080,queued:0)
        precondition(window.limit == 2)
        for _ in 0..<6 { window.observe(fps:30,elapsed:0.065,queued:0) }
        precondition(window.limit == 2)
        print("PASS 自动 12 Mbps / 60 fps 起步、短暂抖动、持续拥塞退档、冷却恢复和在途帧数")
        for _ in 0..<16 { window.observe(fps:60, elapsed:0.060, queued:0) }
        precondition(window.limit == 4)
        precondition(!window.canSend(outstanding:1,queued:75001,mbps:15))
        precondition(window.canSend(outstanding:0,queued:90000,mbps:15))
        precondition(window.canSend(outstanding:3,queued:75000,mbps:15))
        precondition(!window.canSend(outstanding:4,queued:0,mbps:15))
        window.observe(fps:60,elapsed:0.070,queued:0)
        precondition(window.limit == 3)
        window.observe(fps:60,elapsed:0.080,queued:0)
        precondition(window.limit == 2)
        var compute = MacAdaptation(ceiling: upper)
        func encodeBatch(_ ms: Double, at time: Double) {
            for _ in 0..<24 {
                compute.recordEncode(ms/1000)
                _ = compute.sample(elapsed:0.05,bytes:3000,queued:0,now:time)
            }
        }
        encodeBatch(30,at:0)
        precondition(compute.current == upper)
        encodeBatch(43,at:1)
        precondition(compute.current == MacStream(15,45,3456))
        encodeBatch(55,at:2)
        precondition(compute.current == MacStream(15,45,3456))
        encodeBatch(55,at:5)
        precondition(compute.current == MacStream(15,45,3024))
        encodeBatch(15,at:17)
        precondition(compute.current == MacStream(15,45,3024))
        encodeBatch(15,at:20)
        precondition(compute.current == MacStream(15,45,3456))
        encodeBatch(15,at:35)
        precondition(compute.current == upper)
        print("PASS 双帧并行预算、自动调帧与降分辨率、冷却恢复、大帧限排")
        var network = VideoAdaptation()
        func sample(_ seconds: TimeInterval, _ now: Int) -> Bool {
            network.acknowledge(seconds, now: Double(now))
        }
        precondition(!sample(0.8, 0) && !sample(0.05, 0) && !sample(0.2, 0) && !sample(0.25, 0))
        precondition(!sample(0.25, 0) && !sample(0.25, 0) && network.level == 3)
        precondition(sample(0.25, 0) && network.level == 2)
        let reduced = VideoProfile(hd: false, h264: true, automatic: network)
        precondition(reduced.longest == 2560 && reduced.fps == 20)
        for _ in 0..<60 { precondition(!sample(0.05, 1)) }
        for t in [2, 4] {
            for _ in 0..<4 { precondition(!sample(0.4, t)) }
            precondition(sample(0.4, t))
        }
        let low = VideoProfile(hd: true, h264: true, automatic: network)
        precondition(low.longest == 1600 && low.fps == 9)
        for _ in 0..<60 { precondition(!sample(0.5, 6)) }
        for _ in 0..<60 { precondition(!sample(0.05, 11)) }
        precondition(!sample(0.12, 11))
        for t in [12, 20, 28] {
            for _ in 0..<29 { precondition(!sample(0.05, t)) }
            precondition(sample(0.05, t))
        }
        let high = VideoProfile(hd: true, h264: true, automatic: network)
        precondition(high.longest == 2560 && high.fps == 30 && high.bitrate > low.bitrate)
        precondition(VideoProfile(hd: false, h264: true).longest == 1600)
        precondition(VideoEncoder(width: 123, height: 456, profile: high) == nil)
        precondition(VideoEncoder(width: 320, height: 240, profile: VideoProfile(hd: true, h264: false)) == nil)

        for avc in [false, true] {
            let saver = VideoProfile(hd: true, h264: avc, saver: true)
            precondition(saver.longest >= 1600 && saver.fps <= 12 && saver.bitrate == 1_600_000)
            // 模拟持续到来的 400 KB 大帧。不能每秒发送几十 MB，也不能在停止滚动后丢掉末帧。
            var budget = VideoBudget()
            var now = 0.0
            for _ in 0..<30 {
                now += budget.delay(now: now)
                budget.charge(bytes: 400_000, profile: saver, now: now)
                if now > 0 { precondition(budget.delay(now: now) > 0) }
            }
            precondition(now == (avc ? 55 : 57.5) && budget.delay(now: 59.5) == 0)
            budget.charge(bytes: 400_000, profile: saver, now: 900)
            precondition(budget.delay(now: 900) == (avc ? 0 : 1.5))
        }
        let idr = Data([0,0,0,2,6,42,0,0,0,2,0x65,88])
        let result = VideoEncoder.annexB(idr, header: 4) { Data([$0 == 0 ? 0x67 : 0x68]) }
        precondition(result?.key == true && result?.data == Data([0,0,0,1,0x67,0,0,0,1,0x68,0,0,0,1,6,42,0,0,0,1,0x65,88]))
        let predicted = VideoEncoder.annexB(Data([0,2,0x41,97]), header: 2) { _ in nil }
        precondition(predicted?.key == false && predicted?.data == Data([0,0,0,1,0x41,97]))
        for bad in [Data(), Data([0,0]), Data([0,0,0,0]), Data([0,0,0,2,0x41]), Data([0,0,0,1,6]), idr] {
            precondition(VideoEncoder.annexB(bad, header: 4) { _ in nil } == nil)
        }
        print("自适应降档与恢复、手动档、H.264 Annex-B 和异常输入测试通过")

        let decoder = MacDecoder()
        precondition(decoder.decode(Data([0,0,0,1,1]), width: 30, height: 30) == nil)
        precondition(MacStream(31, 30, 1920) == nil && MacStream(1, 61, 2560) == nil)
        precondition(VideoProfile(hd: false, h264: true, mac: .office).bitrate == 6_300_000)
        let w = 640, h = 360
        guard let encoder = VideoEncoder(width: w, height: h, profile: high)
            ?? VideoEncoder(width: w, height: h, profile: high, lowDelay: false) else {
            print("无可用 H.264 硬件编码器，跳过硬件合成测试")
            return
        }
        var stream = Data()
        for index in 0..<4 {
            var buffer: CVPixelBuffer?
            let props = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
            precondition(CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, props, &buffer) == noErr)
            let pixels = buffer!
            CVPixelBufferLockBaseAddress(pixels, [])
            memset(CVPixelBufferGetBaseAddress(pixels)!, 32 + Int32(index * 5), CVPixelBufferGetDataSize(pixels))
            CVPixelBufferUnlockBaseAddress(pixels, [])
            guard let packet = encoder.encode(pixels) else { fatalError("硬件编码失败") }
            if index == 0 { precondition(packet.key) }
            if packet.key { precondition(packet.data.starts(with: [0,0,0,1]) && packet.data[4] & 31 == 7) }
            let decoded = decoder.decode(packet.data, width: w, height: h)
            precondition(decoded?.width == w && decoded?.height == h)
            stream.append(packet.data)
        }
        // 同时提交两帧后停止输入，验证尾帧无需第三次提交也能完成，且参考链仍可解码。
        let queue = DispatchQueue(label: "test.video")
        let pipe = MacPipeline(queue:queue, profile:VideoProfile(hd:true,h264:true,mac:upper))
        let decoded = MacDecoder()
        let done = DispatchSemaphore(value:0)
        final class Received { var order = [Int]() }
        let received = Received()
        for pair in 0..<5 {
            queue.async {
                for i in (2*pair)...(2*pair+1) {
                    var px: CVPixelBuffer?
                    precondition(CVPixelBufferCreate(nil,w,h,kCVPixelFormatType_32BGRA,
                        [kCVPixelBufferIOSurfacePropertiesKey:[:]] as CFDictionary,&px) == noErr)
                    CVPixelBufferLockBaseAddress(px!,[])
                    memset(CVPixelBufferGetBaseAddress(px!)!,Int32(80+i),CVPixelBufferGetDataSize(px!))
                    CVPixelBufferUnlockBaseAddress(px!,[])
                    pipe.encode(px!) { result in
                        guard case .encoded(let packet) = result else { fatalError("合成帧未输出") }
                        precondition(decoded.decode(packet.data,width:w,height:h) != nil)
                        received.order.append(i)
                        done.signal()
                    }
                }
            }
            for _ in 0..<2 { precondition(done.wait(timeout:.now()+2) == .success) }
        }
        precondition(received.order == Array(0..<10))
        print("PASS Mac 异步双帧按序解码和静止尾帧排空")
        if let path = CommandLine.arguments.dropFirst().first {
            try stream.write(to: URL(fileURLWithPath: path))
        }
        print("VideoToolbox H.264 合成帧编解码通过，硬解 \(decoder.hardware)")
    }
}
