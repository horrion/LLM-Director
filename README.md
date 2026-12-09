# LLM Director

[![CI](https://github.com/horrion/LLM-Director/actions/workflows/ci.yml/badge.svg)](https://github.com/horrion/LLM-Director/actions/workflows/ci.yml)
[![Latest release](https://img.shields.io/github/v/release/horrion/LLM-Director?include_prereleases)](https://github.com/horrion/LLM-Director/releases/latest)

A native macOS (SwiftUI) app for finding, downloading, organizing and running local AI models on all the inference engines installed on your Mac. Any model you run becomes an OpenAI-compatible API server that OpenCode and similar apps can use.

## Install

1. Download **LLM-Director-x.y.z.dmg** from the [latest release](https://github.com/horrion/LLM-Director/releases/latest).
2. Open it and drag **LLM Director** to Applications.
3. Requires macOS 26 or later. It runs on Apple silicon and Intel, but the MLX engines need Apple silicon.

If a release isn't notarized yet, macOS blocks the first launch. Open **System Settings → Privacy & Security** and click **Open Anyway**, or run:

```bash
xattr -dr com.apple.quarantine /Applications/LLM-Director.app
```

LLM Director does not bundle any engine. Install the ones you want (`brew install llama.cpp ollama`, `pip install mlx-lm mlx-vlm`, LM Studio, …). The **Engines** screen shows what it found and the install command for anything missing.

## What it answers

| Question | Where |
|---|---|
| Which models are on this Mac, where are their files, and how much disk do they use? | **Library**: one list across the Hugging Face cache, the Ollama store, LM Studio and any extra folders you add. It shows the real on-disk size, the load path, the files, and a Show in Finder button. |
| Which installed engines can run each model, and what is the evidence? | **Library → model → Engine compatibility**: a verdict per engine (Native / Compatible / Likely / Needs import / Not supported). Expand an engine to see the facts behind the verdict: GGUF magic bytes, `config.json` `model_type` / `vision_config` / MLX `quantization`, shard count, mmproj, and the engine binary used. |
| Which downloadable variants of a model that isn't installed work with which engines? | **Discover**: Hugging Face search (GGUF / MLX / all). Each GGUF quant and each full MLX/safetensors checkout is a separate variant, with its size and a compatibility check against your engines. |
| Which servers are running, with what model and settings, and what URL should OpenCode use? | **Servers** (also in the menu bar): servers started from the app plus servers it finds on common ports. Each shows the engine, base URL, model ID, bind address, context length, the exact command line and a live log. |
| How do I launch a model on a specific engine? | **Library → model → Engine picker → Launch Server…**: when several installed engines can run the model, you pick one. You can then set the port, context length, GGUF quant, GPU layers, mmproj, LAN access, API key and extra arguments. |

## Supported engines (found automatically)

| Engine | How it is found | How it is launched |
|---|---|---|
| llama.cpp | `llama-server` | `llama-server -m <gguf> --host --port --alias <id> -ngl 999 --jinja -c <ctx> [--mmproj]` |
| Ollama | `ollama` on PATH or inside Ollama.app | Uses the running daemon, or starts `ollama serve`. A GGUF is imported with `ollama create`. The context length is baked in with `PARAMETER num_ctx`. The model is kept loaded (`keep_alive: -1`). |
| MLX-LM | `mlx_lm.server`, or any Python with `mlx_lm` installed | `mlx_lm.server --model <repo-or-path> --host --port` |
| MLX-VLM | `mlx_vlm.server`, or any Python with `mlx_vlm` installed | `mlx_vlm.server --model … --max-kv-size <ctx>` |
| LM Studio | `lms` (on PATH or bundled inside LM Studio.app) | `lms server start --port`, then `lms load <key> --identifier <id> --context-length <ctx>` |
| vLLM (incl. vllm-metal) | `vllm` | `vllm serve <model> --served-model-name <id> --max-model-len <ctx>` |

If an engine is installed more than once (say, `mlx-vlm` in both conda and a `uv` tool), the Engines screen lists every copy. Click **Use This One** to choose which copy launches. If a server starts but answers every request with an error, the app stops it after 20 seconds and points you to the log. This is usually a broken Python environment.

LM Studio has to be opened once before its CLI works. The app reads LM Studio's home folder from `~/.lmstudio-home-pointer`.

Search locations: your login-shell PATH, Homebrew, `~/.local/bin` (uv / pipx), conda/miniforge base and envs, common virtualenv folders, `~/.lmstudio/bin`, and app bundles.

## Hugging Face sign-in

Public models download without an account. Gated models (Llama, Gemma, …) and private repos need a Hugging Face **access token**:

1. Open **Settings → Hugging Face** (⌘, or the account button in Discover).
2. Click **Create a token on huggingface.co** and create a *Read* token.
3. Paste it and click **Verify & Sign In**. The app checks the token with Hugging Face (`/api/whoami-v2`), shows the account name, and saves the token in your macOS Keychain.

The app also uses a token you already have, in this order: the `HF_TOKEN` environment variable, then the token saved in LLM Director, then the one from `hf auth login` (`~/.cache/huggingface/token`). For gated models you must also accept the license on the model's Hugging Face page once.

## Downloads

Downloads go straight into the standard Hugging Face cache layout (`~/.cache/huggingface/hub/models--org--name/{blobs,snapshots,refs}`). That way `mlx_lm`, `mlx_vlm`, vLLM, the `hf` CLI and llama.cpp all share the same files with no duplicates. 

## Connecting OpenCode

Every server speaks the OpenAI Chat Completions API at:

```
http://127.0.0.1:<port>/v1
```

**One click:** in Servers or Connect Apps, press **Use in OpenCode / Write to OpenCode Config**. This merges a provider into `~/.config/opencode/opencode.json` and keeps all your other settings. A timestamped `.bak` copy is written first. Comments in a `.jsonc` file are not preserved.

**By hand:** add this to `~/.config/opencode/opencode.json` (global) or `opencode.json` in a project:

```json
{
  "$schema": "https://opencode.ai/config.json",
  "provider": {
    "llm-director": {
      "npm": "@ai-sdk/openai-compatible",
      "name": "LLM Director (local)",
      "options": { "baseURL": "http://127.0.0.1:8080/v1" },
      "models": {
        "<model-id>": { "name": "My local model", "limit": { "context": 32768, "output": 16384 } }
      }
    }
  },
  "model": "llm-director/<model-id>"
}
```

Then pick the model in OpenCode with `/models`, or start it directly:

```bash
opencode -m llm-director/<model-id>
```

The `<model-id>` is shown on each server (Servers → Model ID). It is the llama.cpp `--alias`, the vLLM `--served-model-name`, the Ollama tag, the LM Studio identifier, or the repo ID or path for MLX.

Tips for agentic coding:
- OpenCode uses tool calling and long contexts. Pick a context length of 32K or more at launch.
- llama.cpp is always launched with `--jinja` so tool calls work.
- For vLLM, add `--enable-auto-tool-choice --tool-call-parser <parser>` under Extra arguments.
- The port is part of the config. If you relaunch on a different port, write the config again.

## Other apps

- **Environment variables** (OpenAI SDKs, Aider, LiteLLM, many CLIs): `OPENAI_BASE_URL=http://127.0.0.1:<port>/v1`, `OPENAI_API_KEY=anything`.
- **Continue / Cline / Roo Code**: provider "OpenAI Compatible", with the same base URL and model ID.
- **Zed**: `language_models.openai_compatible` with `api_url` set to the base URL.
- **Test with curl**:
  ```bash
  curl http://127.0.0.1:8080/v1/chat/completions -H 'Content-Type: application/json' \
    -d '{"model":"<model-id>","messages":[{"role":"user","content":"Hello"}]}'
  ```

## Building from source

Requires Xcode 27 or newer. The project uses the Xcode 27 `project.xcproj` format.

```bash
git clone https://github.com/horrion/LLM-Director.git
cd LLM-Director
xcodebuild -project LLM-Director.xcodeproj -scheme LLM-Director -configuration Release \
  -derivedDataPath build CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= build
open build/Build/Products/Release/LLM-Director.app
```

Or open `LLM-Director.xcodeproj` in Xcode and press Run. To sign with your own team, choose it under Signing & Capabilities.

## Engine integration test

`scripts/integration-test.sh` downloads small models and launches each one on a real engine through the app's own code. It then sends a chat request and stops the server. It needs the engines installed locally, so it doesn't run in CI.

```bash
scripts/integration-test.sh mlx-community/Qwen3-0.6B-4bit mlxLM \
  mlx-community/SmolVLM-256M-Instruct-bf16 mlxVLM Qwen/Qwen3-0.6B vllm
```

## CI and releases

- **CI** (`.github/workflows/ci.yml`) builds every push to `main` and every pull request.
- **Release** (`.github/workflows/release.yml`) runs when you push a version tag:

  ```bash
  git tag v1.0.0 && git push origin v1.0.0
  ```

  It builds a universal Release app, packages `LLM-Director-1.0.0.dmg`, a `.zip` and `SHA256SUMS.txt`, and publishes a GitHub release. Tags with a suffix such as `v1.1.0-beta.1` are marked as pre-releases. You can also run the workflow manually from the Actions tab to build the files without publishing anything.
- **Signing and notarization (optional):** with these repository secrets set, releases are signed with Developer ID and notarized, so users get no Gatekeeper warning: `MACOS_CERTIFICATE_P12` (base64 of the exported .p12), `MACOS_CERTIFICATE_PASSWORD`, `APPLE_TEAM_ID`, `APPLE_ID` and `APPLE_APP_PASSWORD` (an app-specific password). Without them, releases are ad-hoc signed.

## Notes

- The App Sandbox is turned off. The app has to run engine binaries and read model folders in your home directory.
- Quitting the app stops every server it started. It never stops an Ollama or LM Studio daemon that it did not start itself.
- Deleting a model moves its folder to the Trash. Ollama models are removed with `ollama rm`.
