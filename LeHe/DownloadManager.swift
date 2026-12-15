import Foundation

// MARK: - 下载音质

/// 下载复用第三方音源音质枚举，但与播放音质使用不同的 UserDefaults key。
typealias DownloadQuality = ThirdPartyAudioQuality

extension ThirdPartyAudioQuality {
    static var low: Self { .kb128 }
    static var high: Self { .kb320 }
    static var lossless: Self { .flac }

    var label: String { displayName }

    /// 网易云 player/url 的 level 参数。
    var neteaseLevel: String {
        switch self {
        case .kb128: return "standard"
        case .kb320: return "exhigh"
        case .flac: return "lossless"
        case .flac24bit, .hires, .atmos, .atmosPlus, .master: return "hires"
        }
    }

    /// QQ vkey 的 br 参数。高于 FLAC 的档位使用无损请求，第三方接口仍会
    /// 收到原始质量名称并负责按能力降级。
    var qqBR: String {
        switch self {
        case .kb128: return "M500"
        case .kb320: return "M800"
        case .flac, .flac24bit, .hires, .atmos, .atmosPlus, .master: return "F000"
        }
    }

    /// 酷狗官方接口所能理解的质量档位。
    var beansQuality: BeansAudioQuality {
        switch self {
        case .kb128: return .standard
        case .kb320: return .exhigh
        case .flac: return .lossless
        case .flac24bit, .hires, .atmos, .atmosPlus, .master: return .hires
        }
    }

    var defaultFileExtension: String {
        switch self {
        case .kb128, .kb320: return "mp3"
        case .flac, .flac24bit, .hires, .atmos, .atmosPlus, .master: return "flac"
        }
    }
}

/// 下载结果（downgraded 表示目标音质不可用，已自动降级）
struct DownloadResult {
    let url: URL
    let requestedQuality: DownloadQuality
    let actualQuality: DownloadQuality
    let downgraded: Bool
    let sourceName: String?
}

struct ResolvedDownloadURL {
    let url: URL
    let actualQuality: DownloadQuality
    let sourceName: String?
}

// MARK: - 歌曲下载（自动换路：第三方/官方互为兜底）

/// 下载歌曲到临时目录（不自动保存到本地）：下载完成后交给播放页弹原生分享，由用户自行选择保存或转发
@MainActor
final class DownloadManager {
    static let shared = DownloadManager()

    private init() {}

    @discardableResult
    func download(song: Song, quality: DownloadQuality) async -> Result<DownloadResult, Error> {
        let chain = quality.fallbackChain
        var failures: [String] = []
        var excludedHosts = Set<String>()
        BeansLogger.shared.log(
            "下载开始：\(song.name) 平台=\(song.source.rawValue) 请求音质=\(quality.rawValue)",
            level: .info
        )

        for (index, current) in chain.enumerated() {
            // 每个音质档位依次尝试多条路：第三方与官方互为兜底。
            // 旧逻辑只取一条解析地址，源站返回 521 后仅降音质反复撞同一死站，
            // 永远切不到官方地址，这正是「能播不能下」的主因。
            let candidates = await resolveCandidatesWithTimeout(
                song: song, quality: current, excludedHosts: excludedHosts
            )
            if candidates.isEmpty {
                failures.append("音质\(current.rawValue)解析不到地址")
                continue
            }
            for resolved in candidates {
                switch await attemptDownload(song: song, resolved: resolved) {
                case .success(let dest, let response):
                    let actualQuality = resolved.actualQuality
                    let ext = fileExtension(for: resolved.url, response: response, quality: actualQuality)
                    let finalDest = dest.deletingPathExtension().appendingPathExtension(ext)
                    if finalDest != dest {
                        try? FileManager.default.removeItem(at: finalDest)
                        try? FileManager.default.moveItem(at: dest, to: finalDest)
                    }
                    let downgraded = index > 0 || actualQuality != quality
                    BeansLogger.shared.log(
                        "下载成功：\(song.name) 平台=\(song.source.rawValue) 请求音质=\(quality.rawValue) 实际音质=\(actualQuality.rawValue) 降级=\(downgraded ? "是" : "否") 来源=\(resolved.sourceName ?? "官方") 地址=\(safeURLSummary(resolved.url))",
                        level: .info
                    )
                    return .success(
                        DownloadResult(
                            url: finalDest,
                            requestedQuality: quality,
                            actualQuality: actualQuality,
                            downgraded: downgraded,
                            sourceName: resolved.sourceName
                        )
                    )
                case .failure(let message, let failedHost):
                    failures.append(message)
                    if let failedHost { excludedHosts.insert(failedHost) }
                }
            }
            // 本档位全灭：排除已死节点后重新解析一次第三方（换节点/换源），再试一轮
            if !excludedHosts.isEmpty,
               let retry = await resolveThirdPartyWithTimeout(
                   song: song, quality: current, excludedHosts: excludedHosts
               ),
               let host = retry.url.host?.lowercased(), !excludedHosts.contains(host) {
                switch await attemptDownload(song: song, resolved: retry) {
                case .success(let dest, let response):
                    let ext = fileExtension(for: retry.url, response: response, quality: retry.actualQuality)
                    let finalDest = dest.deletingPathExtension().appendingPathExtension(ext)
                    if finalDest != dest {
                        try? FileManager.default.removeItem(at: finalDest)
                        try? FileManager.default.moveItem(at: dest, to: finalDest)
                    }
                    return .success(
                        DownloadResult(
                            url: finalDest,
                            requestedQuality: quality,
                            actualQuality: retry.actualQuality,
                            downgraded: index > 0 || retry.actualQuality != quality,
                            sourceName: retry.sourceName
                        )
                    )
                case .failure(let message, let failedHost):
                    failures.append(message)
                    if let failedHost { excludedHosts.insert(failedHost) }
                }
            }
        }

        // 跨平台兜底：原平台全灭时匹配 QQ 同名歌（歌名归一化+歌手/时长校验，不下错歌）
        if song.source != .qq, AutoSwitchPlatformOnFailure.isEnabled,
           PlaybackSourcePreference.current != .official,
           let matched = await matchQQSong(song: song) {
            BeansLogger.shared.log("下载跨平台兜底：\(song.name) 改用 QQ 同名歌曲", level: .info)
            for current in chain {
                let candidates = await resolveCandidatesWithTimeout(
                    song: matched, quality: current, excludedHosts: excludedHosts
                )
                for resolved in candidates {
                    switch await attemptDownload(song: song, resolved: resolved) {
                    case .success(let dest, let response):
                        let ext = fileExtension(for: resolved.url, response: response, quality: resolved.actualQuality)
                        let finalDest = dest.deletingPathExtension().appendingPathExtension(ext)
                        if finalDest != dest {
                            try? FileManager.default.removeItem(at: finalDest)
                            try? FileManager.default.moveItem(at: dest, to: finalDest)
                        }
                        return .success(
                            DownloadResult(
                                url: finalDest,
                                requestedQuality: quality,
                                actualQuality: resolved.actualQuality,
                                downgraded: resolved.actualQuality != quality,
                                sourceName: resolved.sourceName ?? "QQ音乐"
                            )
                        )
                    case .failure(let message, let failedHost):
                        failures.append("跨平台\(message)")
                        if let failedHost { excludedHosts.insert(failedHost) }
                    }
                }
            }
        }

        let detail = failures.first ?? "所有来源均不可用"
        BeansLogger.shared.log(
            "下载失败：\(song.name) 平台=\(song.source.rawValue) 请求音质=\(quality.rawValue) 明细=\(failures.joined(separator: "；"))",
            level: .error
        )
        return .failure(NetEaseError.unknown("\(detail)，已自动换路重试仍失败，可换音质或稍后再试"))
    }

    private enum AttemptOutcome {
        case success(URL, URLResponse)
        case failure(String, String?)
    }

    /// 真下载一条候选地址；失败返回人话原因与失败域名（供排除死站重解析）。
    private func attemptDownload(song: Song, resolved: ResolvedDownloadURL) async -> AttemptOutcome {
        let route = resolved.sourceName.map { "第三方音源「\($0)」" } ?? "官方地址"
        do {
            let request = downloadRequest(for: resolved.url, song: song)
            let (downloaded, response) = try await URLSession.shared.download(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                try? FileManager.default.removeItem(at: downloaded)
                let hint = http.statusCode == 521 || http.statusCode == 502 || http.statusCode == 503
                    ? "源站暂时不可用"
                    : "服务器拒绝了请求"
                return .failure("\(route)\(hint)（HTTP \(http.statusCode)）", resolved.url.host?.lowercased())
            }
            guard isUsableAudioFile(at: downloaded, response: response) else {
                try? FileManager.default.removeItem(at: downloaded)
                return .failure("\(route)返回的不是有效音频", resolved.url.host?.lowercased())
            }
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("BeansShare", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let safeName = "\(song.name) - \(song.artists)"
                .replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: ":", with: "-")
            let dest = dir.appendingPathComponent("\(safeName).tmp")
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: downloaded, to: dest)
            return .success(dest, response)
        } catch {
            return .failure("\(route)连接失败（\(error.localizedDescription)）", resolved.url.host?.lowercased())
        }
    }

    /// 一档音质的全部候选：按来源偏好排序，第三方与官方都给出、互为兜底。
    private func resolveCandidatesWithTimeout(
        song: Song, quality: DownloadQuality, excludedHosts: Set<String>
    ) async -> [ResolvedDownloadURL] {
        await withTaskGroup(of: [ResolvedDownloadURL].self) { group in
            group.addTask { await self.resolveCandidates(song: song, quality: quality, excludedHosts: excludedHosts) }
            group.addTask {
                try? await Task.sleep(nanoseconds: 25_000_000_000)
                return []
            }
            for await result in group {
                group.cancelAll()
                return result
            }
            return []
        }
    }

    private func resolveCandidates(
        song: Song, quality: DownloadQuality, excludedHosts: Set<String>
    ) async -> [ResolvedDownloadURL] {
        let preference = PlaybackSourcePreference.current
        var thirdParty: ResolvedDownloadURL?
        var official: ResolvedDownloadURL?
        if preference != .official {
            thirdParty = await resolveThirdParty(song: song, quality: quality, excludedHosts: excludedHosts)
        }
        if preference != .thirdParty {
            official = await resolveOfficial(song: song, quality: quality)
        }
        // 偏好第三方时第三方在前，偏好官方时官方在前，自动时第三方在前（与播放一致）
        let ordered = preference == .official ? [official, thirdParty] : [thirdParty, official]
        var seen = Set<String>()
        return ordered.compactMap { $0 }.filter { seen.insert($0.url.absoluteString).inserted }
    }

    private func resolveThirdPartyWithTimeout(
        song: Song, quality: DownloadQuality, excludedHosts: Set<String>
    ) async -> ResolvedDownloadURL? {
        await withTaskGroup(of: ResolvedDownloadURL?.self) { group in
            group.addTask { await self.resolveThirdParty(song: song, quality: quality, excludedHosts: excludedHosts) }
            group.addTask {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                return nil
            }
            for await result in group {
                group.cancelAll()
                return result
            }
            return nil
        }
    }

    private func resolveThirdParty(
        song: Song, quality: DownloadQuality, excludedHosts: Set<String>
    ) async -> ResolvedDownloadURL? {
        let thirdPartyID = song.source == .netease ? song.id : (song.source == .qq ? song.id : 0)
        let thirdPartyKugouID = song.kugouHash ?? song.kugouAlbumAudioId
        guard let resolved = await UnblockService.resolve(
            name: song.name,
            artists: song.artists,
            neteaseID: thirdPartyID,
            songSource: song.source,
            qqMid: song.qqMid,
            qqMediaMid: song.qqMediaMid,
            kugouID: thirdPartyKugouID,
            quality: quality,
            excludedHosts: excludedHosts
        ) else { return nil }
        BeansLogger.shared.log(
            "下载第三方候选：\(song.name) 来源=\(resolved.source) 请求音质=\(quality.rawValue) 实际音质=\(resolved.quality.rawValue)",
            level: .info
        )
        return ResolvedDownloadURL(url: resolved.url, actualQuality: resolved.quality, sourceName: resolved.source)
    }

    private func resolveOfficial(song: Song, quality: DownloadQuality) async -> ResolvedDownloadURL? {
        if song.source == .qq, let mid = song.qqMid {
            guard let result = try? await QQMusicAPI.shared.songURLResult(
                songmid: mid,
                mediaMid: song.qqMediaMid,
                quality: quality.beansQuality
            ),
            let url = URL(string: result.url) else { return nil }
            return ResolvedDownloadURL(
                url: url,
                actualQuality: Self.downloadQuality(forQQBR: result.br),
                sourceName: nil
            )
        } else if song.source == .kugou {
            guard let urlString = try? await KugouMusicAPI.shared.songURL(song: song, quality: quality.beansQuality),
                  let url = URL(string: urlString) else { return nil }
            return ResolvedDownloadURL(url: url, actualQuality: quality, sourceName: nil)
        } else {
            let urls = try? await NetEaseAPI.shared.songURLs(ids: [song.id], level: quality.neteaseLevel)
            guard let urlString = urls?[song.id], let url = URL(string: urlString) else { return nil }
            return ResolvedDownloadURL(url: url, actualQuality: quality, sourceName: nil)
        }
    }

    /// QQ 同名匹配：歌名归一化相等/互含 + 歌手或时长校验，找不到宁可失败不下错歌。
    private func matchQQSong(song: Song) async -> Song? {
        let keyword = ([song.name, song.artists].filter { !$0.isEmpty }).joined(separator: " ")
        guard !keyword.isEmpty,
              let results = try? await QQMusicAPI.shared.searchSongs(keyword: keyword, limit: 8),
              !results.isEmpty else { return nil }
        let artistTokens = song.artists.lowercased()
            .split(whereSeparator: { $0 == " " || $0 == "/" || $0 == "&" }).map(String.init)
        let nameMatched = results.filter { Self.titlesMatch($0.name, song.name) }
        if let hit = nameMatched.first(where: { candidate in
            let durOK = abs(candidate.duration - song.duration) < 12
            let candidateArtists = candidate.artists.lowercased()
            let artistOK = artistTokens.contains { !$0.isEmpty && candidateArtists.contains($0) }
            return durOK && artistOK
        }) {
            return hit
        }
        if let hit = nameMatched.min(by: { abs($0.duration - song.duration) < abs($1.duration - song.duration) }),
           abs(hit.duration - song.duration) < 6 {
            return hit
        }
        return nil
    }

    private static func titlesMatch(_ lhs: String, _ rhs: String) -> Bool {
        func normalize(_ value: String) -> String {
            var text = value.lowercased()
            for pair in [("(", ")"), ("（", "）"), ("[", "]"), ("【", "】")] {
                while let open = text.range(of: pair.0),
                      let close = text.range(of: pair.1, range: open.upperBound..<text.endIndex) {
                    text.removeSubrange(open.lowerBound..<close.upperBound)
                }
            }
            let stripped = text.unicodeScalars.filter {
                CharacterSet.alphanumerics.contains($0) || $0.value > 0x2E7F
            }
            return String(String.UnicodeScalarView(stripped))
        }
        let a = normalize(lhs)
        let b = normalize(rhs)
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b { return true }
        guard min(a.count, b.count) >= 3 else { return false }
        return a.contains(b) || b.contains(a)
    }

    private func downloadRequest(for url: URL, song: Song) -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue("Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:80.0) Gecko/20100101 Firefox/80.0", forHTTPHeaderField: "User-Agent")
        request.setValue("*/*", forHTTPHeaderField: "Accept")

        if url.host?.lowercased().contains("music.126.net") == true
            || url.host?.lowercased().contains("music.163.com") == true {
            request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        } else if isQQHost(url.host) {
            request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
            let cookie = QQMusicAuth.shared.cookieHeader
            if !cookie.isEmpty {
                request.setValue(cookie, forHTTPHeaderField: "Cookie")
            }
        } else if url.host?.lowercased().contains("kugou") == true
                    || url.host?.lowercased().contains("kgimg.com") == true {
            request.setValue("https://www.kugou.com/", forHTTPHeaderField: "Referer")
            let cookie = KugouMusicAuth.shared.cookieHeader
            if !cookie.isEmpty {
                request.setValue(cookie, forHTTPHeaderField: "Cookie")
            }
        }
        return request
    }

    private func isQQHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return host.contains("qq.com")
            || host.contains("qqmusic")
            || host.contains("ptqqmusic")
            || host.contains("gitv.tv")
    }

    private static func downloadQuality(forQQBR br: String) -> DownloadQuality {
        switch br.uppercased() {
        case "M500": return .kb128
        case "M800": return .kb320
        case "C400": return .kb320
        case "F000": return .flac
        default: return .kb128
        }
    }

    private func fileExtension(for url: URL, response: URLResponse, quality: DownloadQuality) -> String {
        if let mimeType = response.mimeType?.lowercased() {
            if mimeType.contains("flac") { return "flac" }
            if mimeType.contains("mpeg") || mimeType.contains("mp3") { return "mp3" }
            if mimeType.contains("mp4") || mimeType.contains("m4a") { return "m4a" }
            if mimeType.contains("aac") { return "aac" }
            if mimeType.contains("ogg") { return "ogg" }
            if mimeType.contains("wav") { return "wav" }
        }

        let knownExtensions = Set(["mp3", "m4a", "flac", "aac", "ogg", "wav"])
        let urlExtension = url.pathExtension.lowercased()
        if knownExtensions.contains(urlExtension) {
            return urlExtension
        }
        if let suggestedFilename = response.suggestedFilename,
           let responseExtension = suggestedFilename.split(separator: ".").last.map({ String($0).lowercased() }),
           knownExtensions.contains(responseExtension) {
            return responseExtension
        }
        return quality.defaultFileExtension
    }

    /// 防止接口返回 HTTP 200 的 JSON/HTML 错误页被保存为歌曲，并阻断音质降级。
    private func isUsableAudioFile(at url: URL, response: URLResponse) -> Bool {
        if let mimeType = response.mimeType?.lowercased(),
           mimeType.contains("text/") || mimeType.contains("json") || mimeType.contains("html") {
            return false
        }

        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let fileSize = attributes[.size] as? NSNumber,
              fileSize.int64Value > 1024 else {
            return false
        }

        guard let handle = try? FileHandle(forReadingFrom: url) else { return true }
        defer { try? handle.close() }
        let prefix = (try? handle.read(upToCount: 64)) ?? Data()
        guard !prefix.isEmpty else { return false }
        let text = String(data: prefix, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        return !text.hasPrefix("{")
            && !text.hasPrefix("[")
            && !text.hasPrefix("<html")
            && !text.hasPrefix("<!doctype")
    }

    private func safeURLSummary(_ url: URL) -> String {
        let host = url.host ?? "?"
        let path = url.path.isEmpty ? "/" : url.path
        let shortPath = path.count > 64 ? String(path.prefix(64)) + "..." : path
        return "\(host)\(shortPath)"
    }
}
