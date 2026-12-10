import Foundation
import Network

/// 当前网络类型监听（Wi-Fi / 蜂窝），供“按网络区分音质”使用。
/// 只读最近一次系统回调缓存的网络类型；未知时按 Wi-Fi 处理，避免误降音质。
final class ConnectionMonitor {
    static let shared = ConnectionMonitor()

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "Beans.ConnectionMonitor")
    private let lock = NSLock()
    private var cachedIsCellular = false
    private var started = false

    private init() {}

    /// 当前是否在蜂窝网络下。
    var isCellular: Bool {
        startIfNeeded()
        lock.lock()
        defer { lock.unlock() }
        return cachedIsCellular
    }

    private func startIfNeeded() {
        lock.lock()
        let shouldStart = !started
        if shouldStart { started = true }
        lock.unlock()
        guard shouldStart else { return }
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            self.lock.lock()
            self.cachedIsCellular = path.usesInterfaceType(.cellular)
            self.lock.unlock()
        }
        monitor.start(queue: queue)
    }
}

/// 按网络区分音质的设置。
/// 键名与新版一致：全局开关 `beans.audioQuality.connectionAware`，
/// Wi-Fi / 蜂窝各一套官方音质与第三方音质。
enum ConnectionQuality {
    static let connectionAwareKey = "beans.audioQuality.connectionAware"
    static let wifiAudioKey = "beans.audioQuality.wifi"
    static let cellularAudioKey = "beans.audioQuality.cellular"
    static let wifiThirdPartyKey = "beans.thirdPartyAudioQuality.wifi"
    static let cellularThirdPartyKey = "beans.thirdPartyAudioQuality.cellular"

    /// 是否按网络区分音质（默认关，保持原有单档位行为）。
    static var connectionAware: Bool {
        UserDefaults.standard.bool(forKey: connectionAwareKey)
    }

    /// 当前网络对应的官方播放音质；未单独设置时回落到全局档位。
    static func audioQuality(forCellular isCellular: Bool) -> BeansAudioQuality {
        let key = isCellular ? cellularAudioKey : wifiAudioKey
        if let raw = UserDefaults.standard.string(forKey: key),
           let quality = BeansAudioQuality(rawValue: raw) {
            return quality
        }
        let globalRaw = UserDefaults.standard.string(forKey: "beans.audioQuality") ?? BeansAudioQuality.hires.rawValue
        return BeansAudioQuality(rawValue: globalRaw) ?? .hires
    }

    /// 当前网络对应的第三方音源音质；未单独设置时回落到全局档位。
    static func thirdPartyQuality(forCellular isCellular: Bool) -> ThirdPartyAudioQuality {
        let key = isCellular ? cellularThirdPartyKey : wifiThirdPartyKey
        if let raw = UserDefaults.standard.string(forKey: key),
           let quality = ThirdPartyAudioQuality(sourceValue: raw) {
            return quality
        }
        return UserDefaults.standard.string(forKey: ThirdPartyAudioQuality.storageKey)
            .flatMap { ThirdPartyAudioQuality(sourceValue: $0) } ?? .kb320
    }
}
