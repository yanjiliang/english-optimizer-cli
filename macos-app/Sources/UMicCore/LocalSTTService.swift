import Foundation

public struct STTResult: Equatable, Sendable {
    public let rawText: String
    public let text: String
    public let replacementsApplied: [ReplacementHit]
    public let detectedLanguage: String?
    public let engine: String
    public let model: String
    public let durationMs: Int
}

public enum LocalSTTError: LocalizedError {
    case noEngineAvailable
    case workerFailed(String)
    case serverFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noEngineAvailable:
            return "No STT engine available. Install SenseVoice (scripts/setup-sensevoice.sh), whisper-cpp (scripts/setup-whisper-cpp.sh), or configure an HTTP STT service in Models."
        case .workerFailed(let detail):
            return "Local STT worker failed: \(detail)"
        case .serverFailed(let detail):
            return "STT server failed: \(detail)"
        }
    }
}

/// Pluggable STT registry and orchestrator.
/// Supports built-in local & remote providers (SenseVoice ONNX, whisper.cpp Metal,
/// Python Whisper, OpenAI-compatible HTTP) plus custom providers via `register(_:)`.
public final class LocalSTTService: @unchecked Sendable {
    private let lock = NSLock()
    private var providers: [STTProviderKind: STTBackendProvider]
    private var activeProviderKind: STTProviderKind?
    private let workerQueue = DispatchQueue(label: "com.umic.app.stt-worker")

    public init(providers: [STTBackendProvider]? = nil) {
        let initial = providers ?? [
            SenseVoiceSTTProvider(),
            WhisperCppSTTProvider(),
            OpenAIWhisperPythonProvider(),
            OpenAICompatibleHTTPSTTProvider()
        ]
        var map: [STTProviderKind: STTBackendProvider] = [:]
        for p in initial {
            map[p.kind] = p
        }
        self.providers = map
    }

    deinit {
        shutdown()
    }

    public func register(_ provider: STTBackendProvider) {
        lock.lock()
        let old = providers[provider.kind]
        providers[provider.kind] = provider
        if activeProviderKind == provider.kind {
            activeProviderKind = nil
        }
        lock.unlock()
        old?.shutdown()
    }

    public func shutdown() {
        lock.lock()
        let all = Array(providers.values)
        activeProviderKind = nil
        lock.unlock()

        for provider in all {
            provider.shutdown()
        }
    }

    public func listAvailability(config: SharedConfig) -> [STTProviderAvailability] {
        let order: [STTProviderKind] = [.sensevoice, .whisperCpp, .whisperPython, .openAICompatible]
        lock.lock()
        let snapshot = providers
        lock.unlock()

        return order.compactMap { kind in
            snapshot[kind]?.availability(config: config)
        }
    }

    /// Warm up the configured (or best available) STT backend in the background.
    public func warmUp(config: SharedConfig) async -> STTBackendStatus {
        await withCheckedContinuation { continuation in
            workerQueue.async {
                do {
                    let info = try self.ensureProviderReady(config: config)
                    continuation.resume(returning: .ready(
                        engine: info.engineName,
                        model: info.modelName,
                        persistent: info.persistent
                    ))
                } catch {
                    continuation.resume(returning: .unavailable(reason: error.localizedDescription))
                }
            }
        }
    }

    public func transcribe(
        audioURL: URL,
        config: SharedConfig,
        initialPrompt: String?
    ) async throws -> STTResult {
        try await withCheckedThrowingContinuation { continuation in
            workerQueue.async {
                do {
                    let result = try self.transcribeSync(
                        audioURL: audioURL,
                        config: config,
                        initialPrompt: initialPrompt
                    )
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    // MARK: - Provider Resolution & Automatic Fallback

    public static func candidateOrder(for requested: STTProviderKind) -> [STTProviderKind] {
        switch requested {
        case .auto:
            return [.sensevoice, .whisperCpp, .whisperPython, .openAICompatible]
        default:
            return [requested]
        }
    }

    private func ensureProviderReady(config: SharedConfig) throws -> STTBackendInfo {
        let requested = STTProviderKind.fromConfigValue(config.voice.engine)
        let candidates = Self.candidateOrder(for: requested)

        lock.lock()
        let snapshot = providers
        let previousKind = activeProviderKind
        lock.unlock()

        var lastError: Error?
        for kind in candidates {
            guard let provider = snapshot[kind] else { continue }
            if requested == .auto && !provider.availability(config: config).isAvailable {
                continue
            }
            do {
                if let prev = previousKind, prev != kind {
                    snapshot[prev]?.shutdown()
                }
                let info = try provider.warmUp(config: config)
                lock.lock()
                activeProviderKind = kind
                lock.unlock()
                return info
            } catch {
                lastError = error
                if requested != .auto {
                    throw error
                }
            }
        }

        if let lastError {
            throw lastError
        }
        throw LocalSTTError.noEngineAvailable
    }

    private func transcribeSync(
        audioURL: URL,
        config: SharedConfig,
        initialPrompt: String?
    ) throws -> STTResult {
        let info = try ensureProviderReady(config: config)

        lock.lock()
        let provider = providers[info.kind]
        lock.unlock()

        guard let provider else {
            throw LocalSTTError.noEngineAvailable
        }

        let startedAt = Date()
        let req = STTRequest(audioURL: audioURL, config: config, initialPrompt: initialPrompt)
        let raw = try provider.transcribe(req)
        let cleaned = Self.cleanTranscript(raw.text)
        let replaced = Self.applyTranscriptReplacements(cleaned, replacements: config.voice.replacements)

        return STTResult(
            rawText: cleaned,
            text: replaced.text,
            replacementsApplied: replaced.applied,
            detectedLanguage: raw.language,
            engine: info.engineName,
            model: info.modelName,
            durationMs: Int(Date().timeIntervalSince(startedAt) * 1000)
        )
    }

    // MARK: - Text Cleaning & Replacements (matching CLI behavior)

    public static func cleanTranscript(_ raw: String) -> String {
        let blankPattern = try? NSRegularExpression(
            pattern: #"^\s*(?:\[\s*(?:BLANK_AUDIO|SILENCE|NO_SPEECH)\s*\]|\(\s*(?:silence|blank audio|no speech)\s*\))\s*$"#,
            options: [.caseInsensitive]
        )

        let lines = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { line in
                guard !line.isEmpty else { return false }
                if let regex = blankPattern {
                    let range = NSRange(line.startIndex..., in: line)
                    if regex.firstMatch(in: line, range: range) != nil {
                        return false
                    }
                }
                return true
            }

        guard !lines.isEmpty else { return "" }

        var result = lines[0]
        for line in lines.dropFirst() {
            let needsNoSpace = Self.endsWithCJK(result) && Self.startsWithCJK(line)
            result += (needsNoSpace ? "" : " ") + line
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func applyTranscriptReplacements(
        _ text: String,
        replacements: [String: String]?
    ) -> (text: String, applied: [ReplacementHit]) {
        guard !text.isEmpty, let replacements, !replacements.isEmpty else {
            return (text, [])
        }

        let rules = replacements
            .map { ($0.key.trimmingCharacters(in: .whitespacesAndNewlines), $0.value) }
            .filter { !$0.0.isEmpty }
            .sorted { $0.0.count > $1.0.count }

        let asciiWordRegex = try? NSRegularExpression(pattern: #"^[A-Za-z0-9_.-]+$"#)
        var current = text
        var applied: [ReplacementHit] = []

        for (from, to) in rules {
            let escaped = NSRegularExpression.escapedPattern(for: from)
            let isAsciiWord = asciiWordRegex?.firstMatch(
                in: from,
                range: NSRange(from.startIndex..., in: from)
            ) != nil

            let pattern = isAsciiWord
                ? "(?<![A-Za-z0-9_])\(escaped)(?![A-Za-z0-9_])"
                : escaped
            let options: NSRegularExpression.Options = isAsciiWord ? [.caseInsensitive] : []

            guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
                continue
            }

            let range = NSRange(current.startIndex..., in: current)
            if regex.firstMatch(in: current, range: range) != nil {
                let template = NSRegularExpression.escapedTemplate(for: to)
                let next = regex.stringByReplacingMatches(in: current, range: range, withTemplate: template)
                if next != current {
                    current = next
                    applied.append(ReplacementHit(from: from, to: to))
                }
            }
        }

        return (current, applied)
    }

    // MARK: - Shared Utilities

    public static func readLine(from handle: FileHandle) -> String? {
        var buffer = Data()
        while true {
            let chunk = handle.readData(ofLength: 1)
            if chunk.isEmpty {
                return buffer.isEmpty ? nil : String(data: buffer, encoding: .utf8)
            }
            if chunk[0] == 0x0A {
                return String(data: buffer, encoding: .utf8)
            }
            buffer.append(chunk)
        }
    }

    public static func findExecutable(_ name: String) -> String? {
        let candidates = [
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "/usr/bin/\(name)"
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        let envPath = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for dir in envPath.split(separator: ":") {
            let full = "\(dir)/\(name)"
            if FileManager.default.isExecutableFile(atPath: full) {
                return full
            }
        }
        return nil
    }

    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3000...0x303F, 0x3400...0x9FFF, 0xF900...0xFAFF, 0xFF00...0xFFEF:
            return true
        default:
            return false
        }
    }

    private static func endsWithCJK(_ text: String) -> Bool {
        guard let last = text.unicodeScalars.last else { return false }
        return isCJK(last)
    }

    private static func startsWithCJK(_ text: String) -> Bool {
        guard let first = text.unicodeScalars.first else { return false }
        return isCJK(first)
    }
}
