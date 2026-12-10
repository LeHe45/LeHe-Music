import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct ThirdPartySourceManagerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = UnblockSourceStore.shared

    @State private var importMode: ThirdPartySourceImportMode = .paste
    @State private var importText = ""
    @State private var importURL = ""
    @State private var importStatus: String?
    @State private var showImportErrorAlert = false
    @State private var importErrorMessage = ""
    @State private var showFilePicker = false
    @State private var editingDraft: ThirdPartySourceDraft?
    /// 音源可用性检测结果（source id -> 检测结果），只在内存里缓存，脚本改了自动失效。
    @State private var probeResults: [String: ScriptSourceProbe] = [:]
    @State private var probingIDs: Set<String> = []
    /// 正在做后端存活检测的音源（第二层，后台跑；第一层声明结果已先显示）。
    @State private var livenessIDs: Set<String> = []

    var body: some View {
        NavigationView {
            ScrollView {
                LazyVStack(spacing: 14) {
                    headerCard
                    importCard
                    sourceListCard
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 16)
                .frame(maxWidth: 860)
                .frame(maxWidth: .infinity)
            }
            .background(GlassBackdrop())
            .navigationTitle(beansLocalized("自定义音源", "Custom Sources"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(beansLocalized("完成", "Done")) { dismiss() }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        editingDraft = ThirdPartySourceDraft()
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .task {
            await probeVisibleSources()
        }
        .sheet(item: $editingDraft) { draft in
            SourceEditorSheet(draft: draft) { updated in
                let saved = updated.toSource()
                store.upsert(saved)
                Task { await probeSource(saved, force: true) }
            }
        }
        .fullScreenCover(isPresented: $showFilePicker) {
            SourceDocumentPicker(
                onPick: { url in
                    showFilePicker = false
                    Task { await importFile(url) }
                },
                onCancel: {
                    showFilePicker = false
                }
            )
            .ignoresSafeArea()
        }
        .alert(beansLocalized("导入失败", "Import Failed"), isPresented: $showImportErrorAlert) {
            Button(beansLocalized("知道了", "OK"), role: .cancel) {}
        } message: {
            Text(importErrorMessage)
        }
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(beansLocalized("导入与管理", "Import & Manage"))
                        .font(BeansFont.appFont(18, .bold))
                        .foregroundStyle(Color.beansLabel)
                    Text(beansLocalized("支持本地文件、远程 URL 和粘贴文本。", "Supports local files, remote URLs, and pasted text."))
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                    Text(beansLocalized("也支持 LX Music / BakaMusic 风格的 JS 音源脚本。", "Also supports LX Music / BakaMusic style JS source scripts."))
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                }
                Spacer()
                Button {
                    editingDraft = ThirdPartySourceDraft()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .frame(width: 34, height: 34)
                        .background(Color.black, in: Circle())
                }
                .buttonStyle(GlassPressButtonStyle(scale: 0.95))
            }

            if let importStatus {
                Text(importStatus)
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansAmber)
                    .lineLimit(2)
            }
        }
        .padding(16)
        .background {
            BeansGlass(shape: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .beansCardShadow(radius: 8, y: 3)
    }

    private var importCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(beansLocalized("导入音源", "Import Sources"))
                    .font(BeansFont.appFont(15, .semibold))
                    .foregroundStyle(Color.beansLabel)
                Spacer()
                Picker("", selection: $importMode) {
                    ForEach(ThirdPartySourceImportMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 220)
            }

            Group {
                switch importMode {
                case .paste:
                    ZStack(alignment: .topLeading) {
                        TextEditor(text: $importText)
                            .frame(minHeight: 150)
                            .padding(8)
                            .background(Color.clear)
                            .modifier(ScrollContentBackgroundHidden())
                        if importText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text(beansLocalized("粘贴 JSON / 配置 / 脚本内容", "Paste JSON / config / script text"))
                                .font(BeansFont.appFont(13))
                                .foregroundStyle(Color.beansComment.opacity(0.8))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 16)
                        }
                    }
                case .url:
                    VStack(alignment: .leading, spacing: 10) {
                        TextField(beansLocalized("输入远程音源地址", "Enter remote source URL"), text: $importURL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .font(BeansFont.appFont(14))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous)) }
                        Button {
                            Task { await importRemoteURL() }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "arrow.down.circle.fill")
                                Text(beansLocalized("识别并导入", "Recognize & Import"))
                            }
                            .font(BeansFont.appFont(13, .semibold))
                            .foregroundStyle(Color.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color.black, in: Capsule())
                        }
                        .buttonStyle(GlassPressButtonStyle(scale: 0.97))
                    }
                case .file:
                    VStack(alignment: .leading, spacing: 10) {
                        Button {
                            showFilePicker = true
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "doc.badge.plus")
                                Text(beansLocalized("选择本地文件", "Choose Local File"))
                            }
                            .font(BeansFont.appFont(13, .semibold))
                            .foregroundStyle(Color.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color.black, in: Capsule())
                        }
                        .buttonStyle(GlassPressButtonStyle(scale: 0.97))
                        Text(beansLocalized("支持 JSON、JS、TXT 等文本文件。", "Supports JSON, JS, TXT and other text files."))
                            .font(BeansFont.appFont(12))
                            .foregroundStyle(Color.beansComment)
                    }
                }
            }

            if importMode != .url {
                Button {
                    Task { await importCurrentInput() }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                        Text(beansLocalized("识别并导入", "Recognize & Import"))
                    }
                    .font(BeansFont.appFont(13, .semibold))
                    .foregroundStyle(Color.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color.black, in: Capsule())
                }
                .buttonStyle(GlassPressButtonStyle(scale: 0.97))
            }

            Text(beansLocalized("支持 JSON 数组、单个配置、`SERVER_SCRIPT_CONFIG` 片段，以及 `@name` / `@template` 头部格式。", "Supports JSON arrays, single configs, `SERVER_SCRIPT_CONFIG` fragments, and `@name` / `@template` header-style blocks."))
                .font(BeansFont.appFont(11))
                .foregroundStyle(Color.beansComment)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .background {
            BeansGlass(shape: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .beansCardShadow(radius: 8, y: 3)
    }

    private var sourceListCard: some View {
        let visibleSources = store.managementVisibleSources
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(beansLocalized("音源列表", "Source List"))
                    .font(BeansFont.appFont(15, .semibold))
                    .foregroundStyle(Color.beansLabel)
                Spacer()
                Text("\(visibleSources.count)")
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansComment)
            }

            if visibleSources.isEmpty {
                EmptyStateView(icon: "shippingbox.fill", text: beansLocalized("还没有音源，先导入一个吧。", "No sources yet. Import one first."))
            } else {
                VStack(spacing: 10) {
                    ForEach(Array(visibleSources.enumerated()), id: \.element.id) { index, source in
                        SourceRow(
                            source: source,
                            canMoveUp: index > 0,
                            canMoveDown: index < visibleSources.count - 1,
                            probe: probeResults[source.id],
                            isProbing: probingIDs.contains(source.id),
                            isCheckingBackends: livenessIDs.contains(source.id),
                            onEdit: {
                                editingDraft = ThirdPartySourceDraft(source: source)
                            },
                            onRemove: {
                                if store.removeSource(id: source.id) {
                                    probeResults.removeValue(forKey: source.id)
                                    importStatus = beansLocalized("已删除音源：\(source.name)", "Deleted source: \(source.name)")
                                }
                            },
                            onMoveUp: {
                                store.moveManagementSource(id: source.id, by: -1)
                            },
                            onMoveDown: {
                                store.moveManagementSource(id: source.id, by: 1)
                            },
                            onToggle: { enabled in
                                store.updateEnabled(id: source.id, enabled: enabled)
                            },
                            onVerify: {
                                Task { await probeSource(source, force: true) }
                            }
                        )
                    }
                }
            }
        }
        .padding(16)
        .background {
            BeansGlass(shape: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .beansCardShadow(radius: 8, y: 3)
    }

    /// 页面打开时检测一次可见音源（后台跑、有缓存的不重复检测，绝不阻塞打开）。
    @MainActor
    private func probeVisibleSources() async {
        for source in store.managementVisibleSources {
            await probeSource(source)
        }
    }

    /// 检测一个脚本音源是否可用。非脚本音源不走运行时，状态由行内静态判断。
    @MainActor
    private func probeSource(_ source: ThirdPartySource, force: Bool = false) async {
        guard !(source.script?.isEmpty ?? true) else { return }
        if probeResults[source.id] != nil && !force { return }
        probingIDs.insert(source.id)
        let result = await LXScriptSourceRunner.shared.probe(source: source, force: force)
        probingIDs.remove(source.id)
        probeResults[source.id] = result
        // 第二层：后台做后端存活检测（不阻塞列表显示）。只有声明了平台的音源才测；
        // 完成后更新状态。脚本改了就按新哈希重测，旧任务的结果不覆盖新脚本。
        guard result.available, !result.musicSources.isEmpty else { return }
        let scriptHash = source.script?.hashValue
        livenessIDs.insert(source.id)
        Task {
            let live = await LXScriptSourceRunner.shared.probeLiveness(source: source)
            livenessIDs.remove(source.id)
            guard let current = store.managementVisibleSources.first(where: { $0.id == source.id }),
                  current.script?.hashValue == scriptHash else { return }
            probeResults[source.id] = live
        }
    }

    private func importCurrentInput() async {
        do {
            let sources = try ThirdPartySourceImportParser.parse(
                text: importText,
                fallbackName: beansLocalized("粘贴导入", "Pasted Import")
            )
            try await finishImport(sources)
        } catch {
            await showImportError(message: error.localizedDescription)
        }
    }

    private func importRemoteURL() async {
        let trimmed = importURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else {
            await showImportError(message: ThirdPartySourceImportError.invalidURL.localizedDescription)
            return
        }
        do {
            let sources = try await ThirdPartySourceImportParser.fetch(url: url)
            try await finishImport(sources)
        } catch {
            await showImportError(message: error.localizedDescription)
        }
    }

    private func importFile(_ url: URL) async {
        do {
            let sources = try ThirdPartySourceImportParser.parse(fileURL: url)
            try await finishImport(sources)
        } catch {
            await showImportError(message: error.localizedDescription)
        }
    }

    private func finishImport(_ sources: [ThirdPartySource]) async throws {
        let normalized = sources.map { source in
            var updated = source
            updated.id = UUID().uuidString
            return updated
        }
        guard !normalized.isEmpty else {
            throw ThirdPartySourceImportError.noValidSource
        }
        await MainActor.run {
            store.addSources(normalized)
            importStatus = beansLocalized("已导入 \(normalized.count) 个音源", "Imported \(normalized.count) sources")
            importText = ""
            if importMode == .url { importURL = "" }
            BeansHaptics.success()
        }
        for source in normalized {
            Task { await probeSource(source) }
        }
    }

    @MainActor
    private func showImportError(message: String) {
        importErrorMessage = message
        showImportErrorAlert = true
    }
}

private enum ThirdPartySourceImportMode: String, CaseIterable, Identifiable {
    case paste
    case url
    case file

    var id: String { rawValue }

    var title: String {
        switch self {
        case .paste: return beansLocalized("文本", "Text")
        case .url: return beansLocalized("链接", "URL")
        case .file: return beansLocalized("文件", "File")
        }
    }
}

private struct SourceRow: View {
    let source: ThirdPartySource
    let canMoveUp: Bool
    let canMoveDown: Bool
    let probe: ScriptSourceProbe?
    let isProbing: Bool
    let isCheckingBackends: Bool
    let onEdit: () -> Void
    let onRemove: () -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onToggle: (Bool) -> Void
    let onVerify: () -> Void

    /// 是否带脚本。只用 isEmpty 判断，不对脚本全文做 trimming——脚本可达 731KB，
    /// 每次 body 求值都 trim 一份全量拷贝是打开列表卡顿的原因之一。
    private var hasScript: Bool { !(source.script?.isEmpty ?? true) }

    /// 非脚本音源的静态可用判断：URL 模板非空即视为可用（不发网络请求）。
    private var staticAvailable: Bool {
        !source.template.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var subtitle: String {
        let platform = source.headers["source"].map { ThirdPartySourcePlatform(code: $0).title } ?? ""
        let kind = hasScript
            ? beansLocalized("脚本", "Script")
            : source.kind.uppercased()
        let path = hasScript ? "" : source.urlPath
        let parts = [
            kind,
            source.quality,
            platform,
            path
        ].filter { !$0.isEmpty }
        return parts.joined(separator: " · ")
    }

    /// 脚本上报的可用平台与音质（按 provider code 排序，与图一一致），
    /// 非脚本音源只在明确声明了 qualities 时才显示。
    /// 存活检测落地后只列真正能用的平台（死掉的不再列）；没落地前先按声明全列。
    private var supportedLine: String? {
        if hasScript {
            guard let probe, !probe.musicSources.isEmpty else { return nil }
            let codes: [String]
            if let live = probe.liveSources {
                codes = live.sorted()
                guard !codes.isEmpty else { return nil }
            } else {
                codes = probe.musicSources.keys.sorted()
            }
            let parts = codes.map { code in
                "\(code) (\(probe.musicSources[code]?.joined(separator: ", ") ?? ""))"
            }
            return beansLocalized("支持：", "Supports: ") + parts.joined(separator: "; ")
        }
        let qualities = explicitHeaderQualities
        guard !qualities.isEmpty else { return nil }
        return beansLocalized("支持：", "Supports: ") + qualities.joined(separator: "、")
    }

    /// 存活检测后死掉的平台与原因（只在检测落地且有死平台时显示）。
    private var deadLine: String? {
        guard hasScript, let dead = probe?.deadReasons, !dead.isEmpty else { return nil }
        let parts = dead.keys.sorted().map { code in
            "\(Self.providerDisplayName(code: code))：\(dead[code] ?? "解析失败")"
        }
        return parts.joined(separator: "；")
    }

    private static func providerDisplayName(code: String) -> String {
        switch code.lowercased() {
        case "wy": return beansLocalized("网易", "NetEase")
        case "tx": return "QQ"
        case "kg": return beansLocalized("酷狗", "Kugou")
        case "kw": return beansLocalized("酷我", "Kuwo")
        case "mg": return beansLocalized("咪咕", "Migu")
        case "qs", "sd": return beansLocalized("汽水", "Qishui")
        case "joox": return "JOOX"
        default: return code.uppercased()
        }
    }

    private var explicitHeaderQualities: [String] {
        let raw = source.headers["qualities"] ?? source.headers["qualityOptions"] ?? source.headers["qualitys"] ?? ""
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;|/[]\"'"))
        return raw.components(separatedBy: separators).filter { !$0.isEmpty }
    }

    /// 脚本 @description 头部（如墨澜的“全平台支持 flac…”），存在时显示在副标题下方。
    private var descriptionText: String? {
        let text = source.headers["description"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return text?.isEmpty == false ? text : nil
    }

    /// 可用状态行：任何情况下都有状态，绝不留空。
    @ViewBuilder
    private var statusLine: some View {
        if hasScript {
            if isProbing {
                HStack(spacing: 6) {
                    ProgressView()
                        .scaleEffect(0.7)
                    Text(beansLocalized("正在检测…", "Checking…"))
                        .font(BeansFont.appFont(12, .semibold))
                        .foregroundStyle(Color.beansComment)
                }
            } else if let probe {
                if probe.available {
                    HStack(spacing: 6) {
                        Label(beansLocalized("LX User API 音源可用", "LX User API source available"), systemImage: "checkmark.circle.fill")
                            .font(BeansFont.appFont(12, .semibold))
                            .foregroundStyle(Color.green)
                        if isCheckingBackends {
                            ProgressView()
                                .scaleEffect(0.7)
                        }
                    }
                } else {
                    Label(beansLocalized("音源不可用", "Source unavailable"), systemImage: "xmark.circle.fill")
                        .font(BeansFont.appFont(12, .semibold))
                        .foregroundStyle(Color.red.opacity(0.85))
                }
            } else {
                Label(beansLocalized("未检测", "Not checked"), systemImage: "questionmark.circle")
                    .font(BeansFont.appFont(12, .semibold))
                    .foregroundStyle(Color.beansComment)
            }
        } else if staticAvailable {
            Label(beansLocalized("音源可用", "Source available"), systemImage: "checkmark.circle.fill")
                .font(BeansFont.appFont(12, .semibold))
                .foregroundStyle(Color.green)
        } else {
            Label(beansLocalized("音源不可用", "Source unavailable"), systemImage: "xmark.circle.fill")
                .font(BeansFont.appFont(12, .semibold))
                .foregroundStyle(Color.red.opacity(0.85))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(source.name)
                            .font(BeansFont.appFont(14, .semibold))
                            .foregroundStyle(Color.beansLabel)
                            .lineLimit(1)
                    }
                    Text(subtitle)
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                    if let descriptionText {
                        Text(descriptionText)
                            .font(BeansFont.appFont(11))
                            .foregroundStyle(Color.beansComment)
                            .lineLimit(2)
                            .minimumScaleFactor(0.8)
                    }
                    statusLine
                    if let supportedLine {
                        Text(supportedLine)
                            .font(BeansFont.appFont(11))
                            .foregroundStyle(Color.beansComment)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let deadLine {
                        Text(deadLine)
                            .font(BeansFont.appFont(11))
                            .foregroundStyle(Color.red.opacity(0.75))
                            .lineLimit(2)
                            .minimumScaleFactor(0.8)
                    }
                }
                Spacer()
                Toggle("", isOn: Binding(get: { source.enabled }, set: onToggle))
                    .labelsHidden()
                    .tint(Color.beansAmber)
            }

            HStack(spacing: 8) {
                Button {
                    onEdit()
                } label: {
                    Label(beansLocalized("编辑", "Edit"), systemImage: "slider.horizontal.3")
                        .foregroundStyle(Color.beansAmber)
                }
                .buttonStyle(GlassPressButtonStyle(scale: 0.96))

                if hasScript {
                    Button {
                        onVerify()
                    } label: {
                        if isProbing || isCheckingBackends {
                            ProgressView()
                                .scaleEffect(0.8)
                        } else {
                            Image(systemName: "shield.checkmark")
                        }
                    }
                    .buttonStyle(GlassPressButtonStyle(scale: 0.96))
                    .foregroundStyle(Color.beansAmber)
                    .disabled(isProbing || isCheckingBackends)
                    .accessibilityLabel(beansLocalized("检测音源", "Check source"))
                }

                Button {
                    onMoveUp()
                } label: {
                    Image(systemName: "chevron.up")
                }
                .buttonStyle(.plain)
                .disabled(!canMoveUp)
                .foregroundStyle(canMoveUp ? Color.beansAmber : Color.beansComment.opacity(0.35))

                Button {
                    onMoveDown()
                } label: {
                    Image(systemName: "chevron.down")
                }
                .buttonStyle(.plain)
                .disabled(!canMoveDown)
                .foregroundStyle(canMoveDown ? Color.beansAmber : Color.beansComment.opacity(0.35))

                Spacer()

                Button {
                    onRemove()
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(Color.red.opacity(0.9))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background {
            BeansSurface(shape: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }
}

private struct ThirdPartySourceDraft: Identifiable {
    var id: String = UUID().uuidString
    var name: String = ""
    var kind: String = "keyword"
    var template: String = ""
    var urlPath: String = "url"
    var headersText: String = ""
    var quality: String = "320k"
    var scriptText: String = ""
    var enabled: Bool = true
    var platform: ThirdPartySourcePlatform = .all

    init() {}

    init(source: ThirdPartySource) {
        id = source.id
        name = source.name
        kind = source.kind
        template = source.template
        urlPath = source.urlPath
        quality = source.quality.isEmpty ? "320k" : source.quality
        scriptText = source.script ?? ""
        enabled = source.enabled
        if let code = source.headers["source"] {
            platform = ThirdPartySourcePlatform(code: code)
        }
        headersText = source.headers
            .filter { $0.key != "source" && $0.key != "quality" && $0.key != "br" }
            .sorted { $0.key < $1.key }
            .map { "\($0.key): \($0.value)" }
            .joined(separator: "\n")
    }

    func toSource() -> ThirdPartySource {
        var headers = Self.parseHeaders(headersText)
        if let code = platform.code {
            headers["source"] = code
        }
        headers["quality"] = quality.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "320k" : quality
        return ThirdPartySource(
            id: id,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? beansLocalized("未命名音源", "Untitled source") : name,
            kind: kind.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "keyword" : kind,
            template: template.trimmingCharacters(in: .whitespacesAndNewlines),
            urlPath: urlPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "url" : urlPath,
            headers: headers,
            quality: quality.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "320k" : quality,
            script: scriptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : scriptText,
            enabled: enabled
        )
    }

    private static func parseHeaders(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let separators: [Character] = [":", "="]
            if let separator = separators.first(where: { line.contains($0) }) {
                let pieces = line.split(separator: separator, maxSplits: 1, omittingEmptySubsequences: false)
                if pieces.count == 2 {
                    let key = pieces[0].trimmingCharacters(in: .whitespacesAndNewlines)
                    let value = pieces[1].trimmingCharacters(in: .whitespacesAndNewlines)
                    if !key.isEmpty, !value.isEmpty {
                        result[key] = value
                    }
                }
            }
        }
        return result
    }
}

private enum ThirdPartySourcePlatform: String, CaseIterable, Identifiable {
    case all
    case netease
    case qq
    case kugou
    case soda

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return beansLocalized("全部平台", "All Platforms")
        case .netease: return beansLocalized("网易云音乐", "NetEase Cloud Music")
        case .qq: return beansLocalized("QQ音乐", "QQ Music")
        case .kugou: return beansLocalized("酷狗音乐", "Kugou Music")
        case .soda: return beansLocalized("汽水音乐", "Soda Music")
        }
    }

    var code: String? {
        switch self {
        case .all: return nil
        case .netease: return "wy"
        case .qq: return "tx"
        case .kugou: return "kg"
        case .soda: return "qs"
        }
    }

    init(code: String) {
        switch code.lowercased() {
        case "wy", "netease", "cloud":
            self = .netease
        case "tx", "qq", "qqmusic":
            self = .qq
        case "kg", "kugou":
            self = .kugou
        case "qs", "sd", "soda":
            self = .soda
        default:
            self = .all
        }
    }
}

/// 脚本内容编辑器。脚本很大时（墨澜脚本约 731KB），TextEditor 若随外层 ScrollView
/// 展开到全文高度，打开瞬间要做全文排版，页面会卡住；打字时每次按键也都要重排。
/// 这里固定高度让它内部滚动，只排版可见部分；并且页面出现后再挂载文本，
/// 让编辑页先打开、脚本随后出现。改动实时写回草稿，保存时不会丢。
private struct ScriptContentEditor: View {
    @Binding var text: String
    @State private var localText: String = ""
    @State private var ready = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(beansLocalized("脚本内容", "Script Content"))
                .font(BeansFont.appFont(13, .semibold))
                .foregroundStyle(Color.beansLabel)
            ZStack(alignment: .topLeading) {
                if ready {
                    TextEditor(text: $localText)
                        .frame(height: 320)
                        .padding(8)
                        .background(Color.clear)
                        .modifier(ScrollContentBackgroundHidden())
                        .onChange(of: localText) { newValue in
                            text = newValue
                        }
                } else {
                    HStack(spacing: 8) {
                        ProgressView()
                            .scaleEffect(0.8)
                        Text(beansLocalized("正在加载脚本…", "Loading script…"))
                            .font(BeansFont.appFont(12))
                            .foregroundStyle(Color.beansComment)
                    }
                    .frame(height: 320, alignment: .topLeading)
                    .padding(8)
                }
                if ready && localText.isEmpty {
                    Text(beansLocalized("粘贴 LX / Baka 风格 JS 音源脚本", "Paste LX / Baka style JS source script"))
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment.opacity(0.85))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 16)
                }
            }
            .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous)) }
        }
        .task {
            guard !ready else { return }
            await Task.yield()
            localText = text
            ready = true
        }
    }
}

private struct SourceEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ThirdPartySourceDraft
    let onSave: (ThirdPartySourceDraft) -> Void

    init(draft: ThirdPartySourceDraft, onSave: @escaping (ThirdPartySourceDraft) -> Void) {
        _draft = State(initialValue: draft)
        self.onSave = onSave
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 14) {
                    editorCard
                }
                .padding(16)
                .frame(maxWidth: 860)
                .frame(maxWidth: .infinity)
            }
            .background(GlassBackdrop())
            .navigationTitle(beansLocalized("编辑音源", "Edit Source"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(beansLocalized("保存", "Save")) {
                        onSave(draft)
                        dismiss()
                    }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button(beansLocalized("取消", "Cancel")) { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private var editorCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField(beansLocalized("音源名称", "Source Name"), text: $draft.name)
                .font(BeansFont.appFont(14))
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous)) }

            TextField(beansLocalized("类型", "Type"), text: $draft.kind)
                .font(BeansFont.appFont(14))
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous)) }

            VStack(alignment: .leading, spacing: 6) {
                Text(beansLocalized("适用平台", "Platform"))
                    .font(BeansFont.appFont(13, .semibold))
                    .foregroundStyle(Color.beansLabel)
                Picker("", selection: $draft.platform) {
                    ForEach(ThirdPartySourcePlatform.allCases) { platform in
                        Text(platform.title).tag(platform)
                    }
                }
                .pickerStyle(.segmented)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(beansLocalized("音质", "Quality"))
                    .font(BeansFont.appFont(13, .semibold))
                    .foregroundStyle(Color.beansLabel)
                Picker("", selection: $draft.quality) {
                    Text("128k").tag("128k")
                    Text("192k").tag("192k")
                    Text("320k").tag("320k")
                    Text("FLAC").tag("flac")
                    Text("FLAC 24-bit").tag("flac24bit")
                    Text("Hi-Res").tag("hires")
                    Text("Master").tag("master")
                }
                .pickerStyle(.menu)
                .tint(Color.beansAmber)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !draft.kind.lowercased().contains("script") {
                TextField(beansLocalized("URL 模板", "URL Template"), text: $draft.template)
                    .font(BeansFont.appFont(14))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous)) }
            }

            if draft.kind.lowercased().contains("script") || !draft.scriptText.isEmpty {
                ScriptContentEditor(text: $draft.scriptText)
            }

            if !draft.kind.lowercased().contains("script") {
                TextField(beansLocalized("字段路径", "Value Path"), text: $draft.urlPath)
                    .font(BeansFont.appFont(14))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous)) }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(beansLocalized("请求头", "Headers"))
                    .font(BeansFont.appFont(13, .semibold))
                    .foregroundStyle(Color.beansLabel)
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $draft.headersText)
                        .frame(minHeight: 140)
                        .padding(8)
                        .background(Color.clear)
                        .modifier(ScrollContentBackgroundHidden())
                    if draft.headersText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(beansLocalized("每行一个 key: value", "One key: value per line"))
                            .font(BeansFont.appFont(12))
                            .foregroundStyle(Color.beansComment.opacity(0.85))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 16)
                    }
                }
                .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous)) }
            }

            Toggle(isOn: $draft.enabled) {
                Text(beansLocalized("启用", "Enabled"))
                    .font(BeansFont.appFont(14))
                    .foregroundStyle(Color.beansLabel)
            }
            .tint(Color.beansAmber)

        }
        .padding(16)
        .background {
            BeansGlass(shape: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .beansCardShadow(radius: 8, y: 3)
    }
}

private struct ScrollContentBackgroundHidden: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content.scrollContentBackground(.hidden)
        } else {
            content
        }
    }
}

private struct SourceDocumentPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: [.json, .plainText, .item],
            asCopy: true
        )
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let parent: SourceDocumentPicker
        init(_ parent: SourceDocumentPicker) { self.parent = parent }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else { return }
            parent.onPick(url)
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            parent.onCancel()
        }
    }
}
