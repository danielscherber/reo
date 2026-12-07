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
check(ReoLogic.meetingAppName(forBundleID: "company.thebrowser.dia.helper") == "Dia", "Dia not mistaken for Arc")
check(ReoLogic.isBrowser(bundleID: "com.apple.WebKit.GPU") && !ReoLogic.isBrowser(bundleID: "us.zoom.xos"),
    "browser vs app")
check(ReoLogic.meetingService(forURL: "https://teams.microsoft.com/v2/?meetingjoin=true") == "Teams",
    "Teams in browser")
check(ReoLogic.meetingService(forURL: "https://us02web.zoom.us/wc/join/123") == "Zoom", "Zoom web client subdomain")
check(ReoLogic.meetingService(forURL: "https://notzoom.us.evil.com/") == nil, "lookalike host rejected")
check(ReoLogic.meetingService(forURL: "https://www.youtube.com/") == nil, "other sites ignored")
let micInput: [Float] = [0.5, 9, 0.25, 8]   // 2 interleaved mic channels
var micOut = [Float](repeating: -1, count: 2)
micInput.withUnsafeBufferPointer { i in micOut.withUnsafeMutableBufferPointer { o in
    ReoLogic.extractChannel(0, from: i.baseAddress!, channels: 2, frames: 2, into: o.baseAddress!)
}}
check(micOut == [0.5, 0.25], "voice track takes the first mic channel")
let start = Date(timeIntervalSince1970: 1_794_405_000)  // 2026-11-11 13:50 UTC
check(ReoLogic.meetingFileName(start: start, appName: "Teams", track: "Mikrofon",
    timeZone: TimeZone(identifier: "Europe/Berlin")!) == "2026-11-11 14-50 Teams – Mikrofon.m4a",
    "file name in local time with track")
check(ReoLogic.meetingFileName(start: start, appName: nil, timeZone: TimeZone(identifier: "Europe/Berlin")!)
    == "2026-11-11 14-50 Meeting.m4a", "combined file name without app")
check(ReoLogic.elapsedLabel(seconds: 65) == "01:05" && ReoLogic.elapsedLabel(seconds: 3725) == "1:02:05",
    "elapsed label")


// Meeting transcript building
var signal = [Float](repeating: 0.0005, count: 16_000 * 6)            // quiet room
for i in 16_000..<32_000 { signal[i] = Float(sin(Double(i) * 0.1)) * 0.3 }   // speech 1.0–2.0 s
for i in 40_000..<48_000 { signal[i] = Float(sin(Double(i) * 0.1)) * 0.3 }   // speech 2.5–3.0 s (0.5 s pause)
for i in 80_000..<81_600 { signal[i] = Float(sin(Double(i) * 0.1)) * 0.3 }   // 0.1 s click
let segments = ReoLogic.speechSegments(signal, sampleRate: 16_000)
check(segments.count == 1, "short pause stays in one segment, click ignored: \(segments)")
check(abs(segments[0].lowerBound - 16_000) <= 320 && abs(segments[0].upperBound - 48_000) <= 320,
    "segment bounds: \(segments)")
var monologue = [Float](repeating: 0.0005, count: 16_000 * 70)
for i in 16_000..<(16_000 * 61) { monologue[i] = Float(sin(Double(i) * 0.1)) * 0.3 }  // 60 s talking
check(ReoLogic.speechSegments(monologue, sampleRate: 16_000).count == 3, "60 s monologue cut into 25 s pieces")
let berlin = TimeZone(identifier: "Europe/Berlin")!
let meetingStart = ReoLogic.meetingStart(fromFileName: "2026-11-12 08-00 Teams.m4a", timeZone: berlin)!
let transcript = ReoLogic.meetingTranscript([
    .init(offset: 754, speaker: "Ich", text: "Hallo zusammen."),
    .init(offset: 761, speaker: "Andere", text: "Hi!"),
    .init(offset: 758, speaker: "Ich", text: "Können wir starten?"),
    .init(offset: 770, speaker: "Andere", text: ""),
], start: meetingStart, timeZone: berlin)
check(transcript == "[08:12:34] Ich: Hallo zusammen. Können wir starten?\n[08:12:41] Andere: Hi!",
    "transcript lines: \(transcript)")
check(ReoLogic.meetingStart(fromFileName: "notes.m4a") == nil, "no date in name")
// Sync keeps model choices per Mac
struct TestMode: MachineModelChoice {
    let id: UUID
    var isDefault = false
    var prompt: String
    var transcriptionModelName: String?
    var isRealtimeTranscriptionEnabled = true
    var aiProvider: String?
    var aiModel: String?
}
let shared = UUID(), newRemote = UUID(), defaultID = UUID()
let localModes = [
    TestMode(id: defaultID, isDefault: true, prompt: "old", transcriptionModelName: "parakeet-redux",
        aiProvider: "Groq", aiModel: "small"),
    TestMode(id: shared, prompt: "old", transcriptionModelName: "parakeet-redux", isRealtimeTranscriptionEnabled: false,
        aiProvider: "Groq", aiModel: "small"),
]
let remoteModes = [
    TestMode(id: shared, prompt: "new prompt", transcriptionModelName: "ggml-large-v3-turbo", aiProvider: "Ollama",
        aiModel: "qwen3.5:9b"),
    TestMode(id: newRemote, prompt: "agents", transcriptionModelName: "ggml-large-v3-turbo", aiProvider: "Ollama",
        aiModel: "qwen3.5:9b"),
]
let merged = ReoLogic.keepingLocalModelChoices(incoming: remoteModes, local: localModes)
check(merged[0].prompt == "new prompt", "prompt syncs")
check(merged[0].transcriptionModelName == "parakeet-redux" && merged[0].aiProvider == "Groq"
    && merged[0].aiModel == "small" && !merged[0].isRealtimeTranscriptionEnabled, "own model choice kept")
check(merged[1].prompt == "agents" && merged[1].transcriptionModelName == "parakeet-redux"
    && merged[1].aiProvider == "Groq", "new mode uses this Mac's default models")
check(ReoLogic.keepingLocalModelChoices(incoming: remoteModes, local: [TestMode]())[0].aiProvider == "Ollama",
    "first sync without local modes takes the file as is")

// Code terms spoken as separate words
let codeTerms = ["useAudioCapture", "MinimalRecorderView.swift", "SwiftUI", "Localizable.xcstrings", "Orca", "App.swift"]
check(ReoLogic.isCodeLikeTerm("useAudioCapture") && ReoLogic.isCodeLikeTerm("App.swift")
    && !ReoLogic.isCodeLikeTerm("Orca") && !ReoLogic.isCodeLikeTerm("Mittwald"), "code-like detection")
check(ReoLogic.joiningCodeTerms("Ruf use audio capture auf.", terms: codeTerms) == "Ruf useAudioCapture auf.",
    "camelCase from spoken words")
check(ReoLogic.joiningCodeTerms("Mach die Pille in minimal recorder view punkt swift größer", terms: codeTerms)
    == "Mach die Pille in MinimalRecorderView.swift größer", "file name with spoken dot")
check(ReoLogic.joiningCodeTerms("Ergänze localizable punkt xc strings, bitte.", terms: codeTerms)
    == "Ergänze Localizable.xcstrings, bitte.", "trailing comma kept")
check(ReoLogic.joiningCodeTerms("Das ist swift ui.", terms: codeTerms) == "Das ist SwiftUI.", "two words to SwiftUI")
check(ReoLogic.joiningCodeTerms("Die orca app ist offen", terms: codeTerms) == "Die orca app ist offen",
    "plain terms and normal words untouched")
check(ReoLogic.joiningCodeTerms("Der Punkt ist wichtig", terms: codeTerms) == "Der Punkt ist wichtig",
    "spoken separator alone stays a word")
check(ReoLogic.joiningCodeTerms("in der app punkt swift", terms: codeTerms) == "in der App.swift", "short file name")

// Small-model context trimming keeps the selection
let prompt = "Rules\n\n# Context\n<CURRENTLY_SELECTED_TEXT>\nMein Absatz\n</CURRENTLY_SELECTED_TEXT>\n\n<CLIPBOARD_CONTEXT>\nclip\n</CLIPBOARD_CONTEXT>\n\n<CURRENT_WINDOW_CONTEXT>\nscreen\n</CURRENT_WINDOW_CONTEXT>"
let trimmed = ReoLogic.removingTaggedBlocks(prompt, tags: ["CURRENT_WINDOW_CONTEXT", "CLIPBOARD_CONTEXT"])
check(trimmed.contains("Mein Absatz") && trimmed.contains("Rules"), "selection and rules kept")
check(!trimmed.contains("clip") && !trimmed.contains("screen"), "screen and clipboard removed")

// Level meter: boost raises quiet input, soft limit keeps loud input below 0 dBFS
check(ReoLogic.boostedLevelDB(-30, gainDB: 0) == -30, "no boost, level unchanged")
check(abs(ReoLogic.boostedLevelDB(-30, gainDB: 6) - -24) < 0.1, "quiet input gains the full boost")
check(ReoLogic.boostedLevelDB(-2, gainDB: 12) < 0 && ReoLogic.boostedLevelDB(-2, gainDB: 12) > -1,
    "loud input is limited just below full scale")

// Echoed transcript tags are removed only when they wrap the whole answer
check(AIEnhancementOutputFilter.filter("<TRANSCRIPT>\nHallo Tom.\n</TRANSCRIPT>") == "Hallo Tom.", "echoed tags removed")
check(AIEnhancementOutputFilter.filter("Das Tag <TRANSCRIPT> bleibt.") == "Das Tag <TRANSCRIPT> bleibt.", "dictated tag kept")

// Auto-Learn: corrected or extended dictation counts, sent field or placeholder does not
let dictated = "So, jetzt hab ich mal auf Vispa gestellt, aber da hab ich keine Textvorschau."
check(ReoLogic.isEditedVersion(dictated.replacingOccurrences(of: "Vispa", with: "Whisper") + " Das Wort kam falsch.", of: dictated), "corrected and extended")
check(ReoLogic.isEditedVersion("Whisper", of: "Vispa"), "single word corrected")
for placeholder in ["", "\n", "Ask anything", "Frage stellen", "Frag etwas", "/ für Befehle", "@ für Dateiverweise"] {
    for original in [dictated, "nee", "ja", "okay", "ändern", "Vispa"] {
        check(!ReoLogic.isEditedVersion(placeholder, of: original), "\(original) is not \(placeholder)")
    }
}

// AI results: corrections pass, invented text and swapped addressee do not
for (original, corrected) in [
    ("wir treffen uns am montag äh nein am mittwoch", "Wir treffen uns am Mittwoch."),
    ("mit wald", "Mittwald"),
    ("erstens die pille größer machen zweitens den branch feature schrägstrich marker nach get hub pushen",
        "1. Die Pille größer machen.\n2. Den Branch `feature/marker` nach GitHub pushen."),
    ("ähm kannst du in der app punkt swift die funktion apply gain so ändern dass sie maximal vierundzwanzig dezibel verstärkt",
        "Kannst du in `App.swift` die Funktion `applyGain` so ändern, dass sie maximal 24 dB verstärkt?"),
    ("das kostet fünfzehn tausend euro und dauert vierzig stunden", "Das kostet 15.000 € und dauert 40 Stunden."),
    ("der pfad ist application support schrägstrich de punkt stillworks punkt reo", "Der Pfad ist `Application Support/de.stillworks.reo`."),
] { check(ReoLogic.isFaithfulCorrection(corrected, of: original), "correction kept: \(corrected)") }
for (original, corrected) in [
    ("So, ich habe mal wieder umgestellt und jetzt schauen wir mal, ob das entsprechend funktioniert. Dann müsste man mit Whisper auch gucken, ob OpenAI was macht.",
        "Bau mal.\n\n1. Die Vorschau prüfen.\n2. Mit `Whisper` überprüfen, ob `OpenAI` reagiert."),
    ("Jag", "Kannst du in `App.swift` die Funktion `applyGain` so ändern, dass sie maximal 24 dB verstärkt?"),
    ("Du musst das machen und mir den Link schicken.", "Ich muss das machen und mir den Link schicken."),
    ("Machen wir die Startseite oder siehst du das anders?", "Machen wir die Startseite oder sehen Sie das anders?"),
    ("Ich hätte gerne, dass die Tage eine quadratische Form haben.", "Kannst du die Tage quadratisch gestalten?"),
] { check(!ReoLogic.isFaithfulCorrection(corrected, of: original), "invented or swapped: \(corrected)") }

// Auto-Learn finds a dictation with paragraphs however the editor stores the blank line
let paragraphs = "Erster Absatz (mit Klammer).\n\nZweiter Absatz."
for field in ["Erster Absatz (mit Klammer).\nZweiter Absatz.", "Erster Absatz (mit Klammer).Zweiter Absatz.",
    "Vorher. Erster\u{00A0}Absatz (mit Klammer).\n\u{200B}\nZweiter Absatz.\n"] {
    let range = ReoLogic.rangeIgnoringWhitespace(of: paragraphs, in: field)
    let found = range.map { (field as NSString).substring(with: $0) } ?? ""
    check(found.hasPrefix("Erster") && found.hasSuffix("Zweiter Absatz."), "paragraphs found in \(field)")
}
check(ReoLogic.rangeIgnoringWhitespace(of: paragraphs, in: "Ask anything") == nil, "not in other text")
check(ReoLogic.rangeIgnoringWhitespace(of: "ja gut", in: "ja gut ja gut") == nil, "ambiguous match refused")

// oMLX server address
for address in ["http://localhost:8000", " http://localhost:8000/v1/ ", "localhost:8000", "http://localhost:8000/v1/chat/completions"] {
    check(ReoLogic.serverRoot(address) == "http://localhost:8000", "server root of \(address)")
}
check(ReoLogic.serverRoot("  ") == nil, "empty address refused")

print("reo logic: all checks passed")
