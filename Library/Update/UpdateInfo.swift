import Foundation

public struct UpdateInfo: Codable {
    public let versionName: String
    public let semver: String?
    public let buildNumber: Int?
    public let releaseURL: String
    public let downloadURL: String
    public let releaseNotes: String?
    public let isPrerelease: Bool
    public let fileSize: Int64

    public var normalizedSemver: String {
        semver ?? versionName
    }

    public var uniqueVersionIdentifier: String {
        if let buildNumber {
            return "\(normalizedSemver)#\(buildNumber)"
        }
        return versionName
    }

    public init(
        versionName: String,
        semver: String? = nil,
        buildNumber: Int? = nil,
        releaseURL: String,
        downloadURL: String,
        releaseNotes: String?,
        isPrerelease: Bool,
        fileSize: Int64
    ) {
        self.versionName = versionName
        self.semver = semver
        self.buildNumber = buildNumber
        self.releaseURL = releaseURL
        self.downloadURL = downloadURL
        self.releaseNotes = releaseNotes
        self.isPrerelease = isPrerelease
        self.fileSize = fileSize
    }
}
