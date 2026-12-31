import Foundation
import CryptoKit

@main
struct UpdateTest {
    static func reject(_ action: () throws -> Void) {
        do { try action(); fatalError("应当拒绝") } catch {}
    }

    @MainActor
    static func main() async throws {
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

        let page = URL(string: "https://github.com/mkloveyy/PalmDeck/releases/tag/v0.10.1")!
        let tag = try MacRelease.releaseTag(page)
        let manifest = Data(line.utf8)
        let fallback = try MacRelease.fromChecksums(manifest, tag: tag, installed: current)
        precondition(fallback?.version == version && fallback?.tag == "v0.10.1")
        let unchanged = try MacRelease.fromChecksums(manifest, tag: tag, installed: version)
        precondition(unchanged == nil)
        for path in ["http://github.com/mkloveyy/PalmDeck/releases/tag/v0.10.1",
                     "https://github.com/other/PalmDeck/releases/tag/v0.10.1",
                     page.absoluteString + "-beta", page.absoluteString + "?redirect=1", page.absoluteString + "/other"] {
            reject { _ = try MacRelease.releaseTag(URL(string: path)) }
        }
        for bad in ["",line+line,"not-a-digest  \(zipName)",line.replacingOccurrences(of:zipName,with:"../"+zipName),
                    line.replacingOccurrences(of:version,with:"0.10.2"),line.replacingOccurrences(of:version,with:"-1.2.3")] {
            reject { _ = try MacRelease.fromChecksums(Data(bad.utf8),tag:tag,installed:current) }
        }
        try await simulateChecks(api: release(), manifest: manifest, page: page)
        print("PASS GitHub API、限流改走正式发布页、暂时错误仅重试一次、离线与证书异常、错误清单拦截")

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

    @MainActor
    private static func simulateChecks(api: Data, manifest: Data, page: URL) async throws {
        func http(_ code: Int, _ headers: [String:String] = [:]) -> UpdateIssue {
            UpdateIssue(http: HTTPURLResponse(url: URL(string: UpdateCheck.api)!, statusCode: code,
                                             httpVersion: nil, headerFields: headers)!)
        }
        let limited = http(403, ["X-RateLimit-Remaining":"0"])
        precondition(limited.message.contains("受限") && !limited.retry)
        precondition(http(403).message.contains("拒绝") && !http(429).retry)
        precondition(http(503).retry && !http(503,["Retry-After":"10"]).retry)
        precondition(UpdateIssue.describe(URLError(.cannotFindHost)).message.contains("域名"))
        typealias Reply = Result<Data,Error>
        let sums = "https://github.com/mkloveyy/PalmDeck/releases/download/v0.10.1/SHA256SUMS"
        let primary = UpdateCheck.api, latest = UpdateCheck.latest
        func run(_ replies: [(String, Reply)], failure: [String] = [], retry: Bool = false) async throws {
            var requests = [String](), progress = [String]()
            do {
                let result = try await UpdateCheck.run(installed: "0.9.9", fetch: { url in
                    precondition(requests.count < replies.count)
                    let expected = replies[requests.count]
                    precondition(expected.0 == url)
                    requests.append(url)
                    return (try expected.1.get(), url == latest ? page : URL(string: url))
                }, progress: { progress.append($0) })
                precondition(failure.isEmpty && result.release?.version == "0.10.0" && result.release?.tag == "v0.10.1")
                precondition(result.note.contains("发布页") == requests.contains(latest))
            } catch {
                let text = UpdateIssue.describe(error).message
                precondition(!failure.isEmpty && failure.allSatisfy { text.contains($0) }, text)
            }
            precondition(requests.count == replies.count)
            precondition(progress.filter { $0.contains("1 秒后重试") }.count == (retry ? 1 : 0))
        }
        let ok: (String, Reply) = (primary,.success(api))
        let redirect: (String, Reply) = (latest,.success(Data()))
        let list: (String, Reply) = (sums,.success(manifest))
        let timeout: (String, Reply) = (primary,.failure(URLError(.timedOut)))
        try await run([ok])
        try await run([timeout,ok],retry:true)
        try await run([timeout,timeout,redirect,(sums,.failure(URLError(.networkConnectionLost)))],
                      failure:["超时","发布页","中断"],retry:true)
        try await run([(primary,.failure(limited)),redirect,list])
        try await run([(primary,.failure(http(429))),redirect,(sums,.failure(http(503))),list],retry:true)
        try await run([(primary,.success(Data("<html>".utf8))),redirect,list])
        try await run([(primary,.failure(http(403))),(latest,.failure(http(404)))],failure:["403","404"])
        try await run([(primary,.failure(URLError(.notConnectedToInternet)))],failure:["离线"])
        try await run([(primary,.failure(URLError(.serverCertificateUntrusted)))],failure:["HTTPS"])
        try await run([(primary,.failure(limited)),redirect,(sums,.success(Data()))],failure:["受限","正式版"])
        try await run([(primary,.failure(http(407)))],failure:["代理","407"])
    }
}
