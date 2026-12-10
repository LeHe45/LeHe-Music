import Foundation

/// 会员状态：member 已确认是会员 / nonMember 已确认不是会员 / unknown 未知（未探测或探测失败）。
enum MembershipStatus: String, Codable {
    case member
    case nonMember
    case unknown
}

/// 快速会员探测：3 秒硬上限、结果缓存、平台间可来回切换。
///
/// 设计要点（对应“检测不超过 3 秒、切换第三方无缝”）：
/// - 绝不阻塞播放：`status(for:)` 只读缓存与本地登录状态，探测在后台跑；
///   首次探测 ≤ 3 秒出结果，之后复用缓存直到过期（10 分钟）或登录状态变化。
/// - 只用 App 已有的官方账号接口，不新增官方接口：
///   网易云 `NetEaseAPI.account()`、QQ `QQMusicAuth.fetchVIPStatus()`、
///   酷狗 `KugouMusicAPI.refreshMembershipStatusIfNeeded`。
/// - 本地可判定的一律不走网络：已有会员标识 → member；未登录 → nonMember；
///   只有“已登录但会员标识未知”才需要探测。
/// - 探测只在“确认无会员”时才写 nonMember；超时/失败一律 unknown，
///   绝不把一次网络抖动误判成“不是会员”而跳过官方地址。
final class MembershipProbe {
    static let shared = MembershipProbe()

    /// 单次探测硬上限（秒）：超过即按 unknown 处理，绝不拖住播放。
    static let probeTimeoutSeconds: UInt64 = 3
    /// 探测结果缓存有效期（秒）。
    private let cacheTTL: TimeInterval = 600

    private struct Entry: Codable {
        let status: MembershipStatus
        let probedAt: Date
    }

    private static let allSources: [SongSource] = [.netease, .qq, .kugou, .soda]

    private let defaults = UserDefaults.standard
    private let lock = NSLock()
    private var memoryCache: [SongSource: Entry] = [:]
    private var inFlight: [SongSource: Task<MembershipStatus, Never>] = [:]

    private init() {
        for source in Self.allSources {
            if let data = defaults.data(forKey: Self.cacheKey(for: source)),
               let entry = try? JSONDecoder().decode(Entry.self, from: data),
               Date().timeIntervalSince(entry.probedAt) < cacheTTL {
                memoryCache[source] = entry
            }
        }
    }

    private static func cacheKey(for source: SongSource) -> String {
        "beans.membership.\(source.rawValue)"
    }

    // MARK: - 对外读取（绝不阻塞）

    /// 最佳已知状态：本地可判定的立即返回，否则读缓存；
    /// 缓存缺失/过期且需要探测时，在后台触发一次探测，本次返回 unknown。
    /// 本函数本身不等待网络，调用方播放流程不会被拖慢。
    func status(for source: SongSource) async -> MembershipStatus {
        if let local = localStatus(for: source) { return local }
        if let cached = freshCachedStatus(for: source) { return cached }
        refreshInBackground(for: source)
        return .unknown
    }

    /// 同步读取（供 setupPlayer 等同步路径用）：只读本地状态与缓存，不触发探测。
    func cachedStatus(for source: SongSource) -> MembershipStatus {
        if let local = localStatus(for: source) { return local }
        if let cached = freshCachedStatus(for: source) { return cached }
        return .unknown
    }

    /// 后台并行刷新全部平台的会员状态（各 ≤3 秒，总耗时取最慢的一个，不串行累加）。
    /// 用于 VIP 歌曲播放时预热，之后来回切换平台直接读缓存。
    func refreshAllInBackground() {
        for source in Self.allSources {
            refreshInBackground(for: source)
        }
    }

    // MARK: - 后台探测

    private func refreshInBackground(for source: SongSource) {
        lock.lock()
        if inFlight[source] != nil {
            lock.unlock()
            return
        }
        // 已登录但标识未知的才值得探测；未登录/已有标识由 localStatus 直接判定。
        guard localStatus(for: source) == nil else {
            lock.unlock()
            return
        }
        let task = Task { [weak self] () -> MembershipStatus in
            guard let self else { return .unknown }
            let status = await self.probeWithDeadline(source: source)
            self.store(status, for: source)
            self.lock.lock()
            self.inFlight[source] = nil
            self.lock.unlock()
            return status
        }
        inFlight[source] = task
        lock.unlock()
    }

    /// 探测与 3 秒计时赛跑：先到的赢，超时按 unknown 处理。
    private func probeWithDeadline(source: SongSource) async -> MembershipStatus {
        await withTaskGroup(of: MembershipStatus.self) { group in
            group.addTask { await self.probeOnce(source: source) }
            group.addTask {
                try? await Task.sleep(nanoseconds: Self.probeTimeoutSeconds * 1_000_000_000)
                return .unknown
            }
            guard let first = await group.next() else { return .unknown }
            group.cancelAll()
            return first
        }
    }

    /// 单次探测：只用已有官方账号接口；任何异常都返回 unknown，不抛错。
    private func probeOnce(source: SongSource) async -> MembershipStatus {
        switch source {
        case .netease:
            do {
                let user = try await NetEaseAPI.shared.account()
                let status: MembershipStatus = user.vipType > 0 ? .member : .nonMember
                syncNetEaseUserVIPType(user.vipType)
                return status
            } catch {
                BeansLogger.shared.log("网易云会员探测失败：\(error.localizedDescription)", level: .debug)
                return .unknown
            }
        case .qq:
            await QQMusicAuth.shared.fetchVIPStatus()
            return QQMusicAuth.shared.vipBadge != nil ? .member : .nonMember
        case .kugou:
            await KugouMusicAPI.shared.refreshMembershipStatus(force: true)
            return KugouMusicAuth.shared.hasMembership ? .member : .nonMember
        case .soda:
            // 汽水暂无登录、无会员探测接口：未知，不误标。
            return .unknown
        }
    }

    /// 把探测到的网易云 vipType 写回本地账号缓存，让 hasMembership / 会员角标保持一致。
    /// 只在数值变化时写，避免无谓的重复持久化。
    private func syncNetEaseUserVIPType(_ vipType: Int) {
        guard let data = defaults.data(forKey: "beans.user"),
              let stored = try? JSONDecoder().decode(NetEaseUser.self, from: data),
              stored.vipType != vipType,
              let updated = NetEaseUser(json: [
                "userId": stored.uid,
                "nickname": stored.nickname,
                "avatarUrl": stored.avatarURL?.absoluteString ?? "",
                "vipType": vipType
              ]),
              let encoded = try? JSONEncoder().encode(updated) else { return }
        defaults.set(encoded, forKey: "beans.user")
        NotificationCenter.default.post(name: .beansNeteaseLoginDidUpdate, object: nil)
    }

    // MARK: - 本地判定与缓存

    /// 本地可判定时返回结果，无法判定时返回 nil（需要探测）。
    /// - 已有会员标识 → member；未登录 → nonMember；已登录但标识未知 → nil。
    private func localStatus(for source: SongSource) -> MembershipStatus? {
        switch source {
        case .qq:
            if QQMusicAuth.shared.vipBadge != nil { return .member }
            if !QQMusicAuth.shared.isLoggedIn { return .nonMember }
            return nil
        case .kugou:
            if KugouMusicAuth.shared.hasMembership { return .member }
            if !KugouMusicAuth.shared.isLoggedIn { return .nonMember }
            return nil
        case .soda:
            // 汽水暂无登录：游客身份一律按非会员处理，绝不误标为会员。
            return .nonMember
        case .netease:
            guard let data = defaults.data(forKey: "beans.user"),
                  let user = try? JSONDecoder().decode(NetEaseUser.self, from: data) else {
                return .nonMember
            }
            if user.vipBadge != nil { return .member }
            return nil
        }
    }

    private func freshCachedStatus(for source: SongSource) -> MembershipStatus? {
        lock.lock()
        defer { lock.unlock() }
        if let entry = memoryCache[source],
           Date().timeIntervalSince(entry.probedAt) < cacheTTL {
            return entry.status
        }
        return nil
    }

    private func store(_ status: MembershipStatus, for source: SongSource) {
        // 只缓存探测确认的结果；unknown 不缓存，避免一次超时长期污染。
        guard status != .unknown else { return }
        let entry = Entry(status: status, probedAt: Date())
        lock.lock()
        memoryCache[source] = entry
        lock.unlock()
        if let data = try? JSONEncoder().encode(entry) {
            defaults.set(data, forKey: Self.cacheKey(for: source))
        }
    }
}
