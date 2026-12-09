# 云端 API 配置指南（UMic macOS 桌面端 & CLI）

本指南同时适用于 **UMic macOS 菜单栏应用** 与 **`cao` / `eopt` CLI**。两者共享 `~/.english-optimizer/config.json`（或 `config.yaml`）；使用 UMic 时也可以直接在菜单栏 **Models** 面板里可视填写 LLM 与云端 HTTP STT（`/audio/transcriptions`）配置并即时保存。

## 方法1: 使用配置文件

也可以运行 `cao config --setup` 通过交互式向导生成，或在用户目录手动编辑配置文件：

```bash
# 创建配置目录
mkdir -p ~/.english-optimizer

# 创建或编辑配置文件
code ~/.english-optimizer/config.yaml
# 或者使用其他编辑器
```

### OpenAI 配置

```yaml
ai:
  provider: 'api'
  api:
    provider: 'openai'
    apiKey: 'sk-your-openai-api-key-here'
    baseUrl: 'https://api.openai.com/v1'
    model: 'gpt-4o-mini' # 或 'gpt-4o'
```

### GLM (智谱AI) 配置

```yaml
ai:
  provider: 'api'
  api:
    provider: 'glm'
    apiKey: 'your-glm-api-key-here'
    baseUrl: 'https://open.bigmodel.cn/api/paas/v4'
    model: 'glm-4-flash' # 或 'glm-4'
```

### DeepSeek 配置

```yaml
ai:
  provider: 'api'
  api:
    provider: 'deepseek'
    apiKey: 'your-deepseek-api-key-here'
    baseUrl: 'https://api.deepseek.com/v1'
    model: 'deepseek-chat'
```

### OpenRouter 配置（一个 Key 使用 Claude / GPT / Gemini）

```yaml
ai:
  provider: 'api'
  api:
    provider: 'openrouter'
    apiKey: 'sk-or-your-openrouter-key-here'
    baseUrl: 'https://openrouter.ai/api/v1'
    model: 'anthropic/claude-sonnet-4'
```

### Google Gemini 配置（OpenAI 兼容接口）

```yaml
ai:
  provider: 'api'
  api:
    provider: 'gemini'
    apiKey: 'your-gemini-api-key-here'
    baseUrl: 'https://generativelanguage.googleapis.com/v1beta/openai'
    model: 'gemini-2.5-flash'
```

### 其他兼容 OpenAI 格式的中转站 / 本地服务（Strata、vLLM、LM Studio 等）

如果服务使用标准 OpenAI `/v1/chat/completions` 格式：

```yaml
ai:
  provider: 'api'
  api:
    provider: 'custom'
    apiKey: 'your-api-key-here'
    baseUrl: 'https://your-api-endpoint.com/v1'
    model: 'your-model-name'
```

## 方法2: 使用环境变量

在 `~/.english-optimizer/.env` 或当前目录创建 `.env` 文件（当前目录仅读取 `CAO_` 前缀变量，避免与其他项目冲突）：

```bash
cp .env.example ~/.english-optimizer/.env
code ~/.english-optimizer/.env
```

### OpenAI 环境变量

```env
CAO_AI_PROVIDER=api
CAO_API_PROVIDER=openai
CAO_API_KEY=sk-your-openai-api-key-here
CAO_API_BASE_URL=https://api.openai.com/v1
CAO_API_MODEL=gpt-4o
```

### GLM 环境变量

```env
CAO_AI_PROVIDER=api
CAO_API_PROVIDER=glm
CAO_API_KEY=your-glm-api-key-here
CAO_API_BASE_URL=https://open.bigmodel.cn/api/paas/v4
CAO_API_MODEL=glm-4
```

### DeepSeek 环境变量

```env
CAO_AI_PROVIDER=api
CAO_API_PROVIDER=deepseek
CAO_API_KEY=your-deepseek-api-key-here
CAO_API_BASE_URL=https://api.deepseek.com/v1
CAO_API_MODEL=deepseek-chat
```

## 常用大模型API配置

### OpenAI (GPT系列)

- API Key: https://platform.openai.com/api-keys
- Base URL: `https://api.openai.com/v1`
- Models: `gpt-4o`, `gpt-4o-mini`, `gpt-3.5-turbo`

### GLM-4 (智谱AI)

- API Key: https://open.bigmodel.cn/usercenter/apikeys
- Base URL: `https://open.bigmodel.cn/api/paas/v4`
- Models: `glm-4`, `glm-4-flash`, `glm-3-turbo`

### DeepSeek

- API Key: https://platform.deepseek.com/
- Base URL: `https://api.deepseek.com/v1`
- Models: `deepseek-chat`, `deepseek-coder`

### 阿里通义千问

- API Key: https://dashscope.console.aliyun.com/
- Base URL: `https://dashscope.aliyuncs.com/compatible-mode/v1`
- Models: `qwen-turbo`, `qwen-plus`, `qwen-max`

### 月之暗面 (Moonshot/Kimi)

- API Key: https://platform.moonshot.cn/
- Base URL: `https://api.moonshot.cn/v1`
- Models: `moonshot-v1-8k`, `moonshot-v1-32k`, `moonshot-v1-128k`

## 验证配置

配置完成后，测试连通性与鉴权是否正常：

```bash
# 检查配置（API Key 默认脱敏）
cao config

# 运行 API 连通性与优化测试
cao test

# 启动 CLI 测试
cao
```

## 切换回本地LLM

如果想切回本地Ollama：

```yaml
ai:
  provider: 'ollama'
  ollama:
    baseUrl: 'http://localhost:11434'
    model: 'llama3.2:3b'
```

或者使用环境变量：

```env
CAO_AI_PROVIDER=ollama
CAO_OLLAMA_BASE_URL=http://localhost:11434
CAO_OLLAMA_MODEL=llama3.2:3b
```
