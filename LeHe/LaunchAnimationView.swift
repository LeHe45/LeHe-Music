import SwiftUI
import AVFoundation

// MARK: - 启动动画（冷启动时全屏播放 LeHe 介绍视频）

/// 冷启动时全屏播放 `LaunchAnimation.mp4`（4 秒），播完或点按后淡出进入主界面。
/// 视频缺失（例如 CI 还原失败）时不显示，直接进入主界面，不崩溃。
struct LaunchAnimationView: View {
    let onFinish: () -> Void
    @State private var didFinish = false

    /// 视频是否已打进包里；缺失时调用方直接不展示本视图。
    static var videoAvailable: Bool {
        Bundle.main.url(forResource: "LaunchAnimation", withExtension: "mp4") != nil
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            LaunchAnimationPlayerView(onFinished: finish)
                .ignoresSafeArea()
        }
        .contentShape(Rectangle())
        .onTapGesture { finish() }
    }

    private func finish() {
        guard !didFinish else { return }
        didFinish = true
        onFinish()
    }
}

/// 承载 AVPlayerLayer 的 UIKit 视图：拥有播放器生命周期、播完通知与超时兜底。
private struct LaunchAnimationPlayerView: UIViewRepresentable {
    let onFinished: () -> Void

    func makeUIView(context: Context) -> LaunchAnimationPlayerUIView {
        LaunchAnimationPlayerUIView(onFinished: onFinished)
    }

    func updateUIView(_ uiView: LaunchAnimationPlayerUIView, context: Context) {}
}

private final class LaunchAnimationPlayerUIView: UIView {
    private var player: AVPlayer?
    private var playerLayer: AVPlayerLayer?
    private var endObserver: NSObjectProtocol?
    private var timeoutWorkItem: DispatchWorkItem?
    private let onFinished: () -> Void
    private var didFinish = false

    init(onFinished: @escaping () -> Void) {
        self.onFinished = onFinished
        super.init(frame: .zero)
        backgroundColor = .black
        start()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func start() {
        guard let url = Bundle.main.url(forResource: "LaunchAnimation", withExtension: "mp4") else {
            finish()
            return
        }
        let item = AVPlayerItem(url: url)
        let newPlayer = AVPlayer(playerItem: item)
        // 视频本身无音轨；仍强制静音，避免将来带音频的版本出声。
        newPlayer.isMuted = true
        let layer = AVPlayerLayer(player: newPlayer)
        layer.videoGravity = .resizeAspectFill
        layer.frame = bounds
        self.layer.addSublayer(layer)
        playerLayer = layer
        player = newPlayer
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            self?.finish()
        }
        newPlayer.play()
        // 兜底：播完通知万一没触发，6.5 秒后也一定退出，不卡启动。
        let workItem = DispatchWorkItem { [weak self] in self?.finish() }
        timeoutWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 6.5, execute: workItem)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        playerLayer?.frame = bounds
    }

    private func finish() {
        guard !didFinish else { return }
        didFinish = true
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        player?.pause()
        onFinished()
    }

    deinit {
        timeoutWorkItem?.cancel()
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        player?.pause()
    }
}
