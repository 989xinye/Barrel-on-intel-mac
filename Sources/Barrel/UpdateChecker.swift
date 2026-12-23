import Foundation
import AppKit
import Combine

// MARK: - 检查更新
//
// 每次启动后台请求 GitHub Releases 最新版本，和本地版本号比对。
// 有新版本时在「瓶子」页启动箱上方弹出一条可关闭的提示条；
// 关闭后会记住该版本，同一版本不再重复打扰，直到更新的版本发布。
// 「设置」页还提供手动检查按钮，带状态反馈。
//
// 设计原则：检查更新是锦上添花——任何网络/解析失败一律静默，
// 绝不影响 App 的主功能。

/// 一次更新检查的结果
struct UpdateInfo: Equatable {
    /// 最新版本号，已去掉前缀 v（例如 "2.03"）
    let latestVersion: String
    /// Release 页面地址
    let releaseURL: String
    /// DMG 下载直链（取第一个 .dmg 资源；没有则为 nil）
    let downloadURL: String?
    /// Release 说明（GitHub body 原始文本，可能为空）
    let releaseNotes: String
}

final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()

    /// 当前查到的可用更新。
    /// nil = 还没查 / 没有新版本 / 网络失败 / 已被用户关掉。
    @Published private(set) var availableUpdate: UpdateInfo?

    /// 最近一次（自动）检查是否失败（静默，仅诊断可能用到）
    @Published private(set) var lastCheckFailed: Bool = false

    /// 手动检查的状态反馈，驱动设置页「检查更新」按钮下方的状态行
    enum ManualCheckState: Equatable {
        case idle              // 还没点过
        case checking          // 正在请求
        case upToDate          // 已是最新
        case foundNew(String)  // 发现新版本（版本号）
        case failed            // 网络/解析失败
    }
    @Published private(set) var manualCheckState: ManualCheckState = .idle

    private let repo = "989xinye/Barrel"
    /// 记住「已被用户关掉的版本」，避免每次启动都弹同一个版本
    private let dismissedKey = "update.dismissedVersion"

    private init() {}

    /// 本地 App 版本号：读 Info.plist 的 CFBundleShortVersionString。
    /// swift run 开发态下没有 Info.plist，返回 "0.0.0" 视作最低——
    /// 这样联调时也能触发提示，方便确认整条链路是通的。
    var currentVersion: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        return (v?.isEmpty == false) ? v! : "0.0.0"
    }

    /// 给界面显示用：开发态（无 Info.plist）显示「开发版」，否则显示 v + 版本号
    var displayVersion: String {
        let v = currentVersion
        return v == "0.0.0" ? L("开发版", "dev") : ("v" + v)
    }

    // MARK: 启动时自动检查（静默）

    func checkForUpdatesIfNeeded() {
        fetchLatest { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .failure:
                DispatchQueue.main.async { self.lastCheckFailed = true }
            case .success(let info):
                let isNewer = self.isVersion(info.latestVersion, newerThan: self.currentVersion)
                let dismissed = UserDefaults.standard.string(forKey: self.dismissedKey)
                DispatchQueue.main.async {
                    self.lastCheckFailed = false
                    self.availableUpdate = (isNewer && dismissed != info.latestVersion) ? info : nil
                }
            }
        }
    }

    // MARK: 设置页手动检查（带状态反馈）

    func checkForUpdatesManual() {
        manualCheckState = .checking
        fetchLatest { [weak self] result in
            guard let self = self else { return }
            DispatchQueue.main.async {
                switch result {
                case .failure:
                    self.manualCheckState = .failed
                case .success(let info):
                    let isNewer = self.isVersion(info.latestVersion, newerThan: self.currentVersion)
                    let dismissed = UserDefaults.standard.string(forKey: self.dismissedKey)
                    if isNewer && dismissed != info.latestVersion {
                        // 发现新版本：弹提示条 + 状态显示版本号
                        self.availableUpdate = info
                        self.manualCheckState = .foundNew(info.latestVersion)
                    } else {
                        // 已是最新（或被关掉的同版本）：清掉提示条，显示「已是最新」
                        self.availableUpdate = nil
                        self.manualCheckState = .upToDate
                    }
                }
            }
        }
    }

    /// 用户点「×」关闭提示：记住这个版本，本次及后续启动不再弹同一版本。
    func dismiss() {
        if let v = availableUpdate?.latestVersion {
            UserDefaults.standard.set(v, forKey: dismissedKey)
        }
        availableUpdate = nil
    }

    /// 打开下载：优先 DMG 直链，否则跳 Release 页面。
    func openDownload() {
        let urlString = availableUpdate?.downloadURL
            ?? availableUpdate?.releaseURL
            ?? "https://github.com/\(repo)/releases/latest"
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: 网络

    /// 拉取 GitHub 最新 release 并解析。completion 在后台线程回调，调用方自行切主线程。
    /// 先走 api.github.com（标准接口，能拿到 DMG 直链）；失败时回退到 github.com 网页的
    /// Atom 源——国内网络里 api.github.com 常不可达，而 github.com 网页通常仍能访问。
    /// 每一步都写日志，方便在「操作日志」里看到失败原因。
    private func fetchLatest(completion: @escaping (Result<UpdateInfo, Error>) -> Void) {
        SessionLogger.shared.append(L("检查更新：请求 GitHub Releases…", "Update check: requesting GitHub Releases…"))
        fetchFromAPI { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let info):
                SessionLogger.shared.append(L("检查更新：最新版本 ", "Update check: latest ") + info.latestVersion
                                            + L("，本地 ", ", local ") + self.currentVersion)
                completion(.success(info))
            case .failure(let apiErr):
                // api.github.com 不可达（超时/被墙）时回退到 github.com 网页源
                SessionLogger.shared.append(L("检查更新：API 直连失败，回退网页源。错误：",
                                               "Update check: API failed, falling back to web feed. Error: ")
                                            + "\(apiErr)")
                self.fetchFromAtomFeed { atomResult in
                    switch atomResult {
                    case .success(let info):
                        SessionLogger.shared.append(L("检查更新：网页源取得最新版本 ", "Update check: web feed latest ")
                                                    + info.latestVersion)
                        completion(.success(info))
                    case .failure(let atomErr):
                        SessionLogger.shared.append(L("检查更新：失败。API：", "Update check: failed. API: ")
                                                    + "\(apiErr)" + L("；网页源：", "; web: ") + "\(atomErr)")
                        completion(.failure(atomErr))
                    }
                }
            }
        }
    }

    /// 主源：api.github.com/releases/latest（含 DMG 资源直链）
    private func fetchFromAPI(completion: @escaping (Result<UpdateInfo, Error>) -> Void) {
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
            completion(.failure(NSError(domain: "UpdateChecker", code: 1)))
            return
        }
        var request = URLRequest(url: url)
        // GitHub API 要求带 User-Agent，否则会返回 403
        request.setValue("Barrel/" + currentVersion + " (macOS; +https://github.com/\(repo))",
                         forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15
        URLSession.shared.dataTask(with: request) { data, _, error in
            if let error = error {
                completion(.failure(error))
                return
            }
            guard let data = data,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                completion(.failure(NSError(domain: "UpdateChecker", code: 2)))
                return
            }
            let tagName = obj["tag_name"] as? String ?? ""
            let htmlURL = obj["html_url"] as? String ?? ""
            let body = obj["body"] as? String ?? ""
            // 找第一个 .dmg 资源做下载直链
            var dmgURL: String?
            if let assets = obj["assets"] as? [[String: Any]] {
                for asset in assets {
                    let name = (asset["name"] as? String ?? "").lowercased()
                    if name.hasSuffix(".dmg") {
                        dmgURL = asset["browser_download_url"] as? String
                        break
                    }
                }
            }
            let info = UpdateInfo(latestVersion: self.canonicalVersion(tagName),
                                  releaseURL: htmlURL,
                                  downloadURL: dmgURL,
                                  releaseNotes: body)
            completion(.success(info))
        }.resume()
    }

    /// 备用源：github.com 网页的 Atom feed（api.github.com 不可达时用）。
    /// 能拿到最新版本号和 release 页面地址，但不含 DMG 资源直链（下载时回退到 release 页面）。
    private func fetchFromAtomFeed(completion: @escaping (Result<UpdateInfo, Error>) -> Void) {
        guard let url = URL(string: "https://github.com/\(repo)/releases.atom") else {
            completion(.failure(NSError(domain: "UpdateChecker", code: 4)))
            return
        }
        var request = URLRequest(url: url)
        request.setValue("Barrel/" + currentVersion + " (macOS; +https://github.com/\(repo))",
                         forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15
        URLSession.shared.dataTask(with: request) { data, _, error in
            if let error = error {
                completion(.failure(error))
                return
            }
            guard let data = data, let xml = String(data: data, encoding: .utf8) else {
                completion(.failure(NSError(domain: "UpdateChecker", code: 5)))
                return
            }
            guard let entry = Self.firstEntry(in: xml),
                  let title = Self.firstTag(in: entry, "title"), !title.isEmpty,
                  let link = Self.firstLink(in: entry) else {
                completion(.failure(NSError(domain: "UpdateChecker", code: 6,
                                            userInfo: [NSLocalizedDescriptionKey: "no release entry in atom feed"])))
                return
            }
            let info = UpdateInfo(latestVersion: self.canonicalVersion(title),
                                  releaseURL: link,
                                  downloadURL: nil,
                                  releaseNotes: "")
            completion(.success(info))
        }.resume()
    }

    /// XML 里第一个 <entry>…</entry> 子串
    private static func firstEntry(in xml: String) -> String? {
        guard let open = xml.range(of: "<entry>"),
              let close = xml.range(of: "</entry>", range: open.upperBound..<xml.endIndex) else { return nil }
        return String(xml[open.lowerBound..<close.upperBound])
    }

    /// XML 片段里第一个 <tag …>内容</tag> 的内容
    private static func firstTag(in xml: String, _ tag: String) -> String? {
        guard let open = xml.range(of: "<\(tag)") else { return nil }
        let rest = xml[open.upperBound...]
        guard let gt = rest.range(of: ">"),
              let close = rest.range(of: "</\(tag)>") else { return nil }
        return String(rest[gt.upperBound..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// XML 片段里第一个 <link … href="…"> 的 href
    private static func firstLink(in xml: String) -> String? {
        guard let link = xml.range(of: "<link ") else { return nil }
        let rest = xml[link.upperBound...]
        guard let href = rest.range(of: "href=\"") else { return nil }
        let after = rest[href.upperBound...]
        guard let endQuote = after.firstIndex(of: "\"") else { return nil }
        return String(after[..<endQuote])
    }

    // MARK: 版本号工具

    /// "v2.03" / "2.03" / "V2.03.1" → "2.03" / "2.03.1"（只去掉前缀 v/V）
    private func canonicalVersion(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("v") || s.hasPrefix("V") { s.removeFirst() }
        return s.isEmpty ? "0.0.0" : s
    }

    /// 按点分数字逐段比较：2.10 > 2.9，2.03 == 2.3，2.4 > 2.3.9
    private func isVersion(_ a: String, newerThan b: String) -> Bool {
        let pa = canonicalVersion(a).split(separator: ".").compactMap { Int($0) }
        let pb = canonicalVersion(b).split(separator: ".").compactMap { Int($0) }
        let n = max(pa.count, pb.count)
        for i in 0..<n {
            let x = i < pa.count ? pa[i] : 0
            let y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }
}
