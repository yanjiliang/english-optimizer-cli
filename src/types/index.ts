export enum OptimizationMode {
  PROFESSIONAL = 'professional',
  CONCISE = 'concise',
  GRAMMAR = 'grammar',
  SENIOR_DEVELOPER = 'senior_developer',
  SLACK = 'slack',
  PR = 'pr',
  COMMIT = 'commit',
  EMAIL = 'email',
}

export const API_PROVIDERS = [
  'openai',
  'glm',
  'deepseek',
  'qwen',
  'moonshot',
  'openrouter',
  'gemini',
  'custom',
] as const;
export type ApiProviderName = (typeof API_PROVIDERS)[number];

export const VOICE_ENGINES = ['auto', 'whisper-cli', 'mlx_whisper', 'whisper'] as const;
export type VoiceEngineName = (typeof VOICE_ENGINES)[number];

export const VOICE_RECORDERS = ['auto', 'ffmpeg', 'sox'] as const;
export type VoiceRecorderName = (typeof VOICE_RECORDERS)[number];

export interface VoiceConfig {
  /** Local Whisper CLI engine ('auto' prefers whisper-cli > mlx_whisper > whisper) */
  engine: VoiceEngineName;
  /** Local audio recorder ('auto' prefers ffmpeg > sox/rec) */
  recorder: VoiceRecorderName;
  /** Whisper model name (e.g. 'turbo', 'small', 'base') or path to a local ggml model */
  model: string;
  /** Language hint: 'auto' for auto-detection, or ISO code like 'zh', 'en' */
  language: string;
  /** Optional audio input device override (e.g. ':default', ':1', 'default') */
  device?: string;
  /** Optional explicit ggml model file path (used by whisper-cli) */
  modelPath?: string;
  /** Maximum single recording duration in seconds */
  maxDurationSeconds: number;
  /**
   * Optional Whisper initial prompt override.
   * Leave undefined to use the built-in developer ZH/EN prompt; set to "" to disable.
   */
  initialPrompt?: string;
  /** Extra engineering / project terms appended to Whisper's initial prompt */
  vocabulary?: string[];
  /** Post-transcription homophone/term replacement rules applied before LLM optimization */
  replacements?: Record<string, string>;
  /** Inform the LLM when input originated from voice ASR so it can recover homophone slips */
  asrContextHint: boolean;
}

export interface LoggingConfig {
  /** Enable structured JSONL runtime logging for performance & accuracy tuning */
  enabled: boolean;
  /** Path to the runtime JSONL log file */
  logPath: string;
  /** Rotate the log file once it exceeds this size in megabytes */
  maxSizeMb: number;
}

export type InputSource = 'voice' | 'arg' | 'clip' | 'stdin' | 'repl' | 'editor' | 'batch';

export type RuntimeLogEventType =
  | 'voice_capture'
  | 'optimize'
  | 'variants'
  | 'explain'
  | 'refine'
  | 'batch_file'
  | 'error';

export interface RuntimeLogVoiceData {
  recorder: string;
  engine: string;
  model: string;
  language: string;
  detectedLanguage?: string;
  device?: string;
  recordingMs: number;
  transcribeMs: number;
  audioBytes?: number;
  initialPromptUsed: boolean;
  vocabularyCount: number;
  rawTranscript?: string;
  transcript?: string;
  replacementsApplied?: Array<{ from: string; to: string }>;
}

export interface RuntimeLogEntry {
  ts: string;
  id: string;
  runId?: string;
  level: 'info' | 'warn' | 'error';
  event: RuntimeLogEventType;
  status: 'ok' | 'cancelled' | 'empty' | 'error';
  inputSource?: InputSource;
  mode?: string;
  provider?: string;
  model?: string;
  durationMs?: number;
  voice?: RuntimeLogVoiceData;
  input?: string;
  output?: string;
  inputChars?: number;
  outputChars?: number;
  streamed?: boolean;
  copied?: boolean;
  asrContextHintUsed?: boolean;
  historyId?: string;
  error?: string;
  meta?: Record<string, string | number | boolean>;
}

export interface GenerateOptions {
  /** Called incrementally with text chunks when streaming is enabled. */
  onToken?: (token: string) => void;
  /** Optional system instructions separated from the user input message. */
  systemPrompt?: string;
}

export interface PromptMessages {
  systemPrompt: string;
  userPrompt: string;
}

export interface TextVariant {
  tone: string;
  label: string;
  text: string;
}

export interface ExplainResult {
  optimized: string;
  explanation: string;
}

export interface CliConfigOverrides {
  provider?: 'ollama' | 'api';
  model?: string;
}

export interface AIProvider {
  /** Human-readable provider name, e.g. "ollama" or "openai" */
  readonly name: string;
  /** Model identifier used for requests */
  readonly model: string;
  optimize(text: string, mode: OptimizationMode, options?: GenerateOptions): Promise<string>;
  generateWithPrompt(prompt: string, options?: GenerateOptions): Promise<string>;
  isAvailable(): Promise<boolean>;
}

export interface OptimizationResult {
  original: string;
  optimized: string;
  /**
   * An OptimizationMode value, or a free-form label for prompt-driven runs
   * (e.g. "translate", "custom:Academic").
   */
  mode: string;
  timestamp: Date;
  provider: string;
  model: string;
  /** Set when history logging is enabled and the entry was persisted. */
  historyId?: string;
}

export interface HistoryEntry extends OptimizationResult {
  id: string;
  starred?: boolean;
}

export interface Config {
  ai: {
    provider: 'ollama' | 'api';
    ollama?: {
      baseUrl: string;
      model: string;
    };
    api?: {
      provider: ApiProviderName;
      apiKey: string;
      baseUrl: string;
      model: string;
    };
  };
  hotkeys: {
    [mode: string]: string;
  };
  features: {
    enableHistory: boolean;
    historyPath: string;
    enableCustomPrompts: boolean;
    customPromptsPath: string;
    useYAMLPrompt: boolean;
  };
  voice: VoiceConfig;
  logging: LoggingConfig;
}

export interface CustomPrompt {
  name: string;
  description: string;
  prompt: string;
  hotkey?: string;
}

export interface PromptTemplate {
  name: string;
  description: string;
  template: (text: string) => string;
}

/** All sections are optional; missing sections are simply omitted from the prompt. */
export interface YAMLPromptConfig {
  role?: {
    name?: string;
    description?: string;
  };
  goals?: string[];
  user_profile?: {
    background?: string;
    native_language?: string;
    learning_goal?: string;
  };
  instructions?: string[];
  output_format?: {
    style?: string;
    structure?: string[];
  };
  examples?: Array<{
    input: string;
    output: string;
  }>;
  constraints?: string[];
}
