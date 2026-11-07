import AppKit
import Foundation
import os

/// Tells the user when new whisper.cpp models appear on Hugging Face, without an app update.
/// Only a hint: nothing is downloaded automatically.
/// shortcut: watches whisper.cpp .bin files only; add Parakeet/FluidAudio repos if those start shipping new models.
@MainActor
enum ModelUpdateHintService {
    private static let knownKey = "ReoKnownRemoteWhisperModels"
    private static let lastCheckKey = "ReoLastModelHintCheck"
    private static let checkInterval: TimeInterval = 24 * 60 * 60
    private static let repoAPI = URL(string: "https://huggingface.co/api/models/ggerganov/whisper.cpp")!
    private static let repoPage = URL(string: "https://huggingface.co/ggerganov/whisper.cpp/tree/main")!
    private static let logger = Logger(subsystem: "de.stillworks.reo", category: "ModelUpdateHints")

    /// Pure diff: first run only records a baseline, later runs report names not seen before.
    nonisolated static func diff(remote: [String], known: [String]?) -> (new: [String], known: [String]) {
        let models = remote.filter { $0.hasSuffix(".bin") }
        guard let known else { return ([], models.sorted()) }
        let seen = Set(known)
        let new = models.filter { !seen.contains($0) }.sorted()
        return (new, Array(seen.union(models)).sorted())
    }

    static func checkIfDue(defaults: UserDefaults = .standard) {
        let last = defaults.object(forKey: lastCheckKey) as? Date ?? .distantPast
        guard Date().timeIntervalSince(last) > checkInterval else { return }

        Task {
            struct Repo: Decodable {
                struct Sibling: Decodable { let rfilename: String }
                let siblings: [Sibling]
            }
            do {
                let (data, _) = try await URLSession.shared.data(from: repoAPI)
                let remote = try JSONDecoder().decode(Repo.self, from: data).siblings.map(\.rfilename)
                let result = diff(remote: remote, known: defaults.stringArray(forKey: knownKey))
                defaults.set(result.known, forKey: knownKey)
                defaults.set(Date(), forKey: lastCheckKey)
                guard !result.new.isEmpty else { return }
                NotificationManager.shared.showNotification(
                    title: String(format: String(localized: "New Whisper model available: %@"),
                        result.new.joined(separator: ", ")),
                    type: .info,
                    duration: 10,
                    actionButton: (label: String(localized: "Show"), action: { NSWorkspace.shared.open(repoPage) })
                )
            } catch {
                // Offline or API change: try again next launch, never bother the user.
                logger.info("Model hint check failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
