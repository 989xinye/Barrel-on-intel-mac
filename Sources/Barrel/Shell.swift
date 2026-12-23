import Foundation

// MARK: - 子进程执行

struct ShellResult {
    var status: Int32
    var output: String
}

enum ShellError: LocalizedError {
    case launchFailed(String)
    case timedOut

    var errorDescription: String? {
        switch self {
        case .launchFailed(let m):
            return L("无法启动进程：\(m)", "Cannot start process: \(m)")
        case .timedOut:
            return L("操作超时", "Operation timed out")
        }
    }
}

enum Shell {
    /// 运行一个可执行文件并等待结束。
    ///
    /// 输出重定向到临时文件而不是管道：管道必须在子进程结束前被读空，
    /// 否则缓冲区写满会让子进程卡死、父进程也卡在 waitUntilExit 上。
    /// 用临时文件就没有这个死锁问题，也不需要额外线程。
    /// 退出码非 0 不抛错（很多探测命令靠非 0 表达"没有"），
    /// 只有启动失败和超时才抛。
    static func run(_ executable: String,
                    arguments: [String],
                    environment: [String: String]?,
                    timeout: TimeInterval,
                    onStdoutChunk: ((String) -> Void)? = nil,
                    onStderrChunk: ((String) -> Void)? = nil) throws -> ShellResult {
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw ShellError.launchFailed(L("文件不存在或不可执行：\(executable)", "File missing or not executable: \(executable)"))
        }

        let token = UUID().uuidString
        let outURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("barrel-\(token).out")
        let errURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("barrel-\(token).err")

        // 预创建文件；返回值是 Bool，不用时要显式丢弃
        _ = FileManager.default.createFile(atPath: outURL.path, contents: nil)
        _ = FileManager.default.createFile(atPath: errURL.path, contents: nil)

        defer {
            try? FileManager.default.removeItem(at: outURL)
            try? FileManager.default.removeItem(at: errURL)
        }

        guard let outHandle = try? FileHandle(forWritingTo: outURL),
              let errHandle = try? FileHandle(forWritingTo: errURL) else {
            throw ShellError.launchFailed(L("无法创建临时输出文件", "Cannot create temp output file"))
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = outHandle
        process.standardError = errHandle

        if let environment {
            var merged = ProcessInfo.processInfo.environment
            for (key, value) in environment {
                merged[key] = value
            }
            process.environment = merged
        }

        do {
            try process.run()
        } catch {
            try? outHandle.close()
            try? errHandle.close()
            throw ShellError.launchFailed(error.localizedDescription)
        }

        let deadline = Date().addingTimeInterval(timeout)
        var lastOutSize: Int = 0
        var lastErrSize: Int = 0
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
            // 输出增量回调：读临时文件新增的字节，
            // 给 curl 这类需要解析进度输出的调用方用
            if let onStdoutChunk {
                lastOutSize = readNewChunk(from: outURL, offset: lastOutSize, callback: onStdoutChunk)
            }
            if let onStderrChunk {
                lastErrSize = readNewChunk(from: errURL, offset: lastErrSize, callback: onStderrChunk)
            }
        }

        if process.isRunning {
            process.terminate()
            try? outHandle.close()
            try? errHandle.close()
            throw ShellError.timedOut
        }

        process.waitUntilExit()
        try? outHandle.close()
        try? errHandle.close()

        // 进程退出后把残余输出也吐给回调，保证进度条能走到 100%
        if let onStdoutChunk {
            _ = readNewChunk(from: outURL, offset: lastOutSize, callback: onStdoutChunk)
        }
        if let onStderrChunk {
            _ = readNewChunk(from: errURL, offset: lastErrSize, callback: onStderrChunk)
        }

        let outText = (try? String(contentsOf: outURL, encoding: .utf8)) ?? ""
        let errText = (try? String(contentsOf: errURL, encoding: .utf8)) ?? ""
        let combined = outText + errText

        return ShellResult(status: process.terminationStatus,
                           output: combined.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// 读取文件从 `offset` 起的新增内容并回调，返回新的文件大小（作为下一次的 offset）。
    private static func readNewChunk(from url: URL,
                                     offset: Int,
                                     callback: (String) -> Void) -> Int {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int, size > offset else {
            return offset
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return offset }
        defer { try? handle.close() }
        _ = try? handle.seek(toOffset: UInt64(offset))
        let data = handle.readData(ofLength: size - offset)
        if !data.isEmpty, let text = String(data: data, encoding: .utf8) {
            callback(text)
        }
        return size
    }

    /// 启动一个程序后立刻返回，不等它结束。
    ///
    /// 用在「运行本地 exe」这类场景：Steam 安装向导是带界面的，
    /// 用户不点完就不会退出。若在这里等待，界面会一直卡住到超时，
    /// 然后被我 terminate 掉——等于装不成。所以必须先放它独立跑。
    ///
    /// `logURL` 不为空时，把子进程的 stdout/stderr 追加写到这个文件里。
    /// 黑屏时用户看不到任何报错，只能靠这份日志定位
    /// （winemetal.dll 缺失、CEF 退出码、d3d11 创建失败都会打在这里）。
    @discardableResult
    static func launchDetached(_ executable: String,
                               arguments: [String],
                               environment: [String: String]?,
                               logURL: URL? = nil,
                               workingDirectory: String? = nil) throws -> pid_t {
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw ShellError.launchFailed(L("文件不存在或不可执行：\(executable)", "File missing or not executable: \(executable)"))
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        // 设置工作目录：选择文件夹运行时，把 cwd 指到程序所在目录，
        // 这样 Wine 解析的 Windows 工作目录就是该文件夹——程序能找到
        // 同目录下的 DLL 依赖、资源文件、配置等，不靠单独 exe 裸跑。
        if let workingDirectory,
           FileManager.default.fileExists(atPath: workingDirectory) {
            process.currentDirectoryURL = URL(fileURLWithPath: workingDirectory)
        }

        var logPath: String? = nil

        if let logURL {
            // 每次启动另起一段，方便对照不同参数的效果
            if !FileManager.default.fileExists(atPath: logURL.path) {
                _ = FileManager.default.createFile(atPath: logURL.path, contents: nil)
            }
            if let handle = try? FileHandle(forWritingTo: logURL) {
                let stamp = DateFormatter.localizedString(from: Date(),
                                                          dateStyle: .medium,
                                                          timeStyle: .medium)
                let lineBreak = "\n"
                let header = lineBreak + lineBreak + "===== " + stamp + "  "
                    + arguments.joined(separator: " ") + " =====" + lineBreak
                handle.seekToEndOfFile()
                if let data = header.data(using: .utf8) {
                    handle.write(data)
                }
                process.standardOutput = handle
                process.standardError = handle
            }
            logPath = logURL.path
        }

        if let environment {
            var merged = ProcessInfo.processInfo.environment
            for (key, value) in environment {
                merged[key] = value
            }
            process.environment = merged
        }

        do {
            try process.run()
        } catch {
            throw ShellError.launchFailed(error.localizedDescription)
        }

        return process.processIdentifier
    }
}
