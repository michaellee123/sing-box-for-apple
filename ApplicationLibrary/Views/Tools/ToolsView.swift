import Library
import NetworkExtension
import SwiftUI

@MainActor
public struct ToolsView: View {
    @EnvironmentObject private var environments: ExtensionEnvironments
    @EnvironmentObject private var peerStore: TailscaleSSHPeerStore
    @EnvironmentObject private var tailscaleViewModel: TailscaleStatusViewModel
    @StateObject private var viewModel = SettingViewModel()
    @StateObject private var usbipViewModel = USBIPStatusViewModel()
    @StateObject private var openConnectViewModel = OpenConnectStatusViewModel()
    @StateObject private var openVPNViewModel = OpenVPNStatusViewModel()
    #if os(macOS)
        @StateObject private var usbipProviderViewModel = USBIPProviderViewModel()
    #endif
    #if os(iOS)
        @State private var showCrashReportList = false
        @State private var showOOMReportList = false
        @State private var showPowerReportList = false
        @State private var remoteServers: [RemoteServer] = []
        @Environment(\.remoteControlInToolbar) private var remoteControlInToolbar
    #endif
    #if !os(tvOS)
        @EnvironmentObject private var sendManager: TaildropSendManager
        @State private var sshPromptPeer: TailscalePeerData?
        @State private var sshPromptEndpointTag: String = ""
        @State private var sshPresentedSession: TailscaleSSHPresentedSession?
        @State private var pendingSSHSession: TailscaleSSHPresentedSession?
        @State private var taildropEndpointTag: String?
    #endif

    public init() {}

    public var body: some View {
        FormView {
            if !tailscaleViewModel.endpoints.isEmpty || !openConnectViewModel.endpoints.isEmpty || !openVPNViewModel.endpoints.isEmpty {
                Section("Endpoints") {
                    ForEach(tailscaleViewModel.endpoints) { endpoint in
                        FormNavigationLink {
                            TailscaleEndpointView(viewModel: tailscaleViewModel, endpointTag: endpoint.endpointTag)
                        } label: {
                            HStack {
                                Group {
                                    if tailscaleViewModel.endpoints.count == 1 {
                                        Label("Tailscale", systemImage: "point.3.filled.connected.trianglepath.dotted")
                                    } else {
                                        Label("Tailscale: \(endpoint.endpointTag)", systemImage: "point.3.filled.connected.trianglepath.dotted")
                                    }
                                }
                                #if !os(tvOS)
                                    if sendManager.hasFailedSessions(endpointTag: endpoint.endpointTag) {
                                        Spacer()
                                        Image(systemName: "exclamationmark.circle.fill")
                                            .foregroundStyle(.red)
                                    }
                                #endif
                            }
                            #if !os(tvOS)
                            .badge(sendManager.hasFailedSessions(endpointTag: endpoint.endpointTag) ? 0 : Int(endpoint.unreadFileCount))
                            #endif
                        }
                        #if !os(tvOS)
                        .contextMenu {
                            let sshPeers = sshAvailablePeers
                            if sshPeers.count == 1 {
                                Button {
                                    handleSSH(sshPeers[0])
                                } label: {
                                    Label("Connect via SSH", systemImage: "terminal")
                                }
                            } else if sshPeers.count > 1 {
                                Section("Connect via SSH") {
                                    ForEach(sshPeers) { info in
                                        Button(info.peer.displayName) {
                                            handleSSH(info)
                                        }
                                    }
                                }
                            }
                        }
                        #endif
                    }
                    ForEach(openConnectViewModel.endpoints) { endpoint in
                        FormNavigationLink {
                            OpenConnectEndpointView(viewModel: openConnectViewModel, endpointTag: endpoint.endpointTag)
                        } label: {
                            if openConnectViewModel.endpoints.count == 1 {
                                Label("OpenConnect", systemImage: "network.badge.shield.half.filled")
                            } else {
                                Label("OpenConnect: \(endpoint.endpointTag)", systemImage: "network.badge.shield.half.filled")
                            }
                        }
                    }
                    ForEach(openVPNViewModel.endpoints) { endpoint in
                        FormNavigationLink {
                            OpenVPNEndpointView(viewModel: openVPNViewModel, endpointTag: endpoint.endpointTag)
                        } label: {
                            if openVPNViewModel.endpoints.count == 1 {
                                Label("OpenVPN", systemImage: "network.badge.shield.half.filled")
                            } else {
                                Label("OpenVPN: \(endpoint.endpointTag)", systemImage: "network.badge.shield.half.filled")
                            }
                        }
                    }
                }
            }

            if !usbipViewModel.servers.isEmpty {
                Section("Services") {
                    ForEach(usbipViewModel.servers) { server in
                        FormNavigationLink {
                            #if os(macOS)
                                USBIPServerView(viewModel: usbipViewModel, serverTag: server.serverTag)
                                    .environmentObject(usbipProviderViewModel)
                            #else
                                USBIPServerView(viewModel: usbipViewModel, serverTag: server.serverTag)
                            #endif
                        } label: {
                            if usbipViewModel.servers.count == 1 {
                                Label("USB/IP", systemImage: "externaldrive.connected.to.line.below")
                            } else {
                                Label("USB/IP: \(server.serverTag)", systemImage: "externaldrive.connected.to.line.below")
                            }
                        }
                    }
                }
            }

            Section("Network") {
                FormNavigationLink {
                    NodeUnlockCheckView()
                } label: {
                    Label("Gemini & Antigravity 检测", systemImage: "sparkles")
                }
                FormNavigationLink {
                    NetworkQualityView()
                } label: {
                    Label("Network Quality", systemImage: "network")
                }
                FormNavigationLink {
                    STUNTestView()
                } label: {
                    Label("STUN Test", systemImage: "arrow.triangle.swap")
                }
            }

            // Crash/OOM reports and device checks read the local device, which the
            // remote control API does not reach.
            if environments.remoteServer == nil {
                Section("Debug") {
                    #if os(iOS)
                        NavigationLink(isActive: $showCrashReportList) {
                            CrashReportListView()
                        } label: {
                            Label("Crash Report", systemImage: "ladybug.fill")
                                .badge(environments.crashReportManager.unreadCount)
                        }
                        .onReceive(NotificationCenter.default.publisher(for: .reportReceived)) { notification in
                            Task {
                                try? await Task.sleep(nanoseconds: NSEC_PER_MSEC * 300)
                                if let reportType = notification.object as? ReportType {
                                    switch reportType {
                                    case .crash:
                                        showCrashReportList = true
                                    case .oom:
                                        showOOMReportList = true
                                    case .power:
                                        showPowerReportList = true
                                    }
                                }
                            }
                        }
                        NavigationLink(isActive: $showOOMReportList) {
                            OOMReportListView()
                        } label: {
                            Label("OOM Report", systemImage: "memorychip")
                                .badge(environments.oomReportManager.unreadCount)
                        }
                        NavigationLink(isActive: $showPowerReportList) {
                            PowerReportListView()
                        } label: {
                            Label("Power Report", systemImage: "battery.50percent")
                                .badge(environments.powerReportManager.unreadCount)
                        }
                    #else
                        FormNavigationLink {
                            CrashReportListView()
                        } label: {
                            #if os(tvOS)
                                HStack {
                                    Label("Crash Report", systemImage: "ladybug.fill")
                                    Spacer()
                                    if environments.crashReportManager.unreadCount > 0 {
                                        Text(verbatim: "\(environments.crashReportManager.unreadCount)")
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            #else
                                Label("Crash Report", systemImage: "ladybug.fill")
                                    .badge(environments.crashReportManager.unreadCount)
                            #endif
                        }
                    #endif
                    #if !os(iOS)
                        FormNavigationLink {
                            OOMReportListView()
                        } label: {
                            #if os(tvOS)
                                HStack {
                                    Label("OOM Report", systemImage: "memorychip")
                                    Spacer()
                                    if environments.oomReportManager.unreadCount > 0 {
                                        Text(verbatim: "\(environments.oomReportManager.unreadCount)")
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            #else
                                Label("OOM Report", systemImage: "memorychip")
                                    .badge(environments.oomReportManager.unreadCount)
                            #endif
                        }
                        FormNavigationLink {
                            PowerReportListView()
                        } label: {
                            #if os(tvOS)
                                HStack {
                                    Label("Power Report", systemImage: "battery.50percent")
                                    Spacer()
                                    if environments.powerReportManager.unreadCount > 0 {
                                        Text(verbatim: "\(environments.powerReportManager.unreadCount)")
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            #else
                                Label("Power Report", systemImage: "battery.50percent")
                                    .badge(environments.powerReportManager.unreadCount)
                            #endif
                        }
                    #endif
                    FormTextItem("Taiwan Flag Available", "touchid") {
                        if viewModel.isLoading {
                            Text("Loading...")
                                .onAppear {
                                    Task.detached {
                                        await viewModel.checkTaiwanFlagAvailability()
                                    }
                                }
                        } else {
                            Text(viewModel.taiwanFlagAvailable.toString())
                        }
                    }
                }
            }
        }
        .modifier(ConnectionLifecycleObserver(profile: environments.extensionProfile, remoteServerID: environments.remoteServer?.id, onActive: { usbipViewModel.subscribe() }, onInactive: { usbipViewModel.cancel() }))
        .modifier(ConnectionLifecycleObserver(profile: environments.extensionProfile, remoteServerID: environments.remoteServer?.id, onActive: { openConnectViewModel.subscribe() }, onInactive: { openConnectViewModel.cancel() }))
        .modifier(ConnectionLifecycleObserver(profile: environments.extensionProfile, remoteServerID: environments.remoteServer?.id, onActive: { openVPNViewModel.subscribe() }, onInactive: { openVPNViewModel.cancel() }))
        #if os(macOS)
            .modifier(ConnectionLifecycleObserver(profile: environments.extensionProfile, remoteServerID: environments.remoteServer?.id, onActive: { usbipProviderViewModel.start() }, onInactive: { usbipProviderViewModel.cancel() }))
        #endif
            .alert($tailscaleViewModel.alert)
            .helpToolbarButton(Self.helpTopics)
        #if os(iOS)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if !remoteServers.isEmpty, !remoteControlInToolbar {
                        othersMenu
                    }
                }
            }
            .onAppear {
                Task { await reloadRemoteServers() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .remoteServersUpdated)) { _ in
                Task { await reloadRemoteServers() }
            }
        #endif
        #if !os(tvOS)
        .background {
            NavigationDestinationCompat(isPresented: Binding(
                get: { taildropEndpointTag != nil },
                set: { newValue in
                    if !newValue {
                        taildropEndpointTag = nil
                    }
                }
            )) {
                if let taildropEndpointTag {
                    TaildropView(endpointTag: taildropEndpointTag)
                }
            }
        }
        .onAppear {
            resolveTaildropNavigation()
        }
        .onChangeCompat(of: environments.pendingTaildropEndpointTag) { _ in
            resolveTaildropNavigation()
        }
        .onChangeCompat(of: tailscaleViewModel.endpoints.map(\.endpointTag)) { _ in
            resolveTaildropNavigation()
        }
        .platformSheet(item: $sshPromptPeer, size: PlatformSheetSize(minWidth: 360, minHeight: 220), onDismiss: {
            if let session = pendingSSHSession {
                pendingSSHSession = nil
                sshPresentedSession = session
            }
        }) { peer in
            TailscaleSSHPromptView(peer: peer, endpointTag: sshPromptEndpointTag, onConnect: { session in pendingSSHSession = session })
        }
        .terminalPresentation(item: $sshPresentedSession)
        #endif
    }

    private static let helpTopics: [HelpTopic] = [
        HelpTopic("Endpoints", "配置里声明的 Tailscale、OpenConnect、OpenVPN 端点。点进去查看状态、用 Taildrop 收发文件，或者对在线的 Tailscale 节点发起 SSH。"),
        HelpTopic("Services", "配置里声明的 USB/IP 服务，可以把远端的 USB 设备挂到本机使用。"),
        HelpTopic("Network", "Gemini & Antigravity 检测批量测试订阅节点的 AI 可用性与 Google 识别地区；Network Quality 测当前隧道的质量；STUN Test 探测 NAT 类型和公网地址。"),
        HelpTopic("Debug", "崩溃、内存不足和耗电报告，以及设备兼容性检查。这些只读取本机数据，查看远程设备时不会显示。"),
    ]

    #if os(iOS)
        private var othersMenu: some View {
            Menu {
                RemoteControlMenuItems(servers: remoteServers)
            } label: {
                Label("Others", systemImage: "line.3.horizontal.circle")
            }
        }

        private func reloadRemoteServers() async {
            remoteServers = await (try? RemoteServerManager.list()) ?? []
        }
    #endif

    #if !os(tvOS)
        private func resolveTaildropNavigation() {
            guard let requested = environments.pendingTaildropEndpointTag else { return }
            guard let endpoint = tailscaleViewModel.endpoint(tag: requested) ?? tailscaleViewModel.endpoints.first else { return }
            environments.pendingTaildropEndpointTag = nil
            taildropEndpointTag = endpoint.endpointTag
        }

        private struct SSHPeerInfo: Identifiable {
            var id: String {
                peer.stableID
            }

            let peer: TailscalePeerData
            let endpointTag: String
        }

        private var sshAvailablePeers: [SSHPeerInfo] {
            tailscaleViewModel.endpoints.flatMap { endpoint in
                endpoint.userGroups.flatMap { group in
                    group.peers.compactMap { peer in
                        guard peer.online, !peer.sshHostKeys.isEmpty, !peer.tailscaleIPs.isEmpty else { return nil }
                        return SSHPeerInfo(peer: peer, endpointTag: endpoint.endpointTag)
                    }
                }
            }
        }

        private func handleSSH(_ info: SSHPeerInfo) {
            Task {
                let quickPeers = await SharedPreferences.tailscaleSSHQuickConnectPeers.get()
                if quickPeers.contains(info.peer.stableID) {
                    let usernames = await SharedPreferences.tailscaleSSHRememberedUsernames.get()
                    let termTypes = await SharedPreferences.tailscaleSSHRememberedTerminalTypes.get()
                    #if os(macOS)
                        let forwardAgent = await SharedPreferences.tailscaleSSHForwardAgent.get()
                    #else
                        let forwardAgent = false
                    #endif
                    sshPresentedSession = TailscaleSSHPresentedSession(
                        endpointTag: info.endpointTag,
                        peerDisplayName: info.peer.displayName,
                        peerAddress: info.peer.tailscaleIPs.first!,
                        username: usernames[info.peer.stableID] ?? "root",
                        terminalType: termTypes[info.peer.stableID] ?? "xterm-256color",
                        hostKeys: info.peer.sshHostKeys,
                        forwardAgent: forwardAgent
                    )
                } else {
                    sshPromptEndpointTag = info.endpointTag
                    sshPromptPeer = info.peer
                }
            }
        }
    #endif
}
