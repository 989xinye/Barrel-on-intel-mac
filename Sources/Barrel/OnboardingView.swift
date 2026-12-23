import SwiftUI

// MARK: - 首次启动新手引导
//
// 三步：欢迎 → 选语言 → 选配色 → 开始使用
// 每步左下角有灰色「跳过」，右下角蓝色圆钮（黑色右箭头），
// 翻页带左右过渡动画。

struct OnboardingView: View {
    /// 引导结束后回调（写 UserDefaults 并切到主界面）
    let onFinish: () -> Void

    @State private var step: Int = 0
    /// 翻页方向：1 = 向左进（新页从右滑入），-1 = 向右退
    @State private var forward: Bool = true
    @State private var showColorPanel = false

    @ObservedObject private var appearance = AppearanceStore.shared
    @ObservedObject private var languageStore = LanguageStore.shared

    private let stepCount = 5

    var body: some View {
        ZStack {
            // 玻璃底 + 淡淡的冷色，和主界面一致
            GlassBackground(style: .page)
            Color(red: 0.92, green: 0.94, blue: 0.98).opacity(0.45)

            VStack(spacing: 0) {
                // 顶部进度点
                stepDots
                    .padding(.top, 28)

                Spacer(minLength: 0)

                // 内容区：用 offset + opacity 做左右过渡
                ZStack {
                    stepContent
                        .id(step)
                        .transition(.asymmetric(
                            insertion: .move(edge: forward ? .trailing : .leading)
                                .combined(with: .opacity),
                            removal: .move(edge: forward ? .leading : .trailing)
                                .combined(with: .opacity)
                        ))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // 底部：左下跳过 / 右下圆形箭头
                bottomBar
                    .padding(.horizontal, 34)
                    .padding(.bottom, 28)
            }
        }
        .preferredColorScheme(.light)
        .sheet(isPresented: $showColorPanel) {
            PersonalizePanel()
                .environmentObject(appearance)
        }
    }

    // MARK: 顶部进度点

    private var stepDots: some View {
        HStack(spacing: 7) {
            ForEach(0..<stepCount, id: \.self) { i in
                Capsule()
                    .fill(i == step ? appearance.accent
                                    : Color.black.opacity(0.13))
                    .frame(width: i == step ? 20 : 7, height: 7)
                    .animation(.easeInOut(duration: 0.25), value: step)
            }
        }
    }

    // MARK: 每一步的内容

    @ViewBuilder
    private var stepContent: some View {
        switch step {
        case 0: welcomeStep
        case 1: languageStep
        case 2: colorStep
        case 3: fullscreenTipStep
        default: readyStep
        }
    }

    private var welcomeStep: some View {
        VStack(spacing: 18) {
            Image(systemName: "shippingbox.fill")
                .font(appFont(size: 62, weight: .bold))
                .foregroundStyle(
                    LinearGradient(colors: [appearance.accent, appearance.launch],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                )
            Text(L("欢迎使用 Barrel", "Welcome to Barrel"))
                .font(appFont(size: 30, weight: .bold))
            Text(L("完成几个简单设置，就可以开始玩了。\n整个过程随时可以跳过，之后在「设置」里也能改。",
                   "A few quick steps and you're ready.\nYou can skip anytime, and change it later in Settings."))
                .font(appFont(size: 14))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(4)
        }
    }

    private var languageStep: some View {
        VStack(spacing: 18) {
            Text(L("选择语言", "Choose your language"))
                .font(appFont(size: 27, weight: .bold))
            Text(L("之后可在「设置」里随时切换。", "You can switch anytime in Settings."))
                .font(appFont(size: 13))
                .foregroundColor(.secondary)

            VStack(spacing: 10) {
                ForEach(AppLanguage.allCases) { lang in
                    languageRow(lang)
                }
            }
            .frame(maxWidth: 380)
            .padding(.top, 8)
        }
    }

    private func languageRow(_ lang: AppLanguage) -> some View {
        let selected = languageStore.language == lang
        return Button {
            languageStore.language = lang
        } label: {
            HStack(spacing: 14) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .font(appFont(size: 17))
                    .foregroundColor(selected ? appearance.accent : Color.black.opacity(0.25))
                VStack(alignment: .leading, spacing: 2) {
                    Text(lang.displayName)
                        .font(appFont(size: 15, weight: .medium))
                    Text(lang.subtitle)
                        .font(appFont(size: 11))
                        .foregroundColor(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(selected ? appearance.accent.opacity(0.10) : Color.white.opacity(0.55))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(selected ? appearance.accent : Color.black.opacity(0.10), lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var colorStep: some View {
        VStack(spacing: 18) {
            Text(L("选择个性化配色", "Pick your color scheme"))
                .font(appFont(size: 27, weight: .bold))
            Text(L("挑一个喜欢的风格，随时可以在「设置 → 个性化」里细调。",
                   "Choose a style. Fine-tune it later in Settings → Personalize."))
                .font(appFont(size: 13))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)

            // 预设色卡
            HStack(spacing: 12) {
                ForEach(ColorPreset.all) { preset in
                    presetTile(preset)
                }
            }
            .padding(.top, 8)

            Button {
                showColorPanel = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "slider.horizontal.3")
                        .font(appFont(size: 11))
                    Text(L("自定义配色…", "Customize…"))
                        .font(appFont(size: 12, weight: .medium))
                }
                .foregroundColor(Color(red: 0.15, green: 0.17, blue: 0.22))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 8).fill(Color(hexString: "#F0F2F5") ?? .gray)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8).stroke(Color.black.opacity(0.08), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
    }

    private func presetTile(_ preset: ColorPreset) -> some View {
        let selected = appearance.accentHex.uppercased() == preset.accent
        return Button {
            appearance.apply(preset)
        } label: {
            VStack(spacing: 7) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(
                            LinearGradient(
                                colors: [Color(hexString: preset.accent) ?? .blue,
                                         Color(hexString: preset.sidebar) ?? .black],
                                startPoint: .topLeading, endPoint: .bottomTrailing)
                        )
                        .frame(height: 58)
                    // 小窗示意：卡片 + 启动按钮
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color(hexString: preset.card) ?? .white)
                            .frame(width: 26, height: 20)
                        Circle()
                            .fill(Color(hexString: preset.launch) ?? .green)
                            .frame(width: 12, height: 12)
                    }
                }
                Text(preset.displayName)
                    .font(appFont(size: 11, weight: selected ? .semibold : .regular))
                    .foregroundColor(selected ? appearance.accent : .secondary)
            }
            .padding(7)
            .frame(width: 88)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.white.opacity(selected ? 0.85 : 0.35))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(selected ? appearance.accent : Color.black.opacity(0.08),
                            lineWidth: selected ? 2 : 1)
            )
        }
        .buttonStyle(.plain)
    }

    private var fullscreenTipStep: some View {
        VStack(spacing: 18) {
            Image(systemName: "rectangle.on.rectangle")
                .font(appFont(size: 56, weight: .bold))
                .foregroundStyle(
                    LinearGradient(colors: [appearance.accent, appearance.launch],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                )
            Text(L("全屏冲突提醒", "Fullscreen conflict"))
                .font(appFont(size: 27, weight: .bold))
            VStack(alignment: .leading, spacing: 12) {
                Label {
                    Text(L("有些游戏的「独占全屏」(Exclusive Fullscreen) 会跟 macOS 的全屏冲突——表现为黑屏、桌面图标滑动、鼠标错位。",
                           "Some games' Exclusive Fullscreen conflicts with macOS fullscreen — black screen, sliding desktop icons, offset cursor."))
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
                }
                Label {
                    Text(L("建议：游戏内优先选「无边框窗口 / 全屏窗口模式」(Borderless / Fullscreen Windowed)，或「窗口模式」；尽量不要勾「独占全屏」(Exclusive Fullscreen)。",
                           "Prefer Borderless / Fullscreen Windowed, or Windowed mode in-game. Avoid Exclusive Fullscreen."))
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundColor(appearance.launch)
                }
            }
            .font(appFont(size: 13))
            .foregroundColor(.primary)
            .frame(maxWidth: 460)
        }
    }

    private var readyStep: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .fill(appearance.launch.opacity(0.14))
                    .frame(width: 96, height: 96)
                Image(systemName: "checkmark")
                    .font(appFont(size: 42, weight: .bold))
                    .foregroundColor(appearance.launch)
            }
            Text(L("开始使用吧", "You're all set"))
                .font(appFont(size: 30, weight: .bold))
            Text(L("点右下角的箭头进入主界面。\n第一次点「启动 Steam」会自动装好环境。",
                   "Hit the arrow to enter. The first launch sets everything up automatically."))
                .font(appFont(size: 14))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(4)
        }
    }

    // MARK: 底部按钮

    private var bottomBar: some View {
        HStack {
            Button {
                onFinish()
            } label: {
                Text(L("跳过", "Skip"))
                    .font(appFont(size: 14))
                    .foregroundColor(Color.black.opacity(0.38))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer()

            // 上一步（第二步起才显示，避免第一步就有个没用的回退）
            if step > 0 {
                Button {
                    goBack()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(appFont(size: 15, weight: .semibold))
                        .foregroundColor(Color.black.opacity(0.45))
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(Color.black.opacity(0.05)))
                }
                .buttonStyle(.plain)
                .padding(.trailing, 10)
            }

            // 蓝色圆形按钮 + 黑色右箭头
            Button {
                goNext()
            } label: {
                Image(systemName: step == stepCount - 1 ? "checkmark" : "arrow.right")
                    .font(appFont(size: 19, weight: .bold))
                    .foregroundColor(.black)
                    .frame(width: 54, height: 54)
                    .background(Circle().fill(appearance.accent))
                    .shadow(color: appearance.accent.opacity(0.35), radius: 10, y: 4)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.defaultAction)
        }
    }

    // MARK: 翻页

    private func goNext() {
        if step >= stepCount - 1 {
            onFinish()
            return
        }
        forward = true
        withAnimation(.easeInOut(duration: 0.32)) {
            step += 1
        }
    }

    private func goBack() {
        forward = false
        withAnimation(.easeInOut(duration: 0.32)) {
            step -= 1
        }
    }
}

// MARK: - 引导状态
//
// 除了持久化「是否已完成」，还要能被「设置 → 重新观看」触发，
// 所以做成可观察对象：barrelApp 监听 showRequest，ContentView 下发请求。

final class OnboardingState: ObservableObject {
    static let shared = OnboardingState()

    private static let key = "onboarding.completed"

    /// 一次性请求：置 true 时主界面会重新弹出引导
    @Published var showRequest = false

    var isCompleted: Bool {
        UserDefaults.standard.bool(forKey: Self.key)
    }

    func markCompleted() {
        UserDefaults.standard.set(true, forKey: Self.key)
    }

    /// 设置里点「重新观看」：清标记并发出显示请求
    func replay() {
        UserDefaults.standard.set(false, forKey: Self.key)
        showRequest = true
    }
}