import chalk from 'chalk';
import { RuntimeLogEntry } from '../types';
import { displayInfo } from '../utils/display';
import {
  parseSinceFilter,
  RuntimeLogger,
  RuntimeLogQueryOptions,
  RuntimeLogStats,
  summarizeRuntimeLogs,
} from './runtime-logger';

export interface LogsCommandOptions {
  number?: string;
  all?: boolean;
  voice?: boolean;
  errors?: boolean;
  stats?: boolean;
  since?: string;
  search?: string;
  json?: boolean;
  path?: boolean;
  clear?: boolean;
}

function formatMs(ms: number | undefined): string {
  if (ms === undefined || ms < 0) {
    return '-';
  }
  if (ms < 1000) {
    return `${Math.round(ms)}ms`;
  }
  return `${(ms / 1000).toFixed(1)}s`;
}

function formatTimestamp(iso: string): string {
  const date = new Date(iso);
  if (Number.isNaN(date.getTime())) {
    return iso;
  }
  const pad = (n: number) => String(n).padStart(2, '0');
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())} ${pad(
    date.getHours()
  )}:${pad(date.getMinutes())}:${pad(date.getSeconds())}`;
}

function truncateText(text: string, maxLen: number = 100): string {
  const oneLine = text.replace(/\s+/g, ' ').trim();
  if (oneLine.length <= maxLen) {
    return oneLine;
  }
  return `${oneLine.slice(0, maxLen - 1)}…`;
}

function statusBadge(status: RuntimeLogEntry['status']): string {
  switch (status) {
    case 'ok':
      return chalk.green('OK');
    case 'error':
      return chalk.red('ERR');
    case 'cancelled':
      return chalk.gray('CANCEL');
    case 'empty':
      return chalk.yellow('EMPTY');
  }
}

function renderStats(stats: RuntimeLogStats, logPath: string): void {
  console.log(chalk.cyan.bold('\n📊 Runtime Log Summary & Tuning Insights\n'));
  console.log(chalk.gray('Log File: '), chalk.white(logPath));

  if (stats.totalEvents === 0) {
    console.log(chalk.gray('\nNo runtime log entries recorded yet.\n'));
    return;
  }

  if (stats.firstTimestamp && stats.lastTimestamp) {
    console.log(
      chalk.gray('Window:   '),
      chalk.white(
        `${formatTimestamp(stats.firstTimestamp)}  →  ${formatTimestamp(stats.lastTimestamp)}`
      )
    );
  }
  console.log(
    chalk.gray('Events:   '),
    chalk.white.bold(String(stats.totalEvents)),
    chalk.gray(
      `(ok: ${stats.okCount}, errors: ${stats.errorCount}, empty: ${stats.emptyCount}, cancelled: ${stats.cancelledCount})`
    )
  );

  // Voice metrics
  if (stats.voice.totalCaptures > 0) {
    console.log(chalk.cyan.bold('\n🎙️  Voice Capture & Local ASR'));
    console.log(
      `  Captures:   ${chalk.white.bold(String(stats.voice.totalCaptures))} ` +
        chalk.gray(
          `(ok: ${stats.voice.succeeded}, empty: ${stats.voice.empty}, cancelled: ${stats.voice.cancelled}, failed: ${stats.voice.failed})`
        )
    );
    console.log(
      `  Avg Record: ${chalk.white(formatMs(stats.voice.avgRecordingMs))}  │  ` +
        `Transcribe avg/p95: ${chalk.white(formatMs(stats.voice.avgTranscribeMs))} / ${chalk.white(
          formatMs(stats.voice.p95TranscribeMs)
        )}` +
        (stats.voice.avgRealTimeFactor > 0
          ? chalk.gray(`  (RTF: ${stats.voice.avgRealTimeFactor}x)`)
          : '')
    );

    const engines = Object.entries(stats.voice.byEngineModel);
    if (engines.length > 0) {
      console.log(chalk.gray('  Engines:'));
      for (const [key, bucket] of engines) {
        console.log(
          `    - ${chalk.white(key.padEnd(24))} ${chalk.gray(`${bucket.count} runs · avg ${formatMs(bucket.avgTranscribeMs)}`)}`
        );
      }
    }

    const langs = Object.entries(stats.voice.detectedLanguages);
    if (langs.length > 0) {
      console.log(`  Detected:   ${langs.map(([lang, n]) => `${lang}(${n})`).join(', ')}`);
    }

    const repEntries = Object.entries(stats.voice.replacementHits).sort((a, b) => b[1] - a[1]);
    if (repEntries.length > 0) {
      console.log(chalk.gray('  Top ASR Replacements Applied:'));
      for (const [rule, count] of repEntries.slice(0, 8)) {
        console.log(`    - ${chalk.yellow(rule)} ${chalk.gray(`×${count}`)}`);
      }
    }
  }

  // Optimization metrics
  if (stats.optimization.totalRuns > 0) {
    console.log(chalk.cyan.bold('\n✨ LLM Optimizations'));
    console.log(
      `  Runs:       ${chalk.white.bold(String(stats.optimization.totalRuns))} ` +
        chalk.gray(
          `(ok: ${stats.optimization.succeeded}, failed: ${stats.optimization.failed}, voice-hinted: ${stats.optimization.asrHintRuns}, refines: ${stats.optimization.refineRuns}, retries: ${stats.optimization.retryRuns})`
        )
    );
    console.log(
      `  Latency:    avg ${chalk.white(formatMs(stats.optimization.avgDurationMs))}  │  p95 ${chalk.white(
        formatMs(stats.optimization.p95DurationMs)
      )}`
    );

    const providers = Object.entries(stats.optimization.byProviderModel);
    if (providers.length > 0) {
      console.log(chalk.gray('  Models:'));
      for (const [key, bucket] of providers) {
        const errPart = bucket.errors > 0 ? chalk.red(` · ${bucket.errors} err`) : '';
        console.log(
          `    - ${chalk.white(key.padEnd(32))} ${chalk.gray(`${bucket.count} runs · avg ${formatMs(bucket.avgDurationMs)}`)}${errPart}`
        );
      }
    }

    const modes = Object.entries(stats.byMode).sort((a, b) => b[1] - a[1]);
    if (modes.length > 0) {
      console.log(
        `  Modes:      ${modes
          .slice(0, 8)
          .map(([m, n]) => `${m}(${n})`)
          .join(', ')}`
      );
    }
  }

  // Recent errors
  if (stats.recentErrors.length > 0) {
    console.log(chalk.red.bold('\n⚠️  Recent Errors'));
    for (const err of stats.recentErrors) {
      console.log(
        `  ${chalk.gray(formatTimestamp(err.ts))} ${chalk.yellow(`[${err.event}]`)} ${chalk.red(
          truncateText(err.error, 120)
        )}`
      );
    }
  }

  // Data-driven tuning tips
  const tips: string[] = [];
  if (stats.voice.byEngineModel['whisper/small']) {
    tips.push(
      'Some voice runs used Whisper "small"; switching to "turbo" improves ZH/EN developer accuracy significantly.'
    );
  }
  if (stats.voice.totalCaptures > 0 && stats.voice.empty / stats.voice.totalCaptures >= 0.2) {
    tips.push(
      'Over 20% of voice captures produced empty transcripts — check your active mic with "cao voice --devices".'
    );
  }
  if (
    stats.voice.avgTranscribeMs > 5000 &&
    Object.keys(stats.voice.byEngineModel).some((k) => k.startsWith('whisper/'))
  ) {
    tips.push(
      'Average Python whisper latency exceeds 5s; installing whisper-cpp (brew install whisper-cpp) enables Metal GPU acceleration.'
    );
  }
  if (stats.voice.succeeded > 0) {
    tips.push(
      'Inspect recent transcripts with "cao logs --voice", then add recurring terms via "cao voice --add-vocab <terms>" or fixes via "cao voice --add-fix wrong=right".'
    );
  }

  if (tips.length > 0) {
    console.log(chalk.cyan.bold('\n💡 Optimization Suggestions'));
    for (const tip of tips) {
      console.log(`  • ${chalk.gray(tip)}`);
    }
  }

  console.log();
}

function renderVoiceEntries(entries: RuntimeLogEntry[]): void {
  // Index correlated optimization entries by runId
  const optByRunId = new Map<string, RuntimeLogEntry>();
  const voiceCaptures: RuntimeLogEntry[] = [];
  const standaloneVoiceOpts: RuntimeLogEntry[] = [];

  for (const entry of entries) {
    if (entry.event === 'voice_capture') {
      voiceCaptures.push(entry);
    } else if (entry.runId) {
      optByRunId.set(entry.runId, entry);
    } else {
      standaloneVoiceOpts.push(entry);
    }
  }

  console.log(chalk.cyan.bold(`\n🎙️  Voice Runtime Logs (${voiceCaptures.length} captures)\n`));

  for (const cap of voiceCaptures) {
    const v = cap.voice;
    const opt = cap.runId ? optByRunId.get(cap.runId) : undefined;
    const engineTag = v ? `${v.engine}/${v.model}` : 'voice';
    const langTag = v?.detectedLanguage
      ? ` · ${v.detectedLanguage}`
      : v?.language
        ? ` · ${v.language}`
        : '';
    const timing = v
      ? `rec ${formatMs(v.recordingMs)} · stt ${formatMs(v.transcribeMs)}` +
        (opt?.durationMs !== undefined ? ` · llm ${formatMs(opt.durationMs)}` : '')
      : formatMs(cap.durationMs);

    console.log(
      `${chalk.gray(formatTimestamp(cap.ts))}  ${statusBadge(cap.status)}  ${chalk.cyan(
        engineTag + langTag
      )}  ${chalk.gray(timing)}`
    );

    if (v?.rawTranscript && v.rawTranscript !== v.transcript) {
      console.log(`  ${chalk.gray('Raw ASR:  ')} ${chalk.gray(v.rawTranscript)}`);
      if (v.replacementsApplied && v.replacementsApplied.length > 0) {
        const appliedStr = v.replacementsApplied.map((r) => `${r.from}→${r.to}`).join(', ');
        console.log(
          `  ${chalk.yellow('Fixed:    ')} ${chalk.white(v.transcript ?? '')} ${chalk.yellow(`[${appliedStr}]`)}`
        );
      }
    } else if (v?.transcript) {
      console.log(`  ${chalk.yellow('ASR:      ')} ${chalk.white(v.transcript)}`);
    }

    if (opt?.output) {
      const modeTag = opt.mode ? chalk.gray(`[${opt.mode}] `) : '';
      console.log(
        `  ${chalk.green('Optimized:')} ${modeTag}${chalk.white.bold(truncateText(opt.output, 160))}`
      );
    } else if (cap.error || opt?.error) {
      console.log(`  ${chalk.red('Error:    ')} ${chalk.red(cap.error ?? opt?.error ?? '')}`);
    }
    console.log();
  }

  for (const opt of standaloneVoiceOpts) {
    console.log(
      `${chalk.gray(formatTimestamp(opt.ts))}  ${statusBadge(opt.status)}  ${chalk.cyan(
        opt.event
      )}  ${chalk.gray(formatMs(opt.durationMs))}`
    );
    if (opt.input) {
      console.log(`  ${chalk.yellow('Input:    ')} ${chalk.white(truncateText(opt.input, 140))}`);
    }
    if (opt.output) {
      console.log(
        `  ${chalk.green('Output:   ')} ${chalk.white.bold(truncateText(opt.output, 140))}`
      );
    }
    console.log();
  }
}

function renderGeneralEntries(entries: RuntimeLogEntry[]): void {
  console.log(chalk.cyan.bold(`\n📜 Runtime Logs (${entries.length} entries)\n`));

  for (const entry of entries) {
    const sourceTag = entry.inputSource ? chalk.gray(`(${entry.inputSource})`) : '';
    const modeTag = entry.mode ? chalk.magenta(`[${entry.mode}]`) : '';
    const modelTag =
      entry.event === 'voice_capture' && entry.voice
        ? chalk.cyan(`${entry.voice.engine}/${entry.voice.model}`)
        : entry.provider || entry.model
          ? chalk.gray(`${entry.provider ?? ''}/${entry.model ?? ''}`)
          : '';
    const duration =
      entry.event === 'voice_capture' && entry.voice
        ? chalk.gray(
            `rec ${formatMs(entry.voice.recordingMs)} · stt ${formatMs(entry.voice.transcribeMs)}`
          )
        : chalk.gray(formatMs(entry.durationMs));

    console.log(
      `${chalk.gray(formatTimestamp(entry.ts))}  ${statusBadge(entry.status)}  ${chalk.white.bold(
        entry.event
      )} ${sourceTag} ${modeTag} ${modelTag}  ${duration}`.replace(/\s{3,}/g, '  ')
    );

    if (entry.event === 'voice_capture' && entry.voice?.transcript) {
      console.log(
        `  ${chalk.yellow('ASR:')} ${chalk.white(truncateText(entry.voice.transcript, 140))}`
      );
    } else if (entry.input) {
      console.log(`  ${chalk.gray('In: ')} ${chalk.gray(truncateText(entry.input, 120))}`);
    }

    if (entry.output) {
      console.log(`  ${chalk.green('Out:')} ${chalk.white(truncateText(entry.output, 120))}`);
    }

    if (entry.error) {
      console.log(`  ${chalk.red('Err:')} ${chalk.red(truncateText(entry.error, 140))}`);
    }
  }
  console.log();
}

export function runLogsCommand(logger: RuntimeLogger, options: LogsCommandOptions): void {
  if (options.path) {
    console.log(logger.getLogPath());
    return;
  }

  if (options.clear) {
    logger.clear();
    displayInfo(`Cleared runtime logs at ${logger.getLogPath()}`);
    return;
  }

  let since: Date | undefined;
  if (options.since) {
    since = parseSinceFilter(options.since);
  }

  let limit: number | undefined;
  if (!options.all && !options.stats) {
    if (options.number !== undefined) {
      const parsed = Number.parseInt(options.number, 10);
      if (Number.isNaN(parsed) || parsed < 0) {
        throw new Error(
          `Invalid --number value "${options.number}". Expected a non-negative integer.`
        );
      }
      limit = parsed === 0 ? undefined : parsed;
    } else {
      limit = options.voice ? 40 : 20;
    }
  }

  const query: RuntimeLogQueryOptions = {
    voiceOnly: Boolean(options.voice),
    errorsOnly: Boolean(options.errors),
    since,
    search: options.search,
    limit,
  };

  const entries = logger.readEntries(query);

  if (options.stats) {
    const stats = summarizeRuntimeLogs(entries);
    if (options.json) {
      console.log(JSON.stringify(stats, null, 2));
      return;
    }
    renderStats(stats, logger.getLogPath());
    return;
  }

  if (options.json) {
    console.log(JSON.stringify(entries, null, 2));
    return;
  }

  if (entries.length === 0) {
    displayInfo(`No matching runtime log entries found. Log path: ${logger.getLogPath()}`);
    return;
  }

  if (options.voice) {
    renderVoiceEntries(entries);
  } else {
    renderGeneralEntries(entries);
  }
}
