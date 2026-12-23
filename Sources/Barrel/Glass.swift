import SwiftUI
import AppKit

// MARK: - 系统原生玻璃背景
//
// 两种都是「系统底层」实现，不自己画模糊：
//   1. macOS 26+ 的 Liquid Glass：NSGlassEffectView（运行时用 NSClassFromString 探测，
//      因为 macOS 15 SDK 里没有这个类型，直接写类型名会编译不过）。
//   2. 更早的 macOS：NSVisualEffectView 毛玻璃（苹果自家的材质系统）。
//
// 系统自行处理明暗、透光、着色，我们只声明「这里要玻璃」和用量。

/// 玻璃材质档位：决定放在哪个层级（侧栏 / 卡片 / 页面底）
enum GlassStyle {
    /// 页面底色：最通透，透出桌面
    case page
    /// 卡片：比页面稍微实一点，保证正文可读
    case card
    /// 侧栏：深色玻璃
    case sidebar

    var material: NSVisualEffectView.Material {
        switch self {
        case .page:
            return .underWindowBackground
        case .card:
            return .underWindowBackground
        case .sidebar:
            return .hudWindow
        }
    }
}

// MARK: - macOS 26+ 液态玻璃（运行时探测）

/// 用 NSClassFromString 拿到真正的 NSGlassEffectView。
/// macOS 15 上它不存在，`isSupported` 为 false，调用方回退到毛玻璃。
final class LiquidGlassHost: NSView {
    private(set) var glassView: NSView?

    static var isSupported: Bool {
        NSClassFromString("NSGlassEffectView") != nil
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor

        guard let cls = NSClassFromString("NSGlassEffectView") as? NSView.Type else {
            return
        }
        let view = cls.init(frame: frameRect)
        view.autoresizingMask = [.width, .height]

        // cornerRadius 是 macOS 26 的属性。KVC 写不存在的 key 会抛
        // NSUnknownKeyException（Swift 接不住，直接崩），所以先查属性表。
        if Self.class(cls, hasProperty: "cornerRadius") {
            view.setValue(0.0, forKey: "cornerRadius")
        }
        addSubview(view)
        glassView = view
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private static func `class`(_ cls: AnyClass, hasProperty name: String) -> Bool {
        var count: UInt32 = 0
        guard let list = class_copyPropertyList(cls, &count) else { return false }
        defer { free(list) }
        for i in 0..<Int(count) {
            if String(cString: property_getName(list[i])) == name { return true }
        }
        return false
    }

    override func layout() {
        super.layout()
        glassView?.frame = bounds
    }
}

// MARK: - SwiftUI 桥接

/// 铺满可用区域的玻璃底。
struct GlassBackground: NSViewRepresentable {
    let style: GlassStyle
    var cornerRadius: CGFloat = 0

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.clear.cgColor

        if LiquidGlassHost.isSupported {
            let liquid = LiquidGlassHost(frame: .zero)
            liquid.autoresizingMask = [.width, .height]
            container.addSubview(liquid)
            return container
        }

        let effect = NSVisualEffectView()
        effect.material = style.material
        effect.blendingMode = .behindWindow
        effect.state = .followsWindowActiveState
        effect.autoresizingMask = [.width, .height]
        container.addSubview(effect)
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

// MARK: - 液态玻璃效果层（模拟 iOS 26）
//
// 叠在玻璃表面上：
//   · 边缘折射高光（白色渐变描边，模拟光穿过玻璃边缘）
//   · 顶部光泽（从顶部往下淡出的白色渐变，模拟光源照射）
//   · 浮动投影（柔和阴影，内容像浮在玻璃上）
//
// 在 macOS 26+ 上原生 NSGlassEffectView 已经有这些效果；
// 在 macOS 15 上用这个修饰器模拟。

extension View {
    /// 开启液态玻璃时叠加折射高光 + 光泽 + 投影。
    func liquidGlassSurface(active: Bool, cornerRadius: CGFloat = 14) -> some View {
        Group {
            if active {
                self
                    // 边缘折射高光：上亮下暗的白色描边（纯视觉，不拦截点击）
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .stroke(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.28), Color.white.opacity(0.06)],
                                    startPoint: .topLeading, endPoint: .bottomTrailing
                                ),
                                lineWidth: 1.2
                            )
                            .allowsHitTesting(false)
                    )
                    // 顶部光泽：光从上方照射玻璃（纯视觉，不拦截点击）
                    .overlay(
                        LinearGradient(
                            colors: [Color.white.opacity(0.14), Color.clear],
                            startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.35)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                        .allowsHitTesting(false)
                    )
                    // 浮动投影：内容像浮在玻璃上
                    .shadow(color: Color.black.opacity(0.08), radius: 12, x: 0, y: 4)
            } else {
                self
            }
        }
    }
}

// MARK: - 液态玻璃交互折射（iOS 26 风格）
//
// 鼠标悬停 / 拖动时，一束光线跟随光标在玻璃表面折射：
//   · 主光斑——径向白色高光，模拟光在弯曲玻璃表面聚焦于交互点
//   · 边缘折射——靠近交互点的边缘描边更亮，远离的渐隐
//   · 按压增强——按下时光斑变亮变大，模拟玻璃被手指压凹
//
// 仅用 onContinuousHover 追踪鼠标移动——不添加任何手势，
// 不与按钮自身的点击手势竞争，确保点击 100% 可用。

struct LiquidGlassSpecular: ViewModifier {
    let cornerRadius: CGFloat

    @State private var hoverPoint: CGPoint?

    private var activePoint: CGPoint? { hoverPoint }

    func body(content: Content) -> some View {
        content
            .overlay(
                GeometryReader { geo in
                    // 无交互时默认放在中心，靠 opacity 0 隐藏（避免出现→消失的跳变）
                    let p = activePoint ?? CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
                    specularBody(at: p, in: geo.size)
                        .opacity(activePoint != nil ? 1 : 0)
                }
                .allowsHitTesting(false)
            )
            .onContinuousHover { phase in
                switch phase {
                case .active(let loc): hoverPoint = loc
                case .ended:           hoverPoint = nil
                }
            }
            // 仅对「出现/消失」做动画——光斑位置本身不动画，跟随光标零延迟
            .animation(.easeInOut(duration: 0.25), value: activePoint != nil)
    }

    @ViewBuilder
    private func specularBody(at point: CGPoint, in size: CGSize) -> some View {
        let ux = point.x / max(size.width, 1)
        let uy = point.y / max(size.height, 1)
        let reach = max(size.width, size.height)

        ZStack {
            // 主光斑：光在玻璃表面聚焦
            RadialGradient(
                colors: [
                    Color.white.opacity(0.22),
                    Color.white.opacity(0.05),
                    Color.clear
                ],
                center: UnitPoint(x: ux, y: uy),
                startRadius: 0,
                endRadius: reach * 0.42
            )

            // 边缘折射：靠近交互点的描边更亮
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(
                    RadialGradient(
                        colors: [
                            Color.white.opacity(0.32),
                            Color.white.opacity(0.07),
                            Color.clear
                        ],
                        center: UnitPoint(x: ux, y: uy),
                        startRadius: 0,
                        endRadius: reach * 0.50
                    ),
                    lineWidth: 1.5
                )
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

extension View {
    /// 开启液态玻璃时为交互元素叠加跟随光标的折射高光（iOS 26 风格）。
    func liquidGlassInteractive(enabled: Bool, cornerRadius: CGFloat = 12) -> some View {
        Group {
            if enabled {
                self.modifier(LiquidGlassSpecular(cornerRadius: cornerRadius))
            } else {
                self
            }
        }
    }
}

// MARK: - 窗口透明化
//
// 玻璃要透出桌面，窗口本身必须是非不透明的，
// 否则系统把窗口当实心板，玻璃底下就是黑色。
struct WindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        WindowProbeView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? WindowProbeView)?.configure()
    }
}

private final class WindowProbeView: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        configure()
    }

    func configure() {
        guard let window else { return }
        window.isOpaque = false
        window.backgroundColor = .clear
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.styleMask.insert(.fullSizeContentView)
        window.contentView?.wantsLayer = true
        // 让窗口底完全透明，玻璃层自己决定显示什么
        window.contentView?.layer?.backgroundColor = NSColor.clear.cgColor
    }
}