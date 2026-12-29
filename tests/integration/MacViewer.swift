import Foundation
import CryptoKit
import AppKit
import Network
import VideoToolbox

@main enum MacViewerTest {
    static func main() {
        let suite = "dev.palmdeck.loopback." + UUID().uuidString
        let d = UserDefaults(suiteName: suite)!
        defer { d.removePersistentDomain(forName: suite) }
        let phoneKey = P256.Signing.PrivateKey()
        let phone = phoneKey.publicKey.derRepresentation
        d.set(phone,forKey: "trustedXiaomiPublicKey")
        d.set(["device":phone,"sound":true,"wake":true],forKey: "phonePreferences")
        let port = UInt16(CommandLine.arguments[1])!
        let host = Server(local:"127.0.0.1", peer:"127.0.0.2", port:port, defaults:d)
        host.macPeer = "127.0.0.1"
        let clientKey = P256.Signing.PrivateKey()
        let link = ViewerLink(key: { _,_ in clientKey })
        var code = ""
        host.status = { _,pin,_ in if let pin { code = pin } }
        func wait(_ label: String, _ condition: () -> Bool) {
            let end = Date().addingTimeInterval(7)
            while !condition() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            precondition(condition(), "\(label) \(link.message)")
        }
        func connect(_ pin: String) {
            link.connect(host:"127.0.0.1",local:"127.0.0.1",code:pin,remember:true,port:port)
        }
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
        }
        host.start()
        wait("启动") { code.count == 8 }
        connect(code == "00000000" ? "11111111" : "00000000")
        wait("错码") { !link.busy }
        precondition(!host.macTrusted && host.trusted)
        connect(code)
        wait("注册并收到首帧") { link.paired && link.live && link.lastImage != nil }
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
        precondition(host.macConnected && link.live)
        mobile.send(content:Data([1,0,0,0,0,1]),completion:.idempotent)
        wait("手机按住鼠标") { events.contains("pointer 0 0 1") }
        link.send([4,36])
        link.send(MacStream(4,20,2560)!.packet)
        wait("Mac 继续切档") { link.applied?.mbps == 4 }
        precondition(!events.contains("key 36"))
        mobile.send(content:Data([1,0,0,0,0,0]),completion:.idempotent)
        wait("手机放开鼠标") { events.contains("pointer 0 0 0") }
        let canvas = RemoteCanvas(frame:NSRect(x:0,y:0,width:600,height:500))
        canvas.output = { link.send($0) }
        canvas.show(link.lastImage!)
        canvas.setMarkedText("ni",selectedRange:NSRange(location:2,length:0),replacementRange:NSRange())
        canvas.insertText("你好 👋",replacementRange:NSRange())
        link.send([13,8,1,2,0,10,0,20])
        wait("输入") { events.contains("text 你好 👋") && events.contains("shortcut 8 1") && events.contains("scroll 10 20") }
        precondition(!events.contains("text ni"))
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
        for rate in [7,10] {
            let start = Date()
            let image = link.lastImage
            link.send(MacStream(rate,30,2560)!.packet)
            wait("切档后限速") { link.applied?.mbps == rate && link.lastImage !== image }
            let duration = Date().timeIntervalSince(start)
            precondition(duration > 1.65 / Double(rate) && duration < 1.5)
            print(rate, "Mbps 实际传输 250 KB 用时",duration)
        }
        mobile.cancel()
        wait("手机断开") { !host.phoneConnected }
        link.send([4,48])
        wait("Mac 继续控制") { events.contains("key 48") }
        let second = phoneConnect()
        link.close()
        wait("释放") { !host.macConnected }
        precondition(host.phoneConnected)
        connect("")
        wait("免码") { link.live && link.paired && link.lastImage != nil }
        host.forgetMac()
        wait("单独撤销") { !link.busy && !host.macConnected }
        precondition(!host.macTrusted && host.trusted && host.preferenceDevice == phone)
        connect("")
        wait("拒绝已撤销的密钥") { !link.busy }
        precondition(d.data(forKey:"trustedXiaomiPublicKey") == phone && d.dictionary(forKey:"phonePreferences")?["wake"] as? Bool == true)
        second.send(content:Data([4,51]),completion:.idempotent)
        wait("Mac 撤销后手机仍可控制") { events.contains("key 51") }
        host.stop()
        precondition(!host.phoneConnected && !host.macConnected)
        adapter.cancel()
        second.cancel()
        print("PASS 模拟双端并发出画、拖动互斥、任一端退出及 Mac 撤销时另一端继续控制")
        print("PASS Mac 错码、首帧、输入法提交、快捷键、滚动、统计、切档、独立授权、免码重连、撤销及手机配对隔离")
    }
}
