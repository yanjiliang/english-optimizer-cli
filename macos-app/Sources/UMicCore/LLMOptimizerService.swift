import Foundation

public struct LLMUsage: Equatable, Sendable {
    public let promptTokens: Int?
    public let cachedTokens: Int?
    public let completionTokens: Int?

    public init(promptTokens: Int? = nil, cachedTokens: Int? = nil, completionTokens: Int? = nil) {
        self.promptTokens = promptTokens
        self.cachedTokens = cachedTokens
        self.completionTokens = completionTokens
    }
}

public struct LLMResult: Equatable, Sendable {
    public let text: String
    public let provider: String
    public let model: String
    public let durationMs: Int
    public let usage: LLMUsage?

    public init(
        text: String,
        provider: String,
        model: String,
        durationMs: Int,
        usage: LLMUsage? = nil
    ) {
        self.text = text
        self.provider = provider
        self.model = model
        self.durationMs = durationMs
        self.usage = usage
    }
}

public struct LLMChatRequest: Sendable {
    public let systemPrompt: String
    public let userPrompt: String
    public let fastNoThinking: Bool
    public let config: SharedConfig.AI

    public init(
        systemPrompt: String,
        userPrompt: String,
        fastNoThinking: Bool,
        config: SharedConfig.AI
    ) {
        self.systemPrompt = systemPrompt
        self.userPrompt = userPrompt
        self.fastNoThinking = fastNoThinking
        self.config = config
    }
}

public struct LLMBackendResponse: Equatable, Sendable {
    public let content: String
    public let providerLabel: String
    public let modelLabel: String
    public let usage: LLMUsage?

    public init(content: String, providerLabel: String, modelLabel: String, usage: LLMUsage? = nil) {
        self.content = content
        self.providerLabel = providerLabel
        self.modelLabel = modelLabel
        self.usage = usage
    }
}

/// Pluggable LLM backend interface. Register custom providers with `LLMOptimizerService`.
public protocol LLMBackendProvider: AnyObject, Sendable {
    var kind: LLMProviderKind { get }
    func complete(_ request: LLMChatRequest) async throws -> LLMBackendResponse
}

public enum LLMOptimizerError: LocalizedError {
    case missingConfig(String)
    case httpError(Int, String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .missingConfig(let msg): return msg
        case .httpError(let code, let detail): return "LLM API error (\(code)): \(detail)"
        case .invalidResponse: return "Received an empty or invalid response from the AI model."
        }
    }
}

// MARK: - Built-in OpenAI-Compatible Backend (Strata, vLLM, LM Studio, OpenAI, DeepSeek, Groq, etc.)

public final class OpenAICompatibleLLMBackend: LLMBackendProvider, @unchecked Sendable {
    public let kind: LLMProviderKind = .api
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func complete(_ request: LLMChatRequest) async throws -> LLMBackendResponse {
        guard let api = request.config.api else {
            throw LLMOptimizerError.missingConfig("API configuration is missing in ~/.english-optimizer/config.json.")
        }

        let normalizedBase = api.baseUrl.replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression)
        guard let url = URL(string: "\(normalizedBase)/chat/completions") else {
            throw LLMOptimizerError.missingConfig("Invalid API base URL: \(api.baseUrl)")
        }

        let messages: [[String: String]] = [
            ["role": "system", "content": request.systemPrompt],
            ["role": "user", "content": request.userPrompt]
        ]

        var body: [String: Any] = [
            "model": api.model,
            "messages": messages,
            "temperature": request.fastNoThinking ? 0.4 : 0.7,
            "max_tokens": request.fastNoThinking ? 384 : 2000
        ]

        // Disable reasoning traces on local/compatible reasoning models (e.g. Qwen4 via Strata)
        if request.fastNoThinking {
            body["reasoning_effort"] = "none"
            body["chat_template_kwargs"] = ["enable_thinking": false]
        }

        do {
            return try await sendRequest(url: url, api: api, body: body)
        } catch let LLMOptimizerError.httpError(code, _) where request.fastNoThinking && (code == 400 || code == 422) {
            body.removeValue(forKey: "reasoning_effort")
            body.removeValue(forKey: "chat_template_kwargs")
            body["max_tokens"] = 1024
            return try await sendRequest(url: url, api: api, body: body)
        }
    }

    private func sendRequest(
        url: URL,
        api: SharedConfig.AI.API,
        body: [String: Any]
    ) async throws -> LLMBackendResponse {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 45
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !api.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            req.setValue("Bearer \(api.apiKey)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0

        guard status == 200 else {
            let detail = LLMOptimizerService.extractErrorDetail(from: data) ?? "HTTP \(status)"
            throw LLMOptimizerError.httpError(status, detail)
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String,
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            throw LLMOptimizerError.invalidResponse
        }

        var usage: LLMUsage?
        if let usageObj = json["usage"] as? [String: Any] {
            let promptTokens = usageObj["prompt_tokens"] as? Int
            let completionTokens = usageObj["completion_tokens"] as? Int
            let details = usageObj["prompt_tokens_details"] as? [String: Any]
            let cachedTokens = (details?["cached_tokens"] as? Int) ?? (usageObj["cached_tokens"] as? Int)
            usage = LLMUsage(
                promptTokens: promptTokens,
                cachedTokens: cachedTokens,
                completionTokens: completionTokens
            )
        }

        return LLMBackendResponse(
            content: content,
            providerLabel: api.provider,
            modelLabel: api.model,
            usage: usage
        )
    }
}

// MARK: - Built-in Ollama Local Backend

public final class OllamaLLMBackend: LLMBackendProvider, @unchecked Sendable {
    public let kind: LLMProviderKind = .ollama
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func complete(_ request: LLMChatRequest) async throws -> LLMBackendResponse {
        guard let ollama = request.config.ollama else {
            throw LLMOptimizerError.missingConfig("Ollama configuration is missing in ~/.english-optimizer/config.json.")
        }

        let normalizedBase = ollama.baseUrl.replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression)
        guard let url = URL(string: "\(normalizedBase)/api/chat") else {
            throw LLMOptimizerError.missingConfig("Invalid Ollama base URL: \(ollama.baseUrl)")
        }

        let body: [String: Any] = [
            "model": ollama.model,
            "messages": [
                ["role": "system", "content": request.systemPrompt],
                ["role": "user", "content": request.userPrompt]
            ],
            "stream": false,
            "options": [
                "temperature": request.fastNoThinking ? 0.3 : 0.5
            ]
        ]

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 45
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let detail = LLMOptimizerService.extractErrorDetail(from: data) ?? "HTTP \(status)"
            throw LLMOptimizerError.httpError(status, detail)
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = json["message"] as? [String: Any],
              let content = message["content"] as? String,
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            throw LLMOptimizerError.invalidResponse
        }

        let usage = LLMUsage(
            promptTokens: json["prompt_eval_count"] as? Int,
            cachedTokens: nil,
            completionTokens: json["eval_count"] as? Int
        )

        return LLMBackendResponse(
            content: content,
            providerLabel: "ollama",
            modelLabel: ollama.model,
            usage: usage
        )
    }
}

// MARK: - Pluggable LLM Optimizer Service

public final class LLMOptimizerService: @unchecked Sendable {
    private let lock = NSLock()
    private var backends: [LLMProviderKind: LLMBackendProvider]

    public init(session: URLSession = .shared, backends: [LLMBackendProvider]? = nil) {
        let initial = backends ?? [
            OpenAICompatibleLLMBackend(session: session),
            OllamaLLMBackend(session: session)
        ]
        var map: [LLMProviderKind: LLMBackendProvider] = [:]
        for backend in initial {
            map[backend.kind] = backend
        }
        self.backends = map
    }

    public func register(_ backend: LLMBackendProvider) {
        lock.lock()
        backends[backend.kind] = backend
        lock.unlock()
    }

    /// Builds the system prompt. In `fastNoThinking` mode, uses a compact ~80-token prompt to cut
    /// local prefill latency (3–4x faster on models without cross-turn prefix KV cache).
    public static func buildSystemPrompt(
        mode: OptimizationMode,
        config: SharedConfig,
        configStore: ConfigStore,
        fastNoThinking: Bool,
        fromVoice: Bool
    ) -> String {
        let effectiveMode: OptimizationMode = (mode == .auto) ? .translate : mode

        if fastNoThinking {
            var parts = [effectiveMode.fastSystemInstruction, OptimizationMode.fastBaseRule]
            if fromVoice && config.voice.asrContextHint {
                parts.append(OptimizationMode.compactVoiceAsrHint)
            }
            return parts.joined(separator: " ")
        }

        var systemPrompt: String
        if effectiveMode == .translate,
           let customTranslate = configStore.loadTranslationSystemPrompt(useYAMLPrompt: config.features.useYAMLPrompt)
        {
            systemPrompt = customTranslate
        } else {
            systemPrompt = "\(effectiveMode.systemInstruction)\n\n\(OptimizationMode.baseRules)"
        }

        if fromVoice && config.voice.asrContextHint {
            systemPrompt += "\n\n\(OptimizationMode.voiceAsrContextHint)"
        }
        return systemPrompt
    }

    /// Places dynamic app/window/glossary context in the User Prompt while keeping token count tight.
    public static func buildUserPrompt(
        text: String,
        context: OptimizationContext?,
        fastNoThinking: Bool = false
    ) -> String {
        let prefix = fastNoThinking ? "Text:\n" : "Translate or rewrite the following text:\n\n"
        guard let ctx = context, !ctx.isEmpty else {
            return "\(prefix)\(text)"
        }

        var parts: [String] = []
        let trimmedApp = ctx.appName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedApp.isEmpty {
            parts.append("App=\(trimmedApp)")
        }
        if let win = ctx.windowTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !win.isEmpty,
           win.caseInsensitiveCompare(trimmedApp) != .orderedSame
        {
            let maxLen = fastNoThinking ? 40 : 80
            let truncated = win.count > maxLen ? String(win.prefix(maxLen)) + "…" : win
            parts.append("Win=\(truncated)")
        }
        if !ctx.glossaryTerms.isEmpty {
            let limit = fastNoThinking ? 10 : 16
            let terms = ctx.glossaryTerms.prefix(limit).joined(separator: ", ")
            parts.append("Terms=\(terms)")
        }

        guard !parts.isEmpty else {
            return "\(prefix)\(text)"
        }

        return "[\(parts.joined(separator: " | "))]\n\(prefix)\(text)"
    }

    private func resolveBackend(for kind: LLMProviderKind) -> LLMBackendProvider? {
        lock.lock()
        defer { lock.unlock() }
        return backends[kind]
    }

    public func optimize(
        text: String,
        mode: OptimizationMode,
        config: SharedConfig,
        configStore: ConfigStore,
        fastNoThinking: Bool,
        fromVoice: Bool,
        context: OptimizationContext? = nil
    ) async throws -> LLMResult {
        let systemPrompt = Self.buildSystemPrompt(
            mode: mode,
            config: config,
            configStore: configStore,
            fastNoThinking: fastNoThinking,
            fromVoice: fromVoice
        )
        let userPrompt = Self.buildUserPrompt(
            text: text,
            context: context,
            fastNoThinking: fastNoThinking
        )
        let kind = LLMProviderKind.fromConfigValue(config.ai.provider)

        guard let backend = resolveBackend(for: kind) else {
            throw LLMOptimizerError.missingConfig("No LLM backend registered for provider '\(config.ai.provider)'.")
        }

        let startedAt = Date()
        let resp = try await backend.complete(LLMChatRequest(
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            fastNoThinking: fastNoThinking,
            config: config.ai
        ))
        let cleaned = Self.cleanupModelResponse(resp.content)

        return LLMResult(
            text: cleaned,
            provider: resp.providerLabel,
            model: resp.modelLabel,
            durationMs: Int(Date().timeIntervalSince(startedAt) * 1000),
            usage: resp.usage
        )
    }

    public func testConnection(
        config: SharedConfig,
        configStore: ConfigStore,
        fastNoThinking: Bool
    ) async throws -> LLMResult {
        try await optimize(
            text: "测试一下连接速度",
            mode: .translate,
            config: config,
            configStore: configStore,
            fastNoThinking: fastNoThinking,
            fromVoice: false,
            context: nil
        )
    }

    public static func extractErrorDetail(from data: Data) -> String? {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let err = json["error"] as? [String: Any], let msg = err["message"] as? String {
                return msg
            }
            if let err = json["error"] as? String {
                return err
            }
        }
        let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (raw?.isEmpty == false) ? raw : nil
    }

    /// Clean common model preambles, think blocks, and wrapping quotes.
    public static func cleanupModelResponse(_ raw: String) -> String {
        var result = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        if let thinkRegex = try? NSRegularExpression(pattern: #"<think>[\s\S]*?</think>\s*"#, options: [.caseInsensitive]) {
            let range = NSRange(result.startIndex..., in: result)
            result = thinkRegex.stringByReplacingMatches(in: result, range: range, withTemplate: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let prefixes = [
            #"^(?:here\s+is|here's)\s+(?:the\s+)?(?:rewritten|translated|optimized|corrected)\s+(?:text|version|english)[:：]\s*"#,
            #"^(?:rewritten|translated|optimized|corrected)(?:\s+text|\s+english)?[:：]\s*"#
        ]
        for pattern in prefixes {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let range = NSRange(result.startIndex..., in: result)
                result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        if result.count >= 2 {
            let first = result.first!
            let last = result.last!
            if (first == "\"" && last == "\"") || (first == "“" && last == "”") {
                result = String(result.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        return result
    }
}
