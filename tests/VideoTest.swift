import Foundation
import VideoToolbox

// 只编码测试生成的像素，不打开屏幕采集或访问真实桌面。
@main
enum VideoTest {
    static func main() throws {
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
        precondition(MacStream(11, 30, 1920) == nil && MacStream(1, 60, 2560) == nil)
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
        if let path = CommandLine.arguments.dropFirst().first {
            try stream.write(to: URL(fileURLWithPath: path))
        }
        print("VideoToolbox H.264 合成帧编解码通过，硬解 \(decoder.hardware)")
    }
}
