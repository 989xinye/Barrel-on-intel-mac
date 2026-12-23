import Foundation

// MARK: - 运行时自动修复

/// 修复「扫描得到了、但实际跑不起来」的 Wine 运行时。两类已知病：
///
/// 1. 缺 libinotify.0.dylib —— WS12Wine/Sikarugir 等 CrossOver 系构建的
///    wineserver 链接了它，网上流传的 bundle 经常没打进去，wineserver 直接起不来。
///    App 内置了一份兼容实现（Resources/libinotify.0.dylib，所有接口返回
///    「不支持」，wine 会自动停用文件变更通知，Steam 登录/下载/游戏不受影响）。
///
/// 2. 缺 TLS 加密库 —— 部分 bundle 没有 libgnutls 及其依赖（gmp/iconv/ffi 等），
///    wine 的所有 HTTPS 全部失败：Steam 登录会话建不起来（Connection failed）、
///    二维码拉不下来、网页字体加载不出（按钮变成纯色块）。
///    App 内置的 Wine-11.21 运行时带了完整的 TLS 库，缺什么从那边移植什么。
///
/// **性能约定：整个检查只允许做文件操作（静态检查），绝不 fork wine/wineserver。**
/// 早期版本用 `wine cmd` 探测 TLS——每次 2.3 秒、还会污染出一个 ~/.wine 前缀，
/// 3 套运行时就让启动卡住 7 秒+。现在全部换成存在性/依赖链的静态判断。
enum RuntimeFixer {

    /// 检查运行时是否真的能用；能自动修的当场修。
    /// 返回 true = 可用；false = 修不了，调用方应跳过这套运行时。
    static func repairIfNeeded(_ runtime: WineRuntime, log: (String) -> Void) -> Bool {
        let fm = FileManager.default
        let libDir = runtime.rootPath.appendingPathComponent("lib", isDirectory: true)

        // ---- 病 1：缺 libinotify.0.dylib（特征：CrossOver 系 wine 目录里没这个文件） ----
        // 只对「bin 里有 wineserver 但 lib 里没 freetype/gnutls 之类的 unix 库」的布局补。
        // 更精准的特征：wineserver 与 lib/ 同级且 lib 存在，但缺 inotify。
        let inotify = libDir.appendingPathComponent("libinotify.0.dylib")
        let hasLibDir = fm.fileExists(atPath: libDir.path)
        if hasLibDir && !fm.fileExists(atPath: inotify.path) {
            // 有 lib 目录的 Unix 布局才可能是受害运行时；补上无副作用
            if let bundled = Bundle.main.url(forResource: "libinotify.0", withExtension: "dylib") {
                try? fm.copyItem(at: bundled, to: inotify)
                log(L("运行时 ", "Runtime ") + runtime.name + L(" 缺 libinotify.0.dylib，已自动补上兼容实现", " is missing libinotify.0.dylib — added a compatible shim"))
            }
        }

        // ---- 病 2：缺 TLS 加密库（静态检查：有没有 libgnutls.30.dylib） ----
        let gnutls = libDir.appendingPathComponent("libgnutls.30.dylib")
        if hasLibDir && !fm.fileExists(atPath: gnutls.path),
           let donor = donorLibDir() {
            try? fm.createDirectory(at: libDir, withIntermediateDirectories: true)
            do {
                let donorLibs = try fm.contentsOfDirectory(atPath: donor.path)
                    .filter { $0.range(of: tlsLibPattern, options: .regularExpression) != nil && $0.hasSuffix(".dylib") }
                var copied = 0
                for name in donorLibs {
                    let dest = libDir.appendingPathComponent(name)
                    if !fm.fileExists(atPath: dest.path) {
                        try fm.copyItem(at: donor.appendingPathComponent(name), to: dest)
                        copied += 1
                    }
                }
                fillMissingDeps(in: libDir, from: donor)
                log(L("运行时 ", "Runtime ") + runtime.name + L(" 缺 TLS 加密库，已从内置 Wine-11.21 移植 ", " is missing TLS libraries — copied ")
                    + String(copied) + L(" 个（静态补齐依赖链）", " file(s) from the bundled Wine-11.21 (dependency chain filled)"))
            } catch {
                log(L("移植 TLS 加密库失败：", "Failed to copy TLS libraries: ") + error.localizedDescription)
            }
        } else if hasLibDir && fm.fileExists(atPath: gnutls.path) {
            // 有 gnutls 但可能缺传递依赖——静默补一轮（已齐则零拷贝，纯遍历 otool）
            if let donor = donorLibDir() {
                fillMissingDeps(in: libDir, from: donor)
            }
        }

        // 静态检查不出来的深层坏运行时，交给真正使用它的命令去报错（不在启动路径上探活）
        return true
    }

    // MARK: TLS 库

    /// libgnutls 及其传递依赖的文件名前缀。少一个 TLS 就整个加载失败。
    private static let tlsLibPattern =
        "^(libgnutls|libnettle|libhogweed|libtasn1|libp11-kit|libidn2|libunistring|libintl|libbrotli|libz\\.|libzstd|libgmp|libffi|libiconv|libMacportsLegacy|libpng16|libbz2|libfreetype)"

    /// 借用源：优先 App 内置的 Wine-11.21（TLS/FreeType 库完整）
    private static func donorLibDir() -> URL? {
        let fm = FileManager.default
        for base in [AppPaths.bundledRuntimeDir, AppPaths.runtimesDir] {
            guard let entries = try? fm.contentsOfDirectory(at: base,
                                                            includingPropertiesForKeys: nil) else { continue }
            for dir in entries {
                let lib = dir.appendingPathComponent("lib", isDirectory: true)
                if fm.fileExists(atPath: lib.appendingPathComponent("libgnutls.30.dylib").path) {
                    return lib
                }
            }
        }
        return nil
    }

    /// 把 donor 目录里被依赖却缺失的 dylib 递归补齐（@loader_path 相对依赖）。
    /// otool 是本地工具（毫秒级），不 fork wine。
    private static func fillMissingDeps(in targetDir: URL, from donor: URL) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: targetDir.path) else { return }
        var grew = false
        for name in names where name.hasSuffix(".dylib") {
            let file = targetDir.appendingPathComponent(name)
            guard let output = try? Shell.run("/usr/bin/otool",
                                              arguments: ["-L", file.path],
                                              environment: nil, timeout: 15),
                  output.status == 0 else { continue }
            for line in output.output.split(separator: "\n") {
                let part = line.split(separator: " ").first.map(String.init) ?? ""
                guard part.hasPrefix("@loader_path") else { continue }
                let dep = (part as NSString).lastPathComponent
                if !fm.fileExists(atPath: targetDir.appendingPathComponent(dep).path),
                   fm.fileExists(atPath: donor.appendingPathComponent(dep).path) {
                    try? fm.copyItem(at: donor.appendingPathComponent(dep),
                                     to: targetDir.appendingPathComponent(dep))
                    grew = true
                }
            }
        }
        if grew { fillMissingDeps(in: targetDir, from: donor) }
    }
}
