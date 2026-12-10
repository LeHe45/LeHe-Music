import Foundation

/// 汽水音乐官方接口错误。
/// 搜索接口需要 BDMS 应用级签名（X-Helios / X-Medusa，由官方原生模块生成），
/// Swift 内无法复现，因此搜索类接口统一抛 searchUnavailable，
/// 不返回空结果冒充“没有找到”，调用方会把原因直接展示给用户。
enum SodaMusicError: LocalizedError {
    case searchUnavailable
    case playlistUnavailable
    case network
    case decoding(String)

    var errorDescription: String? {
        switch self {
        case .searchUnavailable:
            return "汽水音乐搜索暂不可用：该接口需要官方应用签名，App 内暂时无法搜索汽水曲库，可先从排行榜或每日推荐里选歌"
        case .playlistUnavailable:
            return "汽水音乐歌单暂不支持"
        case .network:
            return "网络连接失败，请检查网络"
        case .decoding(let message):
            return message.isEmpty ? "数据解析失败" : "数据解析失败：\(message)"
        }
    }
}

/// 汽水音乐官方接口（游客身份，无需登录；2026-12-10 实测）。
/// 曲目详情 / 歌词 / 播放地址 / 排行榜均走公开 Web 端点，无需签名：
/// - 详情：beta-luna.douyin.com/luna/h5/seo_track（曲名、歌手、专辑、封面、时长、VIP 标记、KRC 歌词、GetPlayInfo 签名链接）
/// - 播放：详情里的 GetPlayInfo 链接（vod-luna.douyin.com，有效期约 24 小时，现取现用，不缓存）
/// - 排行榜：api5-lf.qishui.com/luna/charts/<id>?charge=0
/// - 封面：专辑 url_cover 的 urls[0] + uri + "~c5_400x400.jpeg"
/// 搜索接口需要 BDMS 签名，App 内暂不可用（见 SodaMusicError.searchUnavailable）。
/// 登录是抖音账号体系，扫码流程未完整验证，本版只做游客访问，不提供登录入口。
final class SodaMusicAPI {
    static let shared = SodaMusicAPI()

    /// 内置榜单（公开资料 ID，2026-12-10 实测均可返回数据；榜单每周四更新）
    static let chartIDs: [(id: String, name: String)] = [
        ("7036274230471712007", "热歌榜"),
        ("7060812597884869927", "新歌榜"),
        ("7061475546400005410", "欧美榜"),
        ("7415959718721494311", "音乐人歌曲榜"),
    ]
    static let hotChartID = "7036274230471712007"

    private let session: URLSession
    private static let browserUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36"

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.httpShouldSetCookies = false
        session = URLSession(configuration: config)
    }

    // MARK: - 排行榜

    /// 四个内置榜单（并行拉取，保持内置顺序；单个榜单失败不影响其他榜单）。
    func topLists() async throws -> [SodaTopInfo] {
        let results = await withTaskGroup(of: (Int, SodaTopInfo?).self) { group in
            for (index, chart) in Self.chartIDs.enumerated() {
                group.addTask {
                    let info = try? await self.chartInfo(id: chart.id, name: chart.name)
                    return (index, info)
                }
            }
            var collected: [(Int, SodaTopInfo)] = []
            for await (index, info) in group {
                if let info { collected.append((index, info)) }
            }
            return collected.sorted { $0.0 < $1.0 }.map(\.1)
        }
        guard !results.isEmpty else { throw SodaMusicError.network }
        return results
    }

    private func chartInfo(id: String, name: String) async throws -> SodaTopInfo {
        let json = try await getJSON(chartURL(id: id))
        guard let chart = json["chart"] as? [String: Any] else {
            throw SodaMusicError.decoding("汽水音乐排行榜数据格式异常")
        }
        let title = Self.string(chart["title"])
        let ranks = chart["track_ranks"] as? [[String: Any]] ?? []
        let firstTrack = ranks.first?["track"] as? [String: Any]
        return SodaTopInfo(
            id: id,
            name: title.isEmpty ? name : title,
            updateFrequency: "每周四更新",
            coverURL: firstTrack.flatMap(Self.coverURL)
        )
    }

    /// 榜单歌曲（榜单接口直接返回完整曲目信息，无需逐首再查详情）。
    func rankSongs(chartID: String, limit: Int = 50) async throws -> [Song] {
        let json = try await getJSON(chartURL(id: chartID))
        guard let chart = json["chart"] as? [String: Any],
              let ranks = chart["track_ranks"] as? [[String: Any]] else {
            throw SodaMusicError.decoding("汽水音乐排行榜数据格式异常")
        }
        let songs = ranks.compactMap { ($0["track"] as? [String: Any]).flatMap(Self.song) }
        return Array(songs.prefix(max(limit, 1)))
    }

    /// 热歌榜歌曲（主页每日推荐用）。
    func hotSongs(limit: Int = 30) async throws -> [Song] {
        try await rankSongs(chartID: Self.hotChartID, limit: limit)
    }

    // MARK: - 播放地址

    /// 官方播放地址：SEO 详情里的 GetPlayInfo 签名链接（有效期约 24 小时，现取现用，不缓存）。
    /// 三档 m4a/AAC：medium 约 64k、higher 约 129k、highest 约 257k；无损档需会员，游客拿不到。
    /// VIP 曲只返回 60 秒试听：选中档位的时长明显短于原曲时视为失败，返回 nil（不把试听当整曲播）。
    func songURL(song: Song, quality: BeansAudioQuality? = nil) async throws -> String? {
        guard let trackID = song.sodaTrackID, !trackID.isEmpty else { return nil }
        let detail = try await seoDetail(trackID: trackID)
        guard !detail.playInfoURL.isEmpty, let playURL = URL(string: detail.playInfoURL) else { return nil }
        let playInfo = try await getJSON(playURL)
        guard let result = playInfo["Result"] as? [String: Any],
              let data = result["Data"] as? [String: Any],
              let list = data["PlayInfoList"] as? [[String: Any]], !list.isEmpty else { return nil }
        let requested = quality ?? BeansAudioQuality.current
        let preferred: [String] = {
            switch requested {
            case .standard: return ["medium", "higher", "highest"]
            case .higher: return ["higher", "highest", "medium"]
            case .exhigh, .lossless, .hires: return ["highest", "higher", "medium"]
            }
        }()
        for tier in preferred {
            guard let item = list.first(where: { Self.string($0["Quality"]).lowercased() == tier }),
                  !Self.string(item["MainPlayUrl"]).isEmpty,
                  Self.string(item["EncryptionMethod"]).isEmpty else { continue }
            let url = Self.string(item["MainPlayUrl"])
            let duration = Self.double(item["Duration"])
            if duration > 0, song.duration > 0, duration < song.duration * 0.9 {
                // 试听片段：不把 60 秒试听当整曲播，继续试下一档（各档一般同为试听）。
                BeansLogger.shared.log("汽水音乐试听片段已跳过：\(song.name) 档位=\(tier) 时长=\(duration)", level: .debug)
                continue
            }
            return url
        }
        return nil
    }

    // MARK: - 歌词

    /// 歌词：SEO 详情里的 KRC 逐字歌词，转 LRC 后返回（LyricParser 按 LRC 解析）。
    func lyric(trackID: String) async -> String {
        guard let detail = try? await seoDetail(trackID: trackID), !detail.lyricKRC.isEmpty else { return "" }
        return Self.lrc(fromKRC: detail.lyricKRC)
    }

    // MARK: - 搜索（暂不可用，见 SodaMusicError.searchUnavailable）

    func searchSongs(keyword: String, limit: Int = 30) async throws -> [Song] {
        throw SodaMusicError.searchUnavailable
    }

    func searchArtists(keyword: String, limit: Int = 40) async throws -> [Artist] {
        throw SodaMusicError.searchUnavailable
    }

    func searchAlbums(keyword: String, limit: Int = 40) async throws -> [Album] {
        throw SodaMusicError.searchUnavailable
    }

    // MARK: - 详情与解析

    private struct SEODetail {
        let song: Song
        /// GetPlayInfo 签名链接（字符串形式，直接取回的 URL 本身就是签名后的地址）。
        let playInfoURL: String
        /// KRC 逐字歌词原文。
        let lyricKRC: String
    }

    private func seoDetail(trackID: String) async throws -> SEODetail {
        guard let url = URL(string: "https://beta-luna.douyin.com/luna/h5/seo_track?track_id=\(trackID)&device_platform=web") else {
            throw SodaMusicError.network
        }
        let json = try await getJSON(url)
        guard let seoTrack = json["seo_track"] as? [String: Any],
              let track = seoTrack["track"] as? [String: Any],
              let song = Self.song(from: track) else {
            throw SodaMusicError.decoding("汽水音乐歌曲详情数据格式异常")
        }
        let playInfoURL = ((json["track_player"] as? [String: Any])?["url_player_info"] as? String) ?? ""
        let lyricKRC = ((json["lyric"] as? [String: Any])?["content"] as? String) ?? ""
        return SEODetail(song: song, playInfoURL: playInfoURL, lyricKRC: lyricKRC)
    }

    private func chartURL(id: String) -> URL {
        // 榜单 ID 为纯数字，拼接后一定是合法 URL。
        URL(string: "https://api5-lf.qishui.com/luna/charts/\(id)?charge=0")!
    }

    private func getJSON(_ url: URL) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.setValue(Self.browserUA, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SodaMusicError.network
        }
        return obj
    }

    /// 榜单 / 详情里的 track 对象转 Song。
    /// id 可能是字符串或数字（19 位数字字符串，Int64 范围内）；duration 单位毫秒。
    private static func song(from track: [String: Any]) -> Song? {
        let trackID = string(track["id"])
        guard !trackID.isEmpty, let id = Int(trackID) else { return nil }
        let name = string(track["name"])
        guard !name.isEmpty else { return nil }
        let durationMS = double(track["duration"])
        let album = track["album"] as? [String: Any]
        let artists = (track["artists"] as? [[String: Any]] ?? [])
            .map { string($0["name"]) }
            .filter { !$0.isEmpty }
            .joined(separator: " / ")
        let vip = (track["label_info"] as? [String: Any]).map { bool($0["only_vip_playable"]) } ?? false
        return Song(
            id: id,
            name: name,
            artists: artists,
            album: string(album?["name"]),
            coverURL: coverURL(from: track),
            duration: max(0, durationMS / 1000),
            source: .soda,
            fee: vip ? 1 : 0
        )
    }

    /// 专辑封面：url_cover.urls[0] + uri + 通用缩放模板（tplv 模板直拼会被图片服务拒绝，见 2026-12-10 实测）。
    private static func coverURL(from track: [String: Any]) -> URL? {
        guard let album = track["album"] as? [String: Any],
              let cover = album["url_cover"] as? [String: Any],
              !string(cover["uri"]).isEmpty,
              let bases = cover["urls"] as? [Any],
              let base = bases.compactMap({ $0 as? String }).first(where: { !$0.isEmpty }) else { return nil }
        let uri = string(cover["uri"])
        return URL(string: base + uri + "~c5_400x400.jpeg")
    }

    /// KRC 逐字歌词转 LRC：`[开始毫秒,持续毫秒]<偏移,持续,0>字…` → `[mm:ss.cc]整行文本`。
    static func lrc(fromKRC krc: String) -> String {
        var lines: [String] = []
        for rawLine in krc.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("["), let close = line.firstIndex(of: "]") else { continue }
            let head = line[line.index(after: line.startIndex)..<close]
            let startMS = Int(head.split(separator: ",").first ?? "") ?? 0
            var text = String(line[line.index(after: close)...])
            // 去掉逐字时间标签 <偏移,持续,0>，只留文字。
            while let open = text.firstIndex(of: "<"),
                  let end = text[open...].firstIndex(of: ">") {
                text.removeSubrange(open...end)
            }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let totalSeconds = Double(startMS) / 1000
            let minutes = Int(totalSeconds / 60)
            let seconds = totalSeconds.truncatingRemainder(dividingBy: 60)
            lines.append(String(format: "[%02d:%05.2f]%@", minutes, seconds, text))
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - 小工具

    private static func string(_ value: Any?) -> String {
        if let s = value as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let n = value as? NSNumber { return n.stringValue }
        return ""
    }

    private static func double(_ value: Any?) -> Double {
        if let d = value as? Double { return d }
        if let n = value as? NSNumber { return n.doubleValue }
        if let s = value as? String { return Double(s) ?? 0 }
        return 0
    }

    private static func bool(_ value: Any?) -> Bool {
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber { return n.boolValue }
        if let s = value as? String { return s == "true" || s == "1" }
        return false
    }
}
