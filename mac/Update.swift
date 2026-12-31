import AppKit
import Combine
import CryptoKit
import Security

enum UpdateError: String, LocalizedError {
    case source = "正式版信息不完整或版本号无效，请查看发布页。"
    case archive = "安装包或校验文件不符合要求，已停止更新。"
    case signing = "应用身份或版本不匹配，请前往发布页核对安装包。"
    case manual = "无法自动安装，请从发布页下载并手动更新。"
    case sharing = "请先断开远控、停止共享或取消唤醒恢复，再安装更新。"
    var errorDescription: String? { rawValue }
}

struct MacRelease {
    let tag: String
    let version: String
    var filename: String { "PalmDeck-\(version)-macOS-universal.zip" }
    private var base: String { "https://github.com/mkloveyy/PalmDeck/releases/download/\(tag)/" }

    private struct Release: Decodable {
        struct Asset: Decodable { let name: String }
        let tag_name: String
        let prerelease, draft: Bool
        let assets: [Asset]
    }

    // 例如 v0.4.2 只更新 Android，随附的 Mac 包仍是 0.4.1。
    static func latest(_ data: Data, installed: String) throws -> Self? {
        let release = try JSONDecoder().decode(Release.self, from: data)
        let names = release.assets.map(\.name)
        guard !release.draft, !release.prerelease, names.contains("SHA256SUMS") else { throw UpdateError.source }
        return try candidate(tag: release.tag_name, names: names, installed: installed)
    }

    private static func numbers(_ text: String) throws -> [Int] {
        let parts = text.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 3, parts.allSatisfy({ $0 >= 0 }),
              parts.map(String.init).joined(separator: ".") == text else { throw UpdateError.source }
        return parts
    }

    private static func candidate(tag: String, names: [String], installed: String) throws -> Self? {
        let prefix = "PalmDeck-", suffix = "-macOS-universal.zip"
        let zips = names.filter { $0.hasPrefix(prefix) && $0.hasSuffix(suffix) }
        guard tag.first == "v", zips.count == 1 else { throw UpdateError.source }
        let version = String(zips[0].dropFirst(prefix.count).dropLast(suffix.count))
        let candidate = try numbers(version)
        let published = try numbers(String(tag.dropFirst()))
        guard !published.lexicographicallyPrecedes(candidate) else { throw UpdateError.source }
        guard try numbers(installed).lexicographicallyPrecedes(candidate) else { return nil }
        return Self(tag: tag, version: version)
    }

    // 只接受本仓库 latest 指向的正式标签。固定标签后再取清单，避免发布切换时混用两版。
    static func releaseTag(_ url: URL?) throws -> String {
        let prefix = "https://github.com/mkloveyy/PalmDeck/releases/tag/v"
        guard let path = url?.absoluteString, path.hasPrefix(prefix) else { throw UpdateError.source }
        let version = String(path.dropFirst(prefix.count))
        _ = try numbers(version)
        return "v" + version
    }

    static func fromChecksums(_ data: Data, tag: String, installed: String) throws -> Self? {
        guard let text = String(data: data, encoding: .utf8) else { throw UpdateError.archive }
        let names = try text.split(whereSeparator: \.isNewline).map { line -> String in
            guard line.count > 66, line.prefix(64).allSatisfy({ $0.isASCII && $0.isHexDigit }),
                  line.dropFirst(64).hasPrefix("  ") else { throw UpdateError.archive }
            return String(line.dropFirst(66))
        }
        return try candidate(tag: tag, names: names, installed: installed)
    }

    func verify(_ data: Data, checksums: Data) throws {
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let lines = String(decoding: checksums, as: UTF8.self).split(whereSeparator: \.isNewline)
        let matches = lines.filter { $0.hasSuffix("  " + filename) }
        guard matches.count == 1, matches[0] == digest + "  " + filename else { throw UpdateError.archive }
    }

    func prepare(in folder: URL, build: Int) async throws -> URL {
        let sums = try await UpdateDownload.get(base + "SHA256SUMS", limit: 65536)
        let data = try await UpdateDownload.get(base + filename, limit: 16 << 20)
        try verify(data, checksums: sums)
        let zip = folder.appendingPathComponent("download.zip")
        try data.write(to: zip, options: .withoutOverwriting)
        let app = try Self.unpack(zip)
        try verifyBundle(app, build: build)
        try Self.verifySigner(app)
        // 保留系统隔离检查，通过 Launch Services 打开新版。
        try (app as NSURL).setResourceValue([
            kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload,
            kLSQuarantineDataURLKey as String: URL(string: base + filename)!
        ] as [String: Any], forKey: .quarantinePropertiesKey)
        return app
    }

    // 只从标准输出读取项目打包脚本生成的三个文件。压缩包路径、权限、链接均不用于写盘。
    static func unpack(_ zip: URL) throws -> URL {
        let app = zip.deletingLastPathComponent().appendingPathComponent("PalmDeck.app")
        let fm = FileManager.default
        try fm.createDirectory(at: app, withIntermediateDirectories: false)
        for path in ["Contents/Info.plist", "Contents/_CodeSignature/CodeResources", "Contents/MacOS/PalmDeck"] {
            let target = app.appendingPathComponent(path)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            process.arguments = ["-p", "-P", "", zip.path, "PalmDeck.app/" + path]
            process.environment = ["LANG": "C"]
            process.standardOutput = pipe
            process.standardInput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            defer { if process.isRunning { process.terminate() } }
            var contents = Data()
            let limit = path.hasSuffix("/PalmDeck") ? 32 << 20 : 1 << 20
            while let bytes = try pipe.fileHandleForReading.read(upToCount: 65536), !bytes.isEmpty {
                guard contents.count + bytes.count <= limit else { throw UpdateError.archive }
                contents.append(bytes)
            }
            process.waitUntilExit()
            guard process.terminationStatus == 0, !contents.isEmpty else { throw UpdateError.archive }
            try contents.write(to: target, options: .withoutOverwriting)
            if path.hasSuffix("/PalmDeck") {
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
            }
        }
        return app
    }

    func verifyBundle(_ app: URL, build: Int) throws {
        let plist = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard let info = try PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == "dev.palmdeck.home",
              info["CFBundleExecutable"] as? String == "PalmDeck",
              info["CFBundleShortVersionString"] as? String == version,
              let number = info["CFBundleVersion"] as? String,
              let value = Int(number), value > build else { throw UpdateError.signing }
    }

    // 校验当前进程和两个架构的完整签名，再逐一比较签名证书。临时签名没有证书，只能手动更新。
    static func verifySigner(_ app: URL) throws {
        func signer(_ code: SecStaticCode) throws -> Data {
            var info: CFDictionary?
            guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
                  let fields = info as? [String: Any],
                  fields[kSecCodeInfoIdentifier as String] as? String == "dev.palmdeck.home",
                  let chain = fields[kSecCodeInfoCertificates as String] as? [SecCertificate],
                  let leaf = chain.first else { throw UpdateError.signing }
            return SecCertificateCopyData(leaf) as Data
        }
        var running: SecCode?, installed: SecStaticCode?, requirement: SecRequirement?
        guard SecCodeCopySelf([], &running) == errSecSuccess, let running,
              SecCodeCheckValidity(running, [], nil) == errSecSuccess,
              SecCodeCopyStaticCode(running, [], &installed) == errSecSuccess, let installed,
              SecCodeCopyDesignatedRequirement(installed, [], &requirement) == errSecSuccess,
              let requirement else { throw UpdateError.signing }
        let trusted = try signer(installed)
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures)
        for arch in [CPU_TYPE_ARM64, CPU_TYPE_X86_64] {
            let attributes = [kSecCodeAttributeArchitecture as String: arch] as CFDictionary
            var code: SecStaticCode?
            guard SecStaticCodeCreateWithPathAndAttributes(app as CFURL, [], attributes, &code) == errSecSuccess, let code,
                  SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess,
                  try signer(code) == trusted else { throw UpdateError.signing }
        }
    }
}

struct UpdateIssue: LocalizedError {
    let message: String
    let retry: Bool
    let fallback: Bool
    var errorDescription: String? { message }

    init(_ message: String, retry: Bool = false, fallback: Bool = true) {
        self.message = message
        self.retry = retry
        self.fallback = fallback
    }

    init(http response: HTTPURLResponse) {
        let code = response.statusCode
        let delayed = response.value(forHTTPHeaderField: "Retry-After") != nil
        if code == 429 || (code == 403 && (delayed || response.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0")) {
            self.init("请求受限（HTTP \(code)）")
        } else if code == 407 {
            self.init("代理需要认证（HTTP 407）", fallback: false)
        } else if (300...399).contains(code) {
            self.init("更新地址跳转未通过检查", fallback: false)
        } else {
            self.init("\(code == 403 ? "拒绝访问" : "返回错误")（HTTP \(code)）",
                      retry: !delayed && [408,500,502,503,504].contains(code))
        }
    }

    static func describe(_ error: Error) -> Self {
        if let issue = error as? Self { return issue }
        if let url = error as? URLError {
            switch url.code {
            case .timedOut: return Self("连接超时", retry: true)
            case .cannotFindHost, .dnsLookupFailed: return Self("域名解析失败", retry: true)
            case .cannotConnectToHost: return Self("无法连接服务器", retry: true)
            case .networkConnectionLost: return Self("网络连接中断", retry: true)
            case .notConnectedToInternet: return Self("网络离线，请联网后重试", fallback: false)
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
                return Self("无法建立可信的 HTTPS 连接", fallback: false)
            default: return Self("网络错误（\(url.errorCode)）", fallback: false)
            }
        }
        if error is DecodingError { return Self("返回的版本信息无法解析") }
        if let e = error as? UpdateError {
            return Self(e == .archive ? "更新清单格式或大小异常" : e.rawValue, fallback: false)
        }
        return Self("检查中止，请查看发布页", fallback: false)
    }
}

enum UpdateCheck {
    static let api = "https://api.github.com/repos/mkloveyy/PalmDeck/releases/latest"
    static let latest = "https://github.com/mkloveyy/PalmDeck/releases/latest"

    @MainActor
    static func run(installed: String,
                    fetch: (String) async throws -> (Data, URL?) = UpdateDownload.metadata,
                    progress: (String) -> Void) async throws -> (release: MacRelease?, note: String) {
        // 每次检查共用一次重试机会。限流直接换入口，离线或证书异常立即停止。
        var retried = false
        func load(_ path: String) async throws -> (Data, URL?) {
            do { return try await fetch(path) }
            catch {
                let issue = UpdateIssue.describe(error)
                guard issue.retry && !retried else { throw issue }
                retried = true
                progress("\(issue.message)，1 秒后重试…")
                try await Task.sleep(for: .seconds(1))
                return try await fetch(path)
            }
        }
        do {
            let data = try await load(api).0
            return (try MacRelease.latest(data, installed: installed), "")
        } catch {
            let primary = UpdateIssue.describe(error)
            guard primary.fallback else { throw primary }
            progress("GitHub API \(primary.message)，正在核对发布页…")
            do {
                let tag = try MacRelease.releaseTag(await load(latest).1)
                let sums = try await load("https://github.com/mkloveyy/PalmDeck/releases/download/\(tag)/SHA256SUMS").0
                let result = try MacRelease.fromChecksums(sums, tag: tag, installed: installed)
                return (result, "GitHub API \(primary.message)，已通过发布页核对。")
            } catch {
                throw UpdateIssue("GitHub API \(primary.message)\n发布页检查失败，\(UpdateIssue.describe(error).message)")
            }
        }
    }
}

final class UpdateDownload: NSObject, URLSessionTaskDelegate {
    static func allowed(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", let host = url.host, url.user == nil, url.password == nil,
              url.port == nil || url.port == 443 else { return false }
        return ["api.github.com", "github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"].contains(host)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(Self.allowed(request.url) ? request : nil)
    }

    static func get(_ path: String, limit: Int) async throws -> Data {
        try await request(path, limit: limit, checking: false).0
    }

    static func metadata(_ path: String) async throws -> (Data, URL?) {
        try await request(path, limit: path == UpdateCheck.api ? 1 << 20 : 65536, checking: true)
    }

    private static func request(_ path: String, limit: Int, checking: Bool) async throws -> (Data, URL?) {
        guard let url = URL(string: path), allowed(url) else { throw UpdateError.source }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = checking ? 8 : 90
        let session = URLSession(configuration: config, delegate: UpdateDownload(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        if path == UpdateCheck.latest { request.httpMethod = "HEAD" }
        request.setValue("PalmDeck", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, allowed(http.url) else { throw UpdateError.source }
        guard http.statusCode == 200 else { throw UpdateIssue(http: http) }
        if request.httpMethod == "HEAD" { return (Data(), http.url) }
        guard response.expectedContentLength <= limit else { throw UpdateError.archive }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw UpdateError.archive }
            data.append(byte)
        }
        return (data, http.url)
    }
}

@MainActor
final class MacUpdates: ObservableObject {
    static let releases = URL(string: UpdateCheck.latest)!
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    @Published private(set) var available: MacRelease?
    @Published private(set) var status = ""
    @Published private(set) var busy = false
    @Published private(set) var installing = false
    @Published var automatic: Bool {
        didSet {
            defaults.set(automatic, forKey: "automaticUpdates")
            checkIfDue()
        }
    }
    private let defaults: UserDefaults
    private var timer: AnyCancellable?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        automatic = defaults.bool(forKey: "automaticUpdates")
        timer = Timer.publish(every: 3600, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.checkIfDue() }
        checkIfDue()
    }

    private func checkIfDue() {
        let elapsed = Date().timeIntervalSince1970 - defaults.double(forKey: "lastUpdateCheck")
        if automatic && elapsed >= 86400 { check() }
    }

    func check() {
        guard !busy else { return }
        busy = true
        status = "正在检查…"
        defaults.set(Date().timeIntervalSince1970, forKey: "lastUpdateCheck")
        Task {
            defer { busy = false }
            do {
                let result = try await UpdateCheck.run(installed: version) { status = $0 }
                available = result.release
                status = available.map { "可更新至 Mac \($0.version)" } ?? "已是最新 Mac 版本"
                if !result.note.isEmpty { status += "\n" + result.note }
            } catch {
                available = nil
                status = UpdateIssue.describe(error).message
            }
        }
    }

    func install(sharing: @escaping () -> Bool) {
        guard !busy, let available, !sharing() else { return }
        busy = true
        installing = true
        status = "正在下载并验证安装包…"
        Task {
            defer { installing = false; busy = false }
            do {
                let current = Bundle.main.bundleURL, fm = FileManager.default
                guard current.pathExtension == "app",
                      current.resolvingSymlinksInPath().path == current.path,
                      let raw = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
                      let build = Int(raw) else { throw UpdateError.manual }
                let folder = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                        appropriateFor: current, create: true)
                var cleanup = true
                defer { if cleanup { try? fm.removeItem(at: folder) } }
                let candidate = try await available.prepare(in: folder, build: build)
                guard !sharing() else { throw UpdateError.sharing }
                try Self.swap(current, candidate)
                do {
                    let options = NSWorkspace.OpenConfiguration()
                    options.createsNewApplicationInstance = true
                    let launched = try await NSWorkspace.shared.openApplication(at: current, configuration: options)
                    guard launched.processIdentifier != getpid(), !launched.isTerminated else { throw UpdateError.manual }
                } catch {
                    // 原子交换后，暂存位置保存旧版。回滚受阻时保留原件。
                    do { try Self.swap(current, candidate) } catch { cleanup = false }
                    throw UpdateError.manual
                }
                try? fm.removeItem(at: folder)
                cleanup = false
                NSApplication.shared.terminate(nil)
            } catch {
                if error is URLError || error is UpdateIssue {
                    status = "下载失败，" + UpdateIssue.describe(error).message
                } else { status = (error as? UpdateError ?? .manual).rawValue }
            }
        }
    }

    static func swap(_ current: URL, _ candidate: URL) throws {
        guard renamex_np(current.path, candidate.path, UInt32(RENAME_SWAP)) == 0 else { throw UpdateError.manual }
    }
}
