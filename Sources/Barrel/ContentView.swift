import SwiftUI
import AppKit

// MARK: - PCL2 风格主题

enum PCLTheme {
    // 配色全部来自 AppearanceStore（用户可在「设置 → 个性化」里调配）。
    // 每个属性都现读 @Published 值，颜色一变界面立刻刷新。
    private static var store: AppearanceStore { .shared }

    // 侧栏玻璃：颜色只做淡淡着色，模糊和透光交给系统。
    static var sidebar: Color { store.sidebarTint }
    static var sidebarHighlight: Color { store.sidebarHighlight }
    // 页面底色本身不实心，由底下的系统玻璃决定
    static let pageBackground = Color.clear
    // 卡片用半透明底，压在玻璃上就是毛玻璃卡片
    static var cardBackground: Color { store.cardTint }
    static var accent: Color { store.accent }
    static var launchGreen: Color { store.launch }
}

// MARK: - 卡片容器（PCL2 的白色圆角卡片）

struct PCLCard<Content: View>: View {
    let title: String
    let icon: String
    let subtitle: String?
    let cardIndex: Int
    @ViewBuilder let content: Content

    // 观察配色：用户在设置里改色后卡片要立刻跟着变
    @ObservedObject private var appearance = AppearanceStore.shared
    // PCL 风格布局下卡片的悬停状态（驱动阴影变化）
    @State private var hovering = false

    init(title: String, icon: String, subtitle: String? = nil, cardIndex: Int = 0, @ViewBuilder content: () -> Content) {
        self.title = title
        self.icon = icon
        self.subtitle = subtitle
        self.cardIndex = cardIndex
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(appFont(size: 15, weight: .semibold))
                    .foregroundColor(PCLTheme.accent)
                    .frame(width: 22)
                Text(title)
                    .font(appFont(size: 15, weight: .semibold))
                if let subtitle = subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            // 系统玻璃底 + 半透明白着色
            GlassBackground(style: .card, cornerRadius: 14)
            PCLTheme.cardBackground
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .liquidGlassSurface(active: appearance.liquidGlass, cornerRadius: 14)
        .overlay {
            // 玻璃卡片没有实心底，靠一圈高光描边勾出轮廓（液态玻璃模式下由 liquidGlassSurface 接管）
            if !appearance.liquidGlass {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.white.opacity(0.55), lineWidth: 1)
            }
        }
        .shadow(color: Color.black.opacity(appearance.liquidGlass ? 0.06 : 0.10),
                radius: appearance.liquidGlass ? 12 : 8,
                x: 0, y: 3)
    }
}

// MARK: - 侧栏导航项

struct PCLNavItem: View {
    let icon: String
    let title: String
    let isSelected: Bool

    @ObservedObject private var appearance = AppearanceStore.shared

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(appFont(size: 15, weight: .medium))
                .frame(width: 24)
            Text(title)
                .font(appFont(size: 14, weight: isSelected ? .semibold : .regular))
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .foregroundColor(isSelected ? .white : Color.white.opacity(0.72))
        .background(
            RoundedRectangle(cornerRadius: 9)
                .fill(isSelected ? PCLTheme.sidebarHighlight : Color.clear)
        )
        .contentShape(Rectangle())
    }
}

// MARK: - 瓶子列表项（侧栏）

struct PCLBottleRow: View {
    let name: String
    let isSelected: Bool

    @ObservedObject private var appearance = AppearanceStore.shared

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "shippingbox")
                .font(appFont(size: 12))
                .foregroundColor(isSelected ? .white : Color.white.opacity(0.6))
            Text(name)
                .font(appFont(size: 13))
                .lineLimit(1)
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .foregroundColor(isSelected ? .white : Color.white.opacity(0.75))
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isSelected ? PCLTheme.sidebarHighlight : Color.white.opacity(0.04))
        )
        .contentShape(Rectangle())
    }
}

// MARK: - 主界面

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    // 配色变化要驱动整个界面重绘
    @ObservedObject private var appearance = AppearanceStore.shared
    @ObservedObject private var languageStore = LanguageStore.shared
    /// 检查更新：启动时后台拉取 GitHub 最新版本，有新版本就在启动箱上方弹提示
    @ObservedObject private var updateChecker = UpdateChecker.shared
    @State private var showPersonalize = false
    /// 底部日志栏是否收起（记住上次状态，省得每次启动都要手动收）
    @AppStorage("logPaneCollapsed") private var logCollapsed = false
    /// 设置页顶部的标签栏：个性化 / 杂项 / 关于
    enum SettingsTab: Hashable { case personalize, misc, about }
    @State private var settingsTab: SettingsTab = .personalize
    /// 瓶子重命名：点铅笔进入内联编辑
    @State private var renamingBottle = false
    @State private var renameDraft = ""
    @FocusState private var renameFieldFocused: Bool

    var body: some View {
        Group {
            HStack(spacing: 0) {
                sidebar
                detail
            }
        }
        .background {
            // 页面底的系统玻璃：整个窗口透出桌面的模糊
            GlassBackground(style: .page)
            // 极淡的冷色着色，避免纯白刺眼，同时不挡玻璃质感
            Color(red: 0.92, green: 0.94, blue: 0.98).opacity(0.35)
        }
        .background(WindowConfigurator())
        // PCL2 是浅色主题：强制浅色外观，否则系统深色模式下
        // 文字用白色主标签色，落在浅色玻璃上会失去对比。
        .preferredColorScheme(.light)
        .sheet(isPresented: $showPersonalize) {
            PersonalizePanel()
                .environmentObject(appearance)
        }
        .alert(L("出错了", "Something went wrong"),
               isPresented: Binding<Bool>(
                   get: { model.errorMessage != nil },
                   set: { if !$0 { model.errorMessage = nil } }
               ),
               actions: {
                   Button(L("知道了", "OK")) { model.errorMessage = nil }
               },
               message: {
                   Text(model.errorMessage ?? "")
               })
    }

    // MARK: 侧栏（深色，仿 PCL2）

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 顶部 Logo
            HStack(spacing: 10) {
                Image(systemName: "shippingbox.fill")
                    .font(appFont(size: 22, weight: .bold))
                    .foregroundColor(.white)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Barrel")
                        .font(appFont(size: 18, weight: .bold))
                        .foregroundColor(.white)
                    Text(L("Wine 运行时外壳", "Wine Runtime Shell"))
                        .font(appFont(size: 10))
                        .foregroundColor(.white.opacity(0.55))
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            // 标题栏透明后红绿灯浮在内容上（占顶部约 20pt），
            // 这里留出空隙，避免和 Logo 叠在一起。
            .padding(.top, 42)
            .padding(.bottom, 14)

            // 页面导航
            VStack(spacing: 3) {
                ForEach(AppModel.Tab.allCases) { tab in
                    Button {
                        model.tab = tab
                    } label: {
                        PCLNavItem(icon: tab.icon, title: tab.title, isSelected: model.tab == tab)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 10)

            // 瓶子列表（仿 PCL2 的版本选择）
            HStack {
                Text(L("瓶子", "Bottles"))
                    .font(appFont(size: 11, weight: .semibold))
                    .foregroundColor(.white.opacity(0.45))
                    .padding(.horizontal, 14)
                Spacer()
                Button {
                    model.createBottle()
                } label: {
                    Image(systemName: "plus")
                        .font(appFont(size: 11, weight: .semibold))
                        .foregroundColor(.white.opacity(0.8))
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.08))
                        .cornerRadius(6)
                }
                .buttonStyle(.plain)
                .help(L("新建瓶子", "New bottle"))
                .padding(.trailing, 10)
            }
            .padding(.bottom, 5)

            ScrollView {
                VStack(spacing: 3) {
                    ForEach(model.bottles) { bottle in
                        Button {
                            model.selectedBottleID = bottle.id
                        } label: {
                            PCLBottleRow(name: bottle.name, isSelected: model.selectedBottleID == bottle.id)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(L("删除", "Delete")) {
                                model.deleteBottle(id: bottle.id)
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
            }

            if model.selectedBottleID != nil {
                Button {
                    if let id = model.selectedBottleID {
                        model.deleteBottle(id: id)
                    }
                } label: {
                    HStack {
                        Image(systemName: "trash")
                            .font(appFont(size: 12))
                        Text(L("删除选中瓶子", "Delete selected bottle"))
                            .font(appFont(size: 12))
                        Spacer()
                    }
                    .foregroundColor(.white.opacity(0.6))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            // 扫描进度提示
            if model.scanningRuntimes {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text(L("正在扫描运行时…", "Scanning runtimes…"))
                        .font(.caption2)
                        .foregroundColor(.white.opacity(0.6))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }

            Spacer(minLength: 0)
        }
        .frame(width: 230)
        .background {
            // 侧栏玻璃：系统材质决定模糊与透光，深色只做淡淡着色
            GlassBackground(style: .sidebar)
            PCLTheme.sidebar
        }
        .liquidGlassSurface(active: appearance.liquidGlass, cornerRadius: 0)
    }

    // MARK: 详情区

    private var detail: some View {
        VStack(spacing: 0) {
            Group {
                switch model.tab {
                case .bottles:
                    bottlesPane
                case .runtimes:
                    runtimesPane
                case .diagnostics:
                    diagnosticsPane
                case .settings:
                    settingsPane
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // 操作日志只在「瓶子」页显示，其他页自动隐藏。
            if model.tab == .bottles {
                Divider()
                logPane
            }
        }
        .frame(minWidth: 560, minHeight: 520)
    }

    // MARK: 瓶子页

    private var bottlesPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // 扫描提示：启动时后台扫 Wine 运行时，让用户看得见在干什么
                if model.scanningRuntimes {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text(L("正在后台扫描 Wine 运行时…（完成后自动选用，不挡操作）",
                               "Scanning Wine runtimes in the background… (no need to wait)"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer()
                    }
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(PCLTheme.accent.opacity(0.08))
                    )
                    .transition(.opacity)
                }

                // 更新提示：放在启动箱上方，瓶子页一打开就能看到（即便还没建瓶子）
                updateBanner

                if let bottle = model.selectedBottle {
                    launchHero(bottle)

                    // 结束瓶子进程：放在启动箱正下方，出问题时顺手就能点
                    HStack {
                        Spacer()
                        Toggle(L("Metal 性能 HUD", "Metal performance HUD"), isOn: Binding<Bool>(get: { model.selectedBottle?.metalHud ?? false }, set: { model.setMetalHud($0) }))
                            .font(.caption)
                            .toggleStyle(.switch)
                        Button {
                            model.killAllProcesses()
                        } label: {
                            pclButtonLabel(L("结束瓶子进程", "Kill bottle processes"), icon: "xmark.circle")
                        }
                        .buttonStyle(.plain)
                        .disabled(model.busy || !model.hasRuntime)
                    }

                    PCLCard(title: "Steam",
                            icon: "gamecontroller",
                            subtitle: bottle.steamInstalled
                                ? L("已安装", "Installed")
                                : L("未安装（首次启动会自动安装）", "Not installed (auto-installs on first launch)"),
                            cardIndex: 0) {
                        steamCard
                    }
                    PCLCard(title: L("本地程序", "Local program"), icon: "doc",
                            subtitle: L("选 exe 或文件夹直接运行", "Run an exe or folder directly"),
                            cardIndex: 1) {
                        localExeCard
                    }
                    PCLCard(title: L("修复与排查", "Repair & troubleshoot"), icon: "wrench.and.screwdriver",
                            subtitle: L("黑屏问题从这里开始", "Start here for black screen issues"),
                            cardIndex: 2) {
                        repairCard
                    }
                    PCLCard(title: L("维护", "Maintenance"), icon: "trash",
                            subtitle: L("清理 Wine 缓存", "Clean Wine cache"),
                            cardIndex: 3) {
                        maintenanceCard
                    }
                } else {
                    emptyBottleHint
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var exportCard: some View {
        PCLCard(title: L("导出", "Export"), icon: "square.and.arrow.up",
                subtitle: L("备份瓶子或整个应用+数据，7z / zip", "Back up a bottle or the whole app + data; 7z / zip")) {
            VStack(alignment: .leading, spacing: 10) {
                Picker(L("导出内容", "Content"), selection: $model.exportSelection) {
                    ForEach(model.bottles) { b in
                        Text(b.name).tag(b.id.uuidString)
                    }
                    Text(L("整个应用 + 数据", "Entire app + data")).tag("__appdata__")
                }
                .pickerStyle(.menu)
                Picker(L("格式", "Format"), selection: $model.exportFormat) {
                    ForEach(ExportFormat.allCases) { f in Text(f.title).tag(f) }
                }
                .pickerStyle(.segmented)
                Text(L("导出瓶子：归档当前选中瓶子目录；导出应用+数据：归档 Barrel.app 与 ~/Library/Application Support/Barrel（含全部瓶子与状态）。大瓶子或整个应用打包可能需要几分钟。",
                       "Bottle: archive the selected bottle. App+data: archive Barrel.app and ~/Library/Application Support/Barrel (all bottles + state). Large bottles or the whole app may take a few minutes."))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button {
                        model.runExport()
                    } label: {
                        pclButtonLabel(L("导出…", "Export…"), icon: "square.and.arrow.up")
                    }
                    .buttonStyle(.plain)
                    .disabled(model.exporting)
                    if model.exporting {
                        ProgressView().controlSize(.small)
                    }
                    Spacer()
                }
                if !model.exportStatus.isEmpty {
                    Text(model.exportStatus)
                        .font(.caption)
                        .foregroundColor(model.exportStatus.hasPrefix("✅") ? .secondary : .red)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
        }
    }

    // MARK: 设置页（图形后端、Windows 版本等杂项都收在这里）

    private var settingsPane: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                settingsTabBar

                if settingsTab == .personalize {
                    // 个性化不受「是否选中瓶子」影响，放在最前面
                    PCLCard(title: L("个性化", "Personalization"), icon: "paintpalette",
                            subtitle: L("自己调配色", "Custom colors")) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(L("调整主色、启动按钮色、侧栏与卡片底色，实时预览并自动保存。",
                                   "Adjust accent, launch button, sidebar and card colors. Live preview, auto-saved."))
                                .font(.caption)
                                .foregroundColor(.secondary)
                            HStack(spacing: 10) {
                                Button {
                                    showPersonalize = true
                                } label: {
                                    pclButtonLabel(L("打开配色面板", "Open color panel"), icon: "slider.horizontal.3")
                                }
                                .buttonStyle(.plain)
                                Button {
                                    appearance.reset()
                                } label: {
                                    pclButtonLabel(L("恢复默认", "Reset"), icon: "arrow.counterclockwise")
                                }
                                .buttonStyle(.plain)
                                .disabled(appearance.isDefault)
                                Spacer()
                            }
                            // 当前配色速览
                            HStack(spacing: 8) {
                                colorSwatch(L("主色", "Accent"), appearance.accent)
                                colorSwatch(L("启动", "Launch"), appearance.launch)
                                colorSwatch(L("侧栏", "Sidebar"), appearance.sidebarTint)
                                colorSwatch(L("卡片", "Card"), appearance.cardTint)
                                Spacer()
                            }
                        }
                    }
                }
                if settingsTab == .misc {
                    // 硬件检测：首次启动自动扫描芯片/内存/核心数，按档位自动配置最优设置
                    PCLCard(title: L("硬件检测", "Hardware"), icon: "chip",
                            subtitle: L("自动适配最优配置", "Auto-tuned for your chip")) {
                        VStack(alignment: .leading, spacing: 12) {
                            if let hw = model.hardwareProfile {
                                // 芯片 + 档位徽章
                                HStack(spacing: 10) {
                                    Image(systemName: hw.tier.icon)
                                        .font(.system(size: 24))
                                        .foregroundColor(PCLTheme.accent)
                                        .frame(width: 32)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(hw.displayChip)
                                            .font(appFont(size: 15, weight: .semibold))
                                        HStack(spacing: 6) {
                                            Text(hw.tier.displayName)
                                                .font(.caption)
                                                .foregroundColor(.white)
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 2)
                                                .background(PCLTheme.accent)
                                                .cornerRadius(4)
                                            Text(String(hw.ramGB) + "GB · " + String(hw.cpuCores) + L(" 核", " cores") + " · GPU " + hw.estimatedGPUCores)
                                                .font(.caption)
                                                .foregroundColor(.secondary)
                                        }
                                    }
                                    Spacer()
                                }

                                // 已应用的优化
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: "checkmark.seal.fill")
                                        .font(.caption)
                                        .foregroundColor(.green)
                                        .frame(width: 16)
                                    Text(hw.tier.optimizationSummary)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }

                                // 重新检测按钮
                                HStack {
                                    Button {
                                        model.scanHardware(force: true)
                                    } label: {
                                        pclButtonLabel(L("重新检测", "Re-scan"), icon: "arrow.clockwise")
                                    }
                                    .buttonStyle(.plain)
                                    Spacer()
                                }
                            } else {
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.small)
                                    Text(L("正在扫描硬件…", "Scanning hardware…"))
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                    }
                }
                if settingsTab == .misc {
                    PCLCard(title: L("语言与引导", "Language & guide"), icon: "character.bubble",
                            subtitle: L("界面语言、重新观看新手引导", "UI language, replay onboarding")) {
                        VStack(alignment: .leading, spacing: 10) {
                            Picker("", selection: Binding(
                                get: { languageStore.language },
                                set: { languageStore.language = $0 }
                            )) {
                                ForEach(AppLanguage.allCases) { lang in
                                    Text(lang.displayName).tag(lang)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            Text(L("切换界面语言。", "Switch the interface language."))
                                .font(.caption)
                                .foregroundColor(.secondary)
                            HStack(spacing: 10) {
                                Button {
                                    OnboardingState.shared.replay()
                                } label: {
                                    pclButtonLabel(L("重新观看新手引导", "Replay onboarding"), icon: "arrow.counterclockwise")
                                }
                                .buttonStyle(.plain)
                                Spacer()
                            }
                        }
                    }
                }
                if settingsTab == .misc {
                    PCLCard(title: L("CPU", "CPU"), icon: "cpu",
                            subtitle: L("Rosetta 2 检测与安装", "Rosetta 2 detection & install")) {
                        VStack(alignment: .leading, spacing: 10) {
                            if model.rosettaChecked {
                                Text(model.rosettaMessage)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            HStack(spacing: 10) {
                                Button {
                                    model.checkRosetta2()
                                } label: {
                                    pclButtonLabel(L("检测 Rosetta 2", "Detect Rosetta 2"), icon: "magnifyingglass")
                                }
                                .buttonStyle(.plain)
                                if model.rosettaChecked && !model.rosettaReady {
                                    Button {
                                        model.installRosetta2()
                                    } label: {
                                        pclButtonLabel(L("安装 Rosetta 2", "Install Rosetta 2"), icon: "arrow.down.circle")
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(model.rosettaInstalling)
                                }
                                Spacer()
                            }
                        }
                    }
                }
                if settingsTab == .misc {
                    if model.selectedBottle == nil {
                        PCLCard(title: L("还没有瓶子", "No bottles yet"), icon: "shippingbox") {
                            Text(L("其余设置针对当前选中的瓶子生效，请先在左侧选一个瓶子。",
                                   "Other settings apply to the selected bottle. Pick one on the left first."))
                                .font(.body)
                                .foregroundColor(.secondary)
                        }
                    } else {
                        PCLCard(title: L("图形后端", "Graphics backend"), icon: "cpu",
                                subtitle: L("游戏的 D3D 渲染层", "The game's D3D render layer")) {
                            backendPicker
                        }
                        PCLCard(title: L("Windows 版本", "Windows version"), icon: "desktopcomputer",
                                subtitle: L("Wine 模拟的系统", "OS emulated by Wine")) {
                            windowsVersionPicker
                        }
                        PCLCard(title: L("排查", "Troubleshooting"), icon: "stethoscope",
                                subtitle: L("日志与性能面板", "Logs & performance overlay")) {
                            VStack(alignment: .leading, spacing: 8) {
                                Toggle(L("详细日志（额外记录 Wine 警告，下次启动生效）",
                                         "Verbose log (records Wine warnings, applies next launch)"),
                                       isOn: $model.verboseLog)
                                    .font(.caption)
                                Toggle(L("性能面板（屏幕右上角实时显示 FPS / CPU / 内存）",
                                         "Performance overlay (live FPS / CPU / memory, top-right)"),
                                       isOn: $model.perfOverlay)
                                    .font(.caption)
                            }
                        }
                    }
                }
                if settingsTab == .misc {
                    exportCard
                }
                if settingsTab == .about {
                    // 检查更新：启动时自动检测，也可在这里手动检查
                    PCLCard(title: L("检查更新", "Check for updates"), icon: "arrow.triangle.2.circlepath",
                            subtitle: L("启动时自动检测，也可手动检查", "Auto-check on launch, or check now")) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 8) {
                                Text(L("当前版本：", "Current version: "))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                Text(updateChecker.displayVersion)
                                    .font(appFont(size: 12, weight: .semibold))
                                Spacer()
                                Button {
                                    updateChecker.checkForUpdatesManual()
                                } label: {
                                    pclButtonLabel(L("检查更新", "Check now"), icon: "arrow.clockwise")
                                }
                                .buttonStyle(.plain)
                                .disabled(manualChecking)
                            }
                            updateCheckStatus
                        }
                    }
                }
                if settingsTab == .about {
                    // MARK: 开发者与致谢
                    PCLCard(title: L("开发者与致谢", "Developers & Credits"), icon: "heart.text.square",
                            subtitle: L("项目贡献者与开源依赖", "Contributors & open-source dependencies")) {
                        VStack(alignment: .leading, spacing: 14) {
                            // 开发者：头像在左，GitHub 主页在右
                            VStack(alignment: .leading, spacing: 10) {
                                HStack(spacing: 12) {
                                    developerAvatar
                                        .frame(width: 52, height: 52)
                                        .clipShape(Circle())
                                        .overlay(Circle().stroke(Color.white.opacity(0.6), lineWidth: 1))
                                        .shadow(color: Color.black.opacity(0.12), radius: 3, x: 0, y: 1)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("989xinye")
                                            .font(appFont(size: 15, weight: .semibold))
                                            .foregroundColor(Color(red: 0.15, green: 0.17, blue: 0.22))
                                        Text(L("开发者", "Developer"))
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    Button {
                                        if let u = URL(string: "https://github.com/989xinye") {
                                            NSWorkspace.shared.open(u)
                                        }
                                    } label: {
                                        pclButtonLabel(L("GitHub 主页", "GitHub profile"), icon: "arrow.up.right.square")
                                    }
                                    .buttonStyle(.plain)
                                }
                                creditLink(L("项目主页", "Project repository"),
                                           url: "https://github.com/989xinye/Barrel")
                            }

                            Divider()

                            // 特别致谢：开源图形后端
                            VStack(alignment: .leading, spacing: 8) {
                                Text(L("特别致谢", "Special thanks"))
                                    .font(appFont(size: 11, weight: .semibold))
                                    .foregroundColor(.secondary)
                                Text(L("感谢以下开源图形后端，让 Windows 游戏得以在 Apple Silicon 上运行。",
                                       "Thanks to these open-source graphics backends that let Windows games run on Apple Silicon."))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                creditLink("Wine",
                                           url: "https://github.com/wine-mirror/wine",
                                           desc: L("最重要的兼容层，Barrel 的一切都建立在它之上。",
                                                   "The compatibility layer Barrel is built upon."))
                                creditLink("DXVK",
                                           url: "https://github.com/doitsujin/dxvk",
                                           desc: L("基于 Vulkan 的 D3D9/10/11 翻译层。",
                                                   "Vulkan-based D3D9/10/11 translation layer."))
                                creditLink("DXMT",
                                           url: "https://github.com/3Shain/dxmt",
                                           desc: L("macOS / Wine 上 D3D11、D3D10 的 Metal 实现。",
                                                   "Metal-based D3D11/D3D10 implementation for macOS/Wine."))
                            }
                        }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // 设置页顶部标签栏：个性化 | 杂项 | 关于
    private var settingsTabBar: some View {
        HStack(spacing: 4) {
            settingsTabButton(.personalize, L("个性化", "Personalization"), icon: "paintpalette")
            settingsTabButton(.misc, L("杂项", "Miscellaneous"), icon: "slider.horizontal.3")
            settingsTabButton(.about, L("关于", "About"), icon: "info.circle")
        }
        .padding(4)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(red: 0.94, green: 0.95, blue: 0.96))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.black.opacity(0.08), lineWidth: 1)
        )
    }

    private func settingsTabButton(_ tab: SettingsTab, _ title: String, icon: String) -> some View {
        Button {
            settingsTab = tab
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(appFont(size: 12, weight: .medium))
                Text(title)
                    .font(appFont(size: 12, weight: .medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .foregroundColor(settingsTab == tab ? .white : Color(red: 0.15, green: 0.17, blue: 0.22))
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(settingsTab == tab ? PCLTheme.accent : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // 顶部大启动条（仿 PCL2 主页的「启动」按钮）
    // 智能启动：环境没初始化就先初始化，Steam 没装就自动下载安装，
    // 然后拉起 Steam。全程用进度条 + 小字反馈当前步骤。
    // MARK: 更新提示条（可关闭）
    //
    // 启动时 UpdateChecker 后台拉取 GitHub 最新 release，比对本地版本号。
    // 有新版本且未被用户关掉时，在启动箱正上方显示这条提示：
    // 点「下载更新」打开 DMG 直链，点「×」记住该版本、本次及后续启动不再弹。
    @ViewBuilder
    private var updateBanner: some View {
        if let info = updateChecker.availableUpdate {
            HStack(spacing: 12) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(appFont(size: 22))
                    .foregroundColor(PCLTheme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("发现新版本 ", "New version available ") + info.latestVersion)
                        .font(appFont(size: 13, weight: .semibold))
                    Text(L("建议更新到最新版本以获得改进与修复。",
                           "Update for the latest improvements and fixes."))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Button {
                    updateChecker.openDownload()
                } label: {
                    pclButtonLabel(L("下载更新", "Download"), icon: "arrow.down.circle")
                }
                .buttonStyle(.plain)
                Button {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        updateChecker.dismiss()
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(appFont(size: 10, weight: .semibold))
                        .foregroundColor(.secondary)
                        .frame(width: 22, height: 22)
                        .background(Color.black.opacity(0.06))
                        .cornerRadius(6)
                }
                .buttonStyle(.plain)
                .help(L("关闭提示", "Dismiss"))
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(PCLTheme.accent.opacity(0.10))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(PCLTheme.accent.opacity(0.25), lineWidth: 1)
            )
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    /// 手动检查进行中（用来禁用按钮）
    private var manualChecking: Bool {
        updateChecker.manualCheckState == .checking
    }

    /// 设置页「检查更新」的状态反馈行
    @ViewBuilder
    private var updateCheckStatus: some View {
        switch updateChecker.manualCheckState {
        case .idle:
            Text(L("已启用启动时自动检查更新。", "Automatic update check on launch is enabled."))
                .font(.caption)
                .foregroundColor(.secondary)
        case .checking:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(L("正在检查…", "Checking…"))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        case .upToDate:
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundColor(.green)
                Text(L("已是最新版本。", "You're up to date."))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        case .foundNew(let v):
            HStack(spacing: 6) {
                Image(systemName: "arrow.up.circle.fill")
                    .foregroundColor(PCLTheme.accent)
                Text(L("发现新版本 ", "New version available ") + v)
                    .font(.caption)
                Spacer()
                Button {
                    updateChecker.openDownload()
                } label: {
                    pclButtonLabel(L("下载", "Download"), icon: "arrow.down.circle")
                }
                .buttonStyle(.plain)
            }
        case .failed:
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundColor(.orange)
                Text(L("检查失败，请稍后重试。", "Check failed. Try again later."))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    private func launchHero(_ bottle: Bottle) -> some View {
        VStack(spacing: 12) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        if renamingBottle {
                            TextField(L("瓶子名称", "Bottle name"), text: $renameDraft)
                                .font(appFont(size: 18, weight: .bold))
                                .textFieldStyle(.roundedBorder)
                                .frame(maxWidth: 260)
                                .focused($renameFieldFocused)
                                .onSubmit {
                                    model.renameBottle(id: bottle.id, newName: renameDraft)
                                    renamingBottle = false
                                }
                                .onExitCommand { renamingBottle = false }
                            Button {
                                model.renameBottle(id: bottle.id, newName: renameDraft)
                                renamingBottle = false
                            } label: {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(appFont(size: 18))
                                    .foregroundColor(.green)
                            }
                            .buttonStyle(.plain)
                            Button {
                                renamingBottle = false
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(appFont(size: 18))
                                    .foregroundColor(.secondary)
                            }
                            .buttonStyle(.plain)
                        } else {
                            Text(bottle.name)
                                .font(appFont(size: 21, weight: .bold))
                            Button {
                                renameDraft = bottle.name
                                renamingBottle = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { renameFieldFocused = true }
                            } label: {
                                Image(systemName: "pencil")
                                    .font(appFont(size: 12, weight: .medium))
                                    .foregroundColor(.secondary)
                            }
                            .buttonStyle(.plain)
                            .disabled(model.busy)
                        }
                    }
                    .onChange(of: bottle.id) { _, _ in renamingBottle = false }
                    HStack(spacing: 6) {
                        Circle()
                            .fill(model.busy || model.waitingForWineWindow ? Color.orange : PCLTheme.launchGreen)
                            .frame(width: 7, height: 7)
                        Text(model.busy || model.waitingForWineWindow
                             ? (model.taskStatusText.isEmpty ? L("正在执行任务…", "Working…") : model.taskStatusText)
                             : L("就绪 · \(bottle.prefixURL.lastPathComponent)",
                                 "Ready · \(bottle.prefixURL.lastPathComponent)"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                Spacer()
                Button {
                    model.smartLaunch()
                } label: {
                    HStack(spacing: 8) {
                        if model.busy || model.waitingForWineWindow {
                            ProgressView()
                                .controlSize(.small)
                                .colorScheme(.dark)
                        } else {
                            Image(systemName: "play.fill")
                                .font(appFont(size: 14, weight: .bold))
                        }
                        Text(L("启动 Steam", "Launch Steam"))
                            .font(appFont(size: 16, weight: .bold))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 28)
                    .padding(.vertical, 12)
                    .background(
                        RoundedRectangle(cornerRadius: 12)
                            .fill(model.busy || model.waitingForWineWindow || !model.hasRuntime
                                  ? Color.gray.opacity(0.5)
                                  : PCLTheme.launchGreen)
                    )
                }
                .buttonStyle(.plain)
                .liquidGlassInteractive(enabled: appearance.liquidGlass, cornerRadius: 12)
                .disabled(model.busy || model.waitingForWineWindow || !model.hasRuntime)
            }

            // 智能启动进度条：任务进行中或等待 Wine 画面时都显示。
            // 注意不能只看 busy——「等待 Wine 画面」阶段 busy 已经结束，
            // 但进度条要停在 100% 并显示等待文案，所以两个状态任一都要显示。
            if let progress = model.taskProgress,
               model.busy || model.waitingForWineWindow {
                VStack(alignment: .leading, spacing: 5) {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .tint(progress >= 1.0 ? PCLTheme.launchGreen : PCLTheme.accent)
                    HStack(spacing: 5) {
                        if model.waitingForWineWindow {
                            ProgressView()
                                .controlSize(.mini)
                        }
                        Text(model.taskStatusText.isEmpty ? L("正在准备…", "Preparing…") : model.taskStatusText)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    Text(L("💡 尽量不要把游戏设置为「独占全屏」，否则容易遇到黑屏、画面错位等 bug——优先用「无边框窗口 / 全屏窗口模式」。",
                           "💡 Avoid Exclusive Fullscreen in-game — it causes black screens, misaligned video, etc. Prefer Borderless / Fullscreen Windowed."))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                .transition(.opacity)
            }
        }
        .padding(18)
        .background {
            GlassBackground(style: .card, cornerRadius: 14)
            PCLTheme.cardBackground
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .liquidGlassSurface(active: appearance.liquidGlass, cornerRadius: 14)
        .overlay {
            if !appearance.liquidGlass {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.white.opacity(0.55), lineWidth: 1)
            }
        }
        .shadow(color: Color.black.opacity(appearance.liquidGlass ? 0.06 : 0.10), radius: appearance.liquidGlass ? 12 : 8, x: 0, y: 3)
        .animation(.easeInOut(duration: 0.25), value: model.taskProgress)
    }

    private var backendPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("", selection: Binding<GraphicsBackend>(
                get: { model.selectedBottle?.graphics ?? GraphicsBackend.auto },
                set: { model.setGraphics($0) }
            )) {
                ForEach(GraphicsBackend.allCases) { backend in
                    Text(backend.title).tag(backend)
                }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            if let backend = model.selectedBottle?.graphics {
                Text(backend.detail)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    private var windowsVersionPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("", selection: Binding<String>(
                get: { model.selectedBottle?.windowsVersion ?? "win10" },
                set: { model.setWindowsVersion($0) }
            )) {
                Text("Windows 10").tag("win10")
                Text("Windows 7").tag("win7")
                Text("Windows XP").tag("winxp")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Text(L("旧程序选 win7 / winxp 兼容档；多数新游戏保持 win10。",
                   "Use win7 / winxp for old apps; keep win10 for most modern games."))
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    private var steamCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 初始化环境 / 安装 Steam 的按钮已删除：
            // 第一次点「启动 Steam」时 smartLaunch 会自动完成环境初始化和 Steam 安装。
            Text(L("首次启动会自动初始化环境并安装 Steam，无需手动操作。",
                   "First launch sets up the environment and installs Steam automatically."))
                .font(.caption)
                .foregroundColor(.secondary)
            // Steam 渲染模式：默认档已是实测最稳的组合
            Text(L("渲染模式", "Render mode"))
                .font(appFont(size: 12, weight: .semibold))
            Picker("", selection: Binding<SteamRenderMode>(
                get: { model.selectedBottle?.effectiveRenderMode ?? SteamRenderMode.envFix },
                set: { model.setRenderMode($0) }
            )) {
                ForEach(SteamRenderMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            if let mode = model.selectedBottle?.effectiveRenderMode {
                Text(mode.detail)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    private var localExeCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("选一个 Windows 程序（.exe）或包含程序及依赖库的文件夹，直接用当前瓶子的 Wine 打开。",
                   "Pick a Windows program (.exe) or a folder containing the program and its dependencies, and open it with this bottle's Wine."))
                .font(.caption)
                .foregroundColor(.secondary)
            HStack(spacing: 10) {
                Button {
                    model.pickLocalExe()
                } label: {
                    pclButtonLabel(L("选择程序或文件夹", "Choose program or folder"), icon: "folder")
                }
                .buttonStyle(.plain)
                .disabled(model.busy)
                Button {
                    model.runLocalExe()
                } label: {
                    pclButtonLabel(L("运行", "Run"), icon: "play")
                }
                .buttonStyle(.plain)
                .disabled(model.busy || !model.hasRuntime || model.lastLocalExe.isEmpty)
                if !model.lastLocalExe.isEmpty {
                    Text(model.lastLocalExe)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                Spacer()
            }
            Text(L("💡 选文件夹时，会自动扫描其中的 .exe 并让你选择要运行哪个；程序会以该文件夹为工作目录启动，能找到同目录下的 DLL 依赖。",
                   "💡 When you pick a folder, it scans for .exe files and lets you choose which to run; the program launches with that folder as its working directory, so it can find DLLs in the same folder."))
                .font(.caption2)
                .foregroundColor(.secondary)
        }
    }

    private var repairCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    model.repairSteam()
                } label: {
                    pclButtonLabel(L("一键修复 Steam", "One-click Steam repair"), icon: "bandage")
                }
                .buttonStyle(.plain)
                .disabled(model.busy || !model.hasRuntime)
                Button {
                    model.clearSteamCache()
                } label: {
                    pclButtonLabel(L("清理界面缓存", "Clear UI cache"), icon: "sparkles")
                }
                .buttonStyle(.plain)
                .disabled(model.busy)
                Spacer()
            }
            Text(L("黑屏的真正原因：Steam 界面由 steamwebhelper.exe（内嵌 Chromium）渲染，它在 Wine 下起不来就只剩一个空壳。与图形后端无关——图形后端管的是游戏的 D3D 渲染，所以三个都轮着换也是黑的。「一键修复」会清缓存、杀残留进程、装字体，并注入 CEF 必需的环境变量。卡死无响应时用启动箱下方的「结束瓶子进程」。",
                   "Why the black screen: Steam's UI is drawn by steamwebhelper.exe (embedded Chromium). If it fails to start under Wine you get an empty shell. This is unrelated to the graphics backend — that only affects a game's D3D rendering, which is why switching between all three still stays black. One-click repair clears caches, kills leftover processes, installs fonts and injects the env vars CEF needs. If it hangs, use \"Kill bottle processes\" below the launch box."))
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    private var maintenanceCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    model.cleanWineCache()
                } label: {
                    pclButtonLabel(L("清理 Wine 缓存", "Clean Wine cache"), icon: "trash")
                }
                .buttonStyle(.plain)
                .disabled(model.busy || !model.hasRuntime)
                Spacer()
            }
            Text(L("清空瓶子的临时目录、崩溃转储、系统更新下载缓存与注册表临时文件。清理时会先结束瓶子里的进程（完成后再点「启动 Steam」即可），游戏存档、Steam 登录数据、字体与 shader 缓存都不会动。",
                   "Clears the bottle's temp folders, crash dumps, system update download cache and registry temp files. It ends the bottle's processes first (just hit Launch Steam afterwards). Saves, Steam login data, fonts and shader caches are untouched."))
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    private var emptyBottleHint: some View {
        PCLCard(title: L("还没有瓶子", "No bottles yet"), icon: "shippingbox") {
            Text(L("在左侧栏点「＋」新建一个瓶子，即可开始使用。",
                   "Click \"+\" in the sidebar to create a bottle and get started."))
                .font(.body)
                .foregroundColor(.secondary)
        }
        .padding(.top, 40)
    }

    // MARK: 运行时页

    private var runtimesPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PCLCard(title: L("Wine 运行时", "Wine runtimes"), icon: "wineglass",
                        subtitle: L("点击一行切换当前使用", "Click a row to switch")) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L("带「测试版」徽章的运行时装了 DXMT 图形层（D3D11 直连 Metal），Unity 等要求高图形级别的游戏能正常跑（普通版只支持到 D3D 9.3，会闪退）；个别程序可能不兼容，出问题就切回无徽章的版本。带「内置」徽章的是随 App 自带、开箱即用的运行时。也可以把自己的 Wine 解压到 ~/Library/Application Support/Barrel/runtimes/ 后点「重新扫描」，缺的系统库会自动补齐。",
                               "Runtimes badged \"Experimental\" ship DXMT (D3D11 straight to Metal), so games needing a higher feature level — Unity titles for example — actually run (the plain build only reaches D3D 9.3 and crashes). A few programs may be incompatible; switch back to an unbadged one if so. Runtimes badged \"Bundled\" ship with the app and work out of the box. You can also unzip your own Wine into ~/Library/Application Support/Barrel/runtimes/ and hit Rescan; missing system libraries are fixed automatically."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                        HStack(spacing: 10) {
                            Button {
                                model.scanRuntimes()
                            } label: {
                                pclButtonLabel(L("重新扫描", "Rescan"), icon: "arrow.clockwise")
                            }
                            .buttonStyle(.plain)
                            Button {
                                model.addRuntimeViaPanel()
                            } label: {
                                pclButtonLabel(L("添加本地目录", "Add local folder"), icon: "plus.folder")
                            }
                            .buttonStyle(.plain)
                            Spacer()
                        }
                        if model.runtimes.isEmpty {
                            Text(L("没有找到任何 Wine 运行时。", "No Wine runtime found."))
                                .foregroundColor(.orange)
                        } else {
                            VStack(spacing: 6) {
                                ForEach(model.runtimes) { runtime in
                                    runtimeRow(runtime)
                                }
                            }
                        }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func runtimeRow(_ runtime: WineRuntime) -> some View {
        let isSelected: Bool = (model.selectedRuntimeID == runtime.id)
        return Button {
            model.selectedRuntimeID = runtime.id
        } label: {
            HStack(spacing: 10) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundColor(isSelected ? PCLTheme.accent : Color.secondary.opacity(0.4))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(runtime.name).bold()
                        if runtime.isExperimental {
                            pclBadge(L("测试版", "Experimental"), background: .orange)
                        }
                        if runtime.isBundled {
                            pclBadge(L("内置", "Bundled"), background: PCLTheme.accent)
                        }
                    }
                    Text(runtime.rootPath.path)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(isSelected ? PCLTheme.accent.opacity(0.10) : Color(nsColor: .windowBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(isSelected ? PCLTheme.accent : Color.secondary.opacity(0.2), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .liquidGlassInteractive(enabled: appearance.liquidGlass, cornerRadius: 10)
    }

    // MARK: 诊断页

    private var diagnosticsPane: some View {
        VStack(spacing: 14) {
            PCLCard(title: L("环境自检", "Environment check"), icon: "stethoscope",
                    subtitle: L("遇到问题先看这里", "Look here first when things break")) {
                VStack(alignment: .leading, spacing: 10) {
                    Button {
                        model.copyReport()
                    } label: {
                        pclButtonLabel(L("复制报告", "Copy report"), icon: "doc.on.doc")
                    }
                    .buttonStyle(.plain)
                    ScrollView {
                        Text(model.diagnosticsReport.isEmpty ? L("正在生成报告…", "Generating report…") : model.diagnosticsReport)
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: .infinity)
                }
            }
            .padding(20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { model.refreshReport() }
    }

    // MARK: 日志

    private var logPane: some View {
        VStack(spacing: 0) {
            // 标题条：整条可点，右侧箭头指示展开/收起
            HStack(spacing: 10) {
                Image(systemName: "terminal")
                    .font(appFont(size: 11))
                    .foregroundColor(.secondary)
                Text(L("操作日志", "Activity log"))
                    .font(.caption).bold()
                if !logCollapsed {
                    Text(L("后台默默记录，可一键导出", "Recorded in the background, exportable"))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                } else {
                    // 收起时把最新一行日志露出来，不用展开也能瞄一眼
                    Text(lastLogLine)
                        .font(appFont(size: 10, design: .monospaced))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                Spacer()
                if !logCollapsed {
                    Button(L("导出日志", "Export log")) { model.exportLog() }
                        .controlSize(.small)
                }
                Button {
                    withAnimation(.easeInOut(duration: 0.22)) {
                        logCollapsed.toggle()
                    }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(appFont(size: 11, weight: .semibold))
                        .foregroundColor(.secondary)
                        .rotationEffect(.degrees(logCollapsed ? 180 : 0))
                        .frame(width: 22, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 5)
                                .fill(Color.black.opacity(0.06))
                        )
                }
                .buttonStyle(.plain)
                .help(logCollapsed ? L("展开日志", "Expand log") : L("收起日志", "Collapse log"))            }
            .padding(.horizontal, 10)
            .padding(.top, 6)
            .padding(.bottom, 4)
            .contentShape(Rectangle())

            if !logCollapsed {
                ScrollView {
                    Text(model.log.isEmpty ? L("（还没有操作日志）", "(no activity yet)") : model.log)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .transition(.opacity)
            }
        }
        .frame(height: logCollapsed ? 34 : 170)
        .background {
            GlassBackground(style: .card)
            Color.black.opacity(0.10)
        }
    }

    /// 收起状态下显示的最近一条日志
    private var lastLogLine: String {
        let lines = model.log.split(separator: "\n", omittingEmptySubsequences: true)
        guard let last = lines.last else { return L("（暂无日志）", "(no log)") }
        return String(last)
    }

    // MARK: 小组件

    /// 配色速览小色块
    private func colorSwatch(_ label: String, _ color: Color) -> some View {
        VStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 6)
                .fill(color)
                .frame(width: 44, height: 26)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.black.opacity(0.12), lineWidth: 1)
                )
            Text(label)
                .font(appFont(size: 9))
                .foregroundColor(.secondary)
        }
    }

    private func pclButtonLabel(_ title: String, icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(appFont(size: 11, weight: .medium))
            Text(title)
                .font(appFont(size: 12, weight: .medium))
        }
        // 全部用静态颜色：Color(nsColor:) 这类动态色会按系统深色外观解析，
        // 在强制浅色的界面上会算出「深底 + 浅描边」的怪异白圈。
        .foregroundColor(Color(red: 0.15, green: 0.17, blue: 0.22))
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(red: 0.94, green: 0.95, blue: 0.96))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.black.opacity(0.08), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .liquidGlassInteractive(enabled: appearance.liquidGlass, cornerRadius: 8)
    }

    // 可点击的致谢链接行：点一下用默认浏览器打开项目地址
    private func creditLink(_ label: String, url: String, desc: String? = nil) -> some View {
        Button {
            if let u = URL(string: url) { NSWorkspace.shared.open(u) }
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(label)
                        .font(appFont(size: 12, weight: .medium))
                        .foregroundColor(Color(red: 0.15, green: 0.17, blue: 0.22))
                    if let desc = desc {
                        Text(desc)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer()
                Image(systemName: "arrow.up.right.square")
                    .font(appFont(size: 11))
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color(red: 0.94, green: 0.95, blue: 0.96))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.black.opacity(0.08), lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // 开发者头像（随 App 打包在 Contents/Resources/DeveloperAvatar.jpeg）
    @ViewBuilder
    private var developerAvatar: some View {
        if let url = Bundle.main.url(forResource: "DeveloperAvatar", withExtension: "jpeg"),
           let img = NSImage(contentsOfFile: url.path) {
            Image(nsImage: img)
                .resizable()
                .scaledToFill()
        } else {
            Image(systemName: "person.circle.fill")
                .resizable()
                .scaledToFit()
                .foregroundColor(PCLTheme.accent)
        }
    }

    private func pclBadge(_ text: String, background: Color) -> some View {
        Text(text)
            .font(appFont(size: 9, weight: .semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(background)
            .cornerRadius(4)
    }
}

extension AppModel.Tab {
    var icon: String {
        switch self {
        case .bottles:
            return "shippingbox"
        case .runtimes:
            return "wineglass"
        case .diagnostics:
            return "stethoscope"
        case .settings:
            return "gearshape"
        }
    }
}

// MARK: - 个性化配色面板

struct PersonalizePanel: View {
    @EnvironmentObject var store: AppearanceStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Image(systemName: "paintpalette.fill")
                    .font(appFont(size: 18))
                    .foregroundColor(store.accent)
                Text(L("个性化配色", "Personalization"))
                    .font(appFont(size: 18, weight: .bold))
                Spacer()
                Button(L("完成", "Done")) { dismiss() }
                    .buttonStyle(.plain)
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 8).fill(store.accent)
                    )
            }

            // 预设方案
            VStack(alignment: .leading, spacing: 8) {
                Text(L("预设方案", "Presets"))
                    .font(appFont(size: 13, weight: .semibold))
                HStack(spacing: 8) {
                    ForEach(ColorPreset.all) { preset in
                        Button {
                            store.apply(preset)
                        } label: {
                            VStack(spacing: 5) {
                                HStack(spacing: 0) {
                                    Rectangle().fill(Color(hexString: preset.accent) ?? .blue)
                                    Rectangle().fill(Color(hexString: preset.launch) ?? .green)
                                    Rectangle().fill(Color(hexString: preset.sidebar) ?? .black)
                                }
                                .frame(height: 20)
                                .clipShape(RoundedRectangle(cornerRadius: 5))
                                Text(preset.displayName)
                                    .font(appFont(size: 10))
                                    .foregroundColor(.secondary)
                            }
                            .frame(width: 66)
                            .padding(6)
                            .background(
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(Color.black.opacity(0.04))
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                }
            }

            Divider()

            // 自由调色
            VStack(alignment: .leading, spacing: 12) {
                Text(L("自由调色", "Custom colors"))
                    .font(appFont(size: 13, weight: .semibold))
                colorRow(L("主色（图标 / 选中 / 进度）", "Accent (icons / selection / progress)"), hex: $store.accentHex)
                colorRow(L("启动按钮", "Launch button"), hex: $store.launchHex)
                colorRow(L("侧栏底色", "Sidebar color"), hex: $store.sidebarHex)
                colorRow(L("卡片底色", "Card color"), hex: $store.cardHex)
            }

            Divider()

            // 液态玻璃效果
            VStack(alignment: .leading, spacing: 10) {
                Text(L("液态玻璃", "Liquid Glass"))
                    .font(appFont(size: 13, weight: .semibold))
                Text(L("增强窗口的毛玻璃模糊效果，界面更通透。", "Enhances window backdrop blur for a more translucent look."))
                    .font(appFont(size: 11))
                    .foregroundColor(.secondary)
                Toggle(L("启用液态玻璃", "Enable Liquid Glass"), isOn: $store.liquidGlass)
                    .toggleStyle(.switch)
            }

            Divider()

            // 实时预览
            VStack(alignment: .leading, spacing: 8) {
                Text(L("预览", "Preview"))
                    .font(appFont(size: 13, weight: .semibold))
                HStack(spacing: 12) {
                    // 迷你侧栏
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Barrel")
                            .font(appFont(size: 10, weight: .bold))
                            .foregroundColor(.white)
                        Text(L("瓶子", "Bottles"))
                            .font(appFont(size: 9))
                            .foregroundColor(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(store.sidebarHighlight)
                            )
                    }
                    .padding(8)
                    .frame(width: 82, alignment: .leading)
                    .background(
                        ZStack {
                            GlassBackground(style: .sidebar)
                            store.sidebarTint
                        }
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                    // 迷你卡片 + 启动按钮
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(L("我的瓶子", "My bottle"))
                                .font(appFont(size: 10, weight: .bold))
                            Text(L("就绪", "Ready"))
                                .font(appFont(size: 8))
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Text(L("▶ 启动", "▶ Launch"))
                            .font(appFont(size: 10, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 6).fill(store.launch)
                            )
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity)
                    .background(
                        ZStack {
                            GlassBackground(style: .card)
                            store.cardTint
                        }
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }

            HStack {
                Button {
                    store.reset()
                } label: {
                    Text(L("恢复默认", "Reset to default"))
                        .font(appFont(size: 12))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 7)
                                .fill(Color.black.opacity(0.05))
                        )
                }
                .buttonStyle(.plain)
                .disabled(store.isDefault)
                Spacer()
                Text(L("改动会立即生效并自动保存", "Changes apply instantly and save automatically"))
                    .font(appFont(size: 10))
                    .foregroundColor(.secondary)
            }
        }
        .padding(22)
        .frame(width: 520)
        .background(
            ZStack {
                GlassBackground(style: .page)
                Color.white.opacity(0.75)
            }
        )
        .preferredColorScheme(.light)
    }

    /// 一行：标题 + 色块选择器 + 十六进制输入
    private func colorRow(_ title: String, hex: Binding<String>) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(appFont(size: 12))
                .frame(width: 170, alignment: .leading)
            ColorPicker("", selection: Binding(
                get: { Color(hexString: hex.wrappedValue) ?? .gray },
                set: { hex.wrappedValue = $0.hexString }
            ), supportsOpacity: false)
            .labelsHidden()
            TextField("#RRGGBB", text: hex)
                .textFieldStyle(.roundedBorder)
                .font(appFont(size: 11, design: .monospaced))
                .frame(width: 96)
            Spacer()
        }
    }
}
