import Foundation
import AppKit

// MARK: - 导出格式

enum ExportFormat: String, CaseIterable, Identifiable {
    case sevenZip
    case zip
    var id: String { rawValue }
    var title: String {
        switch self {
        case .sevenZip: return L("7z（更小，需内置 7zz）", "7z (smaller; uses bundled 7zz)")
        case .zip: return L("zip（系统自带，更通用）", "zip (built-in, universal)")
        }
    }
    var ext: String {
        switch self {
        case .sevenZip: return "7z"
        case .zip: return "zip"
        }
    }
}

// MARK: - 导出器：瓶子 / 整个应用+数据 → 7z 或 zip

enum Exporter {

    /// 7zz 二进制：优先 app 内置，再找系统 PATH
    static func sevenZipBinary() -> URL? {
        if let u = Bundle.main.url(forResource: "7zz", withExtension: nil),
           FileManager.default.isExecutableFile(atPath: u.path) {
            return u
        }
        for p in ["/opt/homebrew/bin/7zz", "/usr/local/bin/7zz", "/opt/homebrew/bin/7z", "/usr/local/bin/7z"] {
            if FileManager.default.isExecutableFile(atPath: p) {
                return URL(fileURLWithPath: p)
            }
        }
        return nil
    }

    /// 整个应用 + 数据的源路径
    static func appAndDataSources() -> [URL] {
        var srcs = [URL(fileURLWithPath: Bundle.main.bundlePath)]
        let data = AppPaths.support
        if FileManager.default.fileExists(atPath: data.path) {
            srcs.append(data)
        }
        return srcs
    }

    /// 建议的导出文件名
    static func suggestName(bottleName: String?, appAndData: Bool, format: ExportFormat) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = f.string(from: Date())
        if appAndData {
            return L("Barrel应用与数据-", "Barrel-app+data-") + stamp + "." + format.ext
        }
        let n = bottleName ?? "bottle"
        return L("Barrel-", "Barrel-") + n + "-" + stamp + "." + format.ext
    }

    /// 打包一个瓶子（cwd = bottlesDir，归档内是相对的瓶子目录名，便于恢复）
    static func archiveBottle(_ bottle: Bottle, dest: URL, format: ExportFormat) throws {
        let dir = bottle.prefixURL
        guard FileManager.default.fileExists(atPath: dir.path) else {
            throw BarrelError.message(L("瓶子目录不存在：", "Bottle directory missing: ") + dir.path)
        }
        let parent = dir.deletingLastPathComponent()
        let basename = bottle.directoryName
        try runArchive(cwd: parent, relativeArgs: [basename], dest: dest, format: format)
    }

    /// 打包整个应用 + 数据（绝对路径；恢复时解压到对应位置）
    static func archiveAppAndData(dest: URL, format: ExportFormat) throws {
        let srcs = appAndDataSources()
        if srcs.isEmpty {
            throw BarrelError.message(L("没有可导出的内容", "Nothing to export"))
        }
        try runArchive(cwd: nil, relativeArgs: srcs.map { $0.path }, dest: dest, format: format)
    }

    private static func runArchive(cwd: URL?, relativeArgs: [String], dest: URL, format: ExportFormat) throws {
        let fm = FileManager.default
        try? fm.removeItem(at: dest)
        let p = Process()
        let err = Pipe()
        p.standardError = err
        p.standardOutput = Pipe()
        switch format {
        case .zip:
            p.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            p.arguments = ["-r", "-y", "-q", dest.path] + relativeArgs
        case .sevenZip:
            guard let bin = sevenZipBinary() else {
                throw BarrelError.message(L("未找到 7zz，无法生成 7z，请改用 zip。", "7zz not found; use zip instead."))
            }
            p.executableURL = bin
            p.arguments = ["a", "-t7z", "-mx=3", "-y", dest.path] + relativeArgs
        }
        if let cwd = cwd { p.currentDirectoryURL = cwd }
        try p.run()
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            let data = err.fileHandleForReading.readDataToEndOfFile()
            let msg = String(data: data, encoding: .utf8) ?? ""
            throw BarrelError.message(L("打包失败（退出码 ", "Archive failed (exit ") + String(p.terminationStatus) + "): " + msg)
        }
    }
}
