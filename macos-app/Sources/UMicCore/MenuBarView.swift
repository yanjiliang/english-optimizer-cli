import AppKit
import SwiftUI

private enum MenuTab: String, CaseIterable, Identifiable {
    case home = "Overview"
    case models = "Models"
    case history = "History"
    case settings = "Settings"

    var id: String { rawValue }
}

public struct MenuBarView: View {
    @ObservedObject var coordinator: VoiceCoordinator
    @State private var activeTab: MenuTab = .home

    // History ASR tuning inputs
    @State private var fixFrom = ""
    @State private var fixTo = ""
    @State private var vocabInput = ""

    // Pluggable STT draft state
    @State private var sttEngine: STTProviderKind = .auto
    @State private var sttLanguage: STTLanguageOption = .zh
    @State private var sttModel: String = "ggml-large-v3-turbo-q5_0.bin"
    @State private var sttModelPath: String = ""
    @State private var sttBeamSize: Int = 5
    @State private var sttSenseVoicePrecision: String = "fp32"
    @State private var sttApiBaseUrl: String = ""
    @State private var sttApiKey: String = ""
    @State private var sttApiModel: String = ""

    // Pluggable LLM draft state
    @State private var llmProvider: LLMProviderKind = .api
    @State private var llmApiBaseUrl: String = ""
    @State private var llmApiModel: String = ""
    @State private var llmApiKey: String = ""
    @State private var llmApiProviderTag: String = "custom"
    @State private var llmOllamaBaseUrl: String = "http://localhost:11434"
    @State private var llmOllamaModel: String = "translategemma:4b"

    public init(coordinator: VoiceCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 12)

            if !coordinator.hasMicPermission || !coordinator.hasAccessibilityPermission {
                permissionBanner
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
            }

            Picker("", selection: $activeTab) {
                ForEach(MenuTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 16)
            .padding(.bottom, 10)

            Divider()

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 12) {
                    switch activeTab {
                    case .home:
                        homeTabContent
                    case .models:
                        modelsTabContent
                    case .history:
                        historyTabContent
                    case .settings:
                        settingsTabContent
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 380)

            Divider()

            footerBar
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
        }
        .frame(width: 396)
        .fixedSize(horizontal: true, vertical: false)
        .onAppear {
            syncDraftsFromConfig()
        }
        .onChange(of: coordinator.sharedConfig) { _ in
            syncDraftsFromConfig()
        }
    }

    private func syncDraftsFromConfig() {
        let v = coordinator.sharedConfig.voice
        sttEngine = STTProviderKind.fromConfigValue(v.engine)
        sttLanguage = STTLanguageOption.fromConfigValue(v.language)
        sttModel = v.model
        sttModelPath = v.modelPath ?? ""
        sttBeamSize = v.beamSize
        sttSenseVoicePrecision = v.senseVoicePrecision
        sttApiBaseUrl = v.apiBaseUrl ?? ""
        sttApiKey = v.apiKey ?? ""
        sttApiModel = v.apiModel ?? ""

        let ai = coordinator.sharedConfig.ai
        llmProvider = LLMProviderKind.fromConfigValue(ai.provider)
        llmApiBaseUrl = ai.api?.baseUrl ?? "http://127.0.0.1:8080/v1"
        llmApiModel = ai.api?.model ?? "gpt-4o-mini"
        llmApiKey = ai.api?.apiKey ?? ""
        llmApiProviderTag = ai.api?.provider ?? "custom"
        llmOllamaBaseUrl = ai.ollama?.baseUrl ?? "http://localhost:11434"
        llmOllamaModel = ai.ollama?.model ?? "translategemma:4b"
    }

    private func buildDraftAIConfig() -> SharedConfig.AI {
        var ai = coordinator.sharedConfig.ai
        ai.provider = llmProvider.rawValue
        ai.api = SharedConfig.AI.API(
            provider: llmApiProviderTag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "custom"
                : llmApiProviderTag.trimmingCharacters(in: .whitespacesAndNewlines),
            apiKey: llmApiKey.trimmingCharacters(in: .whitespacesAndNewlines),
            baseUrl: llmApiBaseUrl.trimmingCharacters(in: .whitespacesAndNewlines),
            model: llmApiModel.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        ai.ollama = SharedConfig.AI.Ollama(
            baseUrl: llmOllamaBaseUrl.trimmingCharacters(in: .whitespacesAndNewlines),
            model: llmOllamaModel.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        return ai
    }

    private func applySTTSettings() {
        var voice = coordinator.sharedConfig.voice
        voice.engine = sttEngine.rawValue
        voice.language = sttLanguage.rawValue
        voice.model = sttModel.trimmingCharacters(in: .whitespacesAndNewlines)
        voice.modelPath = sttModelPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? nil
            : sttModelPath.trimmingCharacters(in: .whitespacesAndNewlines)
        voice.beamSize = sttBeamSize
        voice.senseVoicePrecision = sttSenseVoicePrecision
        voice.apiBaseUrl = sttApiBaseUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? nil
            : sttApiBaseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        voice.apiKey = sttApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? nil
            : sttApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        voice.apiModel = sttApiModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? nil
            : sttApiModel.trimmingCharacters(in: .whitespacesAndNewlines)
        coordinator.saveVoiceSettings(voice, rewarm: true)
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 12) {
            if coordinator.isRecording {
                ZStack {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [Color.red, Color.orange],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 36, height: 36)
                    Image(systemName: "waveform")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.white)
                }
            } else if let appIcon = NSApp.applicationIconImage {
                Image(nsImage: appIcon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 38, height: 38)
            } else {
                ZStack {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [Color.accentColor, Color.cyan],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 36, height: 36)
                    Image(systemName: "mic.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.white)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("UMic")
                        .font(.system(size: 14, weight: .semibold))
                    statusPill
                }
                Text("\(coordinator.selectedTrigger.shortHint) · Local Voice → English")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Button {
                coordinator.toggleManualRecording()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: coordinator.isRecording ? "stop.fill" : "record.circle")
                        .font(.system(size: 11, weight: .semibold))
                    Text(coordinator.isRecording ? "Stop" : "Record")
                        .font(.system(size: 12, weight: .semibold))
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(
                    Capsule()
                        .fill(coordinator.isRecording ? Color.red : Color.accentColor)
                )
                .foregroundColor(.white)
            }
            .buttonStyle(.plain)
            .disabled(coordinator.isProcessing)
            .opacity(coordinator.isProcessing ? 0.5 : 1.0)
        }
    }

    private var statusPill: some View {
        let label: String
        let color: Color
        if coordinator.isRecording {
            label = "Recording"
            color = .red
        } else if coordinator.isProcessing {
            label = "Working"
            color = .orange
        } else {
            switch coordinator.sttStatus {
            case .initializing:
                label = "Warming"
                color = .orange
            case .ready:
                label = "Ready"
                color = .green
            case .unavailable:
                label = "No STT"
                color = .red
            }
        }

        return HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(color)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Capsule().fill(color.opacity(0.14)))
    }

    // MARK: - Permission Banner

    private var permissionBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !coordinator.hasMicPermission {
                HStack(spacing: 8) {
                    Image(systemName: "mic.slash.fill")
                        .foregroundColor(.orange)
                        .font(.system(size: 12))
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Microphone permission required")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text("Needed for local voice recording")
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button("Grant") {
                        coordinator.requestMicrophonePermission()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            if !coordinator.hasAccessibilityPermission {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Image(systemName: "hand.raised.fill")
                            .foregroundColor(.orange)
                            .font(.system(size: 12))
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Accessibility needed")
                                .font(.system(size: 11.5, weight: .semibold))
                            Text("For global hotkey & auto-paste at cursor")
                                .font(.system(size: 10.5))
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Button("Open Settings") {
                            coordinator.requestAccessibilityPermission()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    Text("Already enabled? Remove (-) old UMic in Accessibility & re-add, then Relaunch.")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.orange.opacity(0.10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.28), lineWidth: 1)
                )
        )
    }

    // MARK: - Overview Tab

    private var homeTabContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            cardSection(title: "Trigger Hotkey") {
                Picker("", selection: $coordinator.selectedTrigger) {
                    ForEach(HotkeyTrigger.allCases) { item in
                        Text(item.displayName).tag(item)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            cardSection(title: "Output Style") {
                VStack(spacing: 6) {
                    let isAuto = coordinator.selectedMode == .auto
                    Button {
                        coordinator.selectedMode = .auto
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 11, weight: .semibold))
                            Text("Auto (match Slack / PR / Email / IDE)")
                                .font(.system(size: 11.5, weight: isAuto ? .semibold : .medium))
                            Spacer()
                            if isAuto {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 10.5, weight: .bold))
                            }
                        }
                        .padding(.vertical, 6.5)
                        .padding(.horizontal, 10)
                        .frame(maxWidth: .infinity)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(isAuto ? Color.accentColor : Color.primary.opacity(0.06))
                        )
                        .foregroundColor(isAuto ? .white : .primary)
                    }
                    .buttonStyle(.plain)

                    let explicitModes = OptimizationMode.allCases.filter { $0 != .auto }
                    let columns = [
                        GridItem(.flexible(), spacing: 6),
                        GridItem(.flexible(), spacing: 6),
                        GridItem(.flexible(), spacing: 6)
                    ]
                    LazyVGrid(columns: columns, spacing: 6) {
                        ForEach(explicitModes) { mode in
                            let isSelected = coordinator.selectedMode == mode
                            Button {
                                coordinator.selectedMode = mode
                            } label: {
                                Text(mode.displayName)
                                    .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                                    .padding(.horizontal, 4)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(
                                                isSelected
                                                    ? Color.accentColor
                                                    : Color.primary.opacity(0.06)
                                            )
                                    )
                                    .foregroundColor(isSelected ? .white : .primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            cardSection(title: "Active Model Services", trailing: {
                HStack(spacing: 10) {
                    Button("Configure") {
                        activeTab = .models
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11))

                    Button {
                        coordinator.reloadConfig()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10.5))
                    }
                    .buttonStyle(.link)
                }
            }) {
                VStack(alignment: .leading, spacing: 7) {
                    engineRow(
                        label: "STT",
                        value: "\(coordinator.sttStatus.summary) · \(coordinator.sharedConfig.voice.language)",
                        dotColor: sttDotColor
                    )
                    engineRow(
                        label: "LLM",
                        value: coordinator.llmSummary + (coordinator.fastNoThinking ? " · fast" : ""),
                        dotColor: .green
                    )
                }
            }

            if let latest = coordinator.recentRuns.first {
                cardSection(title: "Latest Result", trailing: {
                    Button("Copy") {
                        coordinator.copyText(latest.optimized, label: "Copied English")
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
                }) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            modeTag(latest.mode)
                            Text(
                                String(
                                    format: "STT %.2fs · LLM %.2fs",
                                    Double(latest.transcribeMs) / 1000.0,
                                    Double(latest.optimizeMs) / 1000.0
                                )
                            )
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundColor(.secondary)
                            Spacer()
                            Text(latest.pasted ? "Pasted" : "Copied")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(.green)
                        }

                        Text(latest.optimized)
                            .font(.system(size: 12.5, weight: .medium))
                            .fixedSize(horizontal: false, vertical: true)

                        Text("原文: \(latest.transcript)")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    // MARK: - Pluggable Models Tab

    private var modelsTabContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 1. Pluggable STT Service Card
            cardSection(title: "Speech-to-Text (STT) Service", trailing: {
                Button("Refresh") {
                    coordinator.refreshModelInventory()
                }
                .buttonStyle(.link)
                .font(.system(size: 11))
            }) {
                VStack(alignment: .leading, spacing: 9) {
                    // Provider availability strip
                    HStack(spacing: 5) {
                        ForEach(coordinator.sttProviders) { item in
                            Button {
                                sttEngine = item.kind
                            } label: {
                                HStack(spacing: 3) {
                                    Circle()
                                        .fill(item.isAvailable ? Color.green : Color.secondary.opacity(0.4))
                                        .frame(width: 5.5, height: 5.5)
                                    Text(item.kind.shortName)
                                        .font(.system(size: 10, weight: sttEngine == item.kind ? .semibold : .regular))
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(
                                    Capsule().fill(
                                        sttEngine == item.kind
                                            ? Color.accentColor.opacity(0.18)
                                            : Color.primary.opacity(0.05)
                                    )
                                )
                            }
                            .buttonStyle(.plain)
                            .help(item.detail)
                        }
                    }

                    labeledRow("Engine") {
                        Picker("", selection: $sttEngine) {
                            ForEach(STTProviderKind.allCases) { kind in
                                Text(kind.displayName).tag(kind)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .controlSize(.small)
                    }

                    Text(sttEngine.subtitle)
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    labeledRow("Language") {
                        Picker("", selection: $sttLanguage) {
                            ForEach(STTLanguageOption.allCases) { lang in
                                Text(lang.displayName).tag(lang)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .controlSize(.small)
                    }

                    // Engine-specific pluggable parameters
                    if sttEngine == .sensevoice || sttEngine == .auto {
                        labeledRow("Precision") {
                            Picker("", selection: $sttSenseVoicePrecision) {
                                Text("fp32 (recommended ~85ms)").tag("fp32")
                                Text("int8 (low RAM ~90ms)").tag("int8")
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .controlSize(.small)
                        }
                    }

                    if sttEngine == .whisperCpp {
                        if !coordinator.installedGgmlModels.isEmpty {
                            labeledRow("GGML Model") {
                                Picker("", selection: $sttModel) {
                                    ForEach(coordinator.installedGgmlModels, id: \.self) { m in
                                        Text(m).tag(m)
                                    }
                                    if !coordinator.installedGgmlModels.contains(sttModel) && !sttModel.isEmpty {
                                        Text(sttModel).tag(sttModel)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.menu)
                                .controlSize(.small)
                            }
                        }
                        labeledRow("Model Path") {
                            TextField("Optional custom .bin path", text: $sttModelPath)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11))
                        }
                    }

                    if sttEngine == .whisperPython {
                        labeledRow("Model") {
                            TextField("turbo / small / medium / large-v3", text: $sttModel)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11))
                        }
                    }

                    if sttEngine.supportsBeamSize {
                        HStack {
                            Text("Beam Size")
                                .font(.system(size: 11.5))
                                .foregroundColor(.secondary)
                                .frame(width: 74, alignment: .leading)
                            Stepper(value: $sttBeamSize, in: 1...8) {
                                Text("\(sttBeamSize) \(sttBeamSize >= 5 ? "(accurate)" : "(faster)")")
                                    .font(.system(size: 11.5, design: .monospaced))
                            }
                            .controlSize(.small)
                        }
                    }

                    if sttEngine == .openAICompatible {
                        labeledRow("Base URL") {
                            TextField("https://api.groq.com/openai/v1", text: $sttApiBaseUrl)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11))
                        }
                        labeledRow("Model") {
                            TextField("whisper-large-v3-turbo", text: $sttApiModel)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11))
                        }
                        labeledRow("API Key") {
                            SecureField("Optional for local servers", text: $sttApiKey)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11))
                        }
                    }

                    HStack {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(sttDotColor)
                                .frame(width: 6.5, height: 6.5)
                            Text(coordinator.sttStatus.summary)
                                .font(.system(size: 10.5))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        Button("Apply & Warm Up") {
                            applySTTSettings()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
            }

            // 2. Pluggable LLM Service Card
            cardSection(title: "Language Model (LLM) Service") {
                VStack(alignment: .leading, spacing: 9) {
                    labeledRow("Provider") {
                        Picker("", selection: $llmProvider) {
                            ForEach(LLMProviderKind.allCases) { p in
                                Text(p.displayName).tag(p)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .controlSize(.small)
                    }

                    if llmProvider == .api {
                        labeledRow("Base URL") {
                            TextField("http://127.0.0.1:8080/v1", text: $llmApiBaseUrl)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11))
                        }
                        labeledRow("Model") {
                            TextField("qwen4-35b-a3b-compact", text: $llmApiModel)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11))
                        }
                        labeledRow("API Key") {
                            SecureField("local or sk-...", text: $llmApiKey)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11))
                        }
                    } else {
                        labeledRow("Base URL") {
                            TextField("http://localhost:11434", text: $llmOllamaBaseUrl)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11))
                        }
                        labeledRow("Model") {
                            TextField("translategemma:4b", text: $llmOllamaModel)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11))
                        }
                    }

                    switchRow(
                        title: "Fast Mode (disable thinking)",
                        subtitle: "Uses KV cache & no reasoning trace (~0.2–1s on Strata)",
                        isOn: $coordinator.fastNoThinking
                    )

                    HStack(spacing: 8) {
                        Button(coordinator.isTestingLLM ? "Testing..." : "Test Connection") {
                            coordinator.testLLMConnection(using: buildDraftAIConfig())
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(coordinator.isTestingLLM)

                        if let summary = coordinator.llmTestSummary {
                            Text(summary)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundColor(summary.hasPrefix("OK") ? .green : .orange)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }

                        Spacer()

                        Button("Save LLM") {
                            coordinator.saveAISettings(buildDraftAIConfig())
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    // MARK: - History & ASR Tuning Tab

    private var historyTabContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            cardSection(title: "ASR Dictionary Tuning") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        TextField("错词 (如 光表)", text: $fixFrom)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5))
                        Image(systemName: "arrow.right")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                        TextField("正词 (如 光标)", text: $fixTo)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5))
                        Button("Add") {
                            coordinator.addReplacementRule(from: fixFrom, to: fixTo)
                            fixFrom = ""
                            fixTo = ""
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(
                            fixFrom.trimmingCharacters(in: .whitespaces).isEmpty ||
                            fixTo.trimmingCharacters(in: .whitespaces).isEmpty
                        )
                    }

                    HStack(spacing: 6) {
                        TextField("项目热词 (逗号分隔: UMic, 光标, 声波胶囊)", text: $vocabInput)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5))
                        Button("Add") {
                            coordinator.addVocabularyTerms(vocabInput)
                            vocabInput = ""
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(vocabInput.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }

            if coordinator.recentRuns.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "waveform.badge.mic")
                        .font(.system(size: 24))
                        .foregroundColor(.secondary.opacity(0.6))
                    Text("No voice runs yet")
                        .font(.system(size: 12.5, weight: .medium))
                    Text("Hold \(coordinator.selectedTrigger.shortHint) in any app to start speaking.")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Recent Runs (\(coordinator.recentRuns.count))")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.secondary)

                    ForEach(coordinator.recentRuns) { run in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                modeTag(run.mode)
                                Text(
                                    String(
                                        format: "%.2fs (stt %.2f + llm %.2f)",
                                        Double(run.totalProcessingMs) / 1000.0,
                                        Double(run.transcribeMs) / 1000.0,
                                        Double(run.optimizeMs) / 1000.0
                                    )
                                )
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(.secondary)
                                Spacer()
                                Button("Copy") {
                                    coordinator.copyText(run.optimized, label: "Copied")
                                }
                                .buttonStyle(.link)
                                .font(.system(size: 11))
                            }

                            Text(run.optimized)
                                .font(.system(size: 12, weight: .medium))
                                .fixedSize(horizontal: false, vertical: true)

                            Text("原文 (\(run.sttEngine)): \(run.transcript)")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(cardBackground)
                    }
                }
            }
        }
    }

    // MARK: - Settings Tab

    private var settingsTabContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            cardSection(title: "Audio Input & Front-End", trailing: {
                Button("Refresh") {
                    coordinator.refreshAudioDevices()
                }
                .buttonStyle(.link)
                .font(.system(size: 11))
            }) {
                VStack(alignment: .leading, spacing: 9) {
                    labeledRow("Microphone") {
                        Picker("", selection: Binding<String>(
                            get: { coordinator.sharedConfig.voice.device ?? "" },
                            set: { newUID in
                                var v = coordinator.sharedConfig.voice
                                v.device = newUID.isEmpty ? nil : newUID
                                coordinator.saveVoiceSettings(v, rewarm: false)
                            }
                        )) {
                            Text("System Default").tag("")
                            ForEach(coordinator.audioInputDevices) { dev in
                                Text(
                                    dev.name
                                        + (dev.isDefault ? " (Default)" : "")
                                        + (dev.isVirtual ? " [Virtual]" : "")
                                ).tag(dev.uid)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .controlSize(.small)
                    }

                    labeledRow("Tail Buffer") {
                        Picker("", selection: Binding<Int>(
                            get: { coordinator.sharedConfig.voice.tailPaddingMs },
                            set: { newMs in
                                var v = coordinator.sharedConfig.voice
                                v.tailPaddingMs = newMs
                                coordinator.saveVoiceSettings(v, rewarm: false)
                            }
                        )) {
                            Text("Off (0ms)").tag(0)
                            Text("Short (120ms)").tag(120)
                            Text("Recommended (180ms)").tag(180)
                            Text("Generous (260ms)").tag(260)
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .controlSize(.small)
                    }

                    Divider()
                    switchRow(
                        title: "Trim dead silence",
                        subtitle: "Strip long leading/trailing silence (keeps 160ms pad)",
                        isOn: Binding(
                            get: { coordinator.sharedConfig.voice.trimSilence },
                            set: { val in
                                var v = coordinator.sharedConfig.voice
                                v.trimSilence = val
                                coordinator.saveVoiceSettings(v, rewarm: false)
                            }
                        )
                    )
                    Divider()
                    switchRow(
                        title: "Auto-normalize quiet mic",
                        subtitle: "Gently boost low input volume up to -3 dBFS",
                        isOn: Binding(
                            get: { coordinator.sharedConfig.voice.normalizeAudio },
                            set: { val in
                                var v = coordinator.sharedConfig.voice
                                v.normalizeAudio = val
                                coordinator.saveVoiceSettings(v, rewarm: false)
                            }
                        )
                    )
                }
            }

            cardSection(title: "Behavior") {
                VStack(spacing: 10) {
                    switchRow(
                        title: "Auto-paste at cursor",
                        subtitle: "Dispatch Cmd+V automatically after translation",
                        isOn: $coordinator.autoPaste
                    )
                    Divider()
                    switchRow(
                        title: "Restore clipboard",
                        subtitle: "Keep your previously copied text intact",
                        isOn: $coordinator.restoreClipboard
                    )
                    .disabled(!coordinator.autoPaste)
                    .opacity(coordinator.autoPaste ? 1.0 : 0.45)
                    Divider()
                    switchRow(
                        title: "Sound feedback",
                        subtitle: "Subtle cues outside recording window",
                        isOn: $coordinator.soundFeedback
                    )
                    Divider()
                    switchRow(
                        title: "Launch at Login",
                        subtitle: "Start UMic automatically and keep STT warm",
                        isOn: Binding(
                            get: { coordinator.launchAtLogin },
                            set: { coordinator.setLaunchAtLogin($0) }
                        )
                    )
                }
            }

            cardSection(title: "Permissions", trailing: {
                Button("Refresh") {
                    coordinator.refreshPermissions()
                }
                .buttonStyle(.link)
                .font(.system(size: 11))
            }) {
                VStack(spacing: 8) {
                    permissionRow(
                        title: "Microphone",
                        granted: coordinator.hasMicPermission,
                        actionTitle: "Open",
                        action: { PasteService.openMicrophoneSettings() }
                    )
                    Divider()
                    permissionRow(
                        title: "Accessibility (Hotkey & Paste)",
                        granted: coordinator.hasAccessibilityPermission,
                        actionTitle: "Open",
                        action: { coordinator.requestAccessibilityPermission() }
                    )
                }
            }

            cardSection(title: "Shared CLI Files") {
                HStack(spacing: 8) {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([coordinator.configStore.configJsonURL])
                    } label: {
                        Label("config.json", systemImage: "doc.text")
                            .font(.system(size: 11.5))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        let logURL = URL(
                            fileURLWithPath: ConfigStore.expandHome(coordinator.sharedConfig.logging.logPath)
                        )
                        if FileManager.default.fileExists(atPath: logURL.path) {
                            NSWorkspace.shared.activateFileViewerSelecting([logURL])
                        } else {
                            NSWorkspace.shared.open(logURL.deletingLastPathComponent())
                        }
                    } label: {
                        Label("runtime.jsonl", systemImage: "list.bullet.rectangle")
                            .font(.system(size: 11.5))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: 8) {
            if let toast = coordinator.lastStatusToast {
                Text(toast)
                    .font(.system(size: 11))
                    .foregroundColor(.accentColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else {
                Text("100% shared with ~/.english-optimizer")
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Button("Relaunch") {
                coordinator.relaunchApp()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button("Quit") {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    // MARK: - Reusable Components

    private func labeledRow<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 11.5))
                .foregroundColor(.secondary)
                .frame(width: 74, alignment: .leading)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func cardSection<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        cardSection(title: title, trailing: { EmptyView() }, content: content)
    }

    private func cardSection<Trailing: View, Content: View>(
        title: String,
        @ViewBuilder trailing: () -> Trailing,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)
                    .textCase(.uppercase)
                Spacer()
                trailing()
            }
            content()
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color.primary.opacity(0.045))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
    }

    private func engineRow(label: String, value: String, dotColor: Color) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
            Text(label)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundColor(.secondary)
                .frame(width: 28, alignment: .leading)
            Text(value)
                .font(.system(size: 11.5))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
    }

    private func switchRow(title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }

    private func permissionRow(
        title: String,
        granted: Bool,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundColor(granted ? .green : .orange)
                .font(.system(size: 13))
            Text(title)
                .font(.system(size: 12))
            Spacer()
            if granted {
                Text("Granted")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.green)
            } else {
                Button(actionTitle, action: action)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
    }

    private func modeTag(_ mode: OptimizationMode) -> some View {
        Text(mode.badgeLabel)
            .font(.system(size: 10, weight: .bold))
            .foregroundColor(.accentColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color.accentColor.opacity(0.14)))
    }

    private var sttDotColor: Color {
        switch coordinator.sttStatus {
        case .initializing: return .orange
        case .ready: return .green
        case .unavailable: return .red
        }
    }
}
