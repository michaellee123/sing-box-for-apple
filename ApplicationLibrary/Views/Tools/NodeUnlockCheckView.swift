import Library
import SwiftUI
#if os(macOS)
    import AppKit
#elseif os(iOS)
    import UIKit
#endif

@MainActor
public struct NodeUnlockCheckView: View {
    private enum FilterMode: String, CaseIterable, Identifiable {
        case all = "全部"
        case both = "双可用"
        case gemini = "Gemini"
        case antigravity = "Antigravity"
        case unavailable = "不可用"

        var id: String { rawValue }
    }

    private enum SaveGroupTarget {
        case both
        case gemini
        case antigravity

        var defaultName: String {
            switch self {
            case .both:
                return "AI 双可用"
            case .gemini:
                return "Gemini 可用"
            case .antigravity:
                return "Antigravity 可用"
            }
        }
    }

    @EnvironmentObject private var environments: ExtensionEnvironments
    private let requestedProfileID: Int64?
    private let requestedProfileName: String?

    @State private var profiles: [ProfilePreview] = []
    @State private var selectedProfileID: Int64 = -1
    @State private var currentProfileName = ""
    @State private var currentConfigContent = ""
    @State private var results: [NodeUnlockResult] = []
    @State private var isLoading = true
    @State private var isRunning = false
    @State private var filterMode: FilterMode = .all
    @State private var searchQuery = ""
    @State private var alert: AlertState?
    @State private var statusBanner: String?
    @State private var checkTask: Task<Void, Never>?

    public init(profileID: Int64? = nil, profileName: String? = nil) {
        requestedProfileID = profileID
        requestedProfileName = profileName
    }

    public var body: some View {
        Group {
            if isLoading {
                FormView {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                                .controlSize(.small)
                            Text("正在读取订阅节点…")
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                        .padding(.vertical, 12)
                    }
                }
            } else if selectedProfileID <= 0 {
                FormView {
                    Section {
                        Text("还没有可用的订阅配置，请先在仪表里添加或选择一个配置。")
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                contentForm
            }
        }
        .navigationTitle(currentProfileName.isEmpty ? "Gemini & Antigravity 检测" : "\(currentProfileName) · AI 检测")
        .toolbar {
            ToolbarItem(placement: .automatic) {
                HelpButton(Self.helpTopics)
            }
        }
        .alert($alert)
        .task {
            await loadInitial()
        }
        .onDisappear {
            cancelCheck()
        }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private var contentForm: some View {
        FormView {
            if requestedProfileID == nil, profiles.count > 1 {
                Section {
                    Picker("订阅配置", selection: $selectedProfileID) {
                        ForEach(profiles, id: \.id) { item in
                            Text(item.name).tag(item.id)
                        }
                    }
                    .disabled(isRunning)
                    .onChangeCompat(of: selectedProfileID) { newID in
                        Task {
                            await loadProfile(id: newID)
                        }
                    }
                }
            }

            summaryAndControlsSection

            if let statusBanner, !statusBanner.isEmpty {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(statusBanner)
                            .font(.callout)
                        Spacer()
                        Button("关闭") {
                            self.statusBanner = nil
                        }
                        .font(.caption)
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                    }
                }
            }

            nodesSection
        }
    }

    private var summaryAndControlsSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    if isRunning {
                        Button(role: .destructive) {
                            cancelCheck()
                        } label: {
                            Label("停止检测", systemImage: "stop.fill")
                        }
                        #if os(macOS)
                        .buttonStyle(.borderedProminent)
                        #endif
                    } else {
                        Button {
                            startCheck(targetTags: nil)
                        } label: {
                            Label(hasFinishedAny ? "重新检测全部节点" : "一键检测全部节点", systemImage: "sparkles")
                        }
                        .disabled(results.isEmpty)
                        #if os(macOS)
                        .buttonStyle(.borderedProminent)
                        #endif
                    }

                    if !isRunning, hasAnyAvailable {
                        Menu {
                            if !bothAvailableTags.isEmpty {
                                Button("保存「AI 双可用」智能分组 (\(bothAvailableTags.count))") {
                                    saveSmartGroup(target: .both, tags: bothAvailableTags)
                                }
                            }
                            if !geminiAvailableTags.isEmpty {
                                Button("保存「Gemini 可用」智能分组 (\(geminiAvailableTags.count))") {
                                    saveSmartGroup(target: .gemini, tags: geminiAvailableTags)
                                }
                            }
                            if !antigravityAvailableTags.isEmpty {
                                Button("保存「Antigravity 可用」智能分组 (\(antigravityAvailableTags.count))") {
                                    saveSmartGroup(target: .antigravity, tags: antigravityAvailableTags)
                                }
                            }
                            #if !os(tvOS)
                                Divider()
                                if !bothAvailableTags.isEmpty {
                                    Button("复制双可用节点名称") {
                                        copyNodeNames(bothAvailableTags, label: "双可用")
                                    }
                                }
                                if !geminiAvailableTags.isEmpty {
                                    Button("复制 Gemini 可用节点名称") {
                                        copyNodeNames(geminiAvailableTags, label: "Gemini 可用")
                                    }
                                }
                                if !antigravityAvailableTags.isEmpty {
                                    Button("复制 Antigravity 可用节点名称") {
                                        copyNodeNames(antigravityAvailableTags, label: "Antigravity 可用")
                                    }
                                }
                            #endif
                        } label: {
                            Label("操作可用节点", systemImage: "rectangle.3.group.badge.plus")
                        }
                    }

                    Spacer()

                    if isRunning {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text("已检测 \(completedCount) / \(results.count)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text("共 \(results.count) 个节点")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                if isRunning, !results.isEmpty {
                    ProgressView(value: Double(completedCount), total: Double(results.count))
                }

                HStack(spacing: 8) {
                    statChip(title: "双可用", count: bothAvailableTags.count, tint: .green)
                    statChip(title: "Gemini", count: geminiAvailableTags.count, tint: .blue)
                    statChip(title: "Antigravity", count: antigravityAvailableTags.count, tint: .purple)
                    statChip(title: "不可用", count: unavailableCount, tint: .secondary)
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("检测概览")
        } footer: {
            Text("检测通过隔离的本地内核直连各节点，不会改动当前连接状态或切换正在使用的节点。")
        }
    }

    private var nodesSection: some View {
        Section {
            if results.isEmpty {
                Text("当前配置里还没有可检测的代理节点。")
                    .foregroundStyle(.secondary)
            } else {
                Picker("筛选结果", selection: $filterMode) {
                    ForEach(FilterMode.allCases) { mode in
                        Text(filterLabel(mode)).tag(mode)
                    }
                }
                #if !os(tvOS)
                .pickerStyle(.segmented)
                #endif

                TextField("筛选节点名称或地区", text: $searchQuery)
                    .visibleTextField()
                #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                #endif

                if visibleResults.isEmpty {
                    Text("没有符合当前筛选条件的节点。")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(visibleResults) { item in
                        nodeRow(item)
                    }
                }
            }
        } header: {
            Text("节点列表")
        }
    }

    private func nodeRow(_ item: NodeUnlockResult) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(item.tag)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    #if !os(tvOS)
                        .textSelection(.enabled)
                    #endif
                    if !item.outboundType.isEmpty {
                        Text(item.outboundType)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 6) {
                    if !item.regionDisplay.isEmpty {
                        regionBadge(item)
                    }
                    if !item.detailMessage.isEmpty {
                        Text(item.detailMessage)
                            .font(.caption)
                            .foregroundStyle(item.isSentToChina ? .orange : .secondary)
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 8)

            if let latency = item.latencyMs {
                Text("\(latency)ms")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(Color.urlTestDelay(UInt16(min(latency, Int(UInt16.max)))))
            }

            serviceBadge(name: "Gemini", status: item.geminiStatus)
            serviceBadge(name: "Antigravity", status: item.antigravityStatus)

            Button {
                startCheck(targetTags: [item.tag])
            } label: {
                if item.geminiStatus == .testing || item.antigravityStatus == .testing {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 24, height: 24)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .disabled(isRunning)
            .help("单独重测此节点")
        }
        .padding(.vertical, 2)
    }

    private func statChip(title: String, count: Int, tint: Color) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("\(count)")
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(count > 0 ? tint : .secondary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(tint.opacity(0.12), in: Capsule())
    }

    private func regionBadge(_ item: NodeUnlockResult) -> some View {
        let tint: Color = item.isSentToChina ? .orange : .secondary
        return Text(item.regionDisplay)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(0.15), in: Capsule())
            .foregroundStyle(tint)
    }

    private func serviceBadge(name: String, status: ServiceUnlockStatus) -> some View {
        let tint: Color
        let suffix: String
        switch status {
        case .pending:
            tint = .secondary
            suffix = "—"
        case .testing:
            tint = .secondary
            suffix = "…"
        case .available:
            tint = .green
            suffix = "✓"
        case .unsupportedRegion:
            tint = .orange
            suffix = "地区受限"
        case .riskBlocked:
            tint = .yellow
            suffix = "风控"
        case .unreachable:
            tint = .red
            suffix = "失败"
        }
        return Text("\(name) \(suffix)")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(tint.opacity(0.16), in: Capsule())
            .foregroundStyle(tint)
    }

    // MARK: - Computed Properties

    private var completedCount: Int {
        results.filter {
            $0.geminiStatus != .pending && $0.geminiStatus != .testing &&
                $0.antigravityStatus != .pending && $0.antigravityStatus != .testing
        }.count
    }

    private var hasFinishedAny: Bool {
        completedCount > 0
    }

    private var bothAvailableTags: [String] {
        results.filter(\.bothAvailable).map(\.tag)
    }

    private var geminiAvailableTags: [String] {
        results.filter { $0.geminiStatus == .available }.map(\.tag)
    }

    private var antigravityAvailableTags: [String] {
        results.filter { $0.antigravityStatus == .available }.map(\.tag)
    }

    private var hasAnyAvailable: Bool {
        !geminiAvailableTags.isEmpty || !antigravityAvailableTags.isEmpty
    }

    private var unavailableCount: Int {
        results.filter {
            $0.geminiStatus != .pending && $0.geminiStatus != .testing &&
                $0.geminiStatus != .available && $0.antigravityStatus != .available
        }.count
    }

    private var visibleResults: [NodeUnlockResult] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return results.filter { item in
            let matchesFilter: Bool
            switch filterMode {
            case .all:
                matchesFilter = true
            case .both:
                matchesFilter = item.bothAvailable
            case .gemini:
                matchesFilter = item.geminiStatus == .available
            case .antigravity:
                matchesFilter = item.antigravityStatus == .available
            case .unavailable:
                matchesFilter = item.geminiStatus != .pending && item.geminiStatus != .testing &&
                    item.geminiStatus != .available && item.antigravityStatus != .available
            }
            guard matchesFilter else { return false }
            guard !query.isEmpty else { return true }
            return item.tag.localizedCaseInsensitiveContains(query)
                || item.regionDisplay.localizedCaseInsensitiveContains(query)
                || item.detailMessage.localizedCaseInsensitiveContains(query)
        }
    }

    private func filterLabel(_ mode: FilterMode) -> String {
        switch mode {
        case .all:
            return "全部 (\(results.count))"
        case .both:
            return "双可用 (\(bothAvailableTags.count))"
        case .gemini:
            return "Gemini (\(geminiAvailableTags.count))"
        case .antigravity:
            return "Antigravity (\(antigravityAvailableTags.count))"
        case .unavailable:
            return "不可用 (\(unavailableCount))"
        }
    }

    // MARK: - Actions

    private func loadInitial() async {
        do {
            let list = try await ProfileManager.list()
            profiles = list.map { ProfilePreview($0) }
        } catch {
            profiles = []
        }

        let targetID: Int64
        if let requestedProfileID, requestedProfileID > 0 {
            targetID = requestedProfileID
        } else {
            let saved = await SharedPreferences.selectedProfileID.get()
            if saved > 0, profiles.contains(where: { $0.id == saved }) {
                targetID = saved
            } else {
                targetID = profiles.first?.id ?? -1
            }
        }

        selectedProfileID = targetID
        await loadProfile(id: targetID)
        isLoading = false
    }

    private func loadProfile(id: Int64) async {
        cancelCheck()
        statusBanner = nil
        guard id > 0, let profile = try? await ProfileManager.get(id) else {
            currentProfileName = ""
            currentConfigContent = ""
            results = []
            return
        }
        currentProfileName = requestedProfileName ?? profile.name
        do {
            let content = try await profile.readAsync()
            currentConfigContent = content
            results = NodeUnlockChecker.initialResults(for: content)
        } catch {
            currentConfigContent = ""
            results = []
            alert = AlertState(action: "读取订阅配置", error: error)
        }
    }

    private func startCheck(targetTags: [String]?) {
        guard !isRunning, !currentConfigContent.isEmpty else { return }
        statusBanner = nil
        isRunning = true

        if targetTags == nil {
            for index in results.indices {
                results[index].geminiStatus = .pending
                results[index].antigravityStatus = .pending
                results[index].regionCode = ""
                results[index].regionName = ""
                results[index].latencyMs = nil
                results[index].detailMessage = ""
            }
        } else if let targetTags {
            let set = Set(targetTags)
            for index in results.indices where set.contains(results[index].tag) {
                results[index].geminiStatus = .testing
                results[index].antigravityStatus = .testing
                results[index].detailMessage = ""
            }
        }

        let configSnapshot = currentConfigContent
        checkTask = Task {
            do {
                try await NodeUnlockChecker.checkNodes(
                    configContent: configSnapshot,
                    targetTags: targetTags
                ) { updated in
                    Task { @MainActor in
                        if let index = results.firstIndex(where: { $0.tag == updated.tag }) {
                            results[index] = updated
                        }
                    }
                }
            } catch is CancellationError {
                // User cancelled
            } catch {
                await MainActor.run {
                    alert = AlertState(action: "检测订阅节点", error: error)
                }
            }
            await MainActor.run {
                for index in results.indices {
                    if results[index].geminiStatus == .testing {
                        results[index].geminiStatus = .pending
                    }
                    if results[index].antigravityStatus == .testing {
                        results[index].antigravityStatus = .pending
                    }
                }
                isRunning = false
                checkTask = nil
            }
        }
    }

    private func cancelCheck() {
        checkTask?.cancel()
        checkTask = nil
        isRunning = false
    }

    private func saveSmartGroup(target: SaveGroupTarget, tags: [String]) {
        guard selectedProfileID > 0, !tags.isEmpty else { return }
        let profileID = selectedProfileID
        let groupName = target.defaultName
        let rules = tags.map { NodeMatchRule(kind: .exact, pattern: $0) }
        Task {
            var policy = await SmartGroupStore.policy(for: profileID)
            if let existingIndex = policy.groups.firstIndex(where: { $0.name == groupName }) {
                policy.groups[existingIndex].rules = rules
                policy.groups[existingIndex].mode = .auto
            } else {
                let newGroup = SmartGroup(
                    name: groupName,
                    mode: .auto,
                    isDefault: false,
                    rules: rules
                )
                policy.groups.insert(newGroup, at: 0)
            }
            await SmartGroupStore.save(policy)
            await TunnelPolicyReloader.reloadIfConnected(environments)
            await MainActor.run {
                statusBanner = "已保存智能分组「\(groupName)」，包含 \(tags.count) 个节点。"
            }
        }
    }

    #if !os(tvOS)
        private func copyNodeNames(_ tags: [String], label: String) {
            let text = tags.joined(separator: "\n")
            #if os(macOS)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            #elseif os(iOS)
                UIPasteboard.general.string = text
            #endif
            statusBanner = "已复制 \(tags.count) 个\(label)节点名称到剪贴板。"
        }
    #endif

    private static let helpTopics: [HelpTopic] = [
        HelpTopic("Gemini 检测原理", "依次探测 AI Studio 跳转地址与 Gemini 网页地区的服务端功能标记，并校验 Google 内部识别的出口国家/地区。"),
        HelpTopic("Antigravity 检测原理", "探测 Antigravity 核心后端接口（cloudcode-pa.googleapis.com）和官网连通性，并按官方地区名单校验 Google 内部归属地。香港与澳门地区支持 Antigravity，但暂不支持 Gemini。"),
        HelpTopic("防「送中」识别", "即使节点标注海外地区，若 Google 内部 IP 库将其归属为中国大陆（CN），也会明确标记「送中」并判定为地区受限。"),
        HelpTopic("账号归属地提醒", "除代理出口 IP 地区外，你的 Google 账号服务条款归属地也需位于支持地区内，才能正常登录使用。"),
    ]
}
