import Foundation

public final class ConfigStore {
    public static let defaultVoiceInitialPrompt =
        "以下是软件工程师的中英文技术沟通，使用简体中文并保留常见英文术语：Git, PR, API, SDK, CLI, UI, Bug, Merge, Branch, Deploy, Cursor, Slack。"

    public let configDir: URL
    public let configJsonURL: URL

    public init(configDir: URL? = nil) {
        let baseDir = configDir ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".english-optimizer", isDirectory: true)
        self.configDir = baseDir
        self.configJsonURL = baseDir.appendingPathComponent("config.json")
    }

    public static func expandHome(_ rawPath: String) -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "~" {
            return FileManager.default.homeDirectoryForCurrentUser.path
        }
        if trimmed.hasPrefix("~/") {
            return FileManager.default.homeDirectoryForCurrentUser.path + String(trimmed.dropFirst(1))
        }
        return trimmed
    }

    public func loadConfig() -> SharedConfig {
        var config = SharedConfig(
            features: SharedConfig.Features(
                historyPath: configDir.appendingPathComponent("history.json").path,
                customPromptsPath: configDir.appendingPathComponent("prompts.json").path
            ),
            logging: SharedConfig.Logging(
                logPath: configDir.appendingPathComponent("logs/runtime.jsonl").path
            )
        )

        guard FileManager.default.fileExists(atPath: configJsonURL.path),
              let data = try? Data(contentsOf: configJsonURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return config
        }

        if let ai = root["ai"] as? [String: Any] {
            if let provider = ai["provider"] as? String {
                config.ai.provider = provider
            }
            if let ollama = ai["ollama"] as? [String: Any] {
                config.ai.ollama = SharedConfig.AI.Ollama(
                    baseUrl: (ollama["baseUrl"] as? String) ?? "http://localhost:11434",
                    model: (ollama["model"] as? String) ?? "llama3.2:3b"
                )
            }
            if let api = ai["api"] as? [String: Any] {
                config.ai.api = SharedConfig.AI.API(
                    provider: (api["provider"] as? String) ?? "openai",
                    apiKey: (api["apiKey"] as? String) ?? "",
                    baseUrl: (api["baseUrl"] as? String) ?? "https://api.openai.com/v1",
                    model: (api["model"] as? String) ?? "gpt-4o-mini"
                )
            }
        }

        if let hotkeys = root["hotkeys"] as? [String: String] {
            config.hotkeys = hotkeys
        }

        if let features = root["features"] as? [String: Any] {
            if let v = features["enableHistory"] as? Bool { config.features.enableHistory = v }
            if let v = features["historyPath"] as? String { config.features.historyPath = Self.expandHome(v) }
            if let v = features["enableCustomPrompts"] as? Bool { config.features.enableCustomPrompts = v }
            if let v = features["customPromptsPath"] as? String { config.features.customPromptsPath = Self.expandHome(v) }
            if let v = features["useYAMLPrompt"] as? Bool { config.features.useYAMLPrompt = v }
        }

        if let voice = root["voice"] as? [String: Any] {
            if let v = voice["engine"] as? String { config.voice.engine = v }
            if let v = voice["recorder"] as? String { config.voice.recorder = v }
            if let v = voice["model"] as? String, !v.trimmingCharacters(in: .whitespaces).isEmpty {
                config.voice.model = v
                config.hasExplicitVoiceModel = true
            }
            if let v = voice["language"] as? String { config.voice.language = v }
            if let v = voice["device"] as? String { config.voice.device = v }
            if let v = voice["modelPath"] as? String, !v.trimmingCharacters(in: .whitespaces).isEmpty {
                config.voice.modelPath = Self.expandHome(v)
            }
            if let v = voice["maxDurationSeconds"] as? Int { config.voice.maxDurationSeconds = v }
            if voice.keys.contains("initialPrompt") {
                config.voice.initialPrompt = voice["initialPrompt"] as? String
            }
            if let v = voice["vocabulary"] as? [String] { config.voice.vocabulary = v }
            if let v = voice["replacements"] as? [String: String] { config.voice.replacements = v }
            if let v = voice["asrContextHint"] as? Bool { config.voice.asrContextHint = v }
            if let v = voice["beamSize"] as? Int, v >= 1, v <= 10 { config.voice.beamSize = v }
            if let v = voice["tailPaddingMs"] as? Int, v >= 0, v <= 1000 { config.voice.tailPaddingMs = v }
            if let v = voice["trimSilence"] as? Bool { config.voice.trimSilence = v }
            if let v = voice["normalizeAudio"] as? Bool { config.voice.normalizeAudio = v }
            if let v = voice["senseVoiceModelDir"] as? String, !v.trimmingCharacters(in: .whitespaces).isEmpty {
                config.voice.senseVoiceModelDir = Self.expandHome(v)
            }
            if let v = voice["senseVoicePrecision"] as? String, !v.trimmingCharacters(in: .whitespaces).isEmpty {
                config.voice.senseVoicePrecision = v
            }
            if let v = voice["apiBaseUrl"] as? String, !v.trimmingCharacters(in: .whitespaces).isEmpty {
                config.voice.apiBaseUrl = v
            }
            if let v = voice["apiKey"] as? String {
                config.voice.apiKey = v
            }
            if let v = voice["apiModel"] as? String, !v.trimmingCharacters(in: .whitespaces).isEmpty {
                config.voice.apiModel = v
            }
        }

        if let logging = root["logging"] as? [String: Any] {
            if let v = logging["enabled"] as? Bool { config.logging.enabled = v }
            if let v = logging["logPath"] as? String { config.logging.logPath = Self.expandHome(v) }
            if let v = logging["maxSizeMb"] as? Int { config.logging.maxSizeMb = v }
        }

        return config
    }

    public func buildInitialPrompt(for voice: SharedConfig.Voice) -> String? {
        let basePrompt: String
        if let custom = voice.initialPrompt {
            basePrompt = custom.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            basePrompt = Self.defaultVoiceInitialPrompt
        }

        var seen = Set<String>()
        var vocab: [String] = []
        for raw in voice.vocabulary ?? [] {
            let term = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty else { continue }
            let key = term.lowercased()
            if !seen.contains(key) {
                seen.insert(key)
                vocab.append(term)
            }
        }

        if !basePrompt.isEmpty && !vocab.isEmpty {
            let endsWithPunct = basePrompt.last.map { "。！？.!?".contains($0) } ?? false
            let sep = endsWithPunct ? " " : "。"
            return "\(basePrompt)\(sep)补充术语：\(vocab.joined(separator: ", "))。"
        }
        if !basePrompt.isEmpty {
            return basePrompt
        }
        if !vocab.isEmpty {
            return "常用术语：\(vocab.joined(separator: ", "))。"
        }
        return nil
    }

    public func addReplacementRule(from rawFrom: String, to rawTo: String) throws {
        let from = rawFrom.trimmingCharacters(in: .whitespacesAndNewlines)
        let to = rawTo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !from.isEmpty, !to.isEmpty else { return }

        var root = loadRawJsonObject()
        var voice = (root["voice"] as? [String: Any]) ?? [:]
        var replacements = (voice["replacements"] as? [String: String]) ?? [:]
        replacements[from] = to
        voice["replacements"] = replacements
        root["voice"] = voice
        try saveRawJsonObject(root)
    }

    public func addVocabularyTerms(_ terms: [String]) throws {
        let cleaned = terms
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return }

        var root = loadRawJsonObject()
        var voice = (root["voice"] as? [String: Any]) ?? [:]
        var existing = (voice["vocabulary"] as? [String]) ?? []
        var seen = Set(existing.map { $0.lowercased() })
        for term in cleaned where !seen.contains(term.lowercased()) {
            seen.insert(term.lowercased())
            existing.append(term)
        }
        voice["vocabulary"] = existing
        root["voice"] = voice
        try saveRawJsonObject(root)
    }

    /// Persist pluggable STT & audio front-end configuration back to `~/.english-optimizer/config.json`.
    public func saveVoiceSettings(_ voiceConfig: SharedConfig.Voice) throws {
        var root = loadRawJsonObject()
        var voice = (root["voice"] as? [String: Any]) ?? [:]

        voice["engine"] = voiceConfig.engine
        voice["model"] = voiceConfig.model
        voice["language"] = voiceConfig.language
        voice["maxDurationSeconds"] = voiceConfig.maxDurationSeconds
        voice["asrContextHint"] = voiceConfig.asrContextHint
        voice["beamSize"] = max(1, min(10, voiceConfig.beamSize))
        voice["tailPaddingMs"] = max(0, min(1000, voiceConfig.tailPaddingMs))
        voice["trimSilence"] = voiceConfig.trimSilence
        voice["normalizeAudio"] = voiceConfig.normalizeAudio
        voice["senseVoicePrecision"] = voiceConfig.senseVoicePrecision

        func setOptionalString(_ key: String, _ value: String?) {
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if trimmed.isEmpty {
                voice.removeValue(forKey: key)
            } else {
                voice[key] = trimmed
            }
        }

        setOptionalString("device", voiceConfig.device)
        setOptionalString("modelPath", voiceConfig.modelPath)
        setOptionalString("senseVoiceModelDir", voiceConfig.senseVoiceModelDir)
        setOptionalString("apiBaseUrl", voiceConfig.apiBaseUrl)
        setOptionalString("apiKey", voiceConfig.apiKey)
        setOptionalString("apiModel", voiceConfig.apiModel)

        if let initialPrompt = voiceConfig.initialPrompt {
            voice["initialPrompt"] = initialPrompt
        }
        if let vocab = voiceConfig.vocabulary {
            voice["vocabulary"] = vocab
        }
        if let replacements = voiceConfig.replacements {
            voice["replacements"] = replacements
        }

        root["voice"] = voice
        try saveRawJsonObject(root)
    }

    /// Persist pluggable LLM service configuration back to `~/.english-optimizer/config.json`.
    public func saveAISettings(_ aiConfig: SharedConfig.AI) throws {
        var root = loadRawJsonObject()
        var ai = (root["ai"] as? [String: Any]) ?? [:]
        ai["provider"] = aiConfig.provider

        if let api = aiConfig.api {
            ai["api"] = [
                "provider": api.provider,
                "apiKey": api.apiKey,
                "baseUrl": api.baseUrl,
                "model": api.model
            ]
        }
        if let ollama = aiConfig.ollama {
            ai["ollama"] = [
                "baseUrl": ollama.baseUrl,
                "model": ollama.model
            ]
        }

        root["ai"] = ai
        try saveRawJsonObject(root)
    }

    public static func discoverLocalGgmlModels() -> [String] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let dirs = [
            "\(home)/.english-optimizer/models",
            "\(home)/.cache/whisper",
            "\(home)/.cache/whisper.cpp",
            "/opt/homebrew/share/whisper-cpp",
            "/usr/local/share/whisper-cpp"
        ]
        var seen = Set<String>()
        var results: [String] = []
        for dir in dirs {
            guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for name in items.sorted() where name.hasSuffix(".bin") && !name.hasPrefix("ggml-silero") {
                if !seen.contains(name) {
                    seen.insert(name)
                    results.append(name)
                }
            }
        }
        return results
    }

    public static func discoverSenseVoiceModelDir(customDir: String? = nil) -> String? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path

        func hasModelFiles(in dir: String) -> Bool {
            let tokens = "\(dir)/tokens.txt"
            let int8Model = "\(dir)/model.int8.onnx"
            let fp32Model = "\(dir)/model.onnx"
            return fm.fileExists(atPath: tokens)
                && (fm.fileExists(atPath: int8Model) || fm.fileExists(atPath: fp32Model))
        }

        if let custom = customDir?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty
        {
            let expanded = expandHome(custom)
            if hasModelFiles(in: expanded) {
                return expanded
            }
        }

        let searchRoots = [
            "\(home)/.english-optimizer/models",
            "\(home)/.cache/sherpa-onnx"
        ]
        for root in searchRoots {
            guard let items = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for item in items.sorted() where item.lowercased().contains("sense-voice") || item.lowercased().contains("sensevoice") {
                let candidate = "\(root)/\(item)"
                if hasModelFiles(in: candidate) {
                    return candidate
                }
            }
        }
        return nil
    }

    public func loadTranslationSystemPrompt(useYAMLPrompt: Bool) -> String? {
        if useYAMLPrompt {
            let yamlURL = configDir.appendingPathComponent("prompt.yaml")
            if FileManager.default.fileExists(atPath: yamlURL.path),
               let content = try? String(contentsOf: yamlURL, encoding: .utf8),
               !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                return """
                Follow the persona, style, instructions, and constraints defined in this YAML prompt configuration:

                \(content)

                \(OptimizationMode.baseRules)
                """
            }
        }

        let txtURL = configDir.appendingPathComponent("translation-prompt.txt")
        if FileManager.default.fileExists(atPath: txtURL.path),
           let content = try? String(contentsOf: txtURL, encoding: .utf8),
           !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            let cleaned = content.replacingOccurrences(of: "\"{text}\"", with: "the user's text")
                .replacingOccurrences(of: "{text}", with: "the user's text")
            return "\(cleaned)\n\n\(OptimizationMode.baseRules)"
        }

        return nil
    }

    /// Append a CLI-compatible JSONL event to `~/.english-optimizer/logs/runtime.jsonl`.
    public func appendRuntimeLog(_ entry: [String: Any], config: SharedConfig.Logging) {
        guard config.enabled else { return }
        let logURL = URL(fileURLWithPath: Self.expandHome(config.logPath))
        let dir = logURL.deletingLastPathComponent()

        do {
            if !FileManager.default.fileExists(atPath: dir.path) {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            }

            let maxBytes = UInt64(max(1, config.maxSizeMb)) * 1024 * 1024
            if let attrs = try? FileManager.default.attributesOfItem(atPath: logURL.path),
               let fileSize = attrs[.size] as? UInt64,
               fileSize >= maxBytes
            {
                let backupURL = URL(fileURLWithPath: logURL.path + ".1")
                try? FileManager.default.removeItem(at: backupURL)
                try? FileManager.default.moveItem(at: logURL, to: backupURL)
            }

            var payload = entry
            if payload["ts"] == nil {
                payload["ts"] = ISO8601DateFormatter.withFractional.string(from: Date())
            }
            if payload["id"] == nil {
                payload["id"] = UUID().uuidString
            }

            let jsonData = try JSONSerialization.data(withJSONObject: payload, options: [])
            guard var line = String(data: jsonData, encoding: .utf8) else { return }
            line.append("\n")
            guard let lineData = line.data(using: .utf8) else { return }

            if FileManager.default.fileExists(atPath: logURL.path) {
                let handle = try FileHandle(forWritingTo: logURL)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: lineData)
            } else {
                try lineData.write(to: logURL, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: logURL.path)
            }
        } catch {
            // Never disrupt user dictation if logging fails
        }
    }

    /// Append a CLI-compatible optimization entry to `~/.english-optimizer/history.json`.
    public func appendHistoryEntry(
        original: String,
        optimized: String,
        mode: String,
        provider: String,
        model: String,
        config: SharedConfig.Features
    ) -> String? {
        guard config.enableHistory else { return nil }
        let historyURL = URL(fileURLWithPath: Self.expandHome(config.historyPath))
        let id = UUID().uuidString

        do {
            let dir = historyURL.deletingLastPathComponent()
            if !FileManager.default.fileExists(atPath: dir.path) {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            }

            var entries: [[String: Any]] = []
            if FileManager.default.fileExists(atPath: historyURL.path),
               let data = try? Data(contentsOf: historyURL),
               let parsed = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
            {
                entries = parsed
            }

            let newEntry: [String: Any] = [
                "id": id,
                "original": original,
                "optimized": optimized,
                "mode": mode,
                "timestamp": ISO8601DateFormatter.withFractional.string(from: Date()),
                "provider": provider,
                "model": model,
                "starred": false
            ]
            entries.insert(newEntry, at: 0)

            var unstarred = 0
            entries = entries.filter { item in
                if (item["starred"] as? Bool) == true { return true }
                unstarred += 1
                return unstarred <= 100
            }

            let data = try JSONSerialization.data(withJSONObject: entries, options: [.prettyPrinted])
            try data.write(to: historyURL, options: .atomic)
            return id
        } catch {
            return nil
        }
    }

    private func loadRawJsonObject() -> [String: Any] {
        guard FileManager.default.fileExists(atPath: configJsonURL.path),
              let data = try? Data(contentsOf: configJsonURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return [:]
        }
        return obj
    }

    private func saveRawJsonObject(_ obj: [String: Any]) throws {
        if !FileManager.default.fileExists(atPath: configDir.path) {
            try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        }
        let data = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: configJsonURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configJsonURL.path)
    }
}

public extension ISO8601DateFormatter {
    static let withFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
}
