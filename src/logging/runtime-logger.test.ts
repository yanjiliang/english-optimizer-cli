import { describe, it, expect, beforeEach, afterEach } from 'vitest';
import { existsSync, mkdtempSync, rmSync, statSync, writeFileSync } from 'fs';
import { join } from 'path';
import { tmpdir } from 'os';
import { parseSinceFilter, RuntimeLogger, summarizeRuntimeLogs } from './runtime-logger';
import { RuntimeLogEntry } from '../types';

describe('RuntimeLogger', () => {
  let tempDir: string;
  let logPath: string;

  beforeEach(() => {
    tempDir = mkdtempSync(join(tmpdir(), 'cao-log-test-'));
    logPath = join(tempDir, 'logs', 'runtime.jsonl');
  });

  afterEach(() => {
    rmSync(tempDir, { recursive: true, force: true });
  });

  it('appends JSONL entries with 0600 permissions and returns newest first', () => {
    const logger = new RuntimeLogger({ enabled: true, logPath, maxSizeMb: 10 });

    logger.log({
      ts: '2026-12-07T10:00:00.000Z',
      level: 'info',
      event: 'optimize',
      status: 'ok',
      inputSource: 'arg',
      mode: 'translate',
      provider: 'custom',
      model: 'qwen4-35b-a3b-compact',
      durationMs: 2100,
      input: '这个需求今天能做完',
      output: 'We can finish this today.',
    });

    logger.log({
      ts: '2026-12-07T10:05:00.000Z',
      level: 'error',
      event: 'optimize',
      status: 'error',
      inputSource: 'voice',
      mode: 'pr',
      provider: 'custom',
      model: 'qwen4-35b-a3b-compact',
      durationMs: 500,
      error: 'Connection refused',
    });

    if (process.platform !== 'win32') {
      const mode = statSync(logPath).mode & 0o777;
      expect(mode).toBe(0o600);
    }

    const all = logger.readEntries();
    expect(all).toHaveLength(2);
    expect(all[0].status).toBe('error');
    expect(all[1].status).toBe('ok');

    expect(logger.readEntries({ errorsOnly: true })).toHaveLength(1);
    expect(logger.readEntries({ voiceOnly: true })).toHaveLength(1);
    expect(logger.readEntries({ search: '需求' })).toHaveLength(1);
    expect(logger.readEntries({ limit: 1 })).toHaveLength(1);
    expect(logger.readEntries({ since: new Date('2026-12-07T10:03:00.000Z') })).toHaveLength(1);
  });

  it('does nothing when disabled', () => {
    const logger = new RuntimeLogger({ enabled: false, logPath, maxSizeMb: 10 });
    const record = logger.log({
      level: 'info',
      event: 'optimize',
      status: 'ok',
    });
    expect(record).toBeNull();
    expect(existsSync(logPath)).toBe(false);
    expect(logger.readEntries()).toEqual([]);
  });

  it('skips malformed JSONL lines gracefully and supports clear()', () => {
    const logger = new RuntimeLogger({ enabled: true, logPath, maxSizeMb: 10 });
    logger.log({ level: 'info', event: 'optimize', status: 'ok', input: 'valid 1' });
    writeFileSync(
      logPath,
      'not valid json\n{"ts":"2026-12-07T10:00:00.000Z","id":"1","level":"info","event":"optimize","status":"ok","input":"valid 2"}\n',
      'utf-8'
    );

    const entries = logger.readEntries();
    expect(entries).toHaveLength(1);
    expect(entries[0].input).toBe('valid 2');

    logger.clear();
    expect(existsSync(logPath)).toBe(false);
    expect(logger.readEntries()).toEqual([]);
  });

  it('rotates when exceeding maxSizeMb and reads across backup + active files', () => {
    const logger = new RuntimeLogger({ enabled: true, logPath, maxSizeMb: 1 });
    // Pre-populate a 1.1MB valid JSONL file to trigger rotation on next log()
    const bigEntry = JSON.stringify({
      ts: '2026-12-07T09:00:00.000Z',
      id: 'old-1',
      level: 'info',
      event: 'optimize',
      status: 'ok',
      input: 'a'.repeat(1_100_000),
    });
    logger.log({ level: 'info', event: 'optimize', status: 'ok' });
    writeFileSync(logPath, bigEntry + '\n', 'utf-8');

    logger.log({
      ts: '2026-12-07T10:00:00.000Z',
      id: 'new-1',
      level: 'info',
      event: 'optimize',
      status: 'ok',
      input: 'fresh entry',
    });

    expect(existsSync(`${logPath}.1`)).toBe(true);
    const entries = logger.readEntries();
    expect(entries.map((e) => e.id)).toEqual(['new-1', 'old-1']);

    logger.clear();
    expect(existsSync(`${logPath}.1`)).toBe(false);
  });

  describe('parseSinceFilter', () => {
    it('parses relative durations and ISO dates', () => {
      const now = new Date('2026-12-08T12:00:00.000Z');
      expect(parseSinceFilter('24h', now).toISOString()).toBe('2026-12-07T12:00:00.000Z');
      expect(parseSinceFilter('7d', now).toISOString()).toBe('2026-12-01T12:00:00.000Z');
      expect(parseSinceFilter('30m', now).toISOString()).toBe('2026-12-08T11:30:00.000Z');
      expect(parseSinceFilter('2026-12-01', now).toISOString()).toBe('2026-12-01T00:00:00.000Z');
      expect(() => parseSinceFilter('not-a-date', now)).toThrow(/Invalid --since value/);
    });
  });

  describe('summarizeRuntimeLogs', () => {
    it('aggregates voice RTF, engine latencies, replacements, LLM stats, and errors', () => {
      const sample: RuntimeLogEntry[] = [
        {
          ts: '2026-12-07T10:00:00.000Z',
          id: 'v1',
          runId: 'r1',
          level: 'info',
          event: 'voice_capture',
          status: 'ok',
          inputSource: 'voice',
          durationMs: 6000,
          voice: {
            recorder: 'ffmpeg',
            engine: 'whisper',
            model: 'turbo',
            language: 'auto',
            detectedLanguage: 'Chinese',
            recordingMs: 4000,
            transcribeMs: 2000,
            audioBytes: 128000,
            initialPromptUsed: true,
            vocabularyCount: 2,
            rawTranscript: '推送到原厂然后提交 PR',
            transcript: '推送到远端然后提交 PR',
            replacementsApplied: [{ from: '原厂', to: '远端' }],
          },
        },
        {
          ts: '2026-12-07T10:00:05.000Z',
          id: 'o1',
          runId: 'r1',
          level: 'info',
          event: 'optimize',
          status: 'ok',
          inputSource: 'voice',
          mode: 'translate',
          provider: 'custom',
          model: 'qwen4-35b-a3b-compact',
          durationMs: 3200,
          asrContextHintUsed: true,
        },
        {
          ts: '2026-12-07T10:02:00.000Z',
          id: 'v2',
          level: 'warn',
          event: 'voice_capture',
          status: 'empty',
          inputSource: 'voice',
          voice: {
            recorder: 'ffmpeg',
            engine: 'whisper',
            model: 'turbo',
            language: 'auto',
            recordingMs: 1000,
            transcribeMs: 1000,
            initialPromptUsed: true,
            vocabularyCount: 2,
          },
        },
        {
          ts: '2026-12-07T10:03:00.000Z',
          id: 'o2',
          level: 'info',
          event: 'refine',
          status: 'ok',
          inputSource: 'voice',
          mode: 'refine:shorter',
          provider: 'custom',
          model: 'qwen4-35b-a3b-compact',
          durationMs: 1800,
        },
        {
          ts: '2026-12-07T10:04:00.000Z',
          id: 'o3',
          level: 'error',
          event: 'optimize',
          status: 'error',
          inputSource: 'repl',
          mode: 'pr',
          provider: 'custom',
          model: 'qwen4-35b-a3b-compact',
          durationMs: 400,
          error: 'Timeout',
          meta: { retry: true },
        },
      ];

      const stats = summarizeRuntimeLogs(sample);
      expect(stats.totalEvents).toBe(5);
      expect(stats.okCount).toBe(3);
      expect(stats.emptyCount).toBe(1);
      expect(stats.errorCount).toBe(1);

      expect(stats.voice.totalCaptures).toBe(2);
      expect(stats.voice.succeeded).toBe(1);
      expect(stats.voice.empty).toBe(1);
      expect(stats.voice.avgRecordingMs).toBe(2500);
      expect(stats.voice.avgTranscribeMs).toBe(1500);
      expect(stats.voice.avgRealTimeFactor).toBe(0.75);
      expect(stats.voice.byEngineModel['whisper/turbo']).toEqual({
        count: 2,
        avgTranscribeMs: 1500,
      });
      expect(stats.voice.detectedLanguages).toEqual({ Chinese: 1 });
      expect(stats.voice.replacementHits).toEqual({ '原厂 → 远端': 1 });

      expect(stats.optimization.totalRuns).toBe(3);
      expect(stats.optimization.succeeded).toBe(2);
      expect(stats.optimization.failed).toBe(1);
      expect(stats.optimization.avgDurationMs).toBe(2500);
      expect(stats.optimization.asrHintRuns).toBe(1);
      expect(stats.optimization.refineRuns).toBe(1);
      expect(stats.optimization.retryRuns).toBe(1);
      expect(stats.recentErrors).toEqual([
        { ts: '2026-12-07T10:04:00.000Z', event: 'optimize', error: 'Timeout' },
      ]);
    });
  });
});
