import SwiftUI
import AppKit
import ScreenCaptureKit
import CoreMedia

// MARK: - 性能悬浮面板

/// 屏幕右上角的置顶小窗，每秒刷新：
///   · 目标进程的 CPU% / 内存（按瓶子路径定位游戏进程，自动排除 Steam 与 Wine 自身组件）
///   · 整机 GPU 利用率（ioreg 的 Device Utilization %）
///   · 进程运行时长
///
/// 帧数（FPS）没法跨进程采集——macOS 不提供读取任意进程帧率的接口。
/// 开启面板时 App 会顺手给 CS2 写入 `cl_showfps 1`，让游戏自己在它的右上角画帧数；
/// 本小窗负责内存/CPU/GPU，游戏负责帧数，两者同在右上角，合起来就是完整的性能面板。
///
/// 窗口特性：无边框、screenSaver 层级（高于全屏游戏，强制置顶）、忽略鼠标事件（纯展示，永远不挡游戏操作）。
final class PerfOverlayController {
    static let shared = PerfOverlayController()
    private var window: NSWindow?

    func show() {
        guard window == nil else { return }
        let content = NSHostingView(rootView: PerfOverlayView()
            .environmentObject(PerfModel.shared))
        let size = NSSize(width: 184, height: 88)
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                         styleMask: [.borderless],
                         backing: .buffered,
                         defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        // 关键修复：floating 层级压不过全屏游戏，会被游戏画面盖住看不见。
        // 提到 screenSaver 层级——这是 macOS 系统最高的标准窗口层级，
        // 高于菜单栏、Dock 和全屏 App 窗口，配合下面的 collectionBehavior，
        // 面板在全屏游戏时仍能强制置顶可见。
        // （绝大多数 Wine/DXMT/DXVK 游戏是「无边框窗口化全屏」，会向 Metal 图层
        //   呈现画面而非独占捕获显示器，因此高层级辅助窗口可以叠在它上面。）
        w.level = .screenSaver
        w.ignoresMouseEvents = true  // 不拦截点击，纯展示
        w.hasShadow = true
        // Barrel 切到后台（游戏在前台）时面板不能跟着隐藏，否则全屏时就看不到了。
        w.hidesOnDeactivate = false
        // canJoinAllSpaces：每个桌面空间都显示；
        // stationary：不随空间切换移动、固定可见；
        // fullScreenAuxiliary：允许在全屏空间里作为辅助窗口出现——全屏游戏的关键。
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        w.contentView = content

        // 屏幕右上角，留 14pt 边距
        if let screen = NSScreen.main {
            let f = screen.visibleFrame
            w.setFrameOrigin(NSPoint(x: f.maxX - size.width - 14,
                                     y: f.maxY - size.height - 14))
        }
        w.orderFrontRegardless()
        window = w
        PerfModel.shared.start()
    }

    func hide() {
        window?.orderOut(nil)
        window = nil
        PerfModel.shared.stop()
    }
}

// MARK: - 游戏帧率（ScreenCaptureKit）
//
// macOS 没有读取任意进程帧率的公开接口。这里用 ScreenCaptureKit 捕获目标游戏窗口，
// 统计每秒交付的画面帧数 = 该窗口的实际呈现帧率，填进面板的 FPS 一栏。
// 需要「屏幕录制」权限：首次使用系统会弹窗；未授权时 FPS 显示 "--"，
// CPU/内存/GPU 不受影响（它们不依赖此权限）。
final class FPSCounter: NSObject {
    static let shared = FPSCounter()
    var onFPS: ((Int) -> Void)?

    private var stream: SCStream?
    private let queue = DispatchQueue(label: "app.barrel.fps")
    private var frames = 0
    private var tick: DispatchSourceTimer?
    private var targetPID: pid_t = 0
    private var permissionWarned = false

    func start() {
        startTicker()
    }

    func stop() {
        targetPID = 0
        stopStream()
        tick?.cancel(); tick = nil
        frames = 0
        onFPS?(0)
    }

    /// 游戏进程变了才重建捕获（同一进程不重复重建，避免空转）。
    func setTarget(pid: pid_t) {
        guard pid != targetPID else { return }
        targetPID = pid
        restart()
    }

    private func startTicker() {
        guard tick == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self] in
            guard let self else { return }
            let f = self.frames
            self.frames = 0
            self.onFPS?(f)
        }
        t.resume()
        tick = t
    }

    private func restart() {
        stopStream()
        let pid = targetPID
        guard pid > 0 else { return }
        Task { [weak self] in
            await self?.startStream(for: pid)
        }
    }

    private func stopStream() {
        guard let s = stream else { return }
        stream = nil
        let old = s
        Task { try? await old.stopCapture() }
    }

    private func startStream(for pid: pid_t) async {
        // 游戏窗口可能比进程晚出现，最多等约 15 秒。
        for _ in 0..<10 {
            guard pid == targetPID, pid > 0 else { return }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                let win = content.windows.first {
                    $0.owningApplication?.processID == pid &&
                    $0.frame.width > 50 && $0.frame.height > 50
                }
                if let win {
                    let s = SCStream(filter: SCContentFilter(desktopIndependentWindow: win),
                                     configuration: SCStreamConfiguration(),
                                     delegate: self)
                    try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
                    try await s.startCapture()
                    stream = s
                    return
                }
            } catch {
                // 通常是未授予「屏幕录制」权限：提示一次，不刷屏、不空转。
                warnPermissionOnce()
                return
            }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
        }
    }

    private func warnPermissionOnce() {
        guard !permissionWarned else { return }
        permissionWarned = true
        SessionLogger.shared.append(L("⚠️ 性能面板帧率需要「屏幕录制」权限：系统设置 → 隐私与安全性 → 屏幕录制，勾选 Barrel 后重开面板。CPU/内存/GPU 不受影响。",
                                       "⚠️ Performance overlay FPS needs Screen Recording permission: System Settings → Privacy & Security → Screen Recording, enable Barrel, then reopen the overlay. CPU/MEM/GPU are unaffected."))
    }
}

extension FPSCounter: SCStreamDelegate, SCStreamOutput {
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen else { return }
        frames += 1
    }
}

// MARK: - 采样模型

final class PerfModel: ObservableObject {
    static let shared = PerfModel()

    @Published var proc: String = L("等待游戏进程", "Waiting for game process")
    @Published var cpu: String = "--"
    @Published var mem: String = "--"
    @Published var gpu: String = "--"
    @Published var etime: String = "--"
    @Published var fps: String = "--"  // 游戏窗口每秒呈现帧数（ScreenCaptureKit 统计）

    private var timer: Timer?

    func start() {
        guard timer == nil else { return }
        // 帧率回调：FPSCounter 在自己的队列里每秒结算一次帧数，回主线程刷新 fps 文案。
        FPSCounter.shared.onFPS = { [weak self] value in
            DispatchQueue.main.async {
                self?.fps = value > 0 ? "\(value)" : "--"
            }
        }
        FPSCounter.shared.start()
        // Timer 在主线程创建并触发；采样（ps/ioreg 是子进程）放后台，结果回主线程
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.sample()
        }
        sample()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        FPSCounter.shared.stop()
        fps = "--"
    }

    private func sample() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let snap = PerfModel.collect()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.proc = snap.proc
                self.cpu = snap.cpu
                self.mem = snap.mem
                self.gpu = snap.gpu
                self.etime = snap.etime
                // 把检测到的游戏 PID 交给帧率计数器去抓它的窗口。
                FPSCounter.shared.setTarget(pid: snap.pid)
            }
        }
    }

    private struct Snapshot {
        var pid: pid_t, proc: String, cpu: String, mem: String, gpu: String, etime: String
    }

    private static func collect() -> Snapshot {
        var snap = Snapshot(pid: 0,
                            proc: L("等待游戏进程", "Waiting for game process"),
                            cpu: "--", mem: "--", gpu: "--", etime: "--")

        // ---- 进程：定位瓶子里的 Wine 游戏进程，取 CPU 最高者 ----
        // 关键修复：原来只认 args 里含 "/Barrel/bottles/" 的进程。但 Steam 从游戏库启动的
        // 游戏，命令行是 Windows 路径（C:\…\game.exe），不含 /Barrel/bottles/，
        // 于是游戏进程被漏掉，CPU/内存永远显示 "--"。
        // 现在两种瓶子里的 Wine 进程都认：
        //   · Barrel 用 Unix 路径直启的（如 steam.exe）—— 含 /Barrel/bottles/
        //   · Wine 内部用 Windows 路径启动的（C:\…、Z:\…）—— Steam 启动的游戏就是这种
        // 再排除 Steam/Wine 自身组件，剩下 CPU 最高的就是游戏；并记下 PID 给帧率抓窗口用。
        if let r = try? Shell.run("/bin/ps",
                                  arguments: ["-axo", "pid=,rss=,pcpu=,etime=,command="],
                                  environment: nil, timeout: 5),
           r.status == 0 {
            let exclude = ["wineserver", "services.exe", "steamservice.exe", "winedevice",
                           "plugplay.exe", "explorer.exe", "steam.exe", "steamwebhelper",
                           "winedbg", "regsvr32", "reg.exe", "bin/wine", "winedllmgr",
                           "rundll32.exe", "conhost.exe", "searchindexer",
                           "grep", "rg ", "/bin/ps"]
            var best: (pid: pid_t, rss: Double, pcpu: Double, etime: String, name: String)? = nil
            for line in r.output.split(separator: "\n") {
                let s = String(line)
                let parts = s.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
                guard parts.count == 5,
                      let pid = Int32(parts[0]),
                      let rss = Double(parts[1]),
                      let pcpu = Double(parts[2]) else { continue }
                let cmd = String(parts[4])
                // 瓶子里的 Wine 进程：Unix 路径直启的，或 Windows 盘符路径（C:\…）的。
                let isWine = cmd.contains("/Barrel/bottles/")
                    || cmd.range(of: #"[A-Za-z]:\\"#, options: .regularExpression) != nil
                guard isWine else { continue }
                if exclude.contains(where: { cmd.contains($0) }) { continue }
                let name = PerfModel.exeName(from: cmd)
                if best == nil || pcpu > best!.pcpu {
                    best = (pid_t(pid), rss, pcpu, String(parts[3]), name)
                }
            }
            if let b = best {
                snap.pid = b.pid
                snap.proc = b.name
                snap.cpu = String(format: "%.0f%%", b.pcpu)
                snap.mem = b.rss >= 1024 * 1024
                    ? String(format: "%.2f GB", b.rss / 1024 / 1024)
                    : String(format: "%.0f MB", b.rss / 1024)
                snap.etime = b.etime
            }
        }

        // ---- 整机 GPU 利用率：ioreg 的 AGXAccelerator PerformanceStatistics ----
        if let g = try? Shell.run("/usr/sbin/ioreg",
                                  arguments: ["-r", "-d", "1", "-c", "IOAccelerator"],
                                  environment: nil, timeout: 5),
           g.status == 0,
           let range = g.output.range(of: #"Device Utilization %"=(\d+)"#, options: .regularExpression) {
            let matched = g.output[range]
            if let num = matched.split(separator: "=").last {
                snap.gpu = String(num) + "%"
            }
        }

        return snap
    }

    /// 从 ps 命令行里提取 .exe 文件名。Windows 路径用 \、且可能含空格
    /// （如 "Program Files"），所以不能按空格切；截到第一个 .exe 为止，
    /// 再取最后一个 \ 或 / 之后的文件名。
    private static func exeName(from cmd: String) -> String {
        let lower = cmd.lowercased()
        if let r = lower.range(of: ".exe") {
            let exePath = String(cmd[..<r.upperBound])
            if let last = exePath.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last {
                return String(last)
            }
            return exePath
        }
        return (cmd as NSString).lastPathComponent
    }
}

// MARK: - 悬浮窗视图

struct PerfOverlayView: View {
    @EnvironmentObject var model: PerfModel

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Circle()
                    .fill(Color.green)
                    .frame(width: 6, height: 6)
                Text(L("Barrel 性能", "Barrel Performance"))
                    .font(appFont(size: 10, weight: .bold))
                    .foregroundColor(.white.opacity(0.92))
                Spacer()
                Text(model.fps)
                    .font(appFont(size: 15, weight: .bold, design: .monospaced))
                    .foregroundColor(.white)
                    .help(L("游戏窗口每秒呈现帧数（需屏幕录制权限）",
                            "Game window frames per second (needs Screen Recording permission)"))
                Text("FPS")
                    .font(appFont(size: 8, weight: .semibold))
                    .foregroundColor(.white.opacity(0.55))
            }

            Text(model.proc)
                .font(appFont(size: 9, design: .monospaced))
                .foregroundColor(.white.opacity(0.65))
                .lineLimit(1)

            HStack {
                metric("CPU", model.cpu)
                Spacer()
                metric("MEM", model.mem)
            }
            HStack {
                metric("GPU", model.gpu)
                Spacer()
                metric(L("运行", "UPTIME"), model.etime)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(width: 184, height: 88, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.white.opacity(0.14), lineWidth: 1)
                )
        )
    }

    private func metric(_ label: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(appFont(size: 9, weight: .medium))
                .foregroundColor(.white.opacity(0.55))
            Text(value)
                .font(appFont(size: 10, weight: .semibold, design: .monospaced))
                .foregroundColor(.white.opacity(0.95))
        }
    }
}
