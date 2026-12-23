import Foundation
import AppKit

// MARK: - 游戏崩溃监控
//
// launchExe 启动游戏后调用 monitorGameProcess，后台用 DispatchSource
// 监控进程退出。崩溃（信号终止 / 非零退出码）时自动收集日志并弹窗。

extension AppModel {

    /// 后台监控游戏进程。进程退出时检查是否崩溃，
    /// 崩溃则收集日志并在主线程弹窗提示用户。
    func monitorGameProcess(pid: pid_t, gameName: String, logURL: URL, bottle: Bottle) {
        let queue = DispatchQueue.global(qos: .utility)
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)

        source.setEventHandler { [weak self] in
            guard let self else { return }

            var status: Int32 = 0
            waitpid(pid, &status, 0)

            let wasSignaled = (status & 0x7F) != 0
            let exitCode = (status >> 8) & 0xFF
            let crashed = wasSignaled || (exitCode != 0 && exitCode != 1)

            guard crashed else { return }

            let crashLog = self.collectCrashLogs(gameName: gameName, logURL: logURL, bottle: bottle)

            DispatchQueue.main.async {
                self.showCrashAlert(gameName: gameName, crashLog: crashLog, logURL: logURL)
            }
        }
        source.resume()
    }

    /// 收集崩溃日志：Wine 输出 + macOS 崩溃报告 + 关键错误行。
    private func collectCrashLogs(gameName: String, logURL: URL, bottle: Bottle) -> String {
        var sections: [String] = []

        // 1. Wine 运行日志尾部
        if let logText = try? String(contentsOf: logURL, encoding: .utf8) {
            let lines = logText.components(separatedBy: "\n")
            let tail = lines.suffix(80).joined(separator: "\n")
            sections.append("===== Wine 运行日志（尾部 80 行）=====\n" + tail)
        }

        // 2. macOS 崩溃报告（最近 2 分钟）
        let drDir = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Logs/DiagnosticReports")
        if let entries = try? FileManager.default.contentsOfDirectory(
            at: drDir, includingPropertiesForKeys: [.contentModificationDateKey]) {
            let cutoff = Date().addingTimeInterval(-120)
            let recent = entries.filter { url in
                guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey])
                    .contentModificationDate else { return false }
                return date > cutoff
            }
            for report in recent {
                if let text = try? String(contentsOf: report, encoding: .utf8) {
                    let summary = text.components(separatedBy: "\n").prefix(100)
                        .joined(separator: "\n")
                    sections.append("===== macOS 崩溃报告: " + report.lastPathComponent + " =====\n" + summary)
                }
            }
        }

        // 3. 关键错误行
        if let logText = try? String(contentsOf: logURL, encoding: .utf8) {
            let errorLines = logText.components(separatedBy: "\n")
                .filter { $0.contains("err:") || $0.contains("SIGSEGV")
                          || $0.contains("SIGABRT") || $0.contains("wine: ")
                          || $0.contains("Unhandled") }
            if !errorLines.isEmpty {
                sections.append("===== 关键错误行 =====\n" + errorLines.suffix(30).joined(separator: "\n"))
            }
        }

        return sections.joined(separator: "\n\n")
    }

    /// 弹窗提示游戏崩溃，附带日志摘要。
    private func showCrashAlert(gameName: String, crashLog: String, logURL: URL) {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.icon = NSImage(systemSymbolName: "exclamationmark.triangle",
                             accessibilityDescription: "Crash")
        alert.messageText = L("游戏崩溃了", "Game Crashed")
        alert.informativeText = L(gameName + " 意外退出。以下是崩溃日志摘要：",
                                   gameName + " exited unexpectedly. Crash log summary:")

        let preview = String(crashLog.prefix(2000))
        let scroll = NSTextView(frame: NSRect(x: 0, y: 0, width: 480, height: 200))
        scroll.string = preview
        scroll.isEditable = false
        scroll.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        scroll.backgroundColor = NSColor.textBackgroundColor
        let container = NSScrollView(frame: NSRect(x: 0, y: 0, width: 480, height: 200))
        container.documentView = scroll
        container.hasVerticalScroller = true
        alert.accessoryView = container

        alert.addButton(withTitle: L("查看完整日志", "View Full Log"))
        alert.addButton(withTitle: L("复制日志", "Copy Log"))
        alert.addButton(withTitle: L("关闭", "Close"))

        appendLog(L("⚠️ 游戏崩溃：", "⚠️ Game crashed: ") + gameName)

        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            NSWorkspace.shared.open(logURL)
        } else if response == .alertSecondButtonReturn {
            let board = NSPasteboard.general
            board.clearContents()
            board.setString(crashLog, forType: .string)
            appendLog(L("崩溃日志已复制到剪贴板", "Crash log copied to clipboard"))
        }
    }
}
