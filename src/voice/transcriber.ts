import { existsSync, mkdtempSync, readFileSync, rmSync } from 'fs';
import { basename, extname, join } from 'path';
import { homedir, tmpdir } from 'os';
import { spawn, spawnSync } from 'child_process';
import { expandHome } from '../config/config';
import { VoiceConfig } from '../types';
import { commandExists } from './recorder';

export type ResolvedLocalEngine = 'whisper-cli' | 'mlx_whisper' | 'whisper';

export interface ResolvedEngineInfo {
  engine: ResolvedLocalEngine;
  model: string;
  modelPath?: string;
}

export interface TranscribeCommandSpec {
  command: string;
  args: string[];
  outputFile: string;
}

export interface TranscriberDeps {
  platform?: NodeJS.Platform;
  homeDir?: string;
  existsSyncFn?: (path: string) => boolean;
  spawnSyncFn?: typeof spawnSync;
  spawnFn?: typeof spawn;
  commandExistsFn?: (cmd: string) => boolean;
}

export interface TranscribeAudioOptions {
  /** Pre-resolved engine info to avoid double probing. */
  resolvedEngine?: ResolvedEngineInfo;
  /** Optional status callback (e.g., to update a spinner during first-run model download). */
  onStatus?: (message: string) => void;
  deps?: TranscriberDeps;
}

export interface TranscriptReplacementHit {
  from: string;
  to: string;
}

export interface TranscribeAudioResult {
  text: string;
  /** Cleaned Whisper output before user-configured post-transcription replacements. */
  rawText?: string;
  replacementsApplied?: TranscriptReplacementHit[];
  detectedLanguage?: string;
  initialPromptUsed?: boolean;
  engine: ResolvedLocalEngine;
  model: string;
  durationMs: number;
}

/**
 * Default Simplified Chinese + English developer initial prompt for Whisper.
 * Written as natural mixed-language domain text (not imperative instructions),
 * steering Whisper toward Simplified Chinese + accurate engineering terms.
 */
export const DEFAULT_VOICE_INITIAL_PROMPT =
  '以下是软件工程师的日常中英文技术沟通，使用简体中文并保留常见英文术语：Git, PR, Pull Request, commit, push, pull, merge, rebase, cherry-pick, remote, origin, branch, main, dev, release, hotfix, diff, stash, CI/CD, API, SDK, CLI, UI, UX, Bug, Issue, QA, Code Review, TypeScript, JavaScript, React, Node.js, Python, Docker, Kubernetes, SQL, JSON, YAML, REST, GraphQL, webhook, OAuth, token, cache, async, hook, useEffect, null check, refactor, deploy, staging, production。';

const MLX_MODEL_ALIASES: Record<string, string> = {
  tiny: 'mlx-community/whisper-tiny-mlx',
  base: 'mlx-community/whisper-base-mlx',
  small: 'mlx-community/whisper-small-mlx',
  medium: 'mlx-community/whisper-medium-mlx',
  large: 'mlx-community/whisper-large-v3-mlx',
  'large-v3': 'mlx-community/whisper-large-v3-mlx',
  turbo: 'mlx-community/whisper-large-v3-turbo',
  'large-v3-turbo': 'mlx-community/whisper-large-v3-turbo',
};

const BLANK_AUDIO_PATTERN =
  /^\s*(?:\[\s*(?:BLANK_AUDIO|SILENCE|NO_SPEECH)\s*\]|\(\s*(?:silence|blank audio|no speech)\s*\))\s*$/i;

const CJK_CHAR_END = /[　-〿㐀-鿿豈-﫿＀-￯]$/;
const CJK_CHAR_START = /^[㐀-鿿豈-﫿]/;
const ASCII_WORD_KEY = /^[A-Za-z0-9_.-]+$/;
const MODEL_DOWNLOAD_PATTERN = /(?:download|fetching|\b\d+(?:\.\d+)?\s*[KMGT]?i?B\/s\b)/i;

function escapeRegExp(value: string): string {
  return value.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

/**
 * Build the effective Whisper initial prompt from `voice.initialPrompt` and `voice.vocabulary`.
 * - `initialPrompt === undefined` uses `DEFAULT_VOICE_INITIAL_PROMPT`
 * - `initialPrompt === ""` disables the built-in default prompt
 * - `vocabulary` terms are deduplicated and appended so personal/team jargon is recognized cleanly
 */
export function buildInitialPrompt(
  config: Pick<VoiceConfig, 'initialPrompt' | 'vocabulary'>
): string | undefined {
  const basePrompt =
    config.initialPrompt === undefined ? DEFAULT_VOICE_INITIAL_PROMPT : config.initialPrompt.trim();

  const seen = new Set<string>();
  const vocab: string[] = [];
  for (const rawTerm of config.vocabulary ?? []) {
    const term = rawTerm.trim();
    if (!term) {
      continue;
    }
    const key = term.toLowerCase();
    if (!seen.has(key)) {
      seen.add(key);
      vocab.push(term);
    }
  }

  if (basePrompt && vocab.length > 0) {
    const separator = /[。！？.!?]$/.test(basePrompt) ? ' ' : '。';
    return `${basePrompt}${separator}补充术语：${vocab.join(', ')}。`;
  }
  if (basePrompt) {
    return basePrompt;
  }
  if (vocab.length > 0) {
    return `常用术语：${vocab.join(', ')}。`;
  }
  return undefined;
}

/**
 * Apply deterministic post-transcription homophone / term replacements.
 * Longest keys match first; pure ASCII word keys use word-boundary matching (case-insensitive)
 * so short acronyms like "pr" never corrupt words like "production".
 */
export function applyTranscriptReplacements(
  text: string,
  replacements?: Record<string, string>
): { text: string; applied: TranscriptReplacementHit[] } {
  if (!text || !replacements) {
    return { text, applied: [] };
  }

  const rules = Object.entries(replacements)
    .map(([from, to]) => [from.trim(), to] as const)
    .filter(([from]) => from.length > 0)
    .sort((a, b) => b[0].length - a[0].length);

  if (rules.length === 0) {
    return { text, applied: [] };
  }

  let current = text;
  const applied: TranscriptReplacementHit[] = [];

  for (const [from, to] of rules) {
    const escaped = escapeRegExp(from);
    const regex = ASCII_WORD_KEY.test(from)
      ? new RegExp(`(?<![A-Za-z0-9_])${escaped}(?![A-Za-z0-9_])`, 'gi')
      : new RegExp(escaped, 'g');

    if (regex.test(current)) {
      regex.lastIndex = 0;
      const next = current.replace(regex, () => to);
      if (next !== current) {
        current = next;
        applied.push({ from, to });
      }
    }
  }

  return { text: current, applied };
}

/** Extract auto-detected language from Whisper / whisper-cli stdout/stderr when present. */
export function extractDetectedLanguage(output: string): string | undefined {
  const match =
    /Detected language:\s*([A-Za-z][A-Za-z0-9_-]*)/i.exec(output) ??
    /auto-detected language:\s*([A-Za-z][A-Za-z0-9_-]*)/i.exec(output);
  return match?.[1];
}

/** Map short Whisper model names (e.g. "small", "turbo") to MLX Community HuggingFace repo IDs. */
export function resolveMlxWhisperModel(
  model: string,
  existsFn: (path: string) => boolean = existsSync
): string {
  const trimmed = model.trim();
  if (trimmed.includes('/') || existsFn(expandHome(trimmed))) {
    return trimmed;
  }
  return MLX_MODEL_ALIASES[trimmed.toLowerCase()] ?? `mlx-community/whisper-${trimmed}-mlx`;
}

/** Search standard local directories for a whisper.cpp ggml `.bin` model file. */
export function resolveWhisperCppModelPath(
  config: Pick<VoiceConfig, 'model' | 'modelPath'>,
  deps: Pick<TranscriberDeps, 'homeDir' | 'existsSyncFn'> = {}
): string | undefined {
  const existsFn = deps.existsSyncFn ?? existsSync;
  const home = deps.homeDir ?? homedir();

  if (config.modelPath?.trim()) {
    const expanded = expandHome(config.modelPath.trim());
    if (existsFn(expanded)) {
      return expanded;
    }
    throw new Error(`Configured voice.modelPath does not exist: ${expanded}`);
  }

  const rawModel = config.model.trim();
  const expandedModel = expandHome(rawModel);
  if ((rawModel.includes('/') || rawModel.endsWith('.bin')) && existsFn(expandedModel)) {
    return expandedModel;
  }

  const candidateNames = Array.from(
    new Set([
      `ggml-${rawModel}.bin`,
      ...(rawModel === 'turbo' ? ['ggml-large-v3-turbo.bin'] : []),
      `${rawModel}.bin`,
      rawModel,
    ])
  );

  const searchDirs = [
    join(home, '.english-optimizer', 'models'),
    join(home, '.cache', 'whisper'),
    join(home, '.cache', 'whisper.cpp'),
    '/opt/homebrew/share/whisper-cpp',
    '/usr/local/share/whisper-cpp',
  ];

  for (const dir of searchDirs) {
    for (const fileName of candidateNames) {
      const candidate = join(dir, fileName);
      if (existsFn(candidate)) {
        return candidate;
      }
    }
  }

  return undefined;
}

function getEngineInstallHint(platform: NodeJS.Platform): string {
  if (platform === 'darwin') {
    return 'Install a local Whisper CLI: brew install openai-whisper (or brew install whisper-cpp)';
  }
  return 'Install a local Whisper CLI: pip install openai-whisper (or build whisper.cpp)';
}

function getWhisperCppModelHint(model: string): string {
  const fileName = model === 'turbo' ? 'ggml-large-v3-turbo.bin' : `ggml-${model}.bin`;
  return (
    `whisper-cli is installed, but no ggml model file was found for "${model}". ` +
    `Download ${fileName} into ~/.english-optimizer/models/ or set voice.modelPath in ~/.english-optimizer/config.json.`
  );
}

/** Detect which local Whisper CLI engine to run based on configuration and installed binaries. */
export function detectLocalEngine(
  config: Pick<VoiceConfig, 'engine' | 'model' | 'modelPath'>,
  deps: TranscriberDeps = {}
): ResolvedEngineInfo {
  const platform = deps.platform ?? process.platform;
  const spawnSyncFn = deps.spawnSyncFn ?? spawnSync;
  const hasCmd =
    deps.commandExistsFn ?? ((cmd: string) => commandExists(cmd, platform, spawnSyncFn));

  if (config.engine === 'whisper-cli') {
    if (!hasCmd('whisper-cli')) {
      throw new Error(
        `Local STT engine "whisper-cli" not found. ${
          platform === 'darwin'
            ? 'Install via Homebrew: brew install whisper-cpp'
            : getEngineInstallHint(platform)
        }`
      );
    }
    const modelPath = resolveWhisperCppModelPath(config, deps);
    if (!modelPath) {
      throw new Error(getWhisperCppModelHint(config.model));
    }
    return { engine: 'whisper-cli', model: basename(modelPath), modelPath };
  }

  if (config.engine === 'mlx_whisper') {
    if (!hasCmd('mlx_whisper')) {
      throw new Error(
        'Local STT engine "mlx_whisper" not found. Install via: pip install mlx-whisper'
      );
    }
    return {
      engine: 'mlx_whisper',
      model: resolveMlxWhisperModel(config.model, deps.existsSyncFn),
    };
  }

  if (config.engine === 'whisper') {
    if (!hasCmd('whisper')) {
      throw new Error(`Local STT engine "whisper" not found. ${getEngineInstallHint(platform)}`);
    }
    return { engine: 'whisper', model: config.model.trim() };
  }

  // 'auto': prefer whisper-cli (with available model) > mlx_whisper > whisper
  const hasWhisperCli = hasCmd('whisper-cli');
  if (hasWhisperCli) {
    const modelPath = resolveWhisperCppModelPath(config, deps);
    if (modelPath) {
      return { engine: 'whisper-cli', model: basename(modelPath), modelPath };
    }
  }

  if (hasCmd('mlx_whisper')) {
    return {
      engine: 'mlx_whisper',
      model: resolveMlxWhisperModel(config.model, deps.existsSyncFn),
    };
  }

  if (hasCmd('whisper')) {
    return { engine: 'whisper', model: config.model.trim() };
  }

  if (hasWhisperCli) {
    throw new Error(getWhisperCppModelHint(config.model));
  }

  throw new Error(
    `No local Whisper engine found (checked: whisper-cli, mlx_whisper, whisper). ${getEngineInstallHint(platform)}`
  );
}

/** Build the local Whisper CLI command, arguments, and expected output `.txt` file path. */
export function buildTranscribeCommand(
  resolved: ResolvedEngineInfo,
  audioPath: string,
  outputDir: string,
  language: string = 'auto',
  initialPrompt?: string
): TranscribeCommandSpec {
  const lang = language.trim() || 'auto';
  const prompt = initialPrompt?.trim();
  const baseName = basename(audioPath, extname(audioPath));

  if (resolved.engine === 'whisper-cli') {
    const prefix = join(outputDir, 'transcript');
    const args = [
      '-m',
      resolved.modelPath!,
      '-f',
      audioPath,
      '-nt',
      '-otxt',
      '-of',
      prefix,
      '-l',
      lang,
    ];
    if (prompt) {
      args.push('--prompt', prompt);
    }
    return {
      command: 'whisper-cli',
      args,
      outputFile: `${prefix}.txt`,
    };
  }

  if (resolved.engine === 'mlx_whisper') {
    const args = [
      audioPath,
      '--model',
      resolved.model,
      '--output-dir',
      outputDir,
      '--output-format',
      'txt',
      '--condition-on-previous-text',
      'False',
    ];
    if (lang !== 'auto') {
      args.push('--language', lang);
    }
    if (prompt) {
      args.push('--initial-prompt', prompt);
    }
    return {
      command: 'mlx_whisper',
      args,
      outputFile: join(outputDir, `${baseName}.txt`),
    };
  }

  const args = [
    audioPath,
    '--model',
    resolved.model,
    '--output_dir',
    outputDir,
    '--output_format',
    'txt',
    '--verbose',
    'False',
    '--fp16',
    'False',
    '--condition_on_previous_text',
    'False',
  ];
  if (lang !== 'auto') {
    args.push('--language', lang);
  }
  if (prompt) {
    args.push('--initial_prompt', prompt, '--carry_initial_prompt', 'True');
  }
  return {
    command: 'whisper',
    args,
    outputFile: join(outputDir, `${baseName}.txt`),
  };
}

/** Normalize raw Whisper transcript text and drop blank-audio placeholder markers. */
export function cleanTranscript(raw: string): string {
  const lines = raw
    .split(/\r?\n/)
    .map((line) => line.trim())
    .filter((line) => line.length > 0 && !BLANK_AUDIO_PATTERN.test(line));

  if (lines.length === 0) {
    return '';
  }

  let result = lines[0];
  for (let i = 1; i < lines.length; i++) {
    const next = lines[i];
    const joiner = CJK_CHAR_END.test(result) && CJK_CHAR_START.test(next) ? '' : ' ';
    result += joiner + next;
  }

  return result.trim();
}

/** Transcribe a local WAV file using the resolved local Whisper CLI engine. */
export async function transcribeAudio(
  audioPath: string,
  config: VoiceConfig,
  options: TranscribeAudioOptions = {}
): Promise<TranscribeAudioResult> {
  const deps = options.deps ?? {};
  const spawnFn = deps.spawnFn ?? spawn;
  const resolved = options.resolvedEngine ?? detectLocalEngine(config, deps);
  const outputDir = mkdtempSync(join(tmpdir(), 'cao-stt-'));
  const startedAt = Date.now();

  try {
    const initialPrompt = buildInitialPrompt(config);
    const spec = buildTranscribeCommand(
      resolved,
      audioPath,
      outputDir,
      config.language,
      initialPrompt
    );
    const child = spawnFn(spec.command, spec.args, {
      cwd: outputDir,
      stdio: ['ignore', 'pipe', 'pipe'],
    });

    let stdoutOutput = '';
    let stderrOutput = '';
    let notifiedDownload = false;

    child.stdout?.on('data', (chunk: Buffer | string) => {
      stdoutOutput += typeof chunk === 'string' ? chunk : chunk.toString('utf-8');
    });
    child.stderr?.on('data', (chunk: Buffer | string) => {
      const text = typeof chunk === 'string' ? chunk : chunk.toString('utf-8');
      stderrOutput += text;
      if (
        !notifiedDownload &&
        !/frames\/s/i.test(text) &&
        MODEL_DOWNLOAD_PATTERN.test(text) &&
        options.onStatus
      ) {
        notifiedDownload = true;
        options.onStatus(`Downloading Whisper model "${resolved.model}" (first run only)...`);
      }
    });

    const exitCode = await new Promise<number | null>((resolve, reject) => {
      child.on('error', reject);
      child.on('close', resolve);
    });

    if (exitCode !== 0) {
      const detail = (stderrOutput || stdoutOutput).trim();
      throw new Error(
        `Local transcription failed (${resolved.engine}, exit ${exitCode ?? 'unknown'})${
          detail ? `: ${detail}` : ''
        }`
      );
    }

    const rawOutput = existsSync(spec.outputFile)
      ? readFileSync(spec.outputFile, 'utf-8')
      : stdoutOutput;
    const rawText = cleanTranscript(rawOutput);
    const replaced = applyTranscriptReplacements(rawText, config.replacements);
    const detectedLanguage = extractDetectedLanguage(`${stdoutOutput}\n${stderrOutput}`);

    return {
      text: replaced.text,
      rawText,
      replacementsApplied: replaced.applied,
      detectedLanguage,
      initialPromptUsed: Boolean(initialPrompt),
      engine: resolved.engine,
      model: resolved.model,
      durationMs: Date.now() - startedAt,
    };
  } finally {
    rmSync(outputDir, { recursive: true, force: true });
  }
}
