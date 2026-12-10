import UIKit

/// 缓存分类：只列 App 里真实存在的缓存。
/// 2.0.3 里有的「歌词」「锁屏沉浸素材」「网络响应」「视频与弹幕资源」在本 App 没有独立的
/// 持久化存储——歌词每次现取不缓存；网络响应与封面图片共用同一个 URLCache；没有锁屏沉浸
/// 素材与视频/弹幕缓存——所以不单独列出，避免显示假数字。
enum CacheCleanupCategory: String, CaseIterable {
    case images
    case homeData
    case logs

    var displayName: String {
        switch self {
        case .images: return "封面与图片"
        case .homeData: return "首页与详情数据"
        case .logs: return "诊断日志"
        }
    }
}

/// 单个缓存分类的大小快照。memoryBytes 为 nil 时不显示“内存”一行。
struct CacheCategoryInfo: Identifiable {
    let category: CacheCleanupCategory
    let diskBytes: Int
    let memoryBytes: Int?

    var id: CacheCleanupCategory { category }
}

/// 全部缓存分类的大小快照。
struct CacheSnapshot {
    let categories: [CacheCategoryInfo]

    var totalDiskBytes: Int { categories.reduce(0) { $0 + $1.diskBytes } }
}

/// 设置页「缓存清理」：读取真实缓存大小、按分类清理、清理全部。
/// 只删缓存，绝不碰下载的歌曲、本地歌单、登录信息与用户设置。
enum AppCacheCleanup {

    /// 当前各分类大小（实时读取，不是写死数字）。
    static func snapshot() -> CacheSnapshot {
        CacheSnapshot(categories: [
            CacheCategoryInfo(
                category: .images,
                diskBytes: URLCache.shared.currentDiskUsage,
                memoryBytes: URLCache.shared.currentMemoryUsage
            ),
            CacheCategoryInfo(
                category: .homeData,
                diskBytes: DetailSongsCache.shared.diskBytes + SyncedPlaylistCache.shared.diskBytes,
                memoryBytes: nil
            ),
            CacheCategoryInfo(
                category: .logs,
                diskBytes: directorySize(at: logsDirectoryURL),
                memoryBytes: nil
            ),
        ])
    }

    /// 只清理指定分类。
    static func clear(_ category: CacheCleanupCategory) {
        switch category {
        case .images:
            // 封面/头像等图片与可缓存的网络响应都走系统共享 URLCache；内存里已解码的
            // 本地图片一并清掉。
            URLCache.shared.removeAllCachedResponses()
            BeansImageFileCache.removeAll()
        case .homeData:
            DiscoverCache.shared.clear()
            DetailSongsCache.shared.clear()
            SyncedPlaylistCache.shared.clearAll()
        case .logs:
            BeansLogger.shared.clear()
        }
    }

    /// 清理全部缓存。
    static func clearAll() {
        for category in CacheCleanupCategory.allCases {
            clear(category)
        }
    }

    /// 与 2.0.3 一致的显示格式：103.9 MB / 1.1 MB / 321 KB / 4 KB / 0 KB。
    static func formatted(_ bytes: Int) -> String {
        if bytes <= 0 { return "0 KB" }
        if bytes < 1024 { return "\(bytes) 字节" }
        if bytes < 1024 * 1024 {
            return "\(trimmed(Double(bytes) / 1024.0)) KB"
        }
        return "\(trimmed(Double(bytes) / (1024.0 * 1024.0))) MB"
    }

    private static func trimmed(_ value: Double) -> String {
        if value.truncatingRemainder(dividingBy: 1) == 0 {
            return String(Int(value))
        }
        return String(format: "%.1f", value)
    }

    /// 日志文件目录（Documents/BeansLogs，与 BeansLogger 同一位置，含崩溃日志）。
    static var logsDirectoryURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BeansLogs", isDirectory: true)
    }

    private static func directorySize(at url: URL) -> Int {
        var total = 0
        let keys: [URLResourceKey] = [.fileSizeKey, .isDirectoryKey]
        guard let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
        ) else { return 0 }
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true { continue }
            total += values?.fileSize ?? 0
        }
        return total
    }
}

/// 设置页「运行环境」：全部读当前真机的实时值，绝不写死。
enum RuntimeEnvironmentInfo {

    /// 例如：iPhone · iPhone15,3
    static var device: String {
        "\(UIDevice.current.model) · \(machineIdentifier)"
    }

    /// 例如：iOS 27.0.1
    static var system: String {
        "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)"
    }

    /// 例如：LeHe Music 1.8.1 (Build 40)，从 Info.plist 实时读取。
    static var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "LeHe Music \(version) (Build \(build))"
    }

    /// 例如：430 × 932 @3x（点数 × 屏幕倍率）。
    static var screenSize: String {
        let bounds = UIScreen.main.bounds
        let scale = UIScreen.main.scale
        return "\(Int(bounds.width)) × \(Int(bounds.height)) @\(Int(scale))x"
    }

    /// 厂商标识（仅展示，不采集、不上传）。
    static var deviceIdentifier: String {
        UIDevice.current.identifierForVendor?.uuidString ?? "未知"
    }

    /// 硬件型号标识，例如 iPhone15,3。
    static var machineIdentifier: String {
        var systemInfo = utsname()
        uname(&systemInfo)
        return withUnsafePointer(to: &systemInfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
    }
}
