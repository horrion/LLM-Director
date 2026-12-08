import Foundation
import Security

// MARK: API models

nonisolated struct HFModelSummary: Decodable, Identifiable, Hashable, Sendable {
    var id: String
    var downloads: Int?
    var likes: Int?
    var tags: [String]?
    var pipeline_tag: String?
    var library_name: String?
    var lastModified: String?
    var gated: GatedValue?

    var isGated: Bool { gated?.isGated ?? false }
}

/// `gated` is `false` or a string such as "auto"/"manual".
nonisolated enum GatedValue: Decodable, Hashable, Sendable {
    case flag(Bool), mode(String)
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let b = try? c.decode(Bool.self) { self = .flag(b) } else { self = .mode((try? c.decode(String.self)) ?? "") }
    }
    var isGated: Bool { if case .flag(let b) = self { return b } else { return true } }
}

nonisolated struct HFSibling: Decodable, Hashable, Sendable {
    struct LFS: Decodable, Hashable, Sendable { var sha256: String?; var size: Int64? }
    var rfilename: String
    var size: Int64?
    var blobId: String?
    var lfs: LFS?
}

nonisolated struct HFModelDetail: Decodable, Sendable {
    struct Config: Decodable, Sendable {
        var model_type: String?
        var architectures: [String]?
    }
    var id: String
    var sha: String?
    var tags: [String]?
    var pipeline_tag: String?
    var library_name: String?
    var siblings: [HFSibling]?
    var config: Config?
    var gated: GatedValue?
    var downloads: Int?
    var likes: Int?
}

/// A file to fetch from a repo, with the hash Hugging Face uses as its cache blob name.
nonisolated struct RemoteFile: Hashable, Sendable {
    var path: String
    var size: Int64
    var etag: String
}

/// A downloadable unit of a repo (one GGUF quant, or the full MLX/safetensors checkout).
nonisolated struct RemoteVariant: Identifiable, Hashable, Sendable {
    var label: String
    var detail: String
    var files: [RemoteFile]
    var traits: ModelTraits
    var size: Int64 { files.reduce(0) { $0 + $1.size } }
    var id: String { label + "|" + (files.first?.path ?? "") }
}

nonisolated enum HFFilter: String, CaseIterable, Identifiable {
    case all = "All", gguf = "GGUF", mlx = "MLX"
    var id: String { rawValue }
}

nonisolated enum HFSort: String, CaseIterable, Identifiable {
    case downloads = "Downloads", likes = "Likes", trending = "Trending", lastModified = "Recently updated"
    var id: String { rawValue }
    var apiValue: String {
        switch self {
        case .downloads: "downloads"
        case .likes: "likes"
        case .trending: "trendingScore"
        case .lastModified: "lastModified"
        }
    }
}

// MARK: Client

nonisolated enum HuggingFaceClient {
    static let base = URL(string: "https://huggingface.co")!

    static func request(_ url: URL) -> URLRequest {
        var req = URLRequest(url: url)
        req.setValue("LLM-Director/1.0", forHTTPHeaderField: "User-Agent")
        if let token = Keychain.huggingFaceToken, !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return req
    }

    @concurrent
    static func search(_ query: String, filter: HFFilter, sort: HFSort, limit: Int = 50) async throws -> [HFModelSummary] {
        var comps = URLComponents(url: base.appendingPathComponent("api/models"), resolvingAgainstBaseURL: false)!
        var items = [URLQueryItem(name: "limit", value: String(limit)),
                     URLQueryItem(name: "sort", value: sort.apiValue),
                     URLQueryItem(name: "direction", value: "-1")]
        if !query.isEmpty { items.append(URLQueryItem(name: "search", value: query)) }
        switch filter {
        case .gguf: items.append(URLQueryItem(name: "filter", value: "gguf"))
        case .mlx: items.append(URLQueryItem(name: "library", value: "mlx"))
        case .all: items.append(URLQueryItem(name: "pipeline_tag", value: "text-generation"))
        }
        comps.queryItems = items
        let (data, response) = try await URLSession.shared.data(for: request(comps.url!))
        try check(response, data)
        return try JSONDecoder().decode([HFModelSummary].self, from: data)
    }

    @concurrent
    static func detail(_ repoID: String) async throws -> HFModelDetail {
        let url = base.appendingPathComponent("api/models/\(repoID)")
        var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "blobs", value: "true")]
        let (data, response) = try await URLSession.shared.data(for: request(comps.url!))
        try check(response, data)
        return try JSONDecoder().decode(HFModelDetail.self, from: data)
    }

    static func check(_ response: URLResponse, _ data: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            if http.statusCode == 401 || http.statusCode == 403 {
                throw HFError(message: msg ?? "Access denied (\(http.statusCode)). Gated repos need a Hugging Face token with access — add it in Settings.")
            }
            throw HFError(message: msg ?? "Hugging Face returned HTTP \(http.statusCode).")
        }
    }

    static func resolveURL(repoID: String, revision: String, path: String) -> URL {
        let encoded = path.split(separator: "/").map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }.joined(separator: "/")
        return URL(string: "https://huggingface.co/\(repoID)/resolve/\(revision)/\(encoded)")!
    }

    /// Splits a repo into downloadable variants and describes each one's traits for compatibility checks.
    static func variants(for detail: HFModelDetail) -> [RemoteVariant] {
        let siblings = detail.siblings ?? []
        func remote(_ s: HFSibling) -> RemoteFile {
            RemoteFile(path: s.rfilename, size: s.lfs?.size ?? s.size ?? 0, etag: s.lfs?.sha256 ?? s.blobId ?? UUID().uuidString)
        }
        let tags = Set(detail.tags ?? [])
        let arch = detail.config?.model_type
        let names = siblings.map { $0.rfilename.lowercased() }
        let isVision = detail.pipeline_tag == "image-text-to-text" || tags.contains("image-text-to-text")
            || names.contains("preprocessor_config.json")
        var result: [RemoteVariant] = []

        // GGUF quants
        let ggufs = siblings.filter { $0.rfilename.lowercased().hasSuffix(".gguf") }
        let mainGGUF = ggufs.filter { !ModelScanner.isMMProj($0.rfilename) }
        let mmprojs = ggufs.filter { ModelScanner.isMMProj($0.rfilename) }
            .sorted { a, b in a.rfilename.lowercased().contains("f16") && !b.rfilename.lowercased().contains("f16") }
        if !mainGGUF.isEmpty {
            let shardRegex = /-(\d{5})-of-(\d{5})\.gguf$/
            var groups: [String: [HFSibling]] = [:]
            for s in mainGGUF { groups[s.rfilename.replacing(shardRegex, with: ".gguf"), default: []].append(s) }
            let support = siblings.filter { ["config.json", "readme.md"].contains($0.rfilename.lowercased()) }
            for (key, members) in groups {
                var files = members.sorted { $0.rfilename < $1.rfilename }.map(remote)
                if let mm = mmprojs.first { files.append(remote(mm)) }
                files += support.map(remote)
                let traits = ModelTraits(format: .gguf, architecture: arch, isVision: isVision || !mmprojs.isEmpty,
                                         hasMMProj: !mmprojs.isEmpty, ggufShardCount: members.count,
                                         quantization: ModelScanner.quantLabel(from: key))
                let shards = members.count > 1 ? " · \(members.count) shards" : ""
                result.append(RemoteVariant(label: ModelScanner.quantLabel(from: key),
                                            detail: (key as NSString).lastPathComponent + shards + (mmprojs.isEmpty ? "" : " + mmproj"),
                                            files: files, traits: traits))
            }
            result.sort { $0.size < $1.size }
        }

        // Full checkout (MLX or transformers safetensors)
        let hasSafetensors = names.contains { $0.hasSuffix(".safetensors") }
        if hasSafetensors {
            let isMLX = detail.library_name == "mlx" || tags.contains("mlx")
            let excludedExt = [".gguf", ".bin", ".pt", ".pth", ".onnx", ".msgpack", ".h5", ".ot", ".tflite"]
            let files = siblings.filter { s in
                let n = s.rfilename.lowercased()
                return !excludedExt.contains(where: { n.hasSuffix($0) }) && !n.hasPrefix("original/")
                    && !n.hasPrefix("onnx/") && !n.hasPrefix(".") && !n.contains("/.")
            }.map(remote)
            var quant: String?
            if let bits = tags.first(where: { $0.hasSuffix("-bit") }) { quant = bits }
            let traits = ModelTraits(format: isMLX ? .mlx : .safetensors, architecture: arch, isVision: isVision, quantization: quant)
            result.append(RemoteVariant(label: isMLX ? "MLX" + (quant.map { " \($0)" } ?? "") : "Safetensors",
                                        detail: "Full repository · \(files.count) files", files: files, traits: traits))
        } else if names.contains(where: { $0.hasSuffix(".bin") && $0.contains("pytorch_model") }) {
            let files = siblings.filter { !$0.rfilename.lowercased().hasSuffix(".gguf") && !$0.rfilename.hasPrefix(".") }.map(remote)
            result.append(RemoteVariant(label: "PyTorch", detail: "Full repository · \(files.count) files", files: files,
                                        traits: ModelTraits(format: .pytorch, architecture: arch, isVision: isVision)))
        }
        return result
    }
}

nonisolated struct HFError: LocalizedError, Sendable {
    var message: String
    var errorDescription: String? { message }
}

// MARK: Account

/// The signed-in Hugging Face account, from `GET /api/whoami-v2`.
nonisolated struct HFAccount: Sendable, Equatable {
    var name: String
    var fullName: String?
    var tokenName: String?
    var tokenRole: String?   // "read", "write" or "fineGrained"
}

extension HuggingFaceClient {
    /// Page where users create an access token (read access is enough for downloads).
    static let newTokenURL = URL(string: "https://huggingface.co/settings/tokens/new?tokenType=read&description=LLM%20Director")!

    /// Checks a token (or the active one when nil) and returns the account it belongs to.
    @concurrent
    static func whoami(token: String? = nil) async throws -> HFAccount {
        guard let token = token ?? Keychain.huggingFaceToken, !token.isEmpty else {
            throw HFError(message: "No Hugging Face token set.")
        }
        var req = URLRequest(url: base.appendingPathComponent("api/whoami-v2"))
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("LLM-Director/1.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: req)
        if (response as? HTTPURLResponse)?.statusCode == 401 {
            throw HFError(message: "Hugging Face rejected this token. Check that it was copied completely and has not been revoked.")
        }
        try check(response, data)
        let json = (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let access = (json["auth"] as? [String: Any])?["accessToken"] as? [String: Any]
        return HFAccount(name: json["name"] as? String ?? "unknown",
                         fullName: json["fullname"] as? String,
                         tokenName: access?["displayName"] as? String,
                         tokenRole: access?["role"] as? String)
    }
}

// MARK: Keychain (Hugging Face token)

/// Where the active Hugging Face token comes from, in priority order.
nonisolated enum TokenSource: String, Sendable {
    case environment = "HF_TOKEN environment variable"
    case keychain = "LLM Director (Keychain)"
    case hfCLI = "hf auth login (~/.cache/huggingface/token)"
}

nonisolated enum Keychain {
    private static let service = "io.github.horrion.LLMDirector"
    private static let account = "huggingface-token"

    static var hfCLITokenFile: URL {
        let env = ProcessInfo.processInfo.environment
        if let path = env["HF_TOKEN_PATH"] { return URL(fileURLWithPath: path) }
        let home = env["HF_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/huggingface")
        return home.appendingPathComponent("token")
    }

    /// The token used for requests, with its source.
    static var activeToken: (token: String, source: TokenSource)? {
        if let env = ProcessInfo.processInfo.environment["HF_TOKEN"], !env.isEmpty { return (env, .environment) }
        if let stored = keychainToken { return (stored, .keychain) }
        if let file = try? String(contentsOf: hfCLITokenFile, encoding: .utf8) {
            let trimmed = file.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return (trimmed, .hfCLI) }
        }
        return nil
    }

    static var huggingFaceToken: String? { activeToken?.token }

    private static var keychainToken: String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        let value = String(data: data, encoding: .utf8)
        return value?.isEmpty == false ? value : nil
    }

    static func storedTokenInKeychain() -> Bool { keychainToken != nil }

    static func setHuggingFaceToken(_ token: String?) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service, kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        guard let token, !token.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(token.utf8)
        add[kSecAttrLabel as String] = "LLM Director – Hugging Face token"
        SecItemAdd(add as CFDictionary, nil)
    }
}
