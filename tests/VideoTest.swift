import Foundation
import VideoToolbox

// 只编码测试生成的像素，不打开屏幕采集或访问真实桌面。
@main
enum VideoTest {
    static func main() throws {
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
        for hevc in [false,true] {
            let full = VideoProfile(hd:true,h264:true,mac:maxRate,hevc:hevc)
            let mode = VideoEncoder.Mode.preferred(profile:full,width:3456)
            precondition(mode == .sustained && mode.fallback == .realtime)
            precondition(mode.fallback?.fallback == .baseline && VideoEncoder.Mode.baseline.fallback == nil)
            precondition(VideoEncoder.Mode.preferred(profile:full,width:2560) == .realtime)
            let lower = VideoProfile(hd:true,h264:true,mac:MacStream(12,45,3456)!,hevc:hevc)
            precondition(VideoEncoder.Mode.preferred(profile:lower,width:3456) == .realtime)
        }
        precondition(VideoEncoder.Mode.preferred(profile:VideoProfile(hd:true,h264:true),width:3024) == .realtime)
        print("PASS 持续编码只用于 Mac 高分屏 60 fps，优先回退原编码，再回退 H.264 基线")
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
        precondition(!window.canSend(outstanding:1,queued:37501,mbps:15,bytes:100))
        precondition(window.canSend(outstanding:0,queued:0,mbps:15,bytes:420000))
        precondition(!window.canSend(outstanding:1,queued:100,mbps:15,bytes:420000))
        precondition(window.canSend(outstanding:3,queued:37500,mbps:15,bytes:37500))
        precondition(!window.canSend(outstanding:4,queued:0,mbps:15,bytes:1))
        var pipeline = MacFrameWindow()
        for _ in 0..<7 { pipeline.encoded(seconds:0.031,fps:60) }
        precondition(pipeline.parallelism == 2)
        pipeline.encoded(seconds:0.031,fps:60)
        precondition(pipeline.prepareLimit(queued:0,mbps:15) == 3)
        precondition(pipeline.prepareLimit(queued:37500,mbps:15) == 1)
        precondition(pipeline.prepareLimit(queued:37501,mbps:15) == 0)
        pipeline.observe(fps:60,elapsed:0.04,queued:1024)
        precondition(pipeline.parallelism == 2)
        for _ in 0..<8 { pipeline.encoded(seconds:0.042,fps:60) }
        precondition(pipeline.parallelism == 3)
        pipeline.encoded(seconds:0.051,fps:60)
        precondition(pipeline.parallelism == 2)
        for _ in 0..<10 { pipeline.encoded(seconds:0.060,fps:30) }
        precondition(pipeline.parallelism == 2)
        // 原生屏 60 fps：连续及时确认后才试第三帧。区分预编门槛和真实发送门槛。
        var large = MacFrameWindow(native60:true)
        func steady(_ n: Int, _ seconds: Double) {
            for _ in 0..<n {
                large.observe(fps:60,elapsed:0.038,queued:0,mbps:12)
                large.encoded(seconds:seconds,fps:60)
            }
        }
        steady(14,0.062)
        precondition(large.parallelism == 2)
        steady(1,0.062)
        precondition(large.parallelism == 3)
        steady(16,0.078)
        precondition(large.parallelism == 3 && large.prepareLimit(queued:0,mbps:12) == 3)
        precondition(large.prepareLimit(queued:60001,mbps:12) == 0)
        precondition(large.prepareLimit(queued:60000,mbps:12) == 1)
        precondition(!large.canSend(outstanding:1,queued:30001,mbps:12,bytes:500))
        large.encoded(seconds:0.085,fps:60)
        precondition(large.parallelism == 2)
        steady(8,0.062)
        precondition(large.parallelism == 3)
        large.observe(fps:60,elapsed:0.040,queued:7501,mbps:12)
        precondition(large.parallelism == 2)
        steady(15,0.062)
        precondition(large.parallelism == 3)
        large.observe(fps:60,elapsed:0.090,queued:0,mbps:12)
        precondition(large.parallelism == 2)
        steady(20,0.071)
        precondition(large.parallelism == 2)
        print("PASS 原生屏第三帧门槛、编码过载及拥塞退回、大帧尾部预编")
        var triple = MacAdaptation(ceiling:upper)
        for _ in 0..<24 {
            triple.recordEncode(0.043)
            _ = triple.sample(elapsed:0.04,bytes:3000,queued:0,parallelism:3,now:1)
        }
        precondition(triple.current == upper)
        print("PASS 编码并行度 2→3→2、重负载退回、低帧档、发送队列限排与大帧独立发送")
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

        let native = MacStream(12,60,3456)!
        var locked = MacAdaptation(ceiling:native,nativeFirst:true)
        precondition(locked.motion(true) == nil && locked.current == native)
        for n in 0..<6 {
            for _ in 0..<5 { _ = locked.sample(elapsed:0.35,bytes:800,queued:0,now:Double(n*3)) }
            precondition(locked.current.width == native.width)
        }
        precondition(locked.current == MacStream(2,15,3456))
        var load = MacAdaptation(ceiling:native,nativeFirst:true)
        for n in 0..<4 {
            for _ in 0..<24 { load.recordEncode(0.2) }
            _ = load.sample(elapsed:0.03,bytes:500,queued:0,now:Double(n*4))
        }
        precondition(load.current == MacStream(12,15,3456))
        var paced = MacFrameWindow()
        for _ in 0..<12 { paced.observe(fps:60,elapsed:0.048,queued:7500,mbps:12) }
        precondition(paced.limit == 4 && paced.prepareLimit(queued:7500,mbps:12) == 2)
        paced.observe(fps:60,elapsed:0.048,queued:7501,mbps:12)
        precondition(paced.limit == 2 && paced.prepareLimit(queued:7501,mbps:12) == 1)
        precondition(!VideoProfile(hd:true,h264:true,hevc:true).hevc)
        precondition(!VideoProfile(hd:true,h264:true,mac:native,preview:true,hevc:true).hevc)
        let irap = Data([0,0,0,2,38,1])
        let key = VideoEncoder.annexB(irap,header:4,hevc:true) { Data([UInt8(64+2*$0),1]) }
        precondition(key?.hevc == true && key?.key == true && key?.data.count == 24)
        precondition(VideoEncoder.annexB(irap,header:4,hevc:true) { _ in nil } == nil)
        precondition(VideoEncoder.annexB(Data([0,1,38]),header:2,hevc:true) { _ in nil } == nil)
        print("PASS 保持长边、自动降码率和帧率、5 ms 发送尾片、HEVC 参数集与旧端隔离")
        let decoder = MacDecoder()
        precondition(decoder.decode(Data([0,0,0,1,1]), width: 30, height: 30) == nil)
        precondition(MacStream(31, 30, 1920) == nil && MacStream(1, 61, 2560) == nil)
        precondition(VideoProfile(hd: false, h264: true, mac: .office).bitrate == 6_300_000)
        let w = 640, h = 360
        guard let encoder = VideoEncoder(width: w, height: h, profile: high)
            ?? VideoEncoder(width: w, height: h, profile: high, mode: .baseline) else {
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
        let hevc = VideoProfile(hd:true,h264:true,mac:native,hevc:true)
        if MacDecoder.canDecodeHEVC, let enc = VideoEncoder(width:w,height:h,profile:hevc) {
            var buffer: CVPixelBuffer?
            precondition(CVPixelBufferCreate(nil,w,h,kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                [kCVPixelBufferIOSurfacePropertiesKey:[:]] as CFDictionary,&buffer) == noErr)
            let pixels = buffer!
            for i in 0..<4 {
                CVPixelBufferLockBaseAddress(pixels,[])
                for plane in 0...1 {
                    memset(CVPixelBufferGetBaseAddressOfPlane(pixels,plane)!,plane == 0 ? 64 + Int32(i) : 128,
                           CVPixelBufferGetBytesPerRowOfPlane(pixels,plane) * CVPixelBufferGetHeightOfPlane(pixels,plane))
                }
                CVPixelBufferUnlockBaseAddress(pixels,[])
                guard let packet = enc.encode(pixels), packet.hevc else { fatalError("HEVC 未出帧") }
                if i == 0 {
                    precondition(packet.key && packet.data[4] >> 1 == 32)
                    precondition(decoder.decodePixels(Data(packet.data.dropFirst(6)),width:w,height:h,limit:w,hevc:true) == nil)
                }
                precondition(decoder.decodePixels(packet.data,width:w,height:h,limit:w,hevc:true) != nil && decoder.hardware)
            }
            let fallback = VideoEncoder(width:w,height:h,profile:hevc,mode:.baseline)!.encode(pixels)!
            precondition(!fallback.hevc && fallback.key && decoder.decodePixels(fallback.data,width:w,height:h,limit:w) != nil)
            print("PASS NV12 → HEVC 硬编硬解 → 同尺寸 H.264 恢复")
        }
        // 交替提交两帧、三帧和四帧，验证尾帧无需额外提交也能完成，且参考链仍可解码。
        let queue = DispatchQueue(label: "test.video")
        let pipe = MacPipeline(queue:queue, profile:VideoProfile(hd:true,h264:true,mac:upper))
        let decoded = MacDecoder()
        let done = DispatchSemaphore(value:0)
        final class Received { var order = [Int]() }
        let received = Received()
        var nextFrame = 0
        for count in [2,3,4,3,2] {
            queue.async { [nextFrame] in
                for i in nextFrame..<(nextFrame+count) {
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
            nextFrame += count
            for _ in 0..<count { precondition(done.wait(timeout:.now()+2) == .success) }
        }
        precondition(received.order == Array(0..<nextFrame))
        print("PASS Mac 异步双帧、三帧与四帧按序解码和静止尾帧排空")
        // 实际像素宽度触发持续编码。超过 180 帧后停在单帧，不能依赖下一张画面才输出。
        let full = VideoProfile(hd:true,h264:true,mac:upper)
        let width = 3024
        if VideoEncoder(width:width,height:h,profile:full,mode:.sustained) != nil {
            let widePipe = MacPipeline(queue:queue,profile:full)
            let wideDecoder = MacDecoder()
            var buffer: CVPixelBuffer?
            precondition(CVPixelBufferCreate(nil,width,h,kCVPixelFormatType_32BGRA,
                [kCVPixelBufferIOSurfacePropertiesKey:[:]] as CFDictionary,&buffer) == noErr)
            let pixels = buffer!
            CVPixelBufferLockBaseAddress(pixels,[])
            memset(CVPixelBufferGetBaseAddress(pixels)!,128,CVPixelBufferGetDataSize(pixels))
            CVPixelBufferUnlockBaseAddress(pixels,[])
            for batch in 0...64 {
                let count = batch == 64 ? 1 : 3
                queue.async {
                    for _ in 0..<count {
                        widePipe.encode(pixels) { result in
                            guard case .encoded(let packet) = result else { fatalError("持续编码未输出") }
                            precondition(wideDecoder.decodePixels(packet.data,width:width,height:h,limit:width) != nil)
                            done.signal()
                        }
                    }
                }
                for _ in 0..<count { precondition(done.wait(timeout:.now()+2) == .success) }
            }
            print("PASS Mac 高分屏三帧并行连续解码 193 帧，含单独尾帧")
        }
        if let path = CommandLine.arguments.dropFirst().first {
            try stream.write(to: URL(fileURLWithPath: path))
        }
        print("VideoToolbox H.264 合成帧编解码通过，硬解 \(decoder.hardware)")
    }
}
