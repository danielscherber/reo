import AppKit
import Foundation

/// reo runs side by side with upstream VoiceInk, so it keeps its own data folder and defaults domain.
enum AppIdentity {
    static let supportDirectoryName = "de.stillworks.reo"
    static let legacySupportDirectoryName = "com.prakashjoshipax.VoiceInk"

    static var supportDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(supportDirectoryName, isDirectory: true)
    }

    static let whisperModelsPathKey = "WhisperModelsDirectoryPath"

    /// User-chosen folder lets reo share whisper.cpp .bin models with other apps instead of downloading copies.
    static var whisperModelsDirectory: URL {
        if let path = UserDefaults.standard.string(forKey: whisperModelsPathKey), !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return supportDirectory.appendingPathComponent("WhisperModels", isDirectory: true)
    }

    /// Minutes a local model stays in memory after the last dictation: 0 releases it right away, -1 keeps it.
    /// Per Mac (not synced): a Mac with little memory wants it short, a desktop wants it long.
    static let modelKeepLoadedKey = "ModelKeepLoadedMinutes"
    static var modelKeepLoadedMinutes: Int {
        UserDefaults.standard.object(forKey: modelKeepLoadedKey) as? Int ?? 15
    }

    private static let migratedKey = "ReoLegacyDataMigrated"

    /// One-time copy of VoiceInk's settings and data. Copies only, so VoiceInk keeps working untouched.
    /// Must run before anything reads UserDefaults or opens the data stores.
    static func migrateLegacyDataIfNeeded(
        defaults: UserDefaults = .standard,
        fileManager: FileManager = .default,
        legacyDefaults: [String: Any]? = UserDefaults.standard.persistentDomain(forName: legacySupportDirectoryName),
        appSupport: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0],
        legacyAppIsRunning: Bool = !NSRunningApplication.runningApplications(
            withBundleIdentifier: legacySupportDirectoryName).isEmpty
    ) {
        // A running VoiceInk may be mid-write; copying then could tear its database. Retry next launch.
        guard !defaults.bool(forKey: migratedKey), !legacyAppIsRunning else { return }

        for (key, value) in legacyDefaults ?? [:] where defaults.object(forKey: key) == nil {
            defaults.set(value, forKey: key)
        }

        let legacy = appSupport.appendingPathComponent(legacySupportDirectoryName, isDirectory: true)
        let target = appSupport.appendingPathComponent(supportDirectoryName, isDirectory: true)
        if fileManager.fileExists(atPath: legacy.path), !fileManager.fileExists(atPath: target.path) {
            try? fileManager.copyItem(at: legacy, to: target)
        }

        defaults.set(true, forKey: migratedKey)
    }
}
