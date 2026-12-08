#!/usr/bin/env node

import { Command } from 'commander';
import chalk from 'chalk';
import axios from 'axios';
import { randomUUID } from 'crypto';
import { basename } from 'path';
import { spawnSync } from 'child_process';
import {
  applyCliOverrides,
  configManager,
  ConfigManager,
  sanitizeConfigForDisplay,
  validateProviderConfig,
} from './config/config';
import { createProvider } from './ai/provider';
import { Optimizer } from './core/optimizer';
import { InteractiveEditor } from './core/editor';
import { InstantEditor } from './core/instant-editor';
import { resolveOneShotInput, runOneShot } from './core/oneshot';
import { BatchProcessor } from './core/batch';
import { HistoryLogger } from './history/logger';
import { runHistoryCommand } from './history/commands';
import { CustomPromptLoader } from './prompts/custom';
import {
  addCustomPrompt,
  listCustomPrompts,
  removeCustomPrompt,
  showCustomPrompt,
} from './prompts/commands';
import { normalizeModeName } from './prompts/resolver';
import {
  CliConfigOverrides,
  Config,
  CustomPrompt,
  VOICE_ENGINES,
  VOICE_RECORDERS,
  VoiceConfig,
  VoiceEngineName,
  VoiceRecorderName,
} from './types';
import { displayError, displayInfo } from './utils/display';
import { runLogsCommand, RuntimeLogger } from './logging';
import { captureVoiceInput, checkVoiceEnvironment } from './voice';
import packageJson from '../package.json';

const PACKAGE_NAME = 'english-optimizer-cli';
const PACKAGE_VERSION = packageJson.version;

const invokedBin = basename(process.argv[1] || '');
const CLI_NAME = invokedBin === 'eopt' ? 'eopt' : 'cao';

const program = new Command();

program
  .name(CLI_NAME)
  .description('CLI tool to help non-native English speakers improve their writing using AI')
  .version(PACKAGE_VERSION)
  .addHelpText(
    'after',
    `
Examples:
  $ ${CLI_NAME}                                   Start interactive mode (with /m, /v, /why, /star)
  $ ${CLI_NAME} "这个需求今天能做完，明天提测"      One-shot translate & copy to clipboard
  $ ${CLI_NAME} -m pr "这里会有空指针，加个判空"    Polite PR / code review comment
  $ ${CLI_NAME} -m commit "修复登录过期跳转问题"    Generate Conventional Commit message
  $ ${CLI_NAME} -v "明天能上线吗"                  Generate 3 tone variants (Casual / Neutral / Formal)
  $ ${CLI_NAME} -e "it's works very good"         Optimize with word diff & Chinese explanation
  $ ${CLI_NAME} -x                                Optimize clipboard contents and copy back
  $ ${CLI_NAME} voice                             Record voice locally (Whisper) & optimize
  $ ${CLI_NAME} --voice -m pr                     Speak a PR comment, optimize & copy
  $ ${CLI_NAME} voice --check                     Check local mic recorder & Whisper setup
  $ ${CLI_NAME} logs --stats                      Show runtime latency & voice accuracy stats
  $ ${CLI_NAME} logs --voice                      Review recent voice transcripts for tuning
  $ echo "fix bug pls" | ${CLI_NAME} -m concise   Optimize piped stdin
  $ pbpaste | ${CLI_NAME} --raw | pbcopy          Clean pipeline (raw text only on stdout)
  $ ${CLI_NAME} batch README.md --dry-run         Preview Markdown-safe chunked diff
  $ ${CLI_NAME} history --starred --export pb.md  Export starred phrasebook to Markdown
  $ ${CLI_NAME} start --help                      Show all start/one-shot options
`
  );

function extractOverrides(options: { provider?: string; model?: string }): CliConfigOverrides {
  return {
    provider: options.provider as CliConfigOverrides['provider'],
    model: options.model,
  };
}

interface VoiceCliOptions {
  lang?: string;
  voiceModel?: string;
  engine?: string;
  recorder?: string;
  device?: string;
}

function applyVoiceOverrides(base: VoiceConfig, options: VoiceCliOptions): VoiceConfig {
  const next: VoiceConfig = { ...base };

  if (options.lang?.trim()) {
    next.language = options.lang.trim();
  }
  if (options.voiceModel?.trim()) {
    next.model = options.voiceModel.trim();
  }
  if (options.device?.trim()) {
    next.device = options.device.trim();
  }
  if (options.engine?.trim()) {
    const eng = options.engine.trim();
    if (!(VOICE_ENGINES as readonly string[]).includes(eng)) {
      throw new Error(
        `Invalid voice engine "${eng}". Expected one of: ${VOICE_ENGINES.join(', ')}.`
      );
    }
    next.engine = eng as VoiceEngineName;
  }
  if (options.recorder?.trim()) {
    const rec = options.recorder.trim();
    if (!(VOICE_RECORDERS as readonly string[]).includes(rec)) {
      throw new Error(
        `Invalid voice recorder "${rec}". Expected one of: ${VOICE_RECORDERS.join(', ')}.`
      );
    }
    next.recorder = rec as VoiceRecorderName;
  }

  return next;
}

async function runVoiceOneShot(params: {
  config: Config;
  voiceConfig: VoiceConfig;
  optimizer: Optimizer;
  runtimeLogger?: RuntimeLogger;
  customPrompts?: CustomPrompt[];
  options: {
    mode?: string;
    raw?: boolean;
    copy?: boolean;
    stream?: boolean;
    explain?: boolean;
    variants?: boolean;
    diff?: boolean;
  };
}): Promise<void> {
  const isRaw = Boolean(params.options.raw || !process.stdout.isTTY);
  const runId = randomUUID();
  const voiceResult = await captureVoiceInput(params.voiceConfig, {
    quiet: isRaw,
    runtimeLogger: params.runtimeLogger,
    runId,
  });

  if (voiceResult.cancelled) {
    if (!isRaw) {
      displayInfo('Voice recording cancelled.');
    }
    return;
  }

  if (!voiceResult.text) {
    throw new Error(
      'No speech detected. Try speaking closer to the microphone or run "cao voice --devices".'
    );
  }

  if (!isRaw) {
    const meta = `${voiceResult.engine}/${voiceResult.model} · ${(
      voiceResult.transcribeMs / 1000
    ).toFixed(1)}s`;
    process.stderr.write(
      chalk.cyan(`🎙️  Recognized (${meta}): `) + chalk.white(voiceResult.text) + '\n'
    );
    if (voiceResult.replacementsApplied && voiceResult.replacementsApplied.length > 0) {
      const applied = voiceResult.replacementsApplied.map((r) => `${r.from}→${r.to}`).join(', ');
      process.stderr.write(chalk.gray(`  ↳ Applied ASR fixes: ${applied}\n`));
    }
    process.stderr.write('\n');
  }

  await runOneShot({
    text: voiceResult.text,
    optimizer: params.optimizer,
    mode: params.options.mode,
    useYAMLPrompt: params.config.features.useYAMLPrompt,
    customPrompts: params.customPrompts,
    raw: Boolean(params.options.raw),
    copy: params.options.copy,
    stream: params.options.stream,
    explain: Boolean(params.options.explain),
    variants: Boolean(params.options.variants),
    diff: Boolean(params.options.diff),
    fromVoice: params.voiceConfig.asrContextHint,
    inputSource: 'voice',
    runtimeLogger: params.runtimeLogger,
    runId,
  });
}

function getCustomPromptLoader(): CustomPromptLoader {
  const config = configManager.getConfig();
  ConfigManager.ensureConfigDir();
  return new CustomPromptLoader(config.features.customPromptsPath);
}

function openFileInEditor(filePath: string): boolean {
  const editorCmd = (
    process.env.VISUAL ||
    process.env.EDITOR ||
    (process.platform === 'win32' ? 'notepad' : 'vi')
  ).trim();
  const [bin, ...editorArgs] = editorCmd.split(/\s+/);
  const result = spawnSync(bin, [...editorArgs, filePath], { stdio: 'inherit' });
  return !result.error && result.status === 0;
}

program
  .command('start', { isDefault: true })
  .description('Start interactive mode, or optimize text directly via args / stdin / clipboard')
  .argument('[text...]', 'Text to optimize directly (one-shot mode)')
  .option('-c, --classic', 'Use classic interactive mode (hotkey style switching)', false)
  .option(
    '-m, --mode <mode>',
    'Optimization mode (translate, slack, pr, commit, email, professional, concise, grammar, senior_developer, or custom prompt name)'
  )
  .option('-e, --explain', 'Include brief Chinese explanation of key improvements', false)
  .option('-v, --variants', 'Generate 3 tone variants (Casual / Neutral / Formal)', false)
  .option('--diff', 'Always display inline word-level diff', false)
  .option('-x, --clip', 'Read text from clipboard and copy optimized result back', false)
  .option('--voice', 'Record from microphone and transcribe locally before optimizing', false)
  .option('--lang <lang>', 'Language hint for local voice transcription (auto, zh, en, ...)')
  .option('--voice-model <model>', 'Override local Whisper model (e.g. small, turbo, base)')
  .option('-q, --raw', 'Output only the optimized text (ideal for pipes and scripts)', false)
  .option('--copy', 'Copy result to clipboard')
  .option('--no-copy', 'Do not copy result to clipboard')
  .option('--no-stream', 'Disable streaming output')
  .option('-p, --provider <provider>', 'Override AI provider (ollama or api)')
  .option('--model <model>', 'Override AI model for the active provider')
  .action(async (text: string[], options) => {
    try {
      const config = applyCliOverrides(configManager.getConfig(), extractOverrides(options));
      const voiceConfig = applyVoiceOverrides(config.voice, options);
      validateProviderConfig(config);

      // Initialize provider (connectivity errors surface directly on request; use `cao test` to probe)
      const provider = createProvider(config);

      // Initialize optional features
      let historyLogger: HistoryLogger | undefined;
      if (config.features.enableHistory) {
        ConfigManager.ensureConfigDir();
        historyLogger = new HistoryLogger(config.features.historyPath);
      }

      let customPromptLoader: CustomPromptLoader | undefined;
      if (config.features.enableCustomPrompts) {
        ConfigManager.ensureConfigDir();
        customPromptLoader = new CustomPromptLoader(config.features.customPromptsPath);
      }

      // Initialize optimizer & runtime logger
      const optimizer = new Optimizer(provider, historyLogger);
      const runtimeLogger = new RuntimeLogger(config.logging);

      // Local voice one-shot path (--voice)
      if (!options.classic && options.voice) {
        await runVoiceOneShot({
          config,
          voiceConfig,
          optimizer,
          runtimeLogger,
          customPrompts: customPromptLoader?.getCustomPrompts(),
          options,
        });
        return;
      }

      // One-shot path: clipboard, positional text args, or piped stdin
      if (!options.classic) {
        const oneShotInput = await resolveOneShotInput({
          textArgs: text,
          clip: Boolean(options.clip),
        });

        if (oneShotInput) {
          await runOneShot({
            text: oneShotInput.text,
            optimizer,
            mode: options.mode,
            useYAMLPrompt: config.features.useYAMLPrompt,
            customPrompts: customPromptLoader?.getCustomPrompts(),
            raw: Boolean(options.raw),
            clip: Boolean(options.clip),
            copy: options.copy,
            stream: options.stream,
            explain: Boolean(options.explain),
            variants: Boolean(options.variants),
            diff: Boolean(options.diff),
            inputSource: oneShotInput.source,
            runtimeLogger,
          });
          return;
        }
      }

      // Interactive editor (instant mode by default, or classic mode with flag)
      if (options.classic) {
        const editor = new InteractiveEditor(
          optimizer,
          historyLogger,
          customPromptLoader,
          config.hotkeys,
          { stream: options.stream }
        );
        await editor.start();
      } else {
        const editor = new InstantEditor(optimizer, {
          useYAMLPrompt: config.features.useYAMLPrompt,
          stream: options.stream,
          autoCopy: options.copy ?? true,
          initialMode: options.mode,
          customPrompts: customPromptLoader?.getCustomPrompts(),
          historyLogger,
          runtimeLogger,
          voiceConfig,
        });
        await editor.start();
      }
    } catch (error) {
      displayError(error as Error);
      process.exit(1);
    }
  });

program
  .command('history')
  .description('View, search, star, copy, export, or clear optimization history')
  .option('-n, --number <count>', 'Number of entries to show (0 for all, default: 10)')
  .option('-a, --all', 'Show all matching history entries', false)
  .option('--full', 'Show full original/optimized text without truncation', false)
  .option('-s, --search <query>', 'Search history by original, optimized text, or mode')
  .option('--starred', 'Show only starred phrasebook entries', false)
  .option('-m, --mode <mode>', 'Filter history by mode')
  .option('--star <indexOrId>', 'Star an entry by #index or ID prefix')
  .option('--unstar <indexOrId>', 'Remove star from an entry by #index or ID prefix')
  .option('-c, --copy <indexOrId>', 'Copy an entry’s optimized text to clipboard by #index or ID')
  .option(
    '--export <file>',
    'Export matching entries to Markdown (.md), JSON (.json), or "-" stdout'
  )
  .option('--clear', 'Clear optimization history', false)
  .option('--keep-starred', 'Keep starred entries when using --clear', false)
  .action((options) => {
    try {
      const config = configManager.getConfig();

      if (!config.features.enableHistory) {
        displayInfo('History is disabled in configuration.');
        process.exit(0);
      }

      ConfigManager.ensureConfigDir();
      const historyLogger = new HistoryLogger(config.features.historyPath);
      runHistoryCommand(historyLogger, options);
    } catch (error) {
      displayError(error as Error);
      process.exit(1);
    }
  });

program
  .command('config')
  .description('Show current configuration or run setup wizard')
  .option('-s, --setup', 'Run interactive setup wizard', false)
  .option('--show-secrets', 'Display unmasked API keys', false)
  .action(async (options) => {
    try {
      if (options.setup) {
        const { runConfigWizard } = await import('./config/wizard');
        await runConfigWizard();
      } else {
        const config = configManager.getConfig();
        const displayConfig = options.showSecrets ? config : sanitizeConfigForDisplay(config);
        console.log(JSON.stringify(displayConfig, null, 2));
      }
    } catch (error) {
      displayError(error as Error);
      process.exit(1);
    }
  });

const promptsCommand = program
  .command('prompts')
  .description('Manage custom prompts (list, show, add, remove)')
  .action(() => {
    try {
      listCustomPrompts(getCustomPromptLoader());
    } catch (error) {
      displayError(error as Error);
      process.exit(1);
    }
  });

promptsCommand
  .command('list')
  .alias('ls')
  .description('List all custom prompts')
  .action(() => {
    try {
      listCustomPrompts(getCustomPromptLoader());
    } catch (error) {
      displayError(error as Error);
      process.exit(1);
    }
  });

promptsCommand
  .command('show')
  .description('Show details and template of a custom prompt')
  .argument('<name>', 'Name of the custom prompt')
  .action((name: string) => {
    try {
      showCustomPrompt(getCustomPromptLoader(), name);
    } catch (error) {
      displayError(error as Error);
      process.exit(1);
    }
  });

promptsCommand
  .command('add')
  .description('Add a new custom prompt (interactive if required flags are omitted)')
  .argument('[name]', 'Name of the custom prompt (used with -m <name>)')
  .option('-d, --description <desc>', 'Short description')
  .option('-p, --prompt <template>', 'Prompt template (use {text} placeholder)')
  .option('-k, --hotkey <key>', 'Optional single-character hotkey for --classic mode')
  .option('-f, --force', 'Overwrite if a custom prompt with the same name exists', false)
  .action(async (name: string | undefined, options) => {
    try {
      await addCustomPrompt(getCustomPromptLoader(), {
        name,
        description: options.description,
        prompt: options.prompt,
        hotkey: options.hotkey,
        force: Boolean(options.force),
      });
    } catch (error) {
      displayError(error as Error);
      process.exit(1);
    }
  });

promptsCommand
  .command('remove')
  .aliases(['rm', 'delete'])
  .description('Remove a custom prompt by name')
  .argument('<name>', 'Name of the custom prompt to remove')
  .action((name: string) => {
    try {
      removeCustomPrompt(getCustomPromptLoader(), name);
    } catch (error) {
      displayError(error as Error);
      process.exit(1);
    }
  });

promptsCommand
  .command('path')
  .description('Print path to prompts.json')
  .action(() => {
    try {
      console.log(getCustomPromptLoader().getPromptsPath());
    } catch (error) {
      displayError(error as Error);
      process.exit(1);
    }
  });

program
  .command('prompt')
  .description('Manage translation prompt template (prompt.yaml / translation-prompt.txt)')
  .option('-e, --edit', 'Edit the active prompt file in $EDITOR', false)
  .option('-s, --show', 'Show the active prompt file contents', false)
  .option('-r, --raw', 'Output raw prompt contents without headers (with --show)', false)
  .action(async (options) => {
    try {
      const config = configManager.getConfig();
      const { TranslationPromptLoader } = await import('./prompts/translation-prompt');
      const { YAMLPromptLoader } = await import('./prompts/yaml-prompt');

      const yamlPromptLoader = new YAMLPromptLoader();
      const textPromptLoader = new TranslationPromptLoader();

      const useYAML = config.features.useYAMLPrompt && yamlPromptLoader.hasYAMLPrompt();

      if (options.show) {
        const rawContent = useYAML
          ? (yamlPromptLoader.getRawContent() ?? '')
          : textPromptLoader.getPrompt();

        if (options.raw || !process.stdout.isTTY) {
          process.stdout.write(rawContent.endsWith('\n') ? rawContent : `${rawContent}\n`);
          return;
        }

        if (useYAML) {
          console.log(chalk.cyan(`\n📄 YAML Prompt file: ${yamlPromptLoader.getPromptPath()}\n`));
        } else {
          console.log(
            chalk.cyan(`\n📄 Prompt file location: ${textPromptLoader.getPromptPath()}\n`)
          );
        }
        console.log(chalk.gray('─'.repeat(70)));
        console.log(rawContent.trimEnd());
        console.log(chalk.gray('─'.repeat(70) + '\n'));
      } else if (options.edit) {
        const promptPath = useYAML
          ? yamlPromptLoader.getPromptPath()
          : textPromptLoader.getPromptPath();
        // Ensure default text prompt exists before opening editor
        if (!useYAML) {
          textPromptLoader.getPrompt();
        }
        console.log(`\n📝 Opening ${promptPath} in your default editor...\n`);
        if (!openFileInEditor(promptPath)) {
          console.log(chalk.yellow('\n⚠️  Could not open editor. Please edit manually:'));
          console.log(chalk.gray(promptPath));
        }
      } else {
        if (useYAML) {
          console.log(`\n📄 YAML Prompt file: ${yamlPromptLoader.getPromptPath()}`);
          console.log(chalk.cyan('\n✓ Using YAML prompt configuration'));
        } else {
          console.log(`\n📄 Prompt file location: ${textPromptLoader.getPromptPath()}`);
          if (!config.features.useYAMLPrompt && yamlPromptLoader.hasYAMLPrompt()) {
            console.log(
              chalk.gray(
                `  (YAML prompt exists at ${yamlPromptLoader.getPromptPath()}, but features.useYAMLPrompt is false)`
              )
            );
          }
        }
        console.log(chalk.gray('\nCommands:'));
        console.log(`  ${CLI_NAME} prompt --show        Show current prompt (raw YAML or text)`);
        console.log(`  ${CLI_NAME} prompt --show --raw  Print raw file only (for piping)`);
        console.log(`  ${CLI_NAME} prompt --edit        Edit active prompt file`);
        console.log(chalk.gray('\nEdit the file directly to customize translation behavior.\n'));
      }
    } catch (error) {
      displayError(error as Error);
      process.exit(1);
    }
  });

program
  .command('voice')
  .description('Record voice locally with Whisper and optimize (or inspect/tune local voice setup)')
  .option('--check', 'Check local audio recorder, Whisper CLI, and microphone setup', false)
  .option('--devices', 'List detected local audio input devices', false)
  .option(
    '--add-vocab <terms>',
    'Append comma-separated technical terms to voice.vocabulary in config'
  )
  .option(
    '--add-fix <pair>',
    'Add a post-ASR replacement rule ("wrong=right") to voice.replacements in config'
  )
  .option(
    '-m, --mode <mode>',
    'Optimization mode (translate, slack, pr, commit, email, professional, concise, grammar, senior_developer, or custom prompt name)'
  )
  .option('-e, --explain', 'Include brief Chinese explanation of key improvements', false)
  .option('-v, --variants', 'Generate 3 tone variants (Casual / Neutral / Formal)', false)
  .option('--diff', 'Always display inline word-level diff', false)
  .option('-q, --raw', 'Output only the optimized text', false)
  .option('--copy', 'Copy result to clipboard')
  .option('--no-copy', 'Do not copy result to clipboard')
  .option('--no-stream', 'Disable streaming output')
  .option('-p, --provider <provider>', 'Override AI provider (ollama or api)')
  .option('--model <model>', 'Override AI model for the active provider')
  .option('--lang <lang>', 'Language hint for local transcription (auto, zh, en, ...)')
  .option('--voice-model <model>', 'Override local Whisper model (e.g. turbo, small, base)')
  .option(
    '--engine <engine>',
    'Override local Whisper engine (auto, whisper-cli, mlx_whisper, whisper)'
  )
  .option('--recorder <recorder>', 'Override local audio recorder (auto, ffmpeg, sox)')
  .option('--device <device>', 'Override audio input device (e.g. :default, :1)')
  .action(async (options) => {
    try {
      const baseConfig = configManager.getConfig();
      const config = applyCliOverrides(baseConfig, extractOverrides(options));
      const voiceConfig = applyVoiceOverrides(config.voice, options);

      if (options.addVocab || options.addFix) {
        const updatedVoice: VoiceConfig = {
          ...baseConfig.voice,
          ...(baseConfig.voice.vocabulary ? { vocabulary: [...baseConfig.voice.vocabulary] } : {}),
          ...(baseConfig.voice.replacements
            ? { replacements: { ...baseConfig.voice.replacements } }
            : {}),
        };

        if (options.addVocab) {
          const incoming = String(options.addVocab)
            .split(/[,，\n]/)
            .map((t) => t.trim())
            .filter(Boolean);
          if (incoming.length === 0) {
            throw new Error(
              'Provide at least one term for --add-vocab (e.g. --add-vocab "Strata,Qwen").'
            );
          }
          const existing = updatedVoice.vocabulary ?? [];
          const seen = new Set(existing.map((t) => t.toLowerCase()));
          const added: string[] = [];
          for (const term of incoming) {
            if (!seen.has(term.toLowerCase())) {
              seen.add(term.toLowerCase());
              existing.push(term);
              added.push(term);
            }
          }
          updatedVoice.vocabulary = existing;
          console.log(
            chalk.green(
              added.length > 0
                ? `✓ Added to voice.vocabulary: ${added.join(', ')}`
                : '✓ All provided terms are already in voice.vocabulary.'
            )
          );
        }

        if (options.addFix) {
          const rawPair = String(options.addFix);
          const eqIdx = rawPair.indexOf('=');
          if (eqIdx <= 0 || eqIdx === rawPair.length - 1) {
            throw new Error(
              'Invalid --add-fix format. Use "wrong=right" (e.g. --add-fix "原厂=远端").'
            );
          }
          const from = rawPair.slice(0, eqIdx).trim();
          const to = rawPair.slice(eqIdx + 1).trim();
          if (!from || !to) {
            throw new Error(
              'Invalid --add-fix format. Both source and replacement must be non-empty.'
            );
          }
          updatedVoice.replacements = {
            ...(updatedVoice.replacements ?? {}),
            [from]: to,
          };
          console.log(chalk.green(`✓ Added ASR replacement rule: "${from}" → "${to}"`));
        }

        configManager.saveConfig({ ...baseConfig, voice: updatedVoice });
        return;
      }

      if (options.devices || options.check) {
        const status = checkVoiceEnvironment(voiceConfig);

        if (options.devices && !options.check) {
          console.log(chalk.cyan.bold('\n🎙️  Detected Audio Input Devices:\n'));
          if (status.devices.length === 0) {
            console.log(
              chalk.gray(
                '  Could not enumerate audio devices automatically (default device will still be used).\n'
              )
            );
          } else {
            for (const dev of status.devices) {
              const tag = dev.isDefault ? chalk.green(' (system default)') : '';
              console.log(`  ${chalk.cyan(dev.id.padEnd(10))} ${chalk.white(dev.name)}${tag}`);
            }
            console.log(
              chalk.gray(
                '\n  Tip: set voice.device in ~/.english-optimizer/config.json (default is ":default" on macOS).\n'
              )
            );
          }
          return;
        }

        const promptMode =
          voiceConfig.initialPrompt === undefined
            ? 'built-in developer ZH/EN'
            : voiceConfig.initialPrompt.trim()
              ? 'custom'
              : 'disabled';
        const vocabCount = (voiceConfig.vocabulary ?? []).filter((t) => t.trim()).length;
        const fixCount = Object.keys(voiceConfig.replacements ?? {}).length;

        console.log(chalk.cyan.bold('\n🎙️  Local Voice Environment Check\n'));
        console.log(
          chalk.gray('Recorder:   '),
          status.recorder
            ? chalk.green(`✓ ${status.recorder}`) +
                chalk.gray(` (available: ${status.availableRecorders.join(', ')})`)
            : chalk.red(`✗ ${status.recorderError}`)
        );
        console.log(
          chalk.gray('STT Engine: '),
          status.engine
            ? chalk.green(`✓ ${status.engine.engine} (${status.engine.model})`) +
                (status.engine.modelPath ? chalk.gray(` [${status.engine.modelPath}]`) : '') +
                chalk.gray(` (installed: ${status.availableEngines.join(', ')})`)
            : chalk.red(`✗ ${status.engineError}`)
        );
        console.log(chalk.gray('Language:   '), chalk.white(voiceConfig.language));
        console.log(
          chalk.gray('Prompt:     '),
          chalk.white(promptMode) +
            (vocabCount > 0 ? chalk.gray(` (+${vocabCount} custom vocab)`) : '')
        );
        console.log(
          chalk.gray('ASR Fixes:  '),
          chalk.white(`${fixCount} replacement rule(s)`) +
            chalk.gray(` · LLM context hint: ${voiceConfig.asrContextHint ? 'on' : 'off'}`)
        );
        console.log(
          chalk.gray('Device:     '),
          chalk.white(voiceConfig.device || '(system default)')
        );
        console.log(chalk.gray('Max Len:    '), chalk.white(`${voiceConfig.maxDurationSeconds}s`));
        console.log(
          chalk.gray('Runtime Log:'),
          config.logging.enabled ? chalk.white(config.logging.logPath) : chalk.gray('(disabled)')
        );

        if (status.devices.length > 0) {
          console.log(chalk.cyan('\nDetected Microphones:'));
          for (const dev of status.devices) {
            const tag = dev.isDefault ? chalk.green(' (system default)') : '';
            console.log(`  ${chalk.cyan(dev.id.padEnd(10))} ${chalk.white(dev.name)}${tag}`);
          }
        }
        console.log();

        if (!status.recorder || !status.engine) {
          process.exit(1);
        }
        return;
      }

      validateProviderConfig(config);
      const provider = createProvider(config);

      let historyLogger: HistoryLogger | undefined;
      if (config.features.enableHistory) {
        ConfigManager.ensureConfigDir();
        historyLogger = new HistoryLogger(config.features.historyPath);
      }

      let customPromptLoader: CustomPromptLoader | undefined;
      if (config.features.enableCustomPrompts) {
        ConfigManager.ensureConfigDir();
        customPromptLoader = new CustomPromptLoader(config.features.customPromptsPath);
      }

      const optimizer = new Optimizer(provider, historyLogger);
      const runtimeLogger = new RuntimeLogger(config.logging);

      await runVoiceOneShot({
        config,
        voiceConfig,
        optimizer,
        runtimeLogger,
        customPrompts: customPromptLoader?.getCustomPrompts(),
        options,
      });
    } catch (error) {
      displayError(error as Error);
      process.exit(1);
    }
  });

program
  .command('logs')
  .description('Inspect and analyze local runtime logs (latency, voice ASR transcripts, errors)')
  .option('-n, --number <count>', 'Number of entries to show (0 for all, default: 20)')
  .option('-a, --all', 'Show all matching log entries', false)
  .option('--voice', 'Show voice capture & correlated optimization transcripts', false)
  .option('--errors', 'Show only error entries', false)
  .option('--stats', 'Show aggregated latency, voice ASR metrics, and tuning suggestions', false)
  .option('--since <window>', 'Filter by time window (e.g. 24h, 7d, 30d, or 2026-12-01)')
  .option('-s, --search <query>', 'Search logs by transcript, input, output, mode, or error')
  .option('--json', 'Output matching entries or stats as JSON', false)
  .option('--path', 'Print the runtime log file path', false)
  .option('--clear', 'Clear runtime log files', false)
  .action((options) => {
    try {
      const config = configManager.getConfig();
      const runtimeLogger = new RuntimeLogger(config.logging);
      runLogsCommand(runtimeLogger, options);
    } catch (error) {
      displayError(error as Error);
      process.exit(1);
    }
  });

program
  .command('batch')
  .description('Batch optimize files with Markdown-safe chunking')
  .argument('<files...>', 'Files to optimize')
  .option(
    '-m, --mode <mode>',
    'Optimization mode (translate, professional, concise, grammar, senior_developer, slack, pr, commit, email, or custom prompt name)',
    'professional'
  )
  .option('-i, --in-place', 'Modify files in place', false)
  .option('-s, --suffix <suffix>', 'Output file suffix', '.optimized')
  .option('--dry-run', 'Preview diffs without writing any files', false)
  .option('--chunk-size <chars>', 'Max characters per prose chunk (default: 2500)')
  .option('-p, --provider <provider>', 'Override AI provider (ollama or api)')
  .option('--model <model>', 'Override AI model for the active provider')
  .action(async (files: string[], options) => {
    try {
      const config = applyCliOverrides(configManager.getConfig(), extractOverrides(options));

      let customPromptLoader: CustomPromptLoader | undefined;
      if (config.features.enableCustomPrompts) {
        ConfigManager.ensureConfigDir();
        customPromptLoader = new CustomPromptLoader(config.features.customPromptsPath);
      }
      const customPrompts = customPromptLoader?.getCustomPrompts();

      // Validate mode upfront before creating provider
      const mode = normalizeModeName(options.mode, customPrompts);

      let maxChunkChars: number | undefined;
      if (options.chunkSize !== undefined) {
        const parsed = Number.parseInt(options.chunkSize, 10);
        if (!Number.isFinite(parsed) || parsed < 200) {
          throw new Error('--chunk-size must be an integer >= 200.');
        }
        maxChunkChars = parsed;
      }

      validateProviderConfig(config);
      const provider = createProvider(config);

      // Initialize optimizer
      let historyLogger: HistoryLogger | undefined;
      if (config.features.enableHistory) {
        ConfigManager.ensureConfigDir();
        historyLogger = new HistoryLogger(config.features.historyPath);
      }

      const optimizer = new Optimizer(provider, historyLogger);
      const runtimeLogger = new RuntimeLogger(config.logging);
      const batchProcessor = new BatchProcessor(optimizer);

      const batchStartedAt = Date.now();
      const summary = await batchProcessor.processBatch({
        files,
        mode,
        inPlace: Boolean(options.inPlace),
        outputSuffix: options.suffix,
        dryRun: Boolean(options.dryRun),
        maxChunkChars,
        useYAMLPrompt: config.features.useYAMLPrompt,
        customPrompts,
      });

      const batchDurationMs = Date.now() - batchStartedAt;
      for (const fileRes of summary.results) {
        runtimeLogger.log({
          level: fileRes.status === 'failed' ? 'error' : 'info',
          event: 'batch_file',
          status: fileRes.status === 'failed' ? 'error' : 'ok',
          inputSource: 'batch',
          mode,
          provider: provider.name,
          model: provider.model,
          durationMs:
            summary.results.length > 0
              ? Math.round(batchDurationMs / summary.results.length)
              : batchDurationMs,
          input: fileRes.filePath,
          output: fileRes.outputPath,
          error: fileRes.error,
          meta: {
            fileStatus: fileRes.status,
            chunks: fileRes.chunks,
            dryRun: Boolean(options.dryRun),
          },
        });
      }

      if (summary.failed > 0) {
        process.exit(1);
      }
    } catch (error) {
      displayError(error as Error);
      process.exit(1);
    }
  });

program
  .command('update')
  .description('Update to the latest version')
  .action(async () => {
    try {
      console.log(chalk.cyan('\n🔄 Checking for updates...\n'));

      // Get current version
      const currentVersion = packageJson.version;

      // Fetch latest version from npm
      try {
        const response = await axios.get(`https://registry.npmjs.org/${PACKAGE_NAME}/latest`);
        const latestVersion = response.data.version;

        console.log(chalk.gray(`Current version: ${currentVersion}`));
        console.log(chalk.gray(`Latest version: ${latestVersion}\n`));

        if (currentVersion === latestVersion) {
          console.log(chalk.green('✅ You are already using the latest version!\n'));
        } else {
          console.log(chalk.yellow('⚠️  A new version is available!\n'));
          console.log(chalk.cyan('To update, run:'));
          console.log(chalk.white.bold('  npm update -g english-optimizer-cli\n'));
          console.log(chalk.gray('Or reinstall:'));
          console.log(chalk.gray('  npm install -g english-optimizer-cli@latest\n'));
        }
      } catch {
        console.log(chalk.yellow('⚠️  Could not check for updates.\n'));
        console.log(chalk.gray('Please check manually:'));
        console.log(chalk.gray('  npm view english-optimizer-cli version\n'));
      }
    } catch (error) {
      displayError(error as Error);
      process.exit(1);
    }
  });

program
  .command('test')
  .description('Test API configuration and connection')
  .option('-p, --provider <provider>', 'Override AI provider (ollama or api)')
  .option('--model <model>', 'Override AI model for the active provider')
  .action(async (options) => {
    try {
      const { testConfiguration } = await import('./config/test');
      await testConfiguration(extractOverrides(options));
    } catch (error) {
      displayError(error as Error);
      process.exit(1);
    }
  });

program.parse();
