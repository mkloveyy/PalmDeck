import AppKit
import ScreenCaptureKit

// 安装包会受到 AppKit 激活策略影响。测试进程只展开 64 点的测试窗，不接管键盘或触发锁屏。
@main enum CurtainPanelTest {
    @MainActor static func main() async throws {
        if CommandLine.arguments.dropFirst().first == CurtainPanel.argument {
            _ = NSApplication.shared
            guard let screen = NSScreen.screens.first else { exit(1) }
            let area = screen.visibleFrame
            CurtainPanel.run(frames: [CGRect(x: area.minX + 8, y: area.minY + 8, width: 64, height: 64)])
        }

        guard CGPreflightScreenCaptureAccess() else {
            print("SKIP 未授权列举窗口，不请求系统权限")
            return
        }
        let task = Process(), commands = Pipe(), replies = Pipe()
        task.executableURL = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("CurtainTest.app/Contents/MacOS/PalmDeck")
        task.arguments = [CurtainPanel.argument]
        task.standardInput = commands
        task.standardOutput = replies
        try task.run()
        defer { if task.isRunning { task.terminate() } }
        let pid = task.processIdentifier
        func receive(_ expected: String) throws {
            let reader = replies.fileHandleForReading
            var fd = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
            guard poll(&fd, 1, 5000) > 0, reader.availableData == Data((expected + "\n").utf8)
            else { throw CocoaError(.fileReadUnknown) }
        }
        func panel() async throws -> SCWindow {
            let list = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            guard let window = list.windows.first(where: { $0.owningApplication?.processID == pid && $0.isOnScreen })
            else { throw CocoaError(.fileNoSuchFile) }
            return window
        }
        try receive("ready")
        try await Task.sleep(for: .milliseconds(100))
        let seed = try await panel()
        precondition(seed.frame.width <= 5 && seed.frame.height <= 5)
        try commands.fileHandleForWriting.write(contentsOf: Data([2]))
        try receive("shown")
        let shown = try await panel()
        precondition(shown.windowID == seed.windowID && shown.frame.size == CGSize(width: 64, height: 64))
        try commands.fileHandleForWriting.close()
        for _ in 0..<30 where task.isRunning { try await Task.sleep(for: .milliseconds(100)) }
        precondition(!task.isRunning && task.terminationStatus == 0)
        print("PASS .app 预备窗口可见、展开后窗口编号不变、关闭管道自动退出")
    }
}
