# Security Policy

## Supported Versions

We release patches for security vulnerabilities for the following versions:

| Component / Version | Supported          |
| ------------------- | ------------------ |
| UMic macOS App 0.1.x | :white_check_mark: |
| CLI (`cao` / `eopt`) 2.0.x | :white_check_mark: |
| CLI < 2.0           | :x:                |

## Reporting a Vulnerability

We take the security of **UMic** (macOS App & English Optimizer CLI) seriously. If you believe you have found a security vulnerability, please report it to us as described below.

**Please do not report security vulnerabilities through public GitHub issues.**

Instead, please report them privately:
- Create a private security advisory on GitHub: https://github.com/yanjiliang/umic/security/advisories/new

Please include the following information:
- Type of issue (e.g. buffer overflow, SQL injection, cross-site scripting, etc.)
- Full paths of source file(s) related to the manifestation of the issue
- The location of the affected source code (tag/branch/commit or direct URL)
- Any special configuration required to reproduce the issue
- Step-by-step instructions to reproduce the issue
- Proof-of-concept or exploit code (if possible)
- Impact of the issue, including how an attacker might exploit it

## What to Expect

- You will receive a response from us within 48 hours
- We will work with you to understand and validate the issue
- We will develop and release a fix as quickly as possible
- We will publicly acknowledge your responsible disclosure, if you wish

## Security Best Practices for Users

When using UMic or the CLI:

1. **API Keys**: Never commit API keys to version control. Use `.env` files (which are gitignored by default) or `~/.english-optimizer/config.json` / `config.yaml`
2. **Updates**: Keep both UMic and the CLI updated to the latest version to get security patches, and verify macOS release checksums against `SHA256SUMS.txt`
3. **Permissions**: Grant macOS **Microphone** and **Accessibility** permissions only to trusted builds of UMic
4. **Network**: If using cloud STT or LLM APIs, ensure you're using HTTPS endpoints
5. **Dependencies**: Regularly check for and update dependencies with known vulnerabilities

## Known Security Considerations

- API keys are stored in configuration files (`~/.english-optimizer/config.yaml`, `~/.english-optimizer/config.json`, or `.env`); files written by `cao` use restrictive `0600` permissions on Unix systems, and CLI display commands (`config`, `config --setup`, `test`) automatically mask API keys
- Project-local `./.env` files are only inspected for `CAO_*`-prefixed variables so unrelated projects' `API_KEY` values cannot accidentally be sent to an LLM provider
- When using local STT (`SenseVoiceSmall`, `whisper.cpp`, local Whisper) together with a local LLM (`Ollama` or local OpenAI-compatible server), audio and transcripts never leave your Mac; when cloud endpoints are configured, audio/transcripts and active app context are sent to your configured provider
- Be cautious when sharing history files (`~/.english-optimizer/history.json`), exported phrasebooks, or runtime logs (`~/.english-optimizer/logs/runtime.jsonl`), as they may contain spoken or typed text

Thank you for helping keep UMic and its users safe!
