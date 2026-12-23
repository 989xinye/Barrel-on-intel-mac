import Foundation

// MARK: - 硬件性能档位
//
// Apple Silicon 从 M1 到 M4，性能差距很大：
//   M1 Air 8GB（7 核 GPU）跑液态玻璃会吃力，而 M4 Max（40 核 GPU）绰绰有余。
//   首次启动扫描硬件后，按档位自动决定该开什么效果、用什么渲染策略，
//   确保任何 M 系列芯片都能流畅运行，而不是只在高配机器上好用。

enum PerformanceTier: String, Codable {
    /// M* Max / Ultra —— 旗舰，图形性能最充足
    case ultra
    /// M* Pro —— 高性能，液态玻璃无压力
    case high
    /// M2+ base with ≥16GB —— 标准，液态玻璃可开
    case standard
    /// M1 base with 8GB —— 基础（最低配置），关闭特效保证流畅
    case entry

    var displayName: String {
        switch self {
        case .ultra:    return L("旗舰", "Ultra")
        case .high:     return L("高性能", "High")
        case .standard: return L("标准", "Standard")
        case .entry:    return L("基础", "Entry")
        }
    }

    var icon: String {
        switch self {
        case .ultra:    return "bolt.fill"
        case .high:     return "flame.fill"
        case .standard: return "speedometer"
        case .entry:    return "tortoise.fill"
        }
    }

    var tierColor: String {
        switch self {
        case .ultra:    return "purple"
        case .high:     return "orange"
        case .standard: return "blue"
        case .entry:    return "gray"
        }
    }

    /// 液态玻璃（含交互折射高光）是否推荐开启
    var liquidGlassRecommended: Bool {
        switch self {
        case .ultra, .high, .standard: return true
        case .entry:                   return false
        }
    }

    /// 推荐的 Steam 界面渲染模式：
    /// 高性能芯片可保留 CEF 的 GPU 合成（界面动画更流畅）；
    /// 标准/基础芯片用 CPU 渲染（最稳，不黑屏）。
    var recommendedRenderMode: SteamRenderMode {
        switch self {
        case .ultra, .high:     return .envFix
        case .standard, .entry: return .noGpu
        }
    }

    /// 推荐的图形后端：一律 .auto（最安全，不依赖运行时是否带 DXMT/DXVK）
    var recommendedGraphicsBackend: GraphicsBackend { .auto }

    var optimizationSummary: String {
        switch self {
        case .ultra:
            return L("已启用全部视觉效果 + 保留 CEF GPU 合成——图形性能充足，Steam 界面动画流畅。",
                     "All visual effects + CEF GPU compositing enabled — ample GPU headroom, smooth Steam UI.")
        case .high:
            return L("已启用液态玻璃 + 保留 CEF GPU 合成——性能良好。",
                     "Liquid Glass + CEF GPU compositing enabled — good performance.")
        case .standard:
            return L("已启用液态玻璃，Steam 界面用 CPU 渲染保证稳定。",
                     "Liquid Glass enabled; Steam UI rendered on CPU for stability.")
        case .entry:
            return L("已关闭液态玻璃以保证流畅度，Steam 界面用 CPU 渲染。",
                     "Liquid Glass disabled for smoothness; Steam UI on CPU.")
        }
    }
}

// MARK: - 硬件检测结果

struct HardwareProfile: Codable {
    /// 芯片型号，如 "Apple M2 Pro"
    let chipName: String
    /// 内存 GB
    let ramGB: Int
    /// CPU 逻辑核心数
    let cpuCores: Int
    /// macOS 版本号
    let macOSVersion: String
    /// 性能档位
    let tier: PerformanceTier
    /// 扫描时间
    let scanDate: Date
    /// 是否 Apple Silicon
    let isAppleSilicon: Bool

    /// GPU 核心数（根据芯片型号推测，sysctl 没有直接暴露）
    var estimatedGPUCores: String {
        let l = chipName.lowercased()
        if l.contains("ultra") {
            if l.contains("m2") { return "60-76" }
            return "48-64"
        }
        if l.contains("max") {
            if l.contains("m4") { return "32-40" }
            if l.contains("m3") { return "30-40" }
            if l.contains("m2") { return "24-38" }
            return "24-32"
        }
        if l.contains("pro") {
            if l.contains("m4") { return "16-20" }
            if l.contains("m3") { return "14-18" }
            if l.contains("m2") { return "16-19" }
            return "14-16"
        }
        // Base chips
        if l.contains("m4") { return "10" }
        if l.contains("m3") { return "10" }
        if l.contains("m2") { return "8-10" }
        return "7-8"  // M1
    }

    var displayChip: String {
        chipName.isEmpty ? L("未知", "Unknown") : chipName
    }

    // MARK: - 扫描

    /// 扫描硬件：sysctlbyname 读取芯片型号、内存、核心数。
    /// 全是内核调用，耗时微秒级，可安全在主线程执行。
    static func scan() -> HardwareProfile {
        let chip = sysctlString("machdep.cpu.brand_string")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let ramBytes = Int(sysctlString("hw.memsize")
            .trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        let ramGB = max(1, ramBytes / (1024 * 1024 * 1024))
        let cpuCores = Int(sysctlString("hw.physicalcpu")
            .trimmingCharacters(in: .whitespacesAndNewlines)) ?? Int(sysctlString("hw.ncpu")
            .trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        let v = ProcessInfo.processInfo.operatingSystemVersion
        let versionText = "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"

        #if arch(arm64)
        let isASi = true
        #else
        let isASi = false
        #endif

        let tier = Self.classify(chip: chip, ramGB: ramGB, isAppleSilicon: isASi)

        return HardwareProfile(
            chipName: chip,
            ramGB: ramGB,
            cpuCores: cpuCores,
            macOSVersion: versionText,
            tier: tier,
            scanDate: Date(),
            isAppleSilicon: isASi
        )
    }

    /// 性能档位分类
    static func classify(chip: String, ramGB: Int, isAppleSilicon: Bool) -> PerformanceTier {
        let l = chip.lowercased()

        // 非 Apple Silicon（Intel Mac）—— 降为基础档
        if !isAppleSilicon { return .entry }

        // Max / Ultra = 旗舰
        if l.contains("ultra") || l.contains("max") { return .ultra }

        // Pro = 高性能
        if l.contains("pro") { return .high }

        // Base chips
        // M1 8GB 是最低配置，单独归为基础档；其余 base 归标准档
        if l.contains("m1") && ramGB <= 8 { return .entry }

        return .standard
    }

    // MARK: - sysctl 辅助

    /// 用 sysctlbyname 读取一个字符串型 sysctl。
    private static func sysctlString(_ name: String) -> String {
        var size: Int = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return "" }
        return String(cString: buffer)
    }
}
