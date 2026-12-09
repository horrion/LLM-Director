#!/bin/bash
# End-to-end engine test: downloads small models into the Hugging Face cache, launches each
# on the given engine through LLM Director's own ServerManager, sends one chat request and
# stops the server. Needs the engines installed locally (not run in CI).
#
# Usage: scripts/integration-test.sh <repo> <engine> [<repo> <engine> ...]
#   engines: llamaCpp ollama mlxLM mlxVLM lmStudio vllm
#   PREFER=<path substring> picks a specific installation when an engine is installed twice.
#
# Example:
#   scripts/integration-test.sh mlx-community/Qwen3-0.6B-4bit mlxLM \
#     mlx-community/SmolVLM-256M-Instruct-bf16 mlxVLM Qwen/Qwen3-0.6B vllm
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
out="$root/build/integration-harness"
mkdir -p "$root/build"
swiftc -swift-version 5 -default-isolation MainActor \
  -enable-upcoming-feature NonisolatedNonsendingByDefault \
  -enable-upcoming-feature InferIsolatedConformances \
  -enable-bare-slash-regex \
  -o "$out" "$root"/LLM-Director/Models/*.swift "$root"/LLM-Director/Services/*.swift \
  "$root/Tools/IntegrationHarness/main.swift"
"$out" "$@"
