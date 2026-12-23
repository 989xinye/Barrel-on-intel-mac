import Foundation
import CoreGraphics
import Darwin

// MARK: - Wine 画面渲染检测
//
// 需求：Steam 启动后，「是否已经真正画出窗口」不能靠猜。
// 这里用系统的 CoreGraphics 窗口列表（不需要辅助功能权限）判断：
//
//   1. 遍历当前屏幕上所有 `layer == 0` 且尺寸够大的窗口；
//   2. 拿到每个窗口的 owner PID，再用 proc_pidpath 取进程可执行文件路径；
//   3. 路径落在当前瓶子的 prefix 里，或进程名是 wine/wineserver/steam，
//      就认为 Wine 已经渲染出画面。
//
// 只读系统窗口信息，不注入、不拦消息，权限要求最低。

enum WineRenderer {

    struct Probe {
        /// 是否检测到 Wine 画出的窗口
        var rendered: Bool
        /// 检测到的窗口尺寸（诊断用）
        var windowSize: CGSize?
        /// 匹配到的进程标识（诊断用）
        var processLabel: String?
    }

    /// 判断某个窗口是否算「Wine 渲染出来了」。
    ///
    /// - Parameter prefixPath: 当前瓶子的 prefix 路径；进程路径落在它下面最可靠。
    static func probe(prefixPath: String?) -> Probe {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else {
            return Probe(rendered: false, windowSize: nil, processLabel: nil)
        }

        let prefix = prefixPath.map { ($0 as NSString).resolvingSymlinksInPath }

        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            guard let bounds = info[kCGWindowBounds as String] as? [String: Any] else { continue }
            let w = bounds["Width"] as? Double ?? 0
            let h = bounds["Height"] as? Double ?? 0
            // 太小的窗口是托盘图标、提示气泡之类，不算「画出界面」
            guard w >= 200, h >= 150 else { continue }
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid > 0 else { continue }

            let owner = info[kCGWindowOwnerName as String] as? String ?? ""
            let path = executablePath(of: pid)

            if let prefix, !path.isEmpty,
               path.hasPrefix(prefix + "/") || path.hasPrefix(prefix) {
                return Probe(rendered: true,
                             windowSize: CGSize(width: w, height: h),
                             processLabel: owner)
            }

            // 兜底：窗口属主名或可执行文件明显是 Wine/Steam 系。
            // Wine 的程序有时把 owner 设成 Windows 程序名（如 steam），
            // 而可执行文件是 wine 的 loader，所以两边都看。
            let loweredOwner = owner.lowercased()
            let loweredPath = path.lowercased()
            let looksWine = loweredOwner.contains("wine")
                || loweredOwner.contains("steam")
                || loweredPath.contains("/wine")
                || loweredPath.contains("steam.exe")
            if looksWine {
                return Probe(rendered: true,
                             windowSize: CGSize(width: w, height: h),
                             processLabel: owner.isEmpty ? path : owner)
            }
        }

        return Probe(rendered: false, windowSize: nil, processLabel: nil)
    }

    /// 用 libproc 取进程可执行文件路径（不需要权限，比 ps 快且不受 PATH 影响）。
    private static func executablePath(of pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(MAXPATHLEN))
        guard length > 0 else { return "" }
        return String(cString: buffer)
    }
}