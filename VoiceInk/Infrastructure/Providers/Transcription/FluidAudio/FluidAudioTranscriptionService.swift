import FluidAudio
import Foundation
import os.log

class FluidAudioTranscriptionService: TranscriptionService {
    @MainActor private(set) lazy var unifiedStreamingModels = UnifiedModelCache {
        StreamingUnifiedAsrManager(
            config: FluidAudioModelManager.parakeetUnifiedStreamingConfig,
            encoderPrecision: FluidAudioModelManager.parakeetUnifiedPrecision
        )
    }
    @MainActor private lazy var unifiedBatchModels = UnifiedModelCache {
        UnifiedAsrManager(encoderPrecision: FluidAudioModelManager.parakeetUnifiedPrecision)
    }
    private var asrManager: AsrManager?
    private var nemotronAsrManager: StreamingNemotronMultilingualAsrManager?
    private var vadManager: VadManager?
    private var activeVersion: AsrModelVersion?
    private var activeNemotronModelName: String?
    private var cachedModels: AsrModels?
    private var loadingTask: (version: AsrModelVersion, task: Task<AsrModels, Error>)?
    private let audioConverter = AudioConverter()
    private let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "FluidAudioTranscriptionService")

    @MainActor
    func prewarmUnifiedModel(isRealtime: Bool) async throws {
        if isRealtime {
            _ = try await unifiedStreamingModels.getOrLoad()
        } else {
            _ = try await unifiedBatchModels.getOrLoad()
        }
    }

    private func version(for model: any TranscriptionModel) -> AsrModelVersion {
        FluidAudioModelManager.asrVersion(for: model.name)
    }

    static func languageHint(from selectedLanguage: String?, model: any TranscriptionModel) -> Language? {
        guard model.provider == .fluidAudio else {
            return nil
        }
        return FluidAudioModelManager.languageHint(from: selectedLanguage, for: model.name)
    }

    // Unified managers retain their models independently of per-recording resources.
    private func cleanupLoadedManagers() async {
        await nemotronAsrManager?.cleanup()
        await asrManager?.cleanup()

        nemotronAsrManager = nil
        asrManager = nil
        vadManager = nil
        activeVersion = nil
        activeNemotronModelName = nil
    }

    private func ensureModelsLoaded(for version: AsrModelVersion) async throws {
        if asrManager != nil, activeVersion == version {
            return
        }

        // Clean up existing manager but preserve cachedModels for reuse
        await cleanupLoadedManagers()

        let models = try await getOrLoadModels(for: version)

        let manager = AsrManager(config: .default)
        try await manager.loadModels(models)
        self.asrManager = manager
        self.activeVersion = version
    }

    private func ensureNemotronModelsLoaded(named modelName: String) async throws {
        if nemotronAsrManager != nil, activeNemotronModelName == modelName {
            return
        }

        await cleanupLoadedManagers()

        let manager = StreamingNemotronMultilingualAsrManager()
        try await manager.loadModels(from: FluidAudioModelManager.nemotronCacheDirectory(for: modelName))
        self.nemotronAsrManager = manager
        self.activeNemotronModelName = modelName
    }

    // Returns cached models or loads from disk; deduplicates concurrent loads
    func getOrLoadModels(for version: AsrModelVersion) async throws -> AsrModels {
        if let cached = cachedModels, cached.version == version {
            return cached
        }

        // Deduplicate concurrent loads for the same version
        if let (existingVersion, existingTask) = loadingTask, existingVersion == version {
            return try await existingTask.value
        }

        let task = Task {
            let cacheDirectory = AsrModels.defaultCacheDirectory(for: version)
            guard AsrModels.modelsExist(at: cacheDirectory, version: version) else {
                throw AsrModelsError.loadingFailed(
                    "Parakeet model files are incomplete. Download the model from AI Models."
                )
            }
            return try await AsrModels.load(
                from: cacheDirectory,
                configuration: nil,
                version: version,
                encoderPrecision: .int8
            )
        }
        loadingTask = (version, task)

        do {
            let models = try await task.value
            self.cachedModels = models
            // Only clear if we're still the current loading task
            if loadingTask?.version == version {
                self.loadingTask = nil
            }
            return models
        } catch {
            // Only clear if we're still the current loading task
            if loadingTask?.version == version {
                self.loadingTask = nil
            }
            throw error
        }
    }

    func loadModel(for model: FluidAudioModel) async throws {
        if FluidAudioModelManager.isNemotronModel(named: model.name) {
            // Realtime Nemotron uses a dedicated streaming manager; batch loads lazily in transcribe().
            return
        }

        if FluidAudioModelManager.isParakeetUnifiedModel(named: model.name) {
            try await prewarmUnifiedModel(isRealtime: false)
            return
        }

        try await ensureModelsLoaded(for: version(for: model))
        startLoadingCtcModels()
    }

    func transcribe(audioURL: URL, model: any TranscriptionModel, context: TranscriptionRequestContext) async throws
        -> String
    {
        if FluidAudioModelManager.isParakeetUnifiedModel(named: model.name) {
            return try await unifiedBatchModels.withModel { manager in
                let samples = try await preparedSpeechAudio(from: audioURL)
                try Task.checkCancellation()
                return samples.isEmpty ? "" : try await manager.transcribe(samples)
            }
        }

        if FluidAudioModelManager.isNemotronModel(named: model.name) {
            try await ensureNemotronModelsLoaded(named: model.name)
            guard let nemotronAsrManager else {
                throw ASRError.notInitialized
            }

            let compatibleLanguage = TranscriptionLanguageSupport.validLanguageOrFallback(
                context.language,
                for: model
            )
            let languageHint = FluidAudioModelManager.nemotronLanguageHint(from: compatibleLanguage)
            await nemotronAsrManager.setLanguage(languageHint)
            await nemotronAsrManager.reset()

            var speechAudio = try await preparedSpeechAudio(from: audioURL)
            guard !speechAudio.isEmpty else { return "" }
            let trailingSilenceSamples = 16_000
            let maxSingleChunkSamples = 240_000
            if speechAudio.count + trailingSilenceSamples <= maxSingleChunkSamples {
                speechAudio += [Float](repeating: 0, count: trailingSilenceSamples)
            }

            _ = try await nemotronAsrManager.process(samples: speechAudio)
            let text = try await nemotronAsrManager.finish()
            return text
        }

        let targetVersion = version(for: model)
        try await ensureModelsLoaded(for: targetVersion)

        guard let asrManager = asrManager else {
            throw ASRError.notInitialized
        }

        let languageHint = Self.languageHint(
            from: context.language,
            model: model
        )
        var decoderState = TdtDecoderState.make(decoderLayers: await asrManager.decoderLayerCount)
        let result: ASRResult
        var transcribedSamples: [Float]?
        if UserDefaults.standard.bool(forKey: "IsVADEnabled") {
            let speechAudio = try await preparedSpeechAudio(from: audioURL)
            guard !speechAudio.isEmpty else { return "" }
            transcribedSamples = speechAudio
            result = try await asrManager.transcribe(
                speechAudio,
                decoderState: &decoderState,
                language: languageHint
            )
        } else {
            result = try await asrManager.transcribe(
                audioURL,
                decoderState: &decoderState,
                language: languageHint
            )
        }

        return await boostedText(result, audioURL: audioURL, samples: transcribedSamples,
            terms: context.vocabulary?.terms)
    }

    // MARK: - reo: Parakeet vocabulary boosting

    static let vocabularyBoostKey = "ParakeetVocabularyBoost"
    static var isVocabularyBoostEnabled: Bool {
        UserDefaults.standard.object(forKey: vocabularyBoostKey) as? Bool ?? true
    }

    private var ctcModels: CtcModels?
    private var ctcLoadingTask: Task<Void, Never>?
    private var boostSession: (terms: [String], session: VocabularyBoostingSession)?

    /// A small English CTC model listens to the same audio and confirms dictionary terms the transcript
    /// misheard ("Cloud" → Claude, "Paypales" → Paperless). Measured on German test sentences with Parakeet
    /// Ultra: fixes English-sounding terms, not German ones like Mittwald. Never blocks or fails a dictation.
    private func boostedText(_ result: ASRResult, audioURL: URL, samples: [Float]?, terms: [String]?) async
        -> String
    {
        guard Self.isVocabularyBoostEnabled, let terms, !terms.isEmpty,
            let timings = result.tokenTimings, !timings.isEmpty
        else { return result.text }
        // First use downloads the CTC model (about 100 MB) in the background; boosting starts once it is there.
        guard let ctcModels else {
            startLoadingCtcModels()
            return result.text
        }
        if boostSession?.terms != terms {
            let vocabulary = CustomVocabularyContext(terms: terms.map { CustomVocabularyTerm(text: $0) })
            // FluidAudio's dictation setting (#967): the defaults favour recall and turned "oder" into "Horder",
            // "hier die" into "Hedge" and "Mittwoch" into "Mittwald" in real dictations.
            guard let session = try? await VocabularyBoostingSession(
                vocabulary: vocabulary, ctcModels: ctcModels, thresholds: .init(cbw: 0, minSimilarity: 0.7))
            else { return result.text }
            boostSession = (terms, session)
        }
        guard let session = boostSession?.session,
            let audio = samples ?? (try? loadAudioSamples(from: audioURL)),
            let output = await session.rescore(text: result.text, tokenTimings: timings, audioSamples: audio)
        else { return result.text }
        return output.text
    }

    func startLoadingCtcModels() {
        guard Self.isVocabularyBoostEnabled, ctcModels == nil, ctcLoadingTask == nil else { return }
        ctcLoadingTask = Task { [weak self] in
            let models = try? await CtcModels.downloadAndLoad()
            self?.ctcModels = models
            self?.ctcLoadingTask = nil
        }
    }

    private func loadAudioSamples(from audioURL: URL) throws -> [Float] {
        try audioConverter.resampleAudioFile(audioURL)
    }

    private func preparedSpeechAudio(from audioURL: URL) async throws -> [Float] {
        let samples = try loadAudioSamples(from: audioURL)
        return try await preparedSpeechAudio(in: samples)
    }

    func preparedSpeechAudio(in samples: [Float]) async throws -> [Float] {
        guard let segments = try await detectedSpeechAudio(in: samples) else {
            return samples
        }

        var speechAudio = segments.flatMap { $0 }
        guard !speechAudio.isEmpty else { return [] }
        let minimumSamples = ASRConstants.minimumRequiredSamples(forSampleRate: ASRConstants.sampleRate)
        if speechAudio.count < minimumSamples {
            speechAudio += [Float](repeating: 0, count: minimumSamples - speechAudio.count)
        }
        return speechAudio
    }

    // Streaming callers retain each segment's original position for word timestamps.
    func detectedSpeechSegments(in samples: [Float]) async throws -> [VadSegment]? {
        guard UserDefaults.standard.bool(forKey: "IsVADEnabled") else {
            return nil
        }

        do {
            try Task.checkCancellation()
            let manager = try await getOrLoadVadManager()
            let segments = try await manager.segmentSpeech(samples)
            try Task.checkCancellation()
            return segments
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            logger.notice("VAD failed; using full audio: \(error, privacy: .public)")
            return nil
        }
    }

    private func getOrLoadVadManager() async throws -> VadManager {
        if let vadManager { return vadManager }
        let manager = try await VadManager(config: VadConfig(defaultThreshold: 0.7))
        vadManager = manager
        return manager
    }

    // Nil means VAD is disabled or unavailable; callers preserve the original audio.
    private func detectedSpeechAudio(in samples: [Float]) async throws -> [[Float]]? {
        guard UserDefaults.standard.bool(forKey: "IsVADEnabled") else {
            return nil
        }

        do {
            try Task.checkCancellation()
            let manager = try await getOrLoadVadManager()
            let segments = try await manager.segmentSpeechAudio(samples)
            try Task.checkCancellation()
            return segments
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            logger.notice("VAD failed; using full audio: \(error, privacy: .public)")
            return nil
        }
    }

    // Releases ASR/VAD resources but preserves cached models for reuse
    func cleanup() async {
        await cleanupLoadedManagers()
    }

    /// reo: also drops the cached Parakeet models, which otherwise stay in memory for as long as reo runs.
    func releaseCachedModels() async {
        await cleanupLoadedManagers()
        cachedModels = nil
        ctcModels = nil
        boostSession = nil
    }

}
