import { mkdtempSync, rmSync } from 'fs';
import { join } from 'path';
import { tmpdir } from 'os';
import { VoiceConfig } from '../types';
import { RuntimeLogger } from '../logging/runtime-logger';
import { Spinner, SpinnerStream } from '../utils/spinner';
import {
  AudioInputDevice,
  commandExists,
  detectRecorder,
  listAudioInputDevices,
  recordAudio,
  RecordAudioOptions,
  RecordAudioResult,
  RecorderDeps,
  ResolvedRecorder,
} from './recorder';
import {
  buildInitialPrompt,
  detectLocalEngine,
  ResolvedEngineInfo,
  ResolvedLocalEngine,
  transcribeAudio,
  TranscribeAudioOptions,
  TranscribeAudioResult,
  TranscriberDeps,
  TranscriptReplacementHit,
} from './transcriber';

export interface VoiceCaptureOptions {
  stderr?: SpinnerStream;
  stdin?: NodeJS.ReadStream;
  /** Suppress spinner/status UI (for --raw mode). */
  quiet?: boolean;
  /** Optional runtime logger to record capture/transcription telemetry. */
  runtimeLogger?: RuntimeLogger;
  /** Correlation ID linking this capture to its subsequent optimization event. */
  runId?: string;
  /** Injectable overrides for testing. */
  detectRecorderFn?: (preferred: VoiceConfig['recorder']) => ResolvedRecorder;
  detectEngineFn?: (config: VoiceConfig) => ResolvedEngineInfo;
  recordFn?: (outputPath: string, options: RecordAudioOptions) => Promise<RecordAudioResult>;
  transcribeFn?: (
    audioPath: string,
    config: VoiceConfig,
    options?: TranscribeAudioOptions
  ) => Promise<TranscribeAudioResult>;
}

export interface VoiceCaptureResult {
  cancelled: boolean;
  text: string;
  rawText?: string;
  replacementsApplied?: TranscriptReplacementHit[];
  detectedLanguage?: string;
  initialPromptUsed?: boolean;
  audioBytes?: number;
  engine: ResolvedLocalEngine;
  model: string;
  recorder: ResolvedRecorder;
  recordingMs: number;
  transcribeMs: number;
}

export interface VoiceEnvironmentCheck {
  recorder: ResolvedRecorder | null;
  recorderError?: string;
  availableRecorders: ResolvedRecorder[];
  engine: ResolvedEngineInfo | null;
  engineError?: string;
  availableEngines: ResolvedLocalEngine[];
  devices: AudioInputDevice[];
}

/** Inspect local voice prerequisites (recorders, Whisper CLIs, and audio input devices). */
export function checkVoiceEnvironment(
  config: VoiceConfig,
  deps: RecorderDeps & TranscriberDeps = {}
): VoiceEnvironmentCheck {
  const platform = deps.platform ?? process.platform;
  const hasCmd =
    deps.commandExistsFn ?? ((cmd: string) => commandExists(cmd, platform, deps.spawnSyncFn));

  const availableRecorders: ResolvedRecorder[] = [];
  if (hasCmd('ffmpeg')) availableRecorders.push('ffmpeg');
  if (hasCmd('rec')) availableRecorders.push('sox');

  const availableEngines: ResolvedLocalEngine[] = [];
  if (hasCmd('whisper-cli')) availableEngines.push('whisper-cli');
  if (hasCmd('mlx_whisper')) availableEngines.push('mlx_whisper');
  if (hasCmd('whisper')) availableEngines.push('whisper');

  let recorder: ResolvedRecorder | null = null;
  let recorderError: string | undefined;
  try {
    recorder = detectRecorder(config.recorder, deps);
  } catch (error) {
    recorderError = error instanceof Error ? error.message : String(error);
  }

  let engine: ResolvedEngineInfo | null = null;
  let engineError: string | undefined;
  try {
    engine = detectLocalEngine(config, deps);
  } catch (error) {
    engineError = error instanceof Error ? error.message : String(error);
  }

  const devices = listAudioInputDevices(deps);

  return {
    recorder,
    recorderError,
    availableRecorders,
    engine,
    engineError,
    availableEngines,
    devices,
  };
}

/**
 * Record speech from the local microphone and transcribe it offline with a local
 * Whisper CLI, cleaning up temporary audio files unconditionally.
 */
export async function captureVoiceInput(
  config: VoiceConfig,
  options: VoiceCaptureOptions = {}
): Promise<VoiceCaptureResult> {
  const stderr = options.stderr ?? process.stderr;
  const quiet = Boolean(options.quiet);
  const logger = options.runtimeLogger;
  const runId = options.runId;
  const initialPromptUsed = Boolean(buildInitialPrompt(config));
  const vocabularyCount = (config.vocabulary ?? []).filter((t) => t.trim().length > 0).length;

  // Fail fast before asking the user to speak
  let recorder: ResolvedRecorder;
  let resolvedEngine: ResolvedEngineInfo;
  try {
    recorder = options.detectRecorderFn
      ? options.detectRecorderFn(config.recorder)
      : detectRecorder(config.recorder);
    resolvedEngine = options.detectEngineFn
      ? options.detectEngineFn(config)
      : detectLocalEngine(config);
  } catch (error) {
    logger?.log({
      runId,
      level: 'error',
      event: 'voice_capture',
      status: 'error',
      inputSource: 'voice',
      error: error instanceof Error ? error.message : String(error),
      meta: { stage: 'preflight' },
    });
    throw error;
  }

  const tempDir = mkdtempSync(join(tmpdir(), 'cao-voice-'));
  const audioPath = join(tempDir, 'input.wav');

  try {
    let rec: RecordAudioResult;
    try {
      rec = await (options.recordFn ?? recordAudio)(audioPath, {
        recorder,
        device: config.device,
        maxDurationSeconds: config.maxDurationSeconds,
        stderr: quiet ? { isTTY: false, write: () => true } : stderr,
        stdin: options.stdin,
      });
    } catch (error) {
      logger?.log({
        runId,
        level: 'error',
        event: 'voice_capture',
        status: 'error',
        inputSource: 'voice',
        voice: {
          recorder,
          engine: resolvedEngine.engine,
          model: resolvedEngine.model,
          language: config.language,
          device: config.device,
          recordingMs: 0,
          transcribeMs: 0,
          initialPromptUsed,
          vocabularyCount,
        },
        error: error instanceof Error ? error.message : String(error),
        meta: { stage: 'record' },
      });
      throw error;
    }

    if (rec.cancelled) {
      logger?.log({
        runId,
        level: 'info',
        event: 'voice_capture',
        status: 'cancelled',
        inputSource: 'voice',
        durationMs: rec.durationMs,
        voice: {
          recorder,
          engine: resolvedEngine.engine,
          model: resolvedEngine.model,
          language: config.language,
          device: config.device,
          recordingMs: rec.durationMs,
          transcribeMs: 0,
          initialPromptUsed,
          vocabularyCount,
        },
      });
      return {
        cancelled: true,
        text: '',
        rawText: '',
        replacementsApplied: [],
        initialPromptUsed,
        engine: resolvedEngine.engine,
        model: resolvedEngine.model,
        recorder,
        recordingMs: rec.durationMs,
        transcribeMs: 0,
      };
    }

    const spinner = new Spinner(
      `Transcribing locally (${resolvedEngine.engine}/${resolvedEngine.model})...`,
      stderr
    );
    if (!quiet) {
      spinner.start();
    }

    let transcription: TranscribeAudioResult;
    try {
      transcription = await (options.transcribeFn ?? transcribeAudio)(audioPath, config, {
        resolvedEngine,
        onStatus: (msg) => {
          if (!quiet) {
            spinner.setText(msg);
          }
        },
      });
    } catch (error) {
      logger?.log({
        runId,
        level: 'error',
        event: 'voice_capture',
        status: 'error',
        inputSource: 'voice',
        durationMs: rec.durationMs,
        voice: {
          recorder,
          engine: resolvedEngine.engine,
          model: resolvedEngine.model,
          language: config.language,
          device: config.device,
          recordingMs: rec.durationMs,
          transcribeMs: 0,
          audioBytes: rec.audioBytes,
          initialPromptUsed,
          vocabularyCount,
        },
        error: error instanceof Error ? error.message : String(error),
        meta: { stage: 'transcribe' },
      });
      throw error;
    } finally {
      spinner.stop();
    }

    const finalInitialPromptUsed = transcription.initialPromptUsed ?? initialPromptUsed;
    const rawTranscript = transcription.rawText ?? transcription.text;
    const replacementsApplied = transcription.replacementsApplied ?? [];
    const status = transcription.text ? 'ok' : 'empty';

    logger?.log({
      runId,
      level: status === 'ok' ? 'info' : 'warn',
      event: 'voice_capture',
      status,
      inputSource: 'voice',
      durationMs: rec.durationMs + transcription.durationMs,
      voice: {
        recorder,
        engine: transcription.engine,
        model: transcription.model,
        language: config.language,
        detectedLanguage: transcription.detectedLanguage,
        device: config.device,
        recordingMs: rec.durationMs,
        transcribeMs: transcription.durationMs,
        audioBytes: rec.audioBytes,
        initialPromptUsed: finalInitialPromptUsed,
        vocabularyCount,
        rawTranscript,
        transcript: transcription.text,
        ...(replacementsApplied.length > 0 ? { replacementsApplied } : {}),
      },
    });

    return {
      cancelled: false,
      text: transcription.text,
      rawText: rawTranscript,
      replacementsApplied,
      detectedLanguage: transcription.detectedLanguage,
      initialPromptUsed: finalInitialPromptUsed,
      audioBytes: rec.audioBytes,
      engine: transcription.engine,
      model: transcription.model,
      recorder,
      recordingMs: rec.durationMs,
      transcribeMs: transcription.durationMs,
    };
  } finally {
    rmSync(tempDir, { recursive: true, force: true });
  }
}

export {
  buildRecorderCommand,
  commandExists,
  detectRecorder,
  listAudioInputDevices,
  parseAvfoundationAudioDevices,
  recordAudio,
} from './recorder';
export type {
  AudioInputDevice,
  RecordAudioOptions,
  RecordAudioResult,
  RecorderCommand,
  RecorderDeps,
  ResolvedRecorder,
} from './recorder';
export {
  applyTranscriptReplacements,
  buildInitialPrompt,
  buildTranscribeCommand,
  cleanTranscript,
  DEFAULT_VOICE_INITIAL_PROMPT,
  detectLocalEngine,
  extractDetectedLanguage,
  resolveMlxWhisperModel,
  resolveWhisperCppModelPath,
  transcribeAudio,
} from './transcriber';
export type {
  ResolvedEngineInfo,
  ResolvedLocalEngine,
  TranscribeAudioOptions,
  TranscribeAudioResult,
  TranscribeCommandSpec,
  TranscriberDeps,
  TranscriptReplacementHit,
} from './transcriber';
