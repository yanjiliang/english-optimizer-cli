import { randomUUID } from 'crypto';
import {
  appendFileSync,
  chmodSync,
  existsSync,
  mkdirSync,
  readFileSync,
  renameSync,
  rmSync,
  statSync,
} from 'fs';
import { dirname } from 'path';
import { InputSource, LoggingConfig, RuntimeLogEntry, RuntimeLogEventType } from '../types';

export type NewRuntimeLogEntry = Omit<RuntimeLogEntry, 'ts' | 'id'> & {
  ts?: string;
  id?: string;
};

export interface RuntimeLogQueryOptions {
  /** Only include voice_capture events and optimizations originated from voice. */
  voiceOnly?: boolean;
  /** Only include entries with status === 'error' or level === 'error'. */
  errorsOnly?: boolean;
  /** Filter by specific event type. */
  event?: RuntimeLogEventType;
  /** Filter by input source. */
  inputSource?: InputSource;
  /** Only include entries at or after this Date. */
  since?: Date;
  /** Case-insensitive substring search across transcript, input, output, mode, error, model. */
  search?: string;
  /** Max number of entries to return (newest first). 0 or undefined returns all. */
  limit?: number;
}

export interface EngineLatencyBucket {
  count: number;
  avgTranscribeMs: number;
}

export interface ProviderLatencyBucket {
  count: number;
  avgDurationMs: number;
  errors: number;
}

export interface RuntimeLogStats {
  totalEvents: number;
  okCount: number;
  errorCount: number;
  cancelledCount: number;
  emptyCount: number;
  firstTimestamp?: string;
  lastTimestamp?: string;
  byEvent: Record<string, number>;
  byInputSource: Record<string, number>;
  byMode: Record<string, number>;
  voice: {
    totalCaptures: number;
    succeeded: number;
    cancelled: number;
    empty: number;
    failed: number;
    avgRecordingMs: number;
    avgTranscribeMs: number;
    p95TranscribeMs: number;
    avgRealTimeFactor: number;
    byEngineModel: Record<string, EngineLatencyBucket>;
    detectedLanguages: Record<string, number>;
    replacementHits: Record<string, number>;
  };
  optimization: {
    totalRuns: number;
    succeeded: number;
    failed: number;
    avgDurationMs: number;
    p95DurationMs: number;
    asrHintRuns: number;
    refineRuns: number;
    retryRuns: number;
    byProviderModel: Record<string, ProviderLatencyBucket>;
  };
  recentErrors: Array<{
    ts: string;
    event: RuntimeLogEventType;
    error: string;
  }>;
}

const OPTIMIZATION_EVENTS = new Set<RuntimeLogEventType>([
  'optimize',
  'variants',
  'explain',
  'refine',
]);

/**
 * Parse a `--since` filter value into a Date.
 * Supports relative windows (`30m`, `24h`, `7d`, `2w`) and ISO date strings (`2026-12-01`).
 */
export function parseSinceFilter(raw: string, now: Date = new Date()): Date {
  const trimmed = raw.trim();
  const relMatch = /^(\d+)\s*([mhdw])$/i.exec(trimmed);
  if (relMatch) {
    const amount = Number.parseInt(relMatch[1], 10);
    const unit = relMatch[2].toLowerCase();
    const unitMs: Record<string, number> = {
      m: 60 * 1000,
      h: 60 * 60 * 1000,
      d: 24 * 60 * 60 * 1000,
      w: 7 * 24 * 60 * 60 * 1000,
    };
    return new Date(now.getTime() - amount * unitMs[unit]);
  }

  const parsed = new Date(trimmed);
  if (Number.isNaN(parsed.getTime())) {
    throw new Error(
      `Invalid --since value "${raw}". Use a relative window (e.g. 24h, 7d, 30d) or ISO date (e.g. 2026-12-01).`
    );
  }
  return parsed;
}

function average(values: number[]): number {
  if (values.length === 0) {
    return 0;
  }
  return Math.round(values.reduce((sum, v) => sum + v, 0) / values.length);
}

function percentile(values: number[], p: number): number {
  if (values.length === 0) {
    return 0;
  }
  const sorted = [...values].sort((a, b) => a - b);
  const idx = Math.min(sorted.length - 1, Math.max(0, Math.ceil((p / 100) * sorted.length) - 1));
  return Math.round(sorted[idx]);
}

function increment(map: Record<string, number>, key: string | undefined): void {
  if (!key) {
    return;
  }
  map[key] = (map[key] ?? 0) + 1;
}

/** Compute aggregated runtime, voice accuracy, and latency statistics from JSONL entries. */
export function summarizeRuntimeLogs(entries: RuntimeLogEntry[]): RuntimeLogStats {
  const byEvent: Record<string, number> = {};
  const byInputSource: Record<string, number> = {};
  const byMode: Record<string, number> = {};

  let okCount = 0;
  let errorCount = 0;
  let cancelledCount = 0;
  let emptyCount = 0;
  let firstTimestamp: string | undefined;
  let lastTimestamp: string | undefined;

  let voiceTotal = 0;
  let voiceSucceeded = 0;
  let voiceCancelled = 0;
  let voiceEmpty = 0;
  let voiceFailed = 0;
  const recordingDurations: number[] = [];
  const transcribeDurations: number[] = [];
  const rtfValues: number[] = [];
  const engineBuckets: Record<string, { totalMs: number; count: number }> = {};
  const detectedLanguages: Record<string, number> = {};
  const replacementHits: Record<string, number> = {};

  let optTotal = 0;
  let optSucceeded = 0;
  let optFailed = 0;
  let asrHintRuns = 0;
  let refineRuns = 0;
  let retryRuns = 0;
  const optDurations: number[] = [];
  const providerBuckets: Record<string, { totalMs: number; count: number; errors: number }> = {};

  const errors: Array<{ ts: string; event: RuntimeLogEventType; error: string }> = [];

  for (const entry of entries) {
    if (!firstTimestamp || entry.ts < firstTimestamp) {
      firstTimestamp = entry.ts;
    }
    if (!lastTimestamp || entry.ts > lastTimestamp) {
      lastTimestamp = entry.ts;
    }

    increment(byEvent, entry.event);
    increment(byInputSource, entry.inputSource);
    increment(byMode, entry.mode);

    if (entry.status === 'ok') okCount += 1;
    else if (entry.status === 'error') errorCount += 1;
    else if (entry.status === 'cancelled') cancelledCount += 1;
    else if (entry.status === 'empty') emptyCount += 1;

    if (entry.status === 'error' && entry.error) {
      errors.push({ ts: entry.ts, event: entry.event, error: entry.error });
    }

    if (entry.event === 'voice_capture') {
      voiceTotal += 1;
      if (entry.status === 'ok') voiceSucceeded += 1;
      else if (entry.status === 'cancelled') voiceCancelled += 1;
      else if (entry.status === 'empty') voiceEmpty += 1;
      else if (entry.status === 'error') voiceFailed += 1;

      const v = entry.voice;
      if (v) {
        if (v.recordingMs > 0) {
          recordingDurations.push(v.recordingMs);
        }
        if (entry.status === 'ok' || entry.status === 'empty') {
          if (v.transcribeMs > 0) {
            transcribeDurations.push(v.transcribeMs);
            if (v.recordingMs > 0) {
              rtfValues.push(v.transcribeMs / v.recordingMs);
            }
            const key = `${v.engine}/${v.model}`;
            const bucket = engineBuckets[key] ?? { totalMs: 0, count: 0 };
            bucket.totalMs += v.transcribeMs;
            bucket.count += 1;
            engineBuckets[key] = bucket;
          }
        }
        if (v.detectedLanguage) {
          increment(detectedLanguages, v.detectedLanguage);
        }
        for (const rep of v.replacementsApplied ?? []) {
          increment(replacementHits, `${rep.from} → ${rep.to}`);
        }
      }
    } else if (OPTIMIZATION_EVENTS.has(entry.event)) {
      optTotal += 1;
      if (entry.status === 'ok') {
        optSucceeded += 1;
        if (typeof entry.durationMs === 'number' && entry.durationMs >= 0) {
          optDurations.push(entry.durationMs);
        }
      } else if (entry.status === 'error') {
        optFailed += 1;
      }

      if (entry.asrContextHintUsed) {
        asrHintRuns += 1;
      }
      if (entry.event === 'refine') {
        refineRuns += 1;
      }
      if (entry.meta?.retry === true) {
        retryRuns += 1;
      }

      if (entry.provider || entry.model) {
        const key = `${entry.provider ?? 'unknown'}/${entry.model ?? 'unknown'}`;
        const bucket = providerBuckets[key] ?? { totalMs: 0, count: 0, errors: 0 };
        bucket.count += 1;
        if (entry.status === 'error') {
          bucket.errors += 1;
        } else if (typeof entry.durationMs === 'number' && entry.durationMs >= 0) {
          bucket.totalMs += entry.durationMs;
        }
        providerBuckets[key] = bucket;
      }
    }
  }

  const byEngineModel: Record<string, EngineLatencyBucket> = {};
  for (const [key, bucket] of Object.entries(engineBuckets)) {
    byEngineModel[key] = {
      count: bucket.count,
      avgTranscribeMs: bucket.count > 0 ? Math.round(bucket.totalMs / bucket.count) : 0,
    };
  }

  const byProviderModel: Record<string, ProviderLatencyBucket> = {};
  for (const [key, bucket] of Object.entries(providerBuckets)) {
    const okRuns = bucket.count - bucket.errors;
    byProviderModel[key] = {
      count: bucket.count,
      avgDurationMs: okRuns > 0 ? Math.round(bucket.totalMs / okRuns) : 0,
      errors: bucket.errors,
    };
  }

  const avgRtf =
    rtfValues.length > 0
      ? Number((rtfValues.reduce((sum, v) => sum + v, 0) / rtfValues.length).toFixed(2))
      : 0;

  errors.sort((a, b) => (a.ts < b.ts ? 1 : a.ts > b.ts ? -1 : 0));

  return {
    totalEvents: entries.length,
    okCount,
    errorCount,
    cancelledCount,
    emptyCount,
    firstTimestamp,
    lastTimestamp,
    byEvent,
    byInputSource,
    byMode,
    voice: {
      totalCaptures: voiceTotal,
      succeeded: voiceSucceeded,
      cancelled: voiceCancelled,
      empty: voiceEmpty,
      failed: voiceFailed,
      avgRecordingMs: average(recordingDurations),
      avgTranscribeMs: average(transcribeDurations),
      p95TranscribeMs: percentile(transcribeDurations, 95),
      avgRealTimeFactor: avgRtf,
      byEngineModel,
      detectedLanguages,
      replacementHits,
    },
    optimization: {
      totalRuns: optTotal,
      succeeded: optSucceeded,
      failed: optFailed,
      avgDurationMs: average(optDurations),
      p95DurationMs: percentile(optDurations, 95),
      asrHintRuns,
      refineRuns,
      retryRuns,
      byProviderModel,
    },
    recentErrors: errors.slice(0, 5),
  };
}

/**
 * Append-only JSONL runtime logger with owner-only permissions and size rotation.
 * Logging failures are swallowed so telemetry never interrupts user workflows.
 */
export class RuntimeLogger {
  private readonly logPath: string;
  private readonly enabled: boolean;
  private readonly maxBytes: number;

  constructor(config: LoggingConfig) {
    this.logPath = config.logPath;
    this.enabled = config.enabled;
    this.maxBytes = Math.max(1, config.maxSizeMb) * 1024 * 1024;
  }

  getLogPath(): string {
    return this.logPath;
  }

  isEnabled(): boolean {
    return this.enabled;
  }

  log(entry: NewRuntimeLogEntry): RuntimeLogEntry | null {
    if (!this.enabled) {
      return null;
    }

    const record: RuntimeLogEntry = {
      ts: entry.ts ?? new Date().toISOString(),
      id: entry.id ?? randomUUID(),
      ...entry,
    };

    try {
      const dir = dirname(this.logPath);
      if (!existsSync(dir)) {
        mkdirSync(dir, { recursive: true, mode: 0o700 });
      }

      this.rotateIfNeeded();

      appendFileSync(this.logPath, JSON.stringify(record) + '\n', {
        encoding: 'utf-8',
        mode: 0o600,
      });

      try {
        chmodSync(this.logPath, 0o600);
      } catch {
        // Ignore chmod errors on non-POSIX filesystems
      }

      return record;
    } catch {
      return null;
    }
  }

  /** Read matching log entries (newest first). Includes rotated `.1` backup if present. */
  readEntries(options: RuntimeLogQueryOptions = {}): RuntimeLogEntry[] {
    const files = [`${this.logPath}.1`, this.logPath].filter((filePath) => existsSync(filePath));
    const parsed: RuntimeLogEntry[] = [];

    for (const filePath of files) {
      try {
        const content = readFileSync(filePath, 'utf-8');
        for (const rawLine of content.split(/\r?\n/)) {
          const line = rawLine.trim();
          if (!line) {
            continue;
          }
          try {
            const obj = JSON.parse(line) as RuntimeLogEntry;
            if (obj && typeof obj.ts === 'string' && typeof obj.event === 'string') {
              parsed.push(obj);
            }
          } catch {
            // Skip malformed JSONL lines
          }
        }
      } catch {
        // Ignore unreadable log files
      }
    }

    const searchLower = options.search?.trim().toLowerCase();
    const sinceMs = options.since?.getTime();

    const filtered = parsed.filter((entry) => {
      if (options.voiceOnly) {
        if (entry.event !== 'voice_capture' && entry.inputSource !== 'voice') {
          return false;
        }
      }
      if (options.errorsOnly) {
        if (entry.status !== 'error' && entry.level !== 'error') {
          return false;
        }
      }
      if (options.event && entry.event !== options.event) {
        return false;
      }
      if (options.inputSource && entry.inputSource !== options.inputSource) {
        return false;
      }
      if (sinceMs !== undefined) {
        const entryMs = Date.parse(entry.ts);
        if (Number.isNaN(entryMs) || entryMs < sinceMs) {
          return false;
        }
      }
      if (searchLower) {
        const haystack = [
          entry.event,
          entry.mode,
          entry.provider,
          entry.model,
          entry.input,
          entry.output,
          entry.error,
          entry.voice?.rawTranscript,
          entry.voice?.transcript,
          entry.voice?.engine,
          entry.voice?.model,
        ]
          .filter(Boolean)
          .join('\n')
          .toLowerCase();
        if (!haystack.includes(searchLower)) {
          return false;
        }
      }
      return true;
    });

    // Return newest first
    filtered.reverse();

    if (options.limit && options.limit > 0) {
      return filtered.slice(0, options.limit);
    }
    return filtered;
  }

  /** Remove the runtime log file and rotated backup if present. */
  clear(): void {
    for (const filePath of [this.logPath, `${this.logPath}.1`]) {
      if (existsSync(filePath)) {
        rmSync(filePath, { force: true });
      }
    }
  }

  private rotateIfNeeded(): void {
    if (!existsSync(this.logPath)) {
      return;
    }
    try {
      const size = statSync(this.logPath).size;
      if (size >= this.maxBytes) {
        const backupPath = `${this.logPath}.1`;
        if (existsSync(backupPath)) {
          rmSync(backupPath, { force: true });
        }
        renameSync(this.logPath, backupPath);
      }
    } catch {
      // Ignore rotation failures
    }
  }
}
