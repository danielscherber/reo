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
        ("com.hnc.Discord", "Discord"),
    ] + browsers

    /// Browsers by bundle id prefix; their meetings are named from the front tab's URL when possible.
    static let browsers: [(prefix: String, name: String)] = [
        ("com.google.Chrome", "Chrome"), ("com.apple.Safari", "Safari"), ("com.apple.WebKit", "Safari"),
        ("company.thebrowser.dia", "Dia"), ("company.thebrowser.", "Arc"), ("com.microsoft.edgemac", "Edge"),
        ("org.mozilla.firefox", "Firefox"), ("com.brave.Browser", "Brave"), ("ai.perplexity.comet", "Comet"),
        ("com.operasoftware.Opera", "Opera"), ("com.vivaldi.Vivaldi", "Vivaldi"), ("com.kagi.kagimacOS", "Orion"),
    ]

    static func isBrowser(bundleID: String) -> Bool {
        browsers.contains { bundleID.hasPrefix($0.prefix) }
    }

    /// Names a browser meeting from its tab URL, e.g. "https://teams.microsoft.com/v2/..." -> "Teams".
    static func meetingService(forURL url: String) -> String? {
        guard let host = URL(string: url)?.host?.lowercased() else { return nil }
        let services: [(suffix: String, name: String)] = [
            ("teams.microsoft.com", "Teams"), ("teams.live.com", "Teams"), ("teams.cloud.microsoft", "Teams"),
            ("meet.google.com", "Google Meet"), ("zoom.us", "Zoom"), ("webex.com", "Webex"),
            ("meet.jit.si", "Jitsi"), ("whereby.com", "Whereby"),
        ]
        return services.first { host == $0.suffix || host.hasSuffix("." + $0.suffix) }?.name
    }

    static func meetingAppName(forBundleID bundleID: String) -> String? {
        meetingApps.first { bundleID.hasPrefix($0.prefix) }?.name
    }

    /// Copies one channel out of an interleaved buffer (the first mic channel; multi-channel interfaces
    /// would otherwise record silence or crosstalk into the voice track).
    static func extractChannel(
        _ channel: Int, from input: UnsafePointer<Float>, channels: Int, frames: Int,
        into output: UnsafeMutablePointer<Float>
    ) {
        for frame in 0..<frames { output[frame] = input[frame * channels + channel] }
    }

    /// "2026-11-11 14-50 Teams.m4a" for the combined file; a track suffix names the per-track recording files.
    static func meetingFileName(start: Date, appName: String?, track: String? = nil, timeZone: TimeZone = .current)
        -> String
    {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH-mm"
        let base = "\(formatter.string(from: start)) \(appName ?? "Meeting")"
        return track.map { "\(base) – \($0).m4a" } ?? "\(base).m4a"
    }

    static func elapsedLabel(seconds: Int) -> String {
        let h = seconds / 3600, m = seconds / 60 % 60, s = seconds % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }
}
