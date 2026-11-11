// Checks reo's data-touching logic against the shipped sources. Run: make test-logic
import Foundation

func check(_ condition: Bool, _ message: String, line: Int = #line) {
    if !condition { print("FAIL line \(line): \(message)"); exit(1) }
}

// Sync decision
let t1 = Date(timeIntervalSince1970: 100), t2 = Date(timeIntervalSince1970: 200)
check(ReoLogic.syncAction(remoteDate: nil, lastSeenRemoteDate: nil, localHash: "a", lastSyncedHash: nil) == .push,
    "first Mac creates the file")
check(ReoLogic.syncAction(remoteDate: t1, lastSeenRemoteDate: nil, localHash: "a", lastSyncedHash: nil) == .pull,
    "joining Mac takes the existing file")
check(ReoLogic.syncAction(remoteDate: t1, lastSeenRemoteDate: t1, localHash: "a", lastSyncedHash: "a") == .none,
    "nothing changed")
check(ReoLogic.syncAction(remoteDate: t1, lastSeenRemoteDate: t1, localHash: "b", lastSyncedHash: "a") == .push,
    "local edit is pushed")
check(ReoLogic.syncAction(remoteDate: t2, lastSeenRemoteDate: t1, localHash: "b", lastSyncedHash: "a") == .pull,
    "newer remote wins over local edit")

// Model hints
let first = ReoLogic.newModels(remote: ["a.bin", "x.zip"], known: nil)
check(first.new.isEmpty && first.known == ["a.bin"], "first run only records a baseline")
let second = ReoLogic.newModels(remote: ["a.bin", "b.bin"], known: first.known)
check(second.new == ["b.bin"], "new model reported")
check(ReoLogic.newModels(remote: ["b.bin"], known: second.known).new.isEmpty, "removed model is not noise")

// Legacy migration
let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent("reo-logic-\(UUID().uuidString)")
defer { try? fm.removeItem(at: root) }
let legacy = root.appendingPathComponent(AppIdentity.legacySupportDirectoryName)
let copied = root.appendingPathComponent(AppIdentity.supportDirectoryName).appendingPathComponent("dictionary.store")
try! fm.createDirectory(at: legacy, withIntermediateDirectories: true)
try! "dict".write(to: legacy.appendingPathComponent("dictionary.store"), atomically: true, encoding: .utf8)
let suite = "reo-logic-\(UUID().uuidString)"
let defaults = UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }
defaults.set("mine", forKey: "Existing")

AppIdentity.migrateLegacyDataIfNeeded(defaults: defaults, legacyDefaults: ["Shortcut": 54],
    appSupport: root, legacyAppIsRunning: true)
check(!fm.fileExists(atPath: copied.path) && defaults.object(forKey: "Shortcut") == nil,
    "skips while VoiceInk is running")

AppIdentity.migrateLegacyDataIfNeeded(defaults: defaults, legacyDefaults: ["Shortcut": 54, "Existing": "theirs"],
    appSupport: root, legacyAppIsRunning: false)
check(defaults.integer(forKey: "Shortcut") == 54, "settings copied")
check(defaults.string(forKey: "Existing") == "mine", "never overwrites reo's own values")
check(fm.fileExists(atPath: copied.path), "data copied")
check(fm.fileExists(atPath: legacy.appendingPathComponent("dictionary.store").path), "VoiceInk data untouched")

try! fm.removeItem(at: copied)
AppIdentity.migrateLegacyDataIfNeeded(defaults: defaults, legacyDefaults: ["Shortcut": 1],
    appSupport: root, legacyAppIsRunning: false)
check(!fm.fileExists(atPath: copied.path) && defaults.integer(forKey: "Shortcut") == 54, "runs only once")


// Meeting recording
check(ReoLogic.meetingAppName(forBundleID: "com.microsoft.teams2") == "Teams", "Teams detected")
check(ReoLogic.meetingAppName(forBundleID: "com.google.Chrome.helper") == "Chrome", "browser helper detected")
check(ReoLogic.meetingAppName(forBundleID: "com.apple.Music") == nil, "non-meeting app ignored")
let mic: [Float] = [0.5, 9, 0.25, 9]          // 2 mic channels, only the first is used
let sys: [Float] = [0.2, 0.4, -0.2, -0.4]     // stereo system audio, mixed to mono
var out = [Float](repeating: -1, count: 4)
mic.withUnsafeBufferPointer { m in sys.withUnsafeBufferPointer { s in out.withUnsafeMutableBufferPointer { o in
    ReoLogic.interleaveMeetingFrames(mic: m.baseAddress, micChannels: 2, system: s.baseAddress, systemChannels: 2,
        frames: 2, into: o.baseAddress!)
}}}
check(abs(out[0] - 0.5) < 1e-6 && abs(out[1] - 0.3) < 1e-6 && abs(out[2] - 0.25) < 1e-6 && abs(out[3] + 0.3) < 1e-6,
    "left = mic, right = mixed system audio")
out = [-1, -1, -1, -1]
out.withUnsafeMutableBufferPointer { o in
    ReoLogic.interleaveMeetingFrames(mic: nil, micChannels: 1, system: nil, systemChannels: 0, frames: 2,
        into: o.baseAddress!)
}
check(out == [0, 0, 0, 0], "missing input writes silence")
let start = Date(timeIntervalSince1970: 1_794_405_000)  // 2026-11-11 13:50 UTC
check(ReoLogic.meetingFileName(start: start, appName: "Teams", timeZone: TimeZone(identifier: "Europe/Berlin")!)
    == "2026-11-11 14-50 Teams.m4a", "file name in local time")
check(ReoLogic.elapsedLabel(seconds: 65) == "01:05" && ReoLogic.elapsedLabel(seconds: 3725) == "1:02:05",
    "elapsed label")

print("reo logic: all checks passed")
