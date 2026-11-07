import SwiftUI

struct MiniRecorderView<S: RecorderStateProvider & ObservableObject>: View {
    @ObservedObject var stateProvider: S
    @ObservedObject var recorder: Recorder
    @ObservedObject var assistantSession: AssistantSession
    let onRecordButtonTapped: () -> Void
    let onCloseTapped: () -> Void
    let onAssistantFollowUp: (String) -> Void
    @AppStorage(RecorderDisplaySettingsKeys.showLiveTranscript) private var showLiveTranscript = true
    @AppStorage(RecorderDisplaySettingsKeys.minimalRecorder) private var minimal = true
    @AppStorage(RecorderDisplaySettingsKeys.minimalRecorderScale) private var minimalScale = 1.0

    // MARK: - Layout Constants

    private let controlBarHeight: CGFloat = 40
    private let compactWidth: CGFloat = 184
    private let minimalWidth: CGFloat = 112
    private let minimalHeight: CGFloat = 32
    private let expandedWidth: CGFloat = 300
    private let assistantWidth: CGFloat = 520
    private let compactCornerRadius: CGFloat = 20
    private let expandedCornerRadius: CGFloat = 14

    // true when live transcript is streaming in during recording
    private var hasLiveTranscript: Bool {
        !minimal
            && showLiveTranscript
            && stateProvider.recordingState == .recording
            && !stateProvider.partialTranscript.isEmpty
    }

    private var hasAssistantResponse: Bool {
        assistantSession.isVisible
    }

    private var shouldShowCloseButton: Bool {
        hasAssistantResponse && stateProvider.recordingState == .idle && !assistantSession.isBusy
    }

    private var liveAssistantFollowUpText: String {
        guard showLiveTranscript, stateProvider.recordingState == .recording else { return "" }
        return stateProvider.partialTranscript
    }

    private var controlBar: some View {
        HStack(spacing: 0) {
            Group {
                if shouldShowCloseButton {
                    RecorderCloseButton(action: onCloseTapped)
                } else {
                    RecorderRecordButton(
                        recordingState: stateProvider.recordingState,
                        action: onRecordButtonTapped
                    )
                }
            }
            .padding(.leading, 10)

            Spacer(minLength: 0)

            RecorderStatusDisplay(
                currentState: stateProvider.recordingState,
                audioMeterProvider: recorder.audioMeterSnapshot
            )

            Spacer(minLength: 0)

            RecorderModeButton(
                buttonSize: 22,
                padding: EdgeInsets()
            )
            .padding(.trailing, 12)
        }
        .frame(height: controlBarHeight)
    }

    private var isProcessing: Bool {
        stateProvider.recordingState == .transcribing || stateProvider.recordingState == .enhancing
    }

    @ViewBuilder
    private var minimalContent: some View {
        if isProcessing {
            // Wordless and large enough to read; the stacked label+dots version shrinks to tiny text here.
            ProgressAnimation(color: .white, animationSpeed: 0.2)
                .scaleEffect(2)
                .transition(.opacity)
        } else {
            RecorderStatusDisplay(
                currentState: stateProvider.recordingState,
                audioMeterProvider: recorder.audioMeterSnapshot
            )
        }
    }

    private var minimalAccessibilityLabel: Text {
        stateProvider.recordingState == .recording ? Text("Stop Recording") : Text("Start Recording")
    }

    // Waveform-only pill; tapping it toggles recording.
    private var minimalBar: some View {
        let scaledWidth: CGFloat = minimalWidth * minimalScale
        let scaledHeight: CGFloat = minimalHeight * minimalScale
        return minimalContent
            .animation(.easeInOut(duration: 0.2), value: isProcessing)
            .padding(.horizontal, 16)
            .frame(width: minimalWidth, height: minimalHeight)
            .scaleEffect(minimalScale)
            .frame(width: scaledWidth, height: scaledHeight)
            .contentShape(Rectangle())
            .onTapGesture(perform: onRecordButtonTapped)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(minimalAccessibilityLabel)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onRecordButtonTapped() }
    }

    private var transcriptSection: some View {
        VStack(spacing: 0) {
            if hasLiveTranscript {
                LiveTranscriptView(text: stateProvider.partialTranscript)
                Divider().background(Color.white.opacity(0.15))
            }
        }
    }

    var body: some View {
        if minimal && !hasAssistantResponse {
            minimalBar
                .background(Color.black.opacity(0.82))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
                .clipShape(Capsule())
                .gesture(WindowDragGesture())
                .allowsWindowActivationEvents()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        } else {
            standardBody
        }
    }

    private var standardBody: some View {
        VStack(spacing: 0) {
            if hasAssistantResponse {
                AssistantPanelView(
                    session: assistantSession,
                    liveFollowUpText: liveAssistantFollowUpText,
                    onSend: onAssistantFollowUp
                )
                Divider().background(Color.white.opacity(0.15))
            } else {
                transcriptSection
            }
            controlBar
        }
        .frame(width: hasAssistantResponse ? assistantWidth : (hasLiveTranscript ? expandedWidth : compactWidth))
        .background(Color.black)
        .clipShape(
            RoundedRectangle(
                cornerRadius: hasLiveTranscript || hasAssistantResponse ? expandedCornerRadius : compactCornerRadius,
                style: .continuous)
        )
        .animation(.easeInOut(duration: 0.3), value: hasLiveTranscript)
        .animation(.easeInOut(duration: 0.3), value: hasAssistantResponse)
        .gesture(WindowDragGesture())
        .allowsWindowActivationEvents()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }
}
