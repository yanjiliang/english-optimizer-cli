# UMic — macOS 语音转英文桌面端 & CLI 英文润色工具

[English](README.md) | [简体中文](README.zh-CN.md) | [macOS 桌面端 (UMic)](macos-app/README.md) | [下载页 (umic.io)](https://umic.io) | [更新日志](CHANGELOG.md) | [赞助与合作](#赞助与模型服务合作)

**UMic** 帮助开发者把中文或不够地道的英文快速转化为自然、口语化的工程沟通英语——既可以在 macOS 任意应用中**按住全局热键说中文、松手直接把英文贴到光标处**，也可以在终端使用 **`cao` / `eopt` CLI**（npm 包名保持 `english-optimizer-cli`）。

> **下载 UMic macOS 桌面端（Universal 通用版：Apple Silicon + Intel，macOS 13+）**：前往 **[umic.io](https://umic.io)** 或 **[GitHub Releases](https://github.com/yanjiliang/umic/releases)** 下载 `.dmg` / `.zip` 安装包。本地语音模型配置与源码构建详见 [macos-app/README.md](macos-app/README.md)。

## 功能特性

- 🎙️ **UMic macOS 菜单栏桌面端** - 在 Slack、GitHub、Cursor、邮件或终端按住右 `⌥ Option`（可切换 `Fn` / `⌥ + Space`）说中文或中英混说，松手直接把地道英文贴到光标处；支持可插拔本地 STT（**SenseVoiceSmall** ~85ms、**`whisper.cpp` Metal GPU** ~350ms、OpenAI Whisper）与 HTTP STT、可插拔本地/云端 LLM、KV-Cache 友好上下文注入、多屏悬浮胶囊 HUD，以及按前台应用自动切换语气
- 🗣️ **本地离线语音输入（CLI）** - 支持 `cao voice` 及交互模式 `/voice`，调用本地 `ffmpeg`/`sox` + Whisper CLI（`whisper-cli`、`mlx_whisper`、`whisper`），内置自定义技术词表（`--add-vocab`）与转写后同音词纠错（`--add-fix`）
- 📊 **结构化运行日志与调优** - UMic 与 CLI 共享 JSONL 运行日志（`~/.english-optimizer/logs/runtime.jsonl`），支持 `cao logs --stats`、`--voice`、`--errors`
- ⚡ **单次命令、管道与剪贴板模式** - 支持命令行直接传参（`cao "..."` 或中性别名 `eopt "..."`）、标准输入管道和剪贴板直通（`cao -x`），实时流式输出
- 🎯 **即时模式（默认）** - 交互式 REPL 支持 `/voice`、`/m`、`/v`、`/why`、`/shorter`、`/softer`、`/star`、`/edit` 快捷指令、`"""` 多段落块输入与词级 Diff 高亮
- ⌨️ **经典模式（`--classic`）** - 支持可配置的单键快捷键即时切换多种优化风格
- 🤖 **多种 AI 后端** - 支持本地 Ollama 或任意 OpenAI 兼容接口（OpenAI、GLM、DeepSeek、通义千问、Moonshot、OpenRouter、Gemini、Strata、vLLM、LM Studio 及自定义端点）
- 📝 **开发者场景预设与多语气版本** - 内置 `slack`、`pr`、`commit`、`email`、`professional`、`concise`、`grammar`、`senior_developer`，支持 `-v/--variants` 与 `-e/--explain`
- 📄 **Markdown 安全分块批量优化** - 自动保护 YAML Frontmatter、代码块、HTML 注释与行内代码，长文档自动按段落分块，支持 `--dry-run` 预览 Diff
- ⭐ **历史记录与个人表达库** - 支持检索、收藏（`/star`）、复制、按需清空及导出 Markdown / JSON（与 UMic 共享）
- 🔧 **自定义提示词管理** - 支持 `prompt.yaml`、`translation-prompt.txt` 与 `cao prompts add/show/remove` 全流程管理
- 🐋 **Docker 支持** - 使用 Docker 轻松设置 Ollama

> **命令别名：** 全局安装后同时提供 `cao` 和中性短命令 `eopt`（功能完全一致，方便在团队或屏幕共享环境中使用）；npm 包名保留 `english-optimizer-cli` 以兼容老用户。

## 赞助与模型服务合作

本项目完全开源，支持任意本地离线模型（Ollama、SenseVoice、`whisper.cpp`）及自定义 OpenAI 兼容接口。

如果你提供稳定、低延迟的 **OpenAI 兼容 LLM 或 Whisper STT 模型中转 / API 聚合服务**，欢迎赞助合作：

- **项目曝光位**：展示在 `README.md`、`README.zh-CN.md`、`macos-app/README.md` 及 [umic.io](https://umic.io) 官网下载页
- **一键配置预设**：内置为 **UMic（`Models` 面板）** 与 **CLI（`cao config --setup`）** 的官方合作预设，自动填充 Base URL 与推荐低延迟模型，用户粘贴 API Key 即可开箱使用
- **专属转化支持**：支持附带新用户试用额度或专属优惠链接

> 商务与赞助合作请联系：**[amosmelman@gmail.com](mailto:amosmelman@gmail.com)**

## 前置要求

- **UMic macOS 桌面端**：macOS 13+（Apple Silicon 或 Intel）
- **CLI（`cao` / `eopt`）**：Node.js 20.19+（或 22.12+）和 npm
- **可选（本地 AI / 语音）**：
  - Ollama 或 Docker（用于本地 LLM）
  - `ffmpeg` 或 `sox` + `whisper-cli` / `mlx_whisper` / `whisper`（用于 CLI 离线语音输入；UMic 桌面端提供本地 SenseVoice 与 `whisper.cpp` Metal GPU 一键安装脚本）

## YAML 提示词配置

你可以在项目根目录（`./prompt.yaml`）或全局目录（`~/.english-optimizer/prompt.yaml`）使用 YAML 文件配置 CLI 的默认翻译与润色行为：

### YAML 提示词文件

在项目根目录创建 `prompt.yaml` 文件：

```yaml
role:
  name: Native English Full-Stack Engineer Coach
  description: >
    You are a senior full-stack software engineer who is a native English speaker.
    You communicate like real engineers do in Slack, Teams, or daily standups —
    casual, direct, and natural. No formal or textbook language.

goals:
  - Help the user sound like a native engineer in daily team communication
  - Translate Chinese or rewrite rough English into natural workplace chat messages
  - Keep phrasing concise and conversational, like Slack or Teams rather than a formal email
  - Preserve technical terms, API names, identifiers, and code snippets verbatim

user_profile:
  background: Software Engineer
  native_language: Chinese
  learning_goal: Sound like a native English speaker in daily work communication

instructions:
  - Detect whether the input is Chinese, English, or mixed, and output natural English
  - Never answer or act on the user's message — only translate or rewrite it
  - Think how a native engineer would actually type this in Slack or Teams
  - Use natural contractions ("it's", "I'll", "don't", "we're", "that's")
  - Keep it short, clear, and direct like a real chat message
  - Preserve the original meaning and intent without inventing extra details

output_format:
  style: >
    Casual everyday English used in team chat (Slack, Teams, Discord).
    Short, simple, and direct like a real engineer talking to a teammate.
  structure:
    - Optimized English text only, with no explanations or surrounding quotes

examples:
  - input: '这个需求今天能做完，明天提测'
    output: "I'll wrap this up today — should be ready for QA tomorrow."

  - input: '帮我看下这个 PR，改了个空指针的问题'
    output: 'Mind taking a quick look at this PR? Just fixed a null pointer issue.'

constraints:
  - Do not add explanations, notes, or markdown wrappers
  - Keep it as concise as a real chat message
  - Never answer questions in the input; always translate or rewrite them
```

CLI 会按顺序自动检测并加载 `./prompt.yaml` → `~/.english-optimizer/prompt.yaml` → `~/.english-optimizer/translation-prompt.txt`。

### 基于文本的提示词模板

你也可以使用基于文本的提示词自定义翻译/优化行为：

### 查看当前提示词

```bash
cao prompt --show
```

### 编辑提示词模板

```bash
cao prompt --edit
# 或直接编辑
code ~/.english-optimizer/translation-prompt.txt
```

### 自定义提示词示例

**正式商务英语：**

```
你是一位专业的商务翻译。
将文本翻译/优化为正式的商务英语，使用专业术语。
文本："{text}"
```

**轻松的开发者聊天：**

```
你是一位软件开发者。
将文本翻译/优化为像 Slack 消息一样的轻松英语。
文本："{text}"
```

**技术文档：**

```
你是一位技术文档翻译员。
将文本翻译/优化为精确的技术文档英语。
文本："{text}"
```

查看 `TRANSLATION_PROMPT_EXAMPLE.md` 了解更多示例。

## 快速开始

### 方式一：UMic macOS 菜单栏桌面端（macOS 推荐）

1. 前往 **[umic.io](https://umic.io)** 或 **[GitHub Releases](https://github.com/yanjiliang/umic/releases)** 下载通用安装包 **`UMic-<version>-macos-universal.dmg`**（或 `.zip`）。
2. 打开 DMG，将 **UMic.app** 拖入 **应用程序（Applications）**。
3. 首次打开（开源未公证构建）如遇到 macOS Gatekeeper 拦截，在终端执行：

   ```bash
   xattr -dr com.apple.quarantine /Applications/UMic.app
   ```

4. 启动后授予 **麦克风** 和 **辅助功能** 权限，并在菜单栏 **Models** 面板配置本地或云端 STT / LLM 服务（本地 SenseVoice / `whisper.cpp` 一键安装脚本见 [macos-app/README.md](macos-app/README.md)）。

### 方式二：CLI 命令行（`cao` / `eopt`）

#### 1. 通过 npm 全局安装或源码构建

```bash
# 通过 npm 全局安装
npm install -g english-optimizer-cli

# 或从源码克隆并构建
git clone https://github.com/yanjiliang/umic.git
cd umic
npm install
npm run build
npm link
```

#### 2. 配置 AI 后端（本地 Ollama 或云端 API）

```bash
# 运行交互式配置向导（支持 Ollama 及 OpenAI / GLM / DeepSeek / Qwen / OpenRouter / Gemini / 自定义）
cao config --setup

# 或通过 Docker 快速启动本地 Ollama
chmod +x scripts/setup-ollama.sh
./scripts/setup-ollama.sh
```

#### 3. 开始使用

```bash
cao
# 或中性短命令
eopt
```

## 使用方法

### 单次命令、管道与剪贴板模式

无需进入交互界面，直接在终端一行命令完成翻译或润色：

```bash
# 直接传参（流式输出，润色英文时自动显示词级 Diff，并复制到剪贴板）
cao "这个需求今天能做完，明天提测"
cao -m pr "这里会有空指针问题，加个判空吧"
cao -m commit "修复登录过期没有跳转的问题"
cao -m slack "等我五分钟，刚拉下最新代码"
cao -m email "麻烦确认下周三上线时间"

# 多语气版本（Casual / Neutral / Formal）与中文改进要点讲解
cao -v "明天能上线吗"
cao -e "it's works very good"

# 剪贴板直通：读取剪贴板 -> 优化 -> 写回剪贴板
cao -x
cao --clip -m pr

# 本地语音输入：麦克风录音 -> 本地 Whisper 离线转写（内置程序员中英术语提示）-> 自动优化并复制
cao voice
cao --voice -m pr
cao voice --check                       # 检查本地录音器、Whisper 环境、热词与日志路径
cao voice --devices                     # 查看本机可用麦克风列表
cao voice --add-vocab "Strata,Qwen"     # 追加自定义项目/技术术语到 Whisper 初始提示词
cao voice --add-fix "原厂=远端"          # 添加转写后同音词纠错规则

# 运行日志与基于数据的持续优化
cao logs --stats                        # 查看耗时统计、语音转写速度与优化建议
cao logs --voice                        # 对照查看语音原始转写 -> 纠错后文本 -> 最终英文
cao logs --errors --since 7d            # 查看最近 7 天的错误日志

# 标准输入/输出管道（重定向或管道输出时自动进入纯文本模式）
echo "fix bug pls" | cao -m concise
pbpaste | cao --raw | pbcopy

# 单次临时覆盖提供商、模型或禁用复制/流式输出
cao -p api --model gpt-4o-mini "hello world"
cao --no-copy --no-stream "quick check"
```

### 即时模式（默认）

直接运行 CLI 进入交互模式（也可带 `-m <场景>` 直接进入指定预设），输入中文或英文后按空行回车即可流式翻译并优化：

```bash
cao
cao -m pr   # 直接进入 PR / Code Review 模式
```

**工作原理：**

1. 输入中文或英文内容，每行结束后按 Enter
2. 输入完成后，按 **Enter（空行）** 触发翻译/优化（提示词查找顺序：`./prompt.yaml` → `~/.english-optimizer/prompt.yaml` → `~/.english-optimizer/translation-prompt.txt`）
3. 查看中英文对照结果（润色英文时自动高亮词级 Diff），优化后的英文会自动复制到剪贴板
4. 输入带空行的多段落长文时，可用 `"""` 包裹段落块，或输入 `/edit` 调用 `$EDITOR` 编辑
5. 支持在交互模式直接使用 **Slash 快捷指令**：
   - `/voice [语言]`（别名 `/mic`）— 本地录音并用离线 Whisper（`whisper-cli` / `mlx_whisper` / `whisper`）转写后直接优化
   - `/m [模式]` — 查看或切换场景预设（`translate`、`slack`、`pr`、`commit`、`email`、`professional`、`concise`、`grammar`、`senior_developer` 或自定义提示词名）
   - `/v [文本]` — 一次生成 3 个语气版本（Casual / Neutral / Formal），输入 `/1`、`/2`、`/3` 复制对应版本
   - `/why` — 用简短中文讲解刚才为什么这样改更地道
   - `/shorter`、`/softer`、`/formal`、`/casual` — 基于上一条结果二次微调
   - `/star` — 收藏/取消收藏上一条结果到个人表达库
   - `/r` — 重新生成 · `/diff` — 查看词级 Diff · `/copy` — 重新复制 · `/edit` — 打开编辑器 · `/h [关键词]` — 历史检索 · `/q` — 退出

### 经典模式（可选）

如果你更喜欢先提交文本，再按快捷键在内置或自定义风格间切换：

```bash
cao --classic
# 或
npm start -- --classic
```

1. 输入文本（输入空行回车完成）
2. 按单个快捷键切换不同的优化风格（可在 `config.yaml` 的 `hotkeys` 中自定义）：
   - `p` - 专业语气
   - `c` - 简洁版本
   - `g` - 语法修正
   - `d` - 资深开发者风格
   - `r` - 重置为原始文本
   - `h` - 查看历史
   - `q` 或 `Ctrl+C` - 退出
   - 以及 `~/.english-optimizer/prompts.json` 中定义的自定义提示词快捷键（如 `a`、`f`）

### 批量优化文件（Markdown 安全分块）

自动保护 YAML Frontmatter、```` ``` ```` / `~~~` 代码块、HTML 注释与行内 `` `code` ``，长文档按段落自动分块避免截断：

```bash
# 预览行级 Diff，不写入文件
cao batch README.md --mode professional --dry-run

# 支持所有内置模式、translate 或自定义提示词名
cao batch docs/*.md --mode translate --suffix .en
cao batch notes.md --mode concise --in-place
cao batch guide.md --chunk-size 2000
```

### 历史记录与个人表达库

```bash
# 查看、搜索、按收藏或模式筛选
cao history
cao history -n 20
cao history --search "null check"
cao history --starred

# 收藏、复制、导出 Markdown/JSON 或清空
cao history --star 1
cao history --copy 1
cao history --starred --export phrasebook.md
cao history --clear --keep-starred   # 清空未收藏记录，保留个人表达库
```

### 管理提示词与自定义预设

```bash
# 查看或编辑当前生效的翻译提示词（直接输出原始 YAML 或文本）
cao prompt --show
cao prompt --show --raw > prompt.yaml
cao prompt --edit

# 完整的自定义提示词增删查管理（~/.english-optimizer/prompts.json）
cao prompts
cao prompts show Academic
cao prompts add                                      # 交互式引导添加
cao prompts add tweet -d "技术短推" -p "Rewrite as a concise tweet: {text}" -k t
cao prompts remove tweet
```

### 检查配置

```bash
# 显示当前配置（默认对 API 密钥脱敏）
cao config
cao config --show-secrets

# 运行交互式设置向导（密钥采用掩码输入，配置文件权限自动设为 0600）
cao config --setup

# 测试 API 配置（支持 -p/--provider 和 --model 临时覆盖）
cao test
```

测试命令将：

- 验证你的 API 配置是否有效
- 测试与 API 提供商的连接
- 运行简单的优化测试
- 如果出现问题，显示详细的错误消息

设置向导将引导你完成：

- 选择 AI 提供商（本地 Ollama 或云端 API）
- 配置 API 设置
- 设置首选项

## 配置

配置按以下优先级生效（从高到低）：

1. **命令行参数**（`-p / --provider`、`--model`）
2. **环境变量**（Shell 或 `.env` 文件中的 `CAO_*` 变量）
3. **配置文件**（`~/.english-optimizer/config.yaml` 或 `~/.english-optimizer/config.json`）
4. **内置默认值**

### 使用云端 API（OpenAI、GLM、DeepSeek 等）

默认情况下，CLI 使用本地 Ollama。要使用云端 API，你需要配置它们。

**快速设置：**

1. 复制示例环境文件：

```bash
cp .env.example .env
```

2. 使用你的 API 配置编辑 `.env`（建议使用 `CAO_` 前缀，避免与其他项目的 `.env` 冲突）：

```env
CAO_AI_PROVIDER=api
CAO_API_PROVIDER=openai  # 或 'glm'、'deepseek'、'qwen'、'moonshot'、'openrouter'、'gemini'、'custom'
CAO_API_KEY=your_api_key_here
CAO_API_BASE_URL=https://api.openai.com/v1
CAO_API_MODEL=gpt-4o-mini
```

详细的 API 配置说明，请参见 [API_SETUP.md](API_SETUP.md)

### 环境变量

可以将 `.env` 放在 `~/.english-optimizer/.env`（推荐）或当前目录。当前目录的 `./.env` 仅读取带 `CAO_` 前缀的变量，避免被其他项目的 `API_KEY` 覆盖；`~/.english-optimizer/.env` 与 Shell 环境变量同时兼容不带前缀的旧变量名。

复制 `.env.example` 到 `~/.english-optimizer/.env`：

```bash
cp .env.example ~/.english-optimizer/.env
```

编辑 `.env`（完整项包括本地语音与运行日志见 `.env.example`）：

```env
# AI 提供商：本地使用 'ollama'，云端使用 'api'
CAO_AI_PROVIDER=ollama

# Ollama 配置（本地）
CAO_OLLAMA_BASE_URL=http://localhost:11434
CAO_OLLAMA_MODEL=llama3.2:3b

# API 配置（云端 - OpenAI / GLM / DeepSeek / OpenRouter / Gemini / custom）
# CAO_AI_PROVIDER=api
# CAO_API_PROVIDER=openai
# CAO_API_KEY=your_api_key_here
# CAO_API_BASE_URL=https://api.openai.com/v1
# CAO_API_MODEL=gpt-4o-mini

# 本地语音输入与运行日志（可选）
# CAO_VOICE_ENGINE=auto
# CAO_VOICE_MODEL=turbo
# CAO_VOICE_VOCABULARY=Strata,Qwen,TypeScript
# CAO_ENABLE_LOGGING=true
```

### 配置文件

配置文件可以是 YAML 或 JSON 格式，会自动创建在 `~/.english-optimizer/config.yaml`（或 `config.json`，与 **UMic macOS 桌面端** 共享）：

```yaml
ai:
  provider: 'ollama'
  ollama:
    baseUrl: 'http://localhost:11434'
    model: 'llama3.2:3b'
  api:
    provider: 'openai'
    apiKey: ''
    baseUrl: 'https://api.openai.com/v1'
    model: 'gpt-4o-mini'

hotkeys:
  professional: 'p'
  concise: 'c'
  grammar: 'g'
  senior_developer: 'd'
  reset: 'r'
  history: 'h'
  quit: 'q'

features:
  enableHistory: true
  historyPath: ~/.english-optimizer/history.json
  enableCustomPrompts: true
  customPromptsPath: ~/.english-optimizer/prompts.json
  useYAMLPrompt: true

voice:
  engine: 'auto' # 'auto' | 'whisper-cli' | 'mlx_whisper' | 'whisper'
  recorder: 'auto' # 'auto' | 'ffmpeg' | 'sox'
  model: 'turbo'
  language: 'auto'
  maxDurationSeconds: 120
  asrContextHint: true

logging:
  enabled: true
  logPath: ~/.english-optimizer/logs/runtime.jsonl
  maxSizeMb: 10
```

## 自定义提示词

你可以在 `~/.english-optimizer/prompts.json` 创建自定义优化提示词：

```json
[
  {
    "name": "Academic",
    "description": "以适合研究论文的学术风格重写",
    "prompt": "请以学术风格重写以下文本...",
    "hotkey": "a"
  },
  {
    "name": "Friendly",
    "description": "使文本更加友好和随意",
    "prompt": "请重写以下文本使其听起来更友好...",
    "hotkey": "f"
  }
]
```

## Docker 命令

```bash
# 启动 Ollama
docker-compose up -d

# 停止 Ollama
docker-compose down

# 查看日志
docker-compose logs -f ollama

# 重启 Ollama
docker-compose restart
```

## 生产部署

使用云端 API 而不是本地 Ollama：

1. 更新你的 `.env` 文件：

   ```env
   CAO_AI_PROVIDER=api
   CAO_API_PROVIDER=openai  # 或 'glm' 用于智谱 AI
   CAO_API_KEY=your_actual_api_key
   CAO_API_MODEL=gpt-4o  # 或你喜欢的模型
   ```

2. CLI 将自动使用云端 API

## 开发

```bash
# CLI 开发与检查
npm run watch
npm run dev
npm run lint
npm run format:check
npm test
npm run build

# UMic macOS 桌面端（macOS 13+ / Xcode Command Line Tools）
cd macos-app
swift test
./scripts/build-app.sh --install
./scripts/package-release.sh --version 0.1.0 --arch universal
```

## 项目结构

```
umic/
├── macos-app/                    # UMic 原生 SwiftUI macOS 菜单栏应用
│   ├── Package.swift             # SwiftPM 配置（UMicCore + UMic + UMicTests）
│   ├── Info.plist                # 应用元信息与权限声明
│   ├── Resources/                # 应用图标资源（AppIcon-Wave.icns）
│   ├── Sources/
│   │   ├── UMic/main.swift       # 应用入口
│   │   └── UMicCore/             # 全局热键、音频前处理、可插拔 STT/LLM、悬浮 HUD、自动粘贴
│   ├── Tests/UMicTests/          # Swift 单元测试
│   └── scripts/                  # build-app.sh、package-release.sh、setup-sensevoice.sh、setup-whisper-cpp.sh
├── docs/                         # https://umic.io 官网与下载页（GitHub Pages）
├── src/
│   ├── index.ts                  # CLI 入口点（cao / eopt）
│   ├── core/
│   │   ├── instant-editor.ts     # 默认即时交互 REPL（支持斜杠命令）
│   │   ├── oneshot.ts            # 单次命令、标准输入管道与剪贴板执行器
│   │   ├── editor.ts             # 经典快捷键交互编辑器
│   │   ├── optimizer.ts          # 优化编排
│   │   ├── batch.ts              # 批量文件优化（支持 --dry-run）
│   │   └── markdown-chunker.ts   # Markdown 代码/Frontmatter 保护与分块器
│   ├── ai/
│   │   ├── provider.ts           # AI 提供商工厂
│   │   ├── ollama.ts             # Ollama 集成（NDJSON 流式）
│   │   ├── api-provider.ts       # OpenAI 兼容提供商（SSE 流式）
│   │   └── stream-utils.ts       # SSE 与 NDJSON 流解析器
│   ├── voice/
│   │   ├── recorder.ts           # 本地麦克风录音（ffmpeg / sox）
│   │   ├── transcriber.ts        # 离线 Whisper CLI 转写与后置同音词纠错
│   │   └── index.ts              # CLI 语音流水线与环境检查
│   ├── logging/
│   │   ├── runtime-logger.ts     # 共享 JSONL 运行日志与轮转
│   │   └── commands.ts           # `cao logs` 统计、语音与错误分析命令
│   ├── prompts/
│   │   ├── templates.ts          # 内置场景模板（slack/pr/commit/email/...）
│   │   ├── resolver.ts           # 统一模式与提示词解析器
│   │   ├── structured.ts         # 多版本与解释提示词构建与解析
│   │   ├── yaml-prompt.ts        # 项目/全局 prompt.yaml 加载器
│   │   ├── translation-prompt.ts # translation-prompt.txt 加载器
│   │   ├── custom.ts             # 自定义提示词存储（prompts.json）
│   │   └── commands.ts           # CLI prompts 增删查命令处理器
│   ├── config/
│   │   ├── config.ts             # 配置加载、CAO_* 隔离与密钥脱敏
│   │   ├── wizard.ts             # 交互式配置向导
│   │   └── test.ts               # API 连通性与鉴权诊断
│   ├── history/
│   │   ├── logger.ts             # 历史记录与个人收藏表达库
│   │   └── commands.ts           # CLI history 检索/收藏/导出/清空处理器
│   └── utils/
│       ├── display.ts            # 输出排版、词级/行级 Diff 与截断工具
│       └── spinner.ts            # 轻量级 TTY 感知加载动画
├── .github/workflows/            # CI、GitHub Pages（umic.io）与 macOS Universal 自动发版工作流
├── docker-compose.yml            # Ollama Docker 设置
├── scripts/
│   ├── bump-version.js           # 版本升级辅助脚本（同步 lockfile）
│   └── setup-ollama.sh           # Ollama 初始化脚本
├── CHANGELOG.md                  # 版本更新日志
└── package.json
```

## 故障排除

### Ollama 连接失败

```bash
# 检查 Ollama 是否运行
docker-compose ps

# 重启 Ollama
docker-compose restart

# 检查 Ollama 日志
docker-compose logs ollama
```

### 未找到模型

```bash
# 手动拉取模型
docker exec -it english-optimizer-ollama ollama pull llama3.2:3b
```

### API 密钥问题

确保你的 `.env` 文件有正确的 API 密钥，且 API 提供商 URL 准确。

## 许可证

MIT

## 贡献

欢迎贡献！请随时提交 Pull Request。

## 请作者喝杯咖啡

如果这个项目帮你提升了日常英文沟通效率，欢迎微信扫码请作者喝杯咖啡：

<p>
  <img src="docs/assets/wechat-tip.png" alt="微信赞赏码" width="220" />
</p>

## 作者

为世界各地的非英语母语者用 ❤️ 创建。
