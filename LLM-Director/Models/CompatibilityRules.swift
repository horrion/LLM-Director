import Foundation

/// Rules that decide which engine can run which model, and why.
/// Each verdict carries human-readable evidence so the UI can show *why* an engine qualifies.
nonisolated enum CompatibilityRules {
    /// Architectures `ollama create` can import directly from safetensors.
    static let ollamaSafetensorsArchitectures: Set<String> = [
        "llama", "mistral", "gemma", "gemma2", "gemma3", "phi3", "qwen2", "qwen3", "mixtral"
    ]

    static func evaluate(_ t: ModelTraits, for kind: EngineKind, engine: DetectedEngine? = nil) -> Compatibility {
        if t.weightsMissing {
            return .init(level: .unsupported, reasons: ["The weight files referenced by this model are missing from disk; no engine can load it. Re-download it (e.g. `ollama pull`)."])
        }
        let arch = t.architecture.map { " (model_type: \($0))" } ?? ""
        switch kind {
        case .llamaCpp:
            switch t.format {
            case .gguf:
                var reasons = ["GGUF weights found — llama.cpp's native format."]
                if t.ggufShardCount > 1 { reasons.append("Split GGUF (\(t.ggufShardCount) shards): llama-server loads the first shard and follows the rest.") }
                if t.hasMMProj { reasons.append("mmproj file present: image input enabled via --mmproj.") }
                else if t.isVision { reasons.append("No mmproj file found: runs text-only.") }
                return .init(level: .compatible, reasons: reasons)
            case .ollamaBlob where t.ollamaBlobIsGGUF:
                return .init(level: .likely, reasons: [
                    "Ollama's model blob starts with GGUF magic bytes, so llama-server can open it directly.",
                    "Architectures that only Ollama's newer engine supports may fail to load."])
            default:
                return .init(level: .unsupported, reasons: [
                    "llama.cpp loads GGUF only; this model is \(t.format.rawValue).",
                    "Download a GGUF variant, or convert with llama.cpp's convert_hf_to_gguf.py."])
            }

        case .ollama:
            switch t.format {
            case .ollamaBlob:
                return .init(level: .native, reasons: ["Model is in Ollama's own store (manifest + blobs)."])
            case .gguf where t.ggufShardCount > 1:
                return .init(level: .unsupported, reasons: [
                    "Ollama cannot import split GGUF files (\(t.ggufShardCount) shards).",
                    "Merge with llama-gguf-split --merge, or pick a single-file quant."])
            case .gguf:
                return .init(level: .compatible, reasons: [
                    "Single-file GGUF: imported on launch with `ollama create` (FROM <file>).",
                    "Note: Ollama copies the weights into its store, using the same disk space again."])
            case .safetensors where ollamaSafetensorsArchitectures.contains(t.architecture ?? ""):
                return .init(level: .likely, reasons: [
                    "`ollama create` can import safetensors for this architecture\(arch).",
                    "Import converts the weights; it can take a while and doubles disk use."])
            default:
                return .init(level: .unsupported, reasons: [
                    "Ollama runs GGUF or its own store; \(t.format.rawValue)\(arch) is not importable."])
            }

        case .mlxLM:
            switch t.format {
            case .mlx where t.isVision:
                return .init(level: .likely, reasons: [
                    "MLX weights\(arch), but the checkpoint has a vision tower.",
                    "mlx-lm may serve it text-only; MLX-VLM is the better fit."])
            case .mlx:
                var r = ["MLX-format safetensors\(arch) — loads directly in mlx-lm."]
                if let q = t.quantization { r.append("Quantization: \(q).") }
                return .init(level: .compatible, reasons: r)
            case .safetensors where !t.isVision:
                return .init(level: .likely, reasons: [
                    "Hugging Face safetensors\(arch): mlx-lm converts supported architectures on load.",
                    "Unquantized weights need roughly their file size in unified memory."])
            default:
                return .init(level: .unsupported, reasons: [
                    t.isVision ? "Vision model: use MLX-VLM instead." : "mlx-lm needs MLX or safetensors weights; this is \(t.format.rawValue)."])
            }

        case .mlxVLM:
            guard t.format == .mlx || t.format == .safetensors else {
                return .init(level: .unsupported, reasons: ["mlx-vlm needs MLX or safetensors weights; this is \(t.format.rawValue)."])
            }
            if t.isVision {
                return .init(level: t.format == .mlx ? .compatible : .likely, reasons: [
                    "config.json declares a vision tower\(arch) — a vision-language model.",
                    t.format == .mlx ? "MLX-format weights load directly." : "Safetensors are converted on load for supported architectures."])
            }
            return .init(level: .unsupported, reasons: ["No vision_config in config.json: text-only model. Use MLX-LM."])

        case .lmStudio:
            if t.source == .lmStudio && (t.format == .gguf || t.format == .mlx) {
                return .init(level: .native, reasons: ["Model is in LM Studio's models folder (\(t.format.rawValue))."])
            }
            if t.format == .gguf || t.format == .mlx {
                return .init(level: .needsImport, reasons: [
                    "LM Studio supports \(t.format.rawValue), but only loads models from its own folder.",
                    "Run `lms import <file>` or move it to ~/.lmstudio/models/<publisher>/<name>/."])
            }
            return .init(level: .unsupported, reasons: ["LM Studio runs GGUF and MLX models only."])

        case .vllm:
            let metal = engine?.flavor?.contains("metal") == true
            switch t.format {
            case .safetensors, .pytorch:
                return .init(level: .likely, reasons: [
                    "Transformers checkpoint\(arch) — vLLM's standard input.",
                    metal ? "vllm-metal supports a subset of architectures on Apple silicon." : "Support depends on the architecture and your vLLM build."])
            case .mlx where metal:
                return .init(level: .likely, reasons: ["vllm-metal runs on MLX and can load many MLX checkpoints\(arch)."])
            default:
                return .init(level: .unsupported, reasons: ["vLLM expects a Hugging Face transformers checkpoint; this is \(t.format.rawValue)."])
            }
        }
    }
}
