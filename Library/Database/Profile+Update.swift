import Foundation
import GRDB
import Libbox

public extension Profile {
    nonisolated func updateRemoteProfile() async throws {
        if type != .remote {
            return
        }
        let url = remoteURL
        let rawRemoteContent = try await HTTPClient.getStringAsync(url)
        let remoteContent = try await BlockingIO.run {
            let migrated = ProfileConfigPatcher.migrateLegacyConfig(rawRemoteContent)
            var error: NSError?
            LibboxCheckConfig(migrated, &error)
            if let error {
                throw error
            }
            return migrated
        }
        await MainActor.run {
            lastUpdated = Date()
        }
        try await ProfileManager.update(self)
        do {
            let oldContent = try await readAsync()
            if oldContent == remoteContent {
                return
            }
        } catch {}
        try await writeAsync(remoteContent)
        try await onProfileUpdated()
    }

    nonisolated func onProfileUpdated() async throws {
        if await SharedPreferences.selectedProfileID.get() == id {
            if let profile = try? await ExtensionProfile.load() {
                if await profile.status == .connected {
                    try await profile.reloadService()
                }
            }
        }
    }
}
