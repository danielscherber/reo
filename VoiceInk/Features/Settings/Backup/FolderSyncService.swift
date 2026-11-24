import CryptoKit
import Foundation
import SwiftData
import os

/// Syncs dictionary, modes, prompts and settings through one JSON file in a user-chosen folder
/// (e.g. iCloud Drive), so no CloudKit or paid developer account is needed. History and API keys stay local.
/// shortcut: whole-file last-writer-wins per minute; simultaneous edits on two Macs keep only the newer file.
@MainActor
final class FolderSyncService {
    static let shared = FolderSyncService()
    static let folderPathKey = "SyncFolderPath"
    static let fileName = "reo-sync.json"

    private static let lastSeenRemoteDateKey = "SyncLastSeenRemoteDate"
    private static let lastSyncedHashKey = "SyncLastSyncedHash"
    private static let interval: TimeInterval = 60

    private struct Dependencies {
        let enhancementService: AIEnhancementService
        let recordingShortcutManager: RecordingShortcutManager
        let menuBarManager: MenuBarManager
        let recorderUIManager: RecorderUIManager
        let modelContext: ModelContext
        let transcriptionModelManager: TranscriptionModelManager
    }

    private var dependencies: Dependencies?
    private var timer: Timer?
    private var isSyncing = false
    private let defaults = UserDefaults.standard
    private let logger = Logger(subsystem: "de.stillworks.reo", category: "FolderSync")

    func configure(
        enhancementService: AIEnhancementService, recordingShortcutManager: RecordingShortcutManager,
        menuBarManager: MenuBarManager, recorderUIManager: RecorderUIManager, modelContext: ModelContext,
        transcriptionModelManager: TranscriptionModelManager
    ) {
        dependencies = Dependencies(
            enhancementService: enhancementService, recordingShortcutManager: recordingShortcutManager,
            menuBarManager: menuBarManager, recorderUIManager: recorderUIManager, modelContext: modelContext,
            transcriptionModelManager: transcriptionModelManager)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { _ in
            Task { @MainActor in await FolderSyncService.shared.syncNow() }
        }
        Task { await syncNow() }
    }

    /// Call after the folder changes so the new location starts fresh.
    func resetState() {
        defaults.removeObject(forKey: Self.lastSeenRemoteDateKey)
        defaults.removeObject(forKey: Self.lastSyncedHashKey)
        Task { await syncNow() }
    }

    func syncNow() async {
        guard !isSyncing, let deps = dependencies,
            let folder = defaults.string(forKey: Self.folderPathKey), !folder.isEmpty
        else { return }
        isSyncing = true
        defer { isSyncing = false }

        let fileURL = URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(Self.fileName)
        let remoteDate = Self.modificationDate(of: fileURL)

        do {
            let local = try await localSnapshot(deps)
            let action = ReoLogic.syncAction(
                remoteDate: remoteDate,
                lastSeenRemoteDate: defaults.object(forKey: Self.lastSeenRemoteDateKey) as? Date,
                localHash: Self.hash(local),
                lastSyncedHash: defaults.string(forKey: Self.lastSyncedHashKey))

            switch action {
            case .none:
                return
            case .pull:
                // Off the main thread: reading an iCloud/Nextcloud placeholder downloads it first.
                // A failed read just retries next tick.
                let data = try await Task.detached { try Data(contentsOf: fileURL) }.value
                let remote = try JSONDecoder().decode(BackupFile.self, from: data)
                // Model choices stay per Mac; everything else in the modes comes from the other Mac.
                let backup = BackupFile(
                    version: remote.version, customPrompts: remote.customPrompts,
                    modeConfigs: ReoLogic.keepingLocalModelChoices(
                        incoming: remote.modeConfigs, local: ModeManager.shared.configurations),
                    modeShortcuts: remote.modeShortcuts, vocabularyWords: remote.vocabularyWords,
                    wordReplacements: remote.wordReplacements, generalSettings: remote.generalSettings,
                    customEmojis: remote.customEmojis, customCloudModels: remote.customCloudModels,
                    reoSettings: remote.reoSettings)
                try await BackupImporter.apply(
                    backup, categories: Set(BackupCategory.allCases),
                    enhancementService: deps.enhancementService,
                    recordingShortcutManager: deps.recordingShortcutManager,
                    menuBarManager: deps.menuBarManager, mediaController: .shared, playbackController: .shared,
                    recorderUIManager: deps.recorderUIManager, modelContext: deps.modelContext,
                    transcriptionModelManager: deps.transcriptionModelManager,
                    dictionaryMode: .replace)
                // Remember our own state after import, so the next tick doesn't push it straight back.
                defaults.set(Self.hash(try await localSnapshot(deps)), forKey: Self.lastSyncedHashKey)
                defaults.set(remoteDate, forKey: Self.lastSeenRemoteDateKey)
                logger.info("Pulled settings from sync folder")
            case .push:
                try await Task.detached {
                    try FileManager.default.createDirectory(
                        at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try local.write(to: fileURL, options: .atomic)
                }.value
                defaults.set(Self.hash(local), forKey: Self.lastSyncedHashKey)
                defaults.set(Self.modificationDate(of: fileURL), forKey: Self.lastSeenRemoteDateKey)
                logger.info("Pushed settings to sync folder")
            }
        } catch {
            logger.error("Folder sync failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func localSnapshot(_ deps: Dependencies) async throws -> Data {
        let backup = await ImportExportService.shared.makeBackupFile(
            enhancementService: deps.enhancementService, recordingShortcutManager: deps.recordingShortcutManager,
            menuBarManager: deps.menuBarManager, mediaController: .shared, playbackController: .shared,
            recorderUIManager: deps.recorderUIManager, modelContext: deps.modelContext)
        // Fetch order isn't stable; sort so unchanged content always hashes the same.
        let stable = BackupFile(
            version: backup.version, customPrompts: backup.customPrompts, modeConfigs: backup.modeConfigs,
            modeShortcuts: backup.modeShortcuts,
            vocabularyWords: backup.vocabularyWords?.sorted { $0.word < $1.word },
            wordReplacements: backup.wordReplacements, generalSettings: backup.generalSettings,
            customEmojis: backup.customEmojis, customCloudModels: backup.customCloudModels,
            reoSettings: backup.reoSettings)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(stable)
    }

    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func modificationDate(of url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }
}

extension ModeConfig: MachineModelChoice {
    var transcriptionModelName: String? {
        get { selectedTranscriptionModelName }
        set { selectedTranscriptionModelName = newValue }
    }
    var aiProvider: String? {
        get { selectedAIProvider }
        set { selectedAIProvider = newValue }
    }
    var aiModel: String? {
        get { selectedAIModel }
        set { selectedAIModel = newValue }
    }
}
