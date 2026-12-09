import Foundation
import Observation

/// User-chosen options for launching a model.
nonisolated struct LaunchSettings: Codable, Hashable, Sendable {
    var engine: EngineKind
    var port: Int
    var allowLAN = false
    var contextLength: Int? = 32768
    var ggufPath: String?          // chosen quant for GGUF models
    var useMMProj = true
    var gpuLayers: Int = 999       // llama.cpp
    var extraArguments = ""
    var apiKey = ""                // optional bearer key (llama.cpp, mlx-vlm, vLLM)

    var host: String { allowLAN ? "0.0.0.0" : "127.0.0.1" }
}

/// A running (or starting) local API server.
@Observable
final class ServerInstance: Identifiable {
    enum Status: Equatable {
        case starting(String), running, failed(String), stopped
        var label: String {
            switch self {
            case .starting(let s): s
            case .running: "Running"
            case .failed: "Failed"
            case .stopped: "Stopped"
            }
        }
    }

    let id = UUID()
    let engine: EngineKind
    let modelName: String
    let modelID: String?
    var apiModelID: String
    let settings: LaunchSettings
    var port: Int
    var commandLine: String = ""
    var status: Status = .starting("Starting…")
    var log: String = ""
    var startedAt = Date()
    /// True for servers found running that LLM Director did not start.
    let isExternal: Bool
    var externalModels: [String] = []

    @ObservationIgnored var process: Process?
    @ObservationIgnored var spawnedDaemon = false   // we launched `ollama serve`
    @ObservationIgnored var healthTask: Task<Void, Never>?

    init(engine: EngineKind, modelName: String, modelID: String?, apiModelID: String,
         settings: LaunchSettings, port: Int, isExternal: Bool = false) {
        self.engine = engine
        self.modelName = modelName
        self.modelID = modelID
        self.apiModelID = apiModelID
        self.settings = settings
        self.port = port
        self.isExternal = isExternal
    }

    /// URL other apps should use (always loopback; with LAN enabled other machines use this Mac's IP).
    var baseURL: String { "http://127.0.0.1:\(port)/v1" }
    var isAlive: Bool {
        switch status { case .running, .starting: true; default: false }
    }

    func append(_ text: String) {
        log += text
        if log.count > 200_000 { log = String(log.suffix(150_000)) }
    }
}

@Observable
final class ServerManager {
    var servers: [ServerInstance] = []

    var running: [ServerInstance] { servers.filter { $0.isAlive } }

    // MARK: Launch

    func launch(model: LocalModel, engine: DetectedEngine, settings: LaunchSettings) async {
        let server = ServerInstance(engine: engine.kind, modelName: model.name, modelID: model.id,
                                    apiModelID: Self.apiName(for: model), settings: settings, port: settings.port)
        servers.insert(server, at: 0)
        do {
            switch engine.kind {
            case .ollama: try await launchOllama(server, model: model, engine: engine)
            case .lmStudio: try await launchLMStudio(server, model: model, engine: engine)
            default: try launchProcess(server, model: model, engine: engine)
            }
        } catch {
            server.status = .failed(error.localizedDescription)
            server.append("\n[LLM Director] \(error.localizedDescription)\n")
        }
    }

    /// The name clients put in the `model` field.
    static func apiName(for model: LocalModel) -> String {
        if let tag = model.ollamaTag { return tag }
        let raw = (model.repoID ?? model.name).split(separator: "/").last.map(String.init) ?? model.name
        return raw.lowercased().replacingOccurrences(of: " ", with: "-")
    }

    private func launchProcess(_ server: ServerInstance, model: LocalModel, engine: DetectedEngine) throws {
        let s = settings(server)
        var args = engine.baseArguments
        var env: [String: String] = [:]
        let extra = Self.splitArguments(s.extraArguments)

        switch engine.kind {
        case .llamaCpp:
            let file = s.ggufPath ?? model.ggufVariants.first?.firstFile.path ?? model.loadURL.path
            args += ["-m", file, "--host", s.host, "--port", "\(s.port)", "--alias", server.apiModelID,
                     "-ngl", "\(s.gpuLayers)", "--jinja"]
            if let ctx = s.contextLength { args += ["-c", "\(ctx)"] }
            if s.useMMProj, let mm = model.mmprojFile { args += ["--mmproj", mm.path] }
            if !s.apiKey.isEmpty { args += ["--api-key", s.apiKey] }

        case .mlxLM, .mlxVLM:
            // Use the HF repo id for cached models so the server reports a clean model name.
            let target: String
            if model.source == .huggingFaceCache, let repo = model.repoID {
                target = repo
                env["HF_HUB_OFFLINE"] = "1"
            } else {
                target = model.loadURL.path
            }
            server.apiModelID = target
            args += ["--model", target, "--host", s.host, "--port", "\(s.port)"]
            if engine.kind == .mlxVLM {
                if let ctx = s.contextLength { args += ["--max-kv-size", "\(ctx)"] }
                if !s.apiKey.isEmpty { args += ["--api-key", s.apiKey] }
            }

        case .vllm:
            let target = model.source == .huggingFaceCache ? (model.repoID ?? model.loadURL.path) : model.loadURL.path
            if model.source == .huggingFaceCache { env["HF_HUB_OFFLINE"] = "1" }
            args += ["serve", target, "--host", s.host, "--port", "\(s.port)", "--served-model-name", server.apiModelID]
            if let ctx = s.contextLength { args += ["--max-model-len", "\(ctx)"] }
            if !s.apiKey.isEmpty { args += ["--api-key", s.apiKey] }

        case .ollama, .lmStudio:
            break
        }
        args += extra
        try spawn(server, executable: engine.executable, arguments: args, environment: env)
        startHealthCheck(server)
    }

    private func settings(_ server: ServerInstance) -> LaunchSettings { server.settings }

    private func spawn(_ server: ServerInstance, executable: URL, arguments: [String], environment: [String: String]) throws {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = Shell.environment(adding: environment.merging(["PYTHONUNBUFFERED": "1"]) { a, _ in a })
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak server] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            let text = String(decoding: data, as: UTF8.self)
            Task { @MainActor in server?.append(text) }
        }
        process.terminationHandler = { [weak server] proc in
            let code = proc.terminationStatus
            Task { @MainActor in
                guard let server else { return }
                server.process = nil
                server.healthTask?.cancel()
                if case .stopped = server.status { return }
                if case .failed = server.status { return }   // already explained (e.g. by the health check)
                let tail = server.log.split(separator: "\n").suffix(4).joined(separator: "\n")
                server.status = .failed("Exited with code \(code). \(tail)")
            }
        }
        let envPrefix = environment.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: " ")
        server.commandLine = (envPrefix.isEmpty ? "" : envPrefix + " ") + Shell.commandLine(executable, arguments)
        server.append("$ \(server.commandLine)\n")
        try process.run()
        server.process = process
        server.status = .starting("Loading model…")
    }

    /// Polls `/v1/models` until the server answers (model loading can take minutes).
    private func startHealthCheck(_ server: ServerInstance, path: String = "/v1/models") {
        server.healthTask = Task { [weak server] in
            let deadline = Date().addingTimeInterval(60 * 20)
            var consecutiveErrors = 0
            while Date() < deadline, !Task.isCancelled {
                guard let s = server, s.isAlive else { return }
                let code = await Self.probeStatus(port: s.port, path: path, apiKey: s.settings.apiKey)
                if code == 200 {
                    if case .starting = s.status { s.status = .running; s.append("\n[LLM Director] Server is ready at \(s.baseURL)\n") }
                    return
                }
                // 503 means "still loading" (llama.cpp); other 5xx/4xx on every probe means a broken server.
                if let code, code != 503, code >= 400 {
                    consecutiveErrors += 1
                    if consecutiveErrors >= 20 {
                        s.status = .failed("The server is running but answers every request with HTTP \(code). See the log for the error; this is often a broken Python environment. If the engine is installed more than once, choose another installation on the Engines screen.")
                        s.append("\n[LLM Director] Giving up: HTTP \(code) on \(path) for 20 s. Stopping the server.\n")
                        s.process?.terminate()
                        return
                    }
                } else {
                    consecutiveErrors = 0
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    @concurrent
    static func probe(port: Int, path: String = "/v1/models", apiKey: String = "") async -> Bool {
        await probeStatus(port: port, path: path, apiKey: apiKey) == 200
    }

    /// HTTP status of a GET, or nil when nothing answered.
    @concurrent
    static func probeStatus(port: Int, path: String = "/v1/models", apiKey: String = "") async -> Int? {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
        req.timeoutInterval = 3
        if !apiKey.isEmpty { req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        guard let (_, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse else { return nil }
        return http.statusCode
    }

    @concurrent
    static func fetchJSON(port: Int, path: String) async -> Any? {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
        req.timeoutInterval = 2
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    // MARK: Ollama

    private func launchOllama(_ server: ServerInstance, model: LocalModel, engine: DetectedEngine) async throws {
        let s = server.settings
        let hostEnv = ["OLLAMA_HOST": "\(s.host):\(s.port)"]
        if await Self.probe(port: s.port, path: "/api/version") {
            server.append("[LLM Director] Using the Ollama server already running on port \(s.port).\n")
        } else {
            server.append("[LLM Director] Starting `ollama serve` on port \(s.port)…\n")
            try spawn(server, executable: engine.executable, arguments: ["serve"], environment: hostEnv)
            server.spawnedDaemon = true
            for _ in 0..<30 {
                if await Self.probe(port: s.port, path: "/api/version") { break }
                try await Task.sleep(for: .milliseconds(500))
            }
        }

        // Pick or create the model in Ollama's store.
        var name: String
        var modelfileFrom: String?
        if let tag = model.ollamaTag {
            name = tag
            if let ctx = s.contextLength {
                modelfileFrom = tag
                name = Self.ollamaSafeName(tag.replacingOccurrences(of: ":", with: "-")) + ":ctx\(ctx / 1024)k"
            }
        } else {
            let file = s.ggufPath ?? model.ggufVariants.first?.firstFile.path ?? model.loadURL.path
            let quant = ModelScanner.quantLabel(from: file).lowercased()
            name = "llm-director/" + Self.ollamaSafeName(Self.apiName(for: model)) + ":" + Self.ollamaSafeName(quant)
            if let ctx = s.contextLength { name += "-ctx\(ctx / 1024)k" }
            modelfileFrom = file
        }
        if let from = modelfileFrom {
            server.status = .starting(model.ollamaTag == nil ? "Importing into Ollama…" : "Applying context length…")
            var modelfile = "FROM \(from)\n"
            if let ctx = s.contextLength { modelfile += "PARAMETER num_ctx \(ctx)\n" }
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("llm-director-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let mf = dir.appendingPathComponent("Modelfile")
            try modelfile.write(to: mf, atomically: true, encoding: .utf8)
            server.append("[LLM Director] ollama create \(name) with Modelfile:\n\(modelfile)")
            let result = await Shell.run(engine.executable, ["create", name, "-f", mf.path], environment: hostEnv, timeout: 60 * 60)
            try? FileManager.default.removeItem(at: dir)
            guard let result, result.succeeded else {
                throw HFError(message: "ollama create failed: \(result?.combined.suffix(400) ?? "could not run ollama")")
            }
        }
        server.apiModelID = name
        server.commandLine = "OLLAMA_HOST=\(s.host):\(s.port) \(engine.executable.path) serve   # model: \(name)"
        server.status = .starting("Loading \(name)…")
        // Load the model and keep it resident until stopped.
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(s.port)/api/generate")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 60 * 20
        req.httpBody = try JSONSerialization.data(withJSONObject: ["model": name, "keep_alive": -1])
        let (data, response) = try await URLSession.shared.data(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw HFError(message: "Ollama could not load \(name): \(String(decoding: data, as: UTF8.self))")
        }
        server.status = .running
        server.append("[LLM Director] \(name) loaded. OpenAI-compatible API: \(server.baseURL)\n")
    }

    static func ollamaSafeName(_ s: String) -> String {
        let allowed = CharacterSet.lowercaseLetters.union(.decimalDigits).union(CharacterSet(charactersIn: "._-"))
        return String(s.lowercased().unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
    }

    // MARK: LM Studio

    private func launchLMStudio(_ server: ServerInstance, model: LocalModel, engine: DetectedEngine) async throws {
        let s = server.settings
        guard ModelScanner.lmStudioIsSetUp else {
            throw HFError(message: "LM Studio has not been set up on this Mac yet. Open LM Studio.app once, then try again.")
        }
        guard let key = model.lmStudioKey else { throw HFError(message: "Model is not in LM Studio's library.") }
        if !(await Self.probe(port: s.port)) {
            server.status = .starting("Starting LM Studio server…")
            var args = ["server", "start", "--port", "\(s.port)"]
            if s.allowLAN { args.append("--bind=0.0.0.0") }
            let r = await Shell.run(engine.executable, args, timeout: 60)
            server.append("$ lms \(args.joined(separator: " "))\n\(r?.combined ?? "")\n")
        }
        var loadKey = key
        if let gguf = s.ggufPath, model.ggufVariants.count > 1 {
            loadKey = key + "/" + (gguf as NSString).lastPathComponent
        }
        let identifier = Self.apiName(for: model)
        var args = ["load", loadKey, "--identifier", identifier, "-y"]
        if let ctx = s.contextLength { args += ["--context-length", "\(ctx)"] }
        args += Self.splitArguments(s.extraArguments)
        server.status = .starting("Loading in LM Studio…")
        server.commandLine = Shell.commandLine(engine.executable, args)
        server.append("$ \(server.commandLine)\n")
        let r = await Shell.run(engine.executable, args, timeout: 60 * 20)
        server.append((r?.combined ?? "") + "\n")
        guard let r, r.succeeded else { throw HFError(message: "lms load failed. See log.") }
        server.apiModelID = identifier
        server.status = .running
    }

    // MARK: Stop

    func stop(_ server: ServerInstance, engines: [DetectedEngine]) async {
        server.healthTask?.cancel()
        let previous = server.status
        server.status = .stopped
        switch server.engine {
        case .ollama:
            var req = URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)/api/generate")!)
            req.httpMethod = "POST"
            req.httpBody = try? JSONSerialization.data(withJSONObject: ["model": server.apiModelID, "keep_alive": 0])
            _ = try? await URLSession.shared.data(for: req)
            let othersUseDaemon = servers.contains { $0 !== server && $0.engine == .ollama && $0.port == server.port && $0.isAlive }
            if server.spawnedDaemon && !othersUseDaemon { server.process?.terminate() }
        case .lmStudio:
            if let lms = engines.first(where: { $0.kind == .lmStudio }) {
                let r = await Shell.run(lms.executable, ["unload", server.apiModelID], timeout: 30)
                server.append("$ lms unload \(server.apiModelID)\n\(r?.combined ?? "")\n")
            }
        default:
            if let p = server.process, p.isRunning {
                p.terminate()
                let pid = p.processIdentifier
                // Escalate if the engine ignores SIGTERM.
                Task {
                    try? await Task.sleep(for: .seconds(8))
                    if p.isRunning { kill(pid, SIGKILL) }
                }
            } else if case .failed = previous {
                server.status = previous
            }
        }
        server.append("\n[LLM Director] Stopped.\n")
    }

    func remove(_ server: ServerInstance) {
        servers.removeAll { $0 === server }
    }

    /// Called on app quit: stop everything this app started.
    func terminateAll() {
        for s in servers where s.process?.isRunning == true {
            s.status = .stopped
            s.process?.terminate()
        }
    }

    // MARK: External servers

    /// Finds OpenAI-compatible servers on well-known ports that this app did not start.
    func refreshExternal() async {
        let ours = Set(servers.filter { !$0.isExternal && $0.isAlive }.map(\.port))
        var found: [ServerInstance] = []
        let candidates: [(Int, EngineKind)] = [(11434, .ollama), (1234, .lmStudio), (8080, .llamaCpp),
                                               (8000, .vllm), (8081, .llamaCpp), (5000, .llamaCpp)]
        for (port, kind) in candidates where !ours.contains(port) {
            if kind == .ollama {
                guard let ps = await Self.fetchJSON(port: port, path: "/api/ps") as? [String: Any] else { continue }
                let loaded = (ps["models"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
                let s = ServerInstance(engine: .ollama, modelName: loaded.isEmpty ? "Ollama (no model loaded)" : loaded.joined(separator: ", "),
                                       modelID: nil, apiModelID: loaded.first ?? "", settings: LaunchSettings(engine: .ollama, port: port),
                                       port: port, isExternal: true)
                s.externalModels = loaded
                s.status = .running
                found.append(s)
                continue
            }
            guard let json = await Self.fetchJSON(port: port, path: "/v1/models") as? [String: Any] else { continue }
            let ids = (json["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
            let s = ServerInstance(engine: kind, modelName: ids.isEmpty ? "Unknown model" : ids.prefix(3).joined(separator: ", "),
                                   modelID: nil, apiModelID: ids.first ?? "", settings: LaunchSettings(engine: kind, port: port),
                                   port: port, isExternal: true)
            s.externalModels = ids
            s.status = .running
            found.append(s)
        }
        servers.removeAll { $0.isExternal }
        servers.append(contentsOf: found)
    }

    // MARK: Helpers

    /// Splits a shell-like argument string, honouring single and double quotes.
    static func splitArguments(_ s: String) -> [String] {
        var args: [String] = []
        var current = ""
        var quote: Character?
        var hasToken = false
        for ch in s {
            if let q = quote {
                if ch == q { quote = nil } else { current.append(ch) }
            } else if ch == "\"" || ch == "'" {
                quote = ch; hasToken = true
            } else if ch.isWhitespace {
                if hasToken { args.append(current); current = ""; hasToken = false }
            } else {
                current.append(ch); hasToken = true
            }
        }
        if hasToken { args.append(current) }
        return args
    }
}
