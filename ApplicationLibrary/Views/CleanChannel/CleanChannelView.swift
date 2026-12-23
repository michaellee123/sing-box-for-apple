import Library
import SwiftUI
#if os(macOS)
    import AppKit
#elseif os(iOS)
    import UIKit
#endif

@MainActor
public struct CleanChannelView: View {
    @EnvironmentObject private var environments: ExtensionEnvironments
    @State private var policy = CleanChannelPolicy.empty
    @State private var relayCandidates: [String] = []
    @State private var isLoading = true
    @State private var isTesting = false
    @State private var testResult: NodeUnlockResult?
    @State private var testError: String?
    @State private var alert: AlertState?
    @State private var pendingImport: CleanChannelPolicy?
    @State private var portText = "443"
    @State private var copiedBanner = false
    @StateObject private var transfer = PolicyTransferModel<CleanChannelPolicy>(name: "纯净通道")

    public init() {}

    public var body: some View {
        Group {
            if isLoading {
                FormView {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                                .controlSize(.small)
                            Text("正在读取纯净通道配置…")
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                        .padding(.vertical, 12)
                    }
                }
            } else if environments.remoteServer != nil {
                FormView {
                    Section {
                        Text("纯净通道只作用于本机隧道。当前正在查看远程设备，返回本机后再修改。")
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                form
            }
        }
        .navigationTitle("纯净通道")
        .toolbar {
            ToolbarItemGroup(placement: .automatic) {
                if environments.remoteServer == nil {
                    PolicyTransferButtons(transfer, current: { policy })
                }
                HelpButton(Self.helpTopics)
            }
        }
        .policyTransferPanels(transfer)
        .onAppear {
            transfer.onImport = { pendingImport = $0 }
            transfer.onError = { alert = AlertState(errorMessage: $0) }
        }
        .alert($alert)
        .alert(
            "导入纯净通道配置",
            isPresented: Binding(
                get: { pendingImport != nil },
                set: { if !$0 { pendingImport = nil } }
            ),
            presenting: pendingImport
        ) { imported in
            Button("替换", role: .destructive) {
                policy = imported
                portText = String(imported.serverPort)
                commit()
            }
            Button("取消", role: .cancel) {
                pendingImport = nil
            }
        } message: { _ in
            Text("将用文件中的配置替换当前纯净通道设置。")
        }
        .task {
            let loaded = await CleanChannelStore.current()
            policy = loaded
            portText = String(loaded.serverPort)
            await loadRelayCandidates()
            isLoading = false
        }
        .onReceive(environments.profileUpdate) { _ in
            Task { await loadRelayCandidates() }
        }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private var form: some View {
        FormView {
            statusAndModeSection
            selfTestSection
            serverConfigSection
            targetServicesSection
        }
    }

    private var statusAndModeSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { policy.enabled },
                set: { newValue in
                    policy.enabled = newValue
                    commit()
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("启用纯净 IP 专属通道")
                    Text(policy.isConfigured
                        ? "当前目标：\(policy.server):\(policy.serverPort)（\(policy.dialMode.shortTitle)）"
                        : "请先在下方填写服务器信息或粘贴分享链接")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            ForEach(CleanChannelDialMode.allCases) { mode in
                Button {
                    if policy.dialMode != mode {
                        policy.dialMode = mode
                        testResult = nil
                        testError = nil
                        commit()
                    }
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: policy.dialMode == mode ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(policy.dialMode == mode ? Color.accentColor : Color.secondary)
                            .padding(.top, 2)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(mode.title)
                                .foregroundStyle(.primary)
                            Text(mode.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if policy.dialMode == .relay {
                Picker("中转出站节点", selection: Binding(
                    get: { policy.relayOutboundTag },
                    set: { newValue in
                        policy.relayOutboundTag = newValue
                        commit()
                    }
                )) {
                    Text("自动跟随当前订阅主代理").tag("")
                    ForEach(relayCandidates, id: \.self) { tag in
                        Text(tag).tag(tag)
                    }
                }
            } else {
                Toggle(isOn: Binding(
                    get: { policy.takeoverAllOnDirect },
                    set: { newValue in
                        policy.takeoverAllOnDirect = newValue
                        commit()
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("直连应急时接管全部海外流量")
                        Text("开启后，若订阅全部故障，除国内与局域网直连外的所有海外流量都会临时走此纯净通道。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("通道状态与连接方式")
        }
    }

    private var selfTestSection: some View {
        Section {
            HStack(spacing: 10) {
                Button {
                    Task { await runSelfTest() }
                } label: {
                    HStack(spacing: 6) {
                        if isTesting {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "checkmark.shield")
                        }
                        Text(isTesting
                            ? "正在通过\(policy.dialMode.shortTitle)检测 Gemini & Antigravity…"
                            : "立即检测通道可用性（Gemini & Antigravity）")
                    }
                }
                .disabled(isTesting || !policy.isConfigured)
                Spacer()
            }

            if let testError {
                Text(testError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            if let result = testResult {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) {
                        Text(result.outboundType)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if !result.regionDisplay.isEmpty {
                            Text(result.regionDisplay)
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                        }
                        if let ms = result.latencyMs {
                            Text("\(ms) ms")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }

                    HStack(spacing: 10) {
                        serviceBadge(title: "Gemini", status: result.geminiStatus)
                        serviceBadge(title: "Antigravity", status: result.antigravityStatus)
                        Spacer()
                    }

                    if !result.detailMessage.isEmpty {
                        Text(result.detailMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
        } header: {
            Text("实时连通性与解锁检测")
        }
    }

    private var serverConfigSection: some View {
        Section {
            HStack(spacing: 10) {
                Button {
                    importFromClipboard()
                } label: {
                    Label("从剪贴板导入分享链接", systemImage: "doc.on.clipboard")
                }

                Button {
                    copyShareURI()
                } label: {
                    Label(copiedBanner ? "已复制链接" : "复制分享链接", systemImage: copiedBanner ? "checkmark" : "square.on.doc")
                }
                .disabled(!policy.isConfigured)
                Spacer()
            }

            labeledField("通道名称", text: Binding(
                get: { policy.name },
                set: { policy.name = $0; commit() }
            ), placeholder: "Google Cloud 纯净通道")

            Picker("协议类型", selection: Binding(
                get: { policy.protocolType },
                set: { policy.protocolType = $0; commit() }
            )) {
                ForEach(CleanChannelProtocol.allCases) { proto in
                    Text(proto.title).tag(proto)
                }
            }

            labeledField("服务器地址", text: Binding(
                get: { policy.server },
                set: { policy.server = $0.trimmingCharacters(in: .whitespacesAndNewlines); commit() }
            ), placeholder: "例如 34.82.x.x")

            labeledField("端口", text: Binding(
                get: { portText },
                set: { newValue in
                    portText = newValue
                    if let port = Int(newValue.trimmingCharacters(in: .whitespacesAndNewlines)),
                       port > 0, port <= 65535
                    {
                        policy.serverPort = port
                        commit()
                    }
                }
            ), placeholder: "443")

            if policy.protocolType == .socks5 {
                labeledField("用户名（可选）", text: Binding(
                    get: { policy.username },
                    set: { policy.username = $0; commit() }
                ), placeholder: "留空则无认证")
            }

            if policy.protocolType == .shadowsocks {
                labeledField("加密方式", text: Binding(
                    get: { policy.shadowsocksMethod },
                    set: { policy.shadowsocksMethod = $0; commit() }
                ), placeholder: "2022-blake3-aes-128-gcm")
            }

            labeledField(
                policy.protocolType == .vlessReality ? "UUID" : "密码",
                text: Binding(
                    get: { policy.uuid },
                    set: { policy.uuid = $0.trimmingCharacters(in: .whitespacesAndNewlines); commit() }
                ),
                placeholder: policy.protocolType == .vlessReality ? "xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx" : "输入密码"
            )

            if policy.protocolType == .vlessReality {
                labeledField("Flow", text: Binding(
                    get: { policy.flow },
                    set: { policy.flow = $0.trimmingCharacters(in: .whitespacesAndNewlines); commit() }
                ), placeholder: "xtls-rprx-vision")

                labeledField("伪装 SNI", text: Binding(
                    get: { policy.sni },
                    set: { policy.sni = $0.trimmingCharacters(in: .whitespacesAndNewlines); commit() }
                ), placeholder: "www.microsoft.com")

                labeledField("Reality Public Key", text: Binding(
                    get: { policy.realityPublicKey },
                    set: { policy.realityPublicKey = $0.trimmingCharacters(in: .whitespacesAndNewlines); commit() }
                ), placeholder: "粘贴公钥 pbk")

                labeledField("Reality Short ID", text: Binding(
                    get: { policy.realityShortID },
                    set: { policy.realityShortID = $0.trimmingCharacters(in: .whitespacesAndNewlines); commit() }
                ), placeholder: "十六进制 sid")

                labeledField("uTLS 指纹", text: Binding(
                    get: { policy.utlsFingerprint },
                    set: { policy.utlsFingerprint = $0.trimmingCharacters(in: .whitespacesAndNewlines); commit() }
                ), placeholder: "chrome")
            } else if policy.protocolType == .trojanTLS {
                labeledField("SNI", text: Binding(
                    get: { policy.sni },
                    set: { policy.sni = $0.trimmingCharacters(in: .whitespacesAndNewlines); commit() }
                ), placeholder: "留空默认同服务器地址")
            }
        } header: {
            Text("独立服务器配置（不随订阅更新被覆盖）")
        }
    }

    @ViewBuilder
    private var targetServicesSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { policy.useGeminiPreset },
                set: { policy.useGeminiPreset = $0; commit() }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Gemini & Google AI 全家桶")
                    Text("自动接管 gemini.google.com、aistudio.google.com、generativelanguage.googleapis.com、notebooklm.google.com 等（含独立纯净 DNS）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Toggle(isOn: Binding(
                get: { policy.useAntigravityPreset },
                set: { policy.useAntigravityPreset = $0; commit() }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Antigravity 云端服务域名")
                    Text("自动接管 antigravity.google、cloudcode-pa.googleapis.com、codeassist-pa.googleapis.com 等")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            #if os(macOS)
                Toggle(isOn: Binding(
                    get: { policy.routeAntigravityApp },
                    set: { policy.routeAntigravityApp = $0; commit() }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("接管本机 Antigravity 客户端进程")
                        Text("自动匹配 /Applications/Antigravity.app 及其辅助进程（局域网与本机回环流量自动保持直连）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            #endif
        } header: {
            Text("专属纯净 IP 接管范围")
        }

        PatternSection(
            title: "自定义走纯净通道的域名",
            values: $policy.customDomains,
            placeholder: "例如 chatgpt.com, claude.ai（逗号或换行分隔）",
            normalize: { RoutePatternParser.normalizeDomain($0) },
            onCommit: commit
        )

        #if os(macOS)
            PatternSection(
                title: "自定义走纯净通道的应用",
                values: $policy.customApps,
                placeholder: "手工添加进程名",
                offersRunningApps: true,
                onCommit: commit
            )
        #endif
    }

    private func labeledField(_ label: String, text: Binding<String>, placeholder: String) -> some View {
        HStack(spacing: 12) {
            Text(label)
                .frame(width: 120, alignment: .leading)
            TextField(placeholder, text: text)
                .visibleTextField()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                #endif
        }
    }

    private func serviceBadge(title: String, status: ServiceUnlockStatus) -> some View {
        let color: Color
        switch status {
        case .available:
            color = .green
        case .unsupportedRegion, .riskBlocked:
            color = .orange
        case .unreachable:
            color = .red
        case .pending, .testing:
            color = .secondary
        }
        return HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text("\(title)：\(status.label)")
                .font(.caption.weight(.medium))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(color.opacity(0.12), in: Capsule())
    }

    private func loadRelayCandidates() async {
        let profileID = await SharedPreferences.selectedProfileID.get()
        guard let profile = try? await ProfileManager.get(profileID),
              let config = try? await profile.readAsync()
        else {
            relayCandidates = []
            return
        }
        let smartPolicy = await SmartGroupStore.policy(for: profile.mustID)
        relayCandidates = ProfileConfigPatcher.relayCandidateTags(
            in: config,
            policy: smartPolicy.hasRoutingEffect ? smartPolicy : nil
        )
    }

    private func runSelfTest() async {
        isTesting = true
        testError = nil
        testResult = nil
        defer { isTesting = false }

        do {
            let profileID = await SharedPreferences.selectedProfileID.get()
            let profile = try? await ProfileManager.get(profileID)
            let config = try? await profile?.readAsync()
            let smartPolicy: ProfileSmartPolicy?
            if let profile {
                smartPolicy = await SmartGroupStore.policy(for: profile.mustID)
            } else {
                smartPolicy = nil
            }
            let liveSelected = Dictionary(
                (environments.commandClient.groups ?? []).compactMap { group -> (String, String)? in
                    let selected = group.selected.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !group.tag.isEmpty, !selected.isEmpty else { return nil }
                    return (group.tag, selected)
                },
                uniquingKeysWith: { _, latest in latest }
            )
            let result = try await NodeUnlockChecker.checkCleanChannel(
                policy: policy,
                profileConfigContent: config,
                smartPolicy: smartPolicy,
                liveSelectedByGroup: liveSelected
            )
            testResult = result
        } catch {
            testError = error.localizedDescription
        }
    }

    private func importFromClipboard() {
        #if os(macOS)
            let raw = NSPasteboard.general.string(forType: .string) ?? ""
        #elseif os(iOS)
            let raw = UIPasteboard.general.string ?? ""
        #else
            let raw = ""
        #endif
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            alert = AlertState(errorMessage: "剪贴板为空，请先复制 vless://、trojan:// 或 socks5:// 分享链接。")
            return
        }
        guard let parsed = policy.applyingShareURI(raw) else {
            alert = AlertState(errorMessage: "无法解析剪贴板中的链接，支持 vless://（Reality）、trojan:// 或 socks5://。")
            return
        }
        policy = parsed
        portText = String(parsed.serverPort)
        testResult = nil
        testError = nil
        commit()
    }

    private func copyShareURI() {
        guard let uri = policy.toShareURI() else { return }
        #if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(uri, forType: .string)
        #elseif os(iOS)
            UIPasteboard.general.string = uri
        #endif
        copiedBanner = true
        Task {
            try? await Task.sleep(nanoseconds: 2 * NSEC_PER_SEC)
            copiedBanner = false
        }
    }

    private func commit() {
        let snapshot = policy
        Task {
            await CleanChannelStore.save(snapshot)
            await TunnelPolicyReloader.reloadIfConnected(environments)
        }
    }

    private static let helpTopics: [HelpTopic] = [
        HelpTopic("为什么用链式中转", "默认情况下，本机先通过订阅节点连接到你的 Google Cloud 专属服务器，再由纯净美国 IP 访问 Gemini 和 Antigravity。既避免本机直连暴露，又能利用机场中转线路降低跨境丢包，同时全程 VLESS + Reality 端到端加密。"),
        HelpTopic("直连应急模式", "如果订阅节点全部失效，可在此手动切换为「直连通道（节点故障应急）」，本机将以 VLESS + Reality 直接连接专属 VPS，保证 Gemini、Antigravity（及可选的全局海外流量）不断联。"),
        HelpTopic("独立保存与优先级", "纯净通道保存在 SFM 独立配置库中，不会随订阅更新或切换丢失。命中规则的优先级高于智能分组、白名单和订阅默认规则，仅次于强制放行与局域网直连，且配备独立的美国纯净 DoH 解析防 DNS 泄露。"),
    ]
}
