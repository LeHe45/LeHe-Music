import SwiftUI

struct SongCell: View {
    @EnvironmentObject private var theme: ThemeStore
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var auth: AuthStore
    @AppStorage("beans.uiStyle") private var uiStyleRaw = BeansUIStyle.liquid.rawValue
    @AppStorage("beans.showSongVIPBadge") private var showSongVIPBadge = true
    @AppStorage(ThirdPartyAudioQuality.downloadStorageKey) private var downloadQualityRaw = ThirdPartyAudioQuality.kb320.rawValue
    private let downloadFeatureUnlocked = true

    let song: Song
    var showCover = true
    /// 玻璃行模式：为行添加清透液态玻璃底（二级列表页统一风格用）
    var glassRow = false
    /// 需要整体玻璃容器时，单行保持纯净背景
    var suppressNativeCleanRowGlass = false
    var playbackContext: [Song] = []
    var playbackIndex: Int?
    /// 搜索结果里显示“来源：网易云”等平台行（聚合搜索必须标来源）；其他页面默认不显示
    var showSource = false
    var onTap: (() -> Void)?
    /// 多选模式下点行是勾选，不应再从歌手名进歌手主页
    var artistTapEnabled = true

    @State private var showAddToPlaylist = false
    @State private var shareFile: ShareFileItem?
    @State private var appeared = false
    @State private var showArtistHome = false
    @State private var pickedArtistName = ""
    @State private var showArtistPicker = false

    private var isCurrent: Bool {
        player.currentSong?.identityKey == song.identityKey
    }

    private var isNativeClean: Bool {
        BeansUIStyle(rawValue: uiStyleRaw) == .nativeClean
    }

    /// 全部歌手名（多歌手歌曲点击时弹出选择，避免只打开第一位）——与播放器同款逻辑
    private var artistNames: [String] {
        song.artists
            .replacingOccurrences(of: " / ", with: "/")
            .split(separator: "/")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).description }
            .filter { !$0.isEmpty }
    }

    private var primaryArtistName: String {
        artistNames.first ?? ""
    }

    /// 点歌手名进歌手主页；无歌手信息时不拦截点击（让行点击照常播放）。
    private func openArtistHome() {
        guard artistTapEnabled, !primaryArtistName.isEmpty else { return }
        BeansHaptics.tap()
        if artistNames.count > 1 {
            showArtistPicker = true
        } else {
            pickedArtistName = primaryArtistName
            showArtistHome = true
        }
    }

    /// 歌手名副标题：有歌手时可点进歌手主页；无歌手（显示专辑名）时不挂手势，
    /// 避免子手势吞掉点击导致整行点播失效。
    /// 注意：可点分支里的歌手名 Text 必须按文字本身收窄（HStack + Spacer 撑满剩余宽度），
    /// 不能带 maxWidth: .infinity——否则整条副标题带（整行宽度 × 一行高）都会进歌手主页，
    /// 点行下半部分就总进歌手页而不是点播；子手势会优先于行的点播手势。
    @ViewBuilder
    private var artistSubtitle: some View {
        if song.artists.isEmpty || !artistTapEnabled {
            subtitleText
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(spacing: 0) {
                subtitleText
                    .contentShape(Rectangle())
                    .onTapGesture { openArtistHome() }
                Spacer(minLength: 0)
            }
        }
    }

    private var subtitleText: some View {
        Text(song.artists.isEmpty ? song.album : song.artists)
            .font(BeansFont.appFont(12))
            .foregroundStyle(Color.beansComment)
            .lineLimit(1)
            .truncationMode(.tail)
    }

    private var rowContent: some View {
        HStack(spacing: 12) {
            if showCover {
                CoverImage(url: song.coverURL, size: 40, cornerRadius: 9)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(song.name)
                        .font(BeansFont.appFont(14, isCurrent ? .semibold : .regular))
                        .foregroundStyle(isCurrent ? Color.beansAmber : Color.beansLabel)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    if showSongVIPBadge, song.isVIP {
                        Text("VIP")
                            .font(BeansFont.appFont(9, .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color(red: 0.380, green: 0.471, blue: 0.624)))
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                artistSubtitle
                if showSource {
                    Text("来源：\(song.source.displayName)")
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
            if isCurrent && player.isPlaying {
                NowPlayingIndicator()
            } else {
                Text(song.formattedDuration)
                    .font(BeansFont.appFont(12, .regular, .monospaced))
                    .foregroundStyle(Color.beansComment)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .scaleEffect(isCurrent ? 1.012 : 1)
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: isCurrent)
        .onTapGesture {
            onTap?()
        }
        .contextMenu {
            Button {
                player.playNext(song)
            } label: {
                Label("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward")
            }
            Button {
                showAddToPlaylist = true
            } label: {
                Label("添加到歌单", systemImage: "text.badge.plus")
            }
            if downloadFeatureUnlocked {
                Button {
                    Task { await downloadSong() }
                } label: {
                    Label("下载歌曲", systemImage: "arrow.down.circle")
                }
            }
            if !isCurrent {
                Button {
                    if let playbackIndex, !playbackContext.isEmpty {
                        player.play(songs: playbackContext, startAt: playbackIndex)
                    } else if let index = player.queue.firstIndex(where: { $0.identityKey == song.identityKey }) {
                        player.playQueueIndex(index)
                    } else {
                        player.play(songs: [song], startAt: 0)
                    }
                } label: {
                    Label("立即播放", systemImage: "play.fill")
                }
            }
        }
        .sheet(isPresented: $showAddToPlaylist) {
            AddToLocalPlaylistSheet(song: song)
                .environmentObject(theme)
        }
        .sheet(item: $shareFile) { item in
            ShareSheet(items: [item.url])
        }
        .sheet(isPresented: $showArtistHome) {
            if !pickedArtistName.isEmpty {
                ArtistHomeSheet(artistName: pickedArtistName, artistSource: song.source)
                    .environmentObject(player)
                    .environmentObject(theme)
            }
        }
        .confirmationDialog("选择歌手", isPresented: $showArtistPicker, titleVisibility: .visible) {
            ForEach(Array(artistNames.enumerated()), id: \.offset) { _, name in
                Button(name) {
                    pickedArtistName = name
                    BeansHaptics.tap()
                    // 等选择弹窗收起再打开歌手主页，否则呈现会被系统吞掉
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        showArtistHome = true
                    }
                }
            }
            Button("取消", role: .cancel) {}
        }
    }

    @MainActor
    private func downloadSong() async {
        let quality: DownloadQuality
        if UserDefaults.standard.object(forKey: ThirdPartyAudioQuality.downloadStorageKey) == nil {
            quality = ThirdPartyAudioQuality.current
        } else {
            quality = DownloadQuality(sourceValue: downloadQualityRaw) ?? ThirdPartyAudioQuality.current
        }
        BeansHaptics.medium()
        ToastCenter.shared.show("开始下载：\(song.name)（\(quality.displayName)）")
        let result = await DownloadManager.shared.download(song: song, quality: quality)
        switch result {
        case .success(let downloaded):
            if downloaded.downgraded {
                ToastCenter.shared.show("目标音质不可用，已降级为 \(downloaded.actualQuality.displayName)", duration: 3)
            }
            shareFile = ShareFileItem(url: downloaded.url)
        case .failure(let error):
            ToastCenter.shared.show("下载失败：\(error.localizedDescription)", duration: 3)
        }
    }

    var body: some View {
        let _ = theme.accent
        Group {
        if glassRow || (isNativeClean && !suppressNativeCleanRowGlass) {
                rowContent
                    .padding(.horizontal, 8)
                    .background {
                                            BeansGlass(shape: RoundedRectangle(cornerRadius: 14, style: .continuous), flat: true)
                    }
            } else {
                rowContent
            }
        }
        .opacity(appeared ? 1 : 0)
        .offset(y: appeared ? 0 : 8)
        .animation(.easeOut(duration: 0.28), value: appeared)
        .onAppear { appeared = true }
    }
}

extension View {
    /// 紧凑歌单行距：去掉 List 默认的大行距，行与行之间只留 2pt 上下（共 4pt）
    func tightSongRowInsets() -> some View {
        listRowInsets(EdgeInsets(top: 1.5, leading: 12, bottom: 1.5, trailing: 12))
    }
}
