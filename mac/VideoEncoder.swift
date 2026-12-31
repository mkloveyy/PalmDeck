import Foundation
import VideoToolbox

// 画面 ACK 反映网络传输和排队耗时。降档快、恢复慢，避免网络抖动导致频繁重建解码器。
struct VideoAdaptation {
    private(set) var level: Int
    init(level: Int = 3) { self.level = level }
    private var slow = 0
    private var fast = 0
    private var changedAt: TimeInterval = -.infinity

    mutating func acknowledge(_ elapsed: TimeInterval, ceiling: Int = 3, congested: Bool = false, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard elapsed > 0, elapsed.isFinite, now - changedAt >= 2 else { return false }
        slow = congested || elapsed >= 0.18 ? slow + 1 : 0
        fast = !congested && elapsed <= 0.08 ? fast + 1 : 0
        // 短暂抖动不换档，持续拥塞仍可快速降档。升档至少间隔八秒。
        if slow >= 5 && level > 0 { level -= 1 }
        else if fast >= 30 && level < ceiling && now - changedAt >= 8 { level += 1 }
        else { return false }
        changedAt = now
        slow = 0
        fast = 0
        return true
    }
}

struct MacStream: Equatable {
    let mbps: Int
    let fps: Int
    let width: Int

    init?(_ mbps: Int, _ fps: Int, _ width: Int) {
        guard (1...30).contains(mbps), [15,20,24,30,45,60].contains(fps),
              Self.widths.contains(width) else { return nil }
        self.mbps = mbps
        self.fps = fps
        self.width = width
    }
    static let widths = [1280,1600,1920,2560,3024,3456]
    static let standard = MacStream(12,60,2560)!
    static let clarity = MacStream(15,60,3456)!
    static let native = MacStream(15,30,3456)!
    func capped(at limit: MacStream) -> MacStream {
        MacStream(min(mbps,limit.mbps), min(fps,limit.fps), min(width,limit.width))!
    }
    func compatible(clarity: Bool, wide: Bool, expanded: Bool) -> MacStream {
        if clarity { return wide ? self : capped(at: .clarity) }
        return expanded ? capped(at: .standard) : legacy
    }
    var legacy: MacStream { capped(at: MacStream(10,45,2560)!) }
    static func validSize(_ w: Int, _ h: Int, limit: Int) -> Bool {
        (1...2560).contains(min(w,h)) && max(w,h) <= min(3456,limit)
    }
    static let office = MacStream(7,30,2560)!
    var packet: [UInt8] { [21, UInt8(mbps), UInt8(fps), UInt8(width >> 8), UInt8(width & 255)] }
}

struct VideoProfile: Equatable {
    let hd: Bool
    let h264: Bool
    let longest: CGFloat
    let fps: Int32
    let bitrate: Int
    let jpegQuality: Double
    let macVideo: Bool
    let hevc: Bool

    init(hd: Bool, h264: Bool, automatic: VideoAdaptation? = nil, saver: Bool = false, mac: MacStream? = nil, preview: Bool = false, hevc: Bool = false) {
        macVideo = mac != nil
        self.hevc = hevc && h264 && mac != nil && !preview
        self.hd = hd
        self.h264 = h264
        if preview {
            longest = 960
            fps = 3
            bitrate = 800_000
            jpegQuality = 0.52
            return
        }
        if let mac {
            longest = CGFloat(mac.width)
            fps = Int32(h264 ? mac.fps : min(12, mac.fps))
            // Leave headroom for keyframes and control packets under the paced transport limit.
            bitrate = mac.mbps * 900_000
            jpegQuality = 0.72
            return
        }
        if saver {
            // 先降帧率，给每一帧文字留足像素和码率。
            longest = h264 ? 1920 : 1600
            fps = h264 ? 12 : 6
            bitrate = 1_600_000
            jpegQuality = 0.68
            return
        }
        let level = automatic?.level ?? (hd ? 3 : 1)
        // 自动 H.264 先减帧，保住文字像素。手动流畅和高清仍沿用原分辨率。
        if automatic != nil && h264 {
            longest = [1600, 1920, 2560, 2560][level]
            fps = [9, 15, 20, 30][level]
        } else {
            longest = [1280, 1600, 1920, 2560][level]
            fps = (h264 ? [12, 20, 24, 30] : [12, 20, 16, 15])[level]
        }
        bitrate = [1_200_000, 2_500_000, 4_000_000, 7_000_000][level]
        jpegQuality = [0.50, 0.60, 0.72, 0.83][level]
    }
}

// 只在编码前等待。保留最新待采集画面，已编码的 H.264 预测帧始终按序发送。
// 允许短时突发，空闲不无限积攒额度。完整的一帧可能超过预算。
struct VideoBudget {
    private var deadline: TimeInterval = -.infinity

    mutating func charge(bytes: Int, profile: VideoProfile, now: TimeInterval) {
        // H.264 关键帧远大于后续预测帧，允许用三秒额度分摊，避免首帧后停顿。
        let burst = profile.h264 ? 3.0 : 0.5
        deadline = max(deadline, now - burst) + Double(bytes) * 8 / Double(profile.bitrate)
    }

    func delay(now: TimeInterval) -> TimeInterval { max(0, deadline - now) }
}

// 每条采集流、每次分辨率或质量变更使用独立的预测帧链。仅在采集队列上调用。
final class VideoEncoder {
    private let session: VTCompressionSession
    private let duration: CMTime
    private var first = true
    private let hevc: Bool

    enum Mode {
        case sustained, realtime, baseline

        // 高分辨率持续编码时，实时提示可能让硬编回调在数秒后变慢。
        // 只在 Mac 60 fps 流尝试，仍要求硬件编码、按序输出并由发送端限速。
        static func preferred(profile: VideoProfile, width: Int) -> Mode {
            profile.macVideo && profile.fps == 60 && width > 2560 ? .sustained : .realtime
        }

        var fallback: Mode? {
            switch self {
            case .sustained: return .realtime
            case .realtime: return .baseline
            case .baseline: return nil
            }
        }
    }

    init?(width: Int, height: Int, profile: VideoProfile, mode: Mode = .realtime) {
        guard profile.h264, MacStream.validSize(width, height, limit: Int(profile.longest)),
              width.isMultiple(of: 2), height.isMultiple(of: 2) else { return nil }
        var encoder: VTCompressionSession?
        var spec = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true]
        // 原生高帧率由发送器逐片限速，避免两层短窗口同时丢帧。
        let lowDelay = mode != .baseline
        hevc = profile.hevc && lowDelay
        let constrained = lowDelay && !hevc && !(profile.macVideo && profile.fps >= 45 && width > 2560)
        if constrained { spec[kVTVideoEncoderSpecification_EnableLowLatencyRateControl] = true }
        guard VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height),
                                         codecType: hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264, encoderSpecification: spec as CFDictionary,
                                         imageBufferAttributes: nil, compressedDataAllocator: nil,
                                         outputCallback: nil, refcon: nil, compressionSessionOut: &encoder) == noErr,
              let encoder else { return nil }
        let options: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: mode != .sustained,
            kVTCompressionPropertyKey_ProfileLevel: hevc ? kVTProfileLevel_HEVC_Main_AutoLevel :
                lowDelay ? kVTProfileLevel_H264_High_AutoLevel : kVTProfileLevel_H264_Baseline_AutoLevel,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_ExpectedFrameRate: profile.fps,
            // Mac 可靠有序传输，切源、重配和解码恢复都以新关键帧开始。
            // 高分屏减少周期性大帧占用整个发送窗口的次数。
            kVTCompressionPropertyKey_MaxKeyFrameInterval: profile.fps * (profile.macVideo && width > 2560 ? 60 : 8),
            kVTCompressionPropertyKey_AverageBitRate: profile.bitrate
        ]
        guard VTSessionSetProperties(encoder, propertyDictionary: options as CFDictionary) == noErr else {
            VTCompressionSessionInvalidate(encoder)
            return nil
        }
        // 向编码器请求短时码率限制。部分硬件不支持，外层仍按实际字节数调度。
        if constrained {
            // Mac 会按档位逐片发送。收紧大帧突发预算，手机仍用原参数。
            let window = profile.macVideo ? 0.22 : 0.5
            let bytes = Double(profile.bitrate) / 8 * (profile.macVideo ? window : 1)
            _ = VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_DataRateLimits,
                                     value: [bytes, window] as CFArray)
        }
        guard VTCompressionSessionPrepareToEncodeFrames(encoder) == noErr else {
            VTCompressionSessionInvalidate(encoder)
            return nil
        }
        session = encoder
        duration = CMTime(value: 1, timescale: profile.fps)
    }

    deinit { VTCompressionSessionInvalidate(session) }

    private final class Output { var sample: CMSampleBuffer? }

    func encode(_ pixels: CVPixelBuffer) -> Packet? {
        let output = Output()
        let status = VTCompressionSessionEncodeFrame(session, imageBuffer: pixels,
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), duration: duration,
            frameProperties: nil, infoFlagsOut: nil) { status, flags, sample in
                if status == noErr && !flags.contains(.frameDropped) { output.sample = sample }
            }
        // 串行等这一帧返回，避免编码器囤积过期画面。这里不占用 UI 或网络队列。
        guard status == noErr, VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid) == noErr,
              let sample = output.sample else { return nil }
        return packet(sample)
    }

    struct Packet {
        let data: Data
        let key: Bool
        let hevc: Bool
    }
    enum Result { case encoded(Packet), dropped, failed }

    // Mac 在串行采集队列提交，回调按解码顺序回到同一队列。旧流释放后不再输出。
    func submit(_ pixels: CVPixelBuffer, queue: DispatchQueue, completion: @escaping (Result) -> Void) {
        let status = VTCompressionSessionEncodeFrame(session, imageBuffer: pixels,
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), duration: duration,
            frameProperties: nil, infoFlagsOut: nil) { [weak self] status, flags, sample in
                queue.async {
                    guard let self else { return }
                    if status != noErr { completion(.failed) }
                    else if flags.contains(.frameDropped) { completion(.dropped) }
                    else if let sample, let packet = self.packet(sample) { completion(.encoded(packet)) }
                    else { completion(.failed) }
                }
            }
        if status != noErr { queue.async { completion(.failed) } }
    }

    func flush() {
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
    }

    private func packet(_ sample: CMSampleBuffer) -> Packet? {
        guard let block = sample.dataBuffer, let format = sample.formatDescription,
              (1...6 * 1024 * 1024).contains(CMBlockBufferGetDataLength(block)) else { return nil }
        var avcc = Data(count: CMBlockBufferGetDataLength(block))
        guard avcc.withUnsafeMutableBytes({ bytes in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes.count, destination: bytes.baseAddress!)
        }) == noErr else { return nil }
        var header: Int32 = 0
        var count = 0
        let getSet = hevc ? CMVideoFormatDescriptionGetHEVCParameterSetAtIndex :
                             CMVideoFormatDescriptionGetH264ParameterSetAtIndex
        guard getSet(format, 0, nil, nil, &count, &header) == noErr, count >= (hevc ? 3 : 2),
              let frame = Self.annexB(avcc, header: Int(header), hevc: hevc, parameter: { index in
                  var ptr: UnsafePointer<UInt8>?
                  var size = 0
                  guard getSet(format, index, &ptr, &size, nil, nil) == noErr,
                        let ptr, (1...65535).contains(size) else { return nil }
                  return Data(bytes: ptr, count: size)
              }), !first || frame.key else { return nil }
        first = false
        return frame
    }

    // VideoToolbox 给出 AVCC 长度前缀。每个 IDR 自带 SPS、PPS，可独立重建 Android 解码器。
    static func annexB(_ avcc: Data, header: Int, hevc: Bool = false, parameter: (Int) -> Data?) -> Packet? {
        guard header == 4 || header == 2 || header == 1 else { return nil }
        let start: [UInt8] = [0, 0, 0, 1]
        var result = Data(), key = false, picture = false
        var offset = avcc.startIndex
        while offset < avcc.endIndex {
            guard avcc.endIndex - offset >= header else { return nil }
            let size = avcc[offset..<(offset + header)].reduce(0) { ($0 << 8) | Int($1) }
            offset += header
            guard size > 0, size <= avcc.endIndex - offset else { return nil }
            guard !hevc || size >= 2 else { return nil }
            let type = hevc ? (avcc[offset] >> 1) & 63 : avcc[offset] & 31
            key = key || (hevc ? (16...23).contains(type) : type == 5)
            picture = picture || (hevc ? type <= 31 : type == 1 || type == 5)
            result.append(contentsOf: start)
            result.append(avcc[offset..<(offset + size)])
            offset += size
        }
        if key {
            var prefix = Data()
            let types: [UInt8] = hevc ? [32,33,34] : [7,8]
            for (index, expected) in types.enumerated() {
                guard let bytes = parameter(index), let first = bytes.first, !hevc || bytes.count >= 2,
                      (hevc ? (first >> 1) & 63 : first & 31) == expected else { return nil }
                prefix.append(contentsOf: start)
                prefix.append(bytes)
            }
            prefix.append(result)
            result = prefix
        }
        guard picture, result.count <= 6 * 1024 * 1024 else { return nil }
        return Packet(data: result, key: key, hevc: hevc)
    }
}

// 控制端只在解码后回 ACK。扣除单帧按上限发完所需的时间，另看发送器中仍然积压的字节。
// 忽略单次翻页和轻点，持续更新后才切换滚动档。
struct MotionBurst {
    private var previous = -Double.infinity
    private var count = 0
    mutating func record(_ now: Double) -> Bool {
        count = now - previous < 0.14 ? min(8,count + 1) : 1
        previous = now
        return count == 8
    }
}

struct MacAdaptation {
    private let nativeFirst: Bool
    private let steps: [MacStream]
    private var state: VideoAdaptation
    private let compute: [MacStream]
    private var index = 0
    private var encodeSum = 0.0
    private var count = 0
    private var adjusted = -Double.infinity
    private var moving = false
    private var floorDelay: Double?
    private var lastSample = -Double.infinity
    var current: MacStream { target(index) }
    private func target(_ index: Int) -> MacStream {
        let limit = steps[state.level].capped(at: compute[index])
        guard !nativeFirst, moving, limit.width > 3024, limit.fps >= 45 else { return limit }
        return MacStream(limit.mbps, limit.fps, 3024)!
    }

    mutating func motion(_ active: Bool) -> MacStream? {
        let previous = current
        moving = active
        guard current != previous else { return nil }
        count = 0
        encodeSum = 0
        return current
    }

    // 按实际并行度估算吞吐量。只在持续超出两个帧周期后降档。
    mutating func recordEncode(_ seconds: Double) {
        guard seconds > 0, seconds.isFinite else { return }
        encodeSum += min(seconds, 0.25)
        count += 1
    }

    private mutating func adjustEncoder(now: Double, parallelism: Int) {
        guard count >= 24 else { return }
        let mean = encodeSum / Double(count)
        count = 0
        encodeSum = 0
        guard now - adjusted >= 3 else { return }
        if mean * Double(current.fps) > Double(parallelism) + 0.05,
           let lower = compute.indices.first(where: {
               $0 > index && target($0) != current
           }) {
            index = lower
        } else if index > 0, now - adjusted >= 15, steps[state.level].capped(at: compute[index]) == compute[index],
                  mean * Double(compute[index-1].fps) < 1.55 {
            index -= 1
        } else { return }
        adjusted = now
    }

    init(ceiling: MacStream = .standard, nativeFirst: Bool = false) {
        self.nativeFirst = nativeFirst
        // 高分屏先降低帧率。裁剪到用户上限后合并重复档位，避免无效重配。
        let high = ceiling.width > 2560 ? MacStream(12,45,ceiling.width)! : .standard
        var ladder = [MacStream(2,15,1920)!, MacStream(4,30,2560)!, MacStream(7,45,2560)!,
                      MacStream(10,45,2560)!, high]
        for rate in [15,20,25] where ceiling.mbps > rate {
            ladder.append(MacStream(rate,ceiling.fps,ceiling.width)!)
        }
        ladder.append(ceiling)
        var levels: [MacStream] = []
        for level in ladder {
            let step = MacStream(level.mbps,level.fps,nativeFirst ? ceiling.width : level.width)!.capped(at: ceiling)
            if levels.last != step { levels.append(step) }
        }
        // 编码吃紧时保留码率。先降帧，再逐档缩放，禁止超过用户选的上限。
        var limits = [ceiling]
        for (fps, width) in [(45,3456),(45,3024),(45,2560),(30,2560),(30,1920),(20,1920),(15,1280)] {
            let next = MacStream(ceiling.mbps,fps,nativeFirst ? ceiling.width : width)!.capped(at: ceiling)
            if limits.last != next { limits.append(next) }
        }
        compute = limits
        steps = levels
        state = VideoAdaptation(level: levels.count - 1)
    }

    mutating func sample(elapsed: Double, bytes: Int, queued: Int, parallelism: Int = 2,
                         now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> MacStream? {
        let perSecond = Double(current.mbps * 125000)
        let delay = max(0.001, elapsed - Double(bytes) / perSecond, Double(queued) / perSecond)
        // 学习近期空队列的往返底线。排队超过 65 ms 或确认持续陡增时提前降档。
        // 阅读停顿后重新学习，避免换网时沿用旧线路。单次尖峰不改变档位。
        if now - lastSample > 3 { floorDelay = nil }
        if queued == 0, bytes < current.mbps * 5000 {
            let baseline = (floorDelay ?? delay) + max(0, now - lastSample) * 0.002
            floorDelay = min(delay, baseline)
        }
        lastSample = now
        let congested = Double(queued) / perSecond >= 0.065 ||
            (delay > 0.09 && delay > (floorDelay ?? delay) + 0.065)
        let before = current
        if state.acknowledge(delay, ceiling: steps.count - 1, congested: congested, now: now) {
            encodeSum = 0
            count = 0
        } else { adjustEncoder(now: now, parallelism: parallelism) }
        return before == current ? nil : current
    }
}

// 解码确认包括网络往返和控制端处理。60 fps 下略超 50 ms 仍可从第三帧获益。
// 只在队列清空且确认稳定时扩窗，积压或长延迟立即恢复两帧。
struct MacFrameWindow {
    // 只对高分辨率 60 fps 放宽第三帧门槛。发送窗口仍按实际确认时间单独控制。
    let native60: Bool
    private var timely = 0
    init(native60: Bool = false) { self.native60 = native60 }

    private var pressure = 0
    private(set) var parallelism = 2

    mutating func encoded(seconds: Double, fps: Int) {
        let periods = seconds * Double(fps)
        // 双帧下连续稳定才允许扩容，第三帧本身会增加编码等待，退出阈值留出余量。
        let extended = native60 && fps == 60 && timely == 8
        let slow = extended ? seconds >= (parallelism == 3 ? 0.085 : 0.070) : periods >= 3
        if fps < 45 || periods < 1.35 || slow {
            pressure = 0
            parallelism = 2
        } else if periods >= 1.65 {
            pressure = min(8, pressure + 1)
            if pressure == 8 { parallelism = 3 }
        }
    }

    static func queueThreshold(_ mbps: Int) -> Int { mbps * 2500 }

    func prepareLimit(queued: Int, mbps: Int) -> Int {
        // 高分屏大帧发送的最后 40 ms 可预编一帧，实际入队仍受 20 ms 门槛限制。
        if queued > Self.queueThreshold(mbps) * (native60 ? 2 : 1) { return 0 }
        return queued > mbps * 625 ? 1 : parallelism
    }

    private var healthy = 0
    var limit: Int { healthy >= 12 ? 4 : (healthy >= 4 ? 3 : 2) }

    // 大帧单独发送，避免和前一帧堆叠。队列清空后不能因单帧超预算而饿死。
    func canSend(outstanding: Int, queued: Int, mbps: Int, bytes: Int) -> Bool {
        guard outstanding < limit else { return false }
        return queued == 0 || (queued <= Self.queueThreshold(mbps) && queued + bytes <= mbps * 5000)
    }
    mutating func observe(fps: Int, elapsed: Double, queued: Int, mbps: Int = 0) {
        // 少于 5 ms 的尾片无需同时收紧编码和网络窗口。
        let busy = queued > mbps * 625
        timely = !busy && elapsed < 0.065 ? min(8, timely + 1) : 0
        if elapsed >= 0.080 || busy {
            pressure = 0
            parallelism = 2
        }
        let frames = elapsed * Double(fps)
        guard fps >= 45, !busy, elapsed < 0.080, frames >= 1.7 else {
            healthy = 0
            return
        }
        if fps == 60 && frames > 2.7 && elapsed <= 0.067 { healthy = min(12, healthy + 1) }
        else if frames > 2 { healthy = min(4, healthy + 1) }
        else { healthy = min(4, healthy) }
    }
}

// 仅 Mac 使用。encode / 回调都在 frames 上，Desktop 按当前预算限制在途或待发送帧。
final class MacPipeline {
    private let queue: DispatchQueue
    private let profile: VideoProfile
    private var encoder: VideoEncoder?
    private var outstanding = 0
    private var dropped = 0
    private var broken = false
    private var mode: VideoEncoder.Mode?
    private var flushWork: DispatchWorkItem?

    init(queue: DispatchQueue, profile: VideoProfile) {
        self.queue = queue
        self.profile = profile
    }

    func encode(_ pixels: CVPixelBuffer, done: @escaping (VideoEncoder.Result) -> Void) {
        guard !broken else { done(.dropped); return }
        if encoder == nil {
            let width = CVPixelBufferGetWidth(pixels)
            let selected = mode ?? .preferred(profile: profile, width: width)
            mode = selected
            encoder = VideoEncoder(width: width, height: CVPixelBufferGetHeight(pixels),
                                   profile: profile, mode: selected)
        }
        guard let active = encoder else { retry(pixels, done: done); return }
        outstanding += 1
        active.submit(pixels, queue: queue) { [weak self] result in
            guard let self else { return }
            self.outstanding -= 1
            self.flushWork?.cancel()
            self.flushWork = nil
            if self.outstanding > 0 { self.armFlush() }
            switch self.broken ? .failed : result {
            case .encoded:
                self.dropped = 0
                done(result)
            case .dropped where self.dropped < 5:
                self.dropped += 1
                done(.dropped)
            default:
                // 丢失参考链时，从新的 IDR 开始。重试期间旧会话的回调不能混入。
                self.broken = true
                guard self.outstanding == 0 else { done(.dropped); return }
                self.broken = false
                self.retry(pixels, done: done)
            }
        }
        armFlush()
    }

    private func retry(_ pixels: CVPixelBuffer, done: @escaping (VideoEncoder.Result) -> Void) {
        encoder = nil
        guard let next = mode?.fallback else { done(.failed); return }
        mode = next
        dropped = 0
        encode(pixels, done: done)
    }

    private func armFlush() {
        // 某些硬件会保留尾帧。只有长时间未出帧才要求排空，不对每帧同步等待。
        if flushWork == nil {
            let task = DispatchWorkItem { [weak self] in
                self?.flushWork = nil
                self?.encoder?.flush()
            }
            flushWork = task
            let delay = max(0.05, min(0.10, 3 / Double(profile.fps)))
            queue.asyncAfter(deadline: .now() + delay, execute: task)
        }
    }
}
