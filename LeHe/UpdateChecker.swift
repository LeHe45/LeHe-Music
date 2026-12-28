import Foundation

struct UpdateChecker {
    static let repoPath = "LeHe45/LeHe-Music"
    static let releasePageURL = URL(string: "https://github.com/\(repoPath)/releases/latest")!
    private static let latestAPI = URL(string: "https://api.github.com/repos/\(repoPath)/releases/latest")!
    private static let suppressedVersionKey = "beans.updateCheck.suppressedVersion"

    struct ReleaseInfo {
        let version: String
        /// 内部构建号：同版本号靠它判断新旧（热更新只发新 build 时也能查到）
        let build: Int
        var displayVersion: String { build > 0 ? "\(version) (build \(build))" : version }
        var suppressKey: String { "\(version)-\(build)" }
        let name: String
        let body: String
        let htmlURL: URL
        let assetURL: URL?
        let notesImageURL: URL?
        let notesTextColorHex: String?
    }

    enum CheckResult {
        case update(ReleaseInfo)
        case upToDate
        case failed
    }

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    }

    static var currentBuild: Int {
        Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0
    }

    static func checkIfNeeded() async -> ReleaseInfo? {
        guard let info = try? await fetchLatest(), isNewer(info) else { return nil }
        if UserDefaults.standard.string(forKey: suppressedVersionKey) == info.suppressKey { return nil }
        return info
    }

    static func checkNow() async -> CheckResult {
        do {
            let info = try await fetchLatest()
            return isNewer(info) ? .update(info) : .upToDate
        } catch {
            return .failed
        }
    }

    static func suppress(info: ReleaseInfo) {
        UserDefaults.standard.set(info.suppressKey, forKey: suppressedVersionKey)
        UserDefaults.standard.synchronize()
    }

    static func fetchLatest() async throws -> ReleaseInfo {
        var request = URLRequest(url: latestAPI)
        request.setValue("LeHe-Music/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String,
              let html = json["html_url"] as? String,
              let url = URL(string: html) else {
            throw URLError(.cannotParseResponse)
        }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        // 多个 IPA 资产时选 build 号最大的，避免拿到旧包
        let assetURLs: [URL] = ((json["assets"] as? [[String: Any]]) ?? [])
            .compactMap { $0["browser_download_url"] as? String }
            .filter { $0.lowercased().hasSuffix(".ipa") }
            .compactMap { URL(string: $0) }
        let assetURL = assetURLs.max { buildNumber(in: $0.lastPathComponent) < buildNumber(in: $1.lastPathComponent) }
        let name = json["name"] as? String ?? tag
        let body = json["body"] as? String ?? ""
        let build = max(
            assetURL.map { buildNumber(in: $0.lastPathComponent) } ?? 0,
            max(buildNumber(in: name), buildNumber(in: body))
        )
        return ReleaseInfo(
            version: version,
            build: build,
            name: name,
            body: body,
            htmlURL: url,
            assetURL: assetURL,
            notesImageURL: nil,
            notesTextColorHex: nil
        )
    }

    /// 热更新判定：版本号优先，同版本比 build 号
    static func isNewer(_ info: ReleaseInfo) -> Bool {
        if info.version != currentVersion {
            return isNewer(info.version, than: currentVersion)
        }
        return info.build > currentBuild
    }

    /// 从文件名/标题/说明里解析 build 号，如 LeHe-Music-1.8.1-build55.ipa
    static func buildNumber(in text: String) -> Int {
        let pattern = #"build\s*(\d+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return 0 }
        return Int(text[range]) ?? 0
    }

    static func isNewer(_ remote: String, than current: String) -> Bool {
        func parts(_ v: String) -> [Int] {
            v.split(separator: ".").compactMap { Int($0) }
        }
        let r = parts(remote)
        let c = parts(current)
        let count = max(r.count, c.count)
        for i in 0..<count {
            let a = i < r.count ? r[i] : 0
            let b = i < c.count ? c[i] : 0
            if a != b { return a > b }
        }
        return false
    }

}
