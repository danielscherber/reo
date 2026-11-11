import Foundation

/// Pure decisions behind reo's sync and model hints, kept free of app types so
/// `make test-logic` can compile and check exactly the code the app ships.
enum ReoLogic {
    enum SyncAction: Equatable { case none, pull, push }

    /// Newer file from another Mac wins; otherwise push when local content changed since the last sync.
    static func syncAction(
        remoteDate: Date?, lastSeenRemoteDate: Date?, localHash: String, lastSyncedHash: String?
    ) -> SyncAction {
        if let remoteDate, lastSeenRemoteDate.map({ remoteDate > $0 }) ?? true { return .pull }
        return localHash == lastSyncedHash ? .none : .push
    }

    /// First run only records a baseline; later runs report model files not seen before.
    static func newModels(remote: [String], known: [String]?) -> (new: [String], known: [String]) {
        let models = remote.filter { $0.hasSuffix(".bin") }
        guard let known else { return ([], models.sorted()) }
        let seen = Set(known)
        let new = models.filter { !seen.contains($0) }.sorted()
        return (new, Array(seen.union(models)).sorted())
    }

    // MARK: - Meeting recording

    /// Meeting apps by bundle id prefix (helpers like "com.google.Chrome.helper" match their app).
    static let meetingApps: [(prefix: String, name: String)] = [
        ("com.microsoft.teams", "Teams"), ("us.zoom.", "Zoom"), ("com.cisco.webex", "Webex"),
        ("Cisco-Systems.Spark", "Webex"), ("com.apple.FaceTime", "FaceTime"), ("com.tinyspeck.slackmacgap", "Slack"),
        ("com.hnc.Discord", "Discord"), ("com.google.Chrome", "Chrome"), ("com.apple.Safari", "Safari"),
        ("com.apple.WebKit", "Safari"), ("company.thebrowser.", "Arc"), ("com.microsoft.edgemac", "Edge"),
        ("org.mozilla.firefox", "Firefox"), ("com.brave.Browser", "Brave"),
    ]

    static func meetingAppName(forBundleID bundleID: String) -> String? {
        meetingApps.first { bundleID.hasPrefix($0.prefix) }?.name
    }

    /// Writes one stereo frame block: left = own microphone (first mic channel), right = everyone else
    /// (system audio mixed to mono). Separate sides let a later transcript tell "me" from "others".
    static func interleaveMeetingFrames(
        mic: UnsafePointer<Float>?, micChannels: Int, system: UnsafePointer<Float>?, systemChannels: Int,
        frames: Int, into output: UnsafeMutablePointer<Float>
    ) {
        for frame in 0..<frames {
            output[frame * 2] = mic.map { $0[frame * micChannels] } ?? 0
            var mixed: Float = 0
            if let system, systemChannels > 0 {
                for channel in 0..<systemChannels { mixed += system[frame * systemChannels + channel] }
                mixed /= Float(systemChannels)
            }
            output[frame * 2 + 1] = mixed
        }
    }

    static func meetingFileName(start: Date, appName: String?, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH-mm"
        return "\(formatter.string(from: start)) \(appName ?? "Meeting").m4a"
    }

    static func elapsedLabel(seconds: Int) -> String {
        let h = seconds / 3600, m = seconds / 60 % 60, s = seconds % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }
}
