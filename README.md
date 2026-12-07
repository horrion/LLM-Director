# LLM Director

A native macOS (SwiftUI) app for finding, downloading, organizing and running local AI models on all the inference engines installed on your Mac. Any model you run becomes an OpenAI-compatible API server that OpenCode and similar apps can use.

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

Search locations: your login-shell PATH, Homebrew, `~/.local/bin` (uv / pipx), conda/miniforge base and envs, common virtualenv folders, `~/.lmstudio/bin`, and app bundles.

Downloads go straight into the standard Hugging Face cache layout (`~/.cache/huggingface/hub/models--org--name/{blobs,snapshots,refs}`). That way `mlx_lm`, `mlx_vlm`, vLLM, the `hf` CLI and llama.cpp all share the same files with no duplicates. Gated repos need a token: add one in Settings (⌘,), where it is stored in the Keychain. `HF_TOKEN` and the token saved by `hf auth login` are also used.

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

## Notes

- The App Sandbox is turned off. The app has to run engine binaries and read model folders in your home directory.
- Quitting the app stops every server it started. It never stops an Ollama or LM Studio daemon that it did not start itself.
- Deleting a model moves its folder to the Trash. Ollama models are removed with `ollama rm`.
