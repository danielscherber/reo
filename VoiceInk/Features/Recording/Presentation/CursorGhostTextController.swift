import AppKit
import ApplicationServices
import Combine
import SwiftUI

/// Option B: shows the live (streaming) transcript as gray text right at the text cursor of the focused app.
/// Apps that don't report a caret position via Accessibility simply show nothing; the correction chip still
/// appears after pasting.
/// shortcut: no uncertain-word underline yet; whisper token probabilities aren't exposed, add when they are.
@MainActor
final class CursorGhostTextController {
    static let shared = CursorGhostTextController()
    static let enabledKey = "LiveTextAtCursor"

    private var cancellables: Set<AnyCancellable> = []
    private var panel: NSPanel?
    private var caret: CGRect?
    private let model = GhostTextModel()

    func configure(engine: VoiceInkEngine) {
        cancellables.removeAll()
        engine.$recordingState
            .removeDuplicates()
            .sink { [weak self] state in
                guard let self else { return }
                // Caret is read once at start: while dictating, focus stays in the target field.
                caret = state == .recording && UserDefaults.standard.bool(forKey: Self.enabledKey)
                    ? Self.caretRect() : nil
                if caret == nil { hide() }
            }
            .store(in: &cancellables)
        engine.$partialTranscript
            .sink { [weak self] text in self?.show(text) }
            .store(in: &cancellables)
    }

    private func show(_ text: String) {
        guard let caret, !text.isEmpty, let screen = Self.screen(containing: caret) else { return hide() }
        model.text = text
        model.fontSize = min(max(caret.height * 0.8, 11), 28)

        let panel = self.panel ?? makePanel()
        let topLeft = Self.cocoaPoint(fromAXTopLeft: CGPoint(x: caret.maxX + 2, y: caret.minY))
        let maxWidth = min(560, screen.visibleFrame.maxX - topLeft.x - 8)
        guard maxWidth > 80 else { return hide() }
        model.maxWidth = maxWidth
        panel.contentView?.layoutSubtreeIfNeeded()
        let size = panel.contentView?.fittingSize ?? .zero
        panel.setFrame(NSRect(x: topLeft.x, y: topLeft.y - size.height, width: size.width, height: size.height),
            display: true)
        panel.orderFrontRegardless()
    }

    private func hide() {
        panel?.orderOut(nil)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
            defer: false)
        panel.contentView = NSHostingView(rootView: GhostTextView(model: model))
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        self.panel = panel
        return panel
    }

    /// Caret rectangle in Accessibility (top-left origin) screen coordinates, if the focused app reports one.
    private static func caretRect() -> CGRect? {
        let system = AXUIElementCreateSystemWide()
        // Runs on the main thread at recording start; a hung target app must not freeze reo.
        AXUIElementSetMessagingTimeout(system, 0.25)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
            let focused, CFGetTypeID(focused) == AXUIElementGetTypeID()
        else { return nil }
        let element = focused as! AXUIElement

        var range: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &range) == .success,
            let range
        else { return nil }

        var bounds: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element, kAXBoundsForRangeParameterizedAttribute as CFString, range, &bounds) == .success,
            let bounds, CFGetTypeID(bounds) == AXValueGetTypeID()
        else { return nil }

        var rect = CGRect.zero
        guard AXValueGetValue(bounds as! AXValue, .cgRect, &rect), rect.height > 0 else { return nil }
        return rect
    }

    /// AX uses a top-left origin on the primary screen; AppKit uses bottom-left.
    nonisolated static func cocoaPoint(fromAXTopLeft point: CGPoint, primaryHeight: CGFloat? = nil) -> CGPoint {
        let height = primaryHeight ?? NSScreen.screens.first?.frame.height ?? 0
        return CGPoint(x: point.x, y: height - point.y)
    }

    private static func screen(containing axRect: CGRect) -> NSScreen? {
        let point = cocoaPoint(fromAXTopLeft: CGPoint(x: axRect.midX, y: axRect.midY))
        return NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
    }
}

@MainActor
private final class GhostTextModel: ObservableObject {
    @Published var text = ""
    @Published var fontSize: CGFloat = 14
    @Published var maxWidth: CGFloat = 400
}

private struct GhostTextView: View {
    @ObservedObject var model: GhostTextModel

    var body: some View {
        Text(model.text)
            .font(.system(size: model.fontSize))
            .foregroundStyle(.secondary)
            .lineLimit(3)
            .truncationMode(.head)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(.background.opacity(0.85), in: RoundedRectangle(cornerRadius: 4))
            .frame(maxWidth: model.maxWidth, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityHidden(true)
    }
}
