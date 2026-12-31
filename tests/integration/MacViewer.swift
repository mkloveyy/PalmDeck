import Foundation
import CryptoKit
import AppKit
import SwiftUI
import Network
import VideoToolbox

@main enum MacViewerTest {
    static func main() {
        _ = NSApplication.shared
        let suite = "dev.palmdeck.loopback." + UUID().uuidString
        let d = UserDefaults(suiteName: suite)!
        defer { d.removePersistentDomain(forName: suite) }
        var meter = StreamMeter(start: 10, encoded: 80, sent: 78, confirmed: 76, bytes: 1_000_000,
                                encodingTime: 0.8, confirmationTime: 3.8, peakQueue: 9000, dimensions: "3456×2234")
        let first = meter.take(device: "Mac", codec: "H.264", outstanding: 2, limit: 3, queued: 2000, now: 12)
        precondition(first.encodedFPS == 40 && first.sentFPS == 39 && first.confirmedFPS == 38)
        precondition(first.mbps == 4 && first.encodeMS == 10 && first.ackMS == 50 && first.peakQueue == 9000)
        let idle = meter.take(device: "Mac", codec: "H.264", outstanding: 0, limit: 3, queued: 0, now: 13)
        precondition(idle.encodeMS == nil && idle.ackMS == nil && idle.sentFPS == 0 && idle.mbps == 0)
        precondition(idle.peakQueue == 2000 && idle.dimensions == first.dimensions)
        var recovery = DecodeRecovery()
        precondition(recovery.failed(at:0) && !recovery.failed(at:1))
        precondition(recovery.tick(at:1) == nil && recovery.tick(at:2) == true)
        precondition(recovery.tick(at:6) == nil && recovery.tick(at:7) == false)
        precondition(recovery.tick(at:10) == nil && recovery.tick(at:11) == true)
        recovery.decoded(at:12)
        recovery.decoded(at:22)
        precondition(recovery.failed(at:23) && recovery.tick(at:25) == true)
        var retries = 0
        for second in 26...86425 {
            if recovery.tick(at:Double(second)) == true { retries += 1 }
        }
        precondition((1300...1400).contains(retries))
        print("PASS 模拟 24 小时持续解码失败，退避封顶后仍可重试",retries)
        let phoneKey = P256.Signing.PrivateKey()
        let phone = phoneKey.publicKey.derRepresentation
        d.set(phone,forKey: "trustedXiaomiPublicKey")
        d.set(["device":phone,"sound":true,"wake":true],forKey: "phonePreferences")
        let port = UInt16(CommandLine.arguments[1])!
        let host = Server(local:"127.0.0.1", peer:"127.0.0.2", port:port, defaults:d)
        host.macPeer = "127.0.0.1"
        let clientKey = P256.Signing.PrivateKey()
        let link = ViewerLink(defaults:d,key: { _,_ in clientKey })
        let a = NSPasteboard.withUniqueName(), b = NSPasteboard.withUniqueName()
        defer { a.releaseGlobally(); b.releaseGlobally() }
        host.macExchange.board = { a }
        link.exchange.board = { b }
        var code = ""
        host.status = { _,pin,_ in if let pin { code = pin } }
        func wait(_ label: String, _ condition: () -> Bool) {
            let end = Date().addingTimeInterval(7)
            while !condition() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            precondition(condition(), "\(label) \(link.message) \(link.displayMode) auto=\(link.automatic) \(String(describing:link.applied))")
        }
        func connect(_ pin: String) {
            link.connect(host:"127.0.0.1",local:"127.0.0.1",code:pin,remember:true,port:port)
        }
        var hevcPacket: Data?
        let profile = VideoProfile(hd:false,h264:true,mac:.office)
        if let encoder = VideoEncoder(width:640,height:360,profile:profile) ??
            VideoEncoder(width:640,height:360,profile:profile,lowDelay:false) {
            var buffer: CVPixelBuffer?
            let props = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
            precondition(CVPixelBufferCreate(nil,640,360,kCVPixelFormatType_32BGRA,props,&buffer) == noErr)
            let pixels = buffer!
            CVPixelBufferLockBaseAddress(pixels, [])
            memset(CVPixelBufferGetBaseAddress(pixels)!, 100, CVPixelBufferGetDataSize(pixels))
            CVPixelBufferUnlockBaseAddress(pixels, [])
            Desktop.testAVC = encoder.encode(pixels)!.data
            if MacDecoder.canDecodeHEVC {
                let hevc = VideoProfile(hd:true,h264:true,mac:.office,hevc:true)
                hevcPacket = VideoEncoder(width:640,height:360,profile:hevc)?.encode(pixels)?.data
            }
        }
        host.start()
        wait("启动") { code.count == 8 }
        connect(code == "00000000" ? "11111111" : "00000000")
        wait("错码") { !link.busy }
        precondition(!host.macTrusted && host.trusted)
        connect(code)
        wait("注册并收到首帧") { link.paired && link.live && link.lastImage != nil }
        precondition(!link.supportsPreview)
        precondition(!host.curtainAvailable, "一次性配对码不能启用本机黑屏")
        precondition(link.remoteInput, "首次连接默认使用远程输入法")
        let highRate = MacStream(12,60,2560)!
        precondition(link.modern && link.automatic && link.applied == .clarity && link.permissions == 0)
        precondition(link.supportsClarity && link.ceiling == .clarity)
        precondition(link.wideRate)
        let maxStream = MacStream(30,60,3456)!
        link.setCeiling(maxStream)
        wait("30 Mbps 自动档") { link.applied == maxStream }
        let desktop = host.desktops[1]
        for index in 0..<8 { desktop.onCapture?(0.004, 100 + Double(index)/50, true) }
        wait("连续变化降低长边") { link.applied == MacStream(30,60,3024) }
        wait("静止恢复原生") { link.applied == maxStream }
        link.matchDisplay(2100)
        wait("按窗口匹配上限") { link.applied == MacStream(30,60,2560) }
        precondition(link.videoOptions && !link.preferHEVC && !link.nativeFirst)
        link.setVideoOptions(hevc:false,native:true)
        wait("保持长边覆盖智能缩放") { link.applied == maxStream }
        link.setVideoOptions(hevc:false,native:false)
        wait("恢复智能缩放") { link.applied == MacStream(30,60,2560) }
        link.displayMode = .pixel
        wait("恢复原始像素") { link.applied == maxStream }
        let bounds = CGRect(x:0,y:0,width:1000,height:800)
        let size = CGSize(width:3456,height:2234)
        let rect = RemoteCanvas.pixelRect(size,in:bounds,scale:2,pan:.zero)
        precondition(rect.width == 1728 && rect.height == 1117 && rect.midX == 500)
        let edge = RemoteCanvas.pixelRect(size,in:bounds,scale:2,pan:CGPoint(x:2000,y:-2000))
        precondition(edge.minX == 0 && edge.maxY == 800)
        print("PASS 高带宽、窗口匹配及 1:1 平移边界")
        for fps in [30,45,60] {
            let cap = MacStream(15,fps,3456)!
            link.setCeiling(cap)
            wait("热调自动上限") { link.automatic && link.applied == cap }
            link.setQuality(MacStream(14,fps,3024)!)
            wait("热调固定档") { !link.automatic && link.applied == MacStream(14,fps,3024) }
            link.changeMode(automatic:true)
            wait("恢复自动上限") { link.applied == cap && link.ready && link.paired }
        }
        link.changeMode(automatic:false)
        wait("恢复固定档") { link.applied == MacStream(14,60,3024) }
        link.changeMode(automatic:true)
        link.setCeiling(.native)
        link.setCeiling(highRate)
        wait("快速切换后应用最后的上限") { link.applied == highRate && link.ready }
        print("PASS 同一 Mac 会话 3456 自动及 3024 固定热切换、30/45/60 帧与各自上限恢复")
        link.setQuality(highRate)
        precondition(link.quality == link.applied)
        link.setQuality(highRate.legacy)
        wait("固定 45 帧") { link.applied == highRate.legacy }
        link.changeMode(automatic: true)
        wait("切回自动 60 帧") { link.applied == highRate }
        link.changeMode(automatic: false)
        wait("保留手动参数") { link.applied == highRate.legacy }
        host.macAccess = 15
        link.setQuality(.office)
        wait("手动档") { link.applied == .office }
        link.chooseClipboard(true)
        precondition(link.permissions == 0 && !link.exchange.syncing && !link.syncClipboard)
        link.setQuality(nil)
        wait("回到自动") { link.applied == highRate }
        precondition(host.macTrusted && host.macConnected && host.preferenceDevice == phone)
        // macOS 默认只配置一个回环地址，用第二个回环监听器模拟来自手机 IP 的连接。
        let params = NWParameters(tls:nil,tcp:NWProtocolTCP.Options())
        params.requiredLocalEndpoint = .hostPort(host:.ipv4(.loopback), port:NWEndpoint.Port(rawValue: UInt16(CommandLine.arguments[2])!)!)
        let adapter = try! NWListener(using:params)
        var ready = false
        adapter.stateUpdateHandler = { if case .ready = $0 { ready = true } }
        adapter.newConnectionHandler = { host.accept($0, from: IPv4Address("127.0.0.2")!) }
        adapter.start(queue:.main)
        wait("手机模拟入口") { ready && adapter.port != .any }
        func phoneConnect() -> NWConnection {
            let local = NWParameters(tls:nil,tcp:NWProtocolTCP.Options())
            local.requiredLocalEndpoint = .hostPort(host:.ipv4(.loopback),port:.any)
            let c = NWConnection(host:.ipv4(.loopback),port:adapter.port!,using:local)
            c.start(queue:.main)
            c.send(content:Data("PDR100000000".utf8),completion:.idempotent)
            var displayed = false
            c.receive(minimumIncompleteLength:33,maximumLength:33) { data,_,_,_ in
                guard let data, data.first == 2 else { return }
                let signature = try! phoneKey.signature(for:data.dropFirst()).derRepresentation
                c.send(content:Data([0,UInt8(signature.count)]) + signature,completion:.idempotent)
                c.receive(minimumIncompleteLength:12,maximumLength:12) { bytes,_,_,_ in
                    guard let bytes, bytes.count == 12 else { return }
                    displayed = bytes.first == 1 && bytes.suffix(2) == Data([0xff,0xd8])
                }
            }
            wait("原手机免码登录并收到 JPEG") { host.phoneConnected && displayed }
            return c
        }
        let mobile = phoneConnect()
        let metrics = host.takeStreamStats()
        precondition(metrics.map(\.device) == ["Mac","手机"])
        if Desktop.testAVC != nil {
            let mac = metrics[0]
            precondition(mac.dimensions == "640×360" && mac.codec == "H.264" && mac.encodeMS == 12)
            precondition(mac.confirmedFPS > 0 && mac.sentFPS > 0 && mac.ackMS != nil && mac.queued != nil)
        }
        precondition(metrics[1].queued == nil && metrics[1].dimensions == "480×360")
        print("PASS 实时统计按时间计算、空闲清零、H.264/JPEG 尺寸和双端隔离")
        precondition(host.macConnected && link.live)
        let phoneDesktop = host.desktops[0]
        precondition(desktop.idleViewer?() == false && phoneDesktop.idleViewer?() == false)
        mobile.send(content:Data([1,0,0,0,0,1]),completion:.idempotent)
        wait("手机按住鼠标") { events.contains("pointer 0 0 1") }
        link.send([4,36])
        link.send(MacStream(4,20,2560)!.packet)
        wait("Mac 继续切档") { link.applied?.mbps == 4 }
        precondition(!events.contains("key 36"))
        precondition(desktop.idleViewer?() == true && phoneDesktop.idleViewer?() == false)
        mobile.send(content:Data([1,0,0,0,0,0]),completion:.idempotent)
        wait("手机放开鼠标") { events.contains("pointer 0 0 0") }
        link.send([2,0,0,0,7])
        wait("Mac 操作立即恢复") { desktop.idleViewer?() == false }
        precondition(phoneDesktop.idleViewer?() == false)
        print("PASS 手机操作时仅闲置 Mac 降帧，拖动互斥，Mac 恢复输入后双端恢复")
        // 让 SwiftUI 同步工具栏设置。窗口保持离屏，不接管测试机的系统快捷键。
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:600,height:500),
                              styleMask:.borderless,backing:.buffered,defer:false)
        let view = NSHostingView(rootView:CanvasView(link:link))
        window.contentView = view
        defer { window.contentView = nil }
        view.layoutSubtreeIfNeeded()
        func findCanvas(_ view: NSView) -> RemoteCanvas? {
            if let canvas = view as? RemoteCanvas { return canvas }
            for child in view.subviews {
                if let canvas = findCanvas(child) { return canvas }
            }
            return nil
        }
        let canvas = findCanvas(view)!
        precondition(!window.isKeyWindow && canvas.switchEnabled)
        func keyEvent(_ code: UInt16, _ flags: NSEvent.ModifierFlags, _ type: NSEvent.EventType = .keyDown, repeatKey: Bool = false) -> NSEvent {
            NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: repeatKey, keyCode: code)!
        }
        func clickCanvas(_ modifiers: NSEvent.ModifierFlags = []) {
            let p = canvas.convert(NSPoint(x:canvas.bounds.midX,y:canvas.bounds.midY),to:nil)
            func mouse(_ type: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with:type,location:p,modifierFlags:modifiers,timestamp:0,
                    windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
            }
            let click = mouse(.leftMouseDown)
            precondition(canvas.acceptsFirstMouse(for:click))
            canvas.mouseDown(with:click)
            if !modifiers.isEmpty { canvas.mouseDragged(with:mouse(.leftMouseDragged)) }
            canvas.mouseUp(with:mouse(.leftMouseUp))
        }
        // 手机松开鼠标后会异步报告焦点。只比较本段 Mac 的键盘指令，保留次数和顺序。
        var start = events.count
        func keyboardEvents() -> [String] {
            events.dropFirst(start).filter { $0.hasPrefix("switch ") || $0.hasPrefix("shortcut ") }
        }
        precondition(window.makeFirstResponder(canvas))
        precondition(link.supportsPointerModifiers)
        for flags: NSEvent.ModifierFlags in [.command,[.command,.shift],.option,.shift,.control] {
            clickCanvas(flags)
        }
        let clicks = [(1,1),(1,9),(1,2),(1,8),(2,4)].flatMap { b, f in
            ["modified \(b) \(f)", "modified \(b) \(f)", "modified 0 \(f)"]
        }
        wait("组合点击、拖动与释放") { events.dropFirst(start).filter { $0.hasPrefix("modified ") } == clicks }
        // 浏览器可能以松开鼠标时的修饰键判定点击。提前松 ⌘ 也要保留组合点击。
        func commandClick(drag: Bool) {
            let p = canvas.convert(NSPoint(x:canvas.bounds.midX,y:canvas.bounds.midY),to:nil)
            func mouse(_ type: NSEvent.EventType, _ offset: CGFloat, _ flags: NSEvent.ModifierFlags) -> NSEvent {
                NSEvent.mouseEvent(with:type,location:NSPoint(x:p.x+offset,y:p.y),modifierFlags:flags,timestamp:0,
                    windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
            }
            canvas.mouseDown(with:mouse(.leftMouseDown,0,.command))
            if drag { canvas.mouseDragged(with:mouse(.leftMouseDragged,30,[])) }
            canvas.mouseUp(with:mouse(.leftMouseUp,0,[]))
        }
        start = events.count
        commandClick(drag:false)
        clickCanvas()
        commandClick(drag:true)
        link.input([13,37,1])
        wait("先松 ⌘ 保留短点击，下一次普通点击和拖动不继承") {
            events.dropFirst(start).filter { $0.hasPrefix("modified ") } == ["modified 1 1","modified 0 1","modified 1 1"]
                && keyboardEvents() == ["shortcut 37 1"]
        }
        print("PASS 先松 ⌘ 的组合点击、普通点击和拖动隔离")
        start = events.count
        // 地址栏、新标签、恢复标签、刷新、查找、前进后退、缩放及编辑。
        let keys: [UInt16] = [37,17,15,3,33,30,24,27,29,0,7,8,9,6]
        for code in keys { precondition(view.performKeyEquivalent(with:keyEvent(code,.command))) }
        for code: UInt16 in [17,6] { precondition(view.performKeyEquivalent(with:keyEvent(code,[.command,.shift]))) }
        wait("浏览器和编辑快捷键") {
            keyboardEvents() == keys.map { "shortcut \($0) 1" } + ["shortcut 17 9","shortcut 6 9"]
        }
        print("PASS 组合点击、拖动与释放，浏览器及编辑快捷键")
        start = events.count
        precondition(view.performKeyEquivalent(with: keyEvent(48,.option)))
        canvas.keyDown(with: keyEvent(48,[.option,.shift]))
        canvas.flagsChanged(with: keyEvent(58,[],.flagsChanged))
        wait("切换并确认") { keyboardEvents() == ["switch 1","switch 9","switch 0"] }
        start = events.count
        precondition(canvas.remoteInput, "画面默认走远程输入法")
        link.keyboardMode = .commandTab
        link.remoteInput = false
        wait("切回本机输入法") { !canvas.remoteInput }
        precondition(findCanvas(view) === canvas)
        precondition(!canvas.routeSystemShortcut(keyEvent(48,.command)))
        clickCanvas()
        precondition(!canvas.routeSystemShortcut(keyEvent(12,.command)))
        canvas.keyDown(with: keyEvent(48,.command))
        canvas.keyDown(with: keyEvent(53,.command))
        canvas.keyDown(with: keyEvent(48,.command))
        canvas.stopRouting()
        wait("Esc 和失焦取消") { keyboardEvents() == ["switch 1","switch 8","switch 1","switch 8"] }
        print("PASS 自动与固定热切换、12 Mbps / 60 fps 档、正反向切换应用、松手确认、Esc 和失焦取消")
        canvas.setMarkedText("ni",selectedRange:NSRange(location:2,length:0),replacementRange:NSRange())
        canvas.insertText("你好 👋",replacementRange:NSRange())
        link.send([13,8,1,2,0,10,0,20])
        wait("输入") { events.contains("text 你好 👋") && events.contains("shortcut 8 1") && events.contains("scroll 10 20") }
        precondition(!events.contains("text ni"))
        link.keyboardMode = .local
        link.remoteInput = true
        wait("再次切换到远程输入法") { canvas.remoteInput }
        print("PASS SwiftUI 同步输入法和 ⌘Tab 设置，⌥Tab 经过窗口快捷键分发")
        canvas.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .shift, timestamp: 0,
            windowNumber: 0, context: nil, characters: "N", charactersIgnoringModifiers: "n", isARepeat: false, keyCode: 45)!)
        wait("远程输入按键") { events.contains("shortcut 45 8") }
        start = events.count
        link.keyboardMode = .full
        wait("全键盘开关") { canvas.mode == .full }
        let quit = keyEvent(12,.command)
        precondition(!canvas.routeSystemShortcut(quit))
        clickCanvas()
        precondition(canvas.routeSystemShortcut(quit))
        precondition(canvas.routeSystemShortcut(keyEvent(12,.command,repeatKey:true)))
        precondition(canvas.routeSystemShortcut(keyEvent(13,.command)))
        precondition(canvas.routeSystemShortcut(keyEvent(49,.control)))
        precondition(canvas.routeSystemShortcut(keyEvent(49,.command)))
        precondition(canvas.routeSystemShortcut(keyEvent(123,.control)))
        precondition(canvas.routeSystemShortcut(keyEvent(3,[.command,.control])))
        precondition(!canvas.routeSystemShortcut(keyEvent(53,[.command,.option])))
        precondition(!canvas.routeSystemShortcut(keyEvent(12,[.command,.control])))
        precondition(!canvas.routeSystemShortcut(keyEvent(0,[])))
        precondition(!canvas.routeSystemShortcut(keyEvent(12,.command,.keyUp)))
        wait("全键盘指令") { keyboardEvents() == ["shortcut 12 1","shortcut 13 1","shortcut 49 4",
            "shortcut 49 1","shortcut 123 4","shortcut 3 5"] }
        start = events.count
        precondition(canvas.routeSystemShortcut(keyEvent(48,.command)))
        canvas.mouseExited(with:NSEvent.otherEvent(with:.applicationDefined,location:.zero,modifierFlags:[],
            timestamp:0,windowNumber:0,context:nil,subtype:0,data1:0,data2:0)!)
        wait("移出时取消切换") { keyboardEvents() == ["switch 1","switch 8"] }
        precondition(!canvas.routeSystemShortcut(quit) && !canvas.performKeyEquivalent(with:keyEvent(8,.command)))
        clickCanvas()
        precondition(canvas.routeSystemShortcut(keyEvent(50,.command)))
        precondition(window.makeFirstResponder(nil))
        precondition(!canvas.routeSystemShortcut(quit))
        print("PASS 全键盘按需接管、保留本机系统键、鼠标移出暂停、点击恢复和失焦释放")
        let low = MacStream(2,15,1920)!
        link.send(low.packet)
        wait("切换码率") { link.applied == low }
        wait("统计") { link.stats.contains("RTT") && !link.stats.contains("—") }
        if Desktop.testAVC != nil {
            precondition(link.stats.contains("H.264") && link.lastImage?.width == 640)
            print("PASS 回环 H.264",link.stats)
        }
        let begin = Date()
        link.send([18,0])
        let previous = link.lastImage
        wait("限速帧") { link.lastImage !== previous }
        let time = Date().timeIntervalSince(begin)
        precondition(time > 0.85 && time < 3, "250 KB at 2 Mbps took \(time) s")
        print("2 Mbps 实际传输 250 KB 用时",time)
        for rate in [7,10,12,15,20,25,30] {
            let start = Date()
            let image = link.lastImage
            link.send(MacStream(rate,30,2560)!.packet)
            wait("切档后限速") { link.applied?.mbps == rate && link.lastImage !== image }
            let duration = Date().timeIntervalSince(start)
            precondition(duration > 1.65 / Double(rate) && duration < 1.5)
            print(rate, "Mbps 实际传输 250 KB 用时",duration)
        }
        let paced = host.takeStreamStats()[0]
        precondition(paced.codec == "JPEG" && paced.dimensions == "480×360" && paced.peakQueue >= 230000)
        mobile.cancel()
        wait("手机断开") { !host.phoneConnected }
        link.send([4,48])
        wait("Mac 继续控制") { events.contains("key 48") }
        let second = phoneConnect()
        wait("Mac 操作时闲置手机让路") { phoneDesktop.idleViewer?() == true }
        link.close()
        wait("释放") { !host.macConnected }
        precondition(phoneDesktop.idleViewer?() == false)
        precondition(host.takeStreamStats().map(\.device) == ["手机"])
        precondition(host.curtainAvailable, "已配对手机单独出画")
        precondition(link.keyboardMode == .local)
        precondition(host.phoneConnected)
        link.pauseClipboard = true
        connect("")
        wait("本次暂停") { link.ready && link.permissions == 15 }
        precondition(link.displayMode == .pixel && link.automatic && link.ceiling == highRate, "首次注册后也能恢复画质")
        link.chooseDisplay(.fit)
        precondition(!link.syncClipboard && !link.exchange.syncing && !host.macExchange.syncing)
        link.setCeiling(MacStream(20,45,3024)!)
        wait("重试前设置上限") { link.applied == MacStream(20,45,3024) }
        host.stop()
        wait("暂停期间断网") { link.retrying && !link.ready }
        host.start()
        wait("自动重试保持暂停") { link.ready && !link.retrying && link.permissions == 9 }
        precondition(link.applied == MacStream(20,45,3024))
        precondition(link.pauseClipboard && !link.exchange.syncing && !host.macExchange.syncing)
        host.macAccess = 15
        link.close()
        wait("主动断开后解除临时暂停") { !link.pauseClipboard && !host.macConnected }
        connect("")
        wait("免码") { link.live && link.paired && link.lastImage != nil }
        wait("远程权限") { link.permissions == 15 }
        precondition(link.automatic && link.ceiling == MacStream(20,45,3024))
        link.chooseDisplay(.pixel)
        link.setVideoOptions(hevc:false,native:true)
        link.setQuality(MacStream(14,45,3024)!)
        wait("设置配对固定档") { link.applied == MacStream(14,45,3024) }
        precondition(host.curtainAvailable, "已配对 Mac 免码重连并出画")
        precondition(link.remoteInput && link.syncClipboard, "已授权免码连接默认使用远程输入法并同步")
        wait("无需二次勾选") { host.macExchange.syncing && link.exchange.syncing }
        host.macAccess = 0
        wait("撤销主机许可") { !host.macExchange.syncing && !link.exchange.syncing && link.permissions == 0 }
        host.macAccess = 8
        wait("只授予自动同步") { link.permissions == 8 && host.macExchange.syncing && link.exchange.syncing }
        print("PASS 默认远程输入法、免码默认同步、撤权即停、仅自动同步许可")
        link.chooseKeyboard(.full)
        wait("双方开启") { host.macExchange.syncing && link.exchange.syncing }
        a.clearContents()
        a.setString("模拟主机",forType:.string)
        wait("自动同步到控制端") { b.string(forType:.string) == "模拟主机" && !host.macExchange.busy }
        b.clearContents()
        b.setString("模拟控制端",forType:.string)
        start = events.count
        link.input([13,9,1])
        precondition(link.exchange.busy)
        wait("自动同步后再粘贴") {
            a.string(forType:.string) == "模拟控制端" && !link.exchange.busy && keyboardEvents() == ["shortcut 9 1"]
        }
        b.clearContents()
        b.setString("失焦取消粘贴",forType:.string)
        link.input([13,9,1])
        canvas.stopRouting()
        link.input([13,8,1])
        wait("失焦取消粘贴") { !link.exchange.busy && keyboardEvents() == ["shortcut 9 1","shortcut 8 1"] }
        link.close()
        wait("断开清理") { !host.macConnected && !host.macExchange.syncing && !link.exchange.syncing }
        b.clearContents()
        b.setString("断开期间不发送",forType:.string)
        connect("")
        wait("恢复偏好") { link.ready && link.exchange.syncing && host.macExchange.syncing }
        precondition(link.remoteInput && link.keyboardMode == .full && !link.keyboardEngaged)
        link.exchange.pollClipboard()
        precondition(!link.exchange.busy && a.string(forType:.string) == "失焦取消粘贴")
        link.chooseInput(false)
        link.chooseKeyboard(.local)
        link.chooseClipboard(false)
        wait("双端停用") { !host.macExchange.syncing && !link.exchange.syncing }
        print("PASS 免码恢复剪贴板、输入法和键盘模式，重连不接管按键，不外发断开期间内容")
        precondition(link.videoOptions && link.nativeFirst)
        precondition(!link.automatic && link.applied == MacStream(14,45,3024) && link.displayMode == .pixel)
        link.changeMode(automatic:true)
        wait("恢复配对自动上限") { link.applied == MacStream(20,45,3024) }
        print("PASS 免码重连恢复独立的固定档、自动上限和显示模式")
        host.macAccess = 15
        wait("手动传输许可独立于自动同步") { link.permissions == 15 && !link.exchange.syncing }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let sourceFile = folder.appendingPathComponent("源.dat")
        let received = folder.appendingPathComponent("主机.dat")
        let returned = folder.appendingPathComponent("控制端.dat")
        let payload = Data(repeating: 6, count: 65537)
        try! payload.write(to: sourceFile)
        host.macExchange.chooseDestination = { _,accept in accept(received) }
        link.exchange.chooseDestination = { _,accept in accept(returned) }
        link.exchange.sendFile(sourceFile)
        wait("发送文件") { !link.exchange.busy }
        host.macExchange.sendFile(received)
        wait("取回文件") { !host.macExchange.busy }
        precondition((try? Data(contentsOf: returned)) == payload)
        // 只测模拟主机的音频请求和撤权，不开启扬声器。
        link.send([14,1])
        wait("主机开启音频") { events.contains("audio on") }
        host.macAccess = 0
        wait("主机关闭音频") { events.contains("audio off") }
        wait("撤销可选权限") { link.permissions == 0 }
        link.listSources()
        wait("枚举屏幕和窗口") { link.sources.count == 3 }
        precondition(link.supportsPreview)
        link.preview(link.sources[2])
        precondition(link.previewSource == nil)
        link.preview(link.sources[1])
        wait("副屏独立出画") { link.previewImage != nil && host.desktops.count == 3 }
        precondition(link.source == .main && link.ready && host.curtainAvailable)
        link.preview(nil)
        wait("仅关闭副屏") { link.previewImage == nil && host.desktops.count == 2 }
        if Desktop.testAVC != nil {
            wait("等候发送窗口空闲") { host.takeStreamStats().first?.outstanding == 0 }
            if let hevcPacket, let avc = Desktop.testAVC {
                link.setVideoOptions(hevc:true,native:true)
                wait("主机接受 HEVC") { desktop.preferHEVC }
                let old = link.lastImage
                precondition(desktop.sendKey(hevcPacket))
                wait("HEVC 出画") { link.lastImage !== old && link.stats.contains("HEVC") }
                precondition(desktop.corruptFrame())
                wait("HEVC 错帧只退到 H.264") { link.failedHEVC && !desktop.preferHEVC }
                let previous = link.lastImage
                precondition(desktop.sendKey(avc))
                wait("重新解码 H.264") { link.lastImage !== previous && link.stats.contains("H.264") }
                precondition(link.ready && link.recoveryNote.isEmpty)
                print("PASS HEVC 实际出画、损坏帧恢复 H.264，连接保持")
            }
            precondition(desktop.corruptFrame())
            wait("模拟解码失败转 JPEG") { !link.recoveryNote.isEmpty && link.lastImage?.bitmap != nil }
            wait("自动重试恢复 H.264") { link.recoveryNote.isEmpty && link.lastImage?.pixels != nil }
            precondition(link.history.count > 0 && link.ready)
            print("PASS 实际错误码流 → JPEG → H.264 恢复，主会话未断开")
        }
        link.send([25,0,0,0,99])
        wait("拒绝未列出的副屏") { link.message.contains("副屏不可用") && host.desktops.count == 2 }
        link.preview(link.sources[1])
        wait("再次预览") { link.previewImage != nil }
        for choice in link.sources.dropFirst() {
            link.keyboardMode = .full
            link.select(choice)
            precondition(link.keyboardMode == .local)
            wait("选源解码") { link.source == choice && link.ready }
            precondition(link.previewSource == nil && link.previewImage == nil && host.desktops.count == 2)
            precondition(link.canSwitchApps == (choice.kind != 2))
            link.input([13,49,4])
            wait("恢复控制") { events.contains("shortcut 49 4") }
        }
        host.macAccess = 15
        wait("已重新授权") { link.permissions == 15 }
        let starts = events.filter { $0 == "start" }.count
        let selected = link.source
        host.stop()
        wait("网络中断") { link.retrying && !link.ready }
        host.start()
        wait("自动免码重连并恢复窗口") { link.live && link.ready && !link.retrying && link.source == selected }
        precondition(events.filter { $0 == "start" }.count == starts && events.contains("prepare"))
        precondition(link.permissions == 9 && !link.syncClipboard && !link.remoteInput && link.keyboardMode == .local)
        precondition(!host.macExchange.syncing && !link.exchange.syncing)
        let resumedPhone = phoneConnect()
        precondition(host.curtainAvailable, "两个免码会话可共享同一遮罩")
        print("PASS Mac 远程输入、自动与手动档、分项授权、窗口及副屏、断线恢复时不采集主屏")
        host.forgetMac()
        wait("单独撤销") { !link.busy && !host.macConnected }
        precondition(!host.macTrusted && host.trusted && host.preferenceDevice == phone)
        precondition(d.object(forKey:"macClipboardAccess") == nil)
        connect("")
        wait("拒绝已撤销的密钥") { !link.busy }
        precondition(d.data(forKey:"trustedXiaomiPublicKey") == phone && d.dictionary(forKey:"phonePreferences")?["wake"] as? Bool == true)
        resumedPhone.send(content:Data([4,51]),completion:.idempotent)
        wait("Mac 撤销后手机仍可控制") { events.contains("key 51") }
        host.stop()
        precondition(!host.phoneConnected && !host.macConnected && !host.curtainAvailable)
        adapter.cancel()
        second.cancel()
        resumedPhone.cancel()
        print("PASS 模拟双端并发出画、拖动互斥、任一端退出及 Mac 撤销时另一端继续控制")
        print("PASS Mac 错码、首帧、输入法提交、快捷键、滚动、统计、切档、独立授权、免码重连、撤销及手机配对隔离")
    }
}
