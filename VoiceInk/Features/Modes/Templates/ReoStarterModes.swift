import Foundation

/// reo's built-in "KI & Coding" and "Terminal" modes with their prompts, created once.
/// Fixed ids make both Macs create the same modes, so folder sync matches them instead of duplicating;
/// after creation they belong to the user and sync like any other mode.
@MainActor
enum ReoStarterModes {
    private static let seededKey = "ReoStarterModesSeededV1"

    static let codingPromptID = UUID(uuidString: "5E0C0D1A-0000-4000-8000-000000000001")!
    static let terminalPromptID = UUID(uuidString: "5E0C0D1A-0000-4000-8000-000000000002")!
    static let codingModeID = UUID(uuidString: "5E0C0D1A-0000-4000-8000-000000000011")!
    static let terminalModeID = UUID(uuidString: "5E0C0D1A-0000-4000-8000-000000000012")!

    static let codingPrompt = """
        Ich diktiere Anweisungen an KI-Assistenten und Coding-Agenten (Claude, ChatGPT, Orca, Cursor). Ich spreche Deutsch mit englischen Fachbegriffen.

        - Fachbegriffe, Produkt-, Datei- und Funktionsnamen exakt und englisch lassen. Typische Erkennungsfehler: "Rio" → reo, "mit wald" → Mittwald, "Tschätt GPT"/"JIGBT" → ChatGPT, "olama" → Ollama, "klaud" → Claude, "orka" → Orca, "flu id audio" → FluidAudio, "get hub" → GitHub.
        - Gesprochenes "Punkt", "Schrägstrich", "Unterstrich", "Bindestrich" in Namen und Pfaden als . / _ - schreiben. Groß-/Kleinschreibung von Pfaden und Domains nicht ändern.
        - Dateinamen, Pfade, Branches und Funktionen in `Backticks`.
        - Mehrere Aufgaben als nummerierte Liste.
        - Meine Wörter und Verben behalten, nur Füllwörter entfernen.

        Beispiele
        Diktat: ähm kannst du in der app punkt swift die funktion apply gain so ändern dass sie maximal vierundzwanzig dezibel verstärkt
        Ergebnis: Kannst du in `App.swift` die Funktion `applyGain` so ändern, dass sie maximal 24 dB verstärkt?

        Diktat: erstens die pille größer machen zweitens den branch feature schrägstrich marker nach get hub pushen
        Ergebnis:
        1. Die Pille größer machen.
        2. Den Branch `feature/marker` nach GitHub pushen.

        Diktat: der pfad ist application support schrägstrich de punkt stillworks punkt reo
        Ergebnis: Der Pfad ist `Application Support/de.stillworks.reo`.
        """

    static let terminalPrompt = """
        Ich diktiere Terminal-Befehle. Gib nur die Befehle aus, einen pro Zeile, klein geschrieben wie gesprochen, ohne Erklärung, ohne Nummern, ohne Backticks, ohne Satzzeichen am Ende. "Rio" → reo, "get hub" → github.
        Beispiel: Diktat "git push origin rio und danach make signed" → Ergebnis:
        git push origin reo
        make signed
        """

    static func seedIfNeeded(enhancementService: AIEnhancementService, modeManager: ModeManager = .shared) {
        guard !UserDefaults.standard.bool(forKey: seededKey) else { return }
        defer { UserDefaults.standard.set(true, forKey: seededKey) }

        var prompts = enhancementService.customPrompts
        if !prompts.contains(where: { $0.id == codingPromptID }) {
            prompts.append(CustomPrompt(id: codingPromptID, title: "KI & Coding", promptText: codingPrompt))
        }
        if !prompts.contains(where: { $0.id == terminalPromptID }) {
            prompts.append(CustomPrompt(id: terminalPromptID, title: "Terminal", promptText: terminalPrompt))
        }
        enhancementService.customPrompts = prompts

        // Models come from this Mac's default mode: they depend on what is installed here.
        let base = modeManager.configurations.first(where: \.isDefault) ?? modeManager.configurations.first
        func mode(id: UUID, name: String, symbol: String, apps: [(String, String)], urls: [String], promptID: UUID,
            screenContext: Bool) -> ModeConfig {
            ModeConfig(
                id: id, name: name, icon: .symbol(symbol),
                appConfigs: apps.map { AppConfig(bundleIdentifier: $0.0, appName: $0.1) },
                urlConfigs: urls.isEmpty ? nil : urls.map { URLConfig(url: $0) },
                isAIEnhancementEnabled: true, selectedPrompt: promptID.uuidString,
                selectedTranscriptionModelName: base?.selectedTranscriptionModelName,
                isRealtimeTranscriptionEnabled: base?.isRealtimeTranscriptionEnabled ?? true,
                selectedLanguage: "de", useSelectedTextContext: screenContext, useScreenCapture: screenContext,
                selectedAIProvider: base?.selectedAIProvider, selectedAIModel: base?.selectedAIModel)
        }

        var configurations = modeManager.configurations
        if !configurations.contains(where: { $0.id == codingModeID }) {
            configurations.append(mode(
                id: codingModeID, name: "KI & Coding", symbol: "chevron.left.forwardslash.chevron.right",
                apps: [
                    ("com.anthropic.claudefordesktop", "Claude"), ("com.stablyai.orca", "Orca"),
                    ("com.openai.chat", "ChatGPT"), ("com.openai.codex", "Codex"),
                    ("com.todesktop.230313mzl4w4u92", "Cursor"), ("com.microsoft.VSCode", "Visual Studio Code"),
                    ("com.apple.dt.Xcode", "Xcode"),
                ],
                urls: ["chatgpt.com", "claude.ai"], promptID: codingPromptID, screenContext: true))
        }
        if !configurations.contains(where: { $0.id == terminalModeID }) {
            // No screen context: terminal windows often show secrets and long logs.
            configurations.append(mode(
                id: terminalModeID, name: "Terminal", symbol: "apple.terminal.fill",
                apps: [
                    ("com.apple.Terminal", "Terminal"), ("com.mitchellh.ghostty", "Ghostty"),
                    ("com.googlecode.iterm2", "iTerm"), ("dev.warp.Warp-Stable", "Warp"),
                ],
                urls: [], promptID: terminalPromptID, screenContext: false))
        }
        modeManager.configurations = configurations
        modeManager.saveConfigurations()
    }
}
