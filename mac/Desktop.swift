import AppKit
import ApplicationServices
import CoreImage
import IOKit.pwr_mgt
import ScreenCaptureKit

final class Desktop: NSObject, SCStreamOutput, SCStreamDelegate {
    private let frames = DispatchQueue(label: "PalmDeck.frames", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private lazy var context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private let frameLock = NSLock()
    private var pending: CVPixelBuffer?
    private var pendingTime = 0.0
    private var pendingMotion = false
    var prepareLimit: (() -> Int)?
    var idleViewer: (() -> Bool)?
    private var idleResume: DispatchWorkItem?
    private var lastSubmit = -Double.infinity
    var onCapture: ((Double,Double,Bool) -> Void)?
    private var detailPixels: CVPixelBuffer?
    private var detailWork: DispatchWorkItem?
    private var burst = 0
    private var previousCapture = 0.0
    private var inFlight = 0
    private var unsent: [VideoEncoder.Packet] = []
    private var onVideo: ((Data, Int, Int, Bool, Bool) -> Bool)?
    private var adaptation: VideoAdaptation?
    private var encoderRetry: DispatchWorkItem?
    var preferHEVC = false
    var macStream: MacStream?
    var previewOnly = false
    var onEncoded: ((TimeInterval) -> Void)?
    private var saver = false
    private var budget = VideoBudget()
    private var resumeEncoding: DispatchWorkItem?
    private var jpegDetail: DispatchWorkItem?
    private var active: SCStream?
    private var filter: SCContentFilter?
    private var ready = false
    private var requestedHD = false
    private var qualityReply: ((Bool) -> Void)?
    // 每次更新生成新配置，丢弃仍在编码的上一档画面。
    private final class Encoding {
        let stream: SCStream
        let config: SCStreamConfiguration
        let profile: VideoProfile
        var submitted = 0  // 主线程识别最新提交，早于上一帧回调的丢帧也能补送
        var pipeline: MacPipeline?
        var encoder: VideoEncoder?  // 只在 frames 队列创建和使用
        init(_ stream: SCStream, _ config: SCStreamConfiguration, _ profile: VideoProfile) {
            self.stream = stream
            self.config = config
            self.profile = profile
        }
    }
    private var encoding: Encoding?
    private var lastFrame: SCStreamConfiguration?
    private var generation = 0
    private var onFrame: ((Data) -> Void)?
    private var onError: ((String) -> Void)?

    private var source = VideoSource.main
    private var windowOwners: [CGWindowID: pid_t] = [:]
    private var choosing: ((Bool) -> Void)?
    private var opening = false
    private var sizeWatch: Timer?
    private var capturedSize: CGSize = .zero
    private var capturedMain: CGDirectDisplayID = 0
    private var wakeAssertion: IOPMAssertionID = 0

    // 仅在验证通过且需要画面时调用。熄屏时显示器可能仍在线，但尚不能采集。
    func waitForDisplay(_ choice: VideoSource, retries: Int = 30, completion: @escaping (Bool) -> Void) {
        let session = generation
        func check(_ remaining: Int) {
            guard generation == session else { completion(false); return }
            let id = choice.displayID
            if id != kCGNullDirectDisplay && CGDisplayIsActive(id) != 0 && CGDisplayIsAsleep(id) == 0 {
                completion(true)
                return
            }
            guard remaining > 0 else { completion(false); return }
            if remaining == retries {
                _ = IOPMAssertionDeclareUserActivity("PalmDeck 远程查看屏幕" as CFString,
                                                     kIOPMUserActiveRemote, &wakeAssertion)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { check(remaining - 1) }
        }
        check(retries)
    }

    // 仅在手机主动打开选择器时请求窗口列表。不缓存窗口标题。
    func videoSources(completion: @escaping ([(UInt8, UInt32, String)]) -> Void) {
        waitForDisplay(.main) { [weak self] ready in
            guard let self, ready else { completion([]); return }
            self.listSources(completion: completion)
        }
    }

    private func listSources(completion: @escaping ([(UInt8, UInt32, String)]) -> Void) {
        let session = generation
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: true) { [weak self] content, _ in
            DispatchQueue.main.async {
                guard let self, self.generation == session, let content else { completion([]); return }
                var entries: [(UInt8, UInt32, String)] = []
                for display in content.displays where display.displayID != CGMainDisplayID() {
                    let name = NSScreen.screens.first {
                        ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32) == display.displayID
                    }?.localizedName ?? "显示器"
                    entries.append((1, display.displayID, "\(name) · \(display.width)×\(display.height)"))
                }
                self.windowOwners.removeAll()
                for window in VideoSource.windows(content) {
                    guard let app = window.owningApplication else { continue }
                    let title = (window.title ?? "").components(separatedBy: .newlines).joined(separator: " ")
                    let name = title.isEmpty ? app.applicationName : "\(app.applicationName) · \(title)"
                    self.windowOwners[window.windowID] = app.processID
                    entries.append((2, window.windowID, String(name.prefix(72))))
                }
                completion(entries)
            }
        }
    }

    func chooseSource(kind: UInt8, id: UInt32, completion: @escaping (Bool) -> Void) {
        let choice: VideoSource
        switch kind {
        case 0 where id == 0: choice = .main
        case 1 where id != 0 && (!previewOnly || id != CGMainDisplayID()): choice = .display(id)
        case 2:
            guard let owner = windowOwners[id] else { completion(false); return }
            choice = .window(id, owner)
        default: completion(false); return
        }
        guard onFrame != nil, choosing == nil, !opening else { completion(false); return }
        choosing = completion
        releasePointer()
        resolve(choice)
    }

    func resetSource() {
        source = .main
        windowCursor = nil
        ignoreUntilRelease = false
        windowOwners.removeAll()
    }

    func start(waitForSource: Bool = false, onFrame: @escaping (Data) -> Void, onError: @escaping (String) -> Void) {
        stop()
        self.onFrame = onFrame
        self.onError = onError
        // 恢复窗口或副屏时只安装回调，首条采集流由 chooseSource 创建。
        guard !waitForSource else { return }
        opening = true
        resolve(source)
    }

    private func resolve(_ choice: VideoSource) {
        let session = generation
        waitForDisplay(choice) { [weak self] ready in
            guard let self, self.generation == session else { return }
            guard ready else {
                self.captureFailed("Mac 显示器尚未就绪，请检查是否合盖或已断开显示器")
                return
            }
            self.resolveReadyDisplay(choice)
        }
    }

    // 先给所有正在采集的显示器更新过滤器，成功后才允许遮罩扩到整屏。
    static func prepareCurtain(_ pid: pid_t, desktops: [Desktop], completion: @escaping (Bool) -> Void) {
        VideoSource.curtainPID = pid
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: true) { content, _ in
            DispatchQueue.main.async {
                guard VideoSource.curtainPID == pid, let content,
                      content.windows.filter({ $0.owningApplication?.processID == pid }).count >= NSScreen.screens.count
                else { completion(false); return }
                let group = DispatchGroup()
                var ok = true
                for desktop in desktops {
                    guard !desktop.opening, desktop.choosing == nil else { ok = false; break }
                    guard let stream = desktop.active else { continue }
                    if case .window = desktop.source { continue }
                    guard let filter = desktop.source.filter(in: content) else { ok = false; break }
                    group.enter()
                    stream.updateContentFilter(filter) { error in
                        DispatchQueue.main.async {
                            if error == nil && desktop.active === stream && VideoSource.curtainPID == pid {
                                desktop.filter = filter
                            } else { ok = false }
                            group.leave()
                        }
                    }
                }
                group.notify(queue: .main) { completion(ok && VideoSource.curtainPID == pid) }
            }
        }
    }

    private func resolveReadyDisplay(_ choice: VideoSource) {
        let session = generation
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: true) { [weak self] content, error in
            DispatchQueue.main.async {
                guard let self, self.generation == session else { return }
                guard let content, let filter = choice.filter(in: content), let bounds = choice.bounds else {
                    self.captureFailed(error?.localizedDescription ?? "该显示器或窗口已不可用，请重新选择")
                    return
                }
                self.capture(choice, filter: filter, size: bounds.size)
            }
        }
    }

    private func finishChoice(_ success: Bool) {
        let reply = choosing
        choosing = nil
        opening = false
        reply?(success)
        applyQuality()
        drain()
    }

    private func captureFailed(_ reason: String) {
        if choosing != nil { finishChoice(false) }
        else { fail(reason) }
    }

    private var profile: VideoProfile {
        VideoProfile(hd: requestedHD, h264: onVideo != nil && encoderRetry == nil, automatic: adaptation, saver: saver, mac: macStream, preview: previewOnly, hevc: preferHEVC)
    }

    func configureVideo(h264: Bool, adaptive: Bool, saver: Bool, onVideo: @escaping (Data, Int, Int, Bool, Bool) -> Bool) {
        if !h264, self.onVideo != nil, let current = encoding, current.profile.h264 {
            // 解码器请求回退，立即废弃所有待发和在途预测帧，不能等异步更新采集配置成功。
            replaceEncoding(Encoding(current.stream, current.config, current.profile))
        }
        if !h264 || self.saver != saver || adaptive != (adaptation != nil) {
            encoderRetry?.cancel()
            encoderRetry = nil
        }
        self.saver = saver
        self.onVideo = h264 ? onVideo : nil
        if adaptive != (adaptation != nil) { adaptation = adaptive ? VideoAdaptation() : nil }
        applyQuality()
    }

    func acknowledgeFrame(elapsed: TimeInterval) {
        if adaptation?.acknowledge(elapsed) == true { applyQuality() }
        drain()
    }

    static func configuration(size: CGSize, pixelScale: CGFloat, profile: VideoProfile) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        let scale = min(pixelScale, profile.longest / max(size.width, size.height),
                        2560 / min(size.width, size.height))
        config.width = max(2, Int((size.width * scale / 2).rounded()) * 2)
        config.height = max(2, Int((size.height * scale / 2).rounded()) * 2)
        config.minimumFrameInterval = CMTime(value: 1, timescale: profile.fps)
        config.queueDepth = profile.macVideo && profile.h264 ? 5 : 3
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.ignoreGlobalClipSingleWindow = true
        config.scalesToFit = true
        config.preservesAspectRatio = false
        config.pixelFormat = profile.hevc ? kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange : kCVPixelFormatType_32BGRA
        return config
    }

    // 新流成功后再原子替换上一条流。选择已经关闭的窗口不会中断原会话。
    private func capture(_ choice: VideoSource, filter: SCContentFilter, size: CGSize) {
        let session = generation
        let profile = self.profile
        let mainID = CGMainDisplayID()
        let config = Self.configuration(size: size, pixelScale: CGFloat(filter.pointPixelScale), profile: profile)
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: frames)
            stream.startCapture { [weak self] error in
                DispatchQueue.main.async {
                    guard let self, self.generation == session else {
                        stream.stopCapture(completionHandler: nil)
                        return
                    }
                    if let error { self.captureFailed(error.localizedDescription); return }
                    guard let bounds = choice.bounds, choice != .main || CGMainDisplayID() == mainID else {
                        stream.stopCapture(completionHandler: nil)
                        self.captureFailed("该显示器或窗口已不可用，请重新选择")
                        return
                    }
                    let previous = self.active
                    self.source = choice
                    self.filter = filter
                    self.active = stream
                    self.lastFrame = nil
                    self.capturedSize = size
                    self.capturedMain = mainID
                    self.replaceEncoding(Encoding(stream, config, profile))
                    self.ready = true
                    previous?.stopCapture(completionHandler: nil)
                    if self.choosing != nil {
                        choice.raiseWindow()
                        self.windowCursor = nil
                        if case .window = choice {
                            self.windowCursor = Self.relativeCursor(CGEvent(source: nil)?.location, in: bounds, window: true)
                        }
                    }
                    self.watchSize()
                    self.refreshIfIdle(stream, filter, config)
                    self.finishChoice(true)
                }
            }
        } catch {
            captureFailed(error.localizedDescription)
        }
    }

    private func watchSize() {
        sizeWatch?.invalidate()
        sizeWatch = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self, self.choosing == nil else { return }
            guard let size = self.source.bounds?.size,
                  self.source != .main || self.capturedMain == CGMainDisplayID() else {
                self.fail("窗口已隐藏或显示器发生变化")
                return
            }
            if size != self.capturedSize { self.applyQuality() }
        }
    }

    func setHD(_ enabled: Bool, completion: @escaping (Bool) -> Void) {
        requestedHD = enabled
        qualityReply = completion
        applyQuality()
    }

    // 启动中或上次更新尚未完成时只保留最后一次请求。无需重开流或松开鼠标。
    private func applyQuality() {
        guard ready, choosing == nil, let stream = active, let filter, let size = source.bounds?.size,
              let current = frameLock.withLock({ encoding }) else { return }
        let profile = self.profile
        guard profile != current.profile || size != capturedSize else {
            let reply = qualityReply
            qualityReply = nil
            reply?(profile.hd)
            return
        }
        let config = Self.configuration(size: size, pixelScale: CGFloat(filter.pointPixelScale), profile: profile)
        ready = false
        stream.updateConfiguration(config) { [weak self] error in
            DispatchQueue.main.async {
                guard let self, self.active === stream else { return }
                self.ready = true
                if error == nil {
                    if self.capturedSize != size { self.lastFrame = nil }
                    self.capturedSize = size
                    self.replaceEncoding(Encoding(stream, config, profile))
                    self.refreshIfIdle(stream, filter, config)
                } else {
                    // 更新失败仍使用上一次成功的配置。
                    self.requestedHD = current.profile.hd
                    let reply = self.qualityReply
                    self.qualityReply = nil
                    reply?(current.profile.hd)
                    if current.profile.hevc && !self.profile.hevc && self.profile.h264 {
                        // 即使系统拒绝更换采集格式，也能从现有 NV12 帧重启 H.264。
                        self.replaceEncoding(Encoding(stream, current.config, self.profile))
                        self.lastFrame = nil
                        self.refreshIfIdle(stream, filter, current.config)
                    } else if self.onVideo == nil && current.profile.h264 {
                        self.lastFrame = nil
                        self.refreshIfIdle(stream, filter, current.config)
                    }
                    return
                }
                self.applyQuality()
            }
        }
    }

    // 静止桌面可能只有 idle 帧。切换后若没有收到对应画面，单次补帧。
    private func refreshIfIdle(_ stream: SCStream, _ filter: SCContentFilter, _ config: SCStreamConfiguration) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self, weak stream] in
            guard let self, let stream, self.active === stream, self.lastFrame == nil,
                  self.frameLock.withLock({ self.encoding?.config === config }) else { return }
            self.fail("未收到所选画面的首帧")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.active === stream, self.filter === filter, self.lastFrame !== config,
                  self.frameLock.withLock({ self.encoding?.config === config }) else { return }
            SCScreenshotManager.captureSampleBuffer(contentFilter: filter, configuration: config) { [weak self] sample, _ in
                guard let pixels = sample?.imageBuffer else { return }
                DispatchQueue.main.async {
                    guard let self, self.active === stream, self.lastFrame !== config,
                          self.frameLock.withLock({ self.encoding?.config === config && self.pending == nil }),
                          self.unsent.isEmpty else { return }
                    self.submit(pixels, from: stream)
                }
            }
        }
    }

    func stop() {
        switchApplication(8)
        generation &+= 1
        if wakeAssertion != 0 {
            _ = IOPMAssertionRelease(wakeAssertion)
            wakeAssertion = 0
        }
        sizeWatch?.invalidate()
        sizeWatch = nil
        opening = false
        let cancel = choosing
        choosing = nil
        let previous = active
        active = nil
        filter = nil
        ready = false
        requestedHD = false
        onVideo = nil
        encoderRetry?.cancel()
        encoderRetry = nil
        saver = false
        adaptation = nil
        qualityReply = nil
        lastFrame = nil
        replaceEncoding(nil)
        onFrame = nil
        onError = nil
        previous?.stopCapture(completionHandler: nil)
        releasePointer()
        cancel?(false)
    }

    private func fail(_ reason: String) {
        // 窗口消失时保留本次会话回调，禁止主动切至其他来源，等待手机重新选择。
        let report = onError, deliver = onFrame, hd = requestedHD
        let sendVideo = onVideo, adaptive = adaptation, saving = saver
        stop()
        requestedHD = hd
        onVideo = sendVideo
        adaptation = adaptive
        saver = saving
        onFrame = deliver
        onError = report
        report?(reason)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.active === stream else { return }
            self.fail(error.localizedDescription)
        }
    }

    // JPEG 不能传帧间差异。滚动时先送小图，静止后补一张原分辨率文字。
    func jpeg(_ image: CIImage, profile: VideoProfile) -> (preview: Data, detail: Data?)? {
        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        guard let full = context.jpegRepresentation(of: image, colorSpace: colorSpace,
                                                    options: [quality: profile.jpegQuality]) else { return nil }
        let longest = max(image.extent.width, image.extent.height)
        let scale = (profile.bitrate <= 2_500_000 ? 1152.0 : 1600.0) / longest
        guard full.count > min(100_000, profile.bitrate / 32), scale < 1 else { return (full, nil) }
        let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale), highQualityDownsample: true)
        guard let preview = context.jpegRepresentation(of: small, colorSpace: colorSpace,
                                                        options: [quality: 0.60]), preview.count < full.count
        else { return (full, nil) }
        return (preview, full)
    }

    private func restoreDetail(_ data: Data, current: Encoding) {
        let work = DispatchWorkItem { [weak self, weak current] in
            guard let self, let current, self.encoding === current, self.inFlight == 0, self.choosing == nil,
                  self.frameLock.withLock({ self.pending == nil }) else { return }
            self.jpegDetail = nil
            self.budget.charge(bytes: data.count, profile: current.profile, now: ProcessInfo.processInfo.systemUptime)
            self.onFrame?(data)
        }
        jpegDetail = work
        let delay = max(0.45, budget.delay(now: ProcessInfo.processInfo.systemUptime))
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid,
              let info = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let rawStatus = info.first?[.status] as? Int,
              rawStatus == SCFrameStatus.complete.rawValue || rawStatus == SCFrameStatus.started.rawValue,
              let pixels = sample.imageBuffer else { return }
        let dirty = info.first?[.dirtyRects] as? [CGRect] ?? []
        let area = CGFloat(CVPixelBufferGetWidth(pixels) * CVPixelBufferGetHeight(pixels))
        let changes = dirty.reduce(CGFloat(0)) { $0 + $1.width * $1.height }
        let stamp = sample.presentationTimeStamp.seconds
        let age = CMClockGetTime(CMClockGetHostTimeClock()).seconds - stamp
        submit(pixels, from: stream, captureTime: (0...2).contains(age) ? age : 0, moving: changes > area * 0.18)
    }

    private func replaceEncoding(_ next: Encoding?) {
        jpegDetail?.cancel()
        jpegDetail = nil
        detailWork?.cancel()
        detailWork = nil
        detailPixels = nil
        burst = 0
        previousCapture = 0
        resumeEncoding?.cancel()
        resumeEncoding = nil
        if encoding?.stream !== next?.stream || encoding?.profile.h264 != next?.profile.h264 ||
            encoding?.profile.hevc != next?.profile.hevc {
            budget = VideoBudget()
        }
        frameLock.withLock {
            encoding = next
            pending = nil
        }
        unsent.removeAll()
        inFlight = 0
        idleResume?.cancel()
        idleResume = nil
        lastSubmit = -.infinity
    }

    func resumeInteraction() {
        guard let work = idleResume else { return }
        work.cancel()
        idleResume = nil
        drain()
    }

    // 未编码的画面可被覆盖。已经生成的预测帧必须按序发出，否则后续帧无法解码。
    private func submit(_ pixels: CVPixelBuffer, from stream: SCStream, captureTime: Double = 0, moving: Bool = false) {
        let shouldNotify = frameLock.withLock {
            guard let current = encoding, current.stream === stream,
                  CVPixelBufferGetWidth(pixels) == current.config.width,
                  CVPixelBufferGetHeight(pixels) == current.config.height else { return false }
            let empty = pending == nil
            pending = pixels
            pendingTime = ProcessInfo.processInfo.systemUptime - captureTime
            pendingMotion = moving
            return empty
        }
        if shouldNotify { DispatchQueue.main.async { [weak self] in self?.drain() } }
    }

    private func resume(after delay: TimeInterval, current: Encoding) {
        let resume = DispatchWorkItem { [weak self, weak current] in
            guard let self, let current, self.encoding === current else { return }
            self.resumeEncoding = nil
            self.drain()
        }
        resumeEncoding = resume
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: resume)
    }

    func drain() {
        guard choosing == nil, let current = encoding else { return }
        let config = current.config
        while let packet = unsent.first {
            guard onVideo?(packet.data, config.width, config.height, packet.key, packet.hevc) == true else { return }
            lastFrame = config
            unsent.removeFirst()
        }
        let h264 = current.profile.h264 && onVideo != nil && encoderRetry == nil
        let pipeline = current.profile.macVideo && h264
        // 新流首帧是大关键帧，等其大小已知后再送编，避免首屏后追放过期画面。
        if pipeline && current.profile.longest > 2560 && current.submitted == 1 && inFlight > 0 { return }
        // 拥塞时把待处理位置留给最新采集帧，避免先编码再排队。确认回调会再次 drain。
        guard inFlight < (pipeline ? (prepareLimit?() ?? 2) : 1), resumeEncoding == nil,
              idleResume == nil, frameLock.withLock({ pending != nil }) else { return }
        // 保留末帧和原分辨率。另一端正在操作时，空闲端最多每 100 ms 送编一次。
        let now = ProcessInfo.processInfo.systemUptime
        let wait = lastSubmit + 0.1 - now
        if wait > 0, idleViewer?() == true {
            let work = DispatchWorkItem { [weak self] in
                self?.idleResume = nil
                self?.drain()
            }
            idleResume = work
            DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
            return
        }
        jpegDetail?.cancel()
        jpegDetail = nil
        let delay = budget.delay(now: ProcessInfo.processInfo.systemUptime)
        if delay > 0 {
            resume(after: delay, current: current)
            return
        }
        let (buffer, stamp, moving) = frameLock.withLock {
            defer { pending = nil }
            return (pending, pendingTime, pendingMotion)
        }
        guard let pixels = buffer else { return }
        lastSubmit = now
        if pipeline && stamp > 0 {
            let now = ProcessInfo.processInfo.systemUptime
            onCapture?(now - stamp,now,moving)
            burst = now - previousCapture < 0.10 ? min(8,burst + 1) : 1
            previousCapture = now
            detailWork?.cancel()
            detailPixels = nil
            // 滚动停止后补一次预测帧。新画面、切源或队列未清空时跳过，不强制大关键帧。
            if burst == 8 || (burst >= 3 && current.profile.longest > 2560) {
                detailPixels = pixels
                let work = DispatchWorkItem { [weak self, weak current] in
                    guard let self, let current, self.encoding === current, self.previousCapture == now else { return }
                    defer { self.detailPixels = nil }
                    guard let pixels = self.detailPixels, self.choosing == nil,
                          self.inFlight == 0, self.unsent.isEmpty else { return }
                    let repeatLast = self.frameLock.withLock {
                        guard self.pending == nil else { return false }
                        self.pending = pixels
                        self.pendingTime = 0
                        return true
                    }
                    if repeatLast { self.drain() }
                }
                detailWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + (current.profile.longest > 2560 ? 0.22 : 0.35), execute: work)
            }
        }
        inFlight += 1
        current.submitted &+= 1
        let ticket = current.submitted
        frames.async {
            let start = ProcessInfo.processInfo.systemUptime
            if pipeline {
                if current.pipeline == nil {
                    current.pipeline = MacPipeline(queue: self.frames, profile: current.profile)
                }
                current.pipeline?.encode(pixels) { [weak current] result in
                    guard let current else { return }
                    switch result {
                    case .encoded(let packet):
                        self.finish(packet, nil, current, start)
                    case .dropped:
                        DispatchQueue.main.async {
                            guard self.encoding === current else { return }
                            self.inFlight -= 1
                            // 没有后续画面时保留尾帧，下一个采集周期再试。新像素始终优先。
                            let retry = ticket == current.submitted && self.frameLock.withLock {
                                guard self.pending == nil else { return false }
                                self.pending = pixels
                                self.pendingTime = 0
                                return true
                            }
                            if retry {
                                self.resume(after: 1 / Double(current.profile.fps), current: current)
                            } else { self.drain() }
                        }
                    case .failed:
                        self.finish(nil, self.jpeg(CIImage(cvPixelBuffer: pixels), profile: current.profile), current, start)
                    }
                }
                return
            }
            if h264 && current.encoder == nil {
                current.encoder = VideoEncoder(width: config.width, height: config.height, profile: current.profile)
            }
            var encoded = h264 ? current.encoder?.encode(pixels) : nil
            if h264 && encoded == nil {
                // 瞬时丢帧后重建一次，从 IDR 开始新的预测链。
                current.encoder = nil
                current.encoder = VideoEncoder(width: config.width, height: config.height, profile: current.profile,
                                               lowDelay: false)
                encoded = current.encoder?.encode(pixels)
            }
            let jpeg = encoded == nil ? self.jpeg(CIImage(cvPixelBuffer: pixels), profile: current.profile) : nil
            self.finish(encoded, jpeg, current, start)
        }
    }

    private func finish(_ packet: VideoEncoder.Packet?, _ jpeg: (preview: Data, detail: Data?)?,
                        _ current: Encoding, _ start: TimeInterval) {
        let duration = ProcessInfo.processInfo.systemUptime - start
        DispatchQueue.main.async {
            guard self.encoding === current else { return }
            self.inFlight -= 1
            defer { self.drain() }
            let bytes = packet?.data.count ?? jpeg?.preview.count ?? 0
            if let packet, self.onVideo != nil { self.unsent.append(packet) }
            if bytes > 0 { self.onEncoded?(duration) }
            self.budget.charge(bytes: bytes, profile: current.profile, now: ProcessInfo.processInfo.systemUptime)
            if packet == nil {
                if let jpeg {
                    self.lastFrame = current.config
                    self.onFrame?(jpeg.preview)
                    if let detail = jpeg.detail { self.restoreDetail(detail, current: current) }
                }
                if current.profile.h264 && self.onVideo != nil && self.encoderRetry == nil {
                    let retry = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        self.encoderRetry = nil
                        self.applyQuality()
                    }
                    self.encoderRetry = retry
                    DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: retry)
                    self.applyQuality()
                }
            }
        }
    }

    private var inputBounds: CGRect? {
        guard choosing == nil, let bounds = source.bounds else { return nil }
        if onFrame != nil {
            guard active != nil, lastFrame != nil, bounds.size == capturedSize,
                  source != .main || capturedMain == CGMainDisplayID() else { return nil }
        }
        return bounds
    }

    private var canType: Bool {
        guard let bounds = inputBounds else { return false }
        return source.acceptsKeys(in: bounds)
    }

    private var held = 0
    private var pressedBounds = CGRect.zero
    private var ignoreUntilRelease = false
    private var lastPointer = CGPoint.zero
    // 滚动包只有位移。单窗口下保留手机显示的相对位置，窗口移动后仍指向同一处。
    private var windowCursor: CGPoint?
    private var lastClickPoint = CGPoint.zero
    private var lastClickTime: TimeInterval = 0
    var editorHitPoint: CGPoint? { held == 1 && lastPointer == lastClickPoint ? lastPointer : nil }
    private var lastClickButton = 0
    private var lastClickModifiers: UInt8 = 0
    private var clickCount: Int64 = 0

    static func relativeCursor(_ point: CGPoint?, in bounds: CGRect, window: Bool) -> CGPoint {
        guard let point, !window || bounds.contains(point) else { return CGPoint(x: 0.5, y: 0.5) }
        func unit(_ value: Double) -> Double { min(1, max(0, value)) }
        return CGPoint(x: unit((point.x - bounds.minX) / max(1, bounds.width - 1)),
                       y: unit((point.y - bounds.minY) / max(1, bounds.height - 1)))
    }

    func cursor() -> (Double, Double) {
        if let p = windowCursor { return (p.x, p.y) }
        guard let screen = source.bounds else { return (0.5, 0.5) }
        let p = Self.relativeCursor(CGEvent(source: nil)?.location, in: screen, window: false)
        return (p.x, p.y)
    }

    static func point(x: Double, y: Double, in bounds: CGRect) -> CGPoint? {
        guard x.isFinite, y.isFinite, (0...1).contains(x), (0...1).contains(y),
              bounds.width >= 1, bounds.height >= 1 else { return nil }
        return CGPoint(x: bounds.minX + x * (bounds.width - 1), y: bounds.minY + y * (bounds.height - 1))
    }

    private func releasePointer() {
        if held != 0 { mouseUp(at: lastPointer) }
        lastClickTime = 0
    }

    func pointer(x: Double, y: Double, buttons: Int, modifiers: UInt8) {
        guard (0...2).contains(buttons) else { return }
        if buttons == 0 { ignoreUntilRelease = false }
        guard !ignoreUntilRelease, let screen = inputBounds, let point = Self.point(x: x, y: y, in: screen),
              held == 0 || pressedBounds == screen,
              (buttons == 0 && held == 0) || source.accepts(point, in: screen) else {
            ignoreUntilRelease = buttons != 0
            releasePointer()
            return
        }
        lastPointer = point
        if case .window = source { windowCursor = CGPoint(x: x, y: y) }
        if held != 0 && held != buttons {
            mouseUp(at: point, modifiers: modifiers)
            if buttons == 0 { return }
        }
        if buttons == 0 {
            mouse(.mouseMoved, point)
        } else if held == buttons {
            mouse(held == 1 ? .leftMouseDragged : .rightMouseDragged, point, modifiers)
        } else {
            let now = ProcessInfo.processInfo.systemUptime
            let repeatClick = now - lastClickTime <= NSEvent.doubleClickInterval &&
                lastClickButton == buttons && lastClickModifiers == modifiers && hypot(point.x - lastClickPoint.x, point.y - lastClickPoint.y) <= 5
            clickCount = repeatClick ? min(3, clickCount + 1) : 1
            lastClickButton = buttons
            lastClickModifiers = modifiers
            lastClickTime = now
            lastClickPoint = point
            held = buttons
            pressedBounds = screen
            mouse(held == 1 ? .leftMouseDown : .rightMouseDown, point, modifiers)
        }
    }

    private func mouseUp(at point: CGPoint, modifiers: UInt8 = 0) {
        mouse(held == 1 ? .leftMouseUp : .rightMouseUp, point, modifiers)
        held = 0
    }

    private func mouse(_ type: CGEventType, _ point: CGPoint, _ modifiers: UInt8 = 0) {
        Self.mouseEvent(type, point, right: held == 2, count: held == 0 ? 0 : clickCount, modifiers: modifiers)?.post(tap: .cghidEventTap)
    }

    static func mouseEvent(_ type: CGEventType, _ point: CGPoint, right: Bool, count: Int64, modifiers: UInt8) -> CGEvent? {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point,
                            mouseButton: right ? .right : .left)
        if count != 0 { event?.setIntegerValueField(.mouseEventClickState, value: count) }
        event?.flags = eventFlags(modifiers)
        return event
    }

    func scroll(dx: Int, dy: Int) {
        guard let screen = inputBounds else { return }
        let target: CGPoint?
        if let p = windowCursor {
            target = Self.point(x: p.x, y: p.y, in: screen)
        } else {
            target = CGEvent(source: nil)?.location
        }
        guard let point = target, source.accepts(point, in: screen) else { return }
        Self.scrollEvent(dx: dx, dy: dy, at: point)?.post(tap: .cghidEventTap)
    }

    static func scrollEvent(dx: Int, dy: Int, at point: CGPoint) -> CGEvent? {
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(clamping: dy),
                            wheel2: Int32(clamping: dx), wheel3: 0)
        event?.location = point
        return event
    }

    func text(_ value: String) {
        guard canType else { return }
        // 以 Unicode 标量为边界分批，避免截断 UTF-16 代理对。
        var chunk: [UniChar] = []
        for scalar in value.unicodeScalars {
            if chunk.count + scalar.utf16.count > 16 {
                sendKey(0, text: chunk)
                chunk.removeAll(keepingCapacity: true)
            }
            chunk.append(contentsOf: scalar.utf16)
        }
        if !chunk.isEmpty { sendKey(0, text: chunk) }
    }

    func key(_ code: Int) {
        guard (0...127).contains(code), canType else { return }
        sendKey(CGKeyCode(code), text: [])
    }

    static func shortcutFlags(key: UInt8, flags: UInt8) -> CGEventFlags? {
        // ANSI 字母、数字、空格及既有功能键。修饰键只作用于本次按下和松开。
        guard flags <= 15, (0...9).contains(key) || (11...23).contains(key) ||
              (24...51).contains(key) || (82...92).contains(key) || (96...101).contains(key) ||
              [53,65,67,69,71,75,76,78,81,103,109,111,118,120,122,115,116,117,119,121,123,124,125,126].contains(key)
        else { return nil }
        return eventFlags(flags)
    }

    private static func eventFlags(_ flags: UInt8) -> CGEventFlags {
        var result = CGEventFlags()
        if flags & 1 != 0 { result.insert(.maskCommand) }
        if flags & 2 != 0 { result.insert(.maskAlternate) }
        if flags & 4 != 0 { result.insert(.maskControl) }
        if flags & 8 != 0 { result.insert(.maskShift) }
        return result
    }

    private(set) var switchingApps = false
    private var switchTimeout: DispatchWorkItem?

    // 只允许 ⌘Tab、反向切换、确认和取消，不提供任意修饰键按住指令。
    func switchApplication(_ action: UInt8) {
        if action == 0 || action == 8 {
            guard switchingApps else { return }
            switchTimeout?.cancel()
            switchTimeout = nil
            if action == 8 { sendKey(53, text: [], flags: .maskCommand) }
            command(false)
            switchingApps = false
            return
        }
        guard action == 1 || action == 9, held == 0, canType else { return }
        if case .window = source { return }
        if !switchingApps {
            switchingApps = true
            command(true)
        }
        sendKey(48, text: [], flags: action == 9 ? [.maskCommand,.maskShift] : .maskCommand)
        switchTimeout?.cancel()
        let release = DispatchWorkItem { [weak self] in self?.switchApplication(8) }
        switchTimeout = release
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: release)
    }

    private func command(_ down: Bool) {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: 55, keyDown: down)
        event?.type = .flagsChanged
        event?.flags = down ? .maskCommand : []
        event?.post(tap: .cghidEventTap)
    }

    func shortcut(key: UInt8, flags: UInt8) {
        if key == 48 && (flags == 1 || flags == 9) && macStream != nil {
            switchApplication(flags)
            switchApplication(0)
            return
        }
        guard let modifiers = Self.shortcutFlags(key: key, flags: flags), canType else { return }
        sendKey(CGKeyCode(key), text: [], flags: modifiers)
    }

    private func sendKey(_ code: CGKeyCode, text: [UniChar], flags: CGEventFlags = []) {
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
            event?.flags = flags
            if !text.isEmpty { event?.keyboardSetUnicodeString(stringLength: text.count, unicodeString: text) }
            event?.post(tap: .cghidEventTap)
        }
    }

    func frontWindow() -> CGRect? {
        guard let bounds = inputBounds, let rect = source.frontWindow() else { return nil }
        return Self.visibleArea(rect, in: bounds)
    }

    // AX 和 CGDisplayBounds 均以主屏左上角为原点，使用逻辑点，不乘 Retina 缩放系数。
    static func visibleArea(_ window: CGRect, in screen: CGRect) -> CGRect? {
        guard window.origin.x.isFinite, window.origin.y.isFinite, window.size.width.isFinite,
              window.size.height.isFinite, !window.isEmpty, !screen.isEmpty else { return nil }
        let visible = window.intersection(screen)
        guard !visible.isEmpty else { return nil }
        return CGRect(x: (visible.minX - screen.minX) / screen.width,
                      y: (visible.minY - screen.minY) / screen.height,
                      width: visible.width / screen.width, height: visible.height / screen.height)
    }

    func focusedEditor() -> Bool { editor() != nil }

    func focusPoint() -> CGPoint? {
        guard let field = editor(), let screen = inputBounds else { return nil }
        // 只取选区末端的位置，不请求内容、候选词或选中文字。
        var value: CFTypeRef?, range = CFRange()
        guard AXUIElementCopyAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
              let selected = value, CFGetTypeID(selected) == AXValueGetTypeID(),
              AXValueGetValue(selected as! AXValue, .cfRange, &range),
              range.location >= 0, range.length >= 0, range.location <= Int.max - range.length else { return nil }
        range = CFRange(location: range.location + range.length, length: 0)
        var caret = CGRect.zero
        guard let param = AXValueCreate(.cfRange, &range),
              AXUIElementCopyParameterizedAttributeValue(field, kAXBoundsForRangeParameterizedAttribute as CFString,
                                                         param, &value) == .success,
              let bounds = value, CFGetTypeID(bounds) == AXValueGetTypeID(),
              AXValueGetValue(bounds as! AXValue, .cgRect, &caret), caret.height > 0,
              screen.contains(CGPoint(x: caret.midX, y: caret.midY)) else { return nil }
        return CGPoint(x: (caret.midX - screen.minX) / screen.width, y: (caret.midY - screen.minY) / screen.height)
    }

    func editor() -> AXUIElement? {
        guard canType else { return nil }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.06)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let field = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(field, 0.06)
        func attribute(_ name: String) -> String? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(field, name as CFString, &value) == .success else { return nil }
            return value as? String
        }
        guard let role = attribute(kAXRoleAttribute),
              [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role),
              attribute(kAXSubroleAttribute) != kAXSecureTextFieldSubrole else { return nil }
        let editable = [kAXValueAttribute, kAXSelectedTextAttribute].contains { name in
            var writable: DarwinBoolean = false
            return AXUIElementIsAttributeSettable(field, name as CFString, &writable) == .success &&
                writable.boolValue
        }
        return editable ? field : nil
    }
}
