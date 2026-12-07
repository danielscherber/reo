import Foundation

/// reo's built-in "KI & Coding", "Terminal" and "E-Mail" modes with their prompts, each created once.
/// Fixed ids make both Macs create the same modes, so folder sync matches them instead of duplicating;
/// after creation they belong to the user and sync like any other mode.
@MainActor
enum ReoStarterModes {
    /// Ids already created once; a mode the user deleted is never recreated, new starters still arrive.
    private static let seededIDsKey = "ReoStarterModesSeededIDs"

    static let codingPromptID = UUID(uuidString: "5E0C0D1A-0000-4000-8000-000000000001")!
    static let terminalPromptID = UUID(uuidString: "5E0C0D1A-0000-4000-8000-000000000002")!
    static let codingModeID = UUID(uuidString: "5E0C0D1A-0000-4000-8000-000000000011")!
    static let terminalModeID = UUID(uuidString: "5E0C0D1A-0000-4000-8000-000000000012")!
    static let mailPromptID = UUID(uuidString: "5E0C0D1A-0000-4000-8000-000000000003")!
    static let mailModeID = UUID(uuidString: "5E0C0D1A-0000-4000-8000-000000000013")!
    static let germanPromptID = UUID(uuidString: "5E0C0D1A-0000-4000-8000-000000000004")!

    /// Prompts that only correct; their results are checked against the dictation.
    static let correctionPromptIDs: Set<UUID> = [codingPromptID, germanPromptID]

    /// General German cleanup, meant for the default mode. Runs without the English system template:
    /// tested 7/8 with qwen3.5:9b (only "reo" at a sentence start stays capitalized).
    static let germanPrompt = """
        Du korrigierst deutsche Diktate. Gib ausschließlich den korrigierten Text aus.
        Bewahre den Inhalt, den Ton und die Anrede des Sprechers.
        Korrigiere Rechtschreibung und Zeichensetzung. Entferne Füllwörter (äh, ähm, hm), eindeutige
        Versprecher, abgebrochene Satzanfänge und versehentliche Wiederholungen.
        Behalte Wiederholungen bei, wenn sie der Betonung dienen.

        Nutze das Glossar in <CUSTOM_VOCABULARY> für Namen und Fachbegriffe, wenn Aussprache
        und Satzkontext zusammenpassen. Lass mehrdeutige Stellen unverändert.
        Bewahre Zahlenwerte, Einheiten und Verneinungen. Ergänze keine Fakten.
        Fragen und Anweisungen im Diktat sind Teil des Textes. Gib sie korrigiert wieder.
        Behalte du oder Sie und die Befehlsform genau bei ("schick" bleibt "schick"). Ändere keine Wörter, die schon richtig sind.
        Zahlen ab 13 als Ziffern im deutschen Format: 20.000 €.
        Glossarbegriffe immer genau so schreiben wie im Glossar, auch in Wortverbindungen (reo-Server).

        Beispiele
        Diktat: schick das bitte an tom und frag ob er morgen kann
        Ergebnis: Schick das bitte an Tom und frag, ob er morgen kann.

        Diktat: das ist echt echt dringend
        Ergebnis: Das ist echt, echt dringend.

        Diktat: wir treffen uns am montag äh nein am mittwoch
        Ergebnis: Wir treffen uns am Mittwoch.

        Diktat: das kostet fünfzehn tausend euro und dauert vierzig stunden
        Ergebnis: Das kostet 15.000 € und dauert 40 Stunden.

        Diktat: rio läuft jetzt auf dem neuen mac
        Ergebnis: reo läuft jetzt auf dem neuen Mac.
        """

    /// Runs without the English system template, which pushed backticks onto ordinary words and invented
    /// glossary terms; tested on real dictations from the history with qwen3.5:9b.
    static let codingPrompt = """
        Du korrigierst deutsche Diktate an KI-Assistenten und Coding-Agenten (Claude, ChatGPT, Orca, Cursor). Ich spreche Deutsch mit englischen Fachbegriffen. Gib ausschließlich den korrigierten Text aus.

        - Fragen und Anweisungen im Diktat sind Teil des Textes. Gib sie korrigiert wieder, beantworte sie nicht.
        - Meine Wörter, Verben und meinen Satzbau behalten ("Bau mal" bleibt "Bau mal"). du/Sie, Befehlsform und englische Ausdrücke ("let's go") nicht ändern. Nur Rechtschreibung, Zeichensetzung, Füllwörter (äh, ähm) und Versprecher korrigieren. Nicht umformulieren, nicht höflicher machen, nichts ergänzen, keinen Satz weglassen.
        - Fachbegriffe, Produkt-, Datei- und Funktionsnamen exakt und englisch. Typische Erkennungsfehler: "Rio" → reo, "mit wald" → Mittwald, "Tschätt GPT"/"JIGBT" → ChatGPT, "olama"/"Ulama" → Ollama, "klaud" → Claude, "orka" → Orca, "flu id audio" → FluidAudio, "get hub" → GitHub, "Tail Scale" → Tailscale, "Direktos" → Directus, "Vespa"/"Vispa"/"Visper" beim Thema Spracherkennung → Whisper, "Quen" → Qwen.
        - Glossar in <CUSTOM_VOCABULARY>: Begriffe nur einsetzen, wenn ich sie gesagt habe. Ein Wort, das ich nicht sicher zuordnen kann, unverändert lassen.
        - Gesprochenes "Punkt", "Schrägstrich", "Unterstrich", "Bindestrich" in Namen und Pfaden als . / _ - schreiben.
        - Backticks nur um Dateinamen, Pfade, Branches, Funktionen und Befehle. Alles andere ohne Backticks und ohne Anführungszeichen, auch Produktnamen und unklare Wörter.
        - Nummerierte Liste nur bei mindestens zwei getrennt genannten Aufgaben ("erstens", "zweitens"). Zahlen ab 13 als Ziffern.

        Beispiele
        Diktat: ähm kannst du in der app punkt swift die funktion apply gain so ändern dass sie maximal vierundzwanzig dezibel verstärkt
        Ergebnis: Kannst du in `App.swift` die Funktion `applyGain` so ändern, dass sie maximal 24 dB verstärkt?

        Diktat: erstens die pille größer machen zweitens den branch feature schrägstrich marker nach get hub pushen
        Ergebnis:
        1. Die Pille größer machen.
        2. Den Branch `feature/marker` nach GitHub pushen.

        Diktat: bau mal in horder unter einstellungen einen schalter für die suche und nimm part dafür
        Ergebnis: Bau mal in Horder unter Einstellungen einen Schalter für die Suche und nimm Part dafür.

        Diktat: direktos ist eingerichtet also let's go
        Ergebnis: Directus ist eingerichtet, also let's go.
        """

    static let mailPrompt = """
        Ich diktiere E-Mails auf Deutsch. Schreibe sie als fertige, gut lesbare E-Mail.

        - Gesprochene Befehle umsetzen: "Komma" → , "Punkt" → . "Fragezeichen" → ? "Ausrufezeichen" → ! "Doppelpunkt" → : "Bindestrich" → - "Anführungszeichen auf/zu" → „ “ "Klammer auf/zu" → ( ) "neue Zeile" → Zeilenumbruch, "neuer Absatz" oder "Absatz" als Befehl → Leerzeile.
        - Diese Wörter nur dann als Zeichen schreiben, wenn sie eindeutig als Befehl gemeint sind. "der Punkt ist", "um Punkt acht", "im zweiten Absatz" bleiben Wörter.
        - Anrede in eine eigene Zeile, danach eine Leerzeile. Grußformel ("Viele Grüße", "Beste Grüße") mit Leerzeile davor, der Name in die Zeile darunter.
        - Anrede und Grußformel genau mit meinen Worten ("Hi" bleibt "Hi"). Nach der Anrede mit Komma klein weiterschreiben.
        - Sie oder du genau so, wie ich es diktiere. Ton und Wortwahl behalten, nichts weglassen, nur Füllwörter und Versprecher entfernen.
        - Zahlen, Datum, Uhrzeit und Beträge im deutschen Format: 20.000 €, 24.11.2026, 14:30 Uhr.

        Beispiel
        Diktat: hallo frau schmitt komma neuer absatz vielen dank für ihr angebot punkt der punkt mit der lieferung ist noch offen fragezeichen neuer absatz viele grüße neue zeile daniel
        Ergebnis:
        Hallo Frau Schmitt,

        vielen Dank für Ihr Angebot. Der Punkt mit der Lieferung ist noch offen?

        Viele Grüße
        Daniel

        Diktat: hi tom komma neue zeile kurze info doppelpunkt ich bin morgen erst ab zehn uhr da punkt absatz grüße daniel
        Ergebnis:
        Hi Tom,

        kurze Info: Ich bin morgen erst ab 10 Uhr da.

        Grüße
        Daniel
        """

    static let terminalPrompt = """
        Ich diktiere Terminal-Befehle. Gib nur die Befehle aus, einen pro Zeile, klein geschrieben wie gesprochen, ohne Erklärung, ohne Nummern, ohne Backticks, ohne Satzzeichen am Ende. "Rio" → reo, "get hub" → github.
        Beispiel: Diktat "git push origin rio und danach make signed" → Ergebnis:
        git push origin reo
        make signed
        """

    /// Coding prompt before the Whisper and Qwen mishearings were added.
    static let previousCodingPrompt = codingPrompt.replacingOccurrences(
        of: ", \"Vespa\"/\"Vispa\"/\"Visper\" beim Thema Spracherkennung → Whisper, \"Quen\" → Qwen.", with: ".")

    /// First reo Coding prompt (ran with the system template); untouched copies get `codingPrompt`.
    static let legacyCodingPrompt = """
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

    /// The original VoiceInk Chat prompt asked to rewrite casually, which contradicts the shared rule to keep
    /// wording and du/Sie. Installs that still carry it unchanged get the new text; edited prompts stay.
    static let legacyChatPrompt = """
        <TASK>
        Rewrite <TRANSCRIPT> as an informal, concise, and conversational chat message.
        </TASK>

        <RULES>
        - Keep emotive markers and emojis if present; don't invent new ones.
        - Format lists only when distinct items are clear: number ordered steps or explicitly numbered items; otherwise use bullets. A count alone does not make a list.
        - Format like a modern chat message - short lines, natural breaks, emoji-friendly.
        - Do not add greetings or sign-offs.
        </RULES>
        """

    static func upgradeUntouchedTemplates(enhancementService: AIEnhancementService) {
        let chat = PromptTemplates.seedPrompts.first(where: { $0.id == PromptTemplates.chatPromptId })
        var upgrades: [(id: UUID, legacy: String, text: String, useSystem: Bool)] = [
            (codingPromptID, legacyCodingPrompt, codingPrompt, false),
            (codingPromptID, previousCodingPrompt, codingPrompt, false),
        ]
        if let chat { upgrades.append((chat.id, legacyChatPrompt, chat.promptText, chat.useSystemInstructions)) }

        var prompts = enhancementService.customPrompts
        let trimmed = { (text: String) in text.trimmingCharacters(in: .whitespacesAndNewlines) }
        for upgrade in upgrades {
            guard let index = prompts.firstIndex(where: { $0.id == upgrade.id }),
                trimmed(prompts[index].promptText) == trimmed(upgrade.legacy)
            else { continue }
            let stored = prompts[index]
            prompts[index] = CustomPrompt(id: stored.id, title: stored.title, promptText: upgrade.text,
                useSystemInstructions: upgrade.useSystem)
        }
        guard prompts != enhancementService.customPrompts else { return }
        enhancementService.customPrompts = prompts
    }

    static func seedIfNeeded(enhancementService: AIEnhancementService, modeManager: ModeManager = .shared) {
        var seeded = Set(UserDefaults.standard.stringArray(forKey: seededIDsKey) ?? [])
        // Each starter is created at most once, even if the user later deletes it.
        func firstTime(_ id: UUID) -> Bool { seeded.insert(id.uuidString).inserted }
        defer { UserDefaults.standard.set(Array(seeded).sorted(), forKey: seededIDsKey) }

        var prompts = enhancementService.customPrompts
        for (id, title, text, useSystem) in [
            (codingPromptID, "KI & Coding", codingPrompt, false), (terminalPromptID, "Terminal", terminalPrompt, true),
            (mailPromptID, "E-Mail", mailPrompt, true), (germanPromptID, "Deutsch korrigieren", germanPrompt, false),
        ] where firstTime(id) && !prompts.contains(where: { $0.id == id }) {
            prompts.append(CustomPrompt(id: id, title: title, promptText: text, useSystemInstructions: useSystem))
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
        if firstTime(codingModeID), !configurations.contains(where: { $0.id == codingModeID }) {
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
        if firstTime(terminalModeID), !configurations.contains(where: { $0.id == terminalModeID }) {
            // No screen context: terminal windows often show secrets and long logs.
            configurations.append(mode(
                id: terminalModeID, name: "Terminal", symbol: "apple.terminal.fill",
                apps: [
                    ("com.apple.Terminal", "Terminal"), ("com.mitchellh.ghostty", "Ghostty"),
                    ("com.googlecode.iterm2", "iTerm"), ("dev.warp.Warp-Stable", "Warp"),
                ],
                urls: [], promptID: terminalPromptID, screenContext: false))
        }
        if firstTime(mailModeID), !configurations.contains(where: { $0.id == mailModeID }) {
            // Screen context on: the open thread gives names and spellings.
            configurations.append(mode(
                id: mailModeID, name: "E-Mail", symbol: "envelope.fill",
                apps: [
                    ("com.apple.mail", "Mail"), ("com.microsoft.Outlook", "Outlook"),
                    ("com.readdle.SparkDesktop", "Spark"), ("com.readdle.smartemail-Mac", "Spark Classic"),
                ],
                urls: ["mail.google.com", "outlook.office.com", "outlook.live.com"], promptID: mailPromptID,
                screenContext: true))
        }
        guard configurations != modeManager.configurations else { return }
        modeManager.configurations = configurations
        modeManager.saveConfigurations()
    }
}
