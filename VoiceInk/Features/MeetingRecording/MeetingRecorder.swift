import Atomics
import AudioToolbox
import CoreAudio
import Foundation
import os

/// Records a meeting's audio: everything other apps play (a Core Audio process tap) plus the microphone.
/// Both run through one private aggregate device, so they share a clock and stay in sync.
/// Writes stereo AAC: left = own microphone, right = everyone else.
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
    private(set) var fileURL: URL?

    static var folder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("reo Meetings", isDirectory: true)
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

    /// Stops and finalizes the file. Safe to call when idle; must run before quitting or the .m4a stays unreadable.
    @discardableResult
    func stop() -> URL? {
        guard state != .idle else { return nil }
        let url = fileURL
        teardown()
        state = .idle
        appName = nil
        fileURL = nil
        return url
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

        // Tap every process except reo itself, so dictation sounds don't land in the meeting file.
        // shortcut: taps all other apps (music, notifications included); per-app taps break on helper processes.
        let excluded = Self.ownProcessObject().map { [$0] } ?? []
        let tap = CATapDescription(stereoGlobalTapButExcludeProcesses: excluded)
        tap.uuid = UUID()
        tap.name = "reo Meeting"
        tap.isPrivate = true
        try check(AudioHardwareCreateProcessTap(tap, &tapID), "create tap")

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "reo Meeting",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: micUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: micUID]],
            kAudioAggregateDeviceTapListKey: [
                [kAudioSubTapUIDKey: tap.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]
            ],
        ]
        try check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID), "create device")

        sampleRate = Self.nominalSampleRate(aggregateID) ?? 48_000
        // Sub-device (mic) streams come first, tap streams last.
        let channels = Self.inputChannelsPerBuffer(aggregateID)
        guard channels.count >= 2 else { throw RecorderError.coreAudio("streams", -1) }

        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let url = Self.folder.appendingPathComponent(ReoLogic.meetingFileName(start: Date(), appName: appName))
        let file = try createFile(at: url)
        fileURL = url

        let io = IOState(file: file, micChannels: channels[0], systemBufferIndex: channels.count - 1,
            systemChannels: channels[channels.count - 1])
        self.io = io
        try check(AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, ioQueue) { _, input, _, _, _ in
            io.process(input)
        }, "create io")
        try check(AudioDeviceStart(aggregateID, ioProcID), "start")
        logger.info("Meeting recording started at \(self.sampleRate) Hz, channels \(channels)")
    }

    private func createFile(at url: URL) throws -> ExtAudioFileRef {
        var fileFormat = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0, mBytesPerPacket: 0,
            mFramesPerPacket: 1024, mBytesPerFrame: 0, mChannelsPerFrame: 2, mBitsPerChannel: 0, mReserved: 0)
        var file: ExtAudioFileRef?
        try check(ExtAudioFileCreateWithURL(url as CFURL, kAudioFileM4AType, &fileFormat, nil,
            AudioFileFlags.eraseFile.rawValue, &file), "create file")
        guard let file else { throw RecorderError.coreAudio("create file", -1) }
        var client = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: 8,
            mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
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
        // Disposing flushes pending async writes and finalizes the AAC file.
        if let file = io?.file { ExtAudioFileDispose(file) }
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
    let file: ExtAudioFileRef
    let paused = ManagedAtomic(false)
    let framesWritten = ManagedAtomic<Int>(0)
    private let micChannels: Int
    private let systemBufferIndex: Int
    private let systemChannels: Int
    private let capacity = 16_384
    private let buffer: UnsafeMutablePointer<Float>

    init(file: ExtAudioFileRef, micChannels: Int, systemBufferIndex: Int, systemChannels: Int) {
        self.file = file
        self.micChannels = max(1, micChannels)
        self.systemBufferIndex = systemBufferIndex
        self.systemChannels = max(1, systemChannels)
        buffer = .allocate(capacity: capacity * 2)
    }

    deinit { buffer.deallocate() }

    // shortcut: assumes Float32 interleaved IOProc buffers (the HAL default); add conversion if a device differs.
    func process(_ input: UnsafePointer<AudioBufferList>) {
        guard !paused.load(ordering: .relaxed) else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard buffers.count > systemBufferIndex else { return }
        let mic = buffers[0], system = buffers[systemBufferIndex]
        let micFrames = Int(mic.mDataByteSize) / (micChannels * 4)
        let systemFrames = Int(system.mDataByteSize) / (systemChannels * 4)
        let frames = min(max(micFrames, systemFrames), capacity)
        guard frames > 0 else { return }

        ReoLogic.interleaveMeetingFrames(
            mic: micFrames >= frames ? mic.mData?.assumingMemoryBound(to: Float.self) : nil,
            micChannels: micChannels,
            system: systemFrames >= frames ? system.mData?.assumingMemoryBound(to: Float.self) : nil,
            systemChannels: systemChannels, frames: frames, into: buffer)

        var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
            mNumberChannels: 2, mDataByteSize: UInt32(frames * 8), mData: buffer))
        if ExtAudioFileWriteAsync(file, UInt32(frames), &list) == noErr {
            framesWritten.wrappingIncrement(by: frames, ordering: .relaxed)
        }
    }
}
