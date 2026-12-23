import Foundation
import Libbox

public enum ProfileConfigPatcher {
    public struct ResolvedSmartGroup: Hashable, Identifiable {
        public var group: SmartGroup
        public var tag: String
        public var members: [String]

        public var id: String {
            group.id
        }
    }

    public static func normalizeTunStack(_ config: String, includeAllNetworks: Bool) -> String {
        guard includeAllNetworks, var root = parse(config), var inbounds = root["inbounds"] as? [[String: Any]] else {
            return config
        }
        var changed = false
        for index in inbounds.indices {
            guard (inbounds[index]["type"] as? String) == "tun" else { continue }
            let stack = (inbounds[index]["stack"] as? String)?.lowercased() ?? ""
            guard stack == "system" || stack == "mixed" || stack == "gvisor" else { continue }
            inbounds[index].removeValue(forKey: "stack")
            changed = true
        }
        guard changed else { return config }
        root["inbounds"] = inbounds
        guard let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: data, encoding: .utf8)
        else {
            return config
        }
        return text
    }

    public static func rebindOccupiedListeners(_ config: String) -> String {
        guard var root = parse(config), var inbounds = root["inbounds"] as? [[String: Any]] else {
            return config
        }
        var changed = false
        var nextPort = 17901
        for index in inbounds.indices {
            let type = (inbounds[index]["type"] as? String)?.lowercased() ?? ""
            guard type == "mixed" || type == "http" || type == "socks" else { continue }
            guard let port = (inbounds[index]["listen_port"] as? NSNumber)?.intValue, port > 0 else { continue }
            guard !isPortFree(UInt16(port)) else { continue }
            guard let free = nextFreePort(from: &nextPort) else { continue }
            inbounds[index]["listen_port"] = free
            changed = true
        }
        if moveTunToEnd(&inbounds) {
            changed = true
        }
        guard changed else { return config }
        root["inbounds"] = inbounds
        guard let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: data, encoding: .utf8)
        else {
            return config
        }
        return text
    }

    private static func nextFreePort(from start: inout Int) -> Int? {
        while start < 18000 {
            let candidate = start
            start += 1
            if candidate > 0, candidate <= Int(UInt16.max), isPortFree(UInt16(candidate)) {
                return candidate
            }
        }
        return nil
    }

    private static func moveTunToEnd(_ inbounds: inout [[String: Any]]) -> Bool {
        guard let firstTun = inbounds.firstIndex(where: { ($0["type"] as? String)?.lowercased() == "tun" }) else {
            return false
        }
        let listenerFollowsTun = inbounds[firstTun...].contains { inbound in
            let type = (inbound["type"] as? String)?.lowercased() ?? ""
            return type == "mixed" || type == "http" || type == "socks"
        }
        guard listenerFollowsTun else { return false }
        let tuns = inbounds.filter { ($0["type"] as? String)?.lowercased() == "tun" }
        let others = inbounds.filter { ($0["type"] as? String)?.lowercased() != "tun" }
        inbounds = others + tuns
        return true
    }

    private static func isPortFree(_ port: UInt16) -> Bool {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        var timeout = timeval(tv_sec: 0, tv_usec: 200_000)
        setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if connected == 0 {
            return false
        }
        return errno == ECONNREFUSED
    }

    public static let preferredClashMode = "智能首选"
    public static let whitelistClashMode = "白名单"

    public static func clashModes(in config: String) -> [String] {
        guard let root = parse(config) else { return [] }
        return clashModes(in: root)
    }

    public static func resolveClashMode(_ stored: String, modes _: [String]) -> String {
        let trimmed = stored.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? preferredClashMode : trimmed
    }

    public static func applyClashMode(_ config: String, preferred: String) -> String {
        guard var root = parse(config) else { return config }
        let resolved = resolveClashMode(preferred, modes: clashModes(in: root))
        guard !resolved.isEmpty else { return config }
        var experimental = root["experimental"] as? [String: Any] ?? [:]
        var clashAPI = experimental["clash_api"] as? [String: Any] ?? [:]
        if (clashAPI["default_mode"] as? String) == resolved {
            return config
        }
        clashAPI["default_mode"] = resolved
        experimental["clash_api"] = clashAPI
        root["experimental"] = experimental
        guard let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: data, encoding: .utf8)
        else {
            return config
        }
        return text
    }

    private static func clashModes(in root: [String: Any]) -> [String] {
        var modes: [String] = []
        if let route = root["route"] as? [String: Any] {
            collectClashModes(route["rules"], into: &modes)
        }
        if let dns = root["dns"] as? [String: Any] {
            collectClashModes(dns["rules"], into: &modes)
        }
        return modes
    }

    private static func collectClashModes(_ value: Any?, into modes: inout [String]) {
        if let rules = value as? [Any] {
            for rule in rules {
                collectClashModes(rule, into: &modes)
            }
            return
        }
        guard let rule = value as? [String: Any] else { return }
        if let mode = rule["clash_mode"] as? String {
            let trimmed = mode.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !modes.contains(trimmed) {
                modes.append(trimmed)
            }
        }
        collectClashModes(rule["rules"], into: &modes)
    }

    public struct ProxyNodeDescriptor: Hashable, Sendable {
        public let tag: String
        public let type: String

        public init(tag: String, type: String) {
            self.tag = tag
            self.type = type
        }
    }

    public static func parseConfigObject(_ config: String) -> [String: Any]? {
        parse(config)
    }

    public static func proxyNodeInfos(in config: String) -> [ProxyNodeDescriptor] {
        guard let root = parse(config) else { return [] }
        return (outboundObjects(in: root) ?? []).compactMap { outbound in
            guard let tag = outbound["tag"] as? String, !tag.isEmpty else { return nil }
            let type = outbound["type"] as? String ?? ""
            guard kind(of: type) == .proxy else { return nil }
            return ProxyNodeDescriptor(tag: tag, type: type)
        }
    }

    public static func proxyNodeNames(in config: String) -> [String] {
        guard let root = parse(config) else { return [] }
        return proxyNodes(in: root).map(\.tag)
    }

    public static func applyDisableIPv6(_ config: String, enabled: Bool) -> String {
        guard enabled, var root = parse(config) else { return config }

        if var inbounds = root["inbounds"] as? [[String: Any]] {
            for index in inbounds.indices {
                if inbounds[index]["domain_strategy"] != nil {
                    inbounds[index]["domain_strategy"] = "ipv4_only"
                }
                guard (inbounds[index]["type"] as? String)?.lowercased() == "tun" else { continue }
                for legacyKey in ["inet6_address", "inet6_route_address", "inet6_route_exclude_address", "inet6_route_range"] {
                    inbounds[index].removeValue(forKey: legacyKey)
                }
                if inbounds[index]["address"] != nil {
                    let filtered = stringList(inbounds[index]["address"]).filter { !isIPv6AddressOrCIDR($0) }
                    if !filtered.isEmpty {
                        inbounds[index]["address"] = filtered
                    } else if stringList(inbounds[index]["inet4_address"]).isEmpty {
                        inbounds[index]["address"] = ["172.19.0.1/30"]
                    } else {
                        inbounds[index].removeValue(forKey: "address")
                    }
                } else if stringList(inbounds[index]["inet4_address"]).isEmpty {
                    inbounds[index]["address"] = ["172.19.0.1/30"]
                }
                for key in ["dns_address", "loopback_address", "route_address", "route_exclude_address", "route_range"] {
                    guard inbounds[index][key] != nil else { continue }
                    let filtered = stringList(inbounds[index][key]).filter { !isIPv6AddressOrCIDR($0) }
                    if filtered.isEmpty {
                        inbounds[index].removeValue(forKey: key)
                    } else {
                        inbounds[index][key] = filtered
                    }
                }
            }
            root["inbounds"] = inbounds
        }

        if var dns = root["dns"] as? [String: Any] {
            dns["strategy"] = "ipv4_only"
            if var fakeip = dns["fakeip"] as? [String: Any] {
                fakeip.removeValue(forKey: "inet6_range")
                dns["fakeip"] = fakeip
            }
            if var servers = dns["servers"] as? [[String: Any]] {
                for index in servers.indices {
                    if (servers[index]["type"] as? String)?.lowercased() == "fakeip" {
                        servers[index].removeValue(forKey: "inet6_range")
                        if servers[index]["inet4_range"] == nil {
                            servers[index]["inet4_range"] = "198.18.0.0/15"
                        }
                    }
                    if servers[index]["strategy"] != nil {
                        servers[index]["strategy"] = "ipv4_only"
                    }
                    if let resolver = servers[index]["domain_resolver"] {
                        servers[index]["domain_resolver"] = forceIPv4DomainResolver(resolver)
                    }
                }
                dns["servers"] = servers
            }
            if let rules = dns["rules"] as? [Any] {
                dns["rules"] = rules.map { patchDNSRuleStrategy($0) }
            }
            root["dns"] = dns
        }

        if var outbounds = outboundObjects(in: root) {
            for index in outbounds.indices {
                if let resolver = outbounds[index]["domain_resolver"] {
                    outbounds[index]["domain_resolver"] = forceIPv4DomainResolver(resolver)
                }
                if outbounds[index]["domain_strategy"] != nil {
                    outbounds[index]["domain_strategy"] = "ipv4_only"
                }
            }
            root["outbounds"] = outbounds
        }

        var route = root["route"] as? [String: Any] ?? [:]
        if let resolver = route["default_domain_resolver"] {
            route["default_domain_resolver"] = forceIPv4DomainResolver(resolver)
        }
        if var rules = ruleArray(from: route) {
            let hasIPv6Reject = rules.contains { item in
                guard let dict = item as? [String: Any] else { return false }
                return isIPv6RejectRule(dict)
            }
            if !hasIPv6Reject {
                let insertionIndex = routeInsertionIndex(in: rules)
                rules.insert(["ip_version": 6, "action": "reject"], at: insertionIndex)
            }
            route["rules"] = rules
        }
        root["route"] = route

        let candidate = serialize(root, fallback: config)
        var candidateError: NSError?
        if LibboxCheckConfig(candidate, &candidateError) {
            return candidate
        }
        var originalError: NSError?
        if LibboxCheckConfig(config, &originalError) {
            return config
        }
        return candidate
    }

    public static func resolve(config: String, policy: ProfileSmartPolicy) -> [ResolvedSmartGroup] {
        guard let root = parse(config), let outbounds = outboundObjects(in: root) else { return [] }
        let nodeTags = proxyNodes(in: root).map(\.tag)
        let groupsByTag = groupMembers(in: outbounds)
        let mainTag = mainProxyTag(in: root, groupMembers: groupsByTag)
        let mainClosure = mainTag.map { closure(of: $0, groupMembers: groupsByTag, proxyTags: Set(nodeTags)) }
        let claimed = SmartGroupMatching.claimedNodes(nodes: nodeTags, groups: policy.groups)
        let defaultGroupID = policy.groups.first(where: \.isDefault)?.id
        let defaultHasMembers = defaultGroupID.flatMap { claimed[$0] }?.isEmpty == false
        var removedTags = Set<String>()
        if defaultHasMembers, let mainClosure {
            removedTags = mainClosure.groupTags
        }
        var usedTags = Set(outbounds.compactMap { $0["tag"] as? String })
        usedTags.subtract(removedTags)
        var resolved: [ResolvedSmartGroup] = []
        for group in policy.groups {
            let members = claimed[group.id] ?? []
            guard !members.isEmpty else { continue }
            let tag = uniqueTag(group.name, existing: &usedTags)
            resolved.append(ResolvedSmartGroup(group: group, tag: tag, members: members))
        }
        return resolved
    }

    public static func migrateLegacyConfig(_ config: String) -> String {
        guard var root = parse(config) else { return config }
        guard migrateLegacyRoot(&root) else { return config }
        let serialized = serialize(root, fallback: config)
        var formatError: NSError?
        let formatted = LibboxFormatConfig(serialized, &formatError)?.value ?? serialized
        var formattedError: NSError?
        if LibboxCheckConfig(formatted, &formattedError) {
            return formatted
        }
        var serializedError: NSError?
        if LibboxCheckConfig(serialized, &serializedError) {
            return serialized
        }
        return formatted
    }

    public static func relayCandidateTags(in config: String, policy: ProfileSmartPolicy?) -> [String] {
        guard var root = parse(config) else { return [] }
        _ = migrateLegacyRoot(&root)
        guard let outbounds = outboundObjects(in: root) else { return [] }
        let nodes = proxyNodes(in: root)
        let nodeTags = nodes.map(\.tag)
        let groupsByTag = groupMembers(in: outbounds)
        let mainTag = mainProxyTag(in: root, groupMembers: groupsByTag)
        let mainClosure = mainTag.map { closure(of: $0, groupMembers: groupsByTag, proxyTags: Set(nodeTags)) }
        let claimed = SmartGroupMatching.claimedNodes(nodes: nodeTags, groups: policy?.groups ?? [])
        let defaultGroupID = policy?.groups.first { $0.isDefault }?.id
        let defaultHasMembers = defaultGroupID.flatMap { claimed[$0] }?.isEmpty == false
        var removedTags = Set<String>()
        if defaultHasMembers, let mainClosure {
            removedTags = mainClosure.groupTags
        }
        let builtGroups = policy.map { resolve(config: config, policy: $0) } ?? []

        var groups: [String] = []
        var proxies: [String] = []
        var seen = Set<String>()
        for built in builtGroups {
            if seen.insert(built.tag).inserted {
                groups.append(built.tag)
            }
        }
        for outbound in outbounds {
            guard let tag = outbound["tag"] as? String, !tag.isEmpty, !removedTags.contains(tag) else { continue }
            switch kind(of: outbound["type"] as? String) {
            case .group:
                if seen.insert(tag).inserted {
                    groups.append(tag)
                }
            case .proxy:
                if seen.insert(tag).inserted {
                    proxies.append(tag)
                }
            case .utility:
                continue
            }
        }
        return groups + proxies
    }

    public static func apply(
        config: String,
        policy: ProfileSmartPolicy?,
        advanced: AdvancedRoutePolicy,
        cleanChannel: CleanChannelPolicy = .empty
    ) -> String {
        guard var root = parse(config) else { return config }
        _ = migrateLegacyRoot(&root)
        patchPhantomRuleSetTLS(&root)
        guard var outbounds = outboundObjects(in: root) else {
            return serialize(root, fallback: config)
        }
        let nodes = proxyNodes(in: root)
        let nodeTags = nodes.map(\.tag)
        let groupsByTag = groupMembers(in: outbounds)
        let mainTag = mainProxyTag(in: root, groupMembers: groupsByTag)
        let mainClosure = mainTag.map { closure(of: $0, groupMembers: groupsByTag, proxyTags: Set(nodeTags)) }

        let claimed = SmartGroupMatching.claimedNodes(nodes: nodeTags, groups: policy?.groups ?? [])
        let defaultGroupID = policy?.groups.first { $0.isDefault }?.id
        let defaultHasMembers = defaultGroupID.flatMap { claimed[$0] }?.isEmpty == false
        var removedTags = Set<String>()
        if defaultHasMembers, let mainClosure {
            removedTags = mainClosure.groupTags
        }
        let urlTestTemplate = mainClosure.flatMap { template in
            outbounds.first { outbound in
                (outbound["type"] as? String) == "urltest" && template.groupTags.contains(outbound["tag"] as? String ?? "")
            }
        } ?? outbounds.first { ($0["type"] as? String) == "urltest" }

        let builtGroups = policy.map { resolve(config: config, policy: $0) } ?? []
        let tagByGroupID = Dictionary(uniqueKeysWithValues: builtGroups.map { ($0.group.id, $0.tag) })
        let defaultTag = builtGroups.first { $0.group.isDefault }?.tag
        let takeoverTag = defaultTag ?? mainTag

        if !removedTags.isEmpty {
            outbounds.removeAll { outbound in
                guard let tag = outbound["tag"] as? String else { return false }
                return removedTags.contains(tag)
            }
        }

        for built in builtGroups {
            outbounds.append(smartOutbound(built.group, tag: built.tag, members: built.members, urlTestTemplate: urlTestTemplate))
        }

        let directTag = ensureDirectOutbound(&outbounds)

        var route = root["route"] as? [String: Any] ?? [:]
        guard var rules = ruleArray(from: route) else {
            return serialize(root, fallback: config)
        }

        // Clean Channel injection (dedicated landing outbound with default relay detour or emergency direct dial).
        var cleanChannelTag: String?
        var cleanChannelRules: [[String: Any]] = []
        if cleanChannel.enabled, cleanChannel.isConfigured {
            var usedTags = Set(outbounds.compactMap { $0["tag"] as? String })
            let candidateTag = uniqueTag("🛡️ 纯净通道", existing: &usedTags)
            let validRelayPool = outbounds.compactMap { outbound -> String? in
                guard let tag = outbound["tag"] as? String, !tag.isEmpty, tag != candidateTag else { return nil }
                return kind(of: outbound["type"] as? String) == .utility ? nil : tag
            }
            let validRelaySet = Set(validRelayPool)

            let resolvedDetourTag: String?
            switch cleanChannel.dialMode {
            case .relay:
                let preferredRelay = cleanChannel.relayOutboundTag.trimmingCharacters(in: .whitespacesAndNewlines)
                if !preferredRelay.isEmpty, validRelaySet.contains(preferredRelay) {
                    resolvedDetourTag = preferredRelay
                } else if let takeoverTag, validRelaySet.contains(takeoverTag) {
                    resolvedDetourTag = takeoverTag
                } else {
                    resolvedDetourTag = validRelayPool.first
                }
            case .direct:
                resolvedDetourTag = nil
            }

            var cleanOutbound = cleanChannel.buildOutboundDictionary(tag: candidateTag, detourTag: resolvedDetourTag)
            if resolvedDetourTag == nil, !isIPLiteral(cleanChannel.server) {
                if let defaultResolver = route["default_domain_resolver"] {
                    cleanOutbound["domain_resolver"] = defaultResolver
                }
            }
            outbounds.append(cleanOutbound)
            cleanChannelTag = candidateTag

            let cleanDomains = cleanChannel.effectiveDomainPatterns
            if !cleanDomains.isEmpty {
                appendDomainRules(cleanDomains, outbound: candidateTag, into: &cleanChannelRules)
                injectCleanChannelDNS(in: &root, domains: cleanDomains, cleanOutboundTag: candidateTag)
            }
            #if os(macOS)
                let cleanApps = cleanChannel.effectiveAppPatterns
                if !cleanApps.isEmpty {
                    appendProcessRules(cleanApps, outbound: candidateTag, into: &cleanChannelRules)
                }
            #endif
        }

        // 优先级：强制放行 / 局域网直连 > 纯净通道 > 强制接管（强制代理）> 配置自带的模式规则 > 智能分组（最后的分流）
        var forcedBypass: [[String: Any]] = []
        appendIPRules(advanced.ipBypass, outbound: directTag, into: &forcedBypass)
        appendDomainRules(advanced.domainBypass, outbound: directTag, into: &forcedBypass)
        #if os(macOS)
            appendProcessRules(advanced.appBypass, outbound: directTag, into: &forcedBypass)
        #endif
        if !cleanChannelRules.isEmpty {
            // Ensure LAN/localhost traffic from routed apps (e.g. Antigravity local language servers) stays direct.
            forcedBypass.insert(["ip_is_private": true, "outbound": directTag], at: 0)
        }

        var forcedTakeover: [[String: Any]] = []
        if let takeoverTag {
            appendDomainRules(advanced.domainTakeover, outbound: takeoverTag, into: &forcedTakeover)
        }
        #if os(macOS)
            if let takeoverTag {
                appendProcessRules(advanced.appTakeover, outbound: takeoverTag, into: &forcedTakeover)
            }
        #endif

        var groupRules: [[String: Any]] = []
        if let policy {
            for item in policy.domainRoutes {
                guard let tag = tagByGroupID[item.groupID] else { continue }
                appendDomainRules(item.patterns, outbound: tag, into: &groupRules)
            }
            #if os(macOS)
                for item in policy.appRoutes {
                    guard let tag = tagByGroupID[item.groupID] else { continue }
                    appendProcessRules(item.patterns, outbound: tag, into: &groupRules)
                }
            #endif
        }

        let insertionIndex = routeInsertionIndex(in: rules)
        var top = forcedBypass + cleanChannelRules + forcedTakeover
        // 白名单模式只让上面的纯净通道和强制接管命中代理，其余流量在模式规则生效前直接放行。
        top.append(["clash_mode": whitelistClashMode, "outbound": directTag])
        if (forcedBypass + cleanChannelRules + forcedTakeover + groupRules).contains(where: isDomainRule),
           !prefixHasSniff(rules, length: insertionIndex)
        {
            top.insert(["action": "sniff"], at: 0)
        }
        if !top.isEmpty {
            rules.insert(contentsOf: top, at: insertionIndex)
        }
        // 分组规则必须排在订阅自带的分流规则之前：像 geosite-geolocation-!cn 这样的兜底
        // rule_set 几乎命中所有海外流量，放到末尾就永远轮不到分组规则。clash_mode（模式）仍优先。
        let groupStart = insertionIndex + top.count
        let groupIndex = groupStart + clashModePrefixLength(in: rules, from: groupStart)
        if !groupRules.isEmpty {
            rules.insert(contentsOf: groupRules, at: groupIndex)
        }
        if let defaultTag {
            let final = route["final"] as? String
            if final == nil || final == mainTag || removedTags.contains(final ?? "") {
                route["final"] = defaultTag
            }
            var replaced = removedTags
            if let mainTag {
                replaced.insert(mainTag)
            }
            rules = rules.map { retarget($0, from: replaced, to: defaultTag) }
        }
        if let cleanTag = cleanChannelTag, cleanChannel.dialMode == .direct, cleanChannel.takeoverAllOnDirect {
            route["final"] = cleanTag
            rules = rules.map { item in
                guard var dict = item as? [String: Any],
                      let mode = dict["clash_mode"] as? String,
                      mode.lowercased() == "global" || mode == "全局代理",
                      dict["outbound"] != nil
                else {
                    return item
                }
                dict["outbound"] = cleanTag
                return dict
            }
        }
        if !rules.isEmpty || route["final"] != nil {
            route["rules"] = rules
            root["route"] = route
        }
        root["outbounds"] = outbounds
        if let defaultTag, !removedTags.isEmpty {
            root = retarget(root, from: removedTags, to: defaultTag) as? [String: Any] ?? root
        }

        return serialize(root, fallback: config)
    }

    private static func injectCleanChannelDNS(
        in root: inout [String: Any],
        domains: [String],
        cleanOutboundTag: String
    ) {
        guard var dns = root["dns"] as? [String: Any],
              var servers = dns["servers"] as? [[String: Any]],
              !servers.isEmpty
        else {
            return
        }
        var existingDNSTags = Set(servers.compactMap { $0["tag"] as? String })
        let cleanDNSTag = uniqueTag("clean-channel-dns", existing: &existingDNSTags)
        servers.append([
            "type": "https",
            "server": "8.8.8.8",
            "detour": cleanOutboundTag,
            "tag": cleanDNSTag,
        ])
        dns["servers"] = servers

        var dnsRulesToPrepend: [[String: Any]] = []
        var suffix: [String] = []
        var exact: [String] = []
        var keyword: [String] = []
        var regex: [String] = []
        for pattern in domains {
            let item = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !item.isEmpty else { continue }
            if let value = item.droppingPrefix("keyword:") {
                keyword.append(RoutePatternParser.host(of: value))
            } else if let value = item.droppingPrefix("regex:") {
                regex.append(value)
            } else if let value = item.droppingPrefix("full:") {
                exact.append(RoutePatternParser.host(of: value))
            } else if let value = item.droppingPrefix("*.") {
                suffix.append(RoutePatternParser.host(of: value))
            } else {
                suffix.append(RoutePatternParser.host(of: item))
            }
        }
        if !suffix.isEmpty {
            dnsRulesToPrepend.append(["domain_suffix": suffix, "server": cleanDNSTag])
        }
        if !exact.isEmpty {
            dnsRulesToPrepend.append(["domain": exact, "server": cleanDNSTag])
        }
        if !keyword.isEmpty {
            dnsRulesToPrepend.append(["domain_keyword": keyword, "server": cleanDNSTag])
        }
        if !regex.isEmpty {
            dnsRulesToPrepend.append(["domain_regex": regex, "server": cleanDNSTag])
        }
        if !dnsRulesToPrepend.isEmpty {
            var existingRules = dns["rules"] as? [Any] ?? []
            existingRules.insert(contentsOf: dnsRulesToPrepend, at: 0)
            dns["rules"] = existingRules
        }
        root["dns"] = dns
    }

    private static func migrateLegacyRoot(_ root: inout [String: Any]) -> Bool {
        var changed = false

        // 1. Outbounds: remove legacy dns outbound, strip deprecated direct fields, prune dangling group members, clean invalid/empty-direct detours.
        var removedDNSOutboundTags = Set<String>()
        var outbounds = outboundObjects(in: root)
        var outboundsChanged = false
        if var list = outbounds, !list.isEmpty {
            var filteredList: [[String: Any]] = []
            filteredList.reserveCapacity(list.count)
            for var outbound in list {
                let type = (outbound["type"] as? String)?.lowercased() ?? ""
                if type == "dns" {
                    if let tag = outbound["tag"] as? String, !tag.isEmpty {
                        removedDNSOutboundTags.insert(tag)
                    }
                    outboundsChanged = true
                    continue
                }
                if type == "direct" {
                    for deprecatedKey in ["override_address", "override_port", "proxy_protocol"] {
                        if outbound.removeValue(forKey: deprecatedKey) != nil {
                            outboundsChanged = true
                        }
                    }
                }
                filteredList.append(outbound)
            }
            list = filteredList

            let endpointTags = Set((root["endpoints"] as? [[String: Any]] ?? []).compactMap { $0["tag"] as? String }.filter { !$0.isEmpty })
            let validOutboundTags = Set(list.compactMap { $0["tag"] as? String }.filter { !$0.isEmpty }).union(endpointTags)

            let directAllowedKeys: Set<String> = ["type", "tag", "domain_strategy", "domain_resolver"]
            let emptyDirectTags = Set(list.compactMap { outbound -> String? in
                guard (outbound["type"] as? String)?.lowercased() == "direct",
                      let tag = outbound["tag"] as? String,
                      !tag.isEmpty,
                      Set(outbound.keys).isSubset(of: directAllowedKeys)
                else {
                    return nil
                }
                return tag
            })

            for index in list.indices {
                let type = (list[index]["type"] as? String)?.lowercased() ?? ""
                if type == "selector" || type == "urltest" {
                    let ownTag = list[index]["tag"] as? String ?? ""
                    if let rawMembers = list[index]["outbounds"] as? [Any] {
                        let originalMembers = rawMembers.compactMap { $0 as? String }
                        var seen = Set<String>()
                        let pruned = originalMembers.filter { member in
                            guard member != ownTag, validOutboundTags.contains(member) else { return false }
                            return seen.insert(member).inserted
                        }
                        if pruned != originalMembers, !pruned.isEmpty {
                            list[index]["outbounds"] = pruned
                            outboundsChanged = true
                        }
                        if let defaultMember = list[index]["default"] as? String, !pruned.contains(defaultMember) {
                            list[index].removeValue(forKey: "default")
                            outboundsChanged = true
                        }
                    }
                } else if let detour = list[index]["detour"] as? String,
                          emptyDirectTags.contains(detour) || !validOutboundTags.contains(detour)
                {
                    list[index].removeValue(forKey: "detour")
                    outboundsChanged = true
                }
            }

            if outboundsChanged {
                root["outbounds"] = list
                outbounds = list
                changed = true
            }
        }

        let finalOutbounds = outbounds ?? []
        let endpointTags = Set((root["endpoints"] as? [[String: Any]] ?? []).compactMap { $0["tag"] as? String }.filter { !$0.isEmpty })
        let validOutboundTags = Set(finalOutbounds.compactMap { $0["tag"] as? String }.filter { !$0.isEmpty }).union(endpointTags)
        let directAllowedKeys: Set<String> = ["type", "tag", "domain_strategy", "domain_resolver"]
        let emptyDirectTags = Set(finalOutbounds.compactMap { outbound -> String? in
            guard (outbound["type"] as? String)?.lowercased() == "direct",
                  let tag = outbound["tag"] as? String,
                  !tag.isEmpty,
                  Set(outbound.keys).isSubset(of: directAllowedKeys)
            else {
                return nil
            }
            return tag
        })

        var queuedRuleSets: [String] = []
        var queuedRuleSetLookup = Set<String>()
        func enqueueRuleSet(_ tag: String) {
            if queuedRuleSetLookup.insert(tag).inserted {
                queuedRuleSets.append(tag)
            }
        }

        // 2. DNS: migrate legacy fakeip, dns.servers, and dns.rules.
        var inferredDefaultDomainResolver: Any?
        if var dns = root["dns"] as? [String: Any] {
            var dnsChanged = false
            var hasLegacyFakeIP = false
            var fakeipEnabled = true
            var legacyInet4Range = "198.18.0.0/15"
            var legacyInet6Range = "fc00::/18"

            if let fakeip = dns.removeValue(forKey: "fakeip") as? [String: Any] {
                hasLegacyFakeIP = true
                dnsChanged = true
                fakeipEnabled = (fakeip["enabled"] as? Bool) ?? true
                if let r4 = fakeip["inet4_range"] as? String, !r4.isEmpty {
                    legacyInet4Range = r4
                }
                if let r6 = fakeip["inet6_range"] as? String, !r6.isEmpty {
                    legacyInet6Range = r6
                }
            }

            var rcodeByServerTag: [String: String] = [:]
            var removedFakeIPTags = Set<String>()
            var perServerStrategyByTag: [String: String] = [:]

            if let servers = dns["servers"] as? [[String: Any]] {
                var migratedServers: [[String: Any]] = []
                migratedServers.reserveCapacity(servers.count)

                for var server in servers {
                    let tag = (server["tag"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

                    if let strat = server.removeValue(forKey: "strategy") as? String {
                        dnsChanged = true
                        if !strat.isEmpty {
                            if !tag.isEmpty {
                                perServerStrategyByTag[tag] = strat
                            }
                            if dns["strategy"] == nil {
                                dns["strategy"] = strat
                            }
                        }
                    }
                    if let cs = server.removeValue(forKey: "client_subnet") as? String {
                        dnsChanged = true
                        if !cs.isEmpty, dns["client_subnet"] == nil {
                            dns["client_subnet"] = cs
                        }
                    }

                    if let addrResolver = server.removeValue(forKey: "address_resolver") as? String {
                        dnsChanged = true
                        let addrStrategy = server.removeValue(forKey: "address_strategy") as? String
                        server.removeValue(forKey: "address_fallback_delay")
                        if server["domain_resolver"] == nil, !addrResolver.isEmpty {
                            if let addrStrategy, !addrStrategy.isEmpty {
                                server["domain_resolver"] = ["server": addrResolver, "strategy": addrStrategy]
                            } else {
                                server["domain_resolver"] = addrResolver
                            }
                        }
                    } else {
                        if server.removeValue(forKey: "address_strategy") != nil {
                            dnsChanged = true
                        }
                        if server.removeValue(forKey: "address_fallback_delay") != nil {
                            dnsChanged = true
                        }
                    }

                    if let rawAddress = server.removeValue(forKey: "address") as? String {
                        dnsChanged = true
                        let trimmed = rawAddress.trimmingCharacters(in: .whitespacesAndNewlines)
                        let lowered = trimmed.lowercased()
                        if lowered.hasPrefix("rcode://") {
                            let codeKey = String(lowered.dropFirst("rcode://".count))
                            if !tag.isEmpty {
                                rcodeByServerTag[tag] = mapLegacyDNSRCode(codeKey)
                            }
                            continue
                        } else if lowered == "fakeip" || lowered == "fakeip://" {
                            if hasLegacyFakeIP, !fakeipEnabled {
                                if !tag.isEmpty {
                                    removedFakeIPTags.insert(tag)
                                }
                                continue
                            }
                            server["type"] = "fakeip"
                            if server["inet4_range"] == nil {
                                server["inet4_range"] = legacyInet4Range
                            }
                            if server["inet6_range"] == nil {
                                server["inet6_range"] = legacyInet6Range
                            }
                            for dialerKey in ["detour", "domain_resolver", "bind_interface", "inet4_bind_address", "inet6_bind_address", "routing_mark", "reuse_addr", "connect_timeout", "tcp_fast_open", "tcp_multi_path", "udp_fragment"] {
                                server.removeValue(forKey: dialerKey)
                            }
                        } else if lowered == "local" || lowered == "system" || lowered == "local://" {
                            server["type"] = "local"
                        } else if lowered.hasPrefix("dhcp://") {
                            server["type"] = "dhcp"
                            let iface = String(trimmed.dropFirst("dhcp://".count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                            if !iface.isEmpty, iface.lowercased() != "auto" {
                                server["interface"] = iface
                            }
                        } else if let parsed = parseLegacyDNSAddress(trimmed) {
                            server["type"] = parsed.type
                            server["server"] = normalizeTruncatedPublicDNSHost(parsed.host)
                            if let port = parsed.port {
                                server["server_port"] = port
                            }
                            if (parsed.type == "https" || parsed.type == "h3"),
                               let path = parsed.path,
                               !path.isEmpty,
                               path != "/",
                               path != "/dns-query"
                            {
                                server["path"] = path
                            }
                        } else {
                            server["type"] = "local"
                        }
                    }

                    if (server["type"] as? String)?.lowercased() == "fakeip", hasLegacyFakeIP {
                        if server["inet4_range"] == nil {
                            server["inet4_range"] = legacyInet4Range
                            dnsChanged = true
                        }
                        if server["inet6_range"] == nil {
                            server["inet6_range"] = legacyInet6Range
                            dnsChanged = true
                        }
                    }

                    if let detour = server["detour"] as? String,
                       emptyDirectTags.contains(detour) || !validOutboundTags.contains(detour)
                    {
                        server.removeValue(forKey: "detour")
                        dnsChanged = true
                    }

                    migratedServers.append(server)
                }

                var remainingTags = Set(migratedServers.compactMap { $0["tag"] as? String }.filter { !$0.isEmpty })

                // Clean broken domain_resolver references on DNS servers, and ensure domain-hosted DNS servers have a bootstrap resolver.
                for index in migratedServers.indices {
                    if let refTag = domainResolverTag(from: migratedServers[index]["domain_resolver"]),
                       !remainingTags.contains(refTag)
                    {
                        migratedServers[index].removeValue(forKey: "domain_resolver")
                        dnsChanged = true
                    }
                }

                var synthesizedBootstrapTag: String?
                for index in migratedServers.indices {
                    guard let host = migratedServers[index]["server"] as? String,
                          !host.isEmpty,
                          !isIPLiteral(host),
                          migratedServers[index]["domain_resolver"] == nil
                    else {
                        continue
                    }
                    let ownTag = migratedServers[index]["tag"] as? String ?? ""
                    let existingBootstrap = migratedServers.first { candidate in
                        guard let candidateTag = candidate["tag"] as? String,
                              !candidateTag.isEmpty,
                              candidateTag != ownTag,
                              candidate["detour"] == nil
                        else {
                            return false
                        }
                        let candidateType = (candidate["type"] as? String)?.lowercased() ?? ""
                        if candidateType == "local" || candidateType == "dhcp" {
                            return true
                        }
                        if candidateType != "fakeip", let candidateHost = candidate["server"] as? String, isIPLiteral(candidateHost) {
                            return true
                        }
                        return false
                    }?["tag"] as? String

                    if let existingBootstrap {
                        migratedServers[index]["domain_resolver"] = existingBootstrap
                        dnsChanged = true
                    } else {
                        let tagToUse: String
                        if let existingSynth = synthesizedBootstrapTag {
                            tagToUse = existingSynth
                        } else {
                            let newTag = uniqueTag("dns-bootstrap", existing: &remainingTags)
                            synthesizedBootstrapTag = newTag
                            tagToUse = newTag
                        }
                        migratedServers[index]["domain_resolver"] = tagToUse
                        dnsChanged = true
                    }
                }
                if let synthesizedBootstrapTag {
                    migratedServers.append(["type": "local", "tag": synthesizedBootstrapTag])
                    dnsChanged = true
                }

                if dnsChanged {
                    dns["servers"] = migratedServers
                }

                if let finalTag = dns["final"] as? String, !remainingTags.contains(finalTag) {
                    if let fallbackTag = migratedServers.first(where: { ($0["type"] as? String)?.lowercased() != "fakeip" })?["tag"] as? String
                        ?? migratedServers.first?["tag"] as? String
                    {
                        dns["final"] = fallbackTag
                    } else {
                        dns.removeValue(forKey: "final")
                    }
                    dnsChanged = true
                }

                if let rawRules = dns["rules"] as? [Any] {
                    let dnsDefaultStrategy = dns["strategy"] as? String
                    let (migratedRules, rulesChanged) = migrateDNSRuleArray(
                        rawRules,
                        remainingServerTags: remainingTags,
                        rcodeByServerTag: rcodeByServerTag,
                        removedFakeIPTags: removedFakeIPTags,
                        perServerStrategyByTag: perServerStrategyByTag,
                        dnsDefaultStrategy: dnsDefaultStrategy,
                        inferredDefaultDomainResolver: &inferredDefaultDomainResolver,
                        enqueueRuleSet: enqueueRuleSet
                    )
                    if rulesChanged {
                        dns["rules"] = migratedRules
                        dnsChanged = true
                    }
                }
            }

            if dnsChanged {
                root["dns"] = dns
                changed = true
            }
        }

        // 3. Inbounds: migrate legacy TUN fields & strip legacy sniff/domain_strategy fields (removed in 1.12 / 1.13).
        var migratedInboundSniff = false
        if var inbounds = root["inbounds"] as? [[String: Any]] {
            var inboundsChanged = false
            for index in inbounds.indices {
                let type = (inbounds[index]["type"] as? String)?.lowercased() ?? ""
                if type == "tun" {
                    if mergeLegacyAddressKeys(in: &inbounds[index], v4Key: "inet4_address", v6Key: "inet6_address", targetKey: "address") {
                        inboundsChanged = true
                    }
                    if mergeLegacyAddressKeys(in: &inbounds[index], v4Key: "inet4_route_address", v6Key: "inet6_route_address", targetKey: "route_address") {
                        inboundsChanged = true
                    }
                    if mergeLegacyAddressKeys(in: &inbounds[index], v4Key: "inet4_route_exclude_address", v6Key: "inet6_route_exclude_address", targetKey: "route_exclude_address") {
                        inboundsChanged = true
                    }
                    if inbounds[index].removeValue(forKey: "gso") != nil {
                        inboundsChanged = true
                    }
                }
                if (inbounds[index]["sniff"] as? Bool) == true {
                    migratedInboundSniff = true
                }
                for legacyKey in ["sniff", "sniff_override_destination", "sniff_timeout", "domain_strategy", "udp_disable_domain_unmapping"] {
                    if inbounds[index].removeValue(forKey: legacyKey) != nil {
                        inboundsChanged = true
                    }
                }
            }
            if inboundsChanged {
                root["inbounds"] = inbounds
                changed = true
            }
        }

        // 4. Route: migrate rules, repair rule_set URLs/detours, and populate default_domain_resolver.
        let hadRoute = root["route"] != nil
        var route = root["route"] as? [String: Any] ?? [:]
        var routeChanged = false

        if route.removeValue(forKey: "geoip") != nil {
            routeChanged = true
        }
        if route.removeValue(forKey: "geosite") != nil {
            routeChanged = true
        }

        if let rawRules = ruleArray(from: route) {
            var (migratedRules, rulesChanged) = migrateRouteRuleArray(
                rawRules,
                removedDNSOutboundTags: removedDNSOutboundTags,
                enqueueRuleSet: enqueueRuleSet
            )
            if migratedInboundSniff, !prefixHasSniff(migratedRules, length: routeInsertionIndex(in: migratedRules)) {
                migratedRules.insert(["action": "sniff"], at: 0)
                rulesChanged = true
            }
            if rulesChanged {
                route["rules"] = migratedRules
                routeChanged = true
            }
        }

        let preferredProxyTag = mainProxyTag(in: root, groupMembers: groupMembers(in: finalOutbounds))
        var ruleSets = route["rule_set"] as? [[String: Any]] ?? []
        var ruleSetsChanged = false

        var existingRuleSetTags = Set(ruleSets.compactMap { $0["tag"] as? String })
        for queuedTag in queuedRuleSets where !existingRuleSetTags.contains(queuedTag) {
            if let canonicalURL = canonicalSagerNetRuleSetURL(tag: queuedTag, format: "binary") {
                var newRuleSet: [String: Any] = [
                    "tag": queuedTag,
                    "type": "remote",
                    "format": "binary",
                    "url": canonicalURL,
                ]
                if let proxyTag = preferredProxyTag, !emptyDirectTags.contains(proxyTag) {
                    newRuleSet["http_client"] = ["detour": proxyTag]
                }
                ruleSets.append(newRuleSet)
                existingRuleSetTags.insert(queuedTag)
                ruleSetsChanged = true
            }
        }

        for index in ruleSets.indices {
            if let detour = ruleSets[index]["download_detour"] as? String,
               emptyDirectTags.contains(detour) || !validOutboundTags.contains(detour)
            {
                ruleSets[index].removeValue(forKey: "download_detour")
                ruleSetsChanged = true
            }
            if var hc = ruleSets[index]["http_client"] as? [String: Any],
               let detour = hc["detour"] as? String,
               emptyDirectTags.contains(detour) || !validOutboundTags.contains(detour)
            {
                hc.removeValue(forKey: "detour")
                ruleSets[index]["http_client"] = hc.isEmpty ? nil : hc
                ruleSetsChanged = true
            }
            if (ruleSets[index]["type"] as? String)?.lowercased() == "remote",
               let tag = ruleSets[index]["tag"] as? String,
               let urlStr = ruleSets[index]["url"] as? String,
               isBrokenBareGitHubRuleSetURL(urlStr),
               let canonicalURL = canonicalSagerNetRuleSetURL(tag: tag, format: ruleSets[index]["format"] as? String)
            {
                ruleSets[index]["url"] = canonicalURL
                ruleSets[index].removeValue(forKey: "download_detour")
                if ruleSets[index]["http_client"] == nil,
                   let proxyTag = preferredProxyTag,
                   !emptyDirectTags.contains(proxyTag)
                {
                    ruleSets[index]["http_client"] = ["detour": proxyTag]
                }
                ruleSetsChanged = true
            }
        }

        if ruleSetsChanged {
            route["rule_set"] = ruleSets
            routeChanged = true
        }

        if route["default_domain_resolver"] == nil {
            if let inferred = inferredDefaultDomainResolver {
                route["default_domain_resolver"] = inferred
                routeChanged = true
            } else if var dns = root["dns"] as? [String: Any],
                      var servers = dns["servers"] as? [[String: Any]],
                      !servers.isEmpty
            {
                let anyServerHasDetour = servers.contains { $0["detour"] != nil }
                let anyOutboundUsesDomain = finalOutbounds.contains { outbound in
                    guard let serverHost = outbound["server"] as? String, !serverHost.isEmpty else { return false }
                    return !isIPLiteral(serverHost)
                }
                if anyServerHasDetour || anyOutboundUsesDomain {
                    if let directServerTag = servers.first(where: { server in
                        let type = (server["type"] as? String)?.lowercased() ?? ""
                        guard type != "fakeip", server["detour"] == nil, let tag = server["tag"] as? String, !tag.isEmpty else {
                            return false
                        }
                        return true
                    })?["tag"] as? String {
                        route["default_domain_resolver"] = directServerTag
                        routeChanged = true
                    } else {
                        var existingTags = Set(servers.compactMap { $0["tag"] as? String })
                        let fallbackTag = uniqueTag("dns-direct", existing: &existingTags)
                        servers.append(["type": "local", "tag": fallbackTag])
                        dns["servers"] = servers
                        root["dns"] = dns
                        route["default_domain_resolver"] = fallbackTag
                        routeChanged = true
                        changed = true
                    }
                }
            }
        }

        if routeChanged, hadRoute || !route.isEmpty {
            root["route"] = route
            changed = true
        }

        return changed
    }

    private struct ParsedLegacyDNSAddress {
        let type: String
        let host: String
        let port: Int?
        let path: String?
    }

    private static func parseLegacyDNSAddress(_ raw: String) -> ParsedLegacyDNSAddress? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.contains("://") {
            let lowered = trimmed.lowercased()
            let normalizedScheme: String
            let parseTarget: String
            if lowered.hasPrefix("https://") {
                normalizedScheme = "https"
                parseTarget = trimmed
            } else if lowered.hasPrefix("http://") {
                normalizedScheme = "https"
                parseTarget = "https://" + trimmed.dropFirst("http://".count)
            } else if lowered.hasPrefix("h3://") {
                normalizedScheme = "h3"
                parseTarget = "https://" + trimmed.dropFirst("h3://".count)
            } else if lowered.hasPrefix("http3://") {
                normalizedScheme = "h3"
                parseTarget = "https://" + trimmed.dropFirst("http3://".count)
            } else if lowered.hasPrefix("tls://") {
                normalizedScheme = "tls"
                parseTarget = "https://" + trimmed.dropFirst("tls://".count)
            } else if lowered.hasPrefix("quic://") {
                normalizedScheme = "quic"
                parseTarget = "https://" + trimmed.dropFirst("quic://".count)
            } else if lowered.hasPrefix("tcp://") {
                normalizedScheme = "tcp"
                parseTarget = "https://" + trimmed.dropFirst("tcp://".count)
            } else if lowered.hasPrefix("udp://") {
                normalizedScheme = "udp"
                parseTarget = "https://" + trimmed.dropFirst("udp://".count)
            } else {
                return nil
            }
            guard let components = URLComponents(string: parseTarget),
                  let rawHost = components.host
            else {
                return nil
            }
            let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            guard !host.isEmpty else { return nil }
            let path = components.percentEncodedPath.isEmpty ? nil : components.path
            return ParsedLegacyDNSAddress(type: normalizedScheme, host: host, port: components.port, path: path)
        }

        // Bare host, host:port, IPv6, or [IPv6]:port -> udp
        if trimmed.hasPrefix("[") {
            if let closeIdx = trimmed.firstIndex(of: "]") {
                let host = String(trimmed[trimmed.index(after: trimmed.startIndex) ..< closeIdx])
                let after = trimmed[trimmed.index(after: closeIdx)...]
                var port: Int?
                if after.hasPrefix(":"), let parsedPort = Int(after.dropFirst()) {
                    port = parsedPort
                }
                guard !host.isEmpty else { return nil }
                return ParsedLegacyDNSAddress(type: "udp", host: host, port: port, path: nil)
            }
        }
        let colonCount = trimmed.filter { $0 == ":" }.count
        if colonCount == 1, let colonIdx = trimmed.lastIndex(of: ":") {
            let host = String(trimmed[..<colonIdx])
            let portStr = String(trimmed[trimmed.index(after: colonIdx)...])
            if let port = Int(portStr), !host.isEmpty {
                return ParsedLegacyDNSAddress(type: "udp", host: host, port: port, path: nil)
            }
        }
        return ParsedLegacyDNSAddress(type: "udp", host: trimmed, port: nil, path: nil)
    }

    private static func normalizeTruncatedPublicDNSHost(_ host: String) -> String {
        switch host.lowercased() {
        case "1.1.1":
            return "1.1.1.1"
        case "1.0.0":
            return "1.0.0.1"
        case "223.5.5":
            return "223.5.5.5"
        case "223.6.6":
            return "223.6.6.6"
        case "8.8.8":
            return "8.8.8.8"
        case "8.8.4":
            return "8.8.4.4"
        case "9.9.9":
            return "9.9.9.9"
        case "114.114.114":
            return "114.114.114.114"
        case "119.29.29":
            return "119.29.29.29"
        case "180.76.76":
            return "180.76.76.76"
        default:
            return host
        }
    }

    private static func mapLegacyDNSRCode(_ code: String) -> String {
        switch code.lowercased() {
        case "success", "noerror":
            return "NOERROR"
        case "format_error", "formerr":
            return "FORMERR"
        case "server_failure", "servfail":
            return "SERVFAIL"
        case "name_error", "nxdomain":
            return "NXDOMAIN"
        case "not_implemented", "notimp":
            return "NOTIMP"
        case "refused":
            return "REFUSED"
        default:
            return "NOERROR"
        }
    }

    private static func isIPLiteral(_ host: String) -> Bool {
        let cleaned = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !cleaned.isEmpty else { return false }
        var addr4 = in_addr()
        if inet_pton(AF_INET, cleaned, &addr4) == 1 {
            return true
        }
        var addr6 = in6_addr()
        return inet_pton(AF_INET6, cleaned, &addr6) == 1
    }

    private static func domainResolverTag(from value: Any?) -> String? {
        if let str = value as? String {
            return str.isEmpty ? nil : str
        }
        if let dict = value as? [String: Any], let str = dict["server"] as? String {
            return str.isEmpty ? nil : str
        }
        return nil
    }

    private static func migrateDNSRuleArray(
        _ rules: [Any],
        remainingServerTags: Set<String>,
        rcodeByServerTag: [String: String],
        removedFakeIPTags: Set<String>,
        perServerStrategyByTag: [String: String],
        dnsDefaultStrategy: String?,
        inferredDefaultDomainResolver: inout Any?,
        enqueueRuleSet: (String) -> Void
    ) -> ([Any], Bool) {
        let nonMatcherKeys: Set<String> = [
            "action", "server", "strategy", "disable_cache", "disable_optimistic_cache",
            "rewrite_ttl", "client_subnet", "remove_client_subnet", "type", "mode",
            "rcode", "answer", "ns", "extra", "race", "speculative", "timeout", "method", "no_drop", "tag",
        ]
        var result: [Any] = []
        result.reserveCapacity(rules.count)
        var changed = false

        for item in rules {
            guard var rule = item as? [String: Any] else {
                result.append(item)
                continue
            }

            if let subRules = rule["rules"] as? [Any] {
                let (migratedSub, subChanged) = migrateDNSRuleArray(
                    subRules,
                    remainingServerTags: remainingServerTags,
                    rcodeByServerTag: rcodeByServerTag,
                    removedFakeIPTags: removedFakeIPTags,
                    perServerStrategyByTag: perServerStrategyByTag,
                    dnsDefaultStrategy: dnsDefaultStrategy,
                    inferredDefaultDomainResolver: &inferredDefaultDomainResolver,
                    enqueueRuleSet: enqueueRuleSet
                )
                if subChanged {
                    rule["rules"] = migratedSub
                    changed = true
                }
            }

            if rule["outbound"] != nil {
                changed = true
                if inferredDefaultDomainResolver == nil,
                   let serverTag = rule["server"] as? String,
                   remainingServerTags.contains(serverTag)
                {
                    if let strat = (rule["strategy"] as? String) ?? perServerStrategyByTag[serverTag],
                       !strat.isEmpty,
                       strat != dnsDefaultStrategy
                    {
                        inferredDefaultDomainResolver = ["server": serverTag, "strategy": strat]
                    } else {
                        inferredDefaultDomainResolver = serverTag
                    }
                }
                rule.removeValue(forKey: "outbound")
                let remainingMatchers = Set(rule.keys).subtracting(nonMatcherKeys)
                if remainingMatchers.isEmpty {
                    continue
                }
            }

            if let serverTag = rule["server"] as? String {
                if let rcode = rcodeByServerTag[serverTag] {
                    changed = true
                    for key in ["server", "strategy", "disable_cache", "disable_optimistic_cache", "rewrite_ttl", "client_subnet"] {
                        rule.removeValue(forKey: key)
                    }
                    rule["action"] = "predefined"
                    rule["rcode"] = rcode
                } else if removedFakeIPTags.contains(serverTag) {
                    changed = true
                    continue
                } else if rule["strategy"] == nil,
                          let perStrat = perServerStrategyByTag[serverTag],
                          perStrat != dnsDefaultStrategy
                {
                    rule["strategy"] = perStrat
                    changed = true
                }
            }

            if let rawGeoSite = rule.removeValue(forKey: "geosite") {
                changed = true
                let items = stringList(rawGeoSite).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                var ruleSetTags = stringList(rule["rule_set"])
                for name in items {
                    let rsTag = name.hasPrefix("geosite-") ? name : "geosite-\(name)"
                    enqueueRuleSet(rsTag)
                    if !ruleSetTags.contains(rsTag) {
                        ruleSetTags.append(rsTag)
                    }
                }
                if !ruleSetTags.isEmpty {
                    rule["rule_set"] = ruleSetTags
                }
            }

            result.append(rule)
        }

        return (result, changed)
    }

    private static func migrateRouteRuleArray(
        _ rules: [Any],
        removedDNSOutboundTags: Set<String>,
        enqueueRuleSet: (String) -> Void
    ) -> ([Any], Bool) {
        var result: [Any] = []
        result.reserveCapacity(rules.count)
        var changed = false

        for item in rules {
            guard var rule = item as? [String: Any] else {
                result.append(item)
                continue
            }

            if let subRules = rule["rules"] as? [Any] {
                let (migratedSub, subChanged) = migrateRouteRuleArray(
                    subRules,
                    removedDNSOutboundTags: removedDNSOutboundTags,
                    enqueueRuleSet: enqueueRuleSet
                )
                if subChanged {
                    rule["rules"] = migratedSub
                    changed = true
                }
            }

            if let outbound = rule["outbound"] as? String, removedDNSOutboundTags.contains(outbound) {
                rule.removeValue(forKey: "outbound")
                rule["action"] = "hijack-dns"
                changed = true
            }

            if let rawGeoIP = rule.removeValue(forKey: "geoip") {
                changed = true
                let items = stringList(rawGeoIP).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                var ruleSetTags = stringList(rule["rule_set"])
                for code in items {
                    if code.lowercased() == "private" {
                        rule["ip_is_private"] = true
                    } else {
                        let rsTag = code.hasPrefix("geoip-") ? code : "geoip-\(code)"
                        enqueueRuleSet(rsTag)
                        if !ruleSetTags.contains(rsTag) {
                            ruleSetTags.append(rsTag)
                        }
                    }
                }
                if !ruleSetTags.isEmpty {
                    rule["rule_set"] = ruleSetTags
                }
            }

            if let rawGeoSite = rule.removeValue(forKey: "geosite") {
                changed = true
                let items = stringList(rawGeoSite).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                var ruleSetTags = stringList(rule["rule_set"])
                for name in items {
                    let rsTag = name.hasPrefix("geosite-") ? name : "geosite-\(name)"
                    enqueueRuleSet(rsTag)
                    if !ruleSetTags.contains(rsTag) {
                        ruleSetTags.append(rsTag)
                    }
                }
                if !ruleSetTags.isEmpty {
                    rule["rule_set"] = ruleSetTags
                }
            }

            result.append(rule)
        }

        return (result, changed)
    }

    private static func mergeLegacyAddressKeys(
        in inbound: inout [String: Any],
        v4Key: String,
        v6Key: String,
        targetKey: String
    ) -> Bool {
        let hadV4 = inbound[v4Key] != nil
        let hadV6 = inbound[v6Key] != nil
        guard hadV4 || hadV6 else { return false }
        var combined = stringList(inbound[targetKey])
        for addr in stringList(inbound.removeValue(forKey: v4Key)) + stringList(inbound.removeValue(forKey: v6Key)) {
            if !addr.isEmpty, !combined.contains(addr) {
                combined.append(addr)
            }
        }
        if !combined.isEmpty {
            inbound[targetKey] = combined
        }
        return true
    }

    private static func isBrokenBareGitHubRuleSetURL(_ urlString: String) -> Bool {
        guard let url = URL(string: urlString),
              let host = url.host?.lowercased()
        else {
            return false
        }
        guard host == "githubusercontent.com" || host == "raw.githubusercontent.com" || host == "github.com" else {
            return false
        }
        let path = url.path.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty || path == "/"
    }

    private static func canonicalSagerNetRuleSetURL(tag: String, format: String?) -> String? {
        let ext = (format?.lowercased() == "source") ? "json" : "srs"
        if tag.hasPrefix("geosite-") {
            return "https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/\(tag).\(ext)"
        }
        if tag.hasPrefix("geoip-") {
            return "https://raw.githubusercontent.com/SagerNet/sing-geoip/rule-set/\(tag).\(ext)"
        }
        return nil
    }

    private static func patchPhantomRuleSetTLS(_ root: inout [String: Any]) {
        guard var route = root["route"] as? [String: Any],
              var ruleSets = route["rule_set"] as? [[String: Any]]
        else {
            return
        }
        var changed = false
        for index in ruleSets.indices {
            guard (ruleSets[index]["type"] as? String)?.lowercased() == "remote",
                  let urlString = ruleSets[index]["url"] as? String,
                  let url = URL(string: urlString),
                  url.host?.lowercased() == "47.243.235.13"
            else {
                continue
            }
            var httpClient: [String: Any]
            if let existing = ruleSets[index]["http_client"] as? [String: Any] {
                httpClient = existing
            } else if let reference = ruleSets[index]["http_client"] as? String,
                      let clients = root["http_clients"] as? [[String: Any]],
                      let referenced = clients.first(where: { $0["tag"] as? String == reference })
            {
                httpClient = referenced.filter { $0.key != "tag" }
            } else {
                httpClient = [:]
            }
            if let downloadDetour = ruleSets[index]["download_detour"] as? String,
               httpClient["detour"] == nil
            {
                httpClient["detour"] = downloadDetour
            }
            // The core rejects download_detour when http_client is present.
            ruleSets[index].removeValue(forKey: "download_detour")
            // An empty direct outbound cannot be used as an HTTP detour.
            if let detour = httpClient["detour"] as? String {
                let outbounds = outboundObjects(in: root) ?? []
                let target = outbounds.first { $0["tag"] as? String == detour }
                let isEmptyDirect = target.map {
                    ($0["type"] as? String)?.lowercased() == "direct" && $0.count <= 2
                } ?? (detour == "direct")
                if isEmptyDirect {
                    httpClient.removeValue(forKey: "detour")
                }
            }
            var tls = httpClient["tls"] as? [String: Any] ?? [:]
            // The Phantom rule-set mirror still serves an expired certificate.
            tls["enabled"] = true
            tls["insecure"] = true
            httpClient["tls"] = tls
            ruleSets[index]["http_client"] = httpClient
            changed = true
        }
        if changed {
            route["rule_set"] = ruleSets
            root["route"] = route
        }
    }

    private static func isIPv6AddressOrCIDR(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let hostPart = trimmed.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? trimmed
        let unbracketed = hostPart.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        var addr6 = in6_addr()
        if inet_pton(AF_INET6, unbracketed, &addr6) == 1 {
            return true
        }
        return unbracketed.contains(":")
    }

    private static func forceIPv4DomainResolver(_ value: Any) -> Any {
        if let server = value as? String {
            let trimmed = server.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return value }
            return ["server": trimmed, "strategy": "ipv4_only"]
        }
        if var dictionary = value as? [String: Any] {
            dictionary["strategy"] = "ipv4_only"
            return dictionary
        }
        return value
    }

    private static func patchDNSRuleStrategy(_ value: Any) -> Any {
        guard var dictionary = value as? [String: Any] else { return value }
        if dictionary["strategy"] != nil {
            dictionary["strategy"] = "ipv4_only"
        }
        if let subRules = dictionary["rules"] as? [Any] {
            dictionary["rules"] = subRules.map { patchDNSRuleStrategy($0) }
        }
        return dictionary
    }

    private static func isIPv6RejectRule(_ rule: [String: Any]) -> Bool {
        guard let version = (rule["ip_version"] as? NSNumber)?.intValue, version == 6 else {
            return false
        }
        return (rule["action"] as? String)?.lowercased() == "reject"
    }

    private static func serialize(_ root: [String: Any], fallback: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: data, encoding: .utf8)
        else {
            return fallback
        }
        return text
    }

    private static func parse(_ config: String) -> [String: Any]? {
        if let object = jsonObject(config) {
            return object
        }
        var error: NSError?
        guard let formatted = LibboxFormatConfig(config, &error)?.value else {
            return nil
        }
        return jsonObject(formatted)
    }

    private static func jsonObject(_ config: String) -> [String: Any]? {
        guard let data = config.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return nil
        }
        return object
    }

    private static func routeInsertionIndex(in rules: [Any]) -> Int {
        var index = 0
        for rule in rules {
            guard let dictionary = rule as? [String: Any], isRoutePrelude(dictionary) else {
                break
            }
            index += 1
        }
        return index
    }

    private static func clashModePrefixLength(in rules: [Any], from start: Int) -> Int {
        var count = 0
        for rule in rules.dropFirst(start) {
            guard let dictionary = rule as? [String: Any], dictionary["clash_mode"] != nil else {
                break
            }
            count += 1
        }
        return count
    }

    private static func prefixHasSniff(_ rules: [Any], length: Int) -> Bool {
        rules.prefix(length).contains { rule in
            guard let dictionary = rule as? [String: Any] else { return false }
            return (dictionary["action"] as? String)?.lowercased() == "sniff"
        }
    }

    private static func isDomainRule(_ rule: [String: Any]) -> Bool {
        rule["domain_suffix"] != nil || rule["domain"] != nil || rule["domain_keyword"] != nil || rule["domain_regex"] != nil
    }

    private static func isRoutePrelude(_ rule: [String: Any]) -> Bool {
        let action = (rule["action"] as? String)?.lowercased() ?? ""
        if action == "sniff" || action == "hijack-dns" || action == "resolve" || action == "route-options" {
            return true
        }
        guard action.isEmpty || action == "route" else { return false }
        return stringList(rule["protocol"]).contains { $0.lowercased() == "dns" }
    }

    private static func stringList(_ value: Any?) -> [String] {
        if let text = value as? String {
            return [text]
        }
        if let values = value as? [String] {
            return values
        }
        if let values = value as? [Any] {
            return values.compactMap { $0 as? String }
        }
        return []
    }

    private static func outboundObjects(in root: [String: Any]) -> [[String: Any]]? {
        guard let existing = root["outbounds"] else { return [] }
        return existing as? [[String: Any]]
    }

    private static func ruleArray(from route: [String: Any]) -> [Any]? {
        guard let existing = route["rules"] else { return [] }
        if let rules = existing as? [Any] {
            return rules
        }
        if let rules = existing as? [[String: Any]] {
            return rules.map { $0 as Any }
        }
        return nil
    }

    private struct ProxyNode {
        let tag: String
    }

    private static func proxyNodes(in root: [String: Any]) -> [ProxyNode] {
        (outboundObjects(in: root) ?? []).compactMap { outbound in
            guard let tag = outbound["tag"] as? String, !tag.isEmpty else { return nil }
            guard kind(of: outbound["type"] as? String) == .proxy else { return nil }
            return ProxyNode(tag: tag)
        }
    }

    private enum OutboundKind {
        case proxy
        case group
        case utility
    }

    private static func kind(of type: String?) -> OutboundKind {
        switch type {
        case "selector", "urltest":
            return .group
        case "direct", "block", "dns":
            return .utility
        default:
            return .proxy
        }
    }

    private static func groupMembers(in outbounds: [[String: Any]]) -> [String: [String]] {
        var result: [String: [String]] = [:]
        for outbound in outbounds {
            guard kind(of: outbound["type"] as? String) == .group,
                  let tag = outbound["tag"] as? String
            else { continue }
            let members = outbound["outbounds"] as? [String] ?? []
            result[tag] = members
        }
        return result
    }

    private struct GroupClosure {
        var groupTags: Set<String>
        var leaves: [String]
    }

    private static func closure(of rootTag: String, groupMembers: [String: [String]], proxyTags: Set<String>) -> GroupClosure {
        var groupTags = Set<String>()
        var leaves: [String] = []
        var seenLeaves = Set<String>()

        func walk(_ tag: String) {
            if let members = groupMembers[tag] {
                guard groupTags.insert(tag).inserted else { return }
                for member in members {
                    walk(member)
                }
            } else if proxyTags.contains(tag), seenLeaves.insert(tag).inserted {
                leaves.append(tag)
            }
        }

        walk(rootTag)
        return GroupClosure(groupTags: groupTags, leaves: leaves)
    }

    private static func mainProxyTag(in root: [String: Any], groupMembers: [String: [String]]) -> String? {
        let route = root["route"] as? [String: Any]
        if let final = route?["final"] as? String, groupMembers[final] != nil {
            return final
        }
        let proxyTags = Set(proxyNodes(in: root).map(\.tag))
        return groupMembers.keys.max { lhs, rhs in
            closure(of: lhs, groupMembers: groupMembers, proxyTags: proxyTags).leaves.count
                < closure(of: rhs, groupMembers: groupMembers, proxyTags: proxyTags).leaves.count
        }
    }

    private static func uniqueTag(_ name: String, existing: inout Set<String>) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? "智能分组" : trimmed
        if existing.insert(base).inserted {
            return base
        }
        var index = 2
        while !existing.insert("\(base) \(index)").inserted {
            index += 1
        }
        return "\(base) \(index)"
    }

    private static func smartOutbound(
        _ group: SmartGroup,
        tag: String,
        members: [String],
        urlTestTemplate: [String: Any]?
    ) -> [String: Any] {
        var outbound: [String: Any] = [
            "type": group.mode == .auto ? "urltest" : "selector",
            "tag": tag,
            "outbounds": members,
        ]
        if group.mode == .auto {
            outbound["url"] = urlTestTemplate?["url"] as? String ?? "https://www.gstatic.com/generate_204"
            outbound["interval"] = urlTestTemplate?["interval"] as? String ?? "3m"
            if let tolerance = urlTestTemplate?["tolerance"] {
                outbound["tolerance"] = tolerance
            } else {
                outbound["tolerance"] = 50
            }
        } else if members.contains(group.selectedNode) {
            outbound["default"] = group.selectedNode
            outbound["interrupt_exist_connections"] = true
        }
        return outbound
    }

    private static func ensureDirectOutbound(_ outbounds: inout [[String: Any]]) -> String {
        if let existing = outbounds.first(where: { ($0["type"] as? String) == "direct" }),
           let tag = existing["tag"] as? String,
           !tag.isEmpty
        {
            return tag
        }
        outbounds.append(["type": "direct", "tag": "direct"])
        return "direct"
    }

    private static func appendIPRules(_ patterns: [String], outbound: String, into rules: inout [[String: Any]]) {
        let cidrs = patterns.compactMap { RoutePatternParser.normalizeIPCIDR($0) }
        guard !cidrs.isEmpty else { return }
        rules.append(["ip_cidr": cidrs, "outbound": outbound])
    }

    private static func appendDomainRules(_ patterns: [String], outbound: String, into rules: inout [[String: Any]]) {
        var suffix: [String] = []
        var exact: [String] = []
        var keyword: [String] = []
        var regex: [String] = []
        for pattern in patterns {
            let item = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !item.isEmpty else { continue }
            if let value = item.droppingPrefix("keyword:") {
                keyword.append(RoutePatternParser.host(of: value))
            } else if let value = item.droppingPrefix("regex:") {
                regex.append(value)
            } else if let value = item.droppingPrefix("full:") {
                exact.append(RoutePatternParser.host(of: value))
            } else if let value = item.droppingPrefix("*.") {
                suffix.append(RoutePatternParser.host(of: value))
            } else {
                suffix.append(RoutePatternParser.host(of: item))
            }
        }
        if !suffix.isEmpty {
            rules.append(["domain_suffix": suffix, "outbound": outbound])
        }
        if !exact.isEmpty {
            rules.append(["domain": exact, "outbound": outbound])
        }
        if !keyword.isEmpty {
            rules.append(["domain_keyword": keyword, "outbound": outbound])
        }
        if !regex.isEmpty {
            rules.append(["domain_regex": regex, "outbound": outbound])
        }
    }

    private static func appendProcessRules(_ patterns: [String], outbound: String, into rules: inout [[String: Any]]) {
        var names: [String] = []
        var paths: [String] = []
        var regexes: [String] = []
        for pattern in patterns {
            let item = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !item.isEmpty else { continue }
            if item.hasPrefix("bundle:") {
                let path = String(item.dropFirst("bundle:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if let regex = bundlePathRegex(path) {
                    regexes.append(regex)
                }
            } else if item.contains("/") {
                paths.append(item)
            } else {
                names.append(item)
                #if os(macOS)
                    if let path = InstalledAppIndex.bundlePath(forExecutable: item), let regex = bundlePathRegex(path) {
                        regexes.append(regex)
                    }
                #endif
            }
        }
        if !names.isEmpty {
            rules.append(["process_name": names, "outbound": outbound])
        }
        if !paths.isEmpty {
            rules.append(["process_path": paths, "outbound": outbound])
        }
        if !regexes.isEmpty {
            rules.append(["process_path_regex": regexes, "outbound": outbound])
        }
    }

    private static func bundlePathRegex(_ path: String) -> String? {
        guard !path.isEmpty else { return nil }
        let escaped = NSRegularExpression.escapedPattern(for: path)
        return "^\(escaped)(/|$)"
    }

    private static func retarget(_ value: Any, from tags: Set<String>, to replacement: String) -> Any {
        if var dictionary = value as? [String: Any] {
            for (key, nested) in dictionary {
                if key == "outbounds", let members = nested as? [String] {
                    var seen = Set<String>()
                    dictionary[key] = members.compactMap { member -> String? in
                        let resolved = tags.contains(member) ? replacement : member
                        return seen.insert(resolved).inserted ? resolved : nil
                    }
                } else if (key == "outbound" || key == "detour" || key == "default"),
                          let name = nested as? String,
                          tags.contains(name)
                {
                    dictionary[key] = replacement
                } else {
                    dictionary[key] = retarget(nested, from: tags, to: replacement)
                }
            }
            return dictionary
        }
        if let array = value as? [Any] {
            return array.map { retarget($0, from: tags, to: replacement) }
        }
        return value
    }
}

private extension String {
    func droppingPrefix(_ prefix: String) -> String? {
        guard hasPrefix(prefix) else { return nil }
        let value = String(dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
