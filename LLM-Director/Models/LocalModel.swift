import Foundation

/// Weight format of a model checkout.
nonisolated enum WeightFormat: String, Codable, Sendable, CaseIterable {
    case gguf = "GGUF"
    case mlx = "MLX"
    case safetensors = "Safetensors"
    case pytorch = "PyTorch .bin"
    case ollamaBlob = "Ollama store"
}

/// Where a model lives on disk.
nonisolated enum ModelSource: String, Codable, Sendable, CaseIterable {
    case huggingFaceCache = "Hugging Face cache"
    case ollama = "Ollama store"
    case lmStudio = "LM Studio"
    case customFolder = "Custom folder"

    var symbol: String {
        switch self {
        case .huggingFaceCache: "face.smiling"
        case .ollama: "shippingbox"
        case .lmStudio: "desktopcomputer"
        case .customFolder: "folder"
        }
    }
}

/// The properties compatibility decisions are based on. Shared by local models and remote variants.
nonisolated struct ModelTraits: Hashable, Sendable {
    var format: WeightFormat
    var source: ModelSource?
    var architecture: String?
    var isVision: Bool = false
    var hasMMProj: Bool = false
    var ggufShardCount: Int = 0
    var quantization: String?
    /// True when GGUF magic bytes were verified on an Ollama blob.
    var ollamaBlobIsGGUF: Bool = false
    /// The weights referenced by the model's manifest are not on disk.
    var weightsMissing: Bool = false
}

nonisolated struct ModelFile: Identifiable, Hashable, Sendable {
    var name: String          // path relative to the model root
    var url: URL
    var size: Int64
    var id: String { url.path }
}

/// One loadable GGUF weight set (possibly sharded) inside a model folder.
nonisolated struct GGUFVariant: Identifiable, Hashable, Sendable {
    var label: String         // e.g. Q4_K_M
    var firstFile: URL        // the file to pass to engines (first shard)
    var shardCount: Int
    var size: Int64
    var id: String { firstFile.path }
}

/// A model that is present on this Mac.
nonisolated struct LocalModel: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var repoID: String?
    var source: ModelSource
    var traits: ModelTraits
    /// Directory (or file) that engines load from.
    var loadURL: URL
    /// Directory to reveal / delete (e.g. the models--org--name folder for HF cache).
    var containerURL: URL
    var files: [ModelFile]
    var sizeBytes: Int64
    var ggufVariants: [GGUFVariant] = []
    var mmprojFile: URL?
    var ollamaTag: String?
    var lmStudioKey: String?
    var modified: Date?
    var notes: [String] = []

    var format: WeightFormat { traits.format }
}

/// A compatibility verdict plus the evidence behind it.
nonisolated struct Compatibility: Hashable, Sendable {
    enum Level: Int, Comparable, Sendable {
        case unsupported = 0, needsImport, likely, compatible, native
        static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }

        var label: String {
            switch self {
            case .native: "Native"
            case .compatible: "Compatible"
            case .likely: "Likely"
            case .needsImport: "Needs import"
            case .unsupported: "Not supported"
            }
        }
        var symbol: String {
            switch self {
            case .native: "checkmark.seal.fill"
            case .compatible: "checkmark.circle.fill"
            case .likely: "questionmark.circle.fill"
            case .needsImport: "arrow.down.circle"
            case .unsupported: "xmark.circle"
            }
        }
    }

    var level: Level
    var reasons: [String]

    /// Whether LLM Director can launch this combination.
    var canLaunch: Bool { level >= .likely }
}
