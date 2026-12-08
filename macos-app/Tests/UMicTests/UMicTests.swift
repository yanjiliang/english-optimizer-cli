import XCTest
@testable import UMicCore

final class UMicTests: XCTestCase {
    func testAppContextDetectorInfersModesByAppAndWindowTitle() {
        XCTAssertEqual(
            AppContextDetector.inferMode(
                bundleId: "com.tinyspeck.slackmacgap",
                appName: "Slack",
                windowTitle: "#eng-general"
            ),
            .slack
        )

        XCTAssertEqual(
            AppContextDetector.inferMode(
                bundleId: "com.google.Chrome",
                appName: "Google Chrome",
                windowTitle: "Fix null check in auth · Pull Request #142 · org/repo"
            ),
            .pr
        )

        XCTAssertEqual(
            AppContextDetector.inferMode(
                bundleId: "com.google.Chrome",
                appName: "Google Chrome",
                windowTitle: "Inbox (3) - Gmail"
            ),
            .email
        )

        XCTAssertEqual(
            AppContextDetector.inferMode(
                bundleId: "com.apple.mail",
                appName: "Mail",
                windowTitle: "Re: Release schedule"
            ),
            .email
        )

        XCTAssertEqual(
            AppContextDetector.inferMode(
                bundleId: "com.todesktop.230313mzl4w4u92",
                appName: "Cursor",
                windowTitle: "index.ts"
            ),
            .translate
        )
    }

    func testCleanTranscriptAndReplacements() {
        XCTAssertEqual(LocalSTTService.cleanTranscript("  [BLANK_AUDIO]\n"), "")
        XCTAssertEqual(
            LocalSTTService.cleanTranscript("这个需求今天能做完，\n明天提测。\n"),
            "这个需求今天能做完，明天提测。"
        )
        XCTAssertEqual(
            LocalSTTService.cleanTranscript("Hello everyone,\nlet us ship this PR.\n"),
            "Hello everyone, let us ship this PR."
        )

        let res = LocalSTTService.applyTranscriptReplacements(
            "推送到原厂，提交 pr 到大地分支，不影响 production",
            replacements: [
                "原厂": "远端",
                "pr": "PR",
                "大地分支": "dev 分支",
                "大地": "dev"
            ]
        )
        XCTAssertEqual(res.text, "推送到远端，提交 PR 到dev 分支，不影响 production")
        XCTAssertEqual(res.applied.count, 3)
        XCTAssertEqual(res.applied.first, ReplacementHit(from: "大地分支", to: "dev 分支"))
    }

    func testCleanupModelResponse() {
        XCTAssertEqual(
            LLMOptimizerService.cleanupModelResponse("<think>analyzing...</think>\n\"I'll open a PR into dev.\""),
            "I'll open a PR into dev."
        )
        XCTAssertEqual(
            LLMOptimizerService.cleanupModelResponse("Here is the rewritten text: Could we add a null check here?"),
            "Could we add a null check here?"
        )
    }

    func testConfigStoreReadsWritesAndLogs() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("umic-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ConfigStore(configDir: tempDir)
        try store.addReplacementRule(from: "原厂", to: "远端")
        try store.addVocabularyTerms(["Strata", "Qwen", "strata"])

        let cfg = store.loadConfig()
        XCTAssertEqual(cfg.voice.replacements?["原厂"], "远端")
        XCTAssertEqual(cfg.voice.vocabulary, ["Strata", "Qwen"])

        let prompt = store.buildInitialPrompt(for: cfg.voice)
        XCTAssertNotNil(prompt)
        XCTAssertTrue(prompt!.contains("Git, PR"))
        XCTAssertTrue(prompt!.contains("补充术语：Strata, Qwen。"))

        store.appendRuntimeLog(
            [
                "level": "info",
                "event": "optimize",
                "status": "ok",
                "inputSource": "voice",
                "input": "测试",
                "output": "Test"
            ],
            config: cfg.logging
        )

        let logContent = try String(contentsOfFile: cfg.logging.logPath, encoding: .utf8)
        XCTAssertTrue(logContent.contains("\"event\":\"optimize\""))
        XCTAssertTrue(logContent.contains("\"inputSource\":\"voice\""))
    }

    func testMultiMonitorAxConversionAndScreenSelection() {
        // Real 3-monitor layout: primary built-in, left vertical 4K (negative coords), top horizontal 4K
        let screens = [
            CGRect(x: 0, y: 0, width: 1512, height: 982),        // Screen 0: Built-in
            CGRect(x: -1440, y: -138, width: 1440, height: 2560), // Screen 1: Left vertical
            CGRect(x: 0, y: 982, width: 2560, height: 1440)       // Screen 2: Top horizontal
        ]
        let primaryHeight: CGFloat = 982

        // Window on Top screen (AX y is negative because it's above primary top-left origin)
        let topWinCocoa = AppContextDetector.axRectToCocoaRect(
            axOrigin: CGPoint(x: 200, y: -1200),
            axSize: CGSize(width: 1200, height: 900),
            primaryScreenHeight: primaryHeight
        )
        XCTAssertEqual(
            AppContextDetector.pickScreenIndex(
                windowFrameCocoa: topWinCocoa,
                mouseLocation: CGPoint(x: -800, y: 500), // mouse on left screen, window on top screen
                screenFrames: screens
            ),
            2
        )

        // Window on Left vertical screen
        let leftWinCocoa = AppContextDetector.axRectToCocoaRect(
            axOrigin: CGPoint(x: -1300, y: 100),
            axSize: CGSize(width: 1100, height: 800),
            primaryScreenHeight: primaryHeight
        )
        XCTAssertEqual(
            AppContextDetector.pickScreenIndex(
                windowFrameCocoa: leftWinCocoa,
                mouseLocation: CGPoint(x: 500, y: 500),
                screenFrames: screens
            ),
            1
        )

        // No focused window -> falls back to mouse cursor screen (Screen 1)
        XCTAssertEqual(
            AppContextDetector.pickScreenIndex(
                windowFrameCocoa: nil,
                mouseLocation: CGPoint(x: -1142, y: 515),
                screenFrames: screens
            ),
            1
        )
    }

    func testAudioPreprocessorDetectsSilenceTrimsAndNormalizes() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("umic-audio-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1. Pure silence should be short-circuited
        let silenceURL = tempDir.appendingPathComponent("silence.wav")
        try AudioPreprocessor.writePCM16MonoWAV(
            samples: [Int16](repeating: 0, count: 16_000),
            sampleRate: 16_000,
            to: silenceURL
        )
        let silenceMetrics = AudioPreprocessor.process(wavURL: silenceURL, deviceName: "TestMic")
        XCTAssertTrue(silenceMetrics.isLikelySilence)
        XCTAssertEqual(silenceMetrics.deviceName, "TestMic")

        // 2. 1s silence + 0.5s quiet 440Hz tone (-26 dBFS ~ amp 1600) + 1s silence -> trimmed & normalized
        let sampleRate = 16_000
        var samples = [Int16](repeating: 0, count: sampleRate) // 1.0s leading silence
        for i in 0..<(sampleRate / 2) {
            let v = Int16(1600.0 * sin(2.0 * .pi * 440.0 * Double(i) / Double(sampleRate)))
            samples.append(v)
        }
        samples.append(contentsOf: [Int16](repeating: 0, count: sampleRate)) // 1.0s trailing silence

        let speechURL = tempDir.appendingPathComponent("speech.wav")
        try AudioPreprocessor.writePCM16MonoWAV(samples: samples, sampleRate: sampleRate, to: speechURL)

        let metrics = AudioPreprocessor.process(wavURL: speechURL, trimSilence: true, normalizeAudio: true)
        XCTAssertFalse(metrics.isLikelySilence)
        XCTAssertEqual(metrics.rawDurationMs, 2500)
        // 500ms speech + ~160ms padding on each side => ~820ms (well under 2500ms, never clipped below 500ms)
        XCTAssertGreaterThanOrEqual(metrics.trimmedDurationMs, 550)
        XCTAssertLessThan(metrics.trimmedDurationMs, 1200)
        XCTAssertGreaterThan(metrics.gainAppliedDb, 6.0)
        XCTAssertLessThanOrEqual(metrics.gainAppliedDb, 18.1)
    }

    func testPluggableSTTRegistryAndFallback() async throws {
        final class MockSTTProvider: STTBackendProvider, @unchecked Sendable {
            let kind: STTProviderKind
            let available: Bool
            let shouldFail: Bool
            let output: String

            init(kind: STTProviderKind, available: Bool, shouldFail: Bool = false, output: String = "") {
                self.kind = kind
                self.available = available
                self.shouldFail = shouldFail
                self.output = output
            }

            func availability(config: SharedConfig) -> STTProviderAvailability {
                STTProviderAvailability(kind: kind, isAvailable: available, detail: "mock")
            }

            func warmUp(config: SharedConfig) throws -> STTBackendInfo {
                if shouldFail { throw LocalSTTError.workerFailed("simulated failure") }
                return STTBackendInfo(kind: kind, engineName: kind.rawValue, modelName: "mock-v1", persistent: true)
            }

            func transcribe(_ request: STTRequest) throws -> RawSTTOutput {
                RawSTTOutput(text: output, language: "zh")
            }

            func shutdown() {}
        }

        XCTAssertEqual(STTProviderKind.fromConfigValue("whisper-cli"), .whisperCpp)
        XCTAssertEqual(STTProviderKind.fromConfigValue("sensevoice"), .sensevoice)
        XCTAssertEqual(STTProviderKind.fromConfigValue("openai-compatible"), .openAICompatible)
        XCTAssertEqual(SenseVoiceSTTProvider.stripSenseVoiceTags("<|zh|><|NEUTRAL|>测试光标"), "测试光标")
        XCTAssertEqual(SenseVoiceSTTProvider.cleanLanguageTag("<|zh|>"), "zh")

        // SenseVoice fails -> Auto mode seamlessly falls back to whisper-cpp
        let service = LocalSTTService(providers: [
            MockSTTProvider(kind: .sensevoice, available: true, shouldFail: true),
            MockSTTProvider(kind: .whisperCpp, available: true, shouldFail: false, output: "测试光标展示位置")
        ])

        var cfg = SharedConfig()
        cfg.voice.engine = "auto"
        let status = await service.warmUp(config: cfg)
        XCTAssertEqual(status, .ready(engine: "whisper-cpp", model: "mock-v1", persistent: true))

        let res = try await service.transcribe(
            audioURL: URL(fileURLWithPath: "/tmp/nonexistent.wav"),
            config: cfg,
            initialPrompt: nil
        )
        XCTAssertEqual(res.engine, "whisper-cpp")
        XCTAssertEqual(res.text, "测试光标展示位置")
    }

    func testPluggableConfigPersistenceAndContextUserPrompt() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("umic-pluggable-cfg-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ConfigStore(configDir: tempDir)
        var voice = SharedConfig.Voice()
        voice.engine = "openai-compatible"
        voice.language = "zh"
        voice.beamSize = 6
        voice.tailPaddingMs = 220
        voice.device = "EarPods-UID"
        voice.apiBaseUrl = "https://api.groq.com/openai/v1"
        voice.apiModel = "whisper-large-v3-turbo"
        voice.apiKey = "gsk_test"
        try store.saveVoiceSettings(voice)

        var ai = SharedConfig.AI()
        ai.provider = "api"
        ai.api = SharedConfig.AI.API(
            provider: "strata",
            apiKey: "local",
            baseUrl: "http://127.0.0.1:8080/v1",
            model: "qwen4-35b-a3b-compact"
        )
        try store.saveAISettings(ai)

        let loaded = store.loadConfig()
        XCTAssertEqual(loaded.voice.engine, "openai-compatible")
        XCTAssertEqual(loaded.voice.language, "zh")
        XCTAssertEqual(loaded.voice.beamSize, 6)
        XCTAssertEqual(loaded.voice.tailPaddingMs, 220)
        XCTAssertEqual(loaded.voice.device, "EarPods-UID")
        XCTAssertEqual(loaded.voice.apiBaseUrl, "https://api.groq.com/openai/v1")
        XCTAssertEqual(loaded.voice.apiModel, "whisper-large-v3-turbo")
        XCTAssertEqual(loaded.ai.api?.model, "qwen4-35b-a3b-compact")

        let ctxPrompt = LLMOptimizerService.buildUserPrompt(
            text: "测试光表展示位置",
            context: OptimizationContext(
                appName: "Cursor",
                windowTitle: "FloatingHUDPanel.swift",
                glossaryTerms: ["UMic", "光标", "声波胶囊"]
            ),
            fastNoThinking: true
        )
        XCTAssertTrue(ctxPrompt.contains("[App=Cursor | Win=FloatingHUDPanel.swift | Terms=UMic, 光标, 声波胶囊]"))
        XCTAssertTrue(ctxPrompt.contains("Text:\n测试光表展示位置"))

        let fastSys = LLMOptimizerService.buildSystemPrompt(
            mode: .translate,
            config: loaded,
            configStore: store,
            fastNoThinking: true,
            fromVoice: true
        )
        let fullSys = LLMOptimizerService.buildSystemPrompt(
            mode: .translate,
            config: loaded,
            configStore: store,
            fastNoThinking: false,
            fromVoice: true
        )
        XCTAssertLessThan(fastSys.count, fullSys.count)
        XCTAssertLessThan(fastSys.count, 620)
        XCTAssertTrue(fastSys.contains("点cpp->.cpp"))
        XCTAssertTrue(fastSys.contains("native US"))
    }
}
