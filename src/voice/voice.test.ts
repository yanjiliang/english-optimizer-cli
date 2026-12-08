import { describe, it, expect, vi } from 'vitest';
import { existsSync, mkdtempSync, rmSync, writeFileSync } from 'fs';
import { dirname, join } from 'path';
import { tmpdir } from 'os';
import { DEFAULT_CONFIG } from '../config/config';
import { RuntimeLogger } from '../logging/runtime-logger';
import {
  applyTranscriptReplacements,
  buildInitialPrompt,
  buildRecorderCommand,
  buildTranscribeCommand,
  captureVoiceInput,
  checkVoiceEnvironment,
  cleanTranscript,
  DEFAULT_VOICE_INITIAL_PROMPT,
  detectLocalEngine,
  detectRecorder,
  extractDetectedLanguage,
  parseAvfoundationAudioDevices,
  resolveMlxWhisperModel,
  resolveWhisperCppModelPath,
} from './index';

describe('voice recorder', () => {
  describe('detectRecorder', () => {
    it('prefers ffmpeg in auto mode and falls back to sox/rec', () => {
      expect(
        detectRecorder('auto', {
          platform: 'darwin',
          commandExistsFn: (cmd) => cmd === 'ffmpeg' || cmd === 'rec',
        })
      ).toBe('ffmpeg');

      expect(
        detectRecorder('auto', {
          platform: 'darwin',
          commandExistsFn: (cmd) => cmd === 'rec',
        })
      ).toBe('sox');
    });

    it('throws helpful error when requested or any recorder is missing', () => {
      expect(() =>
        detectRecorder('auto', {
          platform: 'darwin',
          commandExistsFn: () => false,
        })
      ).toThrow(/brew install ffmpeg/);

      expect(() =>
        detectRecorder('sox', {
          platform: 'darwin',
          commandExistsFn: (cmd) => cmd === 'ffmpeg',
        })
      ).toThrow(/brew install sox/);
    });
  });

  describe('buildRecorderCommand', () => {
    it('uses :default on macOS ffmpeg and normalizes explicit device ids', () => {
      const def = buildRecorderCommand('ffmpeg', '/tmp/a.wav', {
        platform: 'darwin',
        maxDurationSeconds: 90,
      });
      expect(def.command).toBe('ffmpeg');
      expect(def.args).toContain('avfoundation');
      expect(def.args).toContain(':default');
      expect(def.args).toContain('90');
      expect(def.args[def.args.length - 1]).toBe('/tmp/a.wav');

      const byIdx = buildRecorderCommand('ffmpeg', '/tmp/a.wav', {
        platform: 'darwin',
        device: '2',
      });
      expect(byIdx.args).toContain(':2');

      const prefixed = buildRecorderCommand('ffmpeg', '/tmp/a.wav', {
        platform: 'darwin',
        device: ':1',
      });
      expect(prefixed.args).toContain(':1');
    });

    it('builds Linux pulse, Windows dshow, and sox commands properly', () => {
      const linux = buildRecorderCommand('ffmpeg', '/tmp/a.wav', { platform: 'linux' });
      expect(linux.args).toContain('pulse');
      expect(linux.args).toContain('default');

      const win = buildRecorderCommand('ffmpeg', 'C:\\tmp\\a.wav', {
        platform: 'win32',
        device: 'Microphone',
      });
      expect(win.args).toContain('dshow');
      expect(win.args).toContain('audio=Microphone');

      const sox = buildRecorderCommand('sox', '/tmp/a.wav', {
        platform: 'darwin',
        device: 'hw:1,0',
        maxDurationSeconds: 60,
      });
      expect(sox.command).toBe('rec');
      expect(sox.args).toContain('/tmp/a.wav');
      expect(sox.args).toContain('60');
      expect(sox.env?.AUDIODEV).toBe('hw:1,0');
    });
  });

  describe('parseAvfoundationAudioDevices', () => {
    it('extracts audio devices only and ignores video devices and errors', () => {
      const stderr = [
        '[AVFoundation indev @ 0x1] AVFoundation video devices:',
        '[AVFoundation indev @ 0x1] [0] MacBook Pro Camera',
        '[AVFoundation indev @ 0x1] [1] Capture screen 0',
        '[AVFoundation indev @ 0x1] AVFoundation audio devices:',
        '[AVFoundation indev @ 0x1] [0] BlackHole 2ch',
        '[AVFoundation indev @ 0x1] [1] MacBook Pro Microphone',
        '[AVFoundation indev @ 0x1] [2] EarPods Microphone',
        'Error opening input file .',
      ].join('\n');

      expect(parseAvfoundationAudioDevices(stderr)).toEqual([
        { id: ':0', name: 'BlackHole 2ch' },
        { id: ':1', name: 'MacBook Pro Microphone' },
        { id: ':2', name: 'EarPods Microphone' },
      ]);
    });
  });
});

describe('local Whisper transcriber', () => {
  describe('model path & alias resolution', () => {
    it('resolves ggml model files from standard directories and turbo alias', () => {
      const existing = new Set([
        '/Users/tester/.english-optimizer/models/ggml-small.bin',
        '/opt/homebrew/share/whisper-cpp/ggml-large-v3-turbo.bin',
      ]);
      const deps = {
        homeDir: '/Users/tester',
        existsSyncFn: (p: string) => existing.has(p),
      };

      expect(resolveWhisperCppModelPath({ model: 'small' }, deps)).toBe(
        '/Users/tester/.english-optimizer/models/ggml-small.bin'
      );
      expect(resolveWhisperCppModelPath({ model: 'turbo' }, deps)).toBe(
        '/opt/homebrew/share/whisper-cpp/ggml-large-v3-turbo.bin'
      );
      expect(resolveWhisperCppModelPath({ model: 'medium' }, deps)).toBeUndefined();
    });

    it('throws when explicit modelPath does not exist', () => {
      expect(() =>
        resolveWhisperCppModelPath(
          { model: 'small', modelPath: '/nonexistent/ggml-small.bin' },
          { existsSyncFn: () => false }
        )
      ).toThrow(/voice\.modelPath does not exist/);
    });

    it('maps short Whisper names to MLX Community repos and preserves explicit repo ids', () => {
      expect(resolveMlxWhisperModel('small', () => false)).toBe('mlx-community/whisper-small-mlx');
      expect(resolveMlxWhisperModel('turbo', () => false)).toBe(
        'mlx-community/whisper-large-v3-turbo'
      );
      expect(resolveMlxWhisperModel('custom/my-whisper', () => false)).toBe('custom/my-whisper');
    });
  });

  describe('detectLocalEngine', () => {
    it('prefers whisper-cli when model exists, otherwise falls back to mlx_whisper or whisper', () => {
      const withCppModel = detectLocalEngine(
        { engine: 'auto', model: 'small' },
        {
          homeDir: '/Users/tester',
          commandExistsFn: (cmd) => cmd === 'whisper-cli' || cmd === 'whisper',
          existsSyncFn: (p) => p === '/Users/tester/.english-optimizer/models/ggml-small.bin',
        }
      );
      expect(withCppModel).toEqual({
        engine: 'whisper-cli',
        model: 'ggml-small.bin',
        modelPath: '/Users/tester/.english-optimizer/models/ggml-small.bin',
      });

      // whisper-cli installed without ggml .bin model -> gracefully falls back to whisper
      const fallbackToWhisper = detectLocalEngine(
        { engine: 'auto', model: 'small' },
        {
          homeDir: '/Users/tester',
          commandExistsFn: (cmd) => cmd === 'whisper-cli' || cmd === 'whisper',
          existsSyncFn: () => false,
        }
      );
      expect(fallbackToWhisper).toEqual({ engine: 'whisper', model: 'small' });

      // mlx_whisper preferred over python whisper
      const prefersMlx = detectLocalEngine(
        { engine: 'auto', model: 'small' },
        {
          commandExistsFn: (cmd) => cmd === 'mlx_whisper' || cmd === 'whisper',
          existsSyncFn: () => false,
        }
      );
      expect(prefersMlx).toEqual({
        engine: 'mlx_whisper',
        model: 'mlx-community/whisper-small-mlx',
      });
    });

    it('gives clear model hint when only whisper-cli is installed without ggml model', () => {
      expect(() =>
        detectLocalEngine(
          { engine: 'auto', model: 'small' },
          {
            commandExistsFn: (cmd) => cmd === 'whisper-cli',
            existsSyncFn: () => false,
          }
        )
      ).toThrow(/ggml-small\.bin/);
    });

    it('gives clear install instructions when no local Whisper CLI is installed', () => {
      expect(() =>
        detectLocalEngine(
          { engine: 'auto', model: 'small' },
          { platform: 'darwin', commandExistsFn: () => false }
        )
      ).toThrow(/brew install openai-whisper/);
    });
  });

  describe('buildInitialPrompt & applyTranscriptReplacements & extractDetectedLanguage', () => {
    it('builds default bilingual developer prompt and appends deduplicated vocabulary', () => {
      expect(buildInitialPrompt({})).toBe(DEFAULT_VOICE_INITIAL_PROMPT);

      const withVocab = buildInitialPrompt({ vocabulary: ['Strata', 'Qwen', 'strata', ''] });
      expect(withVocab).toContain(DEFAULT_VOICE_INITIAL_PROMPT);
      expect(withVocab).toContain('补充术语：Strata, Qwen。');

      expect(buildInitialPrompt({ initialPrompt: '' })).toBeUndefined();
      expect(buildInitialPrompt({ initialPrompt: '', vocabulary: ['Magpie'] })).toBe(
        '常用术语：Magpie。'
      );
      expect(buildInitialPrompt({ initialPrompt: 'Custom prompt' })).toBe('Custom prompt');
    });

    it('applies post-ASR replacements longest-first without corrupting substrings of English words', () => {
      const res = applyTranscriptReplacements(
        '推送到原厂，提交 pr 到大地分支，不影响 production 和大地',
        {
          原厂: '远端',
          pr: 'PR',
          大地分支: 'dev 分支',
          大地: 'dev',
        }
      );

      expect(res.text).toBe('推送到远端，提交 PR 到dev 分支，不影响 production 和dev');
      expect(res.applied).toEqual([
        { from: '大地分支', to: 'dev 分支' },
        { from: '原厂', to: '远端' },
        { from: 'pr', to: 'PR' },
        { from: '大地', to: 'dev' },
      ]);
    });

    it('parses detected language from whisper and whisper-cli output', () => {
      expect(extractDetectedLanguage('Detected language: Chinese\n100%|###|')).toBe('Chinese');
      expect(extractDetectedLanguage('whisper_full: auto-detected language: zh (p = 0.99)')).toBe(
        'zh'
      );
      expect(extractDetectedLanguage('no language line')).toBeUndefined();
    });
  });

  describe('buildTranscribeCommand', () => {
    it('builds correct command specs with initial prompt and accuracy flags for all 3 engines', () => {
      const pySpec = buildTranscribeCommand(
        { engine: 'whisper', model: 'turbo' },
        '/tmp/in/input.wav',
        '/tmp/out',
        'zh',
        'Git, PR, dev'
      );
      expect(pySpec.command).toBe('whisper');
      expect(pySpec.args).toContain('--fp16');
      expect(pySpec.args).toContain('--condition_on_previous_text');
      expect(pySpec.args).toContain('--language');
      expect(pySpec.args).toContain('zh');
      expect(pySpec.args).toContain('--initial_prompt');
      expect(pySpec.args).toContain('Git, PR, dev');
      expect(pySpec.args).toContain('--carry_initial_prompt');
      expect(pySpec.args).toContain('True');
      expect(pySpec.outputFile).toBe('/tmp/out/input.txt');

      const pyAuto = buildTranscribeCommand(
        { engine: 'whisper', model: 'small' },
        '/tmp/in/input.wav',
        '/tmp/out',
        'auto'
      );
      expect(pyAuto.args).not.toContain('--language');
      expect(pyAuto.args).not.toContain('--initial_prompt');

      const mlxSpec = buildTranscribeCommand(
        { engine: 'mlx_whisper', model: 'mlx-community/whisper-small-mlx' },
        '/tmp/in/input.wav',
        '/tmp/out',
        'en',
        'Git, PR'
      );
      expect(mlxSpec.command).toBe('mlx_whisper');
      expect(mlxSpec.args).toContain('--output-format');
      expect(mlxSpec.args).toContain('--language');
      expect(mlxSpec.args).toContain('--condition-on-previous-text');
      expect(mlxSpec.args).toContain('--initial-prompt');
      expect(mlxSpec.args).toContain('Git, PR');
      expect(mlxSpec.outputFile).toBe('/tmp/out/input.txt');

      const cppSpec = buildTranscribeCommand(
        { engine: 'whisper-cli', model: 'ggml-small.bin', modelPath: '/models/ggml-small.bin' },
        '/tmp/in/input.wav',
        '/tmp/out',
        'auto',
        'Git, PR'
      );
      expect(cppSpec.command).toBe('whisper-cli');
      expect(cppSpec.args).toEqual([
        '-m',
        '/models/ggml-small.bin',
        '-f',
        '/tmp/in/input.wav',
        '-nt',
        '-otxt',
        '-of',
        '/tmp/out/transcript',
        '-l',
        'auto',
        '--prompt',
        'Git, PR',
      ]);
      expect(cppSpec.outputFile).toBe('/tmp/out/transcript.txt');
    });
  });

  describe('cleanTranscript', () => {
    it('removes blank-audio markers and joins bilingual lines cleanly', () => {
      expect(cleanTranscript('  [BLANK_AUDIO]  \n')).toBe('');
      expect(cleanTranscript('(silence)\n')).toBe('');
      expect(cleanTranscript('这个需求今天能做完，\n明天提测。\n')).toBe(
        '这个需求今天能做完，明天提测。'
      );
      expect(cleanTranscript('Hello everyone,\nlet us ship this PR today.\n')).toBe(
        'Hello everyone, let us ship this PR today.'
      );
    });
  });
});

describe('captureVoiceInput and checkVoiceEnvironment', () => {
  it('captures, transcribes, logs telemetry, and cleans up temp audio directory', async () => {
    let recordedPath = '';
    const logDir = mkdtempSync(join(tmpdir(), 'cao-voice-log-'));
    const runtimeLogger = new RuntimeLogger({
      enabled: true,
      logPath: join(logDir, 'runtime.jsonl'),
      maxSizeMb: 10,
    });

    try {
      const transcribeFn = vi.fn(async (audioPath: string) => {
        expect(existsSync(audioPath)).toBe(true);
        return {
          text: '帮我给这个 PR 加个判空',
          rawText: '帮我给这个平安加个判空',
          replacementsApplied: [{ from: '平安', to: 'PR' }],
          detectedLanguage: 'Chinese',
          initialPromptUsed: true,
          engine: 'whisper' as const,
          model: 'turbo',
          durationMs: 420,
        };
      });

      const result = await captureVoiceInput(DEFAULT_CONFIG.voice, {
        quiet: true,
        runtimeLogger,
        runId: 'run-123',
        detectRecorderFn: () => 'ffmpeg',
        detectEngineFn: () => ({ engine: 'whisper', model: 'turbo' }),
        recordFn: async (outputPath) => {
          recordedPath = outputPath;
          writeFileSync(outputPath, Buffer.alloc(128));
          return { cancelled: false, durationMs: 1500, recorder: 'ffmpeg', audioBytes: 128 };
        },
        transcribeFn,
      });

      expect(result).toEqual({
        cancelled: false,
        text: '帮我给这个 PR 加个判空',
        rawText: '帮我给这个平安加个判空',
        replacementsApplied: [{ from: '平安', to: 'PR' }],
        detectedLanguage: 'Chinese',
        initialPromptUsed: true,
        audioBytes: 128,
        engine: 'whisper',
        model: 'turbo',
        recorder: 'ffmpeg',
        recordingMs: 1500,
        transcribeMs: 420,
      });
      expect(transcribeFn).toHaveBeenCalledTimes(1);
      expect(existsSync(dirname(recordedPath))).toBe(false);

      const entries = runtimeLogger.readEntries();
      expect(entries).toHaveLength(1);
      expect(entries[0].runId).toBe('run-123');
      expect(entries[0].event).toBe('voice_capture');
      expect(entries[0].status).toBe('ok');
      expect(entries[0].voice?.rawTranscript).toBe('帮我给这个平安加个判空');
      expect(entries[0].voice?.transcript).toBe('帮我给这个 PR 加个判空');
      expect(entries[0].voice?.replacementsApplied).toEqual([{ from: '平安', to: 'PR' }]);
    } finally {
      rmSync(logDir, { recursive: true, force: true });
    }
  });

  it('skips transcription and cleans up temp directory when user cancels recording', async () => {
    let recordedPath = '';
    const transcribeFn = vi.fn();

    const result = await captureVoiceInput(DEFAULT_CONFIG.voice, {
      quiet: true,
      detectRecorderFn: () => 'ffmpeg',
      detectEngineFn: () => ({ engine: 'whisper', model: 'small' }),
      recordFn: async (outputPath) => {
        recordedPath = outputPath;
        return { cancelled: true, durationMs: 300, recorder: 'ffmpeg' };
      },
      transcribeFn,
    });

    expect(result.cancelled).toBe(true);
    expect(result.text).toBe('');
    expect(transcribeFn).not.toHaveBeenCalled();
    expect(existsSync(dirname(recordedPath))).toBe(false);
  });

  it('fails fast before recording if no local Whisper engine is available', async () => {
    const recordFn = vi.fn();

    await expect(
      captureVoiceInput(DEFAULT_CONFIG.voice, {
        quiet: true,
        detectRecorderFn: () => 'ffmpeg',
        detectEngineFn: () => {
          throw new Error('No local Whisper engine found');
        },
        recordFn,
      })
    ).rejects.toThrow(/No local Whisper engine found/);

    expect(recordFn).not.toHaveBeenCalled();
  });

  it('reports installed recorders and engines in checkVoiceEnvironment', () => {
    const status = checkVoiceEnvironment(DEFAULT_CONFIG.voice, {
      platform: 'linux',
      commandExistsFn: (cmd) => cmd === 'ffmpeg' || cmd === 'whisper',
    });

    expect(status.recorder).toBe('ffmpeg');
    expect(status.availableRecorders).toEqual(['ffmpeg']);
    expect(status.engine).toEqual({ engine: 'whisper', model: 'turbo' });
    expect(status.availableEngines).toEqual(['whisper']);
  });
});
