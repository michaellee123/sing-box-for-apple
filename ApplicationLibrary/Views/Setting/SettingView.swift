import Library
import SwiftUI

#if os(macOS)
    private struct SettingsNavigationPathKey: EnvironmentKey {
        static let defaultValue: Binding<NavigationPath>? = nil
    }

    public extension EnvironmentValues {
        var settingsNavigationPath: Binding<NavigationPath>? {
            get { self[SettingsNavigationPathKey.self] }
            set { self[SettingsNavigationPathKey.self] = newValue }
        }
    }
#endif

public extension Notification.Name {
    static let navigateToSettingsPage = Notification.Name("navigateToSettingsPage")
}

public enum SettingsPage: Hashable {
    case app
    case core, packetTunnel, onDemandRules, profileOverride, remoteControl, sponsors
}

public struct SettingView: View {
    private enum Tabs: Int, CaseIterable, Identifiable {
        var id: Self {
            self
        }

        case app, core, packetTunnel, onDemandRules, profileOverride, remoteControl, sponsors

        #if os(macOS)
            var page: SettingsPage {
                switch self {
                case .app:
                    return .app
                case .core:
                    return .core
                case .packetTunnel:
                    return .packetTunnel
                case .onDemandRules:
                    return .onDemandRules
                case .profileOverride:
                    return .profileOverride
                case .remoteControl:
                    return .remoteControl
                case .sponsors:
                    return .sponsors
                }
            }
        #endif

        var label: some View {
            Label(title, systemImage: iconImage)
        }

        var title: String {
            switch self {
            case .app:
                return String(localized: "App")
            case .core:
                return String(localized: "Core")
            case .packetTunnel:
                return String(localized: "Packet Tunnel")
            case .onDemandRules:
                return String(localized: "On Demand Rules")
            case .profileOverride:
                return String(localized: "Profile Override")
            case .remoteControl:
                return String(localized: "Remote Control")
            case .sponsors:
                return String(localized: "Sponsors")
            }
        }

        private var iconImage: String {
            switch self {
            case .app:
                return "app.badge.fill"
            case .core:
                return "shippingbox.fill"
            case .packetTunnel:
                return "aspectratio.fill"
            case .onDemandRules:
                return "filemenu.and.selection"
            case .profileOverride:
                return "square.dashed.inset.filled"
            case .remoteControl:
                return "antenna.radiowaves.left.and.right"
            case .sponsors:
                return "heart.fill"
            }
        }

        @MainActor
        var contentView: some View {
            Group {
                switch self {
                case .app:
                    AppView()
                case .core:
                    CoreView()
                case .packetTunnel:
                    PacketTunnelView()
                case .onDemandRules:
                    OnDemandRulesView()
                case .profileOverride:
                    ProfileOverrideView()
                case .remoteControl:
                    RemoteControlView()
                case .sponsors:
                    SponsorsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            #if os(iOS)
                .background(Color(uiColor: .systemGroupedBackground))
            #endif
        }

        @MainActor
        var navigationLink: some View {
            #if os(macOS)
                FormNavigationLink(value: page) {
                    label
                }
            #else
                FormNavigationLink {
                    contentView
                } label: {
                    label
                }
            #endif
        }
    }

    #if os(macOS)
        @MainActor
        private static func destinationView(for page: SettingsPage) -> some View {
            Group {
                switch page {
                case .app:
                    AppView()
                case .core:
                    CoreView()
                case .packetTunnel:
                    PacketTunnelView()
                case .onDemandRules:
                    OnDemandRulesView()
                case .profileOverride:
                    ProfileOverrideView()
                case .remoteControl:
                    RemoteControlView()
                case .sponsors:
                    SponsorsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
    #endif

    @EnvironmentObject private var environments: ExtensionEnvironments
    @State private var disableIPv6 = false

    #if os(iOS)
        @State private var showRemoteControl = false
    #endif

    public init() {}
    public var body: some View {
        FormView {
            Section {
                Tabs.app.navigationLink
                Tabs.core.navigationLink
                #if !os(tvOS)
                    Tabs.packetTunnel.navigationLink
                #endif
                Tabs.onDemandRules.navigationLink
                Tabs.profileOverride.navigationLink
                #if !os(tvOS)
                    remoteControlLink
                #endif
                #if JAILBREAK
                    FormNavigationLink {
                        JailbreakView()
                    } label: {
                        Label("Jailbreak", systemImage: "lock.shield.fill")
                    }
                #endif
            }

            FormToggle(
                "强制禁用 IPv6",
                "开启后，不论订阅或配置文件如何改变，都会优先移除 TUN 的 IPv6 地址与路由、将 DNS 解析固定为仅 IPv4，并拦截 IPv6 流量。",
                $disableIPv6,
                header: "网络覆盖"
            ) { newValue in
                let previous = await SharedPreferences.disableIPv6.get()
                guard previous != newValue else { return }
                await SharedPreferences.disableIPv6.set(newValue)
                if let profile = environments.extensionProfile, profile.status.isConnected {
                    environments.pendingReconnect = true
                }
            }
            #if !os(tvOS)
                Section("About") {
                    FormLink(destination: URL(string: String(localized: "https://sing-box.sagernet.org/"))!) {
                        Label("Documentation", systemImage: "doc.on.doc.fill")
                    }
                    .contextMenu {
                        Link(destination: URL(string: String(localized: "https://sing-box.sagernet.org/changelog/"))!) {
                            Text("Changelog")
                        }
                        Link(destination: URL(string: String(localized: "https://sing-box.sagernet.org/configuration/"))!) {
                            Text("Configuration")
                        }
                    }
                    FormLink(destination: URL(string: String("https://github.com/michaellee123/sing-box-for-apple"))!) {
                        Label("Source Code", systemImage: "pills.fill")
                    }
                    .contextMenu {
                        Link(destination: URL(string: String("https://github.com/michaellee123/sing-box-for-apple/releases"))!) {
                            Text("Releases")
                        }
                    }
                    RequestReviewButton {
                        Label("Rate on the App Store", systemImage: "text.bubble.fill")
                    }
                    #if os(macOS)
                        if Variant.useSystemExtension {
                            Tabs.sponsors.navigationLink
                        }
                    #endif
                }
            #endif
        }
        .onAppear {
            Task {
                disableIPv6 = await SharedPreferences.disableIPv6.get()
            }
        }
        .helpToolbarButton(Self.helpTopics)
        #if os(macOS)
        .formNavigationDestination(for: SettingsPage.self) { page in
            Self.destinationView(for: page)
        }
        #endif
    }

    private static let helpTopics: [HelpTopic] = [
        HelpTopic("App", "应用本身的外观与行为选项。"),
        HelpTopic("Core", "sing-box 核心相关的设置与日志。"),
        HelpTopic("Packet Tunnel", "隧道扩展的运行参数。改动后需要重新连接才会生效。"),
        HelpTopic("On Demand Rules", "按条件自动连接或断开隧道。"),
        HelpTopic("Profile Override", "在配置之上做本地覆盖修改，不用改订阅原文。"),
        HelpTopic("强制禁用 IPv6", "优先级高于一切配置文件内容和订阅更新。开启后重连隧道生效。"),
        HelpTopic("Remote Control", "配对其它设备，远程查看和控制它们的隧道。"),
        HelpTopic("About", "文档、源码和评分入口。"),
    ]

    #if !os(tvOS)
        private var remoteControlLink: some View {
            #if os(iOS)
                NavigationLink(isActive: $showRemoteControl) {
                    Tabs.remoteControl.contentView
                } label: {
                    Tabs.remoteControl.label
                }
                .onReceive(NotificationCenter.default.publisher(for: .navigateToSettingsPage)) { notification in
                    guard let page = notification.object as? SettingsPage, page == .remoteControl else { return }
                    Task {
                        // Wait for the tab switch to install this view before pushing.
                        try? await Task.sleep(nanoseconds: NSEC_PER_MSEC * 300)
                        showRemoteControl = true
                    }
                }
            #else
                Tabs.remoteControl.navigationLink
            #endif
        }
    #endif
}
