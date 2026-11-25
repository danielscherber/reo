import Foundation
import FoundationModels

/// Apple's on-device language model (Apple Intelligence, macOS 26+): free, private, nothing to download.
enum AppleIntelligenceService {
    static let modelName = "Apple On-Device"

    static var isAvailable: Bool {
        guard #available(macOS 26.0, *) else { return false }
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    /// Why the model can't be used right now, in words for the settings screen.
    static var unavailableReason: String? {
        guard #available(macOS 26.0, *) else { return String(localized: "Requires macOS 26 or later.") }
        switch SystemLanguageModel.default.availability {
        case .available:
            return nil
        case .unavailable(.appleIntelligenceNotEnabled):
            return String(localized: "Turn on Apple Intelligence in System Settings.")
        case .unavailable(.deviceNotEligible):
            return String(localized: "This Mac does not support Apple Intelligence.")
        case .unavailable(.modelNotReady):
            return String(localized: "Apple Intelligence is still downloading its model.")
        case .unavailable:
            return String(localized: "Apple Intelligence is not available.")
        }
    }

    static func enhance(systemPrompt: String, text: String) async throws -> String {
        guard #available(macOS 26.0, *) else {
            throw EnhancementError.customError(String(localized: "Requires macOS 26 or later."))
        }
        do {
            return try await respond(instructions: systemPrompt, text: text)
        } catch LanguageModelSession.GenerationError.exceededContextWindowSize {
            // The ~4k-token window is full. Drop screen and clipboard context first, but keep the selected
            // text: a command like "make this shorter" is about exactly that selection.
            let trimmed = withoutBackgroundContext(systemPrompt)
            do {
                return try await respond(instructions: trimmed, text: text)
            } catch LanguageModelSession.GenerationError.exceededContextWindowSize {
                throw EnhancementError.customError(String(localized:
                    "The text is too long for Apple Intelligence. Select a shorter passage or use another AI provider."))
            }
        }
    }

    static func withoutBackgroundContext(_ systemPrompt: String) -> String {
        ReoLogic.removingTaggedBlocks(systemPrompt, tags: ["CURRENT_WINDOW_CONTEXT", "CLIPBOARD_CONTEXT"])
    }

    @available(macOS 26.0, *)
    private static func respond(instructions: String, text: String) async throws -> String {
        let session = LanguageModelSession(instructions: instructions)
        let response = try await session.respond(to: text, options: GenerationOptions(temperature: 0))
        return response.content
    }
}
