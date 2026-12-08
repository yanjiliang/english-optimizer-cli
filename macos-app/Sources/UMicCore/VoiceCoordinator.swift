import AppKit
import AVFoundation
import Combine
import Foundation
import ServiceManagement

@MainActor
public final class VoiceCoordinator: ObservableObject {
    @Published public private(set) var hudState: HUDState = .hidden
    @Published public private(set) var recordingElapsed: Double = 0
    @Published public private(set) var waveformLevels: [Float] = Array(repeating: 0.08, count: 16)
    @Published public private(set) var hudTargetWindowFrame: CGRect?
    @Published public private(set) var sttStatus: STTBackendStatus = .initializing
    @Published public private(set) var sharedConfig: SharedConfig
    @Published public private(set) var recentRuns: [VoiceRunRecord] = []
    @Published public private(set) var isRecording: Bool = false
    @Published public private(set) var isProcessing: Bool = false
    @Published public private(set) var hasMicPermission: Bool = false
    @Published public private(set) var hasAccessibilityPermission: Bool = false
    @Published public private(set) var launchAtLogin: Bool = false
    @Published public private(set) var lastStatusToast: String?

    // Pluggable model & audio device inventory
    @Published public private(set) var audioInputDevices: [AudioInputDevice] = []
    @Published public private(set) var sttProviders: [STTProviderAvailability] = []
    @Published public private(set) var installedGgmlModels: [String] = []
    @Published public private(set) var isTestingLLM: Bool = false
    @Published public private(set) var llmTestSummary: String?

    @Published public var selectedTrigger: HotkeyTrigger {
        didSet {
            UserDefaults.standard.set(selectedTrigger.rawValue, forKey: "umic.trigger")
            hotkeyManager.trigger = selectedTrigger
        }
    }

    @Published public var selectedMode: OptimizationMode {
        didSet {
            UserDefaults.standard.set(selectedMode.rawValue, forKey: "umic.mode")
        }
    }

    @Published public var autoPaste: Bool {
        didSet {
            UserDefaults.standard.set(autoPaste, forKey: "umic.autoPaste")
        }
    }

    @Published public var restoreClipboard: Bool {
        didSet {
            UserDefaults.standard.set(restoreClipboard, forKey: "umic.restoreClipboard")
        }
    }

    @Published public var fastNoThinking: Bool {
        didSet {
            UserDefaults.standard.set(fastNoThinking, forKey: "umic.fastNoThinking")
        }
    }

    @Published public var soundFeedback: Bool {
        didSet {
            UserDefaults.standard.set(soundFeedback, forKey: "umic.soundFeedback")
        }
    }

    public var onStatusIconChange: ((Bool, Bool) -> Void)?

    public let configStore: ConfigStore
    private let contextDetector = AppContextDetector()
    private let audioRecorder = AudioRecorder()
    private let hotkeyManager = HotkeyManager()
    private let sttService = LocalSTTService()
    private let llmService = LLMOptimizerService()
    private let pasteService = PasteService()

    private var activeAppContext: AppContext?
    private var activeEffectiveMode: OptimizationMode = .translate
    private var recordingStartedAt: Date?
    private var recordingTimer: Timer?
    private var hudDismissTask: Task<Void, Never>?
    private var permissionPollTimer: Timer?
    private var isFinishingTailPadding = false

    public init(configStore: ConfigStore = ConfigStore()) {
        self.configStore = configStore
        self.sharedConfig = configStore.loadConfig()

        let defaults = UserDefaults.standard
        if let rawTrigger = defaults.string(forKey: "umic.trigger"),
           let trigger = HotkeyTrigger(rawValue: rawTrigger)
        {
            self.selectedTrigger = trigger
        } else {
            self.selectedTrigger = .rightOptionHold
        }

        if let rawMode = defaults.string(forKey: "umic.mode"),
           let mode = OptimizationMode(rawValue: rawMode)
        {
            self.selectedMode = mode
        } else {
            self.selectedMode = .auto
        }

        self.autoPaste = defaults.object(forKey: "umic.autoPaste") as? Bool ?? true
        self.restoreClipboard = defaults.object(forKey: "umic.restoreClipboard") as? Bool ?? true
        self.fastNoThinking = defaults.object(forKey: "umic.fastNoThinking") as? Bool ?? true
        self.soundFeedback = defaults.object(forKey: "umic.soundFeedback") as? Bool ?? true

        configureCallbacks()
        refreshPermissions()
        refreshAudioDevices()
        refreshModelInventory()
    }

    public func start() {
        hotkeyManager.trigger = selectedTrigger
        hotkeyManager.start()
        startPermissionPolling()
        refreshAudioDevices()
        refreshModelInventory()
        warmUpSTT()
    }

    public func shutdown() {
        recordingTimer?.invalidate()
        permissionPollTimer?.invalidate()
        hudDismissTask?.cancel()
        hotkeyManager.stop()
        audioRecorder.cancelRecording()
        sttService.shutdown()
    }

    public func reloadConfig() {
        sharedConfig = configStore.loadConfig()
        refreshAudioDevices()
        refreshModelInventory()
        warmUpSTT()
        showToast("Reloaded ~/.english-optimizer/config.json")
    }

    public func refreshAudioDevices() {
        audioInputDevices = AudioRecorder.listInputDevices()
    }

    public func refreshModelInventory() {
        installedGgmlModels = ConfigStore.discoverLocalGgmlModels()
        sttProviders = sttService.listAvailability(config: sharedConfig)
    }

    public func warmUpSTT() {
        sttStatus = .initializing
        let cfg = sharedConfig
        Task {
            let status = await sttService.warmUp(config: cfg)
            self.sttStatus = status
            self.refreshModelInventory()
        }
    }

    public func saveVoiceSettings(_ voice: SharedConfig.Voice, rewarm: Bool = true) {
        do {
            try configStore.saveVoiceSettings(voice)
            sharedConfig = configStore.loadConfig()
            refreshModelInventory()
            if rewarm {
                warmUpSTT()
            }
            showToast("Saved STT settings")
        } catch {
            showToast("Failed to save STT settings: \(error.localizedDescription)")
        }
    }

    public func saveAISettings(_ ai: SharedConfig.AI) {
        do {
            try configStore.saveAISettings(ai)
            sharedConfig = configStore.loadConfig()
            llmTestSummary = nil
            showToast("Saved LLM settings")
        } catch {
            showToast("Failed to save LLM settings: \(error.localizedDescription)")
        }
    }

    public func testLLMConnection(using overrideAI: SharedConfig.AI? = nil) {
        guard !isTestingLLM else { return }
        isTestingLLM = true
        llmTestSummary = "Testing..."
        var cfg = sharedConfig
        if let overrideAI {
            cfg.ai = overrideAI
        }
        let fast = fastNoThinking
        Task {
            defer { self.isTestingLLM = false }
            do {
                let res = try await self.llmService.testConnection(
                    config: cfg,
                    configStore: self.configStore,
                    fastNoThinking: fast
                )
                let cacheSuffix: String
                if let cached = res.usage?.cachedTokens, cached > 0 {
                    cacheSuffix = " · KV hit \(cached)t"
                } else {
                    cacheSuffix = ""
                }
                let summary = "OK (\(res.durationMs)ms\(cacheSuffix))"
                self.llmTestSummary = summary
                self.showToast("LLM \(summary)")
            } catch {
                self.llmTestSummary = "Failed: \(error.localizedDescription)"
                self.showToast("LLM test failed")
            }
        }
    }

    public func refreshPermissions() {
        hasMicPermission = AudioRecorder.authorizationStatus() == .authorized
        let wasTrusted = hasAccessibilityPermission
        let nowTrusted = PasteService.isAccessibilityTrusted(prompt: false)
        hasAccessibilityPermission = nowTrusted
        launchAtLogin = (SMAppService.mainApp.status == .enabled)
        if !wasTrusted && nowTrusted {
            hotkeyManager.start()
            showToast("Accessibility granted — hotkey active!")
        }
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
                launchAtLogin = (SMAppService.mainApp.status == .enabled)
                if SMAppService.mainApp.status == .requiresApproval {
                    showToast("Approve UMic in System Settings → Login Items")
                    SMAppService.openSystemSettingsLoginItems()
                } else {
                    showToast("Launch at Login enabled")
                }
            } else {
                try SMAppService.mainApp.unregister()
                launchAtLogin = false
                showToast("Launch at Login disabled")
            }
        } catch {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
            showToast("Login Item error: \(error.localizedDescription)")
        }
    }

    public func relaunchApp() {
        let bundleURL = Bundle.main.bundleURL
        shutdown()
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: bundleURL, configuration: config) { _, _ in
            DispatchQueue.main.async {
                NSApplication.shared.terminate(nil)
            }
        }
    }

    public func requestMicrophonePermission() {
        Task {
            let granted = await AudioRecorder.requestPermission()
            self.hasMicPermission = granted
            if !granted {
                PasteService.openMicrophoneSettings()
            }
        }
    }

    public func requestAccessibilityPermission() {
        _ = PasteService.isAccessibilityTrusted(prompt: true)
        PasteService.openAccessibilitySettings()
        refreshPermissions()
    }

    public func toggleManualRecording() {
        if isRecording {
            stopAndProcessRecording()
        } else if !isProcessing {
            startRecordingSession()
        }
    }

    public func copyText(_ text: String, label: String = "Copied") {
        pasteService.copyToClipboard(text)
        showToast(label)
    }

    public func dismissHUD() {
        hudDismissTask?.cancel()
        if !isRecording && !isProcessing {
            hudState = .hidden
        }
    }

    public func addReplacementRule(from: String, to: String) {
        do {
            try configStore.addReplacementRule(from: from, to: to)
            sharedConfig = configStore.loadConfig()
            showToast("Saved fix: \(from) → \(to)")
        } catch {
            showToast("Failed to save fix: \(error.localizedDescription)")
        }
    }

    public func addVocabularyTerms(_ rawCommaSeparated: String) {
        let terms = rawCommaSeparated
            .components(separatedBy: CharacterSet(charactersIn: ",，\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !terms.isEmpty else { return }
        do {
            try configStore.addVocabularyTerms(terms)
            sharedConfig = configStore.loadConfig()
            showToast("Added vocab: \(terms.joined(separator: ", "))")
        } catch {
            showToast("Failed to save vocab: \(error.localizedDescription)")
        }
    }

    public var llmSummary: String {
        if sharedConfig.ai.provider == "ollama" {
            return "ollama / \(sharedConfig.ai.ollama?.model ?? "default")"
        }
        return "\(sharedConfig.ai.api?.provider ?? "api") / \(sharedConfig.ai.api?.model ?? "default")"
    }

    // MARK: - Private Pipeline

    private func configureCallbacks() {
        hotkeyManager.isCurrentlyRecording = { [weak self] in
            self?.isRecording ?? false
        }
        hotkeyManager.onStartRequested = { [weak self] in
            self?.startRecordingSession()
        }
        hotkeyManager.onStopRequested = { [weak self] in
            self?.stopAndProcessRecording()
        }
        hotkeyManager.onCancelRequested = { [weak self] in
            self?.cancelRecordingSession()
        }

        audioRecorder.onLevelUpdate = { [weak self] level in
            Task { @MainActor [weak self] in
                guard let self, self.isRecording || self.isFinishingTailPadding else { return }
                var next = self.waveformLevels
                next.removeFirst()
                next.append(max(0.08, level))
                self.waveformLevels = next
            }
        }
    }

    private func startPermissionPolling() {
        permissionPollTimer?.invalidate()
        let timer = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshPermissions()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        permissionPollTimer = timer
    }

    private func startRecordingSession() {
        guard !isRecording, !isProcessing, !isFinishingTailPadding else { return }

        hudDismissTask?.cancel()

        // Capture frontmost app BEFORE anything else
        let ctx = contextDetector.captureFrontmostContext()
        activeAppContext = ctx
        hudTargetWindowFrame = ctx.windowFrameCocoa
        activeEffectiveMode = (selectedMode == .auto) ? ctx.detectedMode : selectedMode

        // Play start cue BEFORE opening audio capture so the chime never bleeds into the recording
        playSound("Tink")

        let preferredDevice = sharedConfig.voice.device

        Task {
            let granted = await AudioRecorder.requestPermission()
            self.hasMicPermission = granted
            guard granted else {
                self.showError(AudioRecorderError.permissionDenied.localizedDescription)
                return
            }

            do {
                self.waveformLevels = Array(repeating: 0.08, count: 16)
                self.recordingElapsed = 0
                try self.audioRecorder.startRecording(preferredDevice: preferredDevice)
                self.isRecording = true
                self.recordingStartedAt = Date()
                self.onStatusIconChange?(true, false)

                self.hudState = .recording(
                    mode: self.activeEffectiveMode,
                    appName: ctx.appName.isEmpty ? nil : ctx.appName
                )

                self.recordingTimer?.invalidate()
                let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.isRecording else { return }
                        let elapsed = Date().timeIntervalSince(self.recordingStartedAt ?? Date())
                        if elapsed >= Double(self.sharedConfig.voice.maxDurationSeconds) {
                            self.stopAndProcessRecording()
                            return
                        }
                        self.recordingElapsed = elapsed
                    }
                }
                RunLoop.main.add(timer, forMode: .common)
                self.recordingTimer = timer
            } catch {
                self.isRecording = false
                self.onStatusIconChange?(false, false)
                self.showError(error.localizedDescription)
            }
        }
    }

    private func cancelRecordingSession() {
        guard isRecording || isFinishingTailPadding else { return }
        recordingTimer?.invalidate()
        recordingTimer = nil
        isFinishingTailPadding = false
        audioRecorder.cancelRecording()
        isRecording = false
        onStatusIconChange?(false, false)
        hudState = .hidden
    }

    private func stopAndProcessRecording() {
        guard isRecording, !isFinishingTailPadding else { return }
        recordingTimer?.invalidate()
        recordingTimer = nil
        isRecording = false
        isFinishingTailPadding = true

        let cfg = configStore.loadConfig()
        sharedConfig = cfg
        let tailMs = max(0, min(500, cfg.voice.tailPaddingMs))
        let mode = activeEffectiveMode
        let appCtx = activeAppContext
        let targetAppName = appCtx?.appName
        let fastMode = fastNoThinking
        let shouldAutoPaste = autoPaste
        let shouldRestore = restoreClipboard
        let runId = UUID().uuidString

        isProcessing = true
        onStatusIconChange?(false, true)

        Task {
            // Keep audio tap alive briefly after key-up so trailing syllables aren't clipped
            if tailMs > 0 {
                try? await Task.sleep(nanoseconds: UInt64(tailMs) * 1_000_000)
            }
            guard self.isFinishingTailPadding else {
                // Cancelled during tail padding
                self.isProcessing = false
                self.onStatusIconChange?(false, false)
                return
            }
            self.isFinishingTailPadding = false

            let recorded: RecordedAudio
            do {
                recorded = try self.audioRecorder.stopRecording(
                    trimSilence: cfg.voice.trimSilence,
                    normalizeAudio: cfg.voice.normalizeAudio
                )
            } catch {
                self.isProcessing = false
                self.onStatusIconChange?(false, false)
                self.showError(error.localizedDescription)
                return
            }

            // Play stop cue AFTER recording is closed so it never enters the audio track
            self.playSound("Pop")

            defer {
                try? FileManager.default.removeItem(at: recorded.url.deletingLastPathComponent())
                self.isProcessing = false
                self.onStatusIconChange?(false, false)
            }

            // Short-circuit pure silence / dead air before hitting STT
            if recorded.metrics.isLikelySilence {
                self.logVoiceSilence(runId: runId, recorded: recorded, config: cfg)
                self.showError("No speech detected (audio too quiet). Check your mic input.")
                return
            }

            self.hudState = .transcribing(mode: mode, engineLabel: self.sttStatus.summary)

            let initialPrompt = self.configStore.buildInitialPrompt(for: cfg.voice)
            let vocabList = (cfg.voice.vocabulary ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let vocabCount = vocabList.count

            let sttResult: STTResult
            do {
                sttResult = try await self.sttService.transcribe(
                    audioURL: recorded.url,
                    config: cfg,
                    initialPrompt: initialPrompt
                )
                let isPersistent = sttResult.engine != "http-stt"
                self.sttStatus = .ready(engine: sttResult.engine, model: sttResult.model, persistent: isPersistent)
            } catch {
                self.logVoiceError(
                    runId: runId,
                    recorded: recorded,
                    config: cfg,
                    error: error.localizedDescription
                )
                self.showError(error.localizedDescription)
                return
            }

            let trimmedTranscript = sttResult.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedTranscript.isEmpty else {
                self.logVoiceCapture(
                    runId: runId,
                    status: "empty",
                    recorded: recorded,
                    stt: sttResult,
                    config: cfg,
                    initialPromptUsed: initialPrompt != nil,
                    vocabCount: vocabCount
                )
                self.showError("No speech detected. Try speaking closer to the mic.")
                return
            }

            self.logVoiceCapture(
                runId: runId,
                status: "ok",
                recorded: recorded,
                stt: sttResult,
                config: cfg,
                initialPromptUsed: initialPrompt != nil,
                vocabCount: vocabCount
            )

            self.hudState = .optimizing(mode: mode, transcript: trimmedTranscript)

            // Inject lightweight app/window/glossary context in the User Message (preserving static System Prompt KV Cache)
            let optContext = OptimizationContext(
                appName: appCtx?.appName,
                windowTitle: appCtx?.windowTitle,
                glossaryTerms: vocabList
            )

            let llmResult: LLMResult
            do {
                llmResult = try await self.llmService.optimize(
                    text: trimmedTranscript,
                    mode: mode,
                    config: cfg,
                    configStore: self.configStore,
                    fastNoThinking: fastMode,
                    fromVoice: true,
                    context: optContext
                )
            } catch {
                self.configStore.appendRuntimeLog([
                    "runId": runId,
                    "level": "error",
                    "event": "optimize",
                    "status": "error",
                    "inputSource": "voice",
                    "mode": mode.rawValue,
                    "provider": cfg.ai.provider == "ollama" ? "ollama" : (cfg.ai.api?.provider ?? "api"),
                    "model": cfg.ai.provider == "ollama" ? (cfg.ai.ollama?.model ?? "") : (cfg.ai.api?.model ?? ""),
                    "input": trimmedTranscript,
                    "inputChars": trimmedTranscript.count,
                    "asrContextHintUsed": cfg.voice.asrContextHint,
                    "error": error.localizedDescription,
                    "meta": ["client": "macos-app", "fastNoThinking": fastMode]
                ], config: cfg.logging)
                self.showError(error.localizedDescription)
                return
            }

            let pasted = self.pasteService.deliverText(
                llmResult.text,
                autoPaste: shouldAutoPaste,
                restoreClipboard: shouldRestore
            )
            self.playSound("Glass")

            let historyId = self.configStore.appendHistoryEntry(
                original: trimmedTranscript,
                optimized: llmResult.text,
                mode: mode.rawValue,
                provider: llmResult.provider,
                model: llmResult.model,
                config: cfg.features
            )

            var metaDict: [String: Any] = [
                "client": "macos-app",
                "pasted": pasted,
                "fastNoThinking": fastMode,
                "targetApp": targetAppName ?? ""
            ]
            if let promptTokens = llmResult.usage?.promptTokens {
                metaDict["promptTokens"] = promptTokens
            }
            if let cachedTokens = llmResult.usage?.cachedTokens {
                metaDict["cachedTokens"] = cachedTokens
            }
            if let completionTokens = llmResult.usage?.completionTokens {
                metaDict["completionTokens"] = completionTokens
            }

            var optLog: [String: Any] = [
                "runId": runId,
                "level": "info",
                "event": "optimize",
                "status": "ok",
                "inputSource": "voice",
                "mode": mode.rawValue,
                "provider": llmResult.provider,
                "model": llmResult.model,
                "durationMs": llmResult.durationMs,
                "input": trimmedTranscript,
                "output": llmResult.text,
                "inputChars": trimmedTranscript.count,
                "outputChars": llmResult.text.count,
                "streamed": false,
                "copied": true,
                "asrContextHintUsed": cfg.voice.asrContextHint,
                "meta": metaDict
            ]
            if let historyId {
                optLog["historyId"] = historyId
            }
            self.configStore.appendRuntimeLog(optLog, config: cfg.logging)

            let record = VoiceRunRecord(
                id: runId,
                timestamp: Date(),
                rawTranscript: sttResult.rawText,
                transcript: trimmedTranscript,
                optimized: llmResult.text,
                mode: mode,
                targetAppName: targetAppName,
                sttEngine: sttResult.engine,
                sttModel: sttResult.model,
                llmProvider: llmResult.provider,
                llmModel: llmResult.model,
                recordingMs: recorded.durationMs,
                transcribeMs: sttResult.durationMs,
                optimizeMs: llmResult.durationMs,
                pasted: pasted,
                replacementsApplied: sttResult.replacementsApplied,
                audioMetrics: recorded.metrics,
                llmCachedTokens: llmResult.usage?.cachedTokens,
                llmPromptTokens: llmResult.usage?.promptTokens
            )

            self.recentRuns.insert(record, at: 0)
            if self.recentRuns.count > 12 {
                self.recentRuns = Array(self.recentRuns.prefix(12))
            }

            self.hudState = .result(record)
            self.scheduleHUDDismiss(after: 4.8)
        }
    }

    private func audioMetricsDict(_ metrics: AudioMetrics) -> [String: Any] {
        var d: [String: Any] = [
            "rawDurationMs": metrics.rawDurationMs,
            "trimmedDurationMs": metrics.trimmedDurationMs,
            "peakDb": metrics.peakDb,
            "rmsDb": metrics.rmsDb,
            "speechRatio": metrics.speechRatio,
            "gainAppliedDb": metrics.gainAppliedDb,
            "isLikelySilence": metrics.isLikelySilence
        ]
        if let dev = metrics.deviceName {
            d["deviceName"] = dev
        }
        return d
    }

    private func logVoiceSilence(runId: String, recorded: RecordedAudio, config: SharedConfig) {
        configStore.appendRuntimeLog([
            "runId": runId,
            "level": "warn",
            "event": "voice_capture",
            "status": "silence",
            "inputSource": "voice",
            "durationMs": recorded.durationMs,
            "voice": [
                "recorder": "avfoundation-native",
                "engine": config.voice.engine,
                "model": config.voice.model,
                "language": config.voice.language,
                "recordingMs": recorded.durationMs,
                "transcribeMs": 0,
                "audioBytes": recorded.audioBytes,
                "audioMetrics": audioMetricsDict(recorded.metrics)
            ],
            "meta": ["client": "macos-app", "stage": "preprocess"]
        ], config: config.logging)
    }

    private func logVoiceCapture(
        runId: String,
        status: String,
        recorded: RecordedAudio,
        stt: STTResult,
        config: SharedConfig,
        initialPromptUsed: Bool,
        vocabCount: Int
    ) {
        var voiceDict: [String: Any] = [
            "recorder": "avfoundation-native",
            "engine": stt.engine,
            "model": stt.model,
            "language": config.voice.language,
            "beamSize": config.voice.beamSize,
            "recordingMs": recorded.durationMs,
            "transcribeMs": stt.durationMs,
            "audioBytes": recorded.audioBytes,
            "audioMetrics": audioMetricsDict(recorded.metrics),
            "initialPromptUsed": initialPromptUsed,
            "vocabularyCount": vocabCount,
            "rawTranscript": stt.rawText,
            "transcript": stt.text
        ]
        if let lang = stt.detectedLanguage {
            voiceDict["detectedLanguage"] = lang
        }
        if !stt.replacementsApplied.isEmpty {
            voiceDict["replacementsApplied"] = stt.replacementsApplied.map { ["from": $0.from, "to": $0.to] }
        }

        configStore.appendRuntimeLog([
            "runId": runId,
            "level": status == "ok" ? "info" : "warn",
            "event": "voice_capture",
            "status": status,
            "inputSource": "voice",
            "durationMs": recorded.durationMs + stt.durationMs,
            "voice": voiceDict,
            "meta": ["client": "macos-app"]
        ], config: config.logging)
    }

    private func logVoiceError(
        runId: String,
        recorded: RecordedAudio,
        config: SharedConfig,
        error: String
    ) {
        configStore.appendRuntimeLog([
            "runId": runId,
            "level": "error",
            "event": "voice_capture",
            "status": "error",
            "inputSource": "voice",
            "durationMs": recorded.durationMs,
            "voice": [
                "recorder": "avfoundation-native",
                "engine": config.voice.engine,
                "model": config.voice.model,
                "language": config.voice.language,
                "recordingMs": recorded.durationMs,
                "transcribeMs": 0,
                "audioBytes": recorded.audioBytes,
                "audioMetrics": audioMetricsDict(recorded.metrics),
                "initialPromptUsed": true,
                "vocabularyCount": (config.voice.vocabulary ?? []).count
            ],
            "error": error,
            "meta": ["client": "macos-app", "stage": "transcribe"]
        ], config: config.logging)
    }

    private func showError(_ message: String) {
        hudState = .error(message: message)
        scheduleHUDDismiss(after: 4.5)
    }

    private func scheduleHUDDismiss(after seconds: Double) {
        hudDismissTask?.cancel()
        hudDismissTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            if !self.isRecording && !self.isProcessing {
                self.hudState = .hidden
            }
        }
    }

    private func showToast(_ text: String) {
        lastStatusToast = text
        Task {
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            if self.lastStatusToast == text {
                self.lastStatusToast = nil
            }
        }
    }

    private func playSound(_ name: String) {
        guard soundFeedback else { return }
        NSSound(named: NSSound.Name(name))?.play()
    }
}
