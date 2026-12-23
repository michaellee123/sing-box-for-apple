import Foundation

public enum CleanChannelDialMode: String, Codable, Hashable, CaseIterable, Identifiable, Sendable {
    case relay
    case direct

    public var id: String {
        rawValue
    }

    public var title: String {
        switch self {
        case .relay:
            return "通过订阅节点中转（默认推荐）"
        case .direct:
            return "直连通道（节点故障应急）"
        }
    }

    public var shortTitle: String {
        switch self {
        case .relay:
            return "节点中转"
        case .direct:
            return "直连应急"
        }
    }

    public var subtitle: String {
        switch self {
        case .relay:
            return "先经当前订阅节点转发，再以端到端加密进入专属纯净通道，隐藏本机直连痕迹并优化跨境线路。"
        case .direct:
            return "不经过订阅节点，直接连接专属通道服务器；用于订阅节点不可用时的应急访问。"
        }
    }
}

public enum CleanChannelProtocol: String, Codable, Hashable, CaseIterable, Identifiable, Sendable {
    case vlessReality
    case trojanTLS
    case shadowsocks
    case socks5

    public var id: String {
        rawValue
    }

    public var title: String {
        switch self {
        case .vlessReality:
            return "VLESS + Reality"
        case .trojanTLS:
            return "Trojan + TLS"
        case .shadowsocks:
            return "Shadowsocks"
        case .socks5:
            return "SOCKS5"
        }
    }
}

public struct CleanChannelPolicy: Codable, Hashable, Sendable {
    public var enabled: Bool
    public var name: String
    public var dialMode: CleanChannelDialMode
    public var relayOutboundTag: String
    public var takeoverAllOnDirect: Bool

    public var protocolType: CleanChannelProtocol
    public var server: String
    public var serverPort: Int
    public var uuid: String
    public var flow: String
    public var sni: String
    public var realityPublicKey: String
    public var realityShortID: String
    public var utlsFingerprint: String
    public var shadowsocksMethod: String
    public var username: String

    public var useGeminiPreset: Bool
    public var useAntigravityPreset: Bool
    public var routeAntigravityApp: Bool
    public var customDomains: [String]
    public var customApps: [String]

    public static let empty = CleanChannelPolicy()

    public static let geminiPresetDomains: [String] = [
        "gemini.google.com",
        "bard.google.com",
        "aistudio.google.com",
        "makersuite.google.com",
        "generativelanguage.googleapis.com",
        "alkalimakersuite-pa.clients6.google.com",
        "proactivebackend-pa.googleapis.com",
        "notebooklm.google.com",
        "notebooklm.google",
        "jules.google.com",
        "labs.google",
        "deepmind.google",
        "ai.google.dev",
    ]

    public static let antigravityPresetDomains: [String] = [
        "antigravity.google",
        "antigravity-unleash.goog",
        "cloudcode-pa.googleapis.com",
        "daily-cloudcode-pa.sandbox.googleapis.com",
        "autopush-cloudcode-pa.sandbox.googleapis.com",
        "codeassist-pa.googleapis.com",
    ]

    public static let antigravityPresetApps: [String] = [
        "bundle:/Applications/Antigravity.app",
        "bundle:/Applications/Antigravity IDE.app",
        "Antigravity",
    ]

    public init(
        enabled: Bool = false,
        name: String = "Google Cloud 纯净通道",
        dialMode: CleanChannelDialMode = .relay,
        relayOutboundTag: String = "",
        takeoverAllOnDirect: Bool = false,
        protocolType: CleanChannelProtocol = .vlessReality,
        server: String = "",
        serverPort: Int = 443,
        uuid: String = "",
        flow: String = "xtls-rprx-vision",
        sni: String = "www.microsoft.com",
        realityPublicKey: String = "",
        realityShortID: String = "",
        utlsFingerprint: String = "chrome",
        shadowsocksMethod: String = "2022-blake3-aes-128-gcm",
        username: String = "",
        useGeminiPreset: Bool = true,
        useAntigravityPreset: Bool = true,
        routeAntigravityApp: Bool = true,
        customDomains: [String] = [],
        customApps: [String] = []
    ) {
        self.enabled = enabled
        self.name = name
        self.dialMode = dialMode
        self.relayOutboundTag = relayOutboundTag
        self.takeoverAllOnDirect = takeoverAllOnDirect
        self.protocolType = protocolType
        self.server = server
        self.serverPort = serverPort
        self.uuid = uuid
        self.flow = flow
        self.sni = sni
        self.realityPublicKey = realityPublicKey
        self.realityShortID = realityShortID
        self.utlsFingerprint = utlsFingerprint
        self.shadowsocksMethod = shadowsocksMethod
        self.username = username
        self.useGeminiPreset = useGeminiPreset
        self.useAntigravityPreset = useAntigravityPreset
        self.routeAntigravityApp = routeAntigravityApp
        self.customDomains = customDomains
        self.customApps = customApps
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, name, dialMode, relayOutboundTag, takeoverAllOnDirect
        case protocolType, server, serverPort, uuid, flow, sni
        case realityPublicKey, realityShortID, utlsFingerprint, shadowsocksMethod, username
        case useGeminiPreset, useAntigravityPreset, routeAntigravityApp, customDomains, customApps
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Google Cloud 纯净通道"
        dialMode = try c.decodeIfPresent(CleanChannelDialMode.self, forKey: .dialMode) ?? .relay
        relayOutboundTag = try c.decodeIfPresent(String.self, forKey: .relayOutboundTag) ?? ""
        takeoverAllOnDirect = try c.decodeIfPresent(Bool.self, forKey: .takeoverAllOnDirect) ?? false
        protocolType = try c.decodeIfPresent(CleanChannelProtocol.self, forKey: .protocolType) ?? .vlessReality
        server = try c.decodeIfPresent(String.self, forKey: .server) ?? ""
        serverPort = try c.decodeIfPresent(Int.self, forKey: .serverPort) ?? 443
        uuid = try c.decodeIfPresent(String.self, forKey: .uuid) ?? ""
        flow = try c.decodeIfPresent(String.self, forKey: .flow) ?? "xtls-rprx-vision"
        sni = try c.decodeIfPresent(String.self, forKey: .sni) ?? "www.microsoft.com"
        realityPublicKey = try c.decodeIfPresent(String.self, forKey: .realityPublicKey) ?? ""
        realityShortID = try c.decodeIfPresent(String.self, forKey: .realityShortID) ?? ""
        utlsFingerprint = try c.decodeIfPresent(String.self, forKey: .utlsFingerprint) ?? "chrome"
        shadowsocksMethod = try c.decodeIfPresent(String.self, forKey: .shadowsocksMethod) ?? "2022-blake3-aes-128-gcm"
        username = try c.decodeIfPresent(String.self, forKey: .username) ?? ""
        useGeminiPreset = try c.decodeIfPresent(Bool.self, forKey: .useGeminiPreset) ?? true
        useAntigravityPreset = try c.decodeIfPresent(Bool.self, forKey: .useAntigravityPreset) ?? true
        routeAntigravityApp = try c.decodeIfPresent(Bool.self, forKey: .routeAntigravityApp) ?? true
        customDomains = try c.decodeIfPresent([String].self, forKey: .customDomains) ?? []
        customApps = try c.decodeIfPresent([String].self, forKey: .customApps) ?? []
    }

    public var isConfigured: Bool {
        let host = server.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, serverPort > 0, serverPort <= 65535 else {
            return false
        }
        let secret = uuid.trimmingCharacters(in: .whitespacesAndNewlines)
        switch protocolType {
        case .vlessReality:
            return !secret.isEmpty
                && !realityPublicKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !sni.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .trojanTLS:
            return !secret.isEmpty
        case .shadowsocks:
            return !secret.isEmpty && !shadowsocksMethod.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .socks5:
            return true
        }
    }

    public var effectiveDomainPatterns: [String] {
        var result: [String] = []
        var seen = Set<String>()
        func append(_ items: [String]) {
            for item in items {
                let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted else { continue }
                result.append(trimmed)
            }
        }
        if useGeminiPreset {
            append(Self.geminiPresetDomains)
        }
        if useAntigravityPreset {
            append(Self.antigravityPresetDomains)
        }
        append(customDomains)
        return result
    }

    public var effectiveAppPatterns: [String] {
        var result: [String] = []
        var seen = Set<String>()
        func append(_ items: [String]) {
            for item in items {
                let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
                result.append(trimmed)
            }
        }
        #if os(macOS)
            if routeAntigravityApp {
                append(Self.antigravityPresetApps)
            }
        #endif
        append(customApps)
        return result
    }

    public var hasRoutingTargets: Bool {
        !effectiveDomainPatterns.isEmpty
            || !effectiveAppPatterns.isEmpty
            || (dialMode == .direct && takeoverAllOnDirect)
    }

    public func buildOutboundDictionary(tag: String, detourTag: String?) -> [String: Any] {
        let trimmedServer = server.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSecret = uuid.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSNI = sni.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedFingerprint = utlsFingerprint.trimmingCharacters(in: .whitespacesAndNewlines)

        var outbound: [String: Any] = [
            "tag": tag,
            "server": trimmedServer,
            "server_port": serverPort,
        ]
        if let detourTag, !detourTag.isEmpty {
            outbound["detour"] = detourTag
        }

        switch protocolType {
        case .vlessReality:
            outbound["type"] = "vless"
            outbound["uuid"] = trimmedSecret
            outbound["packet_encoding"] = "xudp"
            let trimmedFlow = flow.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedFlow.isEmpty {
                outbound["flow"] = trimmedFlow
            }
            var reality: [String: Any] = [
                "enabled": true,
                "public_key": realityPublicKey.trimmingCharacters(in: .whitespacesAndNewlines),
            ]
            let trimmedSID = realityShortID.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedSID.isEmpty {
                reality["short_id"] = trimmedSID
            }
            var tls: [String: Any] = [
                "enabled": true,
                "server_name": trimmedSNI,
                "reality": reality,
            ]
            if !trimmedFingerprint.isEmpty {
                tls["utls"] = [
                    "enabled": true,
                    "fingerprint": trimmedFingerprint,
                ]
            }
            outbound["tls"] = tls

        case .trojanTLS:
            outbound["type"] = "trojan"
            outbound["password"] = trimmedSecret
            var tls: [String: Any] = [
                "enabled": true,
                "server_name": trimmedSNI.isEmpty ? trimmedServer : trimmedSNI,
            ]
            if !trimmedFingerprint.isEmpty {
                tls["utls"] = [
                    "enabled": true,
                    "fingerprint": trimmedFingerprint,
                ]
            }
            outbound["tls"] = tls

        case .shadowsocks:
            outbound["type"] = "shadowsocks"
            outbound["method"] = shadowsocksMethod.trimmingCharacters(in: .whitespacesAndNewlines)
            outbound["password"] = trimmedSecret

        case .socks5:
            outbound["type"] = "socks"
            outbound["version"] = "5"
            let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedUser.isEmpty {
                outbound["username"] = trimmedUser
            }
            if !trimmedSecret.isEmpty {
                outbound["password"] = trimmedSecret
            }
        }

        return outbound
    }

    public func applyingShareURI(_ rawURI: String) -> CleanChannelPolicy? {
        let trimmed = rawURI.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let rawHost = components.host
        else {
            return nil
        }
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !host.isEmpty else { return nil }

        let queryItems = Dictionary(
            (components.queryItems ?? []).map { ($0.name.lowercased(), $0.value ?? "") },
            uniquingKeysWith: { _, latest in latest }
        )

        var updated = self
        updated.server = host
        updated.serverPort = components.port ?? 443
        if let fragment = components.fragment?.removingPercentEncoding, !fragment.isEmpty {
            updated.name = fragment
        }

        switch scheme {
        case "vless":
            guard let user = components.user, !user.isEmpty else { return nil }
            updated.protocolType = .vlessReality
            updated.uuid = user
            updated.flow = queryItems["flow"] ?? "xtls-rprx-vision"
            updated.sni = queryItems["sni"] ?? queryItems["servername"] ?? "www.microsoft.com"
            updated.realityPublicKey = queryItems["pbk"] ?? ""
            updated.realityShortID = queryItems["sid"] ?? ""
            updated.utlsFingerprint = queryItems["fp"] ?? "chrome"
            return updated

        case "trojan":
            guard let pass = components.user, !pass.isEmpty else { return nil }
            updated.protocolType = .trojanTLS
            updated.uuid = pass
            updated.sni = queryItems["sni"] ?? host
            updated.utlsFingerprint = queryItems["fp"] ?? "chrome"
            return updated

        case "socks", "socks5":
            updated.protocolType = .socks5
            updated.username = components.user ?? ""
            updated.uuid = components.password ?? ""
            return updated

        default:
            return nil
        }
    }

    public func toShareURI() -> String? {
        guard isConfigured else { return nil }
        let host = server.trimmingCharacters(in: .whitespacesAndNewlines)
        let hostFormatted = host.contains(":") ? "[\(host)]" : host
        let encodedName = name.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? "CleanChannel"
        switch protocolType {
        case .vlessReality:
            var items = [
                URLQueryItem(name: "encryption", value: "none"),
                URLQueryItem(name: "security", value: "reality"),
                URLQueryItem(name: "type", value: "tcp"),
                URLQueryItem(name: "sni", value: sni.trimmingCharacters(in: .whitespacesAndNewlines)),
                URLQueryItem(name: "pbk", value: realityPublicKey.trimmingCharacters(in: .whitespacesAndNewlines)),
            ]
            let trimmedFlow = flow.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedFlow.isEmpty {
                items.append(URLQueryItem(name: "flow", value: trimmedFlow))
            }
            let trimmedSID = realityShortID.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedSID.isEmpty {
                items.append(URLQueryItem(name: "sid", value: trimmedSID))
            }
            let trimmedFP = utlsFingerprint.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedFP.isEmpty {
                items.append(URLQueryItem(name: "fp", value: trimmedFP))
            }
            var comps = URLComponents()
            comps.scheme = "vless"
            comps.user = uuid.trimmingCharacters(in: .whitespacesAndNewlines)
            comps.host = host
            comps.port = serverPort
            comps.queryItems = items
            comps.fragment = name
            return comps.string ?? "vless://\(uuid)@\(hostFormatted):\(serverPort)#\(encodedName)"

        case .trojanTLS:
            var comps = URLComponents()
            comps.scheme = "trojan"
            comps.user = uuid.trimmingCharacters(in: .whitespacesAndNewlines)
            comps.host = host
            comps.port = serverPort
            comps.queryItems = [
                URLQueryItem(name: "security", value: "tls"),
                URLQueryItem(name: "sni", value: sni.isEmpty ? host : sni),
                URLQueryItem(name: "fp", value: utlsFingerprint),
            ]
            comps.fragment = name
            return comps.string

        case .shadowsocks:
            let userInfo = "\(shadowsocksMethod):\(uuid)"
            let encoded = Data(userInfo.utf8).base64EncodedString()
            return "ss://\(encoded)@\(hostFormatted):\(serverPort)#\(encodedName)"

        case .socks5:
            var comps = URLComponents()
            comps.scheme = "socks5"
            if !username.isEmpty { comps.user = username }
            if !uuid.isEmpty { comps.password = uuid }
            comps.host = host
            comps.port = serverPort
            comps.fragment = name
            return comps.string
        }
    }
}

public enum CleanChannelStore {
    public static var bootstrapFileURLs: [URL] {
        var urls: [URL] = []
        if let shared = FilePath.sharedDirectory {
            urls.append(shared.appendingPathComponent("clean_channel_bootstrap.json", isDirectory: false))
        }
        #if os(macOS)
            if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
                urls.append(
                    appSupport
                        .appendingPathComponent("SFM", isDirectory: true)
                        .appendingPathComponent("clean_channel_bootstrap.json", isDirectory: false)
                )
            }
        #endif
        return urls
    }

    public static func current() async -> CleanChannelPolicy {
        for bootstrapURL in bootstrapFileURLs {
            if FileManager.default.fileExists(atPath: bootstrapURL.path),
               let data = try? Data(contentsOf: bootstrapURL),
               let decoded = try? JSONDecoder().decode(CleanChannelPolicy.self, from: data)
            {
                await save(decoded)
                try? FileManager.default.removeItem(at: bootstrapURL)
                return decoded
            }
        }

        let json = await SharedPreferences.cleanChannelPolicyJSON.get()
        guard !json.isEmpty,
              let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(CleanChannelPolicy.self, from: data)
        else {
            return .empty
        }
        return decoded
    }

    public static func save(_ policy: CleanChannelPolicy) async {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(policy),
              let json = String(data: data, encoding: .utf8)
        else {
            return
        }
        await SharedPreferences.cleanChannelPolicyJSON.set(json)
    }
}
