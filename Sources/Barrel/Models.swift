import Foundation

// MARK: - 错误

enum BarrelError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let m):
            return m
        }
    }
}

// MARK: - 图形后端

// Codable 必须显式声明：Bottle 里存了这个属性，Swift 自动合成的
// Codable 要求成员类型本身也符合 Codable，漏写会直接编译失败。
enum GraphicsBackend: String, Codable, CaseIterable, Identifiable {
    case auto
    case dxmt
    case dxvk
    case wined3d
    case vkd3d

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto:
            return L("自动（不强制，最稳）", "Auto (no override, safest)")
        case .dxmt:
            return L("DXMT（需已安装）", "DXMT (must be installed)")
        case .dxvk:
            return L("DXVK（已内置）", "DXVK (bundled)")
        case .wined3d:
            return "WineD3D"
        case .vkd3d:
            return L("vkd3d（D3D12）", "vkd3d (D3D12)")
        }
    }

    var detail: String {
        switch self {
        case .auto:
            return L("不写任何 DLL 覆盖，交给 Wine 自己决定。装了 DXMT/DXVK 的运行时也能用，没装也不会崩。新瓶子建议先用这个。",
                     "No DLL overrides — Wine decides. Works with runtimes that have DXMT/DXVK and won't break without them. Recommended for new bottles.")
        case .dxmt:
            return L("把 Direct3D 翻译成 Metal，Apple Silicon 上最快。前提是这套 Wine 里真的带了 DXMT（有 winemetal.dll）。",
                     "Translates Direct3D to Metal — fastest on Apple Silicon. Requires DXMT (winemetal.dll) in this Wine.")
        case .dxvk:
            return L("先翻译成 Vulkan 再经 MoltenVK 到 Metal，兼容性广。DXVK 已随 App 内置，MoltenVK 由 Wine 运行时提供。",
                     "Translates to Vulkan, then MoltenVK to Metal. Broad compatibility; DXVK ships with the app and MoltenVK comes with the Wine runtime.")
        case .wined3d:
            return L("Wine 自带实现，走 OpenGL，最保守也最慢。",
                     "Wine's built-in OpenGL path — most conservative and slowest.")
        case .vkd3d:
            return L("Direct3D 12 经 vkd3d 翻译成 Vulkan，再经 MoltenVK 到 Metal。Wine 内置的 vkd3d 即可用；放入原生 vkd3d-proton（d3d12/d3d12core/dxgi.dll）时会优先采用。",
                     "Direct3D 12 via vkd3d to Vulkan, then MoltenVK to Metal. Wine's built-in vkd3d works; drop in native vkd3d-proton (d3d12/d3d12core/dxgi.dll) and it is preferred.")
        }
    }

    /// 需要写进 WINEDLLOVERRIDES 的内容；自动/WineD3D 都是默认行为，返回 nil。
    var dllOverrides: String? {
        switch self {
        case .auto, .wined3d:
            return nil
        case .dxmt:
            return "d3d11,d3d10core,dxgi=n,b"
        case .dxvk:
            return "d3d11,d3d10core,dxgi,d3d9=n,b"
        case .vkd3d:
            return "d3d12,d3d12core,dxgi=n,b"
        }
    }

    /// 该后端是否依赖运行时里额外安装的组件
    var requiresExtraComponent: Bool {
        switch self {
        case .auto, .wined3d:
            return false
        case .dxmt:
            return true
        case .dxvk, .vkd3d:
            return false
        }
    }
}

// MARK: - Steam 界面渲染模式

/// Steam 客户端界面不是原生控件画的，是 steamwebhelper.exe（内嵌 Chromium/CEF）渲染的。
/// 在 Wine 下黑屏有三层成因，本枚举就是三层兜底：
///
/// 1. 环境变量缺失（CEF 沙箱、locale）——由 steamEnvironment() 统一注入；
/// 2. CEF 的 GPU 合成需要 GLES 3.0，而 Wine 的实现只给到 2.0，
///    GPU 进程会反复崩溃（实测 exit_code c0000005）——默认档直接关掉
///    GPU 合成，界面由 CPU 绘制；
/// 3. Steam 的登录认证轮询默认走 UDP，Wine 下 UDP 经常完全不通
///    （日志表现为 Transport Error 2）——所有模式都带 -tcp 强制走 TCP。
enum SteamRenderMode: String, Codable, CaseIterable, Identifiable {
    // 声明顺序即界面顺序：第一档就是推荐默认档
    case noGpu
    case envFix
    case legacyUi

    var id: String { rawValue }

    var title: String {
        switch self {
        case .noGpu:
            return L("标准修复（推荐）", "Standard fix (recommended)")
        case .envFix:
            return L("保留 CEF 的 GPU 合成（实验）", "Keep CEF GPU compositing (experimental)")
        case .legacyUi:
            return L("退回旧版界面（禁用 CEF）", "Legacy UI (CEF disabled)")
        }
    }

    var detail: String {
        switch self {
        case .noGpu:
            return L("环境变量修复 + 强制 TCP + 关闭 CEF 的 GPU 合成。Wine 的图形栈给不了 CEF 要的 GLES 3.0，GPU 合成进程会反复崩溃退出——关掉后由 CPU 绘制界面，实测这一档最稳，新瓶子默认就是它。",
                     "Env fixes + forced TCP + CEF GPU compositing off. Wine's graphics stack can't provide the GLES 3.0 CEF wants, so the compositor keeps crashing — with it off the UI is drawn on the CPU. Measured as the most stable option, and the default for new bottles.")
        case .envFix:
            return L("环境变量修复 + 强制 TCP，保留 GPU 合成。如果你这套运行时的图形栈足够新（带 DXMT/DXVK），界面动画会更流畅；黑屏就退回上一档。",
                     "Env fixes + forced TCP, GPU compositing kept. If your runtime's graphics stack is new enough (with DXMT/DXVK) the UI animates more smoothly; fall back a step if you get a black screen.")
        case .legacyUi:
            return L("彻底禁用 steamwebhelper，退回 2023 年前的老界面。新版登录可能依赖 CEF，只在前面都无效时试。",
                     "Fully disables steamwebhelper and falls back to the pre-2023 UI. New sign-in may depend on CEF, so try this only if the others fail.")
        }
    }

    /// `-no-cef-sandbox` 与 `-tcp` 是每一档都必须带的：
    /// 前者因为 Wine 提供不了 Chromium 需要的 Windows 进程模型，
    /// CEF 沙箱起不来 → steamwebhelper.exe 立刻退出 → 黑窗口
    /// （光靠环境变量在部分 Steam 版本上不生效，命令行参数才是硬保险）；
    /// 后者因为 Wine 下 UDP 经常完全不通，Steam 的登录认证轮询
    /// 会一直失败（Transport Error 2）。
    var launchArguments: [String] {
        switch self {
        case .noGpu:
            return ["-no-cef-sandbox", "-tcp", "-cef-disable-gpu", "-cef-disable-gpu-compositing"]
        case .envFix:
            return ["-no-cef-sandbox", "-tcp"]
        case .legacyUi:
            return ["-no-cef-sandbox", "-tcp", "-no-browser", "-cef-disable-gpu"]
        }
    }
}

// MARK: - 瓶子（一个独立的 Windows 环境）

struct Bottle: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    var directoryName: String
    var graphics: GraphicsBackend = .auto
    var windowsVersion: String = "win10"

    // 这两个字段设成可选，是为了兼容旧版本的 state.json：
    // Swift 自动合成的解码器对"缺失的非可选字段"会直接抛错，
    // 那样老用户的瓶子列表会整个读不出来。可选类型缺 key 就是 nil，不报错。
    var renderMode: SteamRenderMode? = nil
    var fontsInstalled: Bool? = nil
    /// Metal 性能 HUD：nil 默认关；true = 显示苹果右上角 FPS/GPU 浮层
    var metalHud: Bool? = nil

    var prefixURL: URL {
        AppPaths.bottlesDir.appendingPathComponent(directoryName, isDirectory: true)
    }

    var effectiveRenderMode: SteamRenderMode {
        // 默认档 = 实测最稳的组合（环境变量 + 强制 TCP + 免 GPU 合成）。
        // 存量瓶子没写过 renderMode 的，会自动落到这个默认档。
        return renderMode ?? SteamRenderMode.noGpu
    }

    var hasFonts: Bool {
        return fontsInstalled ?? false
    }

    /// Steam 客户端是否已经装进这个瓶子
    var steamInstalled: Bool {
        let exe = prefixURL
            .appendingPathComponent("drive_c", isDirectory: true)
            .appendingPathComponent("Program Files (x86)", isDirectory: true)
            .appendingPathComponent("Steam", isDirectory: true)
            .appendingPathComponent("steam.exe")
        return FileManager.default.fileExists(atPath: exe.path)
    }

    var steamExeURL: URL {
        return prefixURL
            .appendingPathComponent("drive_c", isDirectory: true)
            .appendingPathComponent("Program Files (x86)", isDirectory: true)
            .appendingPathComponent("Steam", isDirectory: true)
            .appendingPathComponent("steam.exe")
    }
}

// MARK: - Wine 运行时

struct WineRuntime: Identifiable, Hashable {
    var rootPath: URL
    var winePath: URL
    /// 随 App 内置的运行时（开箱即用，无需用户自备）
    var isBundled: Bool = false
    /// 测试版运行时：装了 DXMT（D3D11 → Metal 直连），能把 D3D feature level
    /// 从 wine 自带的 9_3 提到 11_1——Unity 等要求 10.0+ 的游戏不再闪退。
    /// 代价是图形栈被替换，个别程序可能不兼容，所以界面上标「测试版」。
    var isExperimental: Bool = false

    var id: String { rootPath.path }

    var name: String { rootPath.lastPathComponent }

    /// wineserver 通常和 wine 在同一个 bin 目录。
    /// 用它来清掉残留进程——黑屏的常见诱因之一就是上次没退干净的 steamwebhelper。
    var wineserverPath: URL {
        return winePath.deletingLastPathComponent().appendingPathComponent("wineserver")
    }

    var version: String {
        let result = try? Shell.run(winePath.path, arguments: ["--version"], environment: nil, timeout: 10)
        let text = result?.output.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? "未知版本" : text
    }
}
