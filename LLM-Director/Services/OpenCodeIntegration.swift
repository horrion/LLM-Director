import Foundation

/// Generates and writes OpenCode provider configuration for a running server.
///
/// OpenCode talks to any OpenAI-compatible endpoint through the `@ai-sdk/openai-compatible`
/// provider package. LLM Director registers its servers under the provider id `llm-director`,
/// so in OpenCode the model shows up as `llm-director/<model id>`.
nonisolated enum OpenCodeIntegration {
    static let providerID = "llm-director"

    static var globalConfigURL: URL {
        let base = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config")
        let dir = base.appendingPathComponent("opencode")
        let jsonc = dir.appendingPathComponent("opencode.jsonc")
        if FileManager.default.fileExists(atPath: jsonc.path) { return jsonc }
        return dir.appendingPathComponent("opencode.json")
    }

    struct Endpoint: Sendable {
        var baseURL: String
        var modelID: String
        var displayName: String
        var contextLength: Int?
        var apiKey: String
    }

    static func providerBlock(_ endpoints: [Endpoint]) -> [String: Any] {
        var models: [String: Any] = [:]
        for e in endpoints {
            var m: [String: Any] = ["name": e.displayName]
            if let ctx = e.contextLength { m["limit"] = ["context": ctx, "output": min(16384, ctx / 2)] }
            models[e.modelID] = m
        }
        var options: [String: Any] = ["baseURL": endpoints.first?.baseURL ?? "http://127.0.0.1:8080/v1"]
        if let key = endpoints.first?.apiKey, !key.isEmpty { options["apiKey"] = key }
        return ["npm": "@ai-sdk/openai-compatible", "name": "LLM Director (local)", "options": options, "models": models]
    }

    /// A complete opencode.json snippet for one endpoint.
    static func snippet(for e: Endpoint, setDefault: Bool = true) -> String {
        var root: [String: Any] = ["$schema": "https://opencode.ai/config.json",
                                   "provider": [providerID: providerBlock([e])]]
        if setDefault { root["model"] = "\(providerID)/\(e.modelID)" }
        return pretty(root)
    }

    static func pretty(_ object: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Merges the endpoint into the user's global OpenCode config, keeping everything else.
    /// A timestamped backup is written first. Comments in a .jsonc file are not preserved.
    static func write(_ e: Endpoint, setDefault: Bool) throws -> (config: URL, backup: URL?) {
        let fm = FileManager.default
        let url = globalConfigURL
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var root: [String: Any] = [:]
        var backup: URL?
        if fm.fileExists(atPath: url.path) {
            let data = try Data(contentsOf: url)
            guard let parsed = try JSONSerialization.jsonObject(with: data, options: [.json5Allowed]) as? [String: Any] else {
                throw HFError(message: "\(url.path) is not a JSON object; edit it by hand using the snippet.")
            }
            root = parsed
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            let b = url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + ".bak-\(stamp)")
            try data.write(to: b)
            backup = b
        }
        root["$schema"] = root["$schema"] ?? "https://opencode.ai/config.json"
        var providers = root["provider"] as? [String: Any] ?? [:]
        var block = providerBlock([e])
        // Keep model entries for the same baseURL; replace them when the server moved.
        if let existing = providers[providerID] as? [String: Any],
           (existing["options"] as? [String: Any])?["baseURL"] as? String == e.baseURL,
           var oldModels = existing["models"] as? [String: Any] {
            for (k, v) in (block["models"] as? [String: Any] ?? [:]) { oldModels[k] = v }
            block["models"] = oldModels
        }
        providers[providerID] = block
        root["provider"] = providers
        if setDefault { root["model"] = "\(providerID)/\(e.modelID)" }
        try pretty(root).write(to: url, atomically: true, encoding: .utf8)
        return (url, backup)
    }

    static func curlExample(_ e: Endpoint) -> String {
        let auth = e.apiKey.isEmpty ? "" : " \\\n  -H 'Authorization: Bearer \(e.apiKey)'"
        return """
        curl \(e.baseURL)/chat/completions \\
          -H 'Content-Type: application/json'\(auth) \\
          -d '{"model": "\(e.modelID)", "messages": [{"role": "user", "content": "Hello!"}]}'
        """
    }

    static func environmentExample(_ e: Endpoint) -> String {
        """
        export OPENAI_BASE_URL=\(e.baseURL)
        export OPENAI_API_KEY=\(e.apiKey.isEmpty ? "local-no-key" : e.apiKey)
        export OPENAI_MODEL=\(e.modelID)
        """
    }
}
