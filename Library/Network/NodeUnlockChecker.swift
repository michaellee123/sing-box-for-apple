import Foundation
import Libbox
import Network

public enum ServiceUnlockStatus: String, Codable, Hashable, Sendable {
    case pending
    case testing
    case available
    case unsupportedRegion
    case riskBlocked
    case unreachable

    public var label: String {
        switch self {
        case .pending:
            return "待检测"
        case .testing:
            return "检测中"
        case .available:
            return "可用"
        case .unsupportedRegion:
            return "地区受限"
        case .riskBlocked:
            return "风控受限"
        case .unreachable:
            return "连接失败"
        }
    }
}

public struct NodeUnlockResult: Identifiable, Hashable, Sendable {
    public var id: String { tag }
    public let tag: String
    public let outboundType: String
    public var geminiStatus: ServiceUnlockStatus
    public var antigravityStatus: ServiceUnlockStatus
    public var regionCode: String
    public var regionName: String
    public var latencyMs: Int?
    public var detailMessage: String

    public init(
        tag: String,
        outboundType: String,
        geminiStatus: ServiceUnlockStatus = .pending,
        antigravityStatus: ServiceUnlockStatus = .pending,
        regionCode: String = "",
        regionName: String = "",
        latencyMs: Int? = nil,
        detailMessage: String = ""
    ) {
        self.tag = tag
        self.outboundType = outboundType
        self.geminiStatus = geminiStatus
        self.antigravityStatus = antigravityStatus
        self.regionCode = regionCode
        self.regionName = regionName
        self.latencyMs = latencyMs
        self.detailMessage = detailMessage
    }

    public var isSentToChina: Bool {
        regionCode == "CN"
    }

    public var bothAvailable: Bool {
        geminiStatus == .available && antigravityStatus == .available
    }

    public var regionDisplay: String {
        guard !regionCode.isEmpty else { return "" }
        if isSentToChina {
            return "CN 中国大陆·送中"
        }
        if regionName.isEmpty || regionName == regionCode {
            return regionCode
        }
        return "\(regionCode) \(regionName)"
    }
}

public enum NodeUnlockChecker {
    private static let batchSize = 20
    private static let maxConcurrency = 8
    private static let browserUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    private static let antigravityUnsupportedISO2: Set<String> = [
        "CN", "RU", "BY", "CU", "IR", "KP", "SY",
    ]

    private static let geminiUnsupportedISO2: Set<String> = [
        "CN", "HK", "MO", "RU", "BY", "CU", "IR", "KP", "SY",
    ]

    public static func initialResults(for configContent: String) -> [NodeUnlockResult] {
        ProfileConfigPatcher.proxyNodeInfos(in: configContent).map { info in
            NodeUnlockResult(
                tag: info.tag,
                outboundType: LibboxProxyDisplayType(info.type)
            )
        }
    }

    public static func checkCleanChannel(
        policy: CleanChannelPolicy,
        profileConfigContent: String?,
        smartPolicy: ProfileSmartPolicy? = nil,
        liveSelectedByGroup: [String: String] = [:],
        disableIPv6: Bool? = nil
    ) async throws -> NodeUnlockResult {
        guard policy.isConfigured else {
            throw NSError(domain: "NodeUnlockChecker", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "请先完善纯净通道的服务器地址、端口及凭据配置。",
            ])
        }

        let forceIPv4: Bool
        if let disableIPv6 {
            forceIPv4 = disableIPv6
        } else {
            forceIPv4 = await SharedPreferences.disableIPv6.get()
        }
        let dnsStrategy = forceIPv4 ? "ipv4_only" : "prefer_ipv4"
        let dnsResolver: [String: Any] = [
            "server": "__probe_dns__",
            "strategy": dnsStrategy,
        ]

        var cursor: Int32 = 28500
        let ports = try allocateLocalPorts(count: 1, cursor: &cursor)
        let proxyPort = ports[0]

        var sanitizedOutbounds: [[String: Any]] = []
        let targetTag: String
        let displayType: String

        switch policy.dialMode {
        case .relay:
            guard let rawConfig = profileConfigContent, !rawConfig.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw NSError(domain: "NodeUnlockChecker", code: -1, userInfo: [
                    NSLocalizedDescriptionKey: "中转模式检测需要当前已选择的订阅配置；若订阅不可用，可先切换为“直连通道（节点故障应急）”。",
                ])
            }
            var testPolicy = policy
            testPolicy.enabled = true
            let applied = ProfileConfigPatcher.apply(
                config: rawConfig,
                policy: smartPolicy?.hasRoutingEffect == true ? smartPolicy : nil,
                advanced: .empty,
                cleanChannel: testPolicy
            )
            guard let appliedRoot = ProfileConfigPatcher.parseConfigObject(applied),
                  let rawOutbounds = appliedRoot["outbounds"] as? [[String: Any]],
                  let cleanOutbound = rawOutbounds.last(where: { ($0["tag"] as? String)?.hasPrefix("🛡️ 纯净通道") == true }),
                  let cleanTag = cleanOutbound["tag"] as? String
            else {
                throw NSError(domain: "NodeUnlockChecker", code: -1, userInfo: [
                    NSLocalizedDescriptionKey: "无法基于当前订阅构建中转测试配置。",
                ])
            }
            targetTag = cleanTag
            let detourTag = (cleanOutbound["detour"] as? String) ?? ""
            displayType = detourTag.isEmpty
                ? "\(policy.protocolType.title) · 直连"
                : "\(policy.protocolType.title) · 中转(\(detourTag))"

            var preprocessed: [[String: Any]] = []
            preprocessed.reserveCapacity(rawOutbounds.count)
            for var outbound in rawOutbounds {
                let type = (outbound["type"] as? String)?.lowercased() ?? ""
                if type == "dns" || type == "block" { continue }
                if (type == "selector" || type == "urltest"),
                   let groupTag = outbound["tag"] as? String,
                   let members = outbound["outbounds"] as? [String],
                   !members.isEmpty
                {
                    let nonBanner = members.filter { !isBannerPseudoNodeTag($0) }
                    let cleanedMembers = nonBanner.isEmpty ? members : nonBanner
                    if cleanedMembers != members {
                        outbound["outbounds"] = cleanedMembers
                        if let defaultMember = outbound["default"] as? String, !cleanedMembers.contains(defaultMember) {
                            outbound["default"] = cleanedMembers[0]
                        }
                    }
                    if let liveSelected = liveSelectedByGroup[groupTag],
                       cleanedMembers.contains(liveSelected)
                    {
                        outbound["type"] = "selector"
                        outbound["default"] = liveSelected
                        for urltestKey in ["url", "interval", "tolerance", "idle_timeout"] {
                            outbound.removeValue(forKey: urltestKey)
                        }
                    }
                }
                preprocessed.append(outbound)
            }

            let closureTags = collectOutboundClosure(targetTags: [targetTag], outbounds: preprocessed)
            var directTag: String?
            for var outbound in preprocessed {
                let type = (outbound["type"] as? String)?.lowercased() ?? ""
                let tag = outbound["tag"] as? String ?? ""
                let keep = closureTags.contains(tag) || (type == "direct" && directTag == nil)
                guard keep else { continue }
                if type == "direct", !tag.isEmpty, directTag == nil {
                    directTag = tag
                }
                if outbound["domain_resolver"] != nil {
                    outbound["domain_resolver"] = dnsResolver
                }
                if outbound["domain_strategy"] != nil {
                    if forceIPv4 {
                        outbound["domain_strategy"] = "ipv4_only"
                    } else {
                        outbound.removeValue(forKey: "domain_strategy")
                    }
                }
                sanitizedOutbounds.append(outbound)
            }
            if directTag == nil {
                sanitizedOutbounds.append(["type": "direct", "tag": "__probe_direct__"])
            }

        case .direct:
            targetTag = "__clean_direct_probe__"
            displayType = "\(policy.protocolType.title) · 直连应急"
            sanitizedOutbounds = [
                policy.buildOutboundDictionary(tag: targetTag, detourTag: nil),
                ["type": "direct", "tag": "__probe_direct__"],
            ]
        }

        let probeDirectTag = sanitizedOutbounds.first(where: { ($0["type"] as? String)?.lowercased() == "direct" })?["tag"] as? String ?? "__probe_direct__"
        let probeRoot: [String: Any] = [
            "log": ["disabled": true],
            "dns": [
                "servers": [
                    ["type": "https", "server": "223.5.5.5", "tag": "__probe_dns__"],
                ],
                "final": "__probe_dns__",
                "strategy": dnsStrategy,
            ],
            "inbounds": [
                [
                    "type": "http",
                    "tag": "__clean_probe_in__",
                    "listen": "127.0.0.1",
                    "listen_port": proxyPort,
                ],
            ],
            "outbounds": sanitizedOutbounds,
            "route": [
                "auto_detect_interface": true,
                "rules": [
                    [
                        "inbound": "__clean_probe_in__",
                        "outbound": targetTag,
                    ],
                ],
                "final": probeDirectTag,
                "default_domain_resolver": dnsResolver,
            ],
        ]

        guard let data = try? JSONSerialization.data(withJSONObject: probeRoot),
              let configJSON = String(data: data, encoding: .utf8)
        else {
            throw NSError(domain: "NodeUnlockChecker", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "无法序列化纯净通道检测配置。",
            ])
        }

        var checkError: NSError?
        guard LibboxCheckConfig(configJSON, &checkError) else {
            throw checkError ?? NSError(domain: "NodeUnlockChecker", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "纯净通道检测配置校验失败。",
            ])
        }

        let platformInterface = ProbePlatformInterface()
        var serverError: NSError?
        guard let server = LibboxNewCommandServer(platformInterface, platformInterface, &serverError) else {
            throw serverError ?? NSError(domain: "NodeUnlockChecker", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "无法初始化检测内核。",
            ])
        }
        let boxHandle = ProbeServerHandle(server: server, platformInterface: platformInterface)
        defer {
            boxHandle.shutdown()
        }

        return try await withTaskCancellationHandler {
            try await BlockingIO.run {
                try boxHandle.startOrReload(configJSON: configJSON)
            }
            return await probeSingleNode(
                tag: policy.name.isEmpty ? "纯净通道" : policy.name,
                outboundType: displayType,
                proxyPort: proxyPort,
                requestTimeout: 15,
                resourceTimeout: 25,
                retryCloudCodeOnPartialSuccess: true
            )
        } onCancel: {
            boxHandle.shutdown()
        }
    }

    private static func isBannerPseudoNodeTag(_ tag: String) -> Bool {
        let patterns = ["剩余流量", "距离下次重置", "套餐到期", "官网：", "官网:", "到期时间", "流量重置"]
        return patterns.contains { tag.contains($0) }
    }

    public static func checkNodes(
        configContent: String,
        targetTags: [String]? = nil,
        disableIPv6: Bool? = nil,
        onUpdate: @escaping @Sendable (NodeUnlockResult) -> Void
    ) async throws {
        guard let root = ProfileConfigPatcher.parseConfigObject(configContent) else {
            throw NSError(domain: "NodeUnlockChecker", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "无法解析当前订阅配置 JSON。",
            ])
        }
        let allInfos = ProfileConfigPatcher.proxyNodeInfos(in: configContent)
        let infosByTag = Dictionary(uniqueKeysWithValues: allInfos.map { ($0.tag, $0) })
        let targets: [ProfileConfigPatcher.ProxyNodeDescriptor]
        if let targetTags {
            targets = targetTags.compactMap { infosByTag[$0] }
        } else {
            targets = allInfos
        }
        guard !targets.isEmpty else { return }

        let forceIPv4: Bool
        if let disableIPv6 {
            forceIPv4 = disableIPv6
        } else {
            forceIPv4 = await SharedPreferences.disableIPv6.get()
        }

        let platformInterface = ProbePlatformInterface()
        var serverError: NSError?
        guard let server = LibboxNewCommandServer(platformInterface, platformInterface, &serverError) else {
            throw serverError ?? NSError(domain: "NodeUnlockChecker", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "无法初始化检测内核。",
            ])
        }
        let boxHandle = ProbeServerHandle(server: server, platformInterface: platformInterface)
        defer {
            boxHandle.shutdown()
        }

        try await withTaskCancellationHandler {
            var nextPortCursor: Int32 = 28100
            var offset = 0
            while offset < targets.count {
                try Task.checkCancellation()
                let end = min(offset + batchSize, targets.count)
                let batch = Array(targets[offset ..< end])
                offset = end

                for node in batch {
                    onUpdate(NodeUnlockResult(
                        tag: node.tag,
                        outboundType: LibboxProxyDisplayType(node.type),
                        geminiStatus: .testing,
                        antigravityStatus: .testing
                    ))
                }

                let ports = try allocateLocalPorts(count: batch.count, cursor: &nextPortCursor)
                var portByTag: [String: Int] = [:]
                for (node, port) in zip(batch, ports) {
                    portByTag[node.tag] = port
                }

                let batchBuild = buildValidBatchConfig(
                    root: root,
                    batch: batch,
                    portByTag: portByTag,
                    disableIPv6: forceIPv4
                )

                for invalidTag in batchBuild.invalidTags {
                    let displayType = infosByTag[invalidTag].map { LibboxProxyDisplayType($0.type) } ?? ""
                    onUpdate(NodeUnlockResult(
                        tag: invalidTag,
                        outboundType: displayType,
                        geminiStatus: .unreachable,
                        antigravityStatus: .unreachable,
                        detailMessage: "节点配置无法在内核中加载"
                    ))
                }

                guard let configJSON = batchBuild.configJSON, !batchBuild.validNodes.isEmpty else {
                    continue
                }

                try await BlockingIO.run {
                    try boxHandle.startOrReload(configJSON: configJSON)
                }

                let validBatch = batchBuild.validNodes
                await withTaskGroup(of: Void.self) { group in
                    var launched = 0
                    for node in validBatch {
                        if Task.isCancelled {
                            break
                        }
                        if launched >= maxConcurrency {
                            await group.next()
                        }
                        launched += 1
                        guard let port = portByTag[node.tag] else { continue }
                        let displayType = LibboxProxyDisplayType(node.type)
                        group.addTask {
                            if Task.isCancelled { return }
                            let result = await probeSingleNode(
                                tag: node.tag,
                                outboundType: displayType,
                                proxyPort: port
                            )
                            if !Task.isCancelled {
                                onUpdate(result)
                            }
                        }
                    }
                    await group.waitForAll()
                }
            }
        } onCancel: {
            boxHandle.shutdown()
        }
    }

    // MARK: - Batch Config Construction

    private struct BatchConfigResult {
        let configJSON: String?
        let validNodes: [ProfileConfigPatcher.ProxyNodeDescriptor]
        let invalidTags: [String]
    }

    private static func allocateLocalPorts(count: Int, cursor: inout Int32) throws -> [Int] {
        var ports: [Int] = []
        ports.reserveCapacity(count)
        for _ in 0 ..< count {
            if cursor >= 39000 {
                cursor = 28100
            }
            var freePort: Int32 = 0
            var portError: NSError?
            guard LibboxAvailablePort(cursor, &freePort, &portError) else {
                throw portError ?? NSError(domain: "NodeUnlockChecker", code: -1, userInfo: [
                    NSLocalizedDescriptionKey: "无法分配本地检测端口。",
                ])
            }
            ports.append(Int(freePort))
            cursor = freePort + 1
        }
        return ports
    }

    private static func buildValidBatchConfig(
        root: [String: Any],
        batch: [ProfileConfigPatcher.ProxyNodeDescriptor],
        portByTag: [String: Int],
        disableIPv6: Bool
    ) -> BatchConfigResult {
        if let fullJSON = buildProbeConfigJSON(
            root: root,
            targetTags: batch.map(\.tag),
            portByTag: portByTag,
            disableIPv6: disableIPv6,
            restrictToClosure: false
        ), checkConfig(fullJSON) {
            return BatchConfigResult(configJSON: fullJSON, validNodes: batch, invalidTags: [])
        }

        if let scopedJSON = buildProbeConfigJSON(
            root: root,
            targetTags: batch.map(\.tag),
            portByTag: portByTag,
            disableIPv6: disableIPv6,
            restrictToClosure: true
        ), checkConfig(scopedJSON) {
            return BatchConfigResult(configJSON: scopedJSON, validNodes: batch, invalidTags: [])
        }

        var validNodes: [ProfileConfigPatcher.ProxyNodeDescriptor] = []
        var invalidTags: [String] = []
        for node in batch {
            if let singleJSON = buildProbeConfigJSON(
                root: root,
                targetTags: [node.tag],
                portByTag: portByTag,
                disableIPv6: disableIPv6,
                restrictToClosure: true
            ), checkConfig(singleJSON) {
                validNodes.append(node)
            } else {
                invalidTags.append(node.tag)
            }
        }

        guard !validNodes.isEmpty else {
            return BatchConfigResult(configJSON: nil, validNodes: [], invalidTags: invalidTags)
        }
        let validJSON = buildProbeConfigJSON(
            root: root,
            targetTags: validNodes.map(\.tag),
            portByTag: portByTag,
            disableIPv6: disableIPv6,
            restrictToClosure: true
        )
        return BatchConfigResult(configJSON: validJSON, validNodes: validNodes, invalidTags: invalidTags)
    }

    private static func checkConfig(_ json: String) -> Bool {
        var error: NSError?
        return LibboxCheckConfig(json, &error)
    }

    private static func buildProbeConfigJSON(
        root: [String: Any],
        targetTags: [String],
        portByTag: [String: Int],
        disableIPv6: Bool,
        restrictToClosure: Bool
    ) -> String? {
        guard let rawOutbounds = root["outbounds"] as? [[String: Any]] else { return nil }
        let dnsStrategy = disableIPv6 ? "ipv4_only" : "prefer_ipv4"
        let dnsResolver: [String: Any] = [
            "server": "__probe_dns__",
            "strategy": dnsStrategy,
        ]

        let filteredOutbounds: [[String: Any]]
        if restrictToClosure {
            let needed = collectOutboundClosure(targetTags: targetTags, outbounds: rawOutbounds)
            filteredOutbounds = rawOutbounds.filter { outbound in
                guard let tag = outbound["tag"] as? String else { return false }
                let type = (outbound["type"] as? String)?.lowercased() ?? ""
                if type == "dns" || type == "block" { return false }
                return needed.contains(tag)
            }
        } else {
            filteredOutbounds = rawOutbounds.filter { outbound in
                let type = (outbound["type"] as? String)?.lowercased() ?? ""
                return type != "dns" && type != "block"
            }
        }

        var sanitizedOutbounds: [[String: Any]] = []
        var directTag: String?
        for var outbound in filteredOutbounds {
            let type = (outbound["type"] as? String)?.lowercased() ?? ""
            if type == "direct", let tag = outbound["tag"] as? String, !tag.isEmpty, directTag == nil {
                directTag = tag
            }
            if outbound["domain_resolver"] != nil {
                outbound["domain_resolver"] = dnsResolver
            }
            if outbound["domain_strategy"] != nil {
                if disableIPv6 {
                    outbound["domain_strategy"] = "ipv4_only"
                } else {
                    outbound.removeValue(forKey: "domain_strategy")
                }
            }
            sanitizedOutbounds.append(outbound)
        }

        let resolvedDirectTag: String
        if let directTag {
            resolvedDirectTag = directTag
        } else {
            resolvedDirectTag = "__probe_direct__"
            sanitizedOutbounds.append([
                "type": "direct",
                "tag": resolvedDirectTag,
            ])
        }

        var inbounds: [[String: Any]] = []
        var rules: [[String: Any]] = []
        for (index, tag) in targetTags.enumerated() {
            guard let port = portByTag[tag] else { continue }
            let inboundTag = "__probe_in_\(index)__"
            inbounds.append([
                "type": "http",
                "tag": inboundTag,
                "listen": "127.0.0.1",
                "listen_port": port,
            ])
            rules.append([
                "inbound": inboundTag,
                "outbound": tag,
            ])
        }

        var probeRoot: [String: Any] = [
            "log": ["disabled": true],
            "dns": [
                "servers": [
                    [
                        "type": "https",
                        "server": "223.5.5.5",
                        "tag": "__probe_dns__",
                    ],
                ],
                "final": "__probe_dns__",
                "strategy": dnsStrategy,
            ],
            "inbounds": inbounds,
            "outbounds": sanitizedOutbounds,
            "route": [
                "auto_detect_interface": true,
                "default_domain_resolver": dnsResolver,
                "rules": rules,
                "final": resolvedDirectTag,
            ],
        ]

        if let certProviders = root["certificate_providers"] {
            probeRoot["certificate_providers"] = certProviders
        }
        if let endpoints = root["endpoints"] as? [[String: Any]] {
            let wireguardEndpoints: [[String: Any]] = endpoints.compactMap { endpoint in
                guard (endpoint["type"] as? String)?.lowercased() == "wireguard" else { return nil }
                var copy = endpoint
                if copy["domain_resolver"] != nil {
                    copy["domain_resolver"] = dnsResolver
                }
                return copy
            }
            if !wireguardEndpoints.isEmpty {
                probeRoot["endpoints"] = wireguardEndpoints
            }
        }

        guard let data = try? JSONSerialization.data(withJSONObject: probeRoot, options: []),
              let text = String(data: data, encoding: .utf8)
        else {
            return nil
        }
        return text
    }

    private static func collectOutboundClosure(targetTags: [String], outbounds: [[String: Any]]) -> Set<String> {
        var byTag: [String: [String: Any]] = [:]
        for outbound in outbounds {
            if let tag = outbound["tag"] as? String, !tag.isEmpty {
                byTag[tag] = outbound
            }
        }
        var visited = Set<String>()
        var queue = targetTags
        while let current = queue.popLast() {
            guard visited.insert(current).inserted, let obj = byTag[current] else { continue }
            if let detour = obj["detour"] as? String, !detour.isEmpty {
                queue.append(detour)
            }
            if let members = obj["outbounds"] as? [String] {
                queue.append(contentsOf: members)
            }
        }
        return visited
    }

    // MARK: - Per-Node HTTP Probing

    private enum EndpointOutcome {
        case ok
        case unsupportedRegion
        case riskBlocked
        case unreachable(String)
    }

    private struct CloudCodeProbe {
        let outcome: EndpointOutcome
        let latencyMs: Int?
    }

    private struct GeminiWebProbe {
        let outcome: EndpointOutcome
        let iso3Region: String?
        let explicitFlag: Bool?
    }

    private static func makeProxySession(
        port: Int,
        followRedirects: Bool,
        requestTimeout: TimeInterval = 8,
        resourceTimeout: TimeInterval = 12
    ) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = requestTimeout
        config.timeoutIntervalForResource = resourceTimeout
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil

        if #available(iOS 17.0, macOS 14.0, tvOS 17.0, *) {
            if let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) {
                let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: nwPort)
                config.proxyConfigurations = [ProxyConfiguration(httpCONNECTProxy: endpoint)]
            }
        } else {
            #if !os(tvOS)
                config.connectionProxyDictionary = [
                    "HTTPEnable": 1,
                    "HTTPProxy": "127.0.0.1",
                    "HTTPPort": port,
                    "HTTPSEnable": 1,
                    "HTTPSProxy": "127.0.0.1",
                    "HTTPSPort": port,
                ]
            #endif
        }

        if followRedirects {
            return URLSession(configuration: config)
        }
        return URLSession(configuration: config, delegate: NoRedirectSessionDelegate(), delegateQueue: nil)
    }

    private static func probeSingleNode(
        tag: String,
        outboundType: String,
        proxyPort: Int,
        requestTimeout: TimeInterval = 8,
        resourceTimeout: TimeInterval = 12,
        retryCloudCodeOnPartialSuccess: Bool = false
    ) async -> NodeUnlockResult {
        let redirectSession = makeProxySession(
            port: proxyPort,
            followRedirects: true,
            requestTimeout: requestTimeout,
            resourceTimeout: resourceTimeout
        )
        let noRedirectSession = makeProxySession(
            port: proxyPort,
            followRedirects: false,
            requestTimeout: requestTimeout,
            resourceTimeout: resourceTimeout
        )
        defer {
            redirectSession.invalidateAndCancel()
            noRedirectSession.invalidateAndCancel()
        }

        // Phase A: lightweight parallel probes (API + 0-byte redirect + HEAD)
        async let cloudCodeTask = probeCloudCode(session: redirectSession)
        async let aiStudioTask = probeAIStudio(session: noRedirectSession)
        async let antigravitySiteTask = probeAntigravitySite(session: noRedirectSession)

        var cloudCode = await cloudCodeTask
        let aiStudio = await aiStudioTask
        let antigravitySite = await antigravitySiteTask

        let allPhaseAUnreachable: Bool = {
            if case .unreachable = cloudCode.outcome,
               case .unreachable = aiStudio,
               case .unreachable = antigravitySite
            {
                return true
            }
            return false
        }()

        if allPhaseAUnreachable {
            let reason: String
            if case let .unreachable(msg) = cloudCode.outcome, !msg.isEmpty {
                reason = msg
            } else {
                reason = "连接超时或节点不可达"
            }
            return NodeUnlockResult(
                tag: tag,
                outboundType: outboundType,
                geminiStatus: .unreachable,
                antigravityStatus: .unreachable,
                latencyMs: cloudCode.latencyMs,
                detailMessage: reason
            )
        }

        if retryCloudCodeOnPartialSuccess, case .unreachable = cloudCode.outcome {
            cloudCode = await probeCloudCode(session: redirectSession)
        }

        // Phase B: Google internal GeoIP + Gemini web verification
        let geminiWeb = await probeGeminiWeb(session: redirectSession)
        var resolvedRegion = geminiWeb.iso3Region.flatMap(RegionMapper.fromISO3)
        if resolvedRegion == nil {
            resolvedRegion = await probeGoogleTermsRegion(session: redirectSession)
        }

        let regionCode = resolvedRegion?.iso2 ?? ""
        let regionName = resolvedRegion?.chineseName ?? ""

        // Evaluate Gemini
        let geminiStatus = evaluateGeminiStatus(
            aiStudio: aiStudio,
            geminiWeb: geminiWeb,
            regionCode: regionCode
        )

        // Evaluate Antigravity
        let antigravityStatus = evaluateAntigravityStatus(
            cloudCode: cloudCode.outcome,
            antigravitySite: antigravitySite,
            geminiWeb: geminiWeb.outcome,
            regionCode: regionCode
        )

        let detail = buildDetailMessage(
            geminiStatus: geminiStatus,
            antigravityStatus: antigravityStatus,
            regionCode: regionCode,
            regionName: regionName,
            cloudCodeOutcome: cloudCode.outcome
        )

        return NodeUnlockResult(
            tag: tag,
            outboundType: outboundType,
            geminiStatus: geminiStatus,
            antigravityStatus: antigravityStatus,
            regionCode: regionCode,
            regionName: regionName,
            latencyMs: cloudCode.latencyMs,
            detailMessage: detail
        )
    }

    private static func probeCloudCode(session: URLSession) async -> CloudCodeProbe {
        guard let url = URL(string: "https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist") else {
            return CloudCodeProbe(outcome: .unreachable("无效地址"), latencyMs: nil)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data("{}".utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")

        let startNanos = DispatchTime.now().uptimeNanoseconds
        do {
            let (data, response) = try await session.data(for: request)
            let elapsedNanos = DispatchTime.now().uptimeNanoseconds &- startNanos
            let ms = max(1, Int(elapsedNanos / 1_000_000))
            guard let http = response as? HTTPURLResponse else {
                return CloudCodeProbe(outcome: .unreachable("响应异常"), latencyMs: ms)
            }
            let body = String(data: data, encoding: .utf8) ?? ""
            let lowerBody = body.lowercased()
            let finalURL = http.url?.absoluteString.lowercased() ?? ""

            if http.statusCode == 429 || finalURL.contains("/sorry/") || lowerBody.contains("unusual traffic") {
                return CloudCodeProbe(outcome: .riskBlocked, latencyMs: ms)
            }
            if http.statusCode == 401 || http.statusCode == 200 {
                return CloudCodeProbe(outcome: .ok, latencyMs: ms)
            }
            if http.statusCode == 400 || http.statusCode == 403 {
                if lowerBody.contains("location") || lowerBody.contains("failed_precondition") || lowerBody.contains("not supported") || lowerBody.contains("region") {
                    return CloudCodeProbe(outcome: .unsupportedRegion, latencyMs: ms)
                }
                if lowerBody.contains("unauthenticated") {
                    return CloudCodeProbe(outcome: .ok, latencyMs: ms)
                }
                return CloudCodeProbe(outcome: .riskBlocked, latencyMs: ms)
            }
            return CloudCodeProbe(outcome: .unreachable("HTTP \(http.statusCode)"), latencyMs: ms)
        } catch {
            return CloudCodeProbe(outcome: .unreachable(shortError(error)), latencyMs: nil)
        }
    }

    private static func probeAIStudio(session: URLSession) async -> EndpointOutcome {
        guard let url = URL(string: "https://aistudio.google.com/") else {
            return .unreachable("无效地址")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .unreachable("响应异常")
            }
            let location = (http.value(forHTTPHeaderField: "Location") ?? "").lowercased()
            if http.statusCode == 429 || location.contains("google.com/sorry") {
                return .riskBlocked
            }
            if location.contains("available-regions") || location.contains("unsupported") {
                return .unsupportedRegion
            }
            if location.contains("/welcome") || location.contains("/app") || location.contains("accounts.google.com") {
                return .ok
            }
            if http.statusCode == 200 {
                let body = (String(data: data.prefix(32768), encoding: .utf8) ?? "").lowercased()
                if body.contains("available-regions") || body.contains("not available in your country") {
                    return .unsupportedRegion
                }
                return .ok
            }
            if http.statusCode == 403 {
                return .riskBlocked
            }
            return .unreachable("HTTP \(http.statusCode)")
        } catch {
            return .unreachable(shortError(error))
        }
    }

    private static func probeAntigravitySite(session: URLSession) async -> EndpointOutcome {
        guard let url = URL(string: "https://antigravity.google/") else {
            return .unreachable("无效地址")
        }
        var headReq = URLRequest(url: url)
        headReq.httpMethod = "HEAD"
        headReq.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")

        if let outcome = await executeSiteProbe(session: session, request: headReq, allowMethodFallback: true) {
            return outcome
        }

        var rangeReq = URLRequest(url: url)
        rangeReq.httpMethod = "GET"
        rangeReq.setValue("bytes=0-63", forHTTPHeaderField: "Range")
        rangeReq.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
        return await executeSiteProbe(session: session, request: rangeReq, allowMethodFallback: false) ?? .unreachable("无法访问 antigravity.google")
    }

    private static func executeSiteProbe(
        session: URLSession,
        request: URLRequest,
        allowMethodFallback: Bool
    ) async -> EndpointOutcome? {
        do {
            let (_, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return allowMethodFallback ? nil : .unreachable("响应异常")
            }
            let location = (http.value(forHTTPHeaderField: "Location") ?? "").lowercased()
            if http.statusCode == 429 || location.contains("google.com/sorry") {
                return .riskBlocked
            }
            if http.statusCode == 405, allowMethodFallback {
                return nil
            }
            if (200 ... 399).contains(http.statusCode) {
                return .ok
            }
            if http.statusCode == 403 {
                return .riskBlocked
            }
            return .unreachable("HTTP \(http.statusCode)")
        } catch {
            if allowMethodFallback {
                return nil
            }
            return .unreachable(shortError(error))
        }
    }

    private static func probeGeminiWeb(session: URLSession) async -> GeminiWebProbe {
        guard let url = URL(string: "https://gemini.google.com/?hl=en") else {
            return GeminiWebProbe(outcome: .unreachable("无效地址"), iso3Region: nil, explicitFlag: nil)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return GeminiWebProbe(outcome: .unreachable("响应异常"), iso3Region: nil, explicitFlag: nil)
            }
            let finalURL = (http.url?.absoluteString ?? "").lowercased()
            let body = String(data: data, encoding: .utf8) ?? ""
            let iso3 = extractISO3Country(from: body)

            if http.statusCode == 429 || finalURL.contains("google.com/sorry") {
                return GeminiWebProbe(outcome: .riskBlocked, iso3Region: iso3, explicitFlag: nil)
            }
            if finalURL.contains("/faq") || finalURL.contains("support.google.com") || finalURL.contains("available-regions") {
                return GeminiWebProbe(outcome: .unsupportedRegion, iso3Region: iso3, explicitFlag: false)
            }
            if http.statusCode == 403 {
                return GeminiWebProbe(outcome: .riskBlocked, iso3Region: iso3, explicitFlag: nil)
            }
            guard (200 ... 299).contains(http.statusCode) else {
                return GeminiWebProbe(outcome: .unreachable("HTTP \(http.statusCode)"), iso3Region: iso3, explicitFlag: nil)
            }

            let flag = parseGeminiEligibilityFlag(from: body)
            if flag == false || body.localizedCaseInsensitiveContains("isn't currently supported") {
                return GeminiWebProbe(outcome: .unsupportedRegion, iso3Region: iso3, explicitFlag: false)
            }
            return GeminiWebProbe(outcome: .ok, iso3Region: iso3, explicitFlag: flag)
        } catch {
            return GeminiWebProbe(outcome: .unreachable(shortError(error)), iso3Region: nil, explicitFlag: nil)
        }
    }

    private static func probeGoogleTermsRegion(session: URLSession) async -> RegionMapper.RegionInfo? {
        guard let url = URL(string: "https://policies.google.com/terms?hl=en") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200 ... 299).contains(http.statusCode),
              let body = String(data: data, encoding: .utf8)
        else {
            return nil
        }
        guard let countryName = extractTermsCountryName(from: body) else {
            return nil
        }
        return RegionMapper.fromEnglishName(countryName)
    }

    // MARK: - HTML & Verdict Parsing

    private static func extractISO3Country(from body: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #",2,1,200,"([A-Z]{3})""#) else { return nil }
        let range = NSRange(body.startIndex ..< body.endIndex, in: body)
        guard let match = regex.firstMatch(in: body, range: range),
              match.numberOfRanges >= 2,
              let captureRange = Range(match.range(at: 1), in: body)
        else {
            return nil
        }
        return String(body[captureRange])
    }

    private static func parseGeminiEligibilityFlag(from body: String) -> Bool? {
        if body.contains(#"\"45631641\":true"#) || body.contains(#""45631641":true"#) || body.contains("45631641,null,true") {
            return true
        }
        if body.contains(#"\"45631641\":false"#) || body.contains(#""45631641":false"#) || body.contains("45631641,null,false") {
            return false
        }
        return nil
    }

    private static func extractTermsCountryName(from body: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"Country version:</(?:a|span)>\s*([^<]+)</p>"#) else {
            return nil
        }
        let range = NSRange(body.startIndex ..< body.endIndex, in: body)
        guard let match = regex.firstMatch(in: body, range: range),
              match.numberOfRanges >= 2,
              let captureRange = Range(match.range(at: 1), in: body)
        else {
            return nil
        }
        return String(body[captureRange]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func evaluateGeminiStatus(
        aiStudio: EndpointOutcome,
        geminiWeb: GeminiWebProbe,
        regionCode: String
    ) -> ServiceUnlockStatus {
        if case .riskBlocked = geminiWeb.outcome {
            return .riskBlocked
        }
        if case .riskBlocked = aiStudio {
            return .riskBlocked
        }
        if !regionCode.isEmpty, geminiUnsupportedISO2.contains(regionCode) {
            return .unsupportedRegion
        }
        if case .unsupportedRegion = geminiWeb.outcome {
            return .unsupportedRegion
        }
        if case .unsupportedRegion = aiStudio {
            return .unsupportedRegion
        }
        if geminiWeb.explicitFlag == true {
            return .available
        }
        if case .ok = geminiWeb.outcome, case .ok = aiStudio {
            return .available
        }
        if case .ok = aiStudio, case .unreachable = geminiWeb.outcome {
            return .available
        }
        if case .ok = geminiWeb.outcome, geminiWeb.explicitFlag != false {
            return .available
        }
        return .unreachable
    }

    private static func evaluateAntigravityStatus(
        cloudCode: EndpointOutcome,
        antigravitySite: EndpointOutcome,
        geminiWeb: EndpointOutcome,
        regionCode: String
    ) -> ServiceUnlockStatus {
        if case .unreachable = cloudCode {
            return .unreachable
        }
        if case .unreachable = antigravitySite {
            return .unreachable
        }
        if case .riskBlocked = cloudCode {
            return .riskBlocked
        }
        if case .riskBlocked = antigravitySite {
            return .riskBlocked
        }
        if case .riskBlocked = geminiWeb {
            return .riskBlocked
        }
        if case .unsupportedRegion = cloudCode {
            return .unsupportedRegion
        }
        if !regionCode.isEmpty, antigravityUnsupportedISO2.contains(regionCode) {
            return .unsupportedRegion
        }
        return .available
    }

    private static func buildDetailMessage(
        geminiStatus: ServiceUnlockStatus,
        antigravityStatus: ServiceUnlockStatus,
        regionCode: String,
        regionName: String,
        cloudCodeOutcome: EndpointOutcome
    ) -> String {
        if regionCode == "CN" {
            return "Google 归属地识别为 CN（送中）"
        }
        if geminiStatus == .available, antigravityStatus == .available {
            return ""
        }
        if geminiStatus == .unsupportedRegion, antigravityStatus == .available {
            let label = regionName.isEmpty ? regionCode : regionName
            return label.isEmpty ? "当前地区仅支持 Antigravity，暂不支持 Gemini" : "\(label)地区支持 Antigravity，暂不支持 Gemini"
        }
        if geminiStatus == .riskBlocked || antigravityStatus == .riskBlocked {
            return "触发 Google 验证码或 IP 风控拦截"
        }
        if geminiStatus == .unsupportedRegion || antigravityStatus == .unsupportedRegion {
            let label = regionName.isEmpty ? regionCode : regionName
            return label.isEmpty ? "Google 判定当前出口地区不受支持" : "Google 识别为 \(label)，不在支持地区内"
        }
        if case let .unreachable(reason) = cloudCodeOutcome, !reason.isEmpty {
            return reason
        }
        return "部分目标服务不可达"
    }

    private static func shortError(_ error: Error) -> String {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            switch nsError.code {
            case NSURLErrorTimedOut:
                return "请求超时"
            case NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost:
                return "连接中断"
            case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted:
                return "TLS 握手失败"
            default:
                break
            }
        }
        return nsError.localizedDescription
    }
}

// MARK: - Redirect & Region Helpers

private final class NoRedirectSessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _: URLSession,
        task _: URLSessionTask,
        willPerformHTTPRedirection _: HTTPURLResponse,
        newRequest _: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

private enum RegionMapper {
    struct RegionInfo {
        let iso2: String
        let chineseName: String
    }

    private static let iso3Table: [String: RegionInfo] = [
        "USA": RegionInfo(iso2: "US", chineseName: "美国"),
        "JPN": RegionInfo(iso2: "JP", chineseName: "日本"),
        "SGP": RegionInfo(iso2: "SG", chineseName: "新加坡"),
        "TWN": RegionInfo(iso2: "TW", chineseName: "台湾"),
        "HKG": RegionInfo(iso2: "HK", chineseName: "香港"),
        "MAC": RegionInfo(iso2: "MO", chineseName: "澳门"),
        "CHN": RegionInfo(iso2: "CN", chineseName: "中国大陆"),
        "KOR": RegionInfo(iso2: "KR", chineseName: "韩国"),
        "GBR": RegionInfo(iso2: "GB", chineseName: "英国"),
        "DEU": RegionInfo(iso2: "DE", chineseName: "德国"),
        "FRA": RegionInfo(iso2: "FR", chineseName: "法国"),
        "NLD": RegionInfo(iso2: "NL", chineseName: "荷兰"),
        "CAN": RegionInfo(iso2: "CA", chineseName: "加拿大"),
        "AUS": RegionInfo(iso2: "AU", chineseName: "澳大利亚"),
        "NZL": RegionInfo(iso2: "NZ", chineseName: "新西兰"),
        "IND": RegionInfo(iso2: "IN", chineseName: "印度"),
        "MYS": RegionInfo(iso2: "MY", chineseName: "马来西亚"),
        "THA": RegionInfo(iso2: "TH", chineseName: "泰国"),
        "VNM": RegionInfo(iso2: "VN", chineseName: "越南"),
        "PHL": RegionInfo(iso2: "PH", chineseName: "菲律宾"),
        "IDN": RegionInfo(iso2: "ID", chineseName: "印尼"),
        "TUR": RegionInfo(iso2: "TR", chineseName: "土耳其"),
        "ARE": RegionInfo(iso2: "AE", chineseName: "阿联酋"),
        "BRA": RegionInfo(iso2: "BR", chineseName: "巴西"),
        "ARG": RegionInfo(iso2: "AR", chineseName: "阿根廷"),
        "CHL": RegionInfo(iso2: "CL", chineseName: "智利"),
        "MEX": RegionInfo(iso2: "MX", chineseName: "墨西哥"),
        "ITA": RegionInfo(iso2: "IT", chineseName: "意大利"),
        "ESP": RegionInfo(iso2: "ES", chineseName: "西班牙"),
        "CHE": RegionInfo(iso2: "CH", chineseName: "瑞士"),
        "SWE": RegionInfo(iso2: "SE", chineseName: "瑞典"),
        "NOR": RegionInfo(iso2: "NO", chineseName: "挪威"),
        "FIN": RegionInfo(iso2: "FI", chineseName: "芬兰"),
        "POL": RegionInfo(iso2: "PL", chineseName: "波兰"),
        "IRL": RegionInfo(iso2: "IE", chineseName: "爱尔兰"),
        "AUT": RegionInfo(iso2: "AT", chineseName: "奥地利"),
        "BEL": RegionInfo(iso2: "BE", chineseName: "比利时"),
        "LUX": RegionInfo(iso2: "LU", chineseName: "卢森堡"),
        "UKR": RegionInfo(iso2: "UA", chineseName: "乌克兰"),
        "ZAF": RegionInfo(iso2: "ZA", chineseName: "南非"),
        "ISR": RegionInfo(iso2: "IL", chineseName: "以色列"),
        "SAU": RegionInfo(iso2: "SA", chineseName: "沙特"),
        "RUS": RegionInfo(iso2: "RU", chineseName: "俄罗斯"),
        "BLR": RegionInfo(iso2: "BY", chineseName: "白俄罗斯"),
        "IRN": RegionInfo(iso2: "IR", chineseName: "伊朗"),
        "PRK": RegionInfo(iso2: "KP", chineseName: "朝鲜"),
        "SYR": RegionInfo(iso2: "SY", chineseName: "叙利亚"),
        "CUB": RegionInfo(iso2: "CU", chineseName: "古巴"),
    ]

    private static let englishNameTable: [String: RegionInfo] = [
        "united states": RegionInfo(iso2: "US", chineseName: "美国"),
        "japan": RegionInfo(iso2: "JP", chineseName: "日本"),
        "singapore": RegionInfo(iso2: "SG", chineseName: "新加坡"),
        "taiwan": RegionInfo(iso2: "TW", chineseName: "台湾"),
        "hong kong": RegionInfo(iso2: "HK", chineseName: "香港"),
        "macao": RegionInfo(iso2: "MO", chineseName: "澳门"),
        "macau": RegionInfo(iso2: "MO", chineseName: "澳门"),
        "china": RegionInfo(iso2: "CN", chineseName: "中国大陆"),
        "south korea": RegionInfo(iso2: "KR", chineseName: "韩国"),
        "united kingdom": RegionInfo(iso2: "GB", chineseName: "英国"),
        "germany": RegionInfo(iso2: "DE", chineseName: "德国"),
        "france": RegionInfo(iso2: "FR", chineseName: "法国"),
        "netherlands": RegionInfo(iso2: "NL", chineseName: "荷兰"),
        "canada": RegionInfo(iso2: "CA", chineseName: "加拿大"),
        "australia": RegionInfo(iso2: "AU", chineseName: "澳大利亚"),
        "india": RegionInfo(iso2: "IN", chineseName: "印度"),
        "malaysia": RegionInfo(iso2: "MY", chineseName: "马来西亚"),
        "thailand": RegionInfo(iso2: "TH", chineseName: "泰国"),
        "vietnam": RegionInfo(iso2: "VN", chineseName: "越南"),
        "philippines": RegionInfo(iso2: "PH", chineseName: "菲律宾"),
        "indonesia": RegionInfo(iso2: "ID", chineseName: "印尼"),
        "turkey": RegionInfo(iso2: "TR", chineseName: "土耳其"),
        "türkiye": RegionInfo(iso2: "TR", chineseName: "土耳其"),
        "united arab emirates": RegionInfo(iso2: "AE", chineseName: "阿联酋"),
        "brazil": RegionInfo(iso2: "BR", chineseName: "巴西"),
        "argentina": RegionInfo(iso2: "AR", chineseName: "阿根廷"),
        "russia": RegionInfo(iso2: "RU", chineseName: "俄罗斯"),
        "belarus": RegionInfo(iso2: "BY", chineseName: "白俄罗斯"),
        "iran": RegionInfo(iso2: "IR", chineseName: "伊朗"),
        "north korea": RegionInfo(iso2: "KP", chineseName: "朝鲜"),
        "syria": RegionInfo(iso2: "SY", chineseName: "叙利亚"),
        "cuba": RegionInfo(iso2: "CU", chineseName: "古巴"),
    ]

    static func fromISO3(_ raw: String) -> RegionInfo {
        let code = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if let mapped = iso3Table[code] {
            return mapped
        }
        return RegionInfo(iso2: code, chineseName: code)
    }

    static func fromEnglishName(_ raw: String) -> RegionInfo? {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return nil }
        if let mapped = englishNameTable[normalized] {
            return mapped
        }
        let englishLocale = Locale(identifier: "en_US")
        let chineseLocale = Locale(identifier: "zh_Hans")
        let regionCodes: [String]
        if #available(iOS 16.0, macOS 13.0, tvOS 16.0, *) {
            regionCodes = Locale.Region.isoRegions.map(\.identifier)
        } else {
            regionCodes = Locale.isoRegionCodes
        }
        for id in regionCodes {
            guard id.count == 2 else { continue }
            if englishLocale.localizedString(forRegionCode: id)?.lowercased() == normalized {
                let cn = chineseLocale.localizedString(forRegionCode: id) ?? id
                return RegionInfo(iso2: id.uppercased(), chineseName: cn)
            }
        }
        return RegionInfo(iso2: raw, chineseName: raw)
    }
}

// MARK: - Ephemeral Libbox CommandServer Handle & Platform Interface

private final class ProbeServerHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var server: LibboxCommandServer?
    private let platformInterface: ProbePlatformInterface

    init(server: LibboxCommandServer, platformInterface: ProbePlatformInterface) {
        self.server = server
        self.platformInterface = platformInterface
    }

    func startOrReload(configJSON: String) throws {
        lock.lock()
        let activeServer = server
        lock.unlock()
        guard let activeServer else {
            throw CancellationError()
        }
        try activeServer.startOrReloadService(configJSON, options: LibboxOverrideOptions())
    }

    func shutdown() {
        lock.lock()
        let activeServer = server
        server = nil
        lock.unlock()
        guard let activeServer else { return }
        try? activeServer.closeService()
        activeServer.close()
        platformInterface.reset()
    }
}

private final class ProbePlatformInterface: NSObject, LibboxPlatformInterfaceProtocol, LibboxCommandServerHandlerProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var nwMonitor: NWPathMonitor?
    private var lastNetworkPath: String?

    func reset() {
        lock.lock()
        let monitor = nwMonitor
        nwMonitor = nil
        lastNetworkPath = nil
        lock.unlock()
        monitor?.cancel()
    }

    private static func isTunnelOrLoopback(_ name: String) -> Bool {
        name.hasPrefix("utun") || name.hasPrefix("ipsec") || name.hasPrefix("ppp") || name.hasPrefix("lo")
    }

    private static func physicalInterfaces(in path: NWPath) -> [NWInterface] {
        guard path.status != .unsatisfied else { return [] }
        let nonTunnel = path.availableInterfaces.filter { !isTunnelOrLoopback($0.name) }
        let preferred = nonTunnel.filter { $0.type == .wifi || $0.type == .wiredEthernet || $0.type == .cellular }
        return preferred.isEmpty ? nonTunnel : preferred
    }

    func openTun(_: LibboxTunOptionsProtocol?, ret0_ _: UnsafeMutablePointer<Int32>?) throws {
        throw NSError(domain: "ProbePlatformInterface", code: -1, userInfo: [
            NSLocalizedDescriptionKey: "TUN is not supported in probe mode",
        ])
    }

    func usePlatformAutoDetectControl() -> Bool {
        false
    }

    func autoDetectControl(_: Int32) throws {}

    func findConnectionOwner(_: Int32, sourceAddress _: String?, sourcePort _: Int32, destinationAddress _: String?, destinationPort _: Int32) throws -> LibboxConnectionOwner {
        throw NSError(domain: "ProbePlatformInterface", code: -1, userInfo: [
            NSLocalizedDescriptionKey: "Not implemented",
        ])
    }

    func startDefaultInterfaceMonitor(_ listener: LibboxInterfaceUpdateListenerProtocol?) throws {
        guard let listener else { return }
        let monitor = NWPathMonitor()
        lock.lock()
        nwMonitor?.cancel()
        nwMonitor = monitor
        lock.unlock()

        let semaphore = DispatchSemaphore(value: 0)
        monitor.pathUpdateHandler = { [weak self] path in
            self?.onUpdateDefaultInterface(listener, path)
            semaphore.signal()
            monitor.pathUpdateHandler = { [weak self] path in
                self?.onUpdateDefaultInterface(listener, path)
            }
        }
        monitor.start(queue: DispatchQueue.global(qos: .utility))
        _ = semaphore.wait(timeout: .now() + .seconds(2))
    }

    private func onUpdateDefaultInterface(_ listener: LibboxInterfaceUpdateListenerProtocol, _ path: NWPath) {
        let interfaces = Self.physicalInterfaces(in: path)
        let signature = interfaces.map { "\($0.name)#\($0.index)" }.joined(separator: ",")
        listener.updateNetworkPath(signature)
        lock.lock()
        if signature == lastNetworkPath {
            lock.unlock()
            return
        }
        lastNetworkPath = signature
        lock.unlock()

        guard let defaultInterface = interfaces.first else {
            listener.updateDefaultInterface("", interfaceIndex: -1, isExpensive: false, isConstrained: false)
            return
        }
        listener.updateDefaultInterface(
            defaultInterface.name,
            interfaceIndex: Int32(defaultInterface.index),
            isExpensive: path.isExpensive,
            isConstrained: path.isConstrained
        )
    }

    func closeDefaultInterfaceMonitor(_: LibboxInterfaceUpdateListenerProtocol?) throws {
        reset()
    }

    func getInterfaces() throws -> LibboxNetworkInterfaceIteratorProtocol {
        lock.lock()
        let monitor = nwMonitor
        lock.unlock()
        guard let monitor else {
            return ProbeNetworkInterfaceArray([])
        }
        let interfaces = Self.physicalInterfaces(in: monitor.currentPath).map { it -> LibboxNetworkInterface in
            let interface = LibboxNetworkInterface()
            interface.name = it.name
            interface.index = Int32(it.index)
            switch it.type {
            case .wifi:
                interface.type = LibboxInterfaceTypeWIFI
            case .cellular:
                interface.type = LibboxInterfaceTypeCellular
            case .wiredEthernet:
                interface.type = LibboxInterfaceTypeEthernet
            default:
                interface.type = LibboxInterfaceTypeOther
            }
            return interface
        }
        return ProbeNetworkInterfaceArray(interfaces)
    }

    func underNetworkExtension() -> Bool {
        false
    }

    func includeAllNetworks() -> Bool {
        false
    }

    func clearDNSCache() {}

    func readWIFIState() -> LibboxWIFIState? {
        nil
    }

    func connectSSHAgent(_: UnsafeMutablePointer<Int32>?) throws {
        throw NSError(domain: "ProbePlatformInterface", code: -1, userInfo: [
            NSLocalizedDescriptionKey: "Not supported",
        ])
    }

    func serviceStop() throws {}

    func serviceReload() throws {}

    func getSystemProxyStatus() throws -> LibboxSystemProxyStatus {
        LibboxSystemProxyStatus()
    }

    func setSystemProxyEnabled(_: Bool) throws {}

    func triggerNativeCrash() throws {}

    func writeDebugMessage(_: String?) {}

    func send(_: LibboxNotification?) throws {}

    func cancelNotification(_: String?, typeID _: Int32) throws {}

    func startNeighborMonitor(_: LibboxNeighborUpdateListenerProtocol?) throws {}

    func registerMyInterface(_: String?) {}

    func closeNeighborMonitor(_: LibboxNeighborUpdateListenerProtocol?) throws {}

    func localDNSTransport() -> (any LibboxLocalDNSTransportProtocol)? {
        nil
    }

    func usePlatformShell() -> Bool {
        false
    }

    func checkPlatformShell() throws {
        throw NSError(domain: "ProbePlatformInterface", code: -1, userInfo: [
            NSLocalizedDescriptionKey: "Not supported",
        ])
    }

    func openShellSession(_: LibboxPlatformUser?, command _: String?, environ _: (any LibboxStringIteratorProtocol)?, term _: String?, rows _: Int32, cols _: Int32) throws -> any LibboxShellSessionProtocol {
        throw NSError(domain: "ProbePlatformInterface", code: -1, userInfo: [
            NSLocalizedDescriptionKey: "Not supported",
        ])
    }

    func readSystemSSHHostKey(_ error: NSErrorPointer) -> String {
        error?.pointee = NSError(domain: "ProbePlatformInterface", code: -1, userInfo: [
            NSLocalizedDescriptionKey: "Not supported",
        ])
        return ""
    }

    func lookupSFTPServer(_ error: NSErrorPointer) -> String {
        error?.pointee = NSError(domain: "ProbePlatformInterface", code: -1, userInfo: [
            NSLocalizedDescriptionKey: "Not supported",
        ])
        return ""
    }

    func tailscaleHostname() -> String {
        ""
    }

    func usePlatformBridge() -> Bool {
        false
    }

    func createBridge(_: LibboxBridgeOptions?) throws -> any LibboxBridgeSessionProtocol {
        throw NSError(domain: "ProbePlatformInterface", code: -1, userInfo: [
            NSLocalizedDescriptionKey: "Not supported",
        ])
    }

    func usePlatformAutoRedirect() -> Bool {
        false
    }

    func createAutoRedirect(_: Data?, handler _: (any LibboxAutoRedirectHandlerProtocol)?) throws -> any LibboxAutoRedirectSessionProtocol {
        throw NSError(domain: "ProbePlatformInterface", code: -1, userInfo: [
            NSLocalizedDescriptionKey: "Not supported",
        ])
    }

    func lookupUser(_: String?) throws -> LibboxPlatformUser {
        throw NSError(domain: "ProbePlatformInterface", code: -1, userInfo: [
            NSLocalizedDescriptionKey: "Not supported",
        ])
    }

    private final class ProbeNetworkInterfaceArray: NSObject, LibboxNetworkInterfaceIteratorProtocol {
        private var iterator: IndexingIterator<[LibboxNetworkInterface]>
        private var nextValue: LibboxNetworkInterface?

        init(_ array: [LibboxNetworkInterface]) {
            iterator = array.makeIterator()
        }

        func hasNext() -> Bool {
            nextValue = iterator.next()
            return nextValue != nil
        }

        func next() -> LibboxNetworkInterface? {
            nextValue
        }
    }
}
