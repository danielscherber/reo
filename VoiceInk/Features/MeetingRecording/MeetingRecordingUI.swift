import AppKit
import Combine
import CoreAudio
import SwiftUI

/// Watches for meeting apps using the microphone and offers to record the meeting audio.
@MainActor
final class MeetingDetector {
    static let shared = MeetingDetector()

    private var timer: Timer?
    /// Apps already offered during their current call; cleared once they stop using the microphone.
    private var offered: Set<String> = []

    func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in
            Task { @MainActor in MeetingDetector.shared.poll() }
        }
    }

    private func poll() {
        let active = Self.meetingAppsUsingMicrophone()
        offered.formIntersection(active)
        guard MeetingRecorder.shared.state == .idle,
            let app = active.subtracting(offered).sorted().first
        else { return }
        offered.insert(app)
        MeetingHintController.shared.show(appName: app)
    }

    /// Names of meeting apps whose processes currently capture microphone input (macOS 14.4+ process objects).
    static func meetingAppsUsingMicrophone() -> Set<String> {
        let ownBundleID = Bundle.main.bundleIdentifier ?? ""
        var names: Set<String> = []
        for process in processObjects() where isRunningInput(process) {
            guard let bundleID = bundleID(of: process), !bundleID.hasPrefix(ownBundleID),
                let name = ReoLogic.meetingAppName(forBundleID: bundleID)
            else { continue }
            names.insert(name)
        }
        return names
    }

    private static func processObjects() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &objects) == noErr else { return [] }
        return objects
    }

    private static func isRunningInput(_ process: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningInput,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(process, &address, 0, nil, &size, &running) == noErr && running != 0
    }

    private static func bundleID(of process: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyBundleID,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(process, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }
}

// MARK: - Hint pill

@MainActor
final class MeetingHintController {
    static let shared = MeetingHintController()
    private var panel: NSPanel?
    private var hideTask: Task<Void, Never>?

    func show(appName: String) {
        hide()
        let view = MeetingHintView(
            appName: appName,
            onRecord: { [weak self] in
                self?.hide()
                MeetingRecordingActions.start(appName: appName)
            },
            onDismiss: { [weak self] in self?.hide() })
        let hosting = NSHostingView(rootView: view)
        guard let frame = MiniRecorderPanel.calculateWindowMetrics(size: hosting.fittingSize)?.offsetBy(dx: 0, dy: 48)
        else { return }
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
            defer: false)
        panel.contentView = hosting
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.orderFrontRegardless()
        self.panel = panel
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    func hide() {
        hideTask?.cancel()
        panel?.orderOut(nil)
        panel = nil
    }
}

private struct MeetingHintView: View {
    let appName: String
    let onRecord: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Image(systemName: "waveform.circle.fill").foregroundStyle(.white.opacity(0.8))
                Text(String(format: String(localized: "%@ meeting detected"), appName))
                    .foregroundStyle(.white)
                Button(action: onRecord) {
                    Label("Record Audio", systemImage: "record.circle")
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(.white.opacity(0.16), in: Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white)
                Button(action: onDismiss) {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).padding(4)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.6))
                .accessibilityLabel("Dismiss")
            }
            // German law (§201 StGB) requires everyone's consent before recording a conversation.
            Text("Only record with everyone's consent.")
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.55))
                .padding(.leading, 26)
        }
        .font(.system(size: 12))
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
        .fixedSize()
    }
}

// MARK: - Menu bar item while recording

@MainActor
enum MeetingRecordingActions {
    static func start(appName: String?) {
        do {
            try MeetingRecorder.shared.start(appName: appName)
            MeetingStatusItem.shared.show()
        } catch {
            NotificationManager.shared.showNotification(title: error.localizedDescription, type: .error, duration: 6)
        }
    }

    static func stop() {
        MeetingStatusItem.shared.hide()
        let urls = MeetingRecorder.shared.stop()
        guard !urls.isEmpty else { return }
        NotificationManager.shared.showNotification(
            title: String(localized: "Meeting audio saved"), type: .success, duration: 6,
            actionButton: (label: String(localized: "Show"),
                action: { NSWorkspace.shared.activateFileViewerSelecting(urls) }))
    }
}

@MainActor
final class MeetingStatusItem: NSObject {
    static let shared = MeetingStatusItem()
    private var item: NSStatusItem?
    private var cancellables: Set<AnyCancellable> = []
    private let pauseItem = NSMenuItem(title: "", action: #selector(togglePause), keyEquivalent: "")

    func show() {
        guard item == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        pauseItem.target = self
        menu.addItem(pauseItem)
        let stopItem = NSMenuItem(title: String(localized: "Stop and Save"), action: #selector(stop), keyEquivalent: "")
        stopItem.target = self
        menu.addItem(stopItem)
        menu.addItem(.separator())
        let folderItem = NSMenuItem(title: String(localized: "Open Meetings Folder"), action: #selector(openFolder),
            keyEquivalent: "")
        folderItem.target = self
        menu.addItem(folderItem)
        item.menu = menu
        self.item = item

        let recorder = MeetingRecorder.shared
        recorder.$elapsedSeconds.combineLatest(recorder.$state)
            .sink { [weak self] seconds, state in self?.update(seconds: seconds, state: state) }
            .store(in: &cancellables)
    }

    func hide() {
        cancellables.removeAll()
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
    }

    private func update(seconds: Int, state: MeetingRecorder.State) {
        let paused = state == .paused
        let title = NSMutableAttributedString(string: paused ? "❚❚ " : "● ", attributes: [
            .foregroundColor: paused ? NSColor.secondaryLabelColor : NSColor.systemRed])
        title.append(NSAttributedString(string: ReoLogic.elapsedLabel(seconds: seconds), attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)]))
        item?.button?.attributedTitle = title
        item?.button?.setAccessibilityLabel(paused ? String(localized: "Meeting recording paused") : String(localized: "Recording meeting"))
        pauseItem.title = paused ? String(localized: "Resume") : String(localized: "Pause")
    }

    @objc private func togglePause() { MeetingRecorder.shared.togglePause() }
    @objc private func stop() { MeetingRecordingActions.stop() }
    @objc private func openFolder() {
        try? FileManager.default.createDirectory(at: MeetingRecorder.folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(MeetingRecorder.folder)
    }
}
