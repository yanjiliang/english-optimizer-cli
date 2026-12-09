# UMic — Native macOS Menu Bar Voice-to-English App

**[Download Page (umic.io)](https://umic.io)** · **[GitHub Releases](https://github.com/yanjiliang/umic/releases)** · **[Main README](../README.md)** · **[中文文档](../README.zh-CN.md)**

A lightweight native SwiftUI menu bar app for **UMic** (`macOS 13+`, Universal Binary for Apple Silicon & Intel) with **pluggable local & remote STT and LLM services**. Hold a global hotkey in any app (Slack, GitHub PR, Cursor, Mail, Terminal), speak Chinese or mixed Chinese/English, and release to get natural remote-team engineering English pasted directly at your cursor.

## Features

- **Global Push-to-Talk**: Hold **Right `⌥ Option`** (or switch to `Fn` Hold / `⌥ + Space` Toggle) anywhere without touching your system IME. Press `Esc` to cancel.
- **Audio Front-End Conditioning**: Selectable CoreAudio microphone input, configurable tail buffer (`180ms` default) to prevent clipping trailing syllables, dead-silence trimming + gentle peak normalization, silence short-circuiting, and cue timing outside the recording window.
- **Pluggable Speech-to-Text (STT) Services** (switchable live in **Models** tab):
  - **SenseVoiceSmall (Local ONNX / sherpa-onnx)**: ~85ms inference on Apple Silicon, best-in-class Mandarin homophone accuracy & ITN punctuation (`fp32` / `int8`).
  - **whisper.cpp (Local Metal GPU `whisper-server`)**: ~0.35s Metal GPU inference with `ggml-large-v3-turbo-q5_0.bin` (or any `.bin` ggml model), configurable `beam_size` & bilingual prompt.
  - **OpenAI Whisper (Local Python)**: Persistent warm worker fallback with beam search.
  - **OpenAI-Compatible HTTP API**: Connect any local or cloud `/audio/transcriptions` endpoint (Groq, SiliconFlow, OpenAI, `mlx-audio`, `faster-whisper-server`, etc.).
- **Pluggable LLM Services** (editable in **Models** tab, synced with `~/.english-optimizer/config.json`):
  - **OpenAI-Compatible API** (Strata, vLLM, LM Studio, OpenAI, DeepSeek, Groq, OpenRouter, etc.) and **Ollama**.
  - **Native Remote-Team Tone & Fast Mode**: Tuned for casual, spoken US engineering English with optional Fast No-Thinking mode and KV-cache friendly static System Prompt (~200ms on local Strata), passing active App, Window Title, and glossary terms in the User Message for Mandarin Pinyin/homophone recovery.
- **Multi-Monitor Floating HUD & Auto Tone**: Locks to the active focused-window monitor and switches tone for Slack/Feishu/Teams (`slack`), GitHub/GitLab PRs (`pr`), Mail/Gmail (`email`), or IDE/Terminal (`translate`).
- **Shared CLI State**: Shares `~/.english-optimizer/config.json`, `history.json`, and `logs/runtime.jsonl` with the `cao` / `eopt` CLI.

## Download & Install (Prebuilt Universal App)

1. Download the latest **`UMic-<version>-macos-universal.dmg`** (or `.zip`) from **[umic.io](https://umic.io)** or **[GitHub Releases](https://github.com/yanjiliang/umic/releases)**.
2. Open the DMG and drag **UMic.app** into **Applications**.
3. On first launch (unsigned open-source build), clear macOS Gatekeeper quarantine if prompted:

   ```bash
   xattr -dr com.apple.quarantine /Applications/UMic.app
   ```

4. Launch **UMic**, grant **Microphone** and **Accessibility** permissions, then select your local or cloud STT & LLM services in the **Models** tab.

## Setup Local Pluggable STT Backends

```bash
# 1. SenseVoiceSmall (recommended for Mandarin + English code-switching, ~85ms)
./macos-app/scripts/setup-sensevoice.sh

# 2. whisper.cpp Metal GPU + large-v3-turbo (~350ms, strong bilingual & pure English)
./macos-app/scripts/setup-whisper-cpp.sh
```

## Optional: Permanent Local Code Signing (Keep Accessibility Across Rebuilds)

```bash
./macos-app/scripts/setup-signing.sh
```

## Build & Install

```bash
git clone https://github.com/yanjiliang/umic.git
cd umic/macos-app
swift test
./scripts/build-app.sh --install
open /Applications/UMic.app
```

To package a Universal `.dmg`, `.zip`, and `SHA256SUMS.txt` locally:

```bash
cd macos-app
./scripts/package-release.sh --version 0.1.0 --arch universal
```

You can also enable **Launch at Login** in the `Settings` tab so UMic starts automatically and keeps your chosen STT engine warm.

## Sponsors & API Partners

UMic supports both 100% local engines (SenseVoice, `whisper.cpp`, Ollama) and any OpenAI-compatible HTTP endpoint for LLM & STT (`/v1/chat/completions` and `/v1/audio/transcriptions`).

If you operate a fast, reliable **LLM / Whisper API gateway or model service** and want to be featured with a **one-click preset** inside UMic's `Models` tab and on [umic.io](https://umic.io), contact **[amosmelman@gmail.com](mailto:amosmelman@gmail.com)**.

## Buy Me a Coffee

If UMic makes your daily remote communication easier, feel free to buy me a coffee via WeChat Pay:

<p>
  <img src="../docs/assets/wechat-tip.png" alt="WeChat Pay tip QR code" width="220" />
</p>
