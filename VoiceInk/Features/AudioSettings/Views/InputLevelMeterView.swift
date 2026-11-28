import SwiftUI

/// Live level test: what the microphone delivers and what reo's boost makes of it.
/// Uses its own input connection, so dictation is not affected; closes when the page closes.
@MainActor
struct InputLevelMeterView: View {
    let gainDB: Double

    @State private var monitor: CoreAudioRecorder?
    @State private var rawPeak: Float = -160
    @State private var micClipUntil = Date.distantPast
    @State private var limitUntil = Date.distantPast
    @State private var failed = false

    private static let floorDB: Float = -60

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button(monitor == nil ? "Test Level" : "Stop Test", action: toggle)
                if failed {
                    Text("Could not open the microphone.").foregroundStyle(.red)
                }
            }
            if monitor != nil {
                meterRow("Microphone", rawPeak)
                meterRow("After reo boost", ReoLogic.boostedLevelDB(rawPeak, gainDB: Float(gainDB)))
                Text("Speak normally: the lower bar should reach the green zone, never the red end.")
                    .font(.caption).foregroundStyle(.secondary)
                if Date() < micClipUntil {
                    Label("The microphone is clipping. Lower the input level in System Settings → Sound.",
                        systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                } else if Date() < limitUntil {
                    Label("reo is flattening loud peaks. Lower the boost a little.",
                        systemImage: "info.circle").foregroundStyle(.secondary)
                }
            }
        }
        .task(id: monitor != nil) { await poll() }
        .onDisappear(perform: stop)
    }

    private func meterRow(_ title: LocalizedStringKey, _ level: Float) -> some View {
        HStack {
            Text(title).frame(width: 130, alignment: .leading)
            GeometryReader { geo in
                let width = geo.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    // Target zone for speech peaks, about -18 to -6 dBFS.
                    Rectangle().fill(.green.opacity(0.18))
                        .frame(width: width * 0.2).offset(x: width * position(-18))
                    Capsule().fill(color(level)).frame(width: width * position(level))
                }
            }
            .frame(height: 8)
            Text(level <= Self.floorDB ? "–" : "\(Int(level.rounded())) dB")
                .monospacedDigit().frame(width: 52, alignment: .trailing)
        }
    }

    private func position(_ level: Float) -> CGFloat {
        CGFloat(max(0, min(1, (level - Self.floorDB) / -Self.floorDB)))
    }

    private func color(_ level: Float) -> Color {
        level >= -1 ? .red : level >= -6 ? .orange : .green
    }

    private func toggle() {
        if monitor != nil { return stop() }
        guard let deviceID = AudioDeviceManager.shared.resolveCurrentRecordingDevice().deviceID else {
            failed = true
            return
        }
        let recorder = CoreAudioRecorder()
        do {
            try recorder.startMonitoring(deviceID: deviceID)
            monitor = recorder
            failed = false
        } catch {
            failed = true
        }
    }

    private func stop() {
        monitor?.stopRecording()
        monitor = nil
        rawPeak = -160
    }

    private func poll() async {
        while let monitor, !Task.isCancelled {
            let peak = monitor.rawPeakPower
            // Rise at once, fall slowly, like a studio meter.
            rawPeak = max(peak, rawPeak - 1.5)
            if peak >= -1 { micClipUntil = Date().addingTimeInterval(2) }
            if peak + Float(gainDB) > -1 && gainDB > 0 { limitUntil = Date().addingTimeInterval(2) }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }
}
