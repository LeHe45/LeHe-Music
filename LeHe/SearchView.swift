import SwiftUI

// MARK: - 流式标签布局（热搜标签云）

@available(iOS 16, *)
struct FlowLayout: Layout {
    var spacing: CGFloat = 10

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 0
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for sub in subviews {
            let size = sub.sizeThatFits(.unspecified)
            if x + size.width > width, x > 0 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for sub in subviews {
            let size = sub.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            sub.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

enum SearchProvider: String, CaseIterable, Identifiable, Hashable {
    case netease = "网易云音乐"
    case qq = "QQ音乐"
    case kugou = "酷狗音乐"

    var id: String { rawValue }

    /// 主题色渐变：网易云红 / QQ 绿
    var tint: LinearGradient {
        switch self {
        case .netease: return LinearGradient(
            colors: [Color(red: 0.93, green: 0.22, blue: 0.16), Color(red: 0.80, green: 0.15, blue: 0.12)],
            startPoint: .topLeading, endPoint: .bottomTrailing)
        case .qq: return LinearGradient(
            colors: [Color(red: 0.15, green: 0.78, blue: 0.55), Color(red: 0.05, green: 0.58, blue: 0.42)],
            startPoint: .topLeading, endPoint: .bottomTrailing)
        case .kugou: return LinearGradient(
            colors: [Color(red: 0.12, green: 0.58, blue: 0.95), Color(red: 0.02, green: 0.32, blue: 0.72)],
            startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    var icon: String {
        switch self {
        case .netease: return "cloud.fill"
        case .qq: return "play.rectangle.fill"
        case .kugou: return "music.note"
        }
    }

    var brandImageName: String? {
        switch self {
        case .netease: return "BrandNetease"
        case .qq: return "BrandQQ"
        case .kugou: return "BrandKugou"
        }
    }
}

enum SearchResultType: String, CaseIterable, Identifiable {
    case all = "综合"
    case song = "单曲"
    case artist = "歌手"
    case album = "专辑"
    case playlist = "歌单"

    var id: String { rawValue }
}

struct SearchView: View {
    @EnvironmentObject private var theme: ThemeStore
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var auth: AuthStore
    @AppStorage("beans.uiStyle") private var uiStyleRaw = BeansUIStyle.liquid.rawValue

    @State private var keyword = ""
    @AppStorage("beans.search.provider") private var providerRaw = SearchProvider.netease.rawValue
    @State private var provider: SearchProvider = .netease
    /// 聚合模式：同时搜全部已启用平台并合并结果；默认开
    @AppStorage("beans.search.aggregate") private var isAggregate = true
    @AppStorage(ThirdPartyAudioQuality.downloadStorageKey) private var downloadQualityRaw = ThirdPartyAudioQuality.kb320.rawValue
    @ObservedObject private var platformPrefs = PlatformPreferenceStore.shared
    private var searchProviders: [SearchProvider] { platformPrefs.enabledSearchProviders }
    /// 热搜当前按哪个平台加载（聚合模式用首个已启用平台）
    private var hotProvider: SearchProvider { isAggregate ? (searchProviders.first ?? .netease) : provider }
    /// 已加载热门搜索的 provider（避免切 tab 反复加载）
    @State private var hotLoadedProvider: SearchProvider?
    @State private var resultType: SearchResultType = .all
    @State private var songResults: [Song] = []
    @State private var artistResults: [Artist] = []
    @State private var albumResults: [Album] = []
    @State private var playlistResults: [Playlist] = []
    @State private var hotWords: [String] = []
    @State private var hotLoadFailed = false
    @State private var searching = false
    @State private var errorMessage: String?
    /// 最近一次成功发起搜索的关键词（切分类时已有结果就不重复请求）
    @State private var lastSearchedKeyword = ""
    /// 最近一次成功搜索覆盖的分类（.all 表示四类都查过，可直接切任意分类）
    @State private var lastSearchedType: SearchResultType?
    @State private var showAddToPlaylist: Song?
    @State private var selectedArtist: Artist?
    @State private var selectedAlbum: Album?
    @State private var selectedPlaylist: Playlist?
    @State private var batchDownloading = false
    @ObservedObject private var historyStore = SearchHistoryStore.shared
    @State private var debounceTask: Task<Void, Never>?
    @State private var searchTask: Task<Void, Never>?
    /// UIKit 输入框控制器（提交拼音、收起键盘等由它统一处理）
    @State private var searchController = SearchFieldController()

    private var isNativeClean: Bool {
        BeansUIStyle(rawValue: uiStyleRaw) == .nativeClean
    }

    var body: some View {
        let _ = theme.accent
        ZStack(alignment: .top) {
            // 页面背景：同步开启时显示壁纸/背景色，否则默认氛围渐变
            GlassBackdrop(customColor: theme.backgroundSyncAll ? theme.customBackground : nil)
            // 实例级 UITabBar 清透风格（固定全透明，无需调节）
            TabBarAppearanceConfigurator()
            VStack(spacing: 0) {
                headerTitle
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 10)

                searchField
                    .padding(.horizontal, 20)
                    .padding(.bottom, 10)

                platformSection
                    .padding(.bottom, 8)

                contentArea
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .task(id: hotProvider) {
            guard hotLoadedProvider != hotProvider else { return }
            hotLoadedProvider = hotProvider
            hotWords = []
            hotLoadFailed = false
            await loadHotWords()
        }
        .onChange(of: keyword) { newValue in
            debounceTask?.cancel()
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                songResults = []
                artistResults = []
                albumResults = []
                errorMessage = nil
                return
            }
            debounceTask = Task {
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard !Task.isCancelled else { return }
                await startSearch(trimmed)
            }
        }
        .onAppear {
            provider = platformPrefs.ensureVisible(SearchProvider(rawValue: providerRaw) ?? .netease)
        }
        .onReceive(platformPrefs.changes) { _ in
            let next = platformPrefs.ensureVisible(provider)
            if next != provider {
                provider = next
                scopeDidChange()
            }
        }
        .sheet(item: $showAddToPlaylist) { song in
            AddToLocalPlaylistSheet(song: song)
                .environmentObject(theme)
        }
        .sheet(item: $selectedArtist) { artist in
            ArtistHomeSheet(artist: artist)
                .environmentObject(player)
        }
        .sheet(item: $selectedAlbum) { album in
            AlbumDetailView(album: album)
                .environmentObject(player)
                .environmentObject(theme)
        }
        .sheet(item: $selectedPlaylist) { playlist in
            BeansNavigationStack {
                PlaylistView(playlist: playlist)
                    .environmentObject(player)
                    .environmentObject(auth)
                    .environmentObject(theme)
            }
        }
    }

    // MARK: - 顶部标题（有关键词时显示关键词，和参考设计一致）

    private var headerTitle: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(keyword.isEmpty ? "搜索" : keyword)
                .font(BeansFont.appFont(32, .bold))
                .foregroundStyle(Color.beansLabel)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
    }

    // MARK: - 内容区（热搜 / 分类+结果 固定占满剩余高度，切换不引起布局跳动）

    @ViewBuilder
    private var contentArea: some View {
        if keyword.isEmpty {
            hotSection
        } else {
            VStack(spacing: 0) {
                typeTabs
                resultsArea
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - 搜索框（液态玻璃胶囊）

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Color.beansComment)
            // UIKit 输入框：回车/点搜索时先 unmarkText 强制提交拼音，再读取最新文本，
            // 根治 SwiftUI TextField 在中文组字中 onSubmit 后输入消失、搜索无结果的问题
            SearchTextField(
                text: $keyword,
                controller: searchController,
                placeholder: beansLocalized("搜索歌曲、歌手、专辑", "Search songs, artists, or albums"),
                textColor: UIColor.beansLabel,
                onSubmit: { text in
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    debounceTask?.cancel()
                    historyStore.record(trimmed)
                    Task { await startSearch(trimmed) }
                }
            )
            .frame(height: 32)
            .frame(maxWidth: .infinity)
            ZStack {
                ProgressView()
                    .controlSize(.small)
                    .tint(Color.beansAmber)
                    .opacity(searching ? 1 : 0)
            }
            .frame(width: 20, height: 22)
            .animation(nil, value: searching)
            ZStack {
                Button {
                    keyword = ""
                    songResults = []
                    artistResults = []
                    albumResults = []
                    errorMessage = nil
                    debounceTask?.cancel()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(Color.beansComment.opacity(0.85))
                }
                .buttonStyle(.plain)
                .opacity(keyword.isEmpty ? 0 : 1)
                .disabled(keyword.isEmpty)
            }
            .frame(width: 20, height: 22)
            Button {
                // 先提交拼音再读取，避免组字中读到旧值或输入被清空
                let text = searchController.commit()
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                debounceTask?.cancel()
                historyStore.record(trimmed)
                Task { await startSearch(trimmed) }
            } label: {
                Text("搜索")
                    .font(BeansFont.appFont(13, .semibold))
                    .foregroundStyle(Color.beansAmber)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 6)
                    .background { BeansGlass(shape: Capsule()) }
            }
            .buttonStyle(GlassPressButtonStyle(scale: 0.9))
            .frame(width: 54, height: 30)
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 6)
        .background {
            BeansGlass(shape: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .beansCardShadow(radius: 4, y: 2)
        .frame(maxWidth: .infinity)
    }

    // MARK: - 平台选择（横向 chips：聚合 + 各平台，参考设计）

    /// 当前搜索范围的显示名（右上角红色文案）
    private var currentScopeName: String {
        isAggregate ? "聚合" : provider.rawValue
    }

    private var platformSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("搜索平台")
                    .font(BeansFont.appFont(13))
                    .foregroundStyle(Color.beansComment)
                Spacer()
                Text(currentScopeName)
                    .font(BeansFont.appFont(13, .semibold))
                    .foregroundStyle(Color(red: 0.93, green: 0.25, blue: 0.22))
            }
            .padding(.horizontal, 20)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    platformChip(title: "聚合", selected: isAggregate) {
                        guard !isAggregate else { return }
                        isAggregate = true
                        scopeDidChange()
                    }
                    ForEach(searchProviders) { p in
                        platformChip(title: p.rawValue, selected: !isAggregate && provider == p, brandImage: p.brandImageName, icon: p.icon) {
                            guard isAggregate || provider != p else { return }
                            isAggregate = false
                            provider = p
                            scopeDidChange()
                        }
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    private func platformChip(title: String, selected: Bool, brandImage: String? = nil, icon: String = "music.note", action: @escaping () -> Void) -> some View {
        Button {
            BeansHaptics.tap()
            action()
        } label: {
            HStack(spacing: 6) {
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .bold))
                }
                if let imageName = brandImage {
                    Image(imageName)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 15, height: 15)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 12, weight: .semibold))
                }
                Text(title)
                    .font(BeansFont.appFont(14, .semibold))
            }
            .foregroundStyle(selected ? Color.white : Color.beansLabel)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background {
                if selected {
                    Capsule().fill(
                        LinearGradient(
                            colors: [Color(red: 0.93, green: 0.22, blue: 0.16), Color(red: 0.80, green: 0.15, blue: 0.12)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        )
                    )
                } else {
                    BeansGlass(shape: Capsule())
                }
            }
        }
        .buttonStyle(.plain)
    }

    /// 平台 / 聚合切换：清空全部旧结果再重新搜索，旧平台的歌绝不能留在新平台名下
    private func scopeDidChange() {
        providerRaw = provider.rawValue
        errorMessage = nil
        songResults = []
        artistResults = []
        albumResults = []
        playlistResults = []
        lastSearchedKeyword = ""
        lastSearchedType = nil
        hotLoadedProvider = nil
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        debounceTask?.cancel()
        Task { await startSearch(trimmed) }
    }

    // MARK: - 分类选择（综合 / 单曲 / 歌手 / 专辑 / 歌单，参考设计：选中红字红框）

    private var typeTabs: some View {
        HStack(spacing: 8) {
            ForEach(SearchResultType.allCases) { type in
                Button {
                    BeansHaptics.tap()
                    guard resultType != type else { return }
                    switchToType(type)
                } label: {
                    Text(LocalizedStringKey(type.rawValue))
                        .font(BeansFont.appFont(14, resultType == type ? .semibold : .regular))
                        .foregroundStyle(resultType == type ? Color(red: 0.93, green: 0.25, blue: 0.22) : Color.beansComment)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background {
                            if resultType == type {
                                Capsule().strokeBorder(Color(red: 0.93, green: 0.25, blue: 0.22), lineWidth: 1)
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 4)
    }

    /// 切换分类：该分类已有本次关键词的结果时直接切，不重复请求；
    /// 否则清空错误、进入加载态并重新搜索
    private func switchToType(_ type: SearchResultType) {
        resultType = type
        errorMessage = nil
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if trimmed == lastSearchedKeyword, lastSearchedType == .all {
            return // 综合搜索已把四类都查过，直接切任意分类
        }
        if trimmed == lastSearchedKeyword, lastSearchedType == type {
            switch type {
            case .all: return
            case .song: if !songResults.isEmpty { return }
            case .artist: if !artistResults.isEmpty { return }
            case .album: if !albumResults.isEmpty { return }
            case .playlist: if !playlistResults.isEmpty { return }
            }
        }
        debounceTask?.cancel()
        searchTask?.cancel()
        searching = true
        Task { await startSearch(trimmed) }
    }

    // MARK: - 热搜（排名卡片）

    private var hotSection: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SearchHistorySection { word in
                    keyword = word
                    searchController.dismissKeyboard()
                    debounceTask?.cancel()
                    historyStore.record(word)
                    Task { await startSearch(word) }
                }
                SectionHeader(title: isAggregate ? "热门搜索" : "\(hotProvider.rawValue)热搜")
                if hotWords.isEmpty {
                    if hotLoadFailed {
                        Text("暂无热搜推荐")
                            .font(BeansFont.appFont(13))
                            .foregroundStyle(Color.beansComment)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 40)
                    } else {
                        LoadingStateView()
                    }
                } else {
                    if #available(iOS 16, *) {
                        FlowLayout(spacing: 10) {
                            ForEach(Array(hotWords.enumerated()), id: \.offset) { index, word in
                                hotTag(index: index, word: word)
                            }
                        }
                    } else {
                        // iOS 15 降级：自适应网格实现流式标签
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 10)], alignment: .leading, spacing: 10) {
                            ForEach(Array(hotWords.enumerated()), id: \.offset) { index, word in
                                hotTag(index: index, word: word)
                            }
                        }
                    }
                }
                Spacer().frame(height: 130)
            }
            .padding(.horizontal, 20)
        }
        .beansScrollIndicatorsHidden()
        .beansScrollDismissesKeyboard()
    }

    /// 热搜前三名渐变配色（更亮眼：橙红 / 金黄 / 冰蓝）
    private let hotRankColors: [[Color]] = [
        [Color(red: 1.00, green: 0.62, blue: 0.18), Color(red: 0.95, green: 0.25, blue: 0.18)],
        [Color(red: 1.00, green: 0.82, blue: 0.30), Color(red: 0.98, green: 0.56, blue: 0.12)],
        [Color(red: 0.55, green: 0.85, blue: 1.00), Color(red: 0.30, green: 0.52, blue: 0.98)],
    ]
    private let hotRankIcons = ["crown.fill", "flame.fill", "sparkles"]

    /// 热搜标签：前三名渐变发光圆标（更亮眼），其余为普通序号
    private func hotTag(index: Int, word: String) -> some View {
        let top3 = index < 3
        return Button {
            BeansHaptics.tap()
            keyword = word
            searchController.dismissKeyboard()
            debounceTask?.cancel()
            Task { await startSearch(word) }
        } label: {
            HStack(spacing: 7) {
                if top3 {
                    ZStack {
                        Circle()
                            .fill(
                                LinearGradient(
                                    colors: hotRankColors[index],
                                    startPoint: .topLeading, endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 24, height: 24)
                            .shadow(color: hotRankColors[index][0].opacity(0.6), radius: 6, y: 2)
                            .overlay {
                                Circle().strokeBorder(.white.opacity(0.6), lineWidth: 1)
                            }
                        Image(systemName: hotRankIcons[index])
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                    }
                } else {
                    Text("\(index + 1)")
                        .font(BeansFont.appFont(11, .bold, .rounded))
                        .foregroundStyle(Color.beansComment)
                        .frame(width: 18, height: 18)
                }
                Text(word)
                    .font(BeansFont.appFont(top3 ? 15 : 14, top3 ? .bold : .medium))
                    .foregroundStyle(top3 ? Color.beansLabel : Color.beansComment)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background {
                BeansGlass(shape: Capsule())
            }
            .overlay {
                if top3 {
                    Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.8)
                }
            }
        }
        .buttonStyle(GlassPressButtonStyle(scale: 0.92))
    }

    // MARK: - 结果区

    @ViewBuilder
    private var resultsArea: some View {
        switch resultType {
        case .all: overviewArea
        case .song: songResultsArea
        case .artist: artistResultsArea
        case .album: albumResultsArea
        case .playlist: playlistResultsArea
        }
    }

    // MARK: - 综合结果（按类型分组，带数量，参考设计）

    private var allResultsEmpty: Bool {
        songResults.isEmpty && artistResults.isEmpty && albumResults.isEmpty && playlistResults.isEmpty
    }

    /// 单曲区计数文案：聚合模式标“聚合”，单平台标平台名
    private var songCountText: String {
        beansLocalized(
            "找到 \(songResults.count) 首 · \(isAggregate ? "聚合" : provider.rawValue)",
            "Found \(songResults.count) songs · \(isAggregate ? "All" : beansPlatformName(provider))"
        )
    }

    private var overviewArea: some View {
        Group {
            if let errorMessage, allResultsEmpty {
                SearchErrorView(message: errorMessage) { submitSearch() }
            } else if searching && allResultsEmpty {
                LoadingStateView()
            } else if allResultsEmpty {
                EmptyStateView(icon: "magnifyingglass", text: "未找到相关结果")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        if !songResults.isEmpty {
                            overviewSongSection
                        }
                        if !artistResults.isEmpty {
                            overviewArtistSection
                        }
                        if !albumResults.isEmpty {
                            overviewAlbumSection
                        }
                        if !playlistResults.isEmpty {
                            overviewPlaylistSection
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 180)
                }
                .beansScrollIndicatorsHidden()
                .beansScrollDismissesKeyboard()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    /// 分组标题（“单曲 >”）：点标题切到对应分类
    private func overviewSectionHeader(title: String, action: @escaping () -> Void) -> some View {
        Button {
            BeansHaptics.tap()
            action()
        } label: {
            HStack(spacing: 6) {
                Text(title)
                    .font(BeansFont.appFont(20, .bold))
                    .foregroundStyle(Color.beansLabel)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.beansComment)
                Spacer(minLength: 0)
            }
        }
        .buttonStyle(.plain)
    }

    private var overviewSongSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            overviewSectionHeader(title: "单曲") { switchToType(.song) }
            HStack {
                Text("\(songResults.count) 首歌曲")
                    .font(BeansFont.appFont(13))
                    .foregroundStyle(Color.beansComment)
                Spacer()
                batchDownloadButton(songs: songResults)
            }
            ForEach(Array(songResults.enumerated()), id: \.element.identityKey) { index, song in
                SongCell(song: song, suppressNativeCleanRowGlass: isNativeClean, showSource: true) {
                    BeansHaptics.tap()
                    player.play(songs: songResults, startAt: index)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background {
                    BeansSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
        }
    }

    private var overviewArtistSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            overviewSectionHeader(title: "歌手") { switchToType(.artist) }
            Text("\(artistResults.count) 位歌手")
                .font(BeansFont.appFont(13))
                .foregroundStyle(Color.beansComment)
            ForEach(artistResults) { artist in
                artistRow(artist)
            }
        }
    }

    private var overviewAlbumSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            overviewSectionHeader(title: "专辑") { switchToType(.album) }
            Text("\(albumResults.count) 张专辑")
                .font(BeansFont.appFont(13))
                .foregroundStyle(Color.beansComment)
            ForEach(albumResults) { album in
                albumRow(album)
            }
        }
    }

    private var overviewPlaylistSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            overviewSectionHeader(title: "歌单") { switchToType(.playlist) }
            Text("\(playlistResults.count) 个歌单")
                .font(BeansFont.appFont(13))
                .foregroundStyle(Color.beansComment)
            ForEach(playlistResults) { playlist in
                playlistRow(playlist)
            }
        }
    }

    /// 批量下载按钮（参考设计：粉底红字）
    private func batchDownloadButton(songs: [Song]) -> some View {
        Button {
            BeansHaptics.tap()
            Task { await batchDownload(songs: songs) }
        } label: {
            Label("批量下载", systemImage: "arrow.down.circle")
                .font(BeansFont.appFont(12, .semibold))
                .foregroundStyle(Color(red: 0.93, green: 0.25, blue: 0.22))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color(red: 0.93, green: 0.25, blue: 0.22).opacity(0.12)))
        }
        .buttonStyle(.plain)
        .disabled(batchDownloading || songs.isEmpty)
    }

    private var songResultsArea: some View {
        Group {
            if let errorMessage, songResults.isEmpty {
                SearchErrorView(message: errorMessage) { submitSearch() }
            } else if searching && songResults.isEmpty {
                LoadingStateView()
            } else if songResults.isEmpty {
                EmptyStateView(icon: "music.note", text: "\(provider.rawValue)未找到相关歌曲")
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        HStack(spacing: 8) {
                            Text(songCountText)
                                .font(BeansFont.appFont(12))
                                .foregroundStyle(Color.beansComment)
                                .lineLimit(1)
                                .minimumScaleFactor(0.72)
                                .truncationMode(.tail)
                                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                                .layoutPriority(1)
                            Button {
                                BeansHaptics.tap()
                                player.play(songs: songResults, startAt: 0)
                            } label: {
                                Label("播放全部", systemImage: "play.fill")
                                    .font(BeansFont.appFont(12, .semibold))
                                    .foregroundStyle(Color.beansAmber)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                            .background { BeansSurface(shape: Capsule()) }
                            }
                            .buttonStyle(.plain)
                            .fixedSize(horizontal: true, vertical: false)
                            batchDownloadButton(songs: songResults)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                        ForEach(Array(songResults.enumerated()), id: \.element.identityKey) { index, song in
                            SongCell(song: song, suppressNativeCleanRowGlass: isNativeClean, showSource: true) {
                                BeansHaptics.tap()
                                player.play(songs: songResults, startAt: index)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background {
                                BeansSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                    .padding(.bottom, 180)
                }
                .beansScrollIndicatorsHidden()
                .beansScrollDismissesKeyboard()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .top) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Color.beansAmber)
                        .padding(.top, 10)
                        .opacity(searching ? 1 : 0)
                }
            }
        }
    }

    private var artistResultsArea: some View {
        Group {
            if let errorMessage, artistResults.isEmpty {
                SearchErrorView(message: errorMessage) { submitSearch() }
            } else if searching && artistResults.isEmpty {
                LoadingStateView()
            } else if artistResults.isEmpty {
                EmptyStateView(icon: "person.crop.circle", text: "\(provider.rawValue)未找到相关歌手")
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        HStack {
                            Text(beansLocalized("找到 \(artistResults.count) 位 · \(provider.rawValue)", "Found \(artistResults.count) artists · \(beansPlatformName(provider))"))
                                .font(BeansFont.appFont(12))
                                .foregroundStyle(Color.beansComment)
                                .lineLimit(1)
                                .minimumScaleFactor(0.72)
                                .truncationMode(.tail)
                                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                                .layoutPriority(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                        ForEach(artistResults) { artist in
                            artistRow(artist)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                    .padding(.bottom, 180)
                }
                .beansScrollIndicatorsHidden()
                .beansScrollDismissesKeyboard()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .top) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Color.beansAmber)
                        .padding(.top, 10)
                        .opacity(searching ? 1 : 0)
                }
            }
        }
    }

    private var albumResultsArea: some View {
        Group {
            if let errorMessage, albumResults.isEmpty {
                SearchErrorView(message: errorMessage) { submitSearch() }
            } else if searching && albumResults.isEmpty {
                LoadingStateView()
            } else if albumResults.isEmpty {
                EmptyStateView(icon: "square.stack", text: "\(provider.rawValue)未找到相关专辑")
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        HStack {
                            Text(beansLocalized("找到 \(albumResults.count) 张 · \(provider.rawValue)", "Found \(albumResults.count) albums · \(beansPlatformName(provider))"))
                                .font(BeansFont.appFont(12))
                                .foregroundStyle(Color.beansComment)
                                .lineLimit(1)
                                .minimumScaleFactor(0.72)
                                .truncationMode(.tail)
                                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                                .layoutPriority(1)
                            Spacer()
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                        ForEach(albumResults) { album in
                            albumRow(album)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                    .padding(.bottom, 180)
                }
                .beansScrollIndicatorsHidden()
                .beansScrollDismissesKeyboard()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .top) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Color.beansAmber)
                        .padding(.top, 10)
                        .opacity(searching ? 1 : 0)
                }
            }
        }
    }

    // MARK: - 结果行（综合分组与单分类共用）

    private func artistRow(_ artist: Artist) -> some View {
        Button {
            BeansHaptics.tap()
            searchController.dismissKeyboard()
            selectedArtist = artist
        } label: {
            HStack(spacing: 12) {
                CoverImage(url: artist.coverURL, size: 46, cornerRadius: 23)
                VStack(alignment: .leading, spacing: 3) {
                    Text(artist.name)
                        .font(BeansFont.appFont(15, .medium))
                        .foregroundStyle(Color.beansLabel)
                        .lineLimit(1)
                    Text("查看歌手主页")
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.beansComment)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
            .background {
                BeansSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
        .buttonStyle(GlassPressButtonStyle(scale: 0.97))
    }

    private func albumRow(_ album: Album) -> some View {
        Button {
            BeansHaptics.tap()
            searchController.dismissKeyboard()
            selectedAlbum = album
        } label: {
            HStack(spacing: 12) {
                CoverImage(url: album.coverURL, size: 46, cornerRadius: 10)
                VStack(alignment: .leading, spacing: 3) {
                    Text(album.name)
                        .font(BeansFont.appFont(15, .medium))
                        .foregroundStyle(Color.beansLabel)
                        .lineLimit(1)
                    Text(album.artistName.isEmpty ? "未知歌手" : album.artistName)
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.beansComment)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
            .background {
                BeansSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
        .buttonStyle(GlassPressButtonStyle(scale: 0.97))
    }

    private func playlistRow(_ playlist: Playlist) -> some View {
        Button {
            BeansHaptics.tap()
            searchController.dismissKeyboard()
            selectedPlaylist = playlist
        } label: {
            HStack(spacing: 12) {
                CoverImage(url: playlist.coverURL, size: 46, cornerRadius: 10)
                VStack(alignment: .leading, spacing: 3) {
                    Text(playlist.name)
                        .font(BeansFont.appFont(15, .medium))
                        .foregroundStyle(Color.beansLabel)
                        .lineLimit(1)
                    Text(playlist.creatorName.isEmpty ? "来源：\(playlist.source.displayName)" : "\(playlist.creatorName) · \(playlist.trackCount) 首")
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.beansComment)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
            .background {
                BeansSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
        .buttonStyle(GlassPressButtonStyle(scale: 0.97))
    }

    private var playlistResultsArea: some View {
        Group {
            if let errorMessage, playlistResults.isEmpty {
                SearchErrorView(message: errorMessage) { submitSearch() }
            } else if searching && playlistResults.isEmpty {
                LoadingStateView()
            } else if playlistResults.isEmpty {
                EmptyStateView(icon: "music.note.list", text: "\(isAggregate ? "聚合" : provider.rawValue)未找到相关歌单")
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        HStack {
                            Text(beansLocalized("找到 \(playlistResults.count) 个 · \(isAggregate ? "聚合" : provider.rawValue)", "Found \(playlistResults.count) playlists · \(isAggregate ? "All" : beansPlatformName(provider))"))
                                .font(BeansFont.appFont(12))
                                .foregroundStyle(Color.beansComment)
                                .lineLimit(1)
                                .minimumScaleFactor(0.72)
                                .truncationMode(.tail)
                                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                                .layoutPriority(1)
                            Spacer()
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                        ForEach(playlistResults) { playlist in
                            playlistRow(playlist)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                    .padding(.bottom, 180)
                }
                .beansScrollIndicatorsHidden()
                .beansScrollDismissesKeyboard()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .top) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Color.beansAmber)
                        .padding(.top, 10)
                        .opacity(searching ? 1 : 0)
                }
            }
        }
    }

    // MARK: - 动作

    /// 重新搜索（错误重试按钮调用：读取当前输入框文本）
    private func submitSearch() {
        debounceTask?.cancel()
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        historyStore.record(trimmed)
        Task { await startSearch(trimmed) }
    }

    /// 批量下载：按单首下载同样的音质逻辑逐首下载，下载中按钮置灰，结束时汇报成功/失败数
    @MainActor
    private func batchDownload(songs: [Song]) async {
        guard !songs.isEmpty, !batchDownloading else { return }
        batchDownloading = true
        defer { batchDownloading = false }
        let quality: DownloadQuality
        if UserDefaults.standard.object(forKey: ThirdPartyAudioQuality.downloadStorageKey) == nil {
            quality = ThirdPartyAudioQuality.current
        } else {
            quality = DownloadQuality(sourceValue: downloadQualityRaw) ?? ThirdPartyAudioQuality.current
        }
        ToastCenter.shared.show("开始批量下载：\(songs.count) 首（\(quality.displayName)）")
        var succeeded = 0
        for song in songs {
            guard !Task.isCancelled else { break }
            let result = await DownloadManager.shared.download(song: song, quality: quality)
            if case .success = result { succeeded += 1 }
        }
        if succeeded == songs.count {
            ToastCenter.shared.show("批量下载完成：\(succeeded) 首", duration: 3)
        } else if succeeded == 0 {
            ToastCenter.shared.show("批量下载失败，请稍后再试", duration: 3)
        } else {
            ToastCenter.shared.show("已下载 \(succeeded) 首，\(songs.count - succeeded) 首失败", duration: 3)
        }
    }

    private func loadHotWords() async {
        let p = hotProvider
        do {
            switch p {
            case .qq:
                hotWords = try await QQMusicAPI.shared.hotKeys()
            case .kugou:
                hotWords = await KugouMusicAPI.shared.hotWords()
            default:
                hotWords = try await NetEaseAPI.shared.hotSearch()
            }
        } catch {
            // 热搜加载失败不转圈、不弹错：静默留空，显示“暂无热搜推荐”
            hotLoadFailed = true
            hotWords = []
        }
    }

    private func startSearch(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        searchTask?.cancel()
        let selectedProvider = provider
        let aggregate = isAggregate
        let selectedType = resultType
        let scopeName = aggregate ? "聚合" : selectedProvider.rawValue
        searchTask = Task {
            await MainActor.run {
                searching = true
                errorMessage = nil
                // 新搜索开始：先清空旧结果，旧平台的歌绝不能留在新平台名下
                songResults = []
                artistResults = []
                albumResults = []
                playlistResults = []
            }
            BeansLogger.shared.log("搜索：\(scopeName) [\(selectedType.rawValue)] \(trimmed)", level: .info)
            defer {
                if !Task.isCancelled {
                    Task { @MainActor in searching = false }
                }
            }
            do {
                if aggregate {
                    try await runAggregateSearch(keyword: trimmed, type: selectedType)
                } else {
                    try await runSingleSearch(provider: selectedProvider, keyword: trimmed, type: selectedType)
                }
                await MainActor.run { lastSearchedKeyword = trimmed; lastSearchedType = selectedType }
                let count = await MainActor.run {
                    selectedType == .song ? songResults.count
                        : (selectedType == .artist ? artistResults.count
                        : (selectedType == .album ? albumResults.count
                        : (selectedType == .playlist ? playlistResults.count
                        : songResults.count + artistResults.count + albumResults.count + playlistResults.count)))
                }
                BeansLogger.shared.log("搜索完成：\(scopeName) [\(selectedType.rawValue)] \(trimmed) 结果=\(count)", level: .info)
            } catch {
                guard !Task.isCancelled else { return }
                let message = error.localizedDescription
                await MainActor.run {
                    errorMessage = message
                    lastSearchedKeyword = ""
                    lastSearchedType = nil
                }
                BeansLogger.shared.log("搜索失败：\(scopeName) \(trimmed) - \(message)", level: .error)
            }
        }
        await searchTask?.value
    }

    /// 单平台搜索：按当前分类查一类；综合分类四类各查一次
    private func runSingleSearch(provider: SearchProvider, keyword: String, type: SearchResultType) async throws {
        switch type {
        case .song:
            let songs = try await fetchSongs(provider: provider, keyword: keyword)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                songResults = songs
                if !songs.isEmpty { BeansHaptics.success() }
            }
        case .artist:
            let artists = try await fetchArtists(provider: provider, keyword: keyword)
            guard !Task.isCancelled else { return }
            await MainActor.run { artistResults = artists }
        case .album:
            let albums = try await fetchAlbums(provider: provider, keyword: keyword)
            guard !Task.isCancelled else { return }
            await MainActor.run { albumResults = albums }
        case .playlist:
            let playlists = try await fetchPlaylists(provider: provider, keyword: keyword)
            guard !Task.isCancelled else { return }
            await MainActor.run { playlistResults = playlists }
        case .all:
            // 综合：四类并行查，某类失败只影响该类；四类全空且有失败时才抛第一个真实错误
            async let songsAll = aggregateResults(providers: [provider]) { try await fetchSongs(provider: $0, keyword: keyword) }
            async let artistsAll = aggregateResults(providers: [provider]) { try await fetchArtists(provider: $0, keyword: keyword) }
            async let albumsAll = aggregateResults(providers: [provider]) { try await fetchAlbums(provider: $0, keyword: keyword) }
            async let playlistsAll = aggregateResults(providers: [provider]) { try await fetchPlaylists(provider: $0, keyword: keyword) }
            let (s, a, al, pl) = await (songsAll, artistsAll, albumsAll, playlistsAll)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                songResults = s.results
                artistResults = a.results
                albumResults = al.results
                playlistResults = pl.results
                if !s.results.isEmpty { BeansHaptics.success() }
            }
            if s.results.isEmpty && a.results.isEmpty && al.results.isEmpty && pl.results.isEmpty,
               let firstFailure = (s.failures + a.failures + al.failures + pl.failures).first {
                throw firstFailure.1
            }
        }
    }

    /// 聚合搜索：各平台并行查，某平台失败只影响该平台、不拖垮整次搜索；
    /// 全部平台都失败时汇总真实原因报错
    private func runAggregateSearch(keyword: String, type: SearchResultType) async throws {
        let providers = searchProviders
        var failures: [(SearchProvider, Error)] = []
        switch type {
        case .song:
            let all = await aggregateResults(providers: providers) { try await fetchSongs(provider: $0, keyword: keyword) }
            failures = all.failures
            guard !Task.isCancelled else { return }
            await MainActor.run {
                songResults = all.results
                if !all.results.isEmpty { BeansHaptics.success() }
            }
        case .artist:
            let all = await aggregateResults(providers: providers) { try await fetchArtists(provider: $0, keyword: keyword) }
            failures = all.failures
            guard !Task.isCancelled else { return }
            await MainActor.run { artistResults = all.results }
        case .album:
            let all = await aggregateResults(providers: providers) { try await fetchAlbums(provider: $0, keyword: keyword) }
            failures = all.failures
            guard !Task.isCancelled else { return }
            await MainActor.run { albumResults = all.results }
        case .playlist:
            let all = await aggregateResults(providers: providers) { try await fetchPlaylists(provider: $0, keyword: keyword) }
            failures = all.failures
            guard !Task.isCancelled else { return }
            await MainActor.run { playlistResults = all.results }
        case .all:
            async let songsAll = aggregateResults(providers: providers) { try await fetchSongs(provider: $0, keyword: keyword) }
            async let artistsAll = aggregateResults(providers: providers) { try await fetchArtists(provider: $0, keyword: keyword) }
            async let albumsAll = aggregateResults(providers: providers) { try await fetchAlbums(provider: $0, keyword: keyword) }
            async let playlistsAll = aggregateResults(providers: providers) { try await fetchPlaylists(provider: $0, keyword: keyword) }
            let (s, a, al, pl) = await (songsAll, artistsAll, albumsAll, playlistsAll)
            // 只有四类全失败的平台才算“该平台失败”；任一分类有结果就不算全军覆没
            let allFailedProviders = providers.filter { p in
                s.failures.contains { $0.0 == p } && a.failures.contains { $0.0 == p }
                    && al.failures.contains { $0.0 == p } && pl.failures.contains { $0.0 == p }
            }
            failures = allFailedProviders.compactMap { p in
                (s.failures + a.failures + al.failures + pl.failures).first { $0.0 == p }
            }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                songResults = s.results
                artistResults = a.results
                albumResults = al.results
                playlistResults = pl.results
                if !s.results.isEmpty { BeansHaptics.success() }
            }
        }
        if failures.count == providers.count, !providers.isEmpty {
            // 全部平台都失败：把真实原因汇总给用户
            let reasons = failures.map { "\($0.0.rawValue)：\($0.1.localizedDescription)" }.joined(separator: "；")
            throw SearchAggregateError(message: "各平台均未返回结果（\(reasons)）")
        }
    }

    /// 对每个平台并行执行一次查询，失败只记录不抛出，返回成功结果与失败清单
    private func aggregateResults<T>(providers: [SearchProvider], fetch: @escaping (SearchProvider) async throws -> [T]) async -> (results: [T], failures: [(SearchProvider, Error)]) {
        await withTaskGroup(of: (SearchProvider, Result<[T], Error>).self) { group in
            for p in providers {
                group.addTask {
                    do {
                        return (p, .success(try await fetch(p)))
                    } catch {
                        return (p, .failure(error))
                    }
                }
            }
            var results: [T] = []
            var failures: [(SearchProvider, Error)] = []
            for await (p, result) in group {
                switch result {
                case .success(let items): results.append(contentsOf: items)
                case .failure(let error): failures.append((p, error))
                }
            }
            return (results, failures)
        }
    }

    /// 聚合全部失败时抛出的错误：把各平台的真实失败原因直接展示给用户
    private struct SearchAggregateError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private func fetchSongs(provider: SearchProvider, keyword: String) async throws -> [Song] {
        switch provider {
        case .netease: try await NetEaseAPI.shared.search(keyword: keyword, limit: 40)
        case .qq: try await QQMusicAPI.shared.searchSongs(keyword: keyword)
        case .kugou: try await KugouMusicAPI.shared.searchSongs(keyword: keyword, limit: 40)
        }
    }

    private func fetchArtists(provider: SearchProvider, keyword: String) async throws -> [Artist] {
        switch provider {
        case .netease: try await NetEaseAPI.shared.searchArtists(keyword: keyword)
        case .qq: try await QQMusicAPI.shared.searchArtists(keyword: keyword)
        case .kugou: try await KugouMusicAPI.shared.searchArtists(keyword: keyword)
        }
    }

    private func fetchAlbums(provider: SearchProvider, keyword: String) async throws -> [Album] {
        switch provider {
        case .netease: try await NetEaseAPI.shared.searchAlbums(keyword: keyword)
        case .qq: try await QQMusicAPI.shared.searchAlbums(keyword: keyword)
        case .kugou: try await KugouMusicAPI.shared.searchAlbums(keyword: keyword)
        }
    }

    private func fetchPlaylists(provider: SearchProvider, keyword: String) async throws -> [Playlist] {
        switch provider {
        case .netease: try await NetEaseAPI.shared.searchPlaylists(keyword: keyword)
        case .qq: try await QQMusicAPI.shared.searchPlaylists(keyword: keyword)
        case .kugou: try await KugouMusicAPI.shared.searchPlaylists(keyword: keyword)
        }
    }
}

/// 搜索错误态：只展示真实失败原因，不用 wifi/断网图标误导；
/// 确定性失败（如平台不支持、签名缺失）不给“重试”按钮，只给“重新搜索”
struct SearchErrorView: View {
    let message: String
    let retry: () -> Void

    /// 确定性失败的文案特征：重试不可能成功，不展示重试按钮
    private var isDeterministic: Bool {
        let lower = message.lowercased()
        return lower.contains("不支持") || lower.contains("暂不可用") || lower.contains("签名")
            || lower.contains("not supported") || lower.contains("unavailable")
    }

    var body: some View {
        VStack(spacing: 14) {
            Text(message)
                .font(BeansFont.appFont(14))
                .foregroundStyle(Color.beansComment)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
            if !isDeterministic {
                Button {
                    BeansHaptics.tap()
                    retry()
                } label: {
                    Text("重新搜索")
                        .font(BeansFont.appFont(14, .semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(Color(red: 0.93, green: 0.25, blue: 0.22)))
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 专辑详情页：点击搜索结果直接进入专辑内容，不再把专辑名当作歌曲关键词重新搜索。
struct AlbumDetailView: View {
    let album: Album
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var theme: ThemeStore
    @Environment(\.dismiss) private var dismiss
    @State private var tracks: [Song] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        BeansNavigationStack {
            ZStack {
                GlassBackdrop(customColor: theme.backgroundSyncAll ? theme.customBackground : nil)
                if isLoading {
                    LoadingStateView()
                } else if let errorMessage {
                    ErrorStateView(message: errorMessage) { Task { await load() } }
                } else {
                    List {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 14) {
                                CoverImage(url: album.coverURL, size: 92, cornerRadius: 16)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(album.name)
                                        .font(BeansFont.appFont(19, .bold))
                                        .foregroundStyle(Color.beansLabel)
                                        .lineLimit(2)
                                    Text(album.artistName.isEmpty ? "未知歌手" : album.artistName)
                                        .font(BeansFont.appFont(13))
                                        .foregroundStyle(Color.beansComment)
                                    Text(beansSongCountText(tracks.count))
                                        .font(BeansFont.appFont(12))
                                        .foregroundStyle(Color.beansComment)
                                }
                                Spacer(minLength: 0)
                            }
                            if !tracks.isEmpty {
                                GlassButton(title: "播放全部", systemName: "play.fill", prominent: true) {
                                    player.play(songs: tracks, startAt: 0)
                                }
                            }
                        }
                        .padding(.vertical, 10)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)

                        ForEach(Array(tracks.enumerated()), id: \.element.identityKey) { index, song in
                            SongCell(song: song, glassRow: true, playbackContext: tracks, playbackIndex: index) {
                                player.play(songs: tracks, startAt: index)
                            }
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .tightSongRowInsets()
                        }
                    }
                    .listStyle(.plain)
                    .beansScrollContentBackgroundHidden()
                }
            }
            .navigationTitle(album.name)
            .navigationBarTitleDisplayMode(.inline)
        }
        .task { await load() }
    }

    private func load() async {
        let cache = DetailSongsCache.shared
        let cacheKey = "album-\(album.source.rawValue)-\(album.id)"
        if let cached = cache.cachedSongs(for: cacheKey) {
            await MainActor.run {
                tracks = cached.songs
                isLoading = false
                errorMessage = nil
            }
            if cache.isFresh(cached) {
                return
            }
        }
        await MainActor.run {
            if tracks.isEmpty {
                isLoading = true
            }
            errorMessage = nil
        }
        do {
            let result: [Song]
            switch album.source {
            case .netease:
                // 播放器点歌名进来时只有专辑名、没有专辑 id：此时按“歌手 专辑名”搜索兜底，
                // 不再直接报错；有合法 id 时仍优先走专辑接口拿精确曲目。
                if let id = Int(album.id.replacingOccurrences(of: "netease-", with: "")), id > 0 {
                    let direct = (try? await NetEaseAPI.shared.albumSongs(albumID: id)) ?? []
                    if !direct.isEmpty {
                        result = direct
                    } else {
                        result = await searchFallbackSongs(
                            queries: [albumSearchQuery, album.name],
                            search: { query in
                                (try? await NetEaseAPI.shared.search(keyword: query, limit: 100)) ?? []
                            }
                        )
                    }
                } else {
                    result = await searchFallbackSongs(
                        queries: [albumSearchQuery, album.name],
                        search: { query in
                            (try? await NetEaseAPI.shared.search(keyword: query, limit: 100)) ?? []
                        }
                    )
                }
            case .qq:
                result = await searchFallbackSongs(
                    queries: [albumSearchQuery, album.name],
                    search: { query in
                        (try? await QQMusicAPI.shared.searchSongs(keyword: query, limit: 100)) ?? []
                    }
                )
            case .kugou:
                result = await searchFallbackSongs(
                    queries: [albumSearchQuery, album.name],
                    search: { query in
                        (try? await KugouMusicAPI.shared.searchSongs(keyword: query, limit: 100)) ?? []
                    }
                )
            }
            if !result.isEmpty {
                cache.save(result, for: cacheKey)
            }
            await MainActor.run {
                tracks = result
                isLoading = false
                if result.isEmpty { errorMessage = "未找到专辑歌曲" }
            }
        } catch {
            await MainActor.run {
                if tracks.isEmpty {
                    errorMessage = error.localizedDescription
                } else {
                    BeansLogger.shared.log(
                        "专辑详情后台刷新失败，继续使用缓存 album=\(album.id) error=\(error.localizedDescription)",
                        level: .warn
                    )
                }
                isLoading = false
            }
        }
    }

    private var albumSearchQuery: String {
        let artist = album.artistName.trimmingCharacters(in: .whitespacesAndNewlines)
        return artist.isEmpty ? album.name : "\(artist) \(album.name)"
    }

    private func searchFallbackSongs(
        queries: [String],
        search: (String) async -> [Song]
    ) async -> [Song] {
        guard !normalizedArtist(album.artistName).isEmpty else {
            BeansLogger.shared.log(
                "专辑详情筛选跳过：缺少目标歌手，平台=\(album.source.rawValue) 专辑=\(album.name)",
                level: .debug
            )
            return []
        }
        var tried = Set<String>()
        for query in queries {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, tried.insert(trimmed).inserted else { continue }
            let songs = await search(trimmed)
            let matches = songs.filter(albumSongMatches)
            BeansLogger.shared.log(
                "专辑详情筛选：平台=\(album.source.rawValue) 查询=\(trimmed) 原始=\(songs.count) 专辑歌手匹配=\(matches.count)",
                level: .debug
            )
            if !matches.isEmpty {
                var seen = Set<String>()
                return matches.filter { seen.insert($0.identityKey).inserted }
            }
        }
        // Do not display an artist's unrelated songs just because the album-name
        // search returned something. An empty result is safer than a wrong album.
        return []
    }

    private func albumSongMatches(_ song: Song) -> Bool {
        guard albumNamesMatch(song.album, album.name) else { return false }
        return artistsMatch(expected: album.artistName, actual: song.artists)
    }

    private func normalizedArtist(_ value: String) -> String {
        value
            .lowercased()
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
            .replacingOccurrences(of: #"[（(].*?[）)]"#, with: "", options: .regularExpression)
            .filter { !$0.isWhitespace && !$0.isPunctuation }
    }

    private func artistTokens(_ value: String) -> [String] {
        let separators = CharacterSet(charactersIn: "/／,，、&＆+＋|｜;；")
        return value
            .components(separatedBy: separators)
            .map(normalizedArtist)
            .filter { !$0.isEmpty }
    }

    private func artistsMatch(expected: String, actual: String) -> Bool {
        let expectedTokens = artistTokens(expected)
        let actualTokens = artistTokens(actual)
        guard !expectedTokens.isEmpty, !actualTokens.isEmpty else { return false }

        // A song may add a featured artist, so one exact primary-artist token is
        // sufficient. Prefix matching is limited to longer names to avoid
        // treating an unrelated short name as the same artist.
        return expectedTokens.contains { expectedToken in
            actualTokens.contains { actualToken in
                if expectedToken == actualToken { return true }
                guard min(expectedToken.count, actualToken.count) >= 3 else { return false }
                return expectedToken.hasPrefix(actualToken) || actualToken.hasPrefix(expectedToken)
            }
        }
    }

    private func albumNamesMatch(_ lhs: String, _ rhs: String) -> Bool {
        func normalized(_ value: String) -> String {
            value
                .lowercased()
                .replacingOccurrences(of: "（", with: "(")
                .replacingOccurrences(of: "）", with: ")")
                .replacingOccurrences(of: "[（(].*?[）)]", with: "", options: .regularExpression)
                .filter { !$0.isWhitespace && $0 != "-" && $0 != "·" }
        }
        let a = normalized(lhs)
        let b = normalized(rhs)
        guard !a.isEmpty, !b.isEmpty else { return false }
        return a == b || a.contains(b) || b.contains(a)
    }
}

// MARK: - 搜索输入框（UIKit 封装：根治中文输入法提交问题）
// SwiftUI TextField 在中文拼音组字中触发 onSubmit 时，binding 可能尚未拿到提交后的文本，
// 且提交瞬间的状态更新可能丢弃未上屏的组字，表现为“输入内容消失、搜索无结果”。
// 改用 UITextField 后：
//  1) 回车/点搜索前先 unmarkText() 强制把拼音提交为汉字，再直接读 field.text（必定最新）；
//  2) 输入内容由 UIKit 持有，SwiftUI 重绘不会清空输入框。

/// 搜索输入框控制器：持有 UITextField 弱引用，供“搜索”按钮与热搜标签操作
final class SearchFieldController {
    weak var textField: UITextField?

    /// 提交拼音组字并返回最新文本，同时收起键盘（点“搜索”按钮调用）
    func commit() -> String {
        guard let field = textField else { return "" }
        if field.markedTextRange != nil {
            field.unmarkText()
        }
        let text = field.text ?? ""
        field.resignFirstResponder()
        return text
    }

    /// 收起键盘（点热搜标签 / 歌手 / 专辑时调用）
    func dismissKeyboard() {
        textField?.resignFirstResponder()
    }
}

struct SearchTextField: UIViewRepresentable {
    @Binding var text: String
    let controller: SearchFieldController
    var placeholder: String = ""
    let textColor: UIColor
    let onSubmit: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.placeholder = NSLocalizedString(placeholder, comment: "")
        field.font = BeansFont.appUIFont(15)
        field.textColor = textColor
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.spellCheckingType = .no
        field.returnKeyType = .search
        field.clearButtonMode = .never
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        field.text = text
        field.addTarget(context.coordinator, action: #selector(Coordinator.textChanged(_:)), for: .editingChanged)
        controller.textField = field
        return field
    }

    func updateUIView(_ uiView: UITextField, context: Context) {
        // 同步最新绑定值；同时刷新 coordinator 持有的父视图，保证闭包/绑定始终是最新实例
        context.coordinator.parent = self
        if uiView.text != text {
            uiView.text = text
        }
        uiView.font = BeansFont.appUIFont(15)
        uiView.textColor = textColor
        uiView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        uiView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: SearchTextField

        init(_ parent: SearchTextField) {
            self.parent = parent
        }

        @objc func textChanged(_ field: UITextField) {
            parent.text = field.text ?? ""
        }

        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            // 输入法回车：先强制提交拼音再读取，确保拿到完整中文文本
            if field.markedTextRange != nil {
                field.unmarkText()
            }
            let text = field.text ?? ""
            parent.onSubmit(text)
            field.resignFirstResponder()
            return true
        }

        func textFieldDidEndEditing(_ field: UITextField) {
            parent.text = field.text ?? ""
        }
    }
}
