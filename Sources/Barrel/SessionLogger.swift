import Foundation

// MARK: - 后台日志记录

/// 把日志在后台默默写进文件，用户什么都不用点。
///
/// 设计要点：
///
/// - 所有写入都走**同一条串行后台队列**：不阻塞界面（写盘在 utility 队列上），
///   也保证日志行和开始记录的顺序与发生顺序一致（FIFO）。
/// - 「新建瓶子」时会**新开一份日志文件**（rotate）。这样当前这份文件
///   恰好就是"从新建瓶子开始"的完整记录，导出时直接整个文件拷走即可，
///   不用在内存里再拼一遍。
/// - 历史日志文件保留在 logs 目录里不删（只裁剪过老的），需要翻旧账时可以去翻。
///
/// 文件位置：~/Library/Application Support/Barrel/logs/barrel-YYYYMMDD-HHmmss.log
final class SessionLogger {

    static let shared = SessionLogger()

    private let queue = DispatchQueue(label: "barrel.session-logger", qos: .utility)
    private var handle: FileHandle?
    private var url: URL?

    private let fileStampFormatter: DateFormatter
    private let lineStampFormatter: DateFormatter

    /// 日志文件最多保留多少份，超出后从最老的开始删
    private let maxLogFiles = 30

    private init() {
        fileStampFormatter = DateFormatter()
        fileStampFormatter.dateFormat = "yyyyMMdd-HHmmss"

        lineStampFormatter = DateFormatter()
        lineStampFormatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
    }

    /// 当前正在写入的日志文件路径；还没开始记录时为 nil
    var currentLogFile: URL? {
        queue.sync { url }
    }

    /// 开启一份新的日志文件。reason 会写进文件头，说明这份日志从哪个事件开始。
    func startSession(reason: String) {
        queue.async { [weak self] in
            self?.rotateLocked(reason: reason)
        }
    }

    /// 追加一行日志。任意线程都可以调，内部自己排队。
    func append(_ line: String) {
        queue.async { [weak self] in
            self?.appendLocked(line)
        }
    }

    /// 读取当前这份日志的全部内容（导出用）。没有在记录时返回 nil。
    func currentContent() -> String? {
        queue.sync {
            guard let url else { return nil }
            return try? String(contentsOf: url, encoding: .utf8)
        }
    }

    // MARK: 队列内实现（以下方法都只能在 queue 上跑）

    private func rotateLocked(reason: String) {
        closeLocked()

        let fm = FileManager.default
        let logsDir = AppPaths.support.appendingPathComponent("logs", isDirectory: true)
        try? fm.createDirectory(at: logsDir, withIntermediateDirectories: true)
        pruneOldLogs(in: logsDir, keep: maxLogFiles)

        let name = "barrel-" + fileStampFormatter.string(from: Date()) + ".log"
        let target = logsDir.appendingPathComponent(name)

        guard fm.createFile(atPath: target.path, contents: nil) else { return }
        guard let newHandle = try? FileHandle(forWritingTo: target) else { return }

        handle = newHandle
        url = target
        _ = try? newHandle.seekToEnd()

        // 文件头：说明这份日志的起点，排查问题时先看这里
        let header = [
            "════════ Barrel 后台日志 ════════",
            "开始时间：" + lineStampFormatter.string(from: Date()),
            "开始原因：" + reason,
            "日志目录：" + logsDir.path,
            "════════════════════════════════",
            ""
        ].joined(separator: "\n")
        appendLocked(header)
    }

    private func appendLocked(_ line: String) {
        guard let handle else { return }
        let data = Data((line + "\n").utf8)
        try? handle.write(contentsOf: data)
    }

    private func closeLocked() {
        guard let handle else { return }
        try? handle.close()
        self.handle = nil
        self.url = nil
    }

    /// 只保留最新 keep 份日志，老的删掉，免得目录无限膨胀。
    /// 正在写入的那份永远不会被删（它一定是最新创建的）。
    private func pruneOldLogs(in directory: URL, keep: Int) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return }

        let logs = names
            .filter { $0.hasPrefix("barrel-") && $0.hasSuffix(".log") }
            .map { directory.appendingPathComponent($0) }
            .sorted { ($0.lastPathComponent > $1.lastPathComponent) } // 文件名含时间戳，倒序即最新在前

        guard logs.count > keep else { return }
        for stale in logs.suffix(logs.count - keep) {
            try? fm.removeItem(at: stale)
        }
    }
}
