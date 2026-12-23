import SwiftUI
import AppKit

// MARK: - 颜色 <-> 十六进制

extension Color {
    init?(hexString: String) {
        var s = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let value = UInt32(s, radix: 16) else { return nil }
        self.init(.sRGB,
                  red: Double((value >> 16) & 0xFF) / 255.0,
                  green: Double((value >> 8) & 0xFF) / 255.0,
                  blue: Double(value & 0xFF) / 255.0,
                  opacity: 1)
    }

    /// 转成 #RRGGBB，用于持久化。动态色先转 sRGB 再取值。
    var hexString: String {
        let ns = NSColor(self)
        let srgb = ns.usingColorSpace(.sRGB) ?? NSColor.black
        let r = Int((srgb.redComponent * 255).rounded())
        let g = Int((srgb.greenComponent * 255).rounded())
        let b = Int((srgb.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}

// MARK: - 配色方案

struct ColorPreset: Identifiable {
    let id = UUID()
    /// 中文名（语言为中文时显示）
    let name: String
    /// 英文名（语言为英文时显示）
    let nameEN: String
    let accent: String
    let launch: String
    let sidebar: String
    let card: String

    /// 按当前界面语言返回配色方案名字，切换语言时名字也跟着切。
    var displayName: String { L(name, nameEN) }

    static let all: [ColorPreset] = [
        ColorPreset(name: "默认", nameEN: "Default", accent: "#1370F3", launch: "#389E59",
                    sidebar: "#1A1A29", card: "#FFFFFF"),
        ColorPreset(name: "PCL 蓝", nameEN: "PCL Blue", accent: "#2E7CF6", launch: "#22B573",
                    sidebar: "#12203A", card: "#FFFFFF"),
        ColorPreset(name: "午夜紫", nameEN: "Midnight Purple", accent: "#8B5CF6", launch: "#10B981",
                    sidebar: "#201A33", card: "#FAF8FF"),
        ColorPreset(name: "森林绿", nameEN: "Forest Green", accent: "#2F9E6E", launch: "#E08B2D",
                    sidebar: "#12251D", card: "#F7FBF8"),
        ColorPreset(name: "暖橙", nameEN: "Warm Orange", accent: "#E2703A", launch: "#2E9E5B",
                    sidebar: "#2B1F19", card: "#FFF9F4")
    ]
}

// MARK: - 外观设置（可调色，存 UserDefaults）

final class AppearanceStore: ObservableObject {
    static let shared = AppearanceStore()

    private enum Key {
        static let accent = "appearance.accent"
        static let launch = "appearance.launch"
        static let sidebar = "appearance.sidebar"
        static let card = "appearance.card"
        static let liquidGlass = "appearance.liquidGlass"
    }

    private let defaults = UserDefaults.standard

    /// 主色：图标、选中态、进度条、徽章
    @Published var accentHex: String { didSet { defaults.set(accentHex, forKey: Key.accent) } }
    /// 启动按钮 / 就绪指示
    @Published var launchHex: String { didSet { defaults.set(launchHex, forKey: Key.launch) } }
    /// 侧栏基础色（实际按 55% 透明度叠加在系统玻璃上）
    @Published var sidebarHex: String { didSet { defaults.set(sidebarHex, forKey: Key.sidebar) } }
    /// 卡片基础色（实际按 62% 透明度叠加在玻璃上）
    @Published var cardHex: String { didSet { defaults.set(cardHex, forKey: Key.card) } }
    /// 液态玻璃：增强模糊 + 透明度，界面更通透
    @Published var liquidGlass: Bool { didSet { defaults.set(liquidGlass, forKey: Key.liquidGlass) } }

    private static let defaultAccent = "#1370F3"
    private static let defaultLaunch = "#389E59"
    private static let defaultSidebar = "#1A1A29"
    private static let defaultCard = "#FFFFFF"

    init() {
        accentHex = defaults.string(forKey: Key.accent) ?? Self.defaultAccent
        launchHex = defaults.string(forKey: Key.launch) ?? Self.defaultLaunch
        sidebarHex = defaults.string(forKey: Key.sidebar) ?? Self.defaultSidebar
        cardHex = defaults.string(forKey: Key.card) ?? Self.defaultCard
        liquidGlass = defaults.bool(forKey: Key.liquidGlass)
    }

    // 计算出的实际颜色
    var accent: Color { Color(hexString: accentHex) ?? Color(red: 0.30, green: 0.42, blue: 0.85) }
    var launch: Color { Color(hexString: launchHex) ?? Color(red: 0.22, green: 0.62, blue: 0.35) }
    var sidebarTint: Color { (Color(hexString: sidebarHex) ?? .black).opacity(liquidGlass ? 0.12 : 0.55) }
    var cardTint: Color { (Color(hexString: cardHex) ?? .white).opacity(liquidGlass ? 0.15 : 0.62) }
    /// 侧栏选中行：用主色加亮，保证和整体配色一致
    var sidebarHighlight: Color { accent.opacity(0.85) }

    func apply(_ preset: ColorPreset) {
        accentHex = preset.accent
        launchHex = preset.launch
        sidebarHex = preset.sidebar
        cardHex = preset.card
    }

    var isDefault: Bool {
        accentHex.uppercased() == Self.defaultAccent
            && launchHex.uppercased() == Self.defaultLaunch
            && sidebarHex.uppercased() == Self.defaultSidebar
            && cardHex.uppercased() == Self.defaultCard
    }

    func reset() {
        accentHex = Self.defaultAccent
        launchHex = Self.defaultLaunch
        sidebarHex = Self.defaultSidebar
        cardHex = Self.defaultCard
    }
}

// MARK: - 界面语言

enum AppLanguage: String, CaseIterable, Identifiable {
    case zh
    case en

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .zh: return "简体中文"
        case .en: return "English"
        }
    }

    var subtitle: String {
        switch self {
        case .zh: return "Chinese (Simplified)"
        case .en: return "英语 / English"
        }
    }
}

final class LanguageStore: ObservableObject {
    static let shared = LanguageStore()

    private let key = "appearance.language"

    @Published var language: AppLanguage {
        didSet { UserDefaults.standard.set(language.rawValue, forKey: key) }
    }

    init() {
        let raw = UserDefaults.standard.string(forKey: key) ?? ""
        language = AppLanguage(rawValue: raw) ?? .zh
    }
}

/// 取当前语言的文案：L(中文, English)
func L(_ zh: String, _ en: String) -> String {
    LanguageStore.shared.language == .en ? en : zh
}

// MARK: - 界面字体（随语言整体切换）
//
// 满足「切换英文字体要全部成为英文、切回中文要全部成中文」：
// 语言切到 English 时整屏用系统 San Francisco（原生英文字体），
// 切回简体中文时整屏用苹方 PingFang SC（原生中文字体）。
// 文字（L()）与字体（appFont()）由同一个 LanguageStore 驱动，
// 切语言 = 文字和字体一起切，整屏一致。
//
// 等宽字体（日志、十六进制色值、版本号等）不随语言切换——
// 始终用系统等宽，保证对齐与可读性。
func appFont(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
    // 等宽：日志 / 色值 / 版本号，与语言无关。
    if design == .monospaced {
        return .system(size: size, weight: weight, design: .monospaced)
    }
    if LanguageStore.shared.language == .en {
        // 英文：系统 San Francisco，原生英文字体。
        return .system(size: size, weight: weight, design: design)
    } else {
        // 中文：苹方 PingFang SC。它同时含拉丁与汉字字形，
        // 切到中文后整屏统一成中文字体（拉丁字符也走苹方）。
        return Font.custom("PingFang SC", size: size).weight(weight)
    }
}