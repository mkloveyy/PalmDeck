import Foundation
import CryptoKit

@main
struct UpdateTest {
    static func reject(_ action: () throws -> Void) {
        do { try action(); fatalError("应当拒绝") } catch {}
    }

    @MainActor
    static func main() throws {
        let suite = "dev.palmdeck.updates-test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let updates = MacUpdates(defaults: defaults)
        precondition(!updates.automatic && !updates.busy && updates.available == nil)
        defaults.set(Date().timeIntervalSince1970, forKey: "lastUpdateCheck")
        updates.automatic = true
        let relaunched = MacUpdates(defaults: defaults)
        precondition(relaunched.automatic && !relaunched.busy, "记住选择，24 小时内不重复检查")
        let version = "0.10.0"
        let zipName = "PalmDeck-\(version)-macOS-universal.zip"
        func release(tag: String = "v0.10.1", file: String = zipName, preview: Bool = false) -> Data {
            Data("""
            {"tag_name":"\(tag)","draft":false,"prerelease":\(preview),
             "assets":[{"name":"\(file)"},{"name":"PalmDeck-0.10.1.apk"},{"name":"SHA256SUMS"}]}
            """.utf8)
        }
        let current = "0.9.9"
        let next = try MacRelease.latest(release(), installed: current)!
        precondition(next.version == version && next.filename == zipName)
        let same = try MacRelease.latest(release(), installed: version)
        let older = try MacRelease.latest(release(), installed: "1.0.0")
        precondition(same == nil && older == nil)
        reject { _ = try MacRelease.latest(release(preview: true), installed: current) }
        reject { _ = try MacRelease.latest(release(tag: "v0.9.9"), installed: current) }
        reject { _ = try MacRelease.latest(release(tag: "v0.10.1-beta"), installed: current) }
        reject { _ = try MacRelease.latest(release(file: "../" + zipName), installed: current) }
        precondition(UpdateDownload.allowed(URL(string: "https://release-assets.githubusercontent.com/a.zip")))
        for address in ["http://github.com/a", "https://github.com@evil.com/a", "https://evil.github.com/a",
                        "https://github.com:8443", "file:///tmp/package.zip"] {
            precondition(!UpdateDownload.allowed(URL(string: address)))
        }
        let data = Data("测试".utf8)
        let line = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() + "  " + zipName + "\n"
        try next.verify(data, checksums: Data(line.utf8))
        reject { try next.verify(Data(), checksums: Data(line.utf8)) }
        reject { try next.verify(data, checksums: Data((line + line).utf8)) }

        // 合成 ZIP 和目录只在 build 下创建，不触碰安装的应用或真实证书。
        let fm = FileManager.default
        let dir = URL(fileURLWithPath: "build/update-test-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let input = dir.appendingPathComponent("input")
        let output = dir.appendingPathComponent("stage")
        let zip = output.appendingPathComponent("download.zip")
        let original = input.appendingPathComponent("PalmDeck.app")
        let contents = original.appendingPathComponent("Contents")
        try fm.createDirectory(at: output, withIntermediateDirectories: true)
        for path in ["MacOS/PalmDeck", "_CodeSignature/CodeResources"] {
            let url = contents.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        let info = ["CFBundleIdentifier": "dev.palmdeck.home", "CFBundleExecutable": "PalmDeck",
                    "CFBundleShortVersionString": version, "CFBundleVersion": "12"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        try data.write(to: dir.appendingPathComponent("unexpected"))
        let archive = Process()
        archive.currentDirectoryURL = input
        archive.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        archive.arguments = ["-qr", zip.path, "PalmDeck.app", "../unexpected"]
        try archive.run()
        archive.waitUntilExit()
        precondition(archive.terminationStatus == 0)
        let app = try MacRelease.unpack(zip)
        precondition(!fm.fileExists(atPath: output.appendingPathComponent("unexpected").path))
        try next.verifyBundle(app, build: 11)
        reject { try next.verifyBundle(app, build: 12) }
        reject { try MacRelease.verifySigner(app) }
        reject { try MacRelease(tag: "v0.10.1", version: "0.10.1").verifyBundle(app, build: 11) }
        let marker = original.appendingPathComponent("previous")
        try data.write(to: marker)
        try MacUpdates.swap(original, app)
        precondition(!fm.fileExists(atPath: marker.path))
        try MacUpdates.swap(original, app)
        precondition(fm.fileExists(atPath: marker.path))
        print("PASS Mac 更新默认关闭、版本选择、下载来源、校验、解包、身份检查、原子替换和回滚")
    }
}
