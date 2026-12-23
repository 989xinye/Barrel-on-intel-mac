import Foundation
import AppKit
import UniformTypeIdentifiers
// ObservableObject / @Published 属于 Combine，只 import Foundation+AppKit
// 是拿不到的，必须显式引入，否则整个 AppModel 都无法编译。
import Combine

// MARK: - 应用状态

final class AppModel: ObservableObject {

    enum Tab: String, CaseIterable, Identifiable {
        case bottles
        case runtimes
        case diagnostics
        case settings

        var id: String { rawValue }

        var title: String {
            switch self {
            case .bottles:
                return L("瓶子", "Bottles")
            case .runtimes:
                return L("运行时", "Runtimes")
            case .diagnostics:
                return L("诊断", "Diagnostics")
            case .settings:
                return L("设置", "Settings")
            }
        }
    }

    // 界面状态
    @Published var tab: Tab = .bottles
    @Published var bottles: [Bottle] = []
    /// 瓶子目录的文件系统监听：手动把瓶子文件夹放进 bottles/ 时自动检测加入。
    private var bottlesDirMonitor: DispatchSourceFileSystemObject?
    @Published var runtimes: [WineRuntime] = []
    @Published var selectedBottleID: UUID?
    @Published var selectedRuntimeID: String?
    @Published var log: String = ""
    @Published var errorMessage: String?
    /// 上次选过的本地 exe 路径，界面上回显用，省得每次都要重新找
    @Published var lastLocalExe: String = ""
    /// 打开后 Wine 会把错误信息打到日志里。排查黑屏/字体问题时用。
    @Published var verboseLog: Bool = false

    // MARK: 按瓶子隔离的任务状态
    //
    // 之前 taskProgress / busy 是全局单例：在瓶子 B 上启动 Steam，
    // 切回瓶子 A 时照样看到 B 的进度条和「正在等待 Wine」——串台了。
    // 这里改成以瓶子 UUID 为键的字典，界面上只读「当前选中瓶子」那一份。

    /// 每个瓶子是否正在执行任务（启动 Steam、装环境、修复…）
    @Published private var busyByBottle: [UUID: Bool] = [:]
    /// 每个瓶子的进度条：nil = 该瓶子无进度
    @Published private var progressByBottle: [UUID: Double] = [:]
    /// 每个瓶子的进度说明文字
    @Published private var statusByBottle: [UUID: String] = [:]
    /// 每个瓶子是否在「等待 Wine 画出窗口」
    @Published private var waitingByBottle: [UUID: Bool] = [:]

    /// 当前选中瓶子是否忙碌
    var busy: Bool {
        guard let id = selectedBottleID else { return false }
        return busyByBottle[id] ?? false
    }

    /// 当前选中瓶子的进度（nil = 不显示进度条）
    var taskProgress: Double? {
        guard let id = selectedBottleID else { return nil }
        return progressByBottle[id]
    }

    /// 当前选中瓶子的进度说明
    var taskStatusText: String {
        guard let id = selectedBottleID else { return "" }
        return statusByBottle[id] ?? ""
    }

    /// 当前选中瓶子是否在等待 Wine 画面
    var waitingForWineWindow: Bool {
        guard let id = selectedBottleID else { return false }
        return waitingByBottle[id] ?? false
    }
    /// 性能面板开关：右上角置顶小窗实时显示游戏 CPU/内存/GPU/时长。
    @Published var perfOverlay: Bool = UserDefaults.standard.bool(forKey: "perfOverlay") {
        didSet {
            UserDefaults.standard.set(perfOverlay, forKey: "perfOverlay")
            if perfOverlay {
                PerfOverlayController.shared.show()
                enableCS2InGameFPS()
            } else {
                PerfOverlayController.shared.hide()
            }
        }
    }

    /// 开启性能面板时，顺手给 CS2 写入 cl_showfps——帧数没法跨进程采集，
    /// 让游戏自己在它窗口的右上角画帧数，和我们的小窗拼成完整面板。
    private func enableCS2InGameFPS() {
        let fm = FileManager.default
        for bottle in bottles {
            let cfgDir = bottle.prefixURL.appendingPathComponent(
                "drive_c/Program Files (x86)/Steam/steamapps/common/Counter-Strike Global Offensive/game/csgo/cfg",
                isDirectory: true)
            guard fm.fileExists(atPath: cfgDir.path) else { continue }
            let file = cfgDir.appendingPathComponent("autoexec.cfg")
            let current = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            if current.contains("cl_showfps") { continue }  // 尊重已有配置
            let text = current + (current.isEmpty || current.hasSuffix("\n") ? "" : "\n")
                + "cl_showfps 1\n"
            do {
                try text.write(to: file, atomically: true, encoding: .utf8)
                appendLog(L("已为 CS2 开启游戏内帧数显示（cl_showfps 1，游戏右上角）",
    "Enabled CS2 in-game FPS counter (cl_showfps 1, top-right)"))
            } catch {
                appendLog(L("⚠️ 写入 CS2 帧数显示失败：", "⚠️ Failed to enable CS2 FPS counter: ") + error.localizedDescription)
            }
        }
    }

    /// 扫描 Wine 运行时中（启动或点「重新扫描」时为 true），界面据此显示进度提示
    @Published var scanningRuntimes: Bool = false

    // MARK: 派生状态

    var selectedBottle: Bottle? {
        guard let selectedBottleID else { return nil }
        return bottles.first { $0.id == selectedBottleID }
    }

    var selectedRuntime: WineRuntime? {
        guard let selectedRuntimeID else { return nil }
        return runtimes.first { $0.id == selectedRuntimeID }
    }

    var hasRuntime: Bool {
        return !runtimes.isEmpty
    }

    // MARK: 硬件检测

    /// 硬件检测结果——首次启动自动扫描，设置页可手动重新检测。
    @Published var hardwareProfile: HardwareProfile?

    /// 是否已在首次启动时自动应用过推荐配置
    private let hardwareScannedKey = "hardware.scanned"

    /// 扫描硬件并（首次启动时）自动应用推荐配置。
    /// sysctl 调用耗时微秒级，可在主线程直接执行。
    func scanHardware(force: Bool = false) {
        let alreadyScanned = UserDefaults.standard.bool(forKey: hardwareScannedKey)
        let profile = HardwareProfile.scan()
        hardwareProfile = profile

        appendLog(L("硬件检测：", "Hardware: ") + profile.displayChip
                  + " (" + profile.tier.displayName + "), "
                  + String(profile.ramGB) + "GB, "
                  + String(profile.cpuCores) + L(" 核", " cores"))

        // 首次启动或强制重新检测时，自动应用推荐配置
        if !alreadyScanned || force {
            applyRecommendedSettings(profile)
            UserDefaults.standard.set(true, forKey: hardwareScannedKey)
        }
    }

    /// 按硬件档位自动调整最优配置
    private func applyRecommendedSettings(_ profile: HardwareProfile) {
        let tier = profile.tier

        // 1. 液态玻璃：旗舰/高性能/标准 → 开启；基础 → 关闭
        let store = AppearanceStore.shared
        if store.liquidGlass != tier.liquidGlassRecommended {
            store.liquidGlass = tier.liquidGlassRecommended
            appendLog(L("已根据硬件", "Auto ") + (tier.liquidGlassRecommended ? L("开启液态玻璃", "enabled Liquid Glass") : L("关闭液态玻璃", "disabled Liquid Glass"))
                      + "（" + profile.displayChip + "）")
        }

        // 2. 已有瓶子：补上推荐渲染模式（只在用户从未手动设过时）
        for i in bottles.indices {
            if bottles[i].renderMode == nil {
                bottles[i].renderMode = tier.recommendedRenderMode
            }
        }
        if !bottles.isEmpty { saveState() }

        appendLog(L("自动优化完成：", "Auto-optimization complete: ") + tier.optimizationSummary)
    }

    // MARK: 启动

    func start() {
        AppPaths.prepare()
        // 开始后台默默记录：应用一启动就记，「新建瓶子」时会再开一份新文件，
        // 那份新文件正好覆盖"新建瓶子之后"的所有日志。
        SessionLogger.shared.startSession(reason: L("应用启动", "App launch"))
        loadState()
        // 扫描瓶子目录，把手动放进去的瓶子文件夹补进列表（后台跑，不挡 UI）
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.scanBottles()
        }
        // 实时监听瓶子目录：手动加入瓶子文件夹时自动检测
        startBottlesDirWatch()
        // 硬件检测：首次启动自动扫描芯片型号/内存/核心数，按档位应用最优配置
        scanHardware()
        // 运行时扫描放后台：早期它在主线程同步跑，且内含 wine 子进程探测，
        // 启动会卡 4-7 秒（首次还会创建 ~/.wine 前缀卡更久）——用户看到的
        // “疯狂加载”就是它。现在扫描只做文件操作并跑在后台，UI 立即可交互。
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.scanRuntimes()
        }
        // 检查更新：后台静默拉取 GitHub 最新 release，有新版本时在「瓶子」页
        // 启动箱上方弹出一条可关闭的提示条。网络失败一律静默，不影响主功能。
        UpdateChecker.shared.checkForUpdatesIfNeeded()

        // 恢复上次的性能面板状态（开关翻转由 didSet 负责启停悬浮窗）
        if perfOverlay {
            PerfOverlayController.shared.show()
            enableCS2InGameFPS()
        }
    }

    // MARK: 日志

    func appendLog(_ text: String) {
        let stamp = DateFormatter.localizedString(from: Date(),
                                                  dateStyle: .none,
                                                  timeStyle: .medium)
        let line = "[" + stamp + "] " + text
        // 后台任务（看门狗、启动流程）也会写日志，@Published 必须回主线程改
        if Thread.isMainThread {
            log = log + line + "\n"
        } else {
            DispatchQueue.main.async { self.log = self.log + line + "\n" }
        }
        // 同步写进后台日志文件（内部走串行队列，不阻塞界面）
        SessionLogger.shared.append(line)
    }

    // MARK: 日志导出

    /// 导出日志：把后台默默记录的日志文件存成 .txt，方便发给别人排查问题。
    ///
    /// 「新建瓶子」会新开一份日志文件，所以导出的内容
    /// 正好就是"从新建瓶子开始"的全部记录。
    func exportLog() {
        let panel = NSSavePanel()
        panel.title = L("导出日志", "Export log")
        panel.message = L("保存从最近一次新建瓶子开始的全部日志", "Save all logs since the last bottle was created")
        panel.allowedContentTypes = [UTType.plainText]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = L("Barrel日志-", "Barrel-log-") + fileStamp() + ".txt"

        guard panel.runModal() == .OK, let url = panel.url else {
            appendLog(L("已取消导出日志", "Log export cancelled"))
            return
        }

        // 优先用后台记录的文件；万一还没开始记录（理论上不会），退回内存里的日志
        let text = SessionLogger.shared.currentContent() ?? log
        let content = text.isEmpty ? L("（这段时间没有产生任何日志）\n", "(no log was produced in this period)\n") : text

        do {
            try Data(content.utf8).write(to: url)
            appendLog(L("日志已导出：", "Log exported: ") + url.path)
        } catch {
            errorMessage = L("导出日志失败：", "Failed to export log: ") + error.localizedDescription
            appendLog(L("❌ 导出日志失败：", "❌ Failed to export log: ") + error.localizedDescription)
        }
    }

    /// 文件名用的时间戳，例如 20261107-143622
    private func fileStamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }

    // MARK: 导出（瓶子 / 整个应用+数据，7z 或 zip）

    @Published var exportFormat: ExportFormat = .zip
    @Published var exportSelection: String = "__appdata__"
    @Published var exportStatus: String = ""
    @Published var exporting: Bool = false

    func runExport() {
        let appData = (exportSelection == "__appdata__")
        let bottle: Bottle? = appData ? nil : bottles.first { $0.id.uuidString == exportSelection }
        if !appData && bottle == nil {
            exportStatus = L("请先选择要导出的瓶子", "Pick a bottle to export first")
            return
        }
        let format = exportFormat
        let name = Exporter.suggestName(bottleName: bottle?.name, appAndData: appData, format: format)
        let panel = NSSavePanel()
        panel.title = L("导出", "Export")
        panel.message = L("选择保存位置", "Choose where to save")
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = name
        guard panel.runModal() == .OK, let dest = panel.url else {
            exportStatus = L("已取消导出", "Export cancelled")
            return
        }
        exporting = true
        exportStatus = L("正在打包…（大瓶子或整个应用可能需要几分钟）", "Archiving… (large bottles or the whole app may take a few minutes)")
        let bottleCopy = bottle
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                if appData {
                    try Exporter.archiveAppAndData(dest: dest, format: format)
                } else if let b = bottleCopy {
                    try Exporter.archiveBottle(b, dest: dest, format: format)
                }
                DispatchQueue.main.async {
                    self.exporting = false
                    self.exportStatus = L("✅ 已导出：", "✅ Exported: ") + dest.path
                    self.appendLog(L("导出完成：", "Export done: ") + dest.path)
                }
            } catch {
                DispatchQueue.main.async {
                    self.exporting = false
                    self.exportStatus = L("❌ 失败：", "❌ Failed: ") + error.localizedDescription
                    self.appendLog(L("❌ 导出失败：", "❌ Export failed: ") + error.localizedDescription)
                }
            }
        }
    }

    // MARK: 持久化

    private struct Persisted: Codable {
        var bottles: [Bottle]
        var selectedBottleID: UUID?
        var selectedRuntimeID: String?
    }

    private func loadState() {
        guard let data = try? Data(contentsOf: AppPaths.stateFile) else { return }
        guard let saved = try? JSONDecoder().decode(Persisted.self, from: data) else { return }
        bottles = saved.bottles
        selectedBottleID = saved.selectedBottleID
        selectedRuntimeID = saved.selectedRuntimeID
    }

    private func saveState() {
        let payload = Persisted(bottles: bottles,
                                selectedBottleID: selectedBottleID,
                                selectedRuntimeID: selectedRuntimeID)
        guard let data = try? JSONEncoder().encode(payload) else { return }
        try? data.write(to: AppPaths.stateFile)
    }

    // MARK: 运行时发现

    func scanRuntimes() {
        // 扫描可能从后台线程（启动）或主线程（重新扫描按钮）进入，置位统一回主线程
        DispatchQueue.main.async { [weak self] in
            self?.scanningRuntimes = true
        }
        var found: [WineRuntime] = []
        var bases: [URL] = []

        // 0) App 内置运行时（Barrel.app/Contents/Runtime/）——开箱即用，最高优先。
        //    CrossOver 系构建（WS12Wine/Sikarugir）在 macOS 上跑 Steam 最稳。
        let fm = FileManager.default
        if let bundled = try? fm.contentsOfDirectory(at: AppPaths.bundledRuntimeDir,
                                                     includingPropertiesForKeys: nil) {
            bases.append(contentsOf: bundled.filter { $0.hasDirectoryPath }.sorted { $0.lastPathComponent < $1.lastPathComponent })
        }

        // 1) 用户自己的运行时仓库（~/Library/Application Support/Barrel/runtimes/，
        //    每套一个子目录）。推荐放 CrossOver 系构建（WS12Wine/Sikarugir）。
        if let entries = try? fm.contentsOfDirectory(at: AppPaths.runtimesDir,
                                                     includingPropertiesForKeys: nil) {
            bases.append(contentsOf: entries.filter { $0.hasDirectoryPath })
        }
        bases.append(AppPaths.runtimesDir)

        // 2) 常见安装位置
        bases.append(contentsOf: [
            URL(fileURLWithPath: "/Applications/Whisky.app/Contents/Resources/Wine"),
            URL(fileURLWithPath: "/Applications/Whisky.app/Contents/Resources/wine"),
            URL(fileURLWithPath: "/Applications/CrossOver.app/Contents/SharedSupport/CrossOver"),
            URL(fileURLWithPath: "/Applications/CrossOver.app/Contents/SharedSupport/CrossOver/lib64/cxoffice"),
            URL(fileURLWithPath: "/Library/Frameworks/Wineskin.framework/Versions/A/Resources/wine"),
            URL(fileURLWithPath: "/opt/homebrew/opt/wine-stable"),
            URL(fileURLWithPath: "/usr/local/opt/wine-stable"),
            URL(fileURLWithPath: "/opt/homebrew/bin"),
            URL(fileURLWithPath: "/usr/local/bin")
        ])

        for base in bases {
            guard var runtime = makeRuntime(root: base) else { continue }
            guard !found.contains(where: { $0.id == runtime.id }) else { continue }
            // 扫得到还得跑得动：wineserver 起不来的先自动修，修不好的跳过
            guard RuntimeFixer.repairIfNeeded(runtime, log: appendLog) else { continue }
            runtime.isBundled = base.path.hasPrefix(AppPaths.bundledRuntimeDir.path)
            // DXMT 特征：nvngx.dll 只有 DXMT 构建带（wine builtin 没有这个文件）
            let dxmtMarker = runtime.rootPath
                .appendingPathComponent("lib/wine/x86_64-windows/nvngx.dll")
            runtime.isExperimental = fm.fileExists(atPath: dxmtMarker.path)
            found.append(runtime)
        }

        // 内置的排前面，界面上优先展示、默认选用
        found.sort {
            let a = $0.isBundled ? 0 : 1, b = $1.isBundled ? 0 : 1
            return a != b ? a < b : $0.rootPath.path < $1.rootPath.path
        }

        // 扫描可能跑在后台（start() 里 dispatch），@Published 赋值必须回主线程
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.runtimes = found
            self.scanningRuntimes = false
            // 选中的运行时已经不存在时（目录被删、旧版本误选过），
            // 自动切到最稳的内置运行时，别让界面停在指向空气的选择上。
            if !found.contains(where: { $0.id == self.selectedRuntimeID }) {
                // DXMT（实验性）运行时不做默认选用：默认选无 DXMT 的内置运行时（如 Wine-11.21）。
                // 带 DXMT 的 WS12Wine/Sikarugir 仍保留在列表里（带「测试版」徽章），
                // 需要更高 D3D feature level（如 Unity 游戏）时再手动切换。
                self.selectedRuntimeID =
                    found.first(where: { $0.isBundled && !$0.isExperimental })?.id
                    ?? found.first(where: { $0.isBundled })?.id
                    ?? found.first?.id
                if let sid = self.selectedRuntimeID {
                    self.appendLog(L("已自动选用运行时：", "Auto-selected runtime: ") + (found.first { $0.id == sid }?.rootPath.path ?? sid))
                }
            }
            self.appendLog(L("扫描到 ", "Found ") + String(found.count) + L(" 套 Wine 运行时", " Wine runtime(s)"))
        }
    }

    /// 在给定目录下按常见位置找 wine 可执行文件
    private func makeRuntime(root: URL) -> WineRuntime? {
        let relativePaths: [String] = [
            "bin/wine64",
            "bin/wine",
            "wine64",
            "wine",
            "Wine/bin/wine64",
            "Wine/bin/wine"
        ]

        let fm = FileManager.default
        for relative in relativePaths {
            let candidate = root.appendingPathComponent(relative)
            var isDir: ObjCBool = false
            // isExecutableFile 对「带 +x 权限的目录」也返回 true！
            // 桌面上若有个叫 wine 的文件夹，会被误当成 wine 本体，
            // 真正启动时才炸。所以必须同时确认它是个普通文件。
            if fm.fileExists(atPath: candidate.path, isDirectory: &isDir),
               !isDir.boolValue,
               fm.isExecutableFile(atPath: candidate.path) {
                // 只有「用户选的就是 bin 目录本身」时才往上跳一级；
                // 选的是 wine 根目录（bin/wine64 命中）时，根就是它自己——
                // wine 的 lib/ 与 bin/ 同级，之前多跳一级会把根算错。
                let selectedBinItself = root.lastPathComponent == "bin"
                let effectiveRoot = selectedBinItself ? root.deletingLastPathComponent() : root
                return WineRuntime(rootPath: effectiveRoot, winePath: candidate)
            }
        }
        return nil
    }

    func addRuntimeViaPanel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = L("添加", "Add")
        panel.message = L("选择包含 wine64 的目录（例如某套 Wine 的解压目录）", "Choose a folder containing wine64 (e.g. an extracted Wine build)")
        guard panel.runModal() == .OK else { return }
        guard let url = panel.url else { return }

        guard let runtime = makeRuntime(root: url) else {
            errorMessage = L("这个目录里没找到 bin/wine64 或 bin/wine", "bin/wine64 or bin/wine not found in this folder")
            return
        }
        // 扫到了还得能跑：缺系统库的当场自动修，修不好就别让它进列表祸害后续操作
        if !RuntimeFixer.repairIfNeeded(runtime, log: appendLog) {
            errorMessage = L("这套 Wine 的 wineserver 启动失败（缺系统库），自动修复没有成功，请换一套运行时", "This Wine's wineserver failed to start (missing system libraries) and auto-repair did not help. Try another runtime.")
            return
        }
        if !runtimes.contains(where: { $0.id == runtime.id }) {
            runtimes.append(runtime)
        }
        selectedRuntimeID = runtime.id
        appendLog(L("已添加运行时：", "Runtime added: ") + runtime.rootPath.path)
    }

    // MARK: 瓶子管理

    func createBottle() {
        let index = bottles.count + 1
        let directoryName = "bottle-" + String(Int(Date().timeIntervalSince1970)) + "-" + String(index)
        var bottle = Bottle(name: L("新瓶子 ", "Bottle ") + String(index), directoryName: directoryName)
        // 新瓶子的渲染模式按硬件档位自动选：高性能芯片保留 GPU 合成，基础芯片用 CPU 渲染
        if let tier = hardwareProfile?.tier {
            bottle.renderMode = tier.recommendedRenderMode
        }
        bottles.append(bottle)
        selectedBottleID = bottle.id
        saveState()

        let prefix = bottle.prefixURL
        try? FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
        // 新开一份后台日志：从这里开始的所有日志都会记录进新文件，
        // 导出时拿到的就是"新建这个瓶子之后"的完整记录。
        SessionLogger.shared.startSession(reason: L("新建瓶子「", "New bottle \"") + bottle.name + L("」，目录：", "\", folder: ") + prefix.path)
        appendLog(L("已创建瓶子 ", "Created bottle ") + bottle.name + L("，目录：", ", folder: ") + prefix.path)
        appendLog(L("从现在开始的日志正在后台默默记录，可随时在下方点「导出日志」保存",
    "Logging continues in the background — use Export log below to save it"))
    }

    /// 改瓶子显示名。只改 name，不动 directoryName / prefixURL——
    /// 已经装好的 Wine 前缀（注册表、drive_c 路径）全靠目录名定位，动目录会把瓶子弄坏。
    func renameBottle(id: UUID, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let index = bottles.firstIndex(where: { $0.id == id }) else { return }
        guard bottles[index].name != trimmed else { return }
        let oldName = bottles[index].name
        bottles[index].name = trimmed
        saveState()
        appendLog(L("已将瓶子「", "Renamed bottle '") + oldName + L("」改名为「", "' to '") + trimmed + L("」", "'"))
    }

    /// 扫描瓶子目录，让列表与文件夹保持双向同步：
    /// - 新增：手动放进 bottles/ 的瓶子文件夹（有 drive_c 或 user.reg/system.reg）补进列表；
    /// - 删除：列表里 folder 已不存在的瓶子条目移除。
    /// 按 directoryName 匹配，只改有变化的部分。文件系统扫描在后台线程，对 bottles 的读写统一回主线程。
    func scanBottles() {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: AppPaths.bottlesDir,
                                                         includingPropertiesForKeys: [.isDirectoryKey],
                                                         options: [.skipsHiddenFiles]) else { return }
        var existingDirs: Set<String> = []   // bottles/ 下所有子文件夹名
        var candidates: [String] = []        // 合法瓶子文件夹名（有 drive_c 或 reg）
        for url in entries where url.hasDirectoryPath {
            let dir = url.lastPathComponent
            existingDirs.insert(dir)
            let hasDriveC = fm.fileExists(atPath: url.appendingPathComponent("drive_c").path)
            let hasUserReg = fm.fileExists(atPath: url.appendingPathComponent("user.reg").path)
            let hasSystemReg = fm.fileExists(atPath: url.appendingPathComponent("system.reg").path)
            if hasDriveC || hasUserReg || hasSystemReg {
                candidates.append(dir)
            }
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            var changed = false

            // 删除：文件夹已不存在的瓶子条目
            let toRemove = self.bottles.filter { !existingDirs.contains($0.directoryName) }
            if !toRemove.isEmpty {
                let removeIDs = Set(toRemove.map { $0.id })
                self.bottles.removeAll { removeIDs.contains($0.id) }
                changed = true
                self.appendLog(L("检测到瓶子文件夹已删除，移除条目：", "Detected bottle folder(s) deleted, removed: ")
                               + toRemove.map { $0.name }.joined(separator: ", "))
                if let sel = self.selectedBottleID, removeIDs.contains(sel) {
                    self.selectedBottleID = self.bottles.first?.id
                }
            }

            // 新增：合法瓶子文件夹但不在列表里
            let known = Set(self.bottles.map { $0.directoryName })
            let missing = candidates.filter { !known.contains($0) }
            if !missing.isEmpty {
                let toAdd = missing.map { Bottle(name: $0, directoryName: $0) }
                self.bottles.append(contentsOf: toAdd)
                changed = true
                self.appendLog(L("检测到瓶子文件夹，已加入列表：", "Detected bottle folder(s), added: ")
                               + toAdd.map { $0.name }.joined(separator: ", "))
                if self.selectedBottleID == nil { self.selectedBottleID = toAdd.first?.id }
            }

            if changed {
                self.saveState()
            }
        }
    }

    /// 实时监听瓶子目录：文件夹有变动（手动加入 / 删除）时触发扫描。
    /// 用 DispatchSource 监听目录的 .write 事件（目录内容变化即触发）。
    private func startBottlesDirWatch() {
        let fm = FileManager.default
        let dir = AppPaths.bottlesDir
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let fd = open(dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .global(qos: .utility))
        src.setEventHandler { [weak self] in
            self?.scanBottles()
        }
        src.setCancelHandler {
            close(fd)
        }
        src.resume()
        bottlesDirMonitor = src
    }

    func deleteBottle(id: UUID) {
        guard let index = bottles.firstIndex(where: { $0.id == id }) else { return }
        let bottle = bottles[index]
        let prefix = bottle.prefixURL
        if let trash = try? FileManager.default.url(for: .trashDirectory,
                                                    in: .userDomainMask,
                                                    appropriateFor: nil,
                                                    create: false) {
            let target = trash.appendingPathComponent(bottle.directoryName)
            try? FileManager.default.removeItem(at: target)
            try? FileManager.default.moveItem(at: prefix, to: target)
            appendLog(L("瓶子已移到废纸篓：", "Bottle moved to Trash: ") + bottle.name)
        } else {
            appendLog(L("无法访问废纸篓，瓶子目录保留在：", "Trash unavailable, bottle folder kept at: ") + prefix.path)
        }
        bottles.remove(at: index)
        if selectedBottleID == id {
            selectedBottleID = bottles.first?.id
        }
        // 一并清掉这个瓶子的任务状态，避免残留的进度/等待标记
        busyByBottle[id] = nil
        progressByBottle[id] = nil
        statusByBottle[id] = nil
        waitingByBottle[id] = nil
        saveState()
    }

    func setGraphics(_ backend: GraphicsBackend) {
        guard let index = bottles.firstIndex(where: { $0.id == selectedBottleID }) else { return }
        bottles[index].graphics = backend
        saveState()
    }

    func setWindowsVersion(_ version: String) {
        guard let index = bottles.firstIndex(where: { $0.id == selectedBottleID }) else { return }
        bottles[index].windowsVersion = version
        saveState()
    }

    func setRenderMode(_ mode: SteamRenderMode) {
        guard let index = bottles.firstIndex(where: { $0.id == selectedBottleID }) else { return }
        bottles[index].renderMode = mode
        saveState()
    }

    /// Metal 性能 HUD（苹果右上角 FPS/GPU 浮层）开关
    func setMetalHud(_ on: Bool) {
        guard let index = bottles.firstIndex(where: { $0.id == selectedBottleID }) else { return }
        bottles[index].metalHud = on
        saveState()
    }

    // MARK: Wine 环境变量

    /// Steam 客户端在 Wine 下能跑起来，靠的就是这几个变量。
    ///
    /// 这是「黑屏」的真正成因，和图形后端无关。逐条说明：
    ///
    ///   LC_ALL = en_US.UTF-8
    ///     steamwebhelper 里是 Chromium。它在非 UTF-8 的 locale 下解析日期/时间会崩，
    ///     ICU 初始化失败，进程直接退出——表现出来就是窗口一片黑。
    ///     中文系统把 zh_CN 传给 Wine 正好踩中这个坑。
    ///     **结尾的 .UTF-8 一个字符都不能少**，裸的 en_US 照样崩。
    ///
    ///   STEAM_DISABLE_CEF_SANDBOX = 1
    ///     Chromium 的沙箱假设了 Windows 的进程模型，Wine 提供不了，
    ///     沙箱起不来 → CEF 渲染进程起不来 → 黑窗口。
    ///
    ///   STEAM_RUNTIME = 0
    ///     Steam 自带的 runtime 容器在 Wine 下不适用，开着会干扰库加载。
    ///
    ///   WINE_FORCE_HTTP11 = 1
    ///     Wine 的 HTTP/2 连接池会过早回收长连接，表现为下载卡 99%、频繁掉线。
    ///
    ///   DXVK_ASYNC = 1
    ///     降低界面首次渲染的卡顿。
    private func steamEnvironment() -> [String: String] {
        var env: [String: String] = [:]
        env["LC_ALL"] = "en_US.UTF-8"
        env["LANG"] = "en_US.UTF-8"
        env["STEAM_DISABLE_CEF_SANDBOX"] = "1"
        env["CEF_DISABLE_SANDBOX"] = "1"
        env["STEAM_RUNTIME"] = "0"
        env["WINE_FORCE_HTTP11"] = "1"
        env["DXVK_ASYNC"] = "1"
        return env
    }

    /// 构造一套 Wine 进程环境。
    ///
    /// `builtinD3D` 是这次修复的关键。图形后端（DXMT/DXVK）的 DLL 覆盖
    /// 只对**游戏**有意义，绝不能套到 Steam 界面进程上：
    /// steamwebhelper.exe 是 Chromium，它会自己创建一个 D3D11 设备来做
    /// GPU 合成。一旦 WINEDLLOVERRIDES 让它去找 native d3d11.dll，
    /// 而这套 Wine 里根本没装 DXMT（没有 winemetal.dll），
    /// 创建设备就失败，CEF 渲染进程直接挂掉 —— 窗口全黑，等多久都没用。
    /// 所以启动 Steam 界面时必须强制 builtin，让 Wine 用自己的实现兜住。
    private func environment(for bottle: Bottle,
                             builtinD3D: Bool = false) -> [String: String] {
        var env: [String: String] = [:]
        env["WINEPREFIX"] = bottle.prefixURL.path
        // 默认就开着 err 通道：Steam 起不来时，日志里必须能看到错误原因。
        // （以前默认 -all 会把错误全部吞掉，steam-launch.log 里只剩一片空白，
        //   排查时无从下手。fixme 通道噪音大，默认关；「详细日志」再放开 warn。）
        env["WINEDEBUG"] = verboseLog ? "err+all,warn+all,fixme-all" : "err+all,fixme-all"

        // WINEDLLOVERRIDES 是分号分隔的列表，不能用换行。
        if builtinD3D {
            // 显式把三个 d3d 相关 DLL 钉在 Wine 自带实现上（=b 即 builtin）。
            env["WINEDLLOVERRIDES"] = "d3d11,dxgi,d3d10core=b"
        } else if let graphics = bottle.graphics.dllOverrides, !graphics.isEmpty {
            env["WINEDLLOVERRIDES"] = graphics
        }

        // 让 x86_64 的 Wine 走 Rosetta 2
        env["ROSETTA_ADVERTISE_AVX"] = "1"

        // 启用 macOS Metal HUD（性能浮层）：Wine 是子进程，系统默认只给
        // 前台原生 App 注入 HUD；设了这个环境变量，Metal 框架会对本进程
        // 创建的 Metal 设备强制显示 HUD，DXMT/DXVK/MoltenVK 都适用。
        if bottle.metalHud ?? false {
            env["MTL_HUD_ENABLED"] = "1"
        }

        // 合并 Steam 必需的变量
        for (key, value) in steamEnvironment() {
            env[key] = value
        }
        return env
    }

    /// 把随 App 内置的 DXVK DLL 部署进瓶子的 system32 / syswow64。
    ///
    /// 注意：WINEDLLPATH 只影响 Wine **内置** DLL 的搜索路径，DXVK 是原生 PE DLL，
    /// 必须放进瓶子的 Windows DLL 目录（system32 / syswow64），再配合
    /// WINEDLLOVERRIDES 里的 `n,b` 才会被加载。已存在且大小一致则跳过。
    @discardableResult
    func installDXVKIfNeeded(for bottle: Bottle) -> Bool {
        guard let res = Bundle.main.resourceURL?
            .appendingPathComponent("dxvk", isDirectory: true) else { return false }
        let fm = FileManager.default
        let dlls = ["d3d8.dll", "d3d9.dll", "d3d10core.dll", "d3d11.dll", "dxgi.dll"]
        let pairs = [
            ("x64", "drive_c/windows/system32"),
            ("x32", "drive_c/windows/syswow64")
        ]
        var deployed = false
        for (archDir, winDir) in pairs {
            let srcDir = res.appendingPathComponent(archDir, isDirectory: true)
            let dstDir = bottle.prefixURL.appendingPathComponent(winDir, isDirectory: true)
            guard fm.fileExists(atPath: dstDir.path) else { continue }
            for dll in dlls {
                let src = srcDir.appendingPathComponent(dll)
                let dst = dstDir.appendingPathComponent(dll)
                guard fm.fileExists(atPath: src.path) else { continue }
                let s = (try? fm.attributesOfItem(atPath: src.path)[.size] as? NSNumber)?.intValue
                let d = (try? fm.attributesOfItem(atPath: dst.path)[.size] as? NSNumber)?.intValue
                if let s, let d, s == d { deployed = true; continue }
                do {
                    if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }
                    try fm.copyItem(at: src, to: dst)
                    deployed = true
                } catch {
                    appendLog(L("DXVK 部署失败：", "DXVK deploy failed: ")
                              + dll + " → " + error.localizedDescription)
                }
            }
        }
        return deployed
    }

    /// 检查这套 Wine 运行时里到底有没有装 DXMT（关键文件是 winemetal.dll）。
    /// 有才敢给游戏套 `d3d11=n,b`，否则那个覆盖一定会把进程搞死。
    func hasDXMT(runtime: WineRuntime) -> Bool {
        let root = runtime.rootPath
        let candidates = [
            root.appendingPathComponent("lib/wine/x86_64-windows/winemetal.dll"),
            root.appendingPathComponent("lib64/wine/x86_64-windows/winemetal.dll"),
            root.appendingPathComponent("lib/wine/x86_64-unix/winemetal.so"),
            root.appendingPathComponent("lib64/wine/x86_64-unix/winemetal.so")
        ]
        return candidates.contains { FileManager.default.fileExists(atPath: $0.path) }
    }

    // MARK: 缓存清理

    /// 清理瓶子（Wine 容器）运行期间产生的缓存，释放磁盘空间。
    ///
    /// 会删的（都是可再生的）：
    ///   · Windows 临时目录（用户 Temp、系统 temp、AppData/Local/Temp）
    ///   · 崩溃转储（CrashDumps、Unity 的 Crashes、WER 错误报告）
    ///   · Windows 更新下载缓存（SoftwareDistribution/Download）
    ///   · 注册表写入时的 *.reg.tmp 临时文件
    ///
    /// 刻意不碰的（删了会出事）：
    ///   · 游戏存档、Steam 登录数据与库存（userdata/config）
    ///   · 注册表本体（*.reg）、字体、Program Files 里的程序
    ///   · Steam 的 shader 缓存（删了进游戏要重新编译，卡顿得不偿失）
    func cleanWineCache() {
        guard let bottle = selectedBottle else {
            errorMessage = L("请先选择一个瓶子", "Select a bottle first")
            return
        }
        guard let runtime = selectedRuntime else {
            errorMessage = L("请先在「运行时」页添加一套 Wine", "Add a Wine runtime on the Runtimes page first")
            return
        }

        let prefix = bottle.prefixURL
        let server = runtime.wineserverPath.path
        let env = environment(for: bottle)

        perform(L("清理 Wine 缓存", "Clean Wine cache")) {
            // 先结束 wineserver：它可能正持有 Temp 里的文件，直接删会失败
            if FileManager.default.isExecutableFile(atPath: server) {
                _ = try? Shell.run(server, arguments: ["-k"], environment: env, timeout: 20)
                Thread.sleep(forTimeInterval: 2)
            }

            let fm = FileManager.default
            var targets: [URL] = []

            // 各用户的临时与崩溃目录
            let usersDir = prefix.appendingPathComponent("drive_c/users", isDirectory: true)
            if let users = try? fm.contentsOfDirectory(at: usersDir, includingPropertiesForKeys: nil) {
                for user in users {
                    targets.append(user.appendingPathComponent("Temp", isDirectory: true))
                    targets.append(user.appendingPathComponent("AppData/Local/Temp", isDirectory: true))
                    targets.append(user.appendingPathComponent("CrashDumps", isDirectory: true))
                    let localLow = user.appendingPathComponent("AppData/LocalLow", isDirectory: true)
                    if let apps = try? fm.contentsOfDirectory(at: localLow, includingPropertiesForKeys: nil) {
                        for app in apps {
                            targets.append(app.appendingPathComponent("Crashes", isDirectory: true))
                        }
                    }
                }
            }
            // 系统级缓存
            targets.append(prefix.appendingPathComponent("drive_c/windows/temp", isDirectory: true))
            targets.append(prefix.appendingPathComponent("drive_c/windows/SoftwareDistribution/Download", isDirectory: true))
            targets.append(prefix.appendingPathComponent("drive_c/ProgramData/Microsoft/Windows/WER", isDirectory: true))

            // 1) 统计将释放的空间
            var freed: Int64 = 0
            for target in targets {
                freed += Self.directorySize(target)
            }

            // 2) 清空各目录的内容（保留目录本身，避免程序因目录缺失报错）
            var removed = 0
            for target in targets {
                guard let children = try? fm.contentsOfDirectory(atPath: target.path) else { continue }
                for child in children {
                    if (try? fm.removeItem(at: target.appendingPathComponent(child))) != nil {
                        removed += 1
                    }
                }
            }

            // 3) 注册表写入残留的临时文件（只认 .reg.tmp，别误伤别的）
            if let roots = try? fm.contentsOfDirectory(atPath: prefix.path) {
                for name in roots where name.hasSuffix(".reg.tmp") {
                    let tmp = prefix.appendingPathComponent(name)
                    freed += Self.fileSize(tmp)
                    if (try? fm.removeItem(at: tmp)) != nil {
                        removed += 1
                    }
                }
            }

            if freed == 0 && removed == 0 {
                return L("本来就很干净，没有可清理的缓存", "Already clean, nothing to remove")
            }
            return L("释放 ", "Freed ") + Self.formatBytes(freed)
                + L("（删除 ", " (removed ") + String(removed) + L(" 项）。", " items).")
                + L("游戏存档、Steam 登录数据、字体与 shader 缓存均未动", "Saves, Steam login data, fonts and shader caches untouched")
        }
    }

    /// 递归统计目录占用（字节）
    private static func directorySize(_ url: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: url,
                                             includingPropertiesForKeys: [.fileSizeKey],
                                             options: []) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    private static func fileSize(_ url: URL) -> Int64 {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return Int64(size)
    }

    private static func formatBytes(_ bytes: Int64) -> String {
        let kb = Double(bytes) / 1024
        if kb < 1024 { return String(format: "%.0f KB", kb) }
        let mb = kb / 1024
        if mb < 1024 { return String(format: "%.1f MB", mb) }
        return String(format: "%.2f GB", mb / 1024)
    }

    // MARK: 进程清理

    /// 用 wineserver -k 结束这个前缀下的所有 Windows 进程。
    ///
    /// 黑屏的一个常见诱因是上一次没退干净的 steamwebhelper 还挂在后台，
    /// 新的 CEF 进程连不上它就一直等，窗口空白。
    func killAllProcesses() {
        guard let bottle = selectedBottle else {
            errorMessage = L("请先选择一个瓶子", "Select a bottle first")
            return
        }
        guard let runtime = selectedRuntime else {
            errorMessage = L("请先在「运行时」页添加一套 Wine", "Add a Wine runtime on the Runtimes page first")
            return
        }

        let env = environment(for: bottle)
        let wine = runtime.winePath.path
        let server = runtime.wineserverPath.path

        // 用户主动结束进程时，立刻停止「等待 Wine 画面」的轮询并收起进度条
        setWaitingForWine(false, for: bottle.id)
        setSmartProgress(nil, "", for: bottle.id)

        perform(L("结束瓶子里的所有进程", "Kill all processes in the bottle")) {
            // 优先用 wineserver -k；找不到就用 taskkill 兜底
            if FileManager.default.isExecutableFile(atPath: server) {
                let result = try Shell.run(server, arguments: ["-k"], environment: env, timeout: 30)
                _ = result
                return L("已通过 wineserver 结束该前缀下的进程", "Processes in this prefix were killed via wineserver")
            }
            let result = try Shell.run(wine,
                                       arguments: ["taskkill", "/F", "/IM", "steam.exe"],
                                       environment: env,
                                       timeout: 30)
            _ = result
            let second = try Shell.run(wine,
                                       arguments: ["taskkill", "/F", "/IM", "steamwebhelper.exe"],
                                       environment: env,
                                       timeout: 30)
            _ = second
            return L("已尝试结束 steam.exe 与 steamwebhelper.exe", "Tried to kill steam.exe and steamwebhelper.exe")
        }
    }

    /// 清掉 Steam 的界面缓存。
    ///
    /// CEF 的缓存坏了会一直黑屏，而且重装 Steam 不会清——它属于用户数据。
    /// 这几个目录删掉后 Steam 会自动重建。
    func clearSteamCache() {
        guard let bottle = selectedBottle else {
            errorMessage = L("请先选择一个瓶子", "Select a bottle first")
            return
        }

        let steamDir = bottle.prefixURL
            .appendingPathComponent("drive_c", isDirectory: true)
            .appendingPathComponent("Program Files (x86)", isDirectory: true)
            .appendingPathComponent("Steam", isDirectory: true)

        guard FileManager.default.fileExists(atPath: steamDir.path) else {
            errorMessage = L("这个瓶子里还没有 Steam", "Steam is not installed in this bottle")
            return
        }

        let targets = ["appcache", "htmlcache", "shadercache", "steamapps/shadercache"]
        var removed: [String] = []
        let fm = FileManager.default

        for relative in targets {
            let url = steamDir.appendingPathComponent(relative)
            if fm.fileExists(atPath: url.path) {
                do {
                    try fm.removeItem(at: url)
                    removed.append(relative)
                } catch {
                    appendLog(L("删除 ", "Delete ") + relative + L(" 失败：", " failed: ") + error.localizedDescription)
                }
            }
        }

        if removed.isEmpty {
            appendLog(L("没有找到需要清理的界面缓存", "No UI cache to clear"))
        } else {
            appendLog(L("已清理界面缓存：", "UI cache cleared: ") + removed.joined(separator: "、"))
            if removed.contains(where: { $0.contains("shadercache") }) {
                appendLog(L("⚠️ 注意：shader 缓存也被清了——CS2 等游戏下次进图要重新编译着色器，首次会卡几分钟，期间别强杀；如果编译阶段闪退，把日志发我", "⚠️ Note: shader caches were cleared too — games like CS2 recompile shaders on the next map load, which may hitch for a few minutes. Do not force quit; if it crashes while compiling, send me the log."))
            }
        }
        appendLog(L("清理后请重新启动 Steam", "Restart Steam now"))
    }

    /// 一键修复：清理缓存 → 结束残留进程 → 装字体。
    /// 黑屏按这三步走，多数情况下不用再折腾。
    func repairSteam() {
        guard let bottle = selectedBottle else {
            errorMessage = L("请先选择一个瓶子", "Select a bottle first")
            return
        }
        guard let runtime = selectedRuntime else {
            errorMessage = L("请先在「运行时」页添加一套 Wine", "Add a Wine runtime on the Runtimes page first")
            return
        }

        let env = environment(for: bottle)
        let wine = runtime.winePath.path
        let prefix = bottle.prefixURL
        let id = bottle.id
        let server = runtime.wineserverPath.path
        let steamDir = bottle.steamExeURL.deletingLastPathComponent()

        perform(L("一键修复 Steam 黑屏", "One-click Steam repair"),
                onMain: { [weak self] in
                    guard let self else { return }
                    if let index = self.bottles.firstIndex(where: { $0.id == id }) {
                        self.bottles[index].fontsInstalled = true
                        self.saveState()
                    }
                },
                {
            var steps: [String] = []

            // 1. 先杀进程，否则缓存文件被占用删不掉
            if FileManager.default.isExecutableFile(atPath: server) {
                _ = try? Shell.run(server, arguments: ["-k"], environment: env, timeout: 30)
                steps.append(L("已结束残留进程", "Killed leftover processes"))
            }

            // 2. 清界面缓存
            let targets = ["appcache", "htmlcache", "shadercache"]
            var removed = 0
            let fm = FileManager.default
            for relative in targets {
                let url = steamDir.appendingPathComponent(relative)
                if fm.fileExists(atPath: url.path) {
                    if (try? fm.removeItem(at: url)) != nil {
                        removed += 1
                    }
                }
            }
            if removed > 0 {
                steps.append(L("已清理 ", "Cleared ") + String(removed) + L(" 个界面缓存目录", " UI cache folders"))
            }

            // 3. 装字体
            let outcome = try FontInstaller.install(prefix: prefix,
                                                    wine: wine,
                                                    environment: env)
            steps.append(L("字体 ", "Fonts in place: ") + String(outcome.copied.count) + ", FontLink: " + String(outcome.systemLinkCount))

            // 4. 确认环境变量会生效
            let envMap = self.steamEnvironment()
            steps.append(L("已注入 ", "Injected ") + String(envMap.count) + L(" 个 Steam 环境变量", " Steam environment variables"))
            steps.append(L("现在重新点「启动 Steam」", "Now hit Launch Steam again"))
            return steps.joined(separator: L("。 ", ". "))
        })
    }

    /// 初始化前缀（wineboot），必须在后台跑
    func initializePrefix() {
        guard let bottle = selectedBottle else {
            errorMessage = L("请先选择一个瓶子", "Select a bottle first")
            return
        }
        guard let runtime = selectedRuntime else {
            errorMessage = L("请先在「运行时」页添加一套 Wine", "Add a Wine runtime on the Runtimes page first")
            return
        }

        let env = environment(for: bottle)
        let wine = runtime.winePath.path

        setSmartProgress(0.1, L("正在初始化 Wine 环境…", "Initializing Wine environment…"), for: bottle.id)
        perform(L("初始化瓶子 ", "Initialize bottle ") + bottle.name) {
            let result = try Shell.run(wine,
                                       arguments: ["wineboot", "-u"],
                                       environment: env,
                                       timeout: 600)
            self.setSmartProgress(1.0, L("环境初始化完成", "Environment ready"), for: bottle.id)
            return L("wineboot 退出码 ", "wineboot exit code ") + String(result.status)
        }
    }

    // MARK: Steam

    /// curl 下载进度回调（由 Shell.run 的 onStdout/onStderrChunk 提供）
    private func handleCurlProgress(_ chunk: String, bottleID: UUID) {
        // curl -# 的每段进度形如 "#########  45.3%"
        for token in chunk.split(whereSeparator: { $0.isWhitespace || $0 == "\r" || $0 == "\n" || $0 == "#" }) {
            if let idx = token.lastIndex(of: "%") {
                let numText = token[..<idx].trimmingCharacters(in: CharacterSet(charactersIn: ". "))
                if let pct = Double(numText) {
                    // 下载占整个安装流程的前 40%
                    setSmartProgress(min(pct / 100.0, 1.0) * 0.4,
                                     L("正在下载 Steam 安装包… \(Int(pct))%", "Downloading Steam installer… \(Int(pct))%"),
                                     for: bottleID)
                }
            }
        }
    }

    /// 用 Bottle 结构体装 Steam（而不是读 UI 上选中的那个），
    /// 供智能启动在闭包里安全地传值使用。
    private func installSteamInto(_ bottle: Bottle, runtime: WineRuntime) throws -> String {
        let bottleID = bottle.id
        let env = environment(for: bottle)
        let wine = runtime.winePath.path
        let installer = AppPaths.support.appendingPathComponent("SteamSetup.exe")

        let fm = FileManager.default
        // 上次下载留下的半截安装包会让安装器直接报错，先清掉
        try? fm.removeItem(at: installer)

        setSmartProgress(0.02, L("正在下载 Steam 安装包…", "Downloading Steam installer…"), for: bottleID)
        let download = try Shell.run("/usr/bin/curl",
                                     arguments: ["-L",
                                                 "-o", installer.path,
                                                 "https://cdn.cloudflare.steamstatic.com/client/installer/SteamSetup.exe"],
                                     environment: nil,
                                     timeout: 600,
                                     onStdoutChunk: { [weak self] chunk in
                                         self?.handleCurlProgress(chunk, bottleID: bottleID)
                                     },
                                     onStderrChunk: { [weak self] chunk in
                                         self?.handleCurlProgress(chunk, bottleID: bottleID)
                                     })
        if download.status != 0 {
            throw BarrelError.message(L("下载 Steam 安装包失败：下载超时", "Failed to download Steam installer: download timed out"))
        }

        setSmartProgress(0.45, L("正在安装 Steam（可能要几分钟）…", "Installing Steam (this can take a few minutes)…"), for: bottleID)
        let install = try Shell.run(wine,
                                    arguments: [installer.path, "/S"],
                                    environment: env,
                                    timeout: 1800)
        setSmartProgress(0.95, L("Steam 安装完成", "Steam installed"), for: bottleID)
        if install.status != 0 {
            return L("Steam 安装器退出码 ", "Steam installer exit code ") + String(install.status) + L("（部分情况下仍已装好）", " (often still installed fine)")
        }
        return L("Steam 安装完成", "Steam installed")
    }

    /// 从用户本地选中的 Steam 安装包装 Steam（跳过下载）。
    /// 首次启动时用户选「手动选择安装包」走这条路。
    private func installSteamFromLocal(_ bottle: Bottle, runtime: WineRuntime, installer: URL) throws -> String {
        let bottleID = bottle.id
        let env = environment(for: bottle)
        let wine = runtime.winePath.path
        guard FileManager.default.fileExists(atPath: installer.path) else {
            throw BarrelError.message(L("选中的 Steam 安装包不存在：", "Selected Steam installer does not exist: ") + installer.path)
        }
        setSmartProgress(0.20, L("正在用本地安装包装 Steam（可能要几分钟）…", "Installing Steam from local installer (this can take a few minutes)…"), for: bottleID)
        appendLog(L("使用本地 Steam 安装包：", "Using local Steam installer: ") + installer.lastPathComponent)
        let install = try Shell.run(wine,
                                    arguments: [installer.path, "/S"],
                                    environment: env,
                                    timeout: 1800)
        setSmartProgress(0.95, L("Steam 安装完成", "Steam installed"), for: bottleID)
        if install.status != 0 {
            return L("Steam 安装器退出码 ", "Steam installer exit code ") + String(install.status) + L("（部分情况下仍已装好）", " (often still installed fine)")
        }
        return L("Steam 安装完成", "Steam installed")
    }

    /// 首次启动 Steam（瓶子里没装）时的安装方式选择。
    enum SteamInstallChoice {
        case autoDownload       // 自动下载 SteamSetup.exe 并安装
        case manual(URL)        // 用用户本地选中的安装包装
        case cancel             // 用户取消，不启动
    }

    /// 弹选择框：自动下载 / 手动选安装包 / 取消。
    /// 在主线程跑模态对话框，后台线程用 semaphore 阻塞等结果（runModal 自己跑事件循环，不锁死）。
    private func askSteamInstallMethod() -> SteamInstallChoice {
        let semaphore = DispatchSemaphore(value: 0)
        var result: SteamInstallChoice = .cancel
        DispatchQueue.main.async { [weak self] in
            guard self != nil else { semaphore.signal(); return }
            let alert = NSAlert()
            alert.messageText = L("首次启动 Steam", "First Steam launch")
            alert.informativeText = L("这个瓶子里还没有 Steam，选择安装方式：",
                                      "Steam isn't installed in this bottle yet. Choose how to install:")
            alert.alertStyle = .informational
            // 按钮顺序即返回顺序：第一个是默认回车键
            _ = alert.addButton(withTitle: L("自动下载安装包", "Auto-download installer"))
            _ = alert.addButton(withTitle: L("手动选择安装包", "Choose installer manually"))
            _ = alert.addButton(withTitle: L("取消", "Cancel"))
            let resp = alert.runModal()
            if resp == .alertFirstButtonReturn {
                result = .autoDownload
                semaphore.signal()
            } else if resp == .alertSecondButtonReturn {
                // 手动 → 弹文件选择器挑 Steam 安装包
                let panel = NSOpenPanel()
                panel.canChooseFiles = true
                panel.canChooseDirectories = false
                panel.allowsMultipleSelection = false
                panel.prompt = L("选择", "Choose")
                panel.message = L("选择 SteamSetup.exe 或其它 Steam 安装程序", "Select SteamSetup.exe or another Steam installer")
                // 不限制后缀，避免大写 .EXE / 无后缀的文件选不进来
                if panel.runModal() == .OK, let url = panel.url {
                    result = .manual(url)
                } else {
                    result = .cancel
                }
                semaphore.signal()
            } else {
                result = .cancel
                semaphore.signal()
            }
        }
        semaphore.wait()
        return result
    }

    func installSteam() {
        guard let bottle = selectedBottle else {
            errorMessage = L("请先选择一个瓶子", "Select a bottle first")
            return
        }
        guard let runtime = selectedRuntime else {
            errorMessage = L("请先在「运行时」页添加一套 Wine", "Add a Wine runtime on the Runtimes page first")
            return
        }

        perform(L("下载并安装 Steam", "Download and install Steam")) { [weak self] in
            guard let self else { return "" }
            let text = try self.installSteamInto(bottle, runtime: runtime)
            self.setSmartProgress(1.0, L("Steam 安装完成", "Steam installed"), for: bottle.id)
            return text
        }
    }

    // MARK: 从本地选 exe 直接运行（不走下载）

    /// 弹面板选一个本地 .exe 或文件夹。只负责取路径，不运行。
    ///
    /// 支持选文件夹：有些 Windows 程序依赖同目录下的 DLL / 资源文件，
    /// 单独选一个 exe 裸跑会因为找不到依赖而崩溃。选文件夹后，
    /// 运行时会列出里面的 .exe 让用户挑，并以该文件夹为工作目录启动。
    func pickLocalExe() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L("选择", "Choose")
        panel.message = L("选择一个 Windows 程序（.exe），或选择一个包含程序及依赖库的文件夹", "Choose a Windows program (.exe), or a folder containing the program and its dependencies")
        // 不要用 allowedFileTypes 限制成 exe：很多人的文件是从 Windows 拷来的，
        // 后缀可能是 .EXE 大写，或者干脆没有后缀。放开来选更省事。
        if !lastLocalExe.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: lastLocalExe).deletingLastPathComponent()
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }

        if !FileManager.default.fileExists(atPath: url.path) {
            errorMessage = L("选中的文件不存在：", "Selected file does not exist: ") + url.path
            return
        }

        // 判断选的是文件还是文件夹，日志区分提示
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        lastLocalExe = url.path
        if isDir.boolValue {
            appendLog(L("已选择文件夹：", "Selected folder: ") + url.path)
        } else {
            appendLog(L("已选择本地程序：", "Selected local program: ") + url.path)
        }
    }

    /// 用当前瓶子的 Wine 直接运行上面选中的 exe 或文件夹。
    ///
    /// 和「安装 Steam」的区别：不下载、不等待退出。
    /// 安装向导是带界面的，必须让它独立跑起来，用户自己在窗口里点完；
    /// 如果在这里等，界面会卡到超时。
    ///
    /// 如果选的是文件夹：扫描其中的 .exe，多个时弹窗让用户挑，
    /// 然后以该文件夹为工作目录启动——程序能找到同目录下的 DLL 依赖。
    func runLocalExe() {
        guard let bottle = selectedBottle else {
            errorMessage = L("请先选择一个瓶子", "Select a bottle first")
            return
        }
        guard let runtime = selectedRuntime else {
            errorMessage = L("请先在「运行时」页添加一套 Wine", "Add a Wine runtime on the Runtimes page first")
            return
        }
        let path = lastLocalExe.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.isEmpty {
            errorMessage = L("请先点「选择本地程序」挑一个文件或文件夹", "Choose a local program or folder first")
            return
        }
        if !FileManager.default.fileExists(atPath: path) {
            errorMessage = L("文件不在了，请重新选择：", "File is gone, please pick it again: ") + path
            return
        }

        // 判断选的是文件还是文件夹
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: path, isDirectory: &isDir)

        if isDir.boolValue {
            // 文件夹模式：扫描 exe → 选择 → 以文件夹为工作目录启动
            runFromFolder(path, bottle: bottle, runtime: runtime)
            return
        }

        // 单 exe 模式：工作目录设为 exe 所在文件夹，
        // 让同目录下的 DLL / 资源文件能被程序找到
        let parentDir = URL(fileURLWithPath: path).deletingLastPathComponent().path
        launchExe(exePath: path, workingDir: parentDir, bottle: bottle, runtime: runtime)
    }

    // MARK: 文件夹模式运行

    /// 扫描文件夹中的 .exe 文件，让用户选择要运行哪个，然后以该文件夹为工作目录启动。
    ///
    /// 有些 Windows 程序依赖同目录下的 DLL / 数据文件，单独选一个 exe 裸跑会崩溃。
    /// 选文件夹后，Wine 的工作目录（cwd）会被设为该文件夹，程序就能找到依赖。
    private func runFromFolder(_ folderPath: String, bottle: Bottle, runtime: WineRuntime) {
        let exeFiles = scanExeFiles(in: folderPath)

        if exeFiles.isEmpty {
            errorMessage = L("这个文件夹里没有找到 .exe 文件", "No .exe files found in this folder")
            appendLog(L("⚠️ 文件夹中没有 .exe：", "⚠️ No .exe in folder: ") + folderPath)
            return
        }

        appendLog(L("在文件夹中找到 ", "Found ") + String(exeFiles.count) + L(" 个 .exe 文件", " .exe file(s) in the folder"))

        // 只有一个 exe → 直接运行，不弹选择框
        if exeFiles.count == 1 {
            let exePath = (folderPath as NSString).appendingPathComponent(exeFiles[0])
            launchExe(exePath: exePath, workingDir: folderPath, bottle: bottle, runtime: runtime)
            return
        }

        // 多个 exe → 弹窗让用户选
        guard let selected = pickExeFromList(exeFiles, folderPath: folderPath) else {
            appendLog(L("已取消选择程序", "Program selection cancelled"))
            return
        }

        let exePath = (folderPath as NSString).appendingPathComponent(selected)
        launchExe(exePath: exePath, workingDir: folderPath, bottle: bottle, runtime: runtime)
    }

    /// 扫描目录中的 .exe 文件（仅顶层，不递归），返回排序后的文件名列表。
    /// 自动过滤掉常见的卸载程序（unins000.exe / uninstall.exe），除非它们是唯一的 exe。
    private func scanExeFiles(in directoryPath: String) -> [String] {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(atPath: directoryPath) else { return [] }

        // 过滤：只要 .exe 文件（不区分大小写），排除目录
        var exes = contents.filter { name in
            let lowered = name.lowercased()
            guard lowered.hasSuffix(".exe") else { return false }
            let fullPath = (directoryPath as NSString).appendingPathComponent(name)
            var isDir: ObjCBool = false
            fm.fileExists(atPath: fullPath, isDirectory: &isDir)
            return !isDir.boolValue  // 排除名为 xxx.exe 的目录
        }.sorted()

        // 过滤卸载程序，但如果过滤后为空就保留全部
        let uninstallKeywords = ["unins000", "uninstall", "unins"]
        let filtered = exes.filter { name in
            let lowered = name.lowercased()
            return !uninstallKeywords.contains { lowered.contains($0) }
        }
        if !filtered.isEmpty {
            exes = filtered
        }

        return exes
    }

    /// 弹一个 NSAlert + 下拉框，让用户从 exe 列表中选择要运行的程序。
    private func pickExeFromList(_ exeFiles: [String], folderPath: String) -> String? {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = L("选择要运行的程序", "Choose a program to run")
        alert.informativeText = L("在文件夹中找到 \(exeFiles.count) 个可执行文件，请选择一个：",
                                  "Found \(exeFiles.count) executable(s) in this folder. Pick one:")
        alert.icon = NSImage(systemSymbolName: "app.dashed",
                             accessibilityDescription: L("程序", "Program"))

        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 380, height: 28), pullsDown: false)
        for file in exeFiles {
            popup.addItem(withTitle: file)
        }
        popup.selectItem(at: 0)
        alert.accessoryView = popup

        alert.addButton(withTitle: L("运行", "Run"))
        alert.addButton(withTitle: L("取消", "Cancel"))

        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            return popup.titleOfSelectedItem
        }
        return nil
    }

    /// 启动一个 exe，可指定工作目录。
    ///
    /// 单 exe 模式：workingDir = exe 所在文件夹（让同目录 DLL 被找到）。
    /// 文件夹模式：workingDir = 用户选的文件夹。
    private func launchExe(exePath: String, workingDir: String, bottle: Bottle, runtime: WineRuntime) {
        let name = URL(fileURLWithPath: exePath).lastPathComponent

        // Steam 安装包和 steam.exe 自带 CEF 界面，和 Steam 客户端一样必须
        // 强制 builtin d3d + 关掉 CEF 沙箱，否则安装向导/客户端就是黑窗口。
        let lowered = name.lowercased()
        let isSteamRelated = lowered.contains("steam")

        // Electron / Chromium 应用检测：TyranoScript、Electron 打包的游戏等。
        // 这类应用同目录下会有 Chromium 运行时文件（chrome_*.pak、icudtl.dat、
        // libEGL.dll 等）。
        let exeDir = URL(fileURLWithPath: exePath).deletingLastPathComponent().path
        let electronMarkers = ["chrome_100_percent.pak", "icudtl.dat",
                               "v8_context_snapshot.bin", "libEGL.dll"]
        let isElectronApp = electronMarkers.contains { marker in
            FileManager.default.fileExists(atPath: (exeDir as NSString).appendingPathComponent(marker))
        }

        // Electron 应用在 Wine 下需要一组固定 CLI 参数才能正常启动（经 Barrel
        // NSTask/GUI 上下文启动时被游戏接受，实测可跑；bash 直跑不代表 Barrel）：
        //   --no-sandbox       Chromium 沙箱在 Wine 下初始化不了，不关会卡加载/黑屏
        //   --disable-gpu      关 GPU 进程，避免跨进程 swapchain 崩溃
        //   --in-process-gpu   GPU 线程并入主进程（Wine 下最稳定）
        //   --enable-logging   打 Chromium 日志便于诊断
        // 配合 builtin D3D（WineD3D/Metal）替代 DXVK，彻底避免跨进程 swapchain。
        // DXVK 后端：先把随 App 内置的 DXVK DLL 部署进瓶子的 system32/syswow64
        if bottle.graphics == .dxvk && installDXVKIfNeeded(for: bottle) {
            appendLog(L("已把内置 DXVK 部署进瓶子（system32/syswow64）",
                        "Bundled DXVK deployed into the bottle (system32/syswow64)"))
        }

        var env = environment(for: bottle, builtinD3D: isSteamRelated || isElectronApp)
        if isElectronApp {
            env["ELECTRON_ENABLE_LOGGING"] = "true"
        }
        let wine = runtime.winePath.path

        var args = [exePath]
        if isSteamRelated {
            args.append("-no-cef-sandbox")
        }
        if isElectronApp {
            // 完整复刻昨晚实测可跑的 gpu-broken 开关集，改为命令行参数，
            // 让游戏 app.asar 保持原版不动：
            //   --no-sandbox / --disable-gpu-sandbox   Wine 跑不了 Chromium 沙箱
            //   --in-process-gpu                        GPU 线程并入主进程，避免跨进程 swapchain
            //   --disable-gpu + --use-angle=d3d11       D3D11( builtin WineD3D/Metal ) 软件路径
            //   --ignore-gpu-blocklist / --disable-gpu-driver-bug-workarounds  绕过 Wine 下误判
            //   --enable-logging                        打日志
            args.append(contentsOf: ["--no-sandbox", "--disable-gpu", "--in-process-gpu", "--enable-logging",
                                     "--use-angle=d3d11", "--ignore-gpu-blocklist",
                                     "--disable-gpu-sandbox", "--disable-gpu-driver-bug-workarounds"])
        }

        let logURL = AppPaths.support.appendingPathComponent("last-run.log")
        try? FileManager.default.createDirectory(at: AppPaths.support,
                                                withIntermediateDirectories: true)

        do {
            let gamePID = try Shell.launchDetached(wine,
                                     arguments: args,
                                     environment: env,
                                     logURL: logURL,
                                     workingDirectory: workingDir)
            appendLog(L("已启动 ", "Launched ") + name
                      + "（瓶子：" + bottle.name + "）"
                      + L("，工作目录：", ", working dir: ") + workingDir)
            if isSteamRelated {
                appendLog(L("检测到 Steam 程序：已强制 d3d11,dxgi,d3d10core=b 并加上 -no-cef-sandbox",
    "Steam program detected: forcing d3d11,dxgi,d3d10core=b plus -no-cef-sandbox"))
            }
            if isElectronApp {
                appendLog(L("检测到 Electron/Chromium 应用：builtin D3D + 完整 GPU 开关集（no-sandbox/in-process-gpu/use-angle=d3d11/...），游戏文件保持原版",
    "Electron/Chromium app detected: builtin D3D + full GPU switch set (no-sandbox/in-process-gpu/use-angle=d3d11/...), game file stays original"))
            }
            appendLog(L("启动日志：", "Launch log: ") + logURL.path)
            appendLog(L("如果窗口没出现，请等几秒；Wine 首次初始化前缀会慢一些。",
    "If no window appears, give it a few seconds — the first Wine prefix init is slow."))
            monitorGameProcess(pid: gamePID, gameName: name, logURL: logURL, bottle: bottle)
        } catch {
            errorMessage = error.localizedDescription
            appendLog(L("启动失败：", "Launch failed: ") + error.localizedDescription)
        }
    }

    /// 按瓶子更新智能启动进度条（内部自动回主线程）。
    /// - Parameters:
    ///   - bottleID: 任务属于哪个瓶子，进度只显示在那个瓶子上
    func setSmartProgress(_ value: Double?, _ text: String, for bottleID: UUID) {
        let update = {
            // @Published 字典的赋值本身就会触发 objectWillChange，
            // 不需要再手动 send，否则一次改动通知两遍。
            self.progressByBottle[bottleID] = value
            self.statusByBottle[bottleID] = value == nil ? nil : text
        }
        if Thread.isMainThread {
            update()
        } else {
            DispatchQueue.main.async(execute: update)
        }
    }

    /// 按瓶子设置忙碌状态
    func setBusy(_ value: Bool, for bottleID: UUID) {
        let update = { self.busyByBottle[bottleID] = value }
        if Thread.isMainThread {
            update()
        } else {
            DispatchQueue.main.async(execute: update)
        }
    }

    /// 按瓶子设置「等待 Wine 画面」状态
    func setWaitingForWine(_ value: Bool, for bottleID: UUID) {
        let update = { self.waitingByBottle[bottleID] = value }
        if Thread.isMainThread {
            update()
        } else {
            DispatchQueue.main.async(execute: update)
        }
    }

    /// 智能启动：第一次启动时自动把环境初始化 + 装 Steam 补齐，再启动 Steam。
    ///
    /// - 环境（wine 前缀）没初始化过 → 先 wineboot
    /// - Steam 没装 → 下载安装（带进度条）
    /// - 最后拉起 Steam 客户端
    /// 每次启动游戏前强制检测 Rosetta 2；没装就调苹果官方指令自动下载安装。
    /// 部分新 macOS 不再内置 Rosetta 2，而 Bottle 的 Wine 是 x86_64，没 Rosetta 起不来。
    /// 检测：`arch -x86_64 /usr/bin/true` 能跑通就说明 x86_64 执行就绪（Intel 上原生也通）。
    /// 安装：`softwareupdate --install-rosetta --agree-to-license`（苹果官方，--agree-to-license 免交互）。
    private func ensureRosetta2() throws {
        let probe = try? Shell.run("/usr/bin/arch",
                                   arguments: ["-x86_64", "/usr/bin/true"],
                                   environment: nil, timeout: 10)
        if probe?.status == 0 { return }
        appendLog(L("Rosetta 2 未检测到，正在通过 softwareupdate 安装…",
                    "Rosetta 2 not found — installing via softwareupdate…"))
        let r = try Shell.run("/usr/sbin/softwareupdate",
                              arguments: ["--install-rosetta", "--agree-to-license"],
                              environment: nil, timeout: 600)
        if r.status != 0 {
            throw BarrelError.message(L("Rosetta 2 安装失败：", "Rosetta 2 install failed: ") + r.output)
        }
        appendLog(L("Rosetta 2 安装完成", "Rosetta 2 installed"))
    }

    // MARK: Rosetta 2（设置 → CPU 栏）
    @Published var rosettaChecked = false
    @Published var rosettaReady = false
    @Published var rosettaInstalling = false
    @Published var rosettaMessage = ""

    func checkRosetta2() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let probe = try? Shell.run("/usr/bin/arch", arguments: ["-x86_64", "/usr/bin/true"], environment: nil, timeout: 10)
            let ready = probe?.status == 0
            DispatchQueue.main.async {
                self.rosettaChecked = true
                self.rosettaReady = ready
                self.rosettaMessage = ready ? L("Rosetta 2：已就绪，可正常运行 x86_64 程序", "Rosetta 2: ready — x86_64 apps will run") : L("未检测到 Rosetta 2（点右侧「安装」）", "Rosetta 2 not detected (click Install →)")
            }
        }
    }

    func installRosetta2() {
        rosettaInstalling = true
        rosettaMessage = L("正在通过 softwareupdate 安装 Rosetta 2…", "Installing Rosetta 2 via softwareupdate…")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let r = try? Shell.run("/usr/sbin/softwareupdate", arguments: ["--install-rosetta", "--agree-to-license"], environment: nil, timeout: 600)
            DispatchQueue.main.async {
                self.rosettaInstalling = false
                let ok = r?.status == 0
                self.rosettaReady = ok
                self.rosettaChecked = true
                self.rosettaMessage = ok ? L("Rosetta 2 安装完成，已就绪", "Rosetta 2 installed — ready") : L("安装失败：", "Install failed: ") + (r?.output ?? "")
            }
        }
    }

    func smartLaunch() {
        guard let bottle = selectedBottle else {
            errorMessage = L("请先选择一个瓶子", "Select a bottle first")
            return
        }
        guard let runtime = selectedRuntime else {
            errorMessage = L("请先在「运行时」页添加一套 Wine", "Add a Wine runtime on the Runtimes page first")
            return
        }
        guard !busy, !waitingForWineWindow else { return }  // waiting 阶段也挡，否则能再点启动 → 重启多个

        let bottleID = bottle.id
        setBusy(true, for: bottleID)
        errorMessage = nil
        appendLog("▶ " + L("智能启动 ", "Launch ") + bottle.name)

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            do {
                // ⓪ 强制检测 Rosetta 2（部分新 macOS 不内置），没有就调苹果官方指令装上
                try self.ensureRosetta2()
                let fm = FileManager.default
                let steamExe = bottle.steamExeURL
                let prefixReady = fm.fileExists(atPath: bottle.prefixURL
                    .appendingPathComponent("drive_c", isDirectory: true).path)

                // ① 环境没初始化 → 先 wineboot（进度 0~20%）
                if !prefixReady {
                    self.setSmartProgress(0.05, L("正在初始化 Wine 环境（首次较慢）…", "Initializing Wine environment (slower the first time)…"), for: bottleID)
                    let result = try Shell.run(runtime.winePath.path,
                                               arguments: ["wineboot", "-u"],
                                               environment: self.environment(for: bottle),
                                               timeout: 600)
                    self.appendLog(L("wineboot 退出码 ", "wineboot exit code ") + String(result.status))
                }
                self.setSmartProgress(0.2, prefixReady ? L("环境已就绪", "Environment ready") : L("环境初始化完成", "Environment initialized"), for: bottleID)

                // ② Steam 没装 → 首次启动：问用户是自动下载还是手动选安装包
                if !fm.fileExists(atPath: steamExe.path) {
                    switch self.askSteamInstallMethod() {
                    case .autoDownload:
                        self.appendLog(L("检测到瓶子未安装 Steam，自动下载安装…", "Steam missing — auto-downloading installer…"))
                        _ = try self.installSteamInto(bottle, runtime: runtime)
                    case .manual(let installer):
                        _ = try self.installSteamFromLocal(bottle, runtime: runtime, installer: installer)
                    case .cancel:
                        DispatchQueue.main.async {
                            self.appendLog(L("已取消 Steam 安装，未启动。", "Steam install cancelled; did not launch."))
                            self.setBusy(false, for: bottleID)
                            self.setSmartProgress(nil, "", for: bottleID)
                        }
                        return
                    }
                }
                self.setSmartProgress(1.0, L("一切就绪，正在启动 Steam…", "All set — launching Steam…"), for: bottleID)
                Thread.sleep(forTimeInterval: 0.3)

                // ③ 启动 Steam
                self.launchSteamInternal(bottle, runtime: runtime)
            } catch {
                DispatchQueue.main.async {
                    self.errorMessage = error.localizedDescription
                    self.appendLog(L("❌ 智能启动失败：", "❌ Launch failed: ") + error.localizedDescription)
                    self.setBusy(false, for: bottleID)
                    self.setSmartProgress(nil, "", for: bottleID)
                }
                return
            }
        }
    }

    /// launchSteam 的核心（不含 UI 前置检查），供 smartLaunch 复用。
    private func launchSteamInternal(_ bottle: Bottle, runtime: WineRuntime) {
        let bottleID = bottle.id
        let steamExe = bottle.steamExeURL
        guard FileManager.default.fileExists(atPath: steamExe.path) else {
            DispatchQueue.main.async {
                self.setBusy(false, for: bottleID)
                self.setSmartProgress(nil, "", for: bottleID)
                self.errorMessage = L("这个瓶子里还没有 Steam，请先装上 Steam", "Steam is not installed in this bottle yet")
            }
            return
        }

        // 关键：启动 Steam 界面时必须强制 builtin d3d。
        // steamwebhelper.exe 是 Chromium，要自己建 D3D11 设备做界面合成，
        // 一旦被推去找不存在的 native d3d11.dll，渲染进程立刻死 → 全黑窗口。
        let env = environment(for: bottle, builtinD3D: true)
        let wine = runtime.winePath.path
        let mode = bottle.effectiveRenderMode
        let args = [steamExe.path] + mode.launchArguments

        // 日志落盘，黑屏时能直接翻这份文件看 CEF 到底报了什么
        let logURL = AppPaths.support.appendingPathComponent("steam-launch.log")
        try? FileManager.default.createDirectory(at: AppPaths.support,
                                                withIntermediateDirectories: true)

        // 用户选了 DXMT/DXVK 但这套运行时里没有对应组件时，给出明确警告
        if bottle.graphics.requiresExtraComponent, !hasDXMT(runtime: runtime) {
            appendLog(L("⚠️ 这套 Wine 里没找到 winemetal.dll（DXMT 未安装），所以 ",
                        "⚠️ winemetal.dll (DXMT) not found in this Wine, so ")
                      + bottle.graphics.title
                      + L(" 覆盖对游戏也不会生效。界面已经强制走 Wine 自带实现，不会再因此黑屏；想用 DXMT 请换成带 DXMT 的运行时（例如 Whisky 的 GPTK 包）。",
                          " overrides won't affect games either. The UI already falls back to Wine's built-in implementation so it won't go black over this; to use DXMT, switch to a runtime that ships it (e.g. Whisky's GPTK build)."))
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            // ⓪ 强制检测 Rosetta 2（部分新 macOS 不内置），没有就调苹果官方指令装上
            do {
                try self.ensureRosetta2()
            } catch {
                DispatchQueue.main.async {
                    self.errorMessage = error.localizedDescription
                    self.appendLog(L("❌ 启动失败：", "❌ Launch failed: ") + error.localizedDescription)
                    self.setBusy(false, for: bottleID)
                    self.setSmartProgress(nil, "", for: bottleID)
                }
                return
            }
            // 字体没装过就先自动装（含标准字体名别名注册）：
            // Steam 界面由 Chromium/DirectWrite 按 Arial、Segoe UI 这些标准名要字体，
            // 瓶子里没有对应名字的字体时整段文字都不画（英文中文全部消失）。
            if !bottle.hasFonts {
                if let outcome = try? FontInstaller.install(prefix: bottle.prefixURL,
                                                            wine: wine,
                                                            environment: env) {
                    self.appendLog(L("已自动安装字体（标准字体名别名 ", "Auto-installed fonts (standard name aliases: ") + String(outcome.aliasCount) + L(" 条），界面文字依赖它", ") — the UI text relies on them"))
                    let id = bottle.id
                    DispatchQueue.main.async {
                        if let index = self.bottles.firstIndex(where: { $0.id == id }) {
                            self.bottles[index].fontsInstalled = true
                            self.saveState()
                        }
                    }
                }
            }
            // CEF(steamwebhelper) 自带的域名解析在 Wine 下不可靠：
            // 解析失败 → 网页字体加载不出（按钮变纯色块）、二维码拉不下来。
            // 把 Steam 域名的真实 IP 写进瓶子的 hosts 文件（CEF 信任它），
            // 用 macOS 自带 dig 直接问 DNS——即使本机 /etc/hosts 被加速器改过也不受污染。
            self.refreshPrefixHosts(for: bottle)
            // CS2（Source 2）适配：自动注入最优启动选项
            self.ensureCS2LaunchOptions(for: bottle)

            do {
                let steamPID = try Shell.launchDetached(wine, arguments: args, environment: env, logURL: logURL)
                self.appendLog(L("已启动 Steam（", "Launched Steam (") + mode.title + "）")
                self.monitorGameProcess(pid: steamPID, gameName: "Steam", logURL: logURL, bottle: bottle)
                self.appendLog(L("首次启动要等它自更新，可能需要 5-15 分钟，期间黑屏是正常的，别强杀。",
    "First launch waits for a self-update — 5-15 min of black screen is normal, do not force quit."))

                // 不再一启动就收起进度条：先进入「等待 Wine 画面」状态，
                // 轮询系统窗口列表，真检测到它画出窗口才归位。
                self.beginWaitingForWineWindow(bottle: bottle)

                // 看门狗：盯着 Steam 自己的引导日志，更新联网失败时给出明确提示
                let baseline = (try? FileManager.default.attributesOfItem(atPath: logURL.path))?[.size] as? Int64 ?? 0
                self.watchSteamBootstrap(logURL: logURL,
                                         baseline: baseline,
                                         wine: wine,
                                         arguments: args,
                                         environment: env)
            } catch {
                DispatchQueue.main.async {
                    self.errorMessage = error.localizedDescription
                    self.appendLog(L("启动 Steam 失败：", "Failed to launch Steam: ") + error.localizedDescription)
                    self.setBusy(false, for: bottleID)
                    self.setWaitingForWine(false, for: bottleID)
                    self.setSmartProgress(nil, "", for: bottleID)
                }
            }
        }
    }

    // MARK: 等待 Wine 画面

    /// 进入「等待 Wine 渲染画面」状态：进度条走满 100%，文案显示还差最后一步，
    /// 后台每 0.7 秒问一次系统：这块 prefix 的进程有没有画出窗口。
    private func beginWaitingForWineWindow(bottle: Bottle) {
        let bottleID = bottle.id
        let prefixPath = bottle.prefixURL.path
        DispatchQueue.main.async {
            self.setBusy(false, for: bottleID)
            self.setWaitingForWine(true, for: bottleID)
            self.setSmartProgress(1.0, L("正在等待 Wine 画面…", "Waiting for Wine to draw its window…"), for: bottleID)
        }
        appendLog(L("等待 Wine 画出窗口（最多 10 分钟）…", "Waiting for Wine to draw its window (up to 10 min)…"))

        let queue = DispatchQueue.global(qos: .utility)
        let deadline = Date().addingTimeInterval(600)

        func poll(_ attempt: Int) {
            guard Date() < deadline else {
                DispatchQueue.main.async {
                    // 只收这个瓶子自己的状态，别的瓶子不受影响
                    guard self.waitingByBottle[bottleID] ?? false else { return }
                    self.setWaitingForWine(false, for: bottleID)
                    self.setSmartProgress(nil, "", for: bottleID)
                }
                self.appendLog(L("⚠️ 10 分钟内没检测到 Wine 窗口。若 Steam 已在运行只是窗口被遮挡，可忽略；否则看 steam-launch.log。",
    "⚠️ No Wine window in 10 minutes. If Steam is just hidden behind another window, ignore this; otherwise check steam-launch.log."))
                return
            }
            queue.asyncAfter(deadline: .now() + 0.7) { [weak self] in
                guard let self else { return }
                // 用户点了「结束瓶子进程」或该瓶子又发起别的任务 → 停止等待
                guard self.waitingByBottle[bottleID] ?? false else { return }

                let probe = WineRenderer.probe(prefixPath: prefixPath)
                if probe.rendered {
                    let sizeText = probe.windowSize.map { " \(Int($0.width))×\(Int($0.height))" } ?? ""
                    self.appendLog(L("✅ 检测到 Wine 已渲染画面（\(probe.processLabel ?? "wine")\(sizeText)），窗口应该出来了。",
                                     "✅ Wine has rendered its window (\(probe.processLabel ?? "wine")\(sizeText)); it should be visible now."))
                    DispatchQueue.main.async {
                        self.setWaitingForWine(false, for: bottleID)
                        self.setSmartProgress(nil, "", for: bottleID)
                    }
                    return
                }
                // 顺带刷新一下等待文案，让用户知道还在等第几秒
                if attempt % 10 == 0 {
                    let secs = attempt * 7 / 10
                    DispatchQueue.main.async {
                        guard self.waitingByBottle[bottleID] ?? false else { return }
                        self.setSmartProgress(1.0, L("正在等待 Wine 画面…（已等待 \(secs) 秒）", "Waiting for Wine to draw its window… (\(secs)s)"), for: bottleID)
                    }
                }
                poll(attempt + 1)
            }
        }
        poll(1)
    }

    func launchSteam() {
        guard let bottle = selectedBottle else {
            errorMessage = L("请先选择一个瓶子", "Select a bottle first")
            return
        }
        guard let runtime = selectedRuntime else {
            errorMessage = L("请先在「运行时」页添加一套 Wine", "Add a Wine runtime on the Runtimes page first")
            return
        }
        guard !busy else { return }
        setBusy(true, for: bottle.id)
        launchSteamInternal(bottle, runtime: runtime)
    }

    // MARK: CS2 适配

    /// CS2（appid 730，Source 2 引擎）的启动参数适配——写进 Steam 的 localconfig.vdf。
    ///
    /// 默认注入 `-dx11`：让 CS2 走 D3D11，再由瓶子的「图形后端」决定翻译层——
    ///   · 自动 / DXMT：D3D11→DXMT→Metal（运行时带 winemetal.dll 即 DXMT，Apple Silicon 上最快）
    ///   · 手动选 DXVK：D3D11→DXVK→Vulkan→MoltenVK→Metal（.dxvk 的 DLL 覆盖自动注入）
    ///   · WineD3D：D3D11→WineD3D（OpenGL，最保守）
    /// 不再用 `-vulkan`：那会绕过 D3D 翻译走原生 Vulkan，后端选择对 CS2 不生效。
    /// `-console`：开控制台，崩溃时能直接看到引擎报错；`-novid`：跳过开场动画。
    ///
    /// 幂等：该账号的 730 节点已有 LaunchOptions 时不覆盖（尊重用户手动设置）；
    /// 没装 CS2 时静默跳过。
    func ensureCS2LaunchOptions(for bottle: Bottle) {
        let fm = FileManager.default
        let steamDir = bottle.prefixURL
            .appendingPathComponent("drive_c/Program Files (x86)/Steam", isDirectory: true)
        guard fm.fileExists(atPath: steamDir
            .appendingPathComponent("steamapps/appmanifest_730.acf").path) else { return }

        let userdata = steamDir.appendingPathComponent("userdata", isDirectory: true)
        guard let accounts = try? fm.contentsOfDirectory(at: userdata,
                                                         includingPropertiesForKeys: nil) else { return }

        for account in accounts {
            let configURL = account.appendingPathComponent("config/localconfig.vdf")
            guard let data = try? Data(contentsOf: configURL) else { continue }
            let text: String
            if let utf8 = String(data: data, encoding: .utf8) {
                text = utf8
            } else if let latin = String(data: data, encoding: .isoLatin1) {
                text = latin
            } else {
                continue
            }

            let full = NSRange(location: 0, length: (text as NSString).length)
            let ns = text as NSString

            // 730 节点（往后 600 字符窗口）
            guard let nodeRegex = try? NSRegularExpression(pattern: #""730"\s*\{[\s\S]{0,600}"#),
                  let node = nodeRegex.firstMatch(in: text, range: full) else { continue }
            let nodeText = ns.substring(with: node.range)
            // 已有 LaunchOptions：若是自动注入的 -dx11 系列，更新成 -dx11 -windowed -console -novid。
            // -windowed 强制窗口化，绕开全屏 swapchain 黑屏（日志里 Setting display mode + MakeWindowAssociation 冲突）。
            // 其它自定义选项尊重现状不动。
            if nodeText.contains("LaunchOptions") {
                if nodeText.contains("-dx11") || nodeText.contains("-vulkan") {
                    let loRegex = try? NSRegularExpression(pattern: #""LaunchOptions"\s*"[^"]*""#)
                    if let loRegex, let lo = loRegex.firstMatch(in: text, range: full) {
                        let updated = loRegex.stringByReplacingMatches(in: text, options: [], range: lo.range, withTemplate: "\"LaunchOptions\"\t\t\"-dx11 -windowed -console -novid\"")
                        try? updated.write(to: configURL, atomically: true, encoding: .utf8)
                        appendLog(L("已将 CS2 启动选项更新为 -dx11 -windowed -console -novid（窗口化，避全屏冲突黑屏）", "Updated CS2 launch options to -dx11 -windowed -console -novid (windowed, avoids fullscreen-conflict black screen)"))
                    }
                }
                continue
            }

            // 没有 LaunchOptions → 在 730 节点的 LastPlayed 前插入 -dx11 -windowed（D3D11→DXMT + 窗口化）
            guard let entryRegex = try? NSRegularExpression(pattern: #""730"\s*\{\s*(\t+)"LastPlayed"#),  // 原来是 \s*\n 要求空行，但 vdf 里 { 和 LastPlayed 之间没空行 → 永远不匹配 → LaunchOptions 从没插入
                  let entry = entryRegex.firstMatch(in: text, range: full) else { continue }
            let indent = ns.substring(with: entry.range(at: 1))
            let replacement = indent + "\"LaunchOptions\"\t\t\"-dx11 -windowed -console -novid\"\n"
                + indent + "\"LastPlayed\""
            let updated = ns.replacingCharacters(in: entry.range, with: replacement)
            do {
                try updated.write(to: configURL, atomically: true, encoding: .utf8)
                appendLog(L("已为 CS2 注入启动选项 -dx11 -windowed -console -novid（D3D11→DXMT，窗口化避全屏黑屏）", "Injected CS2 launch options -dx11 -windowed -console -novid (D3D11→DXMT, windowed to avoid fullscreen black screen)"))
            } catch {
                appendLog(L("⚠️ 写入 CS2 启动选项失败：", "⚠️ Failed to write CS2 launch options: ") + error.localizedDescription)
            }
        }
    }

    // MARK: 瓶子 hosts 自动注入

    /// Steam 登录与界面依赖的域名。少一个就是对应功能白屏/不显示。
    private static let steamHosts = [
        "login.steampowered.com",
        "api.steampowered.com",
        "store.steampowered.com",
        "help.steampowered.com",
        "checkout.steampowered.com",
        "steamcommunity.com",
        "cdn.akamai.steamstatic.com",
        "store.akamai.steamstatic.com",
        "community.akamai.steamstatic.com",
        "avatars.akamai.steamstatic.com",
        "shared.fastly.steamstatic.com",
        "shared.cloudflare.steamstatic.com",
        "steamcdn-a.akamaihd.net",
        "steamuserimages-a.akamaihd.net",
        "media.steampowered.com",
        "client-update.steamstatic.com",  // Steam 自更新清单下载——缺了会 http error 0，Steam 起不来
        "cdn.cloudflare.steamstatic.com",  // Steam CDN（下载/资源）
        "content-origin.steampowered.com",  // Steam 内容源
        "client-download.steampowered.com"  // Steam 客户端下载
    ]

    /// 用 dig 直接问 DNS 服务器（不走本机 /etc/hosts，
    /// 这样即使装了会改 hosts 的加速器也不会拿到被污染的结果）。
    /// 回环/内网地址视为解析失败（DNS 污染的典型特征）。
    private static func resolveHost(_ host: String) -> String? {
        guard let result = try? Shell.run("/usr/bin/dig",
                                          arguments: ["+short", "+time=2", "+tries=1", "A", host],
                                          environment: nil,
                                          timeout: 8),
              result.status == 0 else { return nil }
        let ip = result.output.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.range(of: #"^\d+\.\d+\.\d+\.\d+$"#, options: .regularExpression) != nil }
        guard let ip else { return nil }
        if ip.hasPrefix("127.") || ip.hasPrefix("10.") || ip.hasPrefix("192.168.") || ip.hasPrefix("0.") {
            return nil
        }
        return ip
    }

    /// 把 Steam 域名的真实 IP 写进瓶子的 hosts 文件，再启动 Steam。
    private func refreshPrefixHosts(for bottle: Bottle) {
        let etc = bottle.prefixURL
            .appendingPathComponent("drive_c/windows/system32/drivers/etc", isDirectory: true)
        let hosts = etc.appendingPathComponent("hosts")

        var lines = ["# 127.0.0.1 localhost",
                     "# ==== Barrel: real Steam domain IPs (refreshed on every launch, do not edit) ===="]
        var ok = 0
        for host in Self.steamHosts {
            if let ip = Self.resolveHost(host) {
                lines.append(ip + " " + host)
                ok += 1
            }
        }
        guard ok > 0 else {
            appendLog(L("⚠️ Steam 域名解析全部失败（可能断网），本次跳过 hosts 注入",
    "⚠️ All Steam domain lookups failed (maybe offline); skipping hosts injection"))
            return
        }
        do {
            try FileManager.default.createDirectory(at: etc, withIntermediateDirectories: true)
            try lines.joined(separator: "\n").write(to: hosts, atomically: true, encoding: .utf8)
            appendLog(L("已为瓶子注入 ", "Injected ") + String(ok) + L(" 条 Steam 域名解析（登录页字体/二维码依赖）", " Steam domain entries (needed for fonts/QR on the sign-in page)"))
        } catch {
            appendLog(L("⚠️ 写入瓶子 hosts 失败：", "⚠️ Failed to write bottle hosts file: ") + error.localizedDescription)
        }
    }

    // MARK: Steam 更新看门狗

    private let watchdogLock = NSLock()
    private var watchdogActive = false

    /// 盯着 Steam 的引导日志（bootstrap_log.txt）。
    ///
    /// 背景：Steam 更新走 client-update.steamstatic.com，在国内时通时断——
    /// 几百 MB 都能下完，下一份几十 KB 的清单却可能被连接重置（http error 0）。
    /// 失败时 Steam 只弹一个"需要在线更新"的错误框然后自己退出，
    /// Barrel 这边毫无感知，用户只发现窗口没了。
    ///
    /// 这里每 20 秒看一眼引导日志的新增内容，命中失败签名就：
    /// 1. 写明真实原因（网络，不是瓶子/图形设置的问题）；
    /// 2. 自动重启 Steam 一次（抖动类失败重试往往就能过，已下载的部分不用重来）；
    /// 3. 第二次仍失败就停止重试，给出加速器建议。
    ///
    /// baseline 是启动前日志文件的大小：只看新增内容，避免把
    /// 上一个会话留下的旧报错当成这次的。
    private func watchSteamBootstrap(logURL: URL,
                                     baseline: Int64,
                                     wine: String,
                                     arguments: [String],
                                     environment: [String: String]) {
        watchdogLock.lock()
        let already = watchdogActive
        watchdogActive = true
        watchdogLock.unlock()
        if already { return } // 已有监视器在看同一份日志（连点两次启动），不叠加

        let queue = DispatchQueue.global(qos: .utility)
        let signatures = [
            "Steam needs to be online to update",
            "Download failed: http error",
            "DownloadManifest - exhausted list of download hosts"
        ]

        func poll(_ attempt: Int, baseline: Int64, retried: Bool) {
            // 20s × 15 次 = 5 分钟一轮，两轮后自动收工
            guard attempt < 15 else {
                finishWatchdog()
                return
            }
            queue.asyncAfter(deadline: .now() + 20) { [weak self] in
                guard let self else { return }

                var hit = false
                if let data = try? Data(contentsOf: logURL), data.count > baseline {
                    let tail = String(data: data.suffix(from: Int(baseline)), encoding: .utf8) ?? ""
                    hit = signatures.contains { tail.contains($0) }
                }
                guard hit else {
                    poll(attempt + 1, baseline: baseline, retried: retried)
                    return
                }

                self.appendLog(L("⚠️ 检测到 Steam 更新联网失败：client-update.steamstatic.com 连接被重置（http error 0）",
    "⚠️ Steam update connection failed: client-update.steamstatic.com reset (http error 0)"))
                self.appendLog(L("这和瓶子、图形设置都无关，是网络到 Steam 更新服务器不稳。", "This is unrelated to the bottle or graphics settings — the network path to Steam's update servers is unstable."))
                if retried {
                    self.appendLog(L("重试后仍失败。建议：先开加速器（如 Steam++ 的「Steam 客户端」加速），再点「启动 Steam」。", "Still failing after the retry. Recommendation: turn on an accelerator (e.g. Steam++ \"Steam client\" acceleration) and hit Launch Steam again."))
                    self.finishWatchdog()
                    return
                }

                self.appendLog(L("15 秒后自动重启 Steam（自动重试 1 次，已下载的更新不用重来）……",
    "Restarting Steam in 15s (one automatic retry; downloaded updates are kept)…"))
                queue.asyncAfter(deadline: .now() + 15) { [weak self] in
                    guard let self else { return }
                    do {
                        try Shell.launchDetached(wine, arguments: arguments,
                                                 environment: environment, logURL: logURL)
                        self.appendLog(L("已自动重启 Steam，继续等它完成自更新。", "Steam restarted; still waiting for its self-update."))
                    } catch {
                        self.appendLog(L("自动重启失败：", "Automatic restart failed: ") + error.localizedDescription)
                    }
                    // 用重试后的文件大小当新基线，继续盯 5 分钟
                    let fresh = (try? FileManager.default.attributesOfItem(atPath: logURL.path))?[.size] as? Int64 ?? baseline
                    poll(0, baseline: fresh, retried: true)
                }
            }
        }

        poll(0, baseline: baseline, retried: false)
    }

    private func finishWatchdog() {
        watchdogLock.lock()
        watchdogActive = false
        watchdogLock.unlock()
    }

    // MARK: 后台任务

    /// 在后台跑耗时的工作，完成后回主线程。
    ///
    /// 注意：不能在 work 闭包里直接改 self.bottles 这类
    /// @Published 属性——那个闭包跑在全局队列上，
    /// 而 SwiftUI 要求这些值在主线程变化。所以给一个
    /// onMain 回调，把"改数据"这件事放回主线程做。
    private func perform(_ label: String,
                         onMain: (() -> Void)? = nil,
                         _ work: @escaping () throws -> String) {
        // 任务绑定到当前选中的瓶子：忙碌状态只影响那一个瓶子
        let bottleID = selectedBottleID
        if let bottleID, busyByBottle[bottleID] ?? false { return }
        if let bottleID {
            setBusy(true, for: bottleID)
        }
        errorMessage = nil
        appendLog("▶ " + label)

        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = Result(catching: work)
            DispatchQueue.main.async {
                switch outcome {
                case .success(let text):
                    if let onMain {
                        onMain()
                    }
                    if !text.isEmpty {
                        self.appendLog(text)
                    }
                    self.appendLog("✅ " + label + L(" 完成", " done"))
                case .failure(let error):
                    self.errorMessage = error.localizedDescription
                    self.appendLog("❌ " + label + L(" 失败：", " failed: ") + error.localizedDescription)
                }
                if let bottleID {
                    self.setBusy(false, for: bottleID)
                }
            }
        }
    }

    // MARK: 诊断

    /// 缓存的诊断报告（后台生成，避免诊断页每次渲染都同步跑 shell 卡一下）
    @Published var diagnosticsReport = ""

    func refreshReport() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let r = self.buildReport()
            DispatchQueue.main.async { self.diagnosticsReport = r }
        }
    }

    func buildReport() -> String {
        var lines: [String] = []
        lines.append(L("Barrel 环境自检", "Barrel environment report"))
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        lines.append(L("Barrel 版本：", "Barrel version: ") + appVersion)
        lines.append(L("时间：", "Time: ") + DateFormatter.localizedString(from: Date(),
                                                              dateStyle: .medium,
                                                              timeStyle: .medium))
        lines.append("")

        let version = ProcessInfo.processInfo.operatingSystemVersion
        let versionText = String(version.majorVersion) + "."
            + String(version.minorVersion) + "."
            + String(version.patchVersion)
        lines.append(L("macOS 版本：", "macOS version: ") + versionText)

        #if arch(arm64)
        lines.append(L("应用架构：arm64（Apple Silicon）", "Architecture: arm64 (Apple Silicon)"))
        #else
        lines.append(L("应用架构：x86_64", "Architecture: x86_64"))
        #endif

        let rosetta = try? Shell.run("/usr/bin/pgrep", arguments: ["-q", "oahd"], environment: nil, timeout: 10)
        if let rosetta, rosetta.status == 0 {
            lines.append(L("Rosetta 2：已就绪", "Rosetta 2: ready"))
        } else {
            lines.append(L("Rosetta 2：未检测到（必要时执行 softwareupdate --install-rosetta --agree-to-license）", "Rosetta 2: not detected (run softwareupdate --install-rosetta --agree-to-license if needed)"))
        }

        // 硬件检测信息
        if let hw = hardwareProfile {
            lines.append("")
            lines.append(L("── 硬件检测 ──", "── Hardware ──"))
            lines.append(L("  芯片：", "  Chip: ") + hw.displayChip)
            lines.append(L("  内存：", "  RAM: ") + String(hw.ramGB) + " GB")
            lines.append(L("  CPU 核心：", "  CPU cores: ") + String(hw.cpuCores))
            lines.append(L("  GPU 核心估算：", "  GPU cores (est.): ") + hw.estimatedGPUCores)
            lines.append(L("  性能档位：", "  Tier: ") + hw.tier.displayName)
            lines.append(L("  macOS：", "  macOS: ") + hw.macOSVersion)
            lines.append(L("  优化：", "  Optimization: ") + hw.tier.optimizationSummary)
        }

        lines.append("")
        lines.append(L("── 关键环境变量（Steam 黑屏就查这里）──", "── Key environment variables (check here for black screens) ──"))
        let env = steamEnvironment()
        let orderedKeys = ["LC_ALL",
                           "LANG",
                           "STEAM_DISABLE_CEF_SANDBOX",
                           "CEF_DISABLE_SANDBOX",
                           "STEAM_RUNTIME",
                           "WINE_FORCE_HTTP11",
                           "DXVK_ASYNC"]
        for key in orderedKeys {
            let value = env[key] ?? L("(未设置)", "(not set)")
            lines.append("  " + key + " = " + value)
        }
        lines.append(L("  说明：LC_ALL 结尾必须是 .UTF-8，裸的 en_US 仍会让 CEF 崩溃", "  Note: LC_ALL must end in .UTF-8 — a bare en_US still crashes CEF"))

        lines.append("")
        lines.append(L("Wine 运行时：", "Wine runtimes: ") + String(runtimes.count))
        for runtime in runtimes {
            lines.append("  · " + runtime.rootPath.path)
            lines.append("    " + runtime.version)
        }

        lines.append("")
        lines.append(L("瓶子：", "Bottles: ") + String(bottles.count))
        for bottle in bottles {
            let steam = bottle.steamInstalled ? L("已装 Steam", "Steam installed") : L("无 Steam", "no Steam")
            let fonts = bottle.hasFonts ? L("已装字体", "fonts installed") : L("未装字体", "no fonts")
            lines.append("  · " + bottle.name + L("（", " (") + bottle.graphics.title + L("、", ", ") + steam + L("、", ", ") + fonts + ")")
            lines.append(L("    渲染模式：", "    Render mode: ") + bottle.effectiveRenderMode.title)
            lines.append("    " + bottle.prefixURL.path)
        }

        lines.append("")
        lines.append(L("── 图形后端 / DLL 覆盖 ──", "── Graphics backend / DLL overrides ──"))
        for runtime in runtimes {
            let dxmt = hasDXMT(runtime: runtime) ? L("有", "yes") : L("无", "no")
            lines.append("  · " + runtime.rootPath.path + " → winemetal.dll(DXMT)：" + dxmt)
        }
        lines.append(L("  说明：启动 Steam 界面时一律强制 d3d11,dxgi,d3d10core=b（Wine 自带），", "  Note: Steam UI always forces d3d11,dxgi,d3d10core=b (Wine built-in),"))
        lines.append(L("        与所选图形后端无关。steamwebhelper 是 Chromium，必须能建 D3D11 设备。", "        regardless of the selected backend. steamwebhelper is Chromium and must create a D3D11 device."))

        lines.append("")
        lines.append(L("── 黑屏排查顺序 ──", "── Black screen checklist ──"))
        lines.append(L("1. 运行时优先用 CrossOver 系构建（WS12Wine/Sikarugir，放进 runtimes/ 目录自动识别）", "1. Prefer CrossOver-based runtimes (WS12Wine/Sikarugir) — drop them into runtimes/ to auto-detect"))
        lines.append(L("2. 先点「一键修复 Steam 黑屏」（清缓存 + 杀残留进程 + 装字体）", "2. Run One-click Steam repair (clears caches, kills leftovers, installs fonts)"))
        lines.append(L("3. 再点「启动 Steam」，首次要等自更新 5-15 分钟，期间黑屏正常", "3. Then Launch Steam — the first self-update takes 5-15 min and a black screen is normal"))
        lines.append(L("4. 图形后端先留在「自动」，别一上来就选 DXMT（运行时里没有就别选）", "4. Leave the backend on Auto; do not pick DXMT first (skip it if the runtime lacks it)"))
        lines.append(L("5. 仍黑：渲染模式切「退回旧版界面」", "5. Still black: switch render mode to Legacy UI"))
        lines.append(L("6. 全无效：看 ~/Library/Application Support/Barrel/steam-launch.log", "6. All failed: check ~/Library/Application Support/Barrel/steam-launch.log"))
        lines.append(L("7. 日志里出现 winemetal.dll 缺失 / cef 退出：换成带 DXMT 或 DXVK 的运行时", "7. If the log shows winemetal.dll missing / cef exited: switch to a runtime with DXMT or DXVK"))

        lines.append("")
        lines.append(L("数据目录：", "Data folder: ") + AppPaths.support.path)
        return lines.joined(separator: "\n")
    }

    func copyReport() {
        let report = buildReport()
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(report, forType: .string)
        appendLog(L("自检报告已复制到剪贴板", "Report copied to clipboard"))
    }
}
