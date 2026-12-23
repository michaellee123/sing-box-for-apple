import Darwin
import Foundation
import Libbox

public enum GitHubUpdateChecker {
    private static let repoOwner = "michaellee123"
    private static let repoName = "sing-box-for-apple"
    private static let releasesURL = "https://api.github.com/repos/\(repoOwner)/\(repoName)/releases"
    private static let webBaseURL = "https://github.com/\(repoOwner)/\(repoName)"
    private static let minimumSemver = "0.0.0-0"

    public static func checkAsync(track: UpdateTrack, githubToken: String = "", force: Bool = false) async throws -> UpdateInfo? {
        try await BlockingIO.run {
            try check(track: track, githubToken: githubToken, force: force)
        }
    }

    public static func check(track: UpdateTrack, githubToken: String = "", force: Bool = false) throws -> UpdateInfo? {
        var headers = ["Accept": "application/vnd.github+json"]
        let token = githubToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if !token.isEmpty {
            headers["Authorization"] = "Bearer \(token)"
        }
        let client = HTTPClient()
        let releases = try fetchReleases(client: client, track: track, headers: headers, hasToken: !token.isEmpty)

        return selectBestUpdate(
            from: releases,
            currentVersion: Bundle.main.version,
            currentBuild: Int(Bundle.main.versionNumber),
            track: track,
            force: force
        )
    }

    static func selectBestUpdate(
        from releases: [GitHubRelease],
        currentVersion: String,
        currentBuild: Int?,
        track: UpdateTrack,
        force: Bool
    ) -> UpdateInfo? {
        var bestRelease: GitHubRelease?
        var bestSemver: String?
        var bestBuild: Int?
        var bestAsset: GitHubAsset?

        for release in releases {
            if release.draft {
                continue
            }
            if track == .stable, release.prerelease {
                continue
            }
            guard let dmgAsset = findDMGAsset(in: release.assets) else { continue }

            let parsedTag = parseTagVersion(release.tagName)
            let baseSemver = parsedTag.semver
            let releaseBuild = parseAssetBuildNumber(dmgAsset.name) ?? parsedTag.build

            guard shouldIncludeRelease(
                semver: baseSemver,
                releaseBuild: releaseBuild,
                currentVersion: currentVersion,
                currentBuild: currentBuild,
                track: track,
                force: force
            ) else { continue }

            if let existingSemver = bestSemver {
                guard isCandidateBetter(
                    semver: baseSemver,
                    build: releaseBuild,
                    thanSemver: existingSemver,
                    otherBuild: bestBuild
                ) else { continue }
            }

            bestRelease = release
            bestSemver = baseSemver
            bestBuild = releaseBuild
            bestAsset = dmgAsset
        }

        guard let release = bestRelease,
              let semver = bestSemver,
              let dmgAsset = bestAsset
        else {
            return nil
        }

        let displayVersion = bestBuild.map { "\(semver) (build \($0))" } ?? semver
        return UpdateInfo(
            versionName: displayVersion,
            semver: semver,
            buildNumber: bestBuild,
            releaseURL: release.htmlURL,
            downloadURL: dmgAsset.browserDownloadURL,
            releaseNotes: release.body,
            isPrerelease: release.prerelease,
            fileSize: dmgAsset.size
        )
    }

    private static func fetchReleases(
        client: HTTPClient,
        track: UpdateTrack,
        headers: [String: String],
        hasToken: Bool
    ) throws -> [GitHubRelease] {
        var apiError: Error?
        var shouldFallback = !hasToken

        do {
            switch track {
            case .stable:
                let releaseJSON = try client.getString("\(releasesURL)/latest", headers: headers)
                if releaseJSON.lowercased().contains("rate limit") {
                    shouldFallback = true
                }
                return try [JSONDecoder().decode(GitHubRelease.self, from: Data(releaseJSON.utf8))]
            case .beta:
                let releasesJSON = try client.getString("\(releasesURL)?per_page=5", headers: headers)
                if releasesJSON.lowercased().contains("rate limit") {
                    shouldFallback = true
                }
                return try JSONDecoder().decode([GitHubRelease].self, from: Data(releasesJSON.utf8))
            }
        } catch {
            apiError = error
        }

        if shouldFallback {
            if let webReleases = try? fetchReleasesViaWeb(client: client, track: track) {
                return webReleases
            }
        }

        throw apiError ?? NSError(
            domain: "GitHubUpdateChecker",
            code: -1,
            userInfo: [NSLocalizedDescriptionKey: "Failed to fetch GitHub releases"]
        )
    }

    private static func fetchReleasesViaWeb(client: HTTPClient, track: UpdateTrack) throws -> [GitHubRelease] {
        let atomXML = try client.getString(
            "\(webBaseURL)/releases.atom",
            headers: ["Accept": "application/atom+xml, application/xml, text/xml"]
        )
        let entries = matches(in: atomXML, pattern: "<entry>([\\s\\S]*?)</entry>")
        var results: [GitHubRelease] = []

        for entry in entries.prefix(5) {
            guard let rawTag = firstCapture(in: entry, pattern: "/releases/tag/([^\"<&\\s]+)"),
                  let tagName = rawTag.removingPercentEncoding ?? Optional(rawTag),
                  !tagName.isEmpty
            else {
                continue
            }

            let parsedTag = parseTagVersion(tagName)
            let isPrerelease = parsedTag.semver.contains("-")
            if track == .stable, isPrerelease {
                continue
            }

            let encodedTag = tagName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? tagName
            let assetsHTML = (try? client.getString(
                "\(webBaseURL)/releases/expanded_assets/\(encodedTag)",
                headers: ["Accept": "text/html"]
            )) ?? ""

            let assetPattern = "href=\"(/\(repoOwner)/\(repoName)/releases/download/[^\"]+\\.dmg)\""
            var seenURLs = Set<String>()
            var assets: [GitHubAsset] = []
            for path in captureGroup(in: assetsHTML, pattern: assetPattern, group: 1) {
                let fullURL = "https://github.com\(path)"
                guard seenURLs.insert(fullURL).inserted else { continue }
                let rawName = (path as NSString).lastPathComponent
                let name = rawName.removingPercentEncoding ?? rawName
                assets.append(GitHubAsset(name: name, browserDownloadURL: fullURL, size: 0))
            }

            let rawContent = firstCapture(in: entry, pattern: "<content[^>]*>([\\s\\S]*?)</content>")
            let notes = rawContent.map { htmlEntityContentToMarkdown($0) }

            results.append(GitHubRelease(
                tagName: tagName,
                htmlURL: "\(webBaseURL)/releases/tag/\(encodedTag)",
                body: notes,
                draft: false,
                prerelease: isPrerelease,
                assets: assets
            ))
        }

        return results
    }

    private static func findDMGAsset(in assets: [GitHubAsset]) -> GitHubAsset? {
        let dmgAssets = assets.filter { $0.name.hasSuffix(".dmg") }

        let preferred = preferredDMGVariant()

        if let match = dmgAssets.first(where: { $0.name.contains(preferred) }) {
            return match
        }
        if let universal = dmgAssets.first(where: { $0.name.contains("Universal") }) {
            return universal
        }
        return dmgAssets.first
    }

    private static func preferredDMGVariant() -> String {
        if let hostSupportsArm64 = hostSupportsArm64() {
            return hostSupportsArm64 ? "Apple" : "Intel"
        }

        #if arch(arm64)
            return "Apple"
        #else
            return "Intel"
        #endif
    }

    private static func hostSupportsArm64() -> Bool? {
        var value: Int32 = 0
        var size = MemoryLayout.size(ofValue: value)
        let result = withUnsafeMutablePointer(to: &value) {
            sysctlbyname("hw.optional.arm64", $0, &size, nil, 0)
        }
        guard result == 0 else {
            return nil
        }
        return value != 0
    }

    public static func parseTagVersion(_ rawTag: String) -> (semver: String, build: Int?) {
        var text = rawTag.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("v") || text.hasPrefix("V") {
            text = String(text.dropFirst())
        }
        guard let regex = try? NSRegularExpression(pattern: "(?i)[-+._]build[._-]?(\\d+)$") else {
            return (text, nil)
        }
        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        guard let match = regex.firstMatch(in: text, range: fullRange),
              match.numberOfRanges >= 2
        else {
            return (text, nil)
        }
        let buildString = nsText.substring(with: match.range(at: 1))
        let baseSemver = nsText.substring(to: match.range.location)
        return (baseSemver, Int(buildString))
    }

    public static func parseAssetBuildNumber(_ assetName: String) -> Int? {
        let stem = assetName.lowercased().hasSuffix(".dmg")
            ? String(assetName.dropLast(4))
            : assetName
        guard let regex = try? NSRegularExpression(pattern: "(?i)(?:^|[-+._])build[._-]?(\\d+)(?:[-+._]|$)") else {
            return nil
        }
        let nsText = stem as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        guard let match = regex.firstMatch(in: stem, range: fullRange),
              match.numberOfRanges >= 2
        else {
            return nil
        }
        return Int(nsText.substring(with: match.range(at: 1)))
    }

    public static func isCandidateBetter(
        semver: String,
        build: Int?,
        thanSemver otherSemver: String,
        otherBuild: Int?
    ) -> Bool {
        if LibboxCompareSemver(semver, otherSemver) {
            return true
        }
        if LibboxCompareSemver(otherSemver, semver) {
            return false
        }
        if let build, let otherBuild {
            return build > otherBuild
        }
        return false
    }

    private static func shouldIncludeRelease(
        semver: String,
        releaseBuild: Int?,
        currentVersion: String,
        currentBuild: Int?,
        track: UpdateTrack,
        force: Bool
    ) -> Bool {
        guard isValidSemver(semver) else {
            return false
        }
        if force || isCandidateBetter(semver: semver, build: releaseBuild, thanSemver: currentVersion, otherBuild: currentBuild) {
            return true
        }
        return track == .stable && isValidPrereleaseSemver(currentVersion)
    }

    private static func isValidSemver(_ version: String) -> Bool {
        let trimmedVersion = version.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedVersion == minimumSemver || LibboxCompareSemver(trimmedVersion, minimumSemver)
    }

    private static func isValidPrereleaseSemver(_ version: String) -> Bool {
        let trimmedVersion = version.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedVersion.contains("-") && isValidSemver(trimmedVersion)
    }

    private static func matches(in text: String, pattern: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return []
        }
        let nsText = text as NSString
        let range = NSRange(location: 0, length: nsText.length)
        return regex.matches(in: text, range: range).map { nsText.substring(with: $0.range) }
    }

    private static func firstCapture(in text: String, pattern: String) -> String? {
        captureGroup(in: text, pattern: pattern, group: 1).first
    }

    private static func captureGroup(in text: String, pattern: String, group: Int) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return []
        }
        let nsText = text as NSString
        let range = NSRange(location: 0, length: nsText.length)
        return regex.matches(in: text, range: range).compactMap { match in
            guard match.numberOfRanges > group else { return nil }
            let captureRange = match.range(at: group)
            guard captureRange.location != NSNotFound else { return nil }
            return nsText.substring(with: captureRange)
        }
    }

    private static func htmlEntityContentToMarkdown(_ rawContent: String) -> String {
        var text = rawContent
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")

        let replacements: [(String, String)] = [
            ("(?i)<li[^>]*>", "- "),
            ("(?i)</li>", "\n"),
            ("(?i)</p>", "\n\n"),
            ("(?i)<br\\s*/?>", "\n"),
            ("(?i)</h[1-6]>", "\n\n"),
            ("(?i)<h[1-6][^>]*>", "### "),
            ("<[^>]+>", ""),
        ]
        for (pattern, replacement) in replacements {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(location: 0, length: (text as NSString).length)
                text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: replacement)
            }
        }
        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        var collapsed: [String] = []
        for line in lines {
            if line.isEmpty, collapsed.last?.isEmpty == true {
                continue
            }
            collapsed.append(line)
        }
        return collapsed.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct GitHubRelease: Decodable {
    let tagName: String
    let htmlURL: String
    let body: String?
    let draft: Bool
    let prerelease: Bool
    let assets: [GitHubAsset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case htmlURL = "html_url"
        case body
        case draft
        case prerelease
        case assets
    }
}

struct GitHubAsset: Decodable {
    let name: String
    let browserDownloadURL: String
    let size: Int64

    enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadURL = "browser_download_url"
        case size
    }
}
