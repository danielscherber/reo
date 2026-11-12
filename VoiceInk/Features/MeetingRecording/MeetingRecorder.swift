import Atomics
import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation
import os

/// Records a meeting's audio: everything other apps play (a Core Audio process tap) plus the microphone.
/// Both run through one private aggregate device, so they share a clock and stay in sync.
/// Writes one AAC file per track (microphone, and system audio unless switched off), so they can be
/// edited, muted or transcribed separately.
@MainActor
final class MeetingRecorder: ObservableObject {
    static let shared = MeetingRecorder()

    enum State: Equatable { case idle, recording, paused }
    enum RecorderError: LocalizedError {
        case noMicrophone, coreAudio(String, OSStatus)
        var errorDescription: String? {
            switch self {
            case .noMicrophone: return String(localized: "No microphone available for the meeting recording.")
            case .coreAudio(let step, let status):
                return String(format: String(localized: "Meeting recording failed (%@, %d)."), step, Int(status))
            }
        }
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var elapsedSeconds = 0
    private(set) var appName: String?
    private(set) var fileURLs: [URL] = []
    /// Where the tracks get combined after stopping.
    private var outputURL: URL?
    private var startDate: Date?

    static let includeSystemAudioKey = "MeetingIncludeSystemAudio"
    static var includesSystemAudio: Bool {
        UserDefaults.standard.object(forKey: includeSystemAudioKey) as? Bool ?? true
    }

    static let folderPathKey = "MeetingFolderPath"
    static let autoTranscribeKey = "MeetingAutoTranscribe"
    static let transcriptionModeKey = "MeetingTranscriptionModeID"

    static var defaultFolder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("reo Meetings", isDirectory: true)
    }

    static var folder: URL {
        if let path = UserDefaults.standard.string(forKey: folderPathKey), !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return defaultFolder
    }

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var io: IOState?
    private var timer: Timer?
    private var sampleRate: Double = 48_000
    private let ioQueue = DispatchQueue(label: "de.stillworks.reo.meeting-io", qos: .userInteractive)
    private let logger = Logger(subsystem: "de.stillworks.reo", category: "MeetingRecorder")

    func start(appName: String?) throws {
        guard state == .idle else { return }
        do {
            try startAudio(appName: appName)
        } catch {
            teardown()
            throw error
        }
        self.appName = appName
        state = .recording
        elapsedSeconds = 0
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            Task { @MainActor in MeetingRecorder.shared.tick() }
        }
    }

    func togglePause() {
        guard let io, state != .idle else { return }
        let pause = state == .recording
        io.paused.store(pause, ordering: .relaxed)
        state = pause ? .paused : .recording
    }

    /// Stops and finalizes the track files. Safe to call when idle; must run before quitting or the .m4a files
    /// stay unreadable.
    @discardableResult
    func stop() -> (tracks: [URL], output: URL?, start: Date?) {
        guard state != .idle else { return ([], nil, nil) }
        let result = (tracks: fileURLs, output: outputURL, start: startDate)
        teardown()
        state = .idle
        appName = nil
        fileURLs = []
        outputURL = nil
        startDate = nil
        return result
    }

    /// Packs the track files into one .m4a with one audio track each (no re-encoding). Track files are removed
    /// only after the combined file exists, so a failure never loses audio. Returns the files to show.
    nonisolated static func combine(tracks: [URL], into output: URL, start: Date?) async -> [URL] {
        let fileManager = FileManager.default
        var target = output
        var counter = 2
        // Two recordings started in the same minute of the same app: "… Teams 2.m4a".
        while fileManager.fileExists(atPath: target.path) {
            target = output.deletingLastPathComponent().appendingPathComponent(
                "\(output.deletingPathExtension().lastPathComponent) \(counter).m4a")
            counter += 1
        }
        do {
            let composition = AVMutableComposition()
            for url in tracks {
                let asset = AVURLAsset(url: url)
                guard let source = try await asset.loadTracks(withMediaType: .audio).first else { continue }
                let duration = try await asset.load(.duration)
                guard duration > .zero,
                    let track = composition.addMutableTrack(withMediaType: .audio,
                        preferredTrackID: kCMPersistentTrackID_Invalid)
                else { continue }
                try track.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: source, at: .zero)
            }
            guard !composition.tracks.isEmpty,
                let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough)
            else { return tracks }
            // Exact start second, so transcripts can show real clock times.
            if let start { export.metadata = [MeetingTranscriber.startDateMetadata(start)] }
            try await export.export(to: target, as: .m4a)
            for url in tracks { try? fileManager.removeItem(at: url) }
            return [target]
        } catch {
            Logger(subsystem: "de.stillworks.reo", category: "MeetingRecorder")
                .error("Combining meeting tracks failed, keeping track files: \(error.localizedDescription)")
            try? fileManager.removeItem(at: target)
            return tracks
        }
    }

    private func tick() {
        guard let io else { return }
        elapsedSeconds = Int(Double(io.framesWritten.load(ordering: .relaxed)) / sampleRate)
    }

    // MARK: - Core Audio

    private func startAudio(appName: String?) throws {
        guard let micID = AudioDeviceManager.shared.resolveCurrentRecordingDevice().deviceID,
            let micUID = Self.deviceUID(micID)
        else { throw RecorderError.noMicrophone }

        let includeSystem = Self.includesSystemAudio
        var aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "reo Meeting",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: micUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: micUID]],
        ]
        if includeSystem {
            // Tap every process except reo itself, so dictation sounds don't land in the recording.
            // shortcut: taps all other apps (music, notifications included); per-app taps break on helper processes.
            let excluded = Self.ownProcessObject().map { [$0] } ?? []
            let tap = CATapDescription(stereoGlobalTapButExcludeProcesses: excluded)
            tap.uuid = UUID()
            tap.name = "reo Meeting"
            tap.isPrivate = true
            try check(AudioHardwareCreateProcessTap(tap, &tapID), "create tap")
            aggregate[kAudioAggregateDeviceTapListKey] = [
                [kAudioSubTapUIDKey: tap.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]
            ]
        }
        try check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID), "create device")

        sampleRate = Self.nominalSampleRate(aggregateID) ?? 48_000
        // Sub-device (mic) streams come first, tap streams last (checked on hardware: [1, 2]).
        let channels = Self.inputChannelsPerBuffer(aggregateID)
        guard channels.count >= (includeSystem ? 2 : 1) else { throw RecorderError.coreAudio("streams", -1) }

        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let start = Date()
        startDate = start
        outputURL = Self.folder.appendingPathComponent(ReoLogic.meetingFileName(start: start, appName: appName))
        let micURL = Self.folder.appendingPathComponent(ReoLogic.meetingFileName(
            start: start, appName: appName, track: String(localized: "Microphone")))
        let micFile = try createFile(at: micURL, channels: 1)
        fileURLs = [micURL]
        var systemFile: ExtAudioFileRef?
        let systemChannels = includeSystem ? channels[channels.count - 1] : 0
        if includeSystem {
            let systemURL = Self.folder.appendingPathComponent(ReoLogic.meetingFileName(
                start: start, appName: appName, track: String(localized: "System Audio")))
            do {
                systemFile = try createFile(at: systemURL, channels: systemChannels)
            } catch {
                ExtAudioFileDispose(micFile)
                throw error
            }
            fileURLs.append(systemURL)
        }

        let io = IOState(micFile: micFile, micChannels: channels[0], systemFile: systemFile,
            systemBufferIndex: channels.count - 1, systemChannels: systemChannels)
        self.io = io
        try check(AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, ioQueue) { _, input, _, _, _ in
            io.process(input)
        }, "create io")
        try check(AudioDeviceStart(aggregateID, ioProcID), "start")
        logger.info("Meeting recording started at \(self.sampleRate) Hz, channels \(channels)")
    }

    private func createFile(at url: URL, channels: Int) throws -> ExtAudioFileRef {
        let channels = UInt32(channels)
        var fileFormat = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0, mBytesPerPacket: 0,
            mFramesPerPacket: 1024, mBytesPerFrame: 0, mChannelsPerFrame: channels, mBitsPerChannel: 0, mReserved: 0)
        var file: ExtAudioFileRef?
        try check(ExtAudioFileCreateWithURL(url as CFURL, kAudioFileM4AType, &fileFormat, nil,
            AudioFileFlags.eraseFile.rawValue, &file), "create file")
        guard let file else { throw RecorderError.coreAudio("create file", -1) }
        var client = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: 4 * channels,
            mFramesPerPacket: 1, mBytesPerFrame: 4 * channels, mChannelsPerFrame: channels, mBitsPerChannel: 32,
            mReserved: 0)
        try check(ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &client), "file format")
        // Primes the async writer so the first real write from the audio thread doesn't allocate.
        try check(ExtAudioFileWriteAsync(file, 0, nil), "prime file")
        return file
    }

    private func teardown() {
        timer?.invalidate()
        timer = nil
        if aggregateID != kAudioObjectUnknown {
            if let ioProcID {
                AudioDeviceStop(aggregateID, ioProcID)
                AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        // Disposing flushes pending async writes and finalizes the AAC files.
        if let io {
            ExtAudioFileDispose(io.micFile)
            if let systemFile = io.systemFile { ExtAudioFileDispose(systemFile) }
        }
        ioProcID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        io = nil
    }

    private func check(_ status: OSStatus, _ step: String) throws {
        guard status == noErr else {
            logger.error("Meeting recording \(step, privacy: .public) failed: \(status)")
            throw RecorderError.coreAudio(step, status)
        }
    }

    // MARK: - Property helpers

    private static func address(_ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func deviceUID(_ device: AudioObjectID) -> String? {
        var address = address(kAudioDevicePropertyDeviceUID)
        var uid: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid) == noErr else { return nil }
        return uid?.takeRetainedValue() as String?
    }

    private static func nominalSampleRate(_ device: AudioObjectID) -> Double? {
        var address = address(kAudioDevicePropertyNominalSampleRate)
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &rate) == noErr && rate > 0 ? rate : nil
    }

    private static func inputChannelsPerBuffer(_ device: AudioObjectID) -> [Int] {
        var address = address(kAudioDevicePropertyStreamConfiguration, scope: kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, raw) == noErr else { return [] }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.map { Int($0.mNumberChannels) }
    }

    static func ownProcessObject() -> AudioObjectID? {
        var address = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pid = ProcessInfo.processInfo.processIdentifier
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
            UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }
}

/// Everything the realtime audio thread touches; preallocated so the callback never allocates or locks.
private final class IOState: @unchecked Sendable {
    let micFile: ExtAudioFileRef
    let systemFile: ExtAudioFileRef?
    let paused = ManagedAtomic(false)
    let framesWritten = ManagedAtomic<Int>(0)
    private let micChannels: Int
    private let systemBufferIndex: Int
    private let systemChannels: Int
    private let capacity = 16_384
    private let micBuffer: UnsafeMutablePointer<Float>

    init(micFile: ExtAudioFileRef, micChannels: Int, systemFile: ExtAudioFileRef?, systemBufferIndex: Int,
        systemChannels: Int) {
        self.micFile = micFile
        self.systemFile = systemFile
        self.micChannels = max(1, micChannels)
        self.systemBufferIndex = systemBufferIndex
        self.systemChannels = max(1, systemChannels)
        micBuffer = .allocate(capacity: capacity)
    }

    deinit { micBuffer.deallocate() }

    // shortcut: assumes Float32 interleaved IOProc buffers (the HAL default); add conversion if a device differs.
    func process(_ input: UnsafePointer<AudioBufferList>) {
        guard !paused.load(ordering: .relaxed) else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard let mic = buffers.first, let micData = mic.mData?.assumingMemoryBound(to: Float.self) else { return }
        let frames = min(Int(mic.mDataByteSize) / (micChannels * 4), capacity)
        guard frames > 0 else { return }

        // Voice track: mono, first mic channel.
        let voice: UnsafeMutablePointer<Float>
        if micChannels == 1 {
            voice = micData
        } else {
            ReoLogic.extractChannel(0, from: micData, channels: micChannels, frames: frames, into: micBuffer)
            voice = micBuffer
        }
        var micList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
            mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: voice))
        guard ExtAudioFileWriteAsync(micFile, UInt32(frames), &micList) == noErr else { return }
        framesWritten.wrappingIncrement(by: frames, ordering: .relaxed)

        // System track: written as delivered, same frame count thanks to the shared aggregate clock.
        guard let systemFile, buffers.count > systemBufferIndex,
            let systemData = buffers[systemBufferIndex].mData
        else { return }
        let systemFrames = min(Int(buffers[systemBufferIndex].mDataByteSize) / (systemChannels * 4), frames)
        var systemList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
            mNumberChannels: UInt32(systemChannels), mDataByteSize: UInt32(systemFrames * systemChannels * 4),
            mData: systemData))
        ExtAudioFileWriteAsync(systemFile, UInt32(systemFrames), &systemList)
    }
}
