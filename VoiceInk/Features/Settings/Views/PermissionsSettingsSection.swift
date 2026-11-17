import AVFoundation
import AppKit
import ApplicationServices
import SwiftUI

/// Live overview of every macOS permission reo uses, named like System Settings in macOS 27,
/// with a direct link to the right pane. Re-checks every two seconds while visible.
struct PermissionsSettingsSection: View {
    private enum Status {
        case granted, missing, unknown(String)
    }

    private struct Row: Identifiable {
        let id: String
        let title: LocalizedStringKey
        let purpose: LocalizedStringKey
        let status: Status
        let pane: String
        let request: (() -> Void)?
        /// Panes where reo has to be added to a list by hand; offer the app as a drag source.
        var needsDrag = false
    }

    var body: some View {
        Section {
            TimelineView(.periodic(from: .now, by: 2)) { _ in
                ForEach(rows) { row in
                    LabeledContent {
                        HStack(spacing: 8) {
                            statusLabel(row.status)
                            if row.needsDrag && !isGranted(row.status) {
                                AppDragTile()
                            }
                            Button(isGranted(row.status) ? "Open" : "Allow") {
                                if !isGranted(row.status), let request = row.request {
                                    request()
                                } else if let url = URL(string: row.pane) {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.title)
                            Text(row.purpose).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } header: {
            Text("Permissions")
        } footer: {
            Text("System Settings → Privacy & Security. reo checks these automatically.")
        }
    }

    private var rows: [Row] {
        let pane = "x-apple.systempreferences:com.apple.preference.security?"
        return [
            Row(id: "mic", title: "Microphone", purpose: "Dictation and your side of meeting recordings",
                status: microphoneStatus, pane: pane + "Privacy_Microphone",
                request: AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined
                    ? { AVCaptureDevice.requestAccess(for: .audio) { _ in } } : nil),
            Row(id: "ax", title: "Device Control and Data Access",
                purpose: "Shortcuts, pasting text, reading the text cursor",
                status: AXIsProcessTrusted() ? .granted : .missing, pane: pane + "Privacy_Accessibility",
                request: {
                    let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                    _ = AXIsProcessTrustedWithOptions(options)
                }, needsDrag: true),
            Row(id: "screen", title: "Screen & System Audio Recording", purpose: "Screen text as context for modes",
                status: CGPreflightScreenCaptureAccess() ? .granted : .missing, pane: pane + "Privacy_ScreenCapture",
                request: { _ = CGRequestScreenCaptureAccess() }, needsDrag: true),
            // macOS offers no way to query this one; it is asked for on the first meeting recording.
            Row(id: "audio", title: "System Audio Recording", purpose: "The others' voices in meeting recordings",
                status: .unknown(String(localized: "Asked at first meeting")), pane: pane + "Privacy_ScreenCapture",
                request: nil, needsDrag: true),
            Row(id: "automation", title: "Automation", purpose: "Reading the browser's web address",
                status: automationStatus, pane: pane + "Privacy_Automation", request: nil),
        ]
    }

    private var microphoneStatus: Status {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .granted
        case .notDetermined: return .unknown(String(localized: "Not asked yet"))
        default: return .missing
        }
    }

    /// Checks the browsers that are running right now, without triggering a permission prompt.
    private var automationStatus: Status {
        let running = BrowserType.allCases.filter { browser in
            !NSRunningApplication.runningApplications(withBundleIdentifier: browser.bundleIdentifier).isEmpty
        }
        guard !running.isEmpty else { return .unknown(String(localized: "No browser open")) }
        var allowed: [String] = []
        var denied = false
        for browser in running {
            guard var target = NSAppleEventDescriptor(bundleIdentifier: browser.bundleIdentifier).aeDesc?.pointee
            else { continue }
            let result = AEDeterminePermissionToAutomateTarget(
                &target, typeWildCard, typeWildCard, false)
            if result == noErr { allowed.append(browser.displayName) }
            if result == OSStatus(errAEEventNotPermitted) { denied = true }
        }
        if denied { return .missing }
        return allowed.isEmpty
            ? .unknown(String(localized: "Asked on first use"))
            : .granted
    }

    private func isGranted(_ status: Status) -> Bool {
        if case .granted = status { return true }
        return false
    }

    @ViewBuilder
    private func statusLabel(_ status: Status) -> some View {
        switch status {
        case .granted:
            Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .missing:
            Label("Not allowed", systemImage: "xmark.circle.fill").foregroundStyle(.red)
        case .unknown(let text):
            Label(text, systemImage: "questionmark.circle").foregroundStyle(.secondary)
        }
    }
}

/// reo's own icon as a drag source: dropping it into a System Settings list adds reo,
/// just like dragging it from the Applications folder.
private struct AppDragTile: View {
    var body: some View {
        HStack(spacing: 4) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath))
                .resizable()
                .frame(width: 22, height: 22)
            Text("Drag").font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
        .onDrag { NSItemProvider(object: Bundle.main.bundleURL as NSURL) }
        .help("Drag reo into the list in System Settings")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("reo app, drag into the list in System Settings")
    }
}
