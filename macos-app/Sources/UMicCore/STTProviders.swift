import Foundation

public struct STTRequest: Sendable {
    public let audioURL: URL
    public let config: SharedConfig
    public let initialPrompt: String?

    public init(audioURL: URL, config: SharedConfig, initialPrompt: String?) {
        self.audioURL = audioURL
        self.config = config
        self.initialPrompt = initialPrompt
    }
}

public struct RawSTTOutput: Equatable, Sendable {
    public let text: String
    public let language: String?

    public init(text: String, language: String?) {
        self.text = text
        self.language = language
    }
}

public struct STTBackendInfo: Equatable, Sendable {
    public let kind: STTProviderKind
    public let engineName: String
    public let modelName: String
    public let persistent: Bool

    public init(kind: STTProviderKind, engineName: String, modelName: String, persistent: Bool) {
        self.kind = kind
        self.engineName = engineName
        self.modelName = modelName
        self.persistent = persistent
    }
}

/// Pluggable STT backend interface. Implement this protocol and register with `LocalSTTService`
/// to add any local or remote speech-to-text engine.
public protocol STTBackendProvider: AnyObject, Sendable {
    var kind: STTProviderKind { get }
    func availability(config: SharedConfig) -> STTProviderAvailability
    func warmUp(config: SharedConfig) throws -> STTBackendInfo
    func transcribe(_ request: STTRequest) throws -> RawSTTOutput
    func shutdown()
}

// MARK: - 1. SenseVoiceSmall (Local sherpa-onnx ONNX Worker)

public final class SenseVoiceSTTProvider: STTBackendProvider, @unchecked Sendable {
    public let kind: STTProviderKind = .sensevoice

    private let lock = NSLock()
    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutHandle: FileHandle?
    private var activeKey: String?
    private var activeModelLabel: String?

    public init() {}

    deinit {
        shutdown()
    }

    public func availability(config: SharedConfig) -> STTProviderAvailability {
        guard let py = Self.resolvePython() else {
            return STTProviderAvailability(
                kind: .sensevoice,
                isAvailable: false,
                detail: "Run scripts/setup-sensevoice.sh to install sherpa-onnx runtime"
            )
        }
        guard let modelDir = ConfigStore.discoverSenseVoiceModelDir(customDir: config.voice.senseVoiceModelDir) else {
            return STTProviderAvailability(
                kind: .sensevoice,
                isAvailable: false,
                detail: "Python ready (\(URL(fileURLWithPath: py).lastPathComponent)), missing SenseVoice model"
            )
        }
        let modelFile = Self.resolveModelFile(in: modelDir, precision: config.voice.senseVoicePrecision)
        let label = URL(fileURLWithPath: modelFile).lastPathComponent
        return STTProviderAvailability(
            kind: .sensevoice,
            isAvailable: true,
            detail: "Installed (\(label))"
        )
    }

    public func warmUp(config: SharedConfig) throws -> STTBackendInfo {
        let modelLabel = try ensureWorker(config: config)
        return STTBackendInfo(
            kind: .sensevoice,
            engineName: "sensevoice-onnx",
            modelName: modelLabel,
            persistent: true
        )
    }

    public func transcribe(_ request: STTRequest) throws -> RawSTTOutput {
        _ = try ensureWorker(config: request.config)

        lock.lock()
        let proc = process
        let stdin = stdinHandle
        let stdout = stdoutHandle
        lock.unlock()

        guard let proc, proc.isRunning, let stdin, let stdout else {
            shutdown()
            throw LocalSTTError.workerFailed("SenseVoice worker is not running.")
        }

        let payload: [String: Any] = ["audio": request.audioURL.path]
        var reqData = try JSONSerialization.data(withJSONObject: payload)
        reqData.append(0x0A)
        try stdin.write(contentsOf: reqData)

        guard let respLine = LocalSTTService.readLine(from: stdout),
              let data = respLine.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            shutdown()
            throw LocalSTTError.workerFailed("No valid response from SenseVoice worker.")
        }

        if (json["ok"] as? Bool) == true {
            let rawText = (json["text"] as? String) ?? ""
            let cleanedText = Self.stripSenseVoiceTags(rawText)
            let rawLang = (json["language"] as? String)
            let cleanedLang = rawLang.map { Self.cleanLanguageTag($0) }.flatMap { $0.isEmpty ? nil : $0 }
            return RawSTTOutput(text: cleanedText, language: cleanedLang)
        }

        throw LocalSTTError.workerFailed((json["error"] as? String) ?? "SenseVoice transcription error")
    }

    public func shutdown() {
        lock.lock()
        let proc = process
        let stdin = stdinHandle
        process = nil
        stdinHandle = nil
        stdoutHandle = nil
        activeKey = nil
        activeModelLabel = nil
        lock.unlock()

        try? stdin?.close()
        if let proc, proc.isRunning {
            proc.terminate()
        }
    }

    public static func stripSenseVoiceTags(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"<\|[^|]+\|>"#) else {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func cleanLanguageTag(_ raw: String) -> String {
        raw.replacingOccurrences(of: "<|", with: "")
            .replacingOccurrences(of: "|>", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func ensureWorker(config: SharedConfig) throws -> String {
        guard let pythonPath = Self.resolvePython() else {
            throw LocalSTTError.workerFailed("SenseVoice Python runtime not found. Run scripts/setup-sensevoice.sh.")
        }
        guard let modelDir = ConfigStore.discoverSenseVoiceModelDir(customDir: config.voice.senseVoiceModelDir) else {
            throw LocalSTTError.workerFailed("SenseVoice model directory not found. Run scripts/setup-sensevoice.sh.")
        }
        let modelFile = Self.resolveModelFile(in: modelDir, precision: config.voice.senseVoicePrecision)
        let tokensFile = "\(modelDir)/tokens.txt"
        // In SenseVoice, "auto" handles zh/en code-switching smoothly while "zh"/"en" biases toward that language
        let lang = config.voice.language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let effectiveLang = (lang == "zh" || lang == "en" || lang == "ja" || lang == "ko" || lang == "yue") ? lang : "auto"
        let desiredKey = "\(modelFile)|\(effectiveLang)"

        lock.lock()
        if let proc = process, proc.isRunning, activeKey == desiredKey, let label = activeModelLabel {
            lock.unlock()
            return label
        }
        lock.unlock()

        shutdown()

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: pythonPath)
        proc.arguments = ["-u", "-c", Self.workerScript, modelFile, tokensFile, effectiveLang]
        proc.currentDirectoryURL = FileManager.default.temporaryDirectory

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe
        try proc.run()

        guard let readyLine = LocalSTTService.readLine(from: stdoutPipe.fileHandleForReading) else {
            let errData = stderrPipe.fileHandleForReading.availableData
            let errText = String(data: errData, encoding: .utf8) ?? "SenseVoice worker exited before ready."
            proc.terminate()
            throw LocalSTTError.workerFailed(errText.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        // Drain stderr asynchronously so OS pipe buffers never stall long-lived workers
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            _ = handle.availableData
        }

        if let data = readyLine.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           (json["ready"] as? Bool) == true
        {
            let precisionTag = modelFile.hasSuffix(".int8.onnx") ? "int8" : "fp32"
            let label = "sense-voice-small (\(precisionTag))"
            lock.lock()
            self.process = proc
            self.stdinHandle = stdinPipe.fileHandleForWriting
            self.stdoutHandle = stdoutPipe.fileHandleForReading
            self.activeKey = desiredKey
            self.activeModelLabel = label
            lock.unlock()
            return label
        }

        proc.terminate()
        throw LocalSTTError.workerFailed(readyLine)
    }

    private static func resolvePython() -> String? {
        if let envPy = ProcessInfo.processInfo.environment["SENSEVOICE_PYTHON"],
           FileManager.default.isExecutableFile(atPath: envPy)
        {
            return envPy
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            "\(home)/.english-optimizer/venvs/sensevoice/bin/python",
            "\(home)/.english-optimizer/venvs/sensevoice/bin/python3"
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    private static func resolveModelFile(in dir: String, precision: String) -> String {
        let int8Path = "\(dir)/model.int8.onnx"
        let fp32Path = "\(dir)/model.onnx"
        if precision.lowercased() == "int8", FileManager.default.fileExists(atPath: int8Path) {
            return int8Path
        }
        if FileManager.default.fileExists(atPath: fp32Path) {
            return fp32Path
        }
        return int8Path
    }

    private static let workerScript = """
    import json, sys, wave
    import numpy as np
    import sherpa_onnx

    model_file = sys.argv[1]
    tokens_file = sys.argv[2]
    language = sys.argv[3] if len(sys.argv) > 3 else "auto"

    try:
        recognizer = sherpa_onnx.OfflineRecognizer.from_sense_voice(
            model=model_file,
            tokens=tokens_file,
            num_threads=4,
            use_itn=True,
            language=language,
        )
        sys.stdout.write(json.dumps({"ready": True}) + "\\n")
        sys.stdout.flush()
    except Exception as e:
        sys.stdout.write(json.dumps({"ready": False, "error": str(e)}) + "\\n")
        sys.stdout.flush()
        sys.exit(1)

    for raw_line in sys.stdin:
        line = raw_line.strip()
        if not line:
            continue
        try:
            req = json.loads(line)
            audio_path = req["audio"]
            with wave.open(audio_path, "rb") as wf:
                sr = wf.getframerate()
                n_channels = wf.getnchannels()
                raw = wf.readframes(wf.getnframes())
            pcm = np.frombuffer(raw, dtype=np.int16).astype(np.float32) / 32768.0
            if n_channels > 1:
                pcm = pcm.reshape(-1, n_channels).mean(axis=1)
            stream = recognizer.create_stream()
            stream.accept_waveform(sr, pcm)
            recognizer.decode_stream(stream)
            res = stream.result
            sys.stdout.write(json.dumps({
                "ok": True,
                "text": (res.text or "").strip(),
                "language": getattr(res, "lang", None)
            }, ensure_ascii=False) + "\\n")
            sys.stdout.flush()
        except Exception as e:
            sys.stdout.write(json.dumps({"ok": False, "error": str(e)}) + "\\n")
            sys.stdout.flush()
    """
}

// MARK: - 2. whisper.cpp Metal GPU Server Provider

public final class WhisperCppSTTProvider: STTBackendProvider, @unchecked Sendable {
    public let kind: STTProviderKind = .whisperCpp

    private let lock = NSLock()
    private let port: Int
    private var process: Process?
    private var activeKey: String?
    private var activeModelName: String?

    public init(port: Int = 8178) {
        self.port = port
    }

    deinit {
        shutdown()
    }

    public func availability(config: SharedConfig) -> STTProviderAvailability {
        guard LocalSTTService.findExecutable("whisper-server") != nil else {
            return STTProviderAvailability(
                kind: .whisperCpp,
                isAvailable: false,
                detail: "Install whisper-cpp via scripts/setup-whisper-cpp.sh"
            )
        }
        guard let modelPath = Self.resolveGgmlModelPath(voice: config.voice) else {
            return STTProviderAvailability(
                kind: .whisperCpp,
                isAvailable: false,
                detail: "whisper-server found, missing ggml-*.bin model"
            )
        }
        return STTProviderAvailability(
            kind: .whisperCpp,
            isAvailable: true,
            detail: "Metal GPU (\(URL(fileURLWithPath: modelPath).lastPathComponent))"
        )
    }

    public func warmUp(config: SharedConfig) throws -> STTBackendInfo {
        let modelName = try ensureServer(config: config)
        return STTBackendInfo(
            kind: .whisperCpp,
            engineName: "whisper-server",
            modelName: modelName,
            persistent: true
        )
    }

    public func transcribe(_ request: STTRequest) throws -> RawSTTOutput {
        _ = try ensureServer(config: request.config)

        let url = URL(string: "http://127.0.0.1:\(port)/inference")!
        let boundary = "Boundary-\(UUID().uuidString)"
        let wavData = try Data(contentsOf: request.audioURL)

        var body = Data()
        func appendField(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }

        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"input.wav\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(wavData)
        body.append("\r\n".data(using: .utf8)!)

        appendField("response_format", "verbose_json")
        appendField("temperature", "0.0")

        let lang = request.config.voice.language.trimmingCharacters(in: .whitespacesAndNewlines)
        if !lang.isEmpty {
            appendField("language", lang)
        }
        if let prompt = request.initialPrompt, !prompt.isEmpty {
            appendField("prompt", prompt)
        }
        body.append("--\(boundary)--\r\n".data(using: .utf8)!)

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        var resultData: Data?
        var resultError: Error?
        var statusCode = 0
        let sem = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: req) { data, resp, err in
            resultData = data
            resultError = err
            statusCode = (resp as? HTTPURLResponse)?.statusCode ?? 0
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 32)

        if let err = resultError {
            throw LocalSTTError.serverFailed(err.localizedDescription)
        }
        guard statusCode == 200, let data = resultData else {
            let msg = resultData.flatMap { String(data: $0, encoding: .utf8) } ?? "HTTP \(statusCode)"
            throw LocalSTTError.serverFailed(msg)
        }

        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let text = (json["text"] as? String) ?? ""
            let detected = json["language"] as? String
            return RawSTTOutput(text: text, language: detected)
        }
        return RawSTTOutput(text: String(data: data, encoding: .utf8) ?? "", language: nil)
    }

    public func shutdown() {
        lock.lock()
        let proc = process
        process = nil
        activeKey = nil
        activeModelName = nil
        lock.unlock()

        if let proc, proc.isRunning {
            proc.terminate()
        }
    }

    private func ensureServer(config: SharedConfig) throws -> String {
        guard let bin = LocalSTTService.findExecutable("whisper-server") else {
            throw LocalSTTError.serverFailed("whisper-server not found. Run scripts/setup-whisper-cpp.sh.")
        }
        guard let modelPath = Self.resolveGgmlModelPath(voice: config.voice) else {
            throw LocalSTTError.serverFailed("No ggml-*.bin model found in ~/.english-optimizer/models.")
        }

        let beamSize = max(1, min(10, config.voice.beamSize))
        let desiredKey = "\(modelPath)|bs=\(beamSize)"

        lock.lock()
        if let proc = process, proc.isRunning, activeKey == desiredKey, let name = activeModelName {
            lock.unlock()
            return name
        }
        lock.unlock()

        shutdown()

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: bin)
        var args = [
            "--host", "127.0.0.1",
            "--port", String(port),
            "-m", modelPath,
            "--no-timestamps",
            "--suppress-nst"
        ]
        if beamSize > 1 {
            args.append(contentsOf: ["-bs", String(beamSize)])
        }
        proc.arguments = args
        proc.currentDirectoryURL = FileManager.default.temporaryDirectory
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()

        let healthURL = URL(string: "http://127.0.0.1:\(port)/")!
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if !proc.isRunning {
                throw LocalSTTError.serverFailed("whisper-server terminated during startup.")
            }
            let sem = DispatchSemaphore(value: 0)
            var reachable = false
            var req = URLRequest(url: healthURL)
            req.timeoutInterval = 1.0
            URLSession.shared.dataTask(with: req) { _, resp, _ in
                if resp != nil { reachable = true }
                sem.signal()
            }.resume()
            _ = sem.wait(timeout: .now() + 1.2)
            if reachable {
                let modelName = URL(fileURLWithPath: modelPath).lastPathComponent
                lock.lock()
                self.process = proc
                self.activeKey = desiredKey
                self.activeModelName = modelName
                lock.unlock()
                return modelName
            }
            Thread.sleep(forTimeInterval: 0.2)
        }

        proc.terminate()
        throw LocalSTTError.serverFailed("Timed out waiting for whisper-server on port \(port).")
    }

    public static func resolveGgmlModelPath(voice: SharedConfig.Voice) -> String? {
        let fm = FileManager.default
        if let explicit = voice.modelPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !explicit.isEmpty,
           fm.fileExists(atPath: explicit)
        {
            return explicit
        }

        let home = fm.homeDirectoryForCurrentUser.path
        let rawModel = voice.model.trimmingCharacters(in: .whitespacesAndNewlines)
        var candidateNames: [String] = []
        if rawModel.hasSuffix(".bin") {
            candidateNames.append(rawModel)
        } else if !rawModel.isEmpty {
            candidateNames.append("ggml-\(rawModel).bin")
            candidateNames.append("ggml-\(rawModel)-q5_0.bin")
            candidateNames.append("\(rawModel).bin")
        }
        candidateNames.append(contentsOf: [
            "ggml-large-v3-turbo-q5_0.bin",
            "ggml-large-v3-turbo.bin",
            "ggml-large-v3-q5_0.bin",
            "ggml-large-v3.bin",
            "ggml-small.bin"
        ])

        let dirs = [
            "\(home)/.english-optimizer/models",
            "\(home)/.cache/whisper",
            "\(home)/.cache/whisper.cpp",
            "/opt/homebrew/share/whisper-cpp",
            "/usr/local/share/whisper-cpp"
        ]
        for dir in dirs {
            for name in candidateNames {
                let candidate = "\(dir)/\(name)"
                if fm.fileExists(atPath: candidate) {
                    return candidate
                }
            }
        }
        return nil
    }
}

// MARK: - 3. Warm Local Python openai-whisper Provider

public final class OpenAIWhisperPythonProvider: STTBackendProvider, @unchecked Sendable {
    public let kind: STTProviderKind = .whisperPython

    private let lock = NSLock()
    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutHandle: FileHandle?
    private var activeModelName: String?

    public init() {}

    deinit {
        shutdown()
    }

    public func availability(config: SharedConfig) -> STTProviderAvailability {
        guard Self.resolveWhisperPython() != nil else {
            return STTProviderAvailability(
                kind: .whisperPython,
                isAvailable: false,
                detail: "Install openai-whisper (brew install openai-whisper)"
            )
        }
        let model = Self.resolvePythonWhisperModel(config: config)
        return STTProviderAvailability(
            kind: .whisperPython,
            isAvailable: true,
            detail: "Python CPU warm (\(model))"
        )
    }

    public func warmUp(config: SharedConfig) throws -> STTBackendInfo {
        let modelName = try ensureWorker(config: config)
        return STTBackendInfo(
            kind: .whisperPython,
            engineName: "whisper-warm",
            modelName: modelName,
            persistent: true
        )
    }

    public func transcribe(_ request: STTRequest) throws -> RawSTTOutput {
        _ = try ensureWorker(config: request.config)

        lock.lock()
        let proc = process
        let stdin = stdinHandle
        let stdout = stdoutHandle
        lock.unlock()

        guard let proc, proc.isRunning, let stdin, let stdout else {
            shutdown()
            throw LocalSTTError.workerFailed("Warm Whisper Python worker is not running.")
        }

        var req: [String: Any] = [
            "audio": request.audioURL.path,
            "language": request.config.voice.language,
            "beam_size": max(1, min(10, request.config.voice.beamSize))
        ]
        if let prompt = request.initialPrompt, !prompt.isEmpty {
            req["initial_prompt"] = prompt
        }

        var lineData = try JSONSerialization.data(withJSONObject: req)
        lineData.append(0x0A)
        try stdin.write(contentsOf: lineData)

        guard let respLine = LocalSTTService.readLine(from: stdout),
              let data = respLine.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            shutdown()
            throw LocalSTTError.workerFailed("No valid response from warm Whisper worker.")
        }

        if (json["ok"] as? Bool) == true {
            return RawSTTOutput(
                text: (json["text"] as? String) ?? "",
                language: json["language"] as? String
            )
        }
        throw LocalSTTError.workerFailed((json["error"] as? String) ?? "Unknown Whisper error")
    }

    public func shutdown() {
        lock.lock()
        let proc = process
        let stdin = stdinHandle
        process = nil
        stdinHandle = nil
        stdoutHandle = nil
        activeModelName = nil
        lock.unlock()

        try? stdin?.close()
        if let proc, proc.isRunning {
            proc.terminate()
        }
    }

    private func ensureWorker(config: SharedConfig) throws -> String {
        guard let pythonPath = Self.resolveWhisperPython() else {
            throw LocalSTTError.workerFailed("openai-whisper Python interpreter not found.")
        }
        let modelName = Self.resolvePythonWhisperModel(config: config)

        lock.lock()
        if let proc = process, proc.isRunning, activeModelName == modelName {
            lock.unlock()
            return modelName
        }
        lock.unlock()

        shutdown()

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: pythonPath)
        proc.arguments = ["-u", "-c", Self.workerScript, modelName]
        proc.currentDirectoryURL = FileManager.default.temporaryDirectory

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe
        try proc.run()

        guard let readyLine = LocalSTTService.readLine(from: stdoutPipe.fileHandleForReading) else {
            let errData = stderrPipe.fileHandleForReading.availableData
            let errText = String(data: errData, encoding: .utf8) ?? "Worker closed before ready."
            proc.terminate()
            throw LocalSTTError.workerFailed(errText.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            _ = handle.availableData
        }

        if let data = readyLine.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           (json["ready"] as? Bool) == true
        {
            lock.lock()
            self.process = proc
            self.stdinHandle = stdinPipe.fileHandleForWriting
            self.stdoutHandle = stdoutPipe.fileHandleForReading
            self.activeModelName = modelName
            lock.unlock()
            return modelName
        }

        proc.terminate()
        throw LocalSTTError.workerFailed(readyLine)
    }

    private static func resolveWhisperPython() -> String? {
        guard let whisperBin = LocalSTTService.findExecutable("whisper"),
              let content = try? String(contentsOfFile: whisperBin, encoding: .utf8),
              let firstLine = content.components(separatedBy: .newlines).first,
              firstLine.hasPrefix("#!")
        else {
            return nil
        }
        let shebang = String(firstLine.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
        return FileManager.default.isExecutableFile(atPath: shebang) ? shebang : nil
    }

    private static func resolvePythonWhisperModel(config: SharedConfig) -> String {
        let validPyModels = Set(["tiny", "tiny.en", "base", "base.en", "small", "small.en", "medium", "medium.en", "large", "large-v2", "large-v3", "turbo"])
        if config.hasExplicitVoiceModel, validPyModels.contains(config.voice.model) {
            return config.voice.model
        }
        let cacheDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/whisper")
        if FileManager.default.fileExists(atPath: cacheDir.appendingPathComponent("large-v3-turbo.pt").path) {
            return "turbo"
        }
        if FileManager.default.fileExists(atPath: cacheDir.appendingPathComponent("small.pt").path) {
            return "small"
        }
        return "turbo"
    }

    private static let workerScript = """
    import json, sys
    import whisper

    model_name = sys.argv[1]
    try:
        model = whisper.load_model(model_name, device="cpu")
        sys.stdout.write(json.dumps({"ready": True, "model": model_name}) + "\\n")
        sys.stdout.flush()
    except Exception as e:
        sys.stdout.write(json.dumps({"ready": False, "error": str(e)}) + "\\n")
        sys.stdout.flush()
        sys.exit(1)

    for raw_line in sys.stdin:
        line = raw_line.strip()
        if not line:
            continue
        try:
            req = json.loads(line)
            audio = req["audio"]
            lang = req.get("language")
            prompt = req.get("initial_prompt")
            beam_size = int(req.get("beam_size") or 5)
            kwargs = {
                "condition_on_previous_text": False,
                "fp16": False,
                "temperature": 0.0,
            }
            if beam_size > 1:
                kwargs["beam_size"] = beam_size
            if lang and lang != "auto":
                kwargs["language"] = lang
            if prompt:
                kwargs["initial_prompt"] = prompt
                kwargs["carry_initial_prompt"] = True
            res = model.transcribe(audio, **kwargs)
            sys.stdout.write(json.dumps({
                "ok": True,
                "text": (res.get("text") or "").strip(),
                "language": res.get("language")
            }, ensure_ascii=False) + "\\n")
            sys.stdout.flush()
        except Exception as e:
            sys.stdout.write(json.dumps({"ok": False, "error": str(e)}) + "\\n")
            sys.stdout.flush()
    """
}

// MARK: - 4. OpenAI-Compatible HTTP Audio Transcriptions Provider (Local or Cloud)

public final class OpenAICompatibleHTTPSTTProvider: STTBackendProvider, @unchecked Sendable {
    public let kind: STTProviderKind = .openAICompatible

    public init() {}

    public func availability(config: SharedConfig) -> STTProviderAvailability {
        let base = config.voice.apiBaseUrl?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !base.isEmpty, URL(string: base) != nil else {
            return STTProviderAvailability(
                kind: .openAICompatible,
                isAvailable: false,
                detail: "Configure Base URL & Model below (Groq, SiliconFlow, OpenAI, mlx-audio, etc.)"
            )
        }
        let model = Self.resolvedModel(config.voice)
        return STTProviderAvailability(
            kind: .openAICompatible,
            isAvailable: true,
            detail: "\(model) @ \(URL(string: base)?.host ?? base)"
        )
    }

    public func warmUp(config: SharedConfig) throws -> STTBackendInfo {
        _ = try Self.resolvedEndpoint(config.voice)
        return STTBackendInfo(
            kind: .openAICompatible,
            engineName: "http-stt",
            modelName: Self.resolvedModel(config.voice),
            persistent: false
        )
    }

    public func transcribe(_ request: STTRequest) throws -> RawSTTOutput {
        let endpoint = try Self.resolvedEndpoint(request.config.voice)
        let model = Self.resolvedModel(request.config.voice)
        let apiKey = request.config.voice.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        do {
            return try sendMultipartRequest(
                url: endpoint,
                apiKey: apiKey,
                audioURL: request.audioURL,
                model: model,
                language: request.config.voice.language,
                prompt: request.initialPrompt,
                responseFormat: "verbose_json"
            )
        } catch let LocalSTTError.serverFailed(msg) where msg.contains("400") || msg.contains("422") {
            return try sendMultipartRequest(
                url: endpoint,
                apiKey: apiKey,
                audioURL: request.audioURL,
                model: model,
                language: request.config.voice.language,
                prompt: request.initialPrompt,
                responseFormat: "json"
            )
        }
    }

    public func shutdown() {}

    public static func resolvedEndpoint(_ voice: SharedConfig.Voice) throws -> URL {
        let raw = voice.apiBaseUrl?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !raw.isEmpty else {
            throw LocalSTTError.serverFailed("OpenAI-compatible STT Base URL is empty.")
        }
        let trimmed = raw.replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression)
        let full = trimmed.hasSuffix("/audio/transcriptions") ? trimmed : "\(trimmed)/audio/transcriptions"
        guard let url = URL(string: full) else {
            throw LocalSTTError.serverFailed("Invalid STT Base URL: \(raw)")
        }
        return url
    }

    public static func resolvedModel(_ voice: SharedConfig.Voice) -> String {
        let explicit = voice.apiModel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return explicit.isEmpty ? "whisper-large-v3-turbo" : explicit
    }

    private func sendMultipartRequest(
        url: URL,
        apiKey: String,
        audioURL: URL,
        model: String,
        language: String,
        prompt: String?,
        responseFormat: String
    ) throws -> RawSTTOutput {
        let boundary = "Boundary-\(UUID().uuidString)"
        let wavData = try Data(contentsOf: audioURL)

        var body = Data()
        func appendField(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }

        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"input.wav\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(wavData)
        body.append("\r\n".data(using: .utf8)!)

        appendField("model", model)
        appendField("response_format", responseFormat)
        appendField("temperature", "0")

        let lang = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !lang.isEmpty && lang != "auto" {
            appendField("language", lang)
        }
        if let prompt, !prompt.isEmpty {
            appendField("prompt", prompt)
        }
        body.append("--\(boundary)--\r\n".data(using: .utf8)!)

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty {
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = body

        var resultData: Data?
        var resultError: Error?
        var statusCode = 0
        let sem = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: req) { data, resp, err in
            resultData = data
            resultError = err
            statusCode = (resp as? HTTPURLResponse)?.statusCode ?? 0
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 32)

        if let err = resultError {
            throw LocalSTTError.serverFailed(err.localizedDescription)
        }
        guard statusCode == 200, let data = resultData else {
            let detail = resultData.flatMap { String(data: $0, encoding: .utf8) } ?? "HTTP \(statusCode)"
            throw LocalSTTError.serverFailed("HTTP \(statusCode): \(detail)")
        }

        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let text = (json["text"] as? String) ?? ""
            let detected = json["language"] as? String
            return RawSTTOutput(text: text, language: detected)
        }
        return RawSTTOutput(text: String(data: data, encoding: .utf8) ?? "", language: nil)
    }
}
