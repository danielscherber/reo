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

    // MARK: - Meeting transcripts

    /// Speech regions of a mono track as sample ranges. The threshold adapts to the track's own noise floor,
    /// so a quiet microphone and loud system audio both work; short pauses stay inside one region.
    static func speechSegments(
        _ samples: [Float], sampleRate: Int, maxGap: Double = 0.8, minLength: Double = 0.4, maxLength: Double = 25
    ) -> [Range<Int>] {
        let frame = sampleRate / 50  // 20 ms
        guard frame > 0, samples.count >= frame else { return [] }
        let frameCount = samples.count / frame
        var levels = [Float](repeating: 0, count: frameCount)
        for f in 0..<frameCount {
            var sum: Float = 0
            for i in f * frame..<(f + 1) * frame { sum += samples[i] * samples[i] }
            levels[f] = 10 * log10(max(sum / Float(frame), 1e-10))
        }
        let noiseFloor = levels.sorted()[frameCount / 10]
        // Capped at -35 dBFS: a track that is nearly all speech must not mistake speech for its noise floor.
        let threshold = min(max(noiseFloor + 12, -50), -35)

        var regions: [Range<Int>] = []
        var start: Int?
        var lastVoiced = 0
        let gapFrames = Int(maxGap * 50)
        for f in 0..<frameCount {
            if levels[f] >= threshold {
                if start == nil { start = f }
                lastVoiced = f
            } else if let s = start, f - lastVoiced > gapFrames {
                regions.append(s..<(lastVoiced + 1))
                start = nil
            }
        }
        if let s = start { regions.append(s..<(lastVoiced + 1)) }

        let minFrames = Int(minLength * 50), maxFrames = Int(maxLength * 50)
        var result: [Range<Int>] = []
        for region in regions where region.count >= minFrames {
            // Long monologues are cut into pieces the transcription models handle well.
            var cursor = region.lowerBound
            while cursor < region.upperBound {
                let end = min(cursor + maxFrames, region.upperBound)
                result.append((cursor * frame)..<min(end * frame, samples.count))
                cursor = end
            }
        }
        return result
    }

    struct MeetingTurn: Equatable {
        let offset: TimeInterval
        let speaker: String
        let text: String
    }

    /// "[08:12:34] Ich: …" lines in time order; consecutive pieces of the same speaker become one line.
    static func meetingTranscript(_ turns: [MeetingTurn], start: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "HH:mm:ss"
        var lines: [(offset: TimeInterval, speaker: String, text: String)] = []
        for turn in turns.sorted(by: { $0.offset < $1.offset }) where !turn.text.isEmpty {
            if let last = lines.last, last.speaker == turn.speaker {
                lines[lines.count - 1].text += " " + turn.text
            } else {
                lines.append((turn.offset, turn.speaker, turn.text))
            }
        }
        return lines.map { line in
            "[\(formatter.string(from: start.addingTimeInterval(line.offset)))] \(line.speaker): \(line.text)"
        }.joined(separator: "\n")
    }

    /// Start time from the file name when the file carries no metadata, e.g. "2026-11-11 14-50 Teams.m4a".
    static func meetingStart(fromFileName name: String, timeZone: TimeZone = .current) -> Date? {
        guard name.count >= 16 else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH-mm"
        return formatter.date(from: String(name.prefix(16)))
    }

    // MARK: - Sync: model choices stay per Mac

    /// Merges modes from another Mac but keeps this Mac's model choices: models depend on what is installed
    /// (an MacBook without Ollama or a 7 GB model), prompts and rules do not. Modes new to this Mac take the
    /// model choices of this Mac's default mode, so they work without a download.
    static func keepingLocalModelChoices<Mode: MachineModelChoice>(incoming: [Mode], local: [Mode]) -> [Mode] {
        let localByID = Dictionary(local.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let fallback = local.first(where: \.isDefault)
        return incoming.map { remote in
            guard let source = localByID[remote.id] ?? fallback else { return remote }
            var merged = remote
            merged.transcriptionModelName = source.transcriptionModelName
            merged.isRealtimeTranscriptionEnabled = source.isRealtimeTranscriptionEnabled
            merged.aiProvider = source.aiProvider
            merged.aiModel = source.aiModel
            return merged
        }
    }

    // MARK: - Code terms spoken as separate words

    /// Spoken separators that stand for "." "/" "_" "-" inside code names.
    private static let spokenSeparators: Set<String> = [
        "punkt", "dot", "point", "schrägstrich", "slash", "unterstrich", "underscore", "bindestrich", "dash", "minus",
    ]

    /// A dictionary term reads as code when it has inner capitals, digits or . / _ - (useAudioCapture,
    /// MinimalRecorderView.swift, SwiftUI). Plain words like "Orca" stay with the phonetic matcher.
    static func isCodeLikeTerm(_ term: String) -> Bool {
        guard !term.contains(" "), term.count >= 3 else { return false }
        let hasSeparator = term.contains { "._-/".contains($0) }
        let innerCapital = term.dropFirst().contains { $0.isUppercase }
        return hasSeparator || innerCapital || term.contains { $0.isNumber }
    }

    private static func matchKey(_ word: String) -> String {
        String(word.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    /// Joins words that spell a code term from the dictionary: "use audio capture" → useAudioCapture,
    /// "minimal recorder view punkt swift" → MinimalRecorderView.swift. Only exact letter matches count,
    /// so ordinary sentences are left alone. Inspired by Orca's dictation term spelling (MIT, stablyai/orca).
    static func joiningCodeTerms(_ text: String, terms: [String]) -> String {
        var byKey: [String: String] = [:]
        for term in terms where isCodeLikeTerm(term) {
            let key = matchKey(term)
            if !key.isEmpty { byKey[key] = term }
        }
        guard !byKey.isEmpty else { return text }

        let words = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        var output: [String] = []
        var index = 0
        while index < words.count {
            var matched = false
            for length in stride(from: min(8, words.count - index), through: 1, by: -1) {
                let span = words[index..<(index + length)]
                let keys = span.map(matchKey)
                // A term never starts or ends with a spoken separator ("punkt swift" alone is not a file).
                guard let first = keys.first, let last = keys.last,
                    !spokenSeparators.contains(first), !spokenSeparators.contains(last), !first.isEmpty
                else { continue }
                let key = keys.filter { !spokenSeparators.contains($0) }.joined()
                guard let term = byKey[key] else { continue }
                // Keep punctuation that followed the last spoken word ("…capture," → "useAudioCapture,").
                let lastWord = span.last ?? ""
                let trailing = String(lastWord.reversed().prefix { !$0.isLetter && !$0.isNumber }.reversed())
                output.append(term + trailing)
                index += length
                matched = true
                break
            }
            if !matched {
                output.append(words[index])
                index += 1
            }
        }
        return output.joined(separator: " ")
    }

    // MARK: - Context trimming for small models

    /// Removes `<TAG>…</TAG>` blocks, e.g. screen and clipboard context, while keeping everything else,
    /// in particular the selected text a rewrite command refers to.
    static func removingTaggedBlocks(_ text: String, tags: [String]) -> String {
        var result = text
        for tag in tags {
            while let start = result.range(of: "<\(tag)>"),
                let end = result.range(of: "</\(tag)>", range: start.upperBound..<result.endIndex)
            {
                result.removeSubrange(start.lowerBound..<end.upperBound)
            }
        }
        return result
    }

    /// Peak level after reo's input boost: the gain, then the same tanh soft limit the recorder applies.
    static func boostedLevelDB(_ rawDB: Float, gainDB: Float) -> Float {
        guard gainDB > 0 else { return rawDB }
        let boosted = tanhf(powf(10, (rawDB + gainDB) / 20))
        return 20 * log10f(max(boosted, 0.000001))
    }

    /// Whether an AI result is still a correction of the dictation. False when it dropped or invented most
    /// of the words, or swapped who is addressed (du/ich/Sie). Limits chosen on 255 real dictations.
    static func isFaithfulCorrection(_ corrected: String, of original: String) -> Bool {
        func tokens(_ text: String) -> [String] {
            text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        }
        func counts(_ words: [String]) -> [String: Int] {
            words.reduce(into: [:]) { $0[$1.lowercased(), default: 0] += 1 }
        }
        // Digits are skipped: list numbers and "vierundzwanzig" -> 24 are wanted changes.
        let from = tokens(original).filter { !$0.allSatisfy(\.isNumber) }
        let to = tokens(corrected).filter { !$0.allSatisfy(\.isNumber) }
        guard !from.isEmpty, !to.isEmpty else { return true }

        let du: Set = ["du", "dir", "dich", "dein", "deine", "deinen", "deinem", "deiner", "deines"]
        let ich: Set = ["ich", "mir", "mich", "mein", "meine", "meinen", "meinem", "meiner", "meines"]
        let sie: Set = ["Sie", "Ihnen", "Ihre", "Ihren", "Ihrem", "Ihrer"]
        func persons(_ words: [String]) -> [Int] {
            [words.filter { du.contains($0.lowercased()) }.count, words.filter { ich.contains($0.lowercased()) }.count,
                words.dropFirst().filter(sie.contains).count]
        }
        let changes = zip(persons(from), persons(to)).map { $1 - $0 }
        if changes.contains(where: { $0 > 0 }), changes.contains(where: { $0 < 0 }) { return false }

        let toCounts = counts(to)
        let shared = counts(from).reduce(0) { $0 + min($1.value, toCounts[$1.key] ?? 0) }
        // Spoken self-corrections legitimately drop words, so less has to survive than may be new.
        if Double(shared) >= 0.4 * Double(from.count), Double(shared) >= 0.6 * Double(to.count) { return true }
        // A few words can all change ("mit wald" -> "Mittwald"): compare letters instead.
        guard from.count <= 6 else { return false }
        let a = Array(from.joined().lowercased()), b = Array(to.joined().lowercased())
        return Double(a.count - b.difference(from: a).removals.count) >= 0.6 * Double(max(a.count, b.count))
    }

    /// The server address without path, so a pasted "http://localhost:8000/v1/" works too. Nil when it is no address.
    static func serverRoot(_ address: String) -> String? {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: trimmed.contains("://") ? trimmed : "http://" + trimmed),
            parts.host?.isEmpty == false
        else { return nil }
        parts.path = ""
        parts.query = nil
        parts.fragment = nil
        return parts.string
    }

    /// Finds pasted text in a field whose editor changed the whitespace, e.g. turned the blank line between
    /// paragraphs into one line break or none. Nil unless there is exactly one match.
    static func rangeIgnoringWhitespace(of pasted: String, in field: String) -> NSRange? {
        let words = pasted.split(whereSeparator: \.isWhitespace)
        guard words.count > 1 else { return nil }
        let gap = "[\\s\\u00A0\\u200B\\uFEFF]"
        var pattern = NSRegularExpression.escapedPattern(for: String(words[0]))
        for (previous, next) in zip(words, words.dropFirst()) {
            let hadLineBreak = pasted[previous.endIndex..<next.startIndex].contains(where: \.isNewline)
            pattern += gap + (hadLineBreak ? "*" : "+") + NSRegularExpression.escapedPattern(for: String(next))
        }
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let matches = regex.matches(in: field, range: NSRange(field.startIndex..., in: field))
        return matches.count == 1 ? matches[0].range : nil
    }

    /// Whether `current` is still the dictated `original`, possibly corrected or extended,
    /// rather than an emptied field or its placeholder ("Ask anything").
    static func isEditedVersion(_ current: String, of original: String) -> Bool {
        func words(_ text: String) -> [String] {
            text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        }
        let originalWords = words(original)
        let currentWords = Set(words(current))
        guard !originalWords.isEmpty, !currentWords.isEmpty else { return false }
        if originalWords.filter(currentWords.contains).count * 2 >= originalWords.count { return true }
        // In very short dictations the corrected word may be all there is: compare letters.
        guard originalWords.count <= 3, current.count <= 64 else { return false }
        let from = Array(original.lowercased()), to = Array(current.lowercased())
        let shared = from.count - to.difference(from: from).removals.count
        return Double(shared) >= 0.4 * Double(max(from.count, to.count))
    }
}

/// The parts of a mode that depend on this Mac's hardware and installed models.
protocol MachineModelChoice {
    var id: UUID { get }
    var isDefault: Bool { get }
    var transcriptionModelName: String? { get set }
    var isRealtimeTranscriptionEnabled: Bool { get set }
    var aiProvider: String? { get set }
    var aiModel: String? { get set }
}
