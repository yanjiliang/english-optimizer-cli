import readline from 'readline';
import { existsSync, statSync } from 'fs';
import { ChildProcess, spawn, spawnSync } from 'child_process';
import chalk from 'chalk';
import { VoiceRecorderName } from '../types';
import { SpinnerStream } from '../utils/spinner';

export type ResolvedRecorder = 'ffmpeg' | 'sox';

export interface AudioInputDevice {
  id: string;
  name: string;
  isDefault?: boolean;
}

export interface RecorderCommand {
  command: string;
  args: string[];
  env?: NodeJS.ProcessEnv;
}

export interface RecorderDeps {
  platform?: NodeJS.Platform;
  spawnSyncFn?: typeof spawnSync;
  spawnFn?: typeof spawn;
  commandExistsFn?: (cmd: string) => boolean;
}

export interface RecordAudioOptions {
  recorder: ResolvedRecorder;
  device?: string;
  maxDurationSeconds?: number;
  stderr?: SpinnerStream;
  stdin?: NodeJS.ReadStream;
  /** Optional hook for tests to control when recording stops or cancels. */
  waitForStop?: (signal: AbortSignal) => Promise<'stop' | 'cancel'>;
  deps?: RecorderDeps;
}

export interface RecordAudioResult {
  cancelled: boolean;
  durationMs: number;
  recorder: ResolvedRecorder;
  audioBytes?: number;
}

const WAV_HEADER_MIN_BYTES = 44;
const RECORDING_TICK_MS = 100;

export function commandExists(
  command: string,
  platform: NodeJS.Platform = process.platform,
  spawnSyncFn: typeof spawnSync = spawnSync
): boolean {
  const checker = platform === 'win32' ? 'where' : 'which';
  const result = spawnSyncFn(checker, [command], { stdio: 'ignore' });
  return !result.error && result.status === 0;
}

function getRecorderInstallHint(platform: NodeJS.Platform): string {
  if (platform === 'darwin') {
    return 'Install ffmpeg via Homebrew: brew install ffmpeg (or brew install sox)';
  }
  if (platform === 'win32') {
    return 'Install ffmpeg via winget/scoop: winget install Gyan.FFmpeg';
  }
  return 'Install ffmpeg or sox via your package manager (e.g. sudo apt install ffmpeg)';
}

/** Resolve which local audio recorder binary to use. */
export function detectRecorder(
  preferred: VoiceRecorderName = 'auto',
  deps: RecorderDeps = {}
): ResolvedRecorder {
  const platform = deps.platform ?? process.platform;
  const hasCmd =
    deps.commandExistsFn ??
    ((cmd: string) => commandExists(cmd, platform, deps.spawnSyncFn ?? spawnSync));

  if (preferred === 'ffmpeg') {
    if (hasCmd('ffmpeg')) {
      return 'ffmpeg';
    }
    throw new Error(`Audio recorder "ffmpeg" not found. ${getRecorderInstallHint(platform)}`);
  }

  if (preferred === 'sox') {
    if (hasCmd('rec')) {
      return 'sox';
    }
    throw new Error(
      `Audio recorder "sox" (rec) not found. ${
        platform === 'darwin'
          ? 'Install via Homebrew: brew install sox'
          : getRecorderInstallHint(platform)
      }`
    );
  }

  // 'auto': prefer ffmpeg (consistent cross-platform & handles macOS :default mic cleanly)
  if (hasCmd('ffmpeg')) {
    return 'ffmpeg';
  }
  if (hasCmd('rec')) {
    return 'sox';
  }

  throw new Error(
    `No local audio recorder found (checked: ffmpeg, sox/rec). ${getRecorderInstallHint(platform)}`
  );
}

/** Build command + args to capture 16kHz mono 16-bit PCM WAV audio. */
export function buildRecorderCommand(
  recorder: ResolvedRecorder,
  outputPath: string,
  options: {
    device?: string;
    maxDurationSeconds?: number;
    platform?: NodeJS.Platform;
  } = {}
): RecorderCommand {
  const platform = options.platform ?? process.platform;
  const maxDuration = options.maxDurationSeconds ?? 120;
  const device = options.device?.trim();

  if (recorder === 'sox') {
    return {
      command: 'rec',
      args: [
        '-q',
        '-r',
        '16000',
        '-c',
        '1',
        '-b',
        '16',
        outputPath,
        'trim',
        '0',
        String(maxDuration),
      ],
      ...(device ? { env: { ...process.env, AUDIODEV: device } } : {}),
    };
  }

  let inputArgs: string[];
  if (platform === 'darwin') {
    const normalizedDevice = device ? (device.startsWith(':') ? device : `:${device}`) : ':default';
    inputArgs = ['-f', 'avfoundation', '-i', normalizedDevice];
  } else if (platform === 'win32') {
    const normalizedDevice = device
      ? device.startsWith('audio=')
        ? device
        : `audio=${device}`
      : 'audio=default';
    inputArgs = ['-f', 'dshow', '-i', normalizedDevice];
  } else {
    inputArgs = ['-f', 'pulse', '-i', device || 'default'];
  }

  return {
    command: 'ffmpeg',
    args: [
      '-y',
      '-hide_banner',
      '-loglevel',
      'error',
      ...inputArgs,
      '-ar',
      '16000',
      '-ac',
      '1',
      '-c:a',
      'pcm_s16le',
      '-t',
      String(maxDuration),
      outputPath,
    ],
  };
}

/** Parse macOS `ffmpeg -f avfoundation -list_devices true -i ""` audio device lines. */
export function parseAvfoundationAudioDevices(stderrOutput: string): AudioInputDevice[] {
  const devices: AudioInputDevice[] = [];
  const lines = stderrOutput.split(/\r?\n/);
  let inAudioSection = false;

  for (const line of lines) {
    if (line.includes('AVFoundation audio devices:')) {
      inAudioSection = true;
      continue;
    }
    if (!inAudioSection) {
      continue;
    }
    if (line.includes('AVFoundation video devices:')) {
      inAudioSection = false;
      continue;
    }

    const match = line.match(/\[(\d+)\]\s+(.+)$/);
    if (match) {
      devices.push({
        id: `:${match[1]}`,
        name: match[2].trim(),
      });
    } else if (devices.length > 0 && /error opening input/i.test(line)) {
      break;
    }
  }

  return devices;
}

/** List detected local audio input devices (best-effort; macOS ffmpeg and Linux PulseAudio). */
export function listAudioInputDevices(deps: RecorderDeps = {}): AudioInputDevice[] {
  const platform = deps.platform ?? process.platform;
  const spawnSyncFn = deps.spawnSyncFn ?? spawnSync;
  const hasCmd =
    deps.commandExistsFn ?? ((cmd: string) => commandExists(cmd, platform, spawnSyncFn));

  if (platform === 'darwin' && hasCmd('ffmpeg')) {
    const res = spawnSyncFn(
      'ffmpeg',
      ['-hide_banner', '-f', 'avfoundation', '-list_devices', 'true', '-i', ''],
      { encoding: 'utf-8' }
    );
    const devices = parseAvfoundationAudioDevices(res.stderr || '');

    if (devices.length > 0 && hasCmd('SwitchAudioSource')) {
      const defRes = spawnSyncFn('SwitchAudioSource', ['-c', '-t', 'input'], {
        encoding: 'utf-8',
      });
      const defaultName = (defRes.stdout || '').trim();
      if (defaultName) {
        for (const device of devices) {
          if (device.name === defaultName) {
            device.isDefault = true;
          }
        }
      }
    }

    return devices;
  }

  if (platform === 'linux' && hasCmd('pactl')) {
    const res = spawnSyncFn('pactl', ['list', 'short', 'sources'], { encoding: 'utf-8' });
    if (res.status === 0 && res.stdout) {
      const devices: AudioInputDevice[] = [];
      for (const line of res.stdout.split(/\r?\n/)) {
        const cols = line.trim().split(/\t+/);
        if (cols.length >= 2 && !cols[1].endsWith('.monitor')) {
          devices.push({ id: cols[1], name: cols[1] });
        }
      }
      return devices;
    }
  }

  return [];
}

function waitForRecordingKeypress(
  stdin: NodeJS.ReadStream,
  signal: AbortSignal
): Promise<'stop' | 'cancel'> {
  return new Promise((resolve) => {
    if (signal.aborted) {
      resolve('stop');
      return;
    }

    readline.emitKeypressEvents(stdin);
    const canSetRaw = typeof stdin.setRawMode === 'function';
    const wasRaw = Boolean(stdin.isRaw);
    if (canSetRaw) {
      stdin.setRawMode(true);
    }
    stdin.resume();

    let settled = false;
    const cleanup = () => {
      stdin.off('keypress', onKeypress);
      signal.removeEventListener('abort', onAbort);
      if (canSetRaw) {
        stdin.setRawMode(wasRaw);
      }
      stdin.pause();
    };

    const finish = (outcome: 'stop' | 'cancel') => {
      if (settled) {
        return;
      }
      settled = true;
      cleanup();
      resolve(outcome);
    };

    const onAbort = () => finish('stop');

    const onKeypress = (str: string | undefined, key?: readline.Key) => {
      if ((key?.ctrl && key.name === 'c') || key?.name === 'escape' || str?.toLowerCase() === 'q') {
        finish('cancel');
        return;
      }
      if (key?.name === 'return' || key?.name === 'enter' || key?.name === 'space' || str === ' ') {
        finish('stop');
      }
    };

    signal.addEventListener('abort', onAbort, { once: true });
    stdin.on('keypress', onKeypress);
  });
}

function stopRecorderProcess(
  child: ChildProcess,
  recorder: ResolvedRecorder,
  cancelled: boolean
): void {
  if (child.exitCode !== null || child.signalCode !== null) {
    return;
  }

  try {
    if (!cancelled && recorder === 'ffmpeg' && child.stdin && !child.stdin.destroyed) {
      child.stdin.write('q\n');
      child.stdin.end();
    } else {
      child.kill('SIGINT');
    }
  } catch {
    try {
      child.kill('SIGTERM');
    } catch {
      // Ignore already-exited child
    }
  }
}

function formatRecordingError(stderrOutput: string, platform: NodeJS.Platform): string {
  const detail = stderrOutput.trim();
  const permissionHint =
    platform === 'darwin' &&
    /permission|not authorized|operation not permitted|input\/output error/i.test(detail)
      ? ' Grant Microphone permission to your terminal app in System Settings -> Privacy & Security -> Microphone.'
      : '';

  if (detail) {
    return `Audio recording failed: ${detail}${permissionHint}`;
  }
  return `No audio was captured from the microphone.${permissionHint}`;
}

/**
 * Record audio from the local microphone into a 16kHz mono WAV file until the
 * user presses Enter/Space (or Esc/Ctrl+C to cancel), or `maxDurationSeconds` elapses.
 */
export async function recordAudio(
  outputPath: string,
  options: RecordAudioOptions
): Promise<RecordAudioResult> {
  const platform = options.deps?.platform ?? process.platform;
  const spawnFn = options.deps?.spawnFn ?? spawn;
  const stderr = options.stderr ?? process.stderr;
  const stdin = options.stdin ?? process.stdin;

  if (!options.waitForStop && !stdin.isTTY) {
    throw new Error('Voice recording requires an interactive terminal (TTY).');
  }

  const cmd = buildRecorderCommand(options.recorder, outputPath, {
    device: options.device,
    maxDurationSeconds: options.maxDurationSeconds,
    platform,
  });

  const startedAt = Date.now();
  const child = spawnFn(cmd.command, cmd.args, {
    stdio: ['pipe', 'ignore', 'pipe'],
    ...(cmd.env ? { env: cmd.env } : {}),
  });

  let stderrOutput = '';
  child.stderr?.on('data', (chunk: Buffer | string) => {
    stderrOutput += typeof chunk === 'string' ? chunk : chunk.toString('utf-8');
  });

  const abortController = new AbortController();
  let childExited = false;
  let spawnError: Error | undefined;

  const childClosed = new Promise<void>((resolve) => {
    child.on('error', (err) => {
      spawnError = err;
      childExited = true;
      abortController.abort();
      resolve();
    });
    child.on('close', () => {
      childExited = true;
      abortController.abort();
      resolve();
    });
  });

  let rendered = false;
  const renderTimer = () => {
    if (!stderr.isTTY) {
      return;
    }
    const elapsed = ((Date.now() - startedAt) / 1000).toFixed(1);
    stderr.write(
      `\r\x1b[K${chalk.red('●')} ${chalk.white.bold(`Recording... ${elapsed}s`)} ${chalk.gray(
        '(Enter / Space to stop · Esc / Ctrl+C to cancel)'
      )}`
    );
    rendered = true;
  };

  const clearTimerLine = () => {
    if (rendered) {
      stderr.write('\r\x1b[K');
      rendered = false;
    }
  };

  renderTimer();
  const timer = stderr.isTTY ? setInterval(renderTimer, RECORDING_TICK_MS) : undefined;
  timer?.unref();

  let userAction: 'stop' | 'cancel' = 'stop';
  try {
    userAction = options.waitForStop
      ? await options.waitForStop(abortController.signal)
      : await waitForRecordingKeypress(stdin, abortController.signal);
  } finally {
    if (timer) {
      clearInterval(timer);
    }
    clearTimerLine();
  }

  const durationMs = Date.now() - startedAt;

  if (!childExited) {
    stopRecorderProcess(child, options.recorder, userAction === 'cancel');
    const sigintTimer = setTimeout(() => {
      if (!childExited) {
        try {
          child.kill('SIGINT');
        } catch {
          // Ignore
        }
      }
    }, 2000);
    const sigkillTimer = setTimeout(() => {
      if (!childExited) {
        try {
          child.kill('SIGKILL');
        } catch {
          // Ignore
        }
      }
    }, 4000);
    sigintTimer.unref();
    sigkillTimer.unref();

    await childClosed;
    clearTimeout(sigintTimer);
    clearTimeout(sigkillTimer);
  } else {
    await childClosed;
  }

  if (spawnError) {
    throw new Error(`Failed to launch "${cmd.command}": ${spawnError.message}`);
  }

  if (userAction === 'cancel') {
    return {
      cancelled: true,
      durationMs,
      recorder: options.recorder,
    };
  }

  const audioBytes = existsSync(outputPath) ? statSync(outputPath).size : 0;
  const hasAudio = audioBytes > WAV_HEADER_MIN_BYTES;
  if (!hasAudio) {
    throw new Error(formatRecordingError(stderrOutput, platform));
  }

  return {
    cancelled: false,
    durationMs,
    recorder: options.recorder,
    audioBytes,
  };
}
