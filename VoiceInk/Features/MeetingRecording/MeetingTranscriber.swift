import AVFoundation
import Foundation

/// Turns a reo meeting file (track 1 = own microphone, track 2 = everyone else) into a transcript with
/// wall-clock times and speakers: "[08:12:34] Ich: …". Other audio files are left to the normal pipeline.
enum MeetingTranscriber {
    static let startDateKey = "de.stillworks.reo.meeting-start"
    private static let sampleRate = 16_000

    static func isMeetingFile(_ url: URL) async -> Bool {
        (try? await AVURLAsset(url: url).loadTracks(withMediaType: .audio).count) == 2
    }

    /// Both tracks mixed, so the saved recording in History plays the whole meeting.
    static func mixedSamples(of url: URL, processor: AudioProcessor) async throws -> [Float] {
        let mic = try await processor.samples(ofTrack: 0, in: url)
        let others = try await processor.samples(ofTrack: 1, in: url)
        var mixed = [Float](repeating: 0, count: max(mic.count, others.count))
        for i in mic.indices { mixed[i] = mic[i] * 0.5 }
        for i in others.indices { mixed[i] += others[i] * 0.5 }
        return mixed
    }

    /// `transcribeChunk` turns 16 kHz mono samples into cleaned text with the user's chosen model.
    static func transcribe(
        _ url: URL, processor: AudioProcessor, transcribeChunk: ([Float]) async throws -> String
    ) async throws -> String {
        let speakers = [String(localized: "Me"), String(localized: "Others")]
        var turns: [ReoLogic.MeetingTurn] = []
        for (track, speaker) in speakers.enumerated() {
            let samples = try await processor.samples(ofTrack: track, in: url)
            for segment in ReoLogic.speechSegments(samples, sampleRate: sampleRate) {
                try Task.checkCancellation()
                let text = try await transcribeChunk(Array(samples[segment]))
                turns.append(.init(offset: Double(segment.lowerBound) / Double(sampleRate), speaker: speaker,
                    text: text.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
        }
        return ReoLogic.meetingTranscript(turns, start: await startDate(of: url))
    }

    /// Exact start written by the recorder; else the minute in the file name; else the file's creation date.
    static func startDate(of url: URL) async -> Date {
        let metadata = (try? await AVURLAsset(url: url).load(.metadata)) ?? []
        for item in metadata where item.identifier == .quickTimeMetadataCreationDate
            || item.commonKey == .commonKeyCreationDate
        {
            if let value = try? await item.load(.stringValue),
                let date = ISO8601DateFormatter().date(from: value)
            {
                return date
            }
        }
        if let date = ReoLogic.meetingStart(fromFileName: url.lastPathComponent) { return date }
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return attributes?[.creationDate] as? Date ?? Date()
    }

    /// Metadata item the recorder adds when combining tracks, read back by `startDate(of:)`.
    static func startDateMetadata(_ start: Date) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = .commonIdentifierCreationDate
        item.value = ISO8601DateFormatter().string(from: start) as NSString
        return item
    }
}
