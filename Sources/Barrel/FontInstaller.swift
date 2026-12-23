import Foundation

// MARK: - 中文字体安装
//
// 这一块是「Steam 装不了 / 界面全是 □□□□」的修复。
//
// 现象和成因要分清：
//   · 界面出现 □□□□（方块）——Win32 原生控件按字体名 Tahoma / MS Shell Dlg 要字形，
//     Wine 的默认字体不含中文，而 **FontLink\SystemLink 没配置**，所以不会回退到中文字体。
//   · 整窗纯黑——那是 CEF 的问题，跟字体无关，见 AppModel.steamEnvironment。
//
// 所以修复要做三层，只做第一层是不够的（我上一版就只做了第一层的近亲）：
//   1. 把中文字体文件复制进 drive_c/windows/Fonts
//   2. 在 FontLink\SystemLink 建立「拉丁字体 → 中文字体」的回退链
//   3. 在 FontSubstitutes 把 MS Shell Dlg 等替换成中文字体
enum FontInstaller {

    /// 一个字体候选：文件路径 + 它在系统里注册的字体家族名。
    /// 家族名要单独写出来，因为 FontLink / FontSubstitutes 里填的是字体名而不是文件名，
    /// 而 .ttc 文件里可能打包了好几个字重，从文件名猜不出来。
    struct Candidate {
        let path: String
        let family: String
    }

    /// macOS 上可能存在的字体，按优先级排。只取 .ttf/.ttc，Wine 认这两种。
    static let candidates: [Candidate] = [
        Candidate(path: "/System/Library/Fonts/Hiragino Sans GB.ttc",
                  family: "Hiragino Sans GB"),
        Candidate(path: "/System/Library/Fonts/STHeiti Medium.ttc",
                  family: "Heiti SC"),
        Candidate(path: "/System/Library/Fonts/STHeiti Light.ttc",
                  family: "Heiti SC"),
        Candidate(path: "/System/Library/Fonts/PingFang.ttc",
                  family: "PingFang SC"),
        Candidate(path: "/System/Library/Fonts/Supplemental/Songti.ttc",
                  family: "Songti SC"),
        Candidate(path: "/System/Library/Fonts/Supplemental/Arial Unicode.ttf",
                  family: "Arial Unicode MS"),
        Candidate(path: "/Library/Fonts/Arial Unicode.ttf",
                  family: "Arial Unicode MS")
    ]

    /// Windows 程序最爱按这些名字要字体。要全部挂上回退链，否则漏一个就漏一片方块。
    static let latinFonts: [String] = [
        "Tahoma",
        "Tahoma Bold",
        "Arial",
        "Arial Black",
        "Lucida Sans Unicode",
        "Microsoft Sans Serif",
        "MS Sans Serif",
        "Segoe UI",
        "Verdana",
        "Trebuchet MS",
        "Times New Roman",
        "Courier New"
    ]

    /// 系统级替换项。这是原生控件（按钮、菜单、消息框）真正走的入口。
    static let shellSubstitutes: [String] = [
        "MS Shell Dlg",
        "MS Shell Dlg 2",
        "Microsoft YaHei",
        "Microsoft YaHei UI",
        "SimSun",
        "NSimSun",
        "SimHei"
    ]

    /// Windows 程序（尤其 Steam 的界面进程 steamwebhelper/Chromium）按这些
    /// **标准字体家族名**直接要字体——走的是 DirectWrite，不看 FontLink
    /// 也不看 FontSubstitutes。瓶子里没有叫这些名字的字体时，DirectWrite
    /// 拿不到字体就整段文字都不画：英文中文全部消失，只剩纯色按钮/空白。
    ///
    /// 修法：把中文字体文件同时按这些名字注册进 Fonts 注册表（别名注册），
    /// 这样无论程序要哪个标准名，DirectWrite 都能拿到一份真正可渲染的字体。
    static let standardFamilies: [String] = [
        "Arial",
        "Arial Black",
        "Tahoma",
        "Segoe UI",
        "Verdana",
        "Trebuchet MS",
        "Times New Roman",
        "Courier New",
        "Microsoft Sans Serif",
        "Lucida Sans Unicode",
        "Georgia",
        "Impact",
        "Palatino Linotype",
        "Calibri",
        "Cambria",
        "Candara"
    ]

    struct Outcome {
        var copied: [String]
        var family: String
        var systemLinkCount: Int
        var substituteCount: Int
        var aliasCount: Int
    }

    /// 把字体装进指定前缀。
    /// - Parameters:
    ///   - prefix: 瓶子的 WINEPREFIX
    ///   - wine: wine 可执行文件
    ///   - environment: 已经带好 WINEPREFIX 的环境变量
    static func install(prefix: URL,
                        wine: String,
                        environment: [String: String]) throws -> Outcome {

        let fontsDir = prefix
            .appendingPathComponent("drive_c", isDirectory: true)
            .appendingPathComponent("windows", isDirectory: true)
            .appendingPathComponent("Fonts", isDirectory: true)

        try? FileManager.default.createDirectory(at: fontsDir,
                                                 withIntermediateDirectories: true)

        // ---- 第 1 层：复制字体文件 ----
        var copied: [String] = []
        var firstFamily = ""
        let fm = FileManager.default

        for candidate in candidates {
            guard fm.fileExists(atPath: candidate.path) else { continue }
            let name = (candidate.path as NSString).lastPathComponent
            let target = fontsDir.appendingPathComponent(name)

            if !fm.fileExists(atPath: target.path) {
                do {
                    try fm.copyItem(atPath: candidate.path, toPath: target.path)
                } catch {
                    // 单个字体拷不动不影响整体，继续试下一个
                    continue
                }
            }
            if !copied.contains(name) {
                copied.append(name)
            }
            if firstFamily.isEmpty {
                firstFamily = candidate.family
            }
        }

        if copied.isEmpty || firstFamily.isEmpty {
            throw BarrelError.message(L("没能在系统里找到可用的中文字体。请确认 /System/Library/Fonts 下存在 Hiragino Sans GB.ttc、Songti.ttc 或 PingFang.ttc。",
                                            "No usable CJK font found on this system. Check that Hiragino Sans GB.ttc, Songti.ttc or PingFang.ttc exists under /System/Library/Fonts."))
        }

        // ---- 第 2 层：FontLink\SystemLink ----
        // 这是修方块的**关键**。之前只写 HKCU\Software\Wine\Fonts\Replacements
        // 是不够的：那个键只影响 Wine 自己的字体选择路径，原生 Win32 控件走的是
        // Windows 的 FontLink 机制，没配就永远拿不到中文字形。
        //
        // 值类型必须是 REG_MULTI_SZ。这里只放一条 "文件名.ttc"，
        // 单条不需要分隔符，避开了多字符串命令行拼 \0 的坑。
        var systemLinkCount = 0
        let systemLinkKey = "HKLM\\Software\\Microsoft\\Windows NT\\CurrentVersion\\FontLink\\SystemLink"
        for latin in latinFonts {
            let result = try? Shell.run(wine,
                                        arguments: ["reg", "add", systemLinkKey,
                                                    "/v", latin,
                                                    "/t", "REG_MULTI_SZ",
                                                    "/d", copied[0],
                                                    "/f"],
                                        environment: environment,
                                        timeout: 30)
            if let result, result.status == 0 {
                systemLinkCount += 1
            }
        }

        // ---- 第 3 层：FontSubstitutes ----
        // MS Shell Dlg / MS Shell Dlg 2 是对话框模板里的默认字体名。
        // Steam 安装器那个 "□□□□ Steam..." 进度框就是用它画的。
        var substituteCount = 0
        let substituteKey = "HKLM\\Software\\Microsoft\\Windows NT\\CurrentVersion\\FontSubstitutes"
        for name in shellSubstitutes {
            let result = try? Shell.run(wine,
                                        arguments: ["reg", "add", substituteKey,
                                                    "/v", name,
                                                    "/t", "REG_SZ",
                                                    "/d", firstFamily,
                                                    "/f"],
                                        environment: environment,
                                        timeout: 30)
            if let result, result.status == 0 {
                substituteCount += 1
            }
        }

        // ---- 补充：Wine 自己的替换表 ----
        // 多层备份，不同 Wine 版本读的键不完全一样。
        let wineKey = "HKCU\\Software\\Wine\\Fonts\\Replacements"
        for name in shellSubstitutes {
            _ = try? Shell.run(wine,
                               arguments: ["reg", "add", wineKey,
                                           "/v", name,
                                           "/t", "REG_SZ",
                                           "/d", firstFamily,
                                           "/f"],
                               environment: environment,
                               timeout: 30)
        }

        // ---- 补充：让 Wine 在字体库里正式登记这些文件 ----
        let fontsKey = "HKLM\\Software\\Microsoft\\Windows NT\\CurrentVersion\\Fonts"
        for name in copied {
            let familyKey = ((name as NSString).deletingPathExtension) as String
            _ = try? Shell.run(wine,
                               arguments: ["reg", "add", fontsKey,
                                           "/v", familyKey + " (TrueType)",
                                           "/t", "REG_SZ",
                                           "/d", name,
                                           "/f"],
                               environment: environment,
                               timeout: 30)
        }

        // ---- 第 4 层：标准字体名别名注册（Steam 界面文字的命门） ----
        // Steam 界面由 Chromium(DirectWrite) 绘制，它按 Arial / Segoe UI 这些
        // 标准名要字体：上面对 Fonts 表只登记了字体文件自己的家族名
        // （Hiragino Sans GB），DirectWrite 一个都对不上，结果就是
        // 英文中文全部不渲染（纯蓝按钮、空白标签）。
        // 这里把第一个中文字体文件按每个标准名再注册一遍——程序要哪个名字
        // 都能拿到真正可画的字体。数据用 copied[0]（复制成功的第一个文件）。
        let aliasFile = copied[0]
        var aliasCount = 0
        for family in standardFamilies {
            let result = try? Shell.run(wine,
                                        arguments: ["reg", "add", fontsKey,
                                                    "/v", family + " (TrueType)",
                                                    "/t", "REG_SZ",
                                                    "/d", aliasFile,
                                                    "/f"],
                                        environment: environment,
                                        timeout: 30)
            if let result, result.status == 0 {
                aliasCount += 1
            }
        }

        return Outcome(copied: copied,
                       family: firstFamily,
                       systemLinkCount: systemLinkCount,
                       substituteCount: substituteCount,
                       aliasCount: aliasCount)
    }
}
