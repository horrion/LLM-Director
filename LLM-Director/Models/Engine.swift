import Foundation

/// The inference engines LLM Director knows how to discover and drive.
nonisolated enum EngineKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case llamaCpp
    case ollama
    case mlxLM
    case mlxVLM
    case lmStudio
    case vllm

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .llamaCpp: "llama.cpp"
        case .ollama: "Ollama"
        case .mlxLM: "MLX-LM"
        case .mlxVLM: "MLX-VLM"
        case .lmStudio: "LM Studio"
        case .vllm: "vLLM"
        }
    }

    var summary: String {
        switch self {
        case .llamaCpp: "C/C++ inference for GGUF models; llama-server exposes an OpenAI-compatible API."
        case .ollama: "Model runner with its own model store; serves an OpenAI-compatible API under /v1."
        case .mlxLM: "Apple MLX text generation (mlx_lm.server) for MLX/safetensors checkpoints."
        case .mlxVLM: "Apple MLX vision-language server (mlx_vlm.server) for image+text models."
        case .lmStudio: "LM Studio's headless server driven through the `lms` CLI (GGUF and MLX)."
        case .vllm: "High-throughput server (`vllm serve`); on Apple silicon via the vllm-metal plugin."
        }
    }

    var symbol: String {
        switch self {
        case .llamaCpp: "hare"
        case .ollama: "shippingbox"
        case .mlxLM: "apple.logo"
        case .mlxVLM: "eye"
        case .lmStudio: "desktopcomputer"
        case .vllm: "bolt.horizontal"
        }
    }

    /// Port the engine conventionally uses. Shared daemons (Ollama, LM Studio) keep theirs.
    var conventionalPort: Int {
        switch self {
        case .ollama: 11434
        case .lmStudio: 1234
        case .vllm: 8000
        default: 8080
        }
    }

    /// Engines that run as a shared daemon serving many models on one port.
    var isSharedDaemon: Bool { self == .ollama || self == .lmStudio }

    var installHint: String {
        switch self {
        case .llamaCpp: "brew install llama.cpp"
        case .ollama: "brew install ollama   (or download Ollama.app from ollama.com)"
        case .mlxLM: "pip install mlx-lm   (or: uv tool install mlx-lm)"
        case .mlxVLM: "pip install mlx-vlm   (or: uv tool install mlx-vlm)"
        case .lmStudio: "Install LM Studio.app, then run: ~/.lmstudio/bin/lms bootstrap"
        case .vllm: "brew install vllm-metal   (or pip install vllm on a supported setup)"
        }
    }
}

/// An engine installation found on this Mac.
nonisolated struct DetectedEngine: Identifiable, Hashable, Sendable {
    var kind: EngineKind
    /// The program to launch.
    var executable: URL
    /// Arguments that always precede engine arguments (e.g. `-m mlx_lm.server` when launched through Python).
    var baseArguments: [String] = []
    var version: String?
    /// Human-readable facts explaining how this engine was found.
    var evidence: [String] = []
    /// Engine-specific notes, e.g. "vllm-metal (MLX backend)".
    var flavor: String?

    var id: String { kind.rawValue + "|" + executable.path + "|" + baseArguments.joined(separator: " ") }
}
