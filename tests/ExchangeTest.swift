import AppKit
import AVFAudio

@main enum ExchangeTest {
    static func main() throws {
        let a = NSPasteboard.withUniqueName(), b = NSPasteboard.withUniqueName()
        defer { a.releaseGlobally(); b.releaseGlobally() }
        let host = MacExchange(host: true) { a }
        let viewer = MacExchange(host: false) { b }
        var packets = [(MacExchange,Data)]()
        func send(_ packet: Data, _ dest: MacExchange, _ tag: UInt8) {
            precondition(packet.first == tag && packet.count <= 32776)
            precondition(packet[1...2].reduce(0) { $0*256 + Int($1) } == packet.count - 3)
            packets.append((dest,Data(packet.dropFirst(3))))
        }
        host.output = { send($0, viewer, 26) }
        viewer.output = { send($0, host, 23) }
        func drain() {
            var n = 0
            while !packets.isEmpty {
                let (endpoint,data) = packets.removeFirst()
                endpoint.receive(data)
                n += 1
                precondition(n < 200)
            }
            precondition(!host.busy && !viewer.busy)
        }
        viewer.permissions = 3
        a.setString("不允许读取",forType:.string)
        viewer.pull()
        drain()
        precondition(b.string(forType:.string) == nil)
        host.permissions = 3
        let text = String(repeating: "跨端测试😊", count: 10000)
        b.setString(text,forType:.string)
        viewer.push()
        drain()
        precondition(a.string(forType:.string) == text)
        b.clearContents()
        viewer.pull()
        drain()
        precondition(b.string(forType:.string) == text)
        a.setData(Data(),forType:.init("org.nspasteboard.ConcealedType"))
        b.clearContents()
        viewer.pull()
        drain()
        precondition(b.string(forType:.string) == nil)
        let rect = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:12,pixelsHigh:4,bitsPerSample:8,
            samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        b.setData(rect.representation(using:.png,properties:[:])!,forType:.png)
        viewer.push()
        drain()
        precondition(NSBitmapImageRep(data:a.data(forType:.png)!)?.pixelsWide == 12)
        b.clearContents()
        viewer.pull()
        drain()
        precondition(NSBitmapImageRep(data:b.data(forType:.png)!)?.pixelsHigh == 4)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:dir) }
        let source = dir.appendingPathComponent("文件.dat")
        let down = dir.appendingPathComponent("下载.dat")
        let up = dir.appendingPathComponent("上传.dat")
        let data = Data(repeating:42,count:129123)
        try data.write(to: source)
        host.chooseDestination = { _,save in save(up) }
        viewer.chooseDestination = { _,save in save(down) }
        viewer.sendFile(source)
        drain()
        host.sendFile(up)
        drain()
        let downloaded = try Data(contentsOf: down)
        precondition(downloaded == data)
        try Data([9]).write(to: up)
        viewer.sendFile(source)
        drain()
        precondition((try? Data(contentsOf: up)) == Data([9]))
        let incomplete = dir.appendingPathComponent("不完整")
        host.chooseDestination = { _,save in save(incomplete) }
        viewer.sendFile(source)
        for _ in 0..<3 {
            let (target, packet) = packets.removeFirst()
            target.receive(packet)
        }
        host.permissions = 1
        drain()
        precondition(!FileManager.default.fileExists(atPath:incomplete.path))
        host.permissions = 3
        host.chooseDestination = { _,_ in fatalError("接受了不合法的相对路径") }
        host.receive(Data([4,0,0,0,1,0,0,0,1]) + Data("../invalid".utf8))
        drain()
        let buffer = ViewerSound.buffer(Data([0,128,0,64]))!
        precondition(buffer.floatChannelData![0][0] == -1 && buffer.floatChannelData![1][0] == 0.5)
        precondition(ViewerSound.buffer(Data(count:3)) == nil)
        print("PASS 独立剪贴板双向多包文字、PNG、私密标记、双向文件、拒绝覆盖与非法路径、撤权清理、双声道 PCM")
    }
}
