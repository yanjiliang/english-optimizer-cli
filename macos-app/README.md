# UMic — Native macOS Menu Bar Voice-to-English App

**[Download Page (umic.io)](https://umic.io)** · **[GitHub Releases](https://github.com/yanjiliang/english-optimizer-cli/releases)**

A lightweight native SwiftUI menu bar app for `english-optimizer-cli` with **pluggable local & remote STT and LLM services**. Hold a global hotkey in any app (Slack, GitHub PR, Cursor, Mail, Terminal), speak Chinese or mixed Chinese/English, and release to get natural engineering English pasted directly at your cursor.

## Features

- **Global Push-to-Talk**: Hold **Right `⌥ Option`** (or switch to `Fn` Hold / `⌥ + Space` Toggle) anywhere without touching your system IME. Press `Esc` to cancel.
- **Audio Front-End Conditioning**: Selectable CoreAudio microphone input, configurable tail buffer (`180ms` default) to prevent clipping trailing syllables, dead-silence trimming + gentle peak normalization, silence short-circuiting, and cue timing outside the recording window.
- **Pluggable Speech-to-Text (STT) Services** (switchable live in **Models** tab):
  - **SenseVoiceSmall (Local ONNX / sherpa-onnx)**: ~85ms inference on Apple Silicon, best-in-class Mandarin homophone accuracy & ITN punctuation (`fp32` / `int8`).
  - **whisper.cpp (Local Metal GPU `whisper-server`)**: ~0.35s Metal GPU inference with `ggml-large-v3-turbo-q5_0.bin` (or any `.bin` ggml model), configurable `beam_size` & bilingual prompt.
  - **OpenAI Whisper (Local Python)**: Persistent warm worker fallback with beam search.
  - **OpenAI-Compatible HTTP API**: Connect any local or cloud `/audio/transcriptions` endpoint (Groq, SiliconFlow, OpenAI, `mlx-audio`, `faster-whisper-server`, etc.).
- **Pluggable LLM Services** (editable in **Models** tab, synced with `~/.english-optimizer/config.json`):
  - **OpenAI-Compatible API** (Strata, vLLM, LM Studio, OpenAI, DeepSeek, Groq) and **Ollama**.
  - **KV-Cache Friendly Context Injection**: Static System Prompt maximizes local KV cache hits (~200ms on Strata) while passing active App, Window Title, and glossary terms in the User Message for Mandarin Pinyin/homophone recovery.
- **Multi-Monitor Floating HUD & Auto Tone**: Locks to the active focused-window monitor and switches tone for Slack/Feishu/Teams (`slack`), GitHub/GitLab PRs (`pr`), Mail/Gmail (`email`), or IDE/Terminal (`translate`).
- **Shared History & Runtime Logs**: Writes directly to `~/.english-optimizer/config.json`, `history.json`, and `logs/runtime.jsonl`.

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
cd macos-app
./scripts/build-app.sh --install
open /Applications/UMic.app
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
