import Foundation

// MARK: - 数据目录

enum AppPaths {
    static var support: URL {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first
            ?? URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("Barrel", isDirectory: true)
    }

    static var bottlesDir: URL {
        support.appendingPathComponent("bottles", isDirectory: true)
    }

    static var stateFile: URL {
        support.appendingPathComponent("state.json")
    }

    /// 运行时仓库：推荐把每套 Wine 解压成一个子目录放这里，
    /// 「重新扫描」会自动识别。CrossOver 系构建（WS12Wine/Sikarugir 等）
    /// 在 macOS 上跑 Steam 最稳，放这里最省心。
    static var runtimesDir: URL {
        support.appendingPathComponent("runtimes", isDirectory: true)
    }

    /// App 内置运行时（Barrel.app/Contents/Runtime/）。
    /// 随 DMG 分发，用户装完即用，零下载。
    static var bundledRuntimeDir: URL {
        URL(fileURLWithPath: Bundle.main.bundlePath + "/Contents/Runtime", isDirectory: true)
    }

    static func prepare() {
        let dirs = [support, bottlesDir, runtimesDir]
        for dir in dirs {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}
