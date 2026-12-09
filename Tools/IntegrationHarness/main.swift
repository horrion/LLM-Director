import Foundation

// Headless integration harness: downloads small models with DownloadManager, scans them with
// ModelScanner, launches them with ServerManager on the requested engines, sends one chat
// request, then stops the server. Usage: harness <repo> <engine> [<repo> <engine> ...]

@MainActor
func run() async {
    let args = Array(CommandLine.arguments.dropFirst())
    var pairs: [(String, EngineKind)] = []
    var i = 0
    while i + 1 < args.count {
        guard let kind = EngineKind(rawValue: args[i + 1]) else { print("bad engine \(args[i + 1])"); exit(2) }
        pairs.append((args[i], kind)); i += 2
    }
    let engines = await EngineDiscovery.discover()
    print("Engines:", engines.map { "\($0.kind.rawValue)@\($0.executable.path) \($0.version ?? "?")" })

    // 1. Download
    let downloads = DownloadManager()
    for repo in Set(pairs.map(\.0)) {
        let detail = try! await HuggingFaceClient.detail(repo)
        let variants = HuggingFaceClient.variants(for: detail)
        guard let v = variants.first(where: { $0.traits.format != .gguf }) ?? variants.first else { print("no variant for \(repo)"); exit(1) }
        print("Download \(repo) [\(v.label)] \(v.files.count) files \(Format.bytes(v.size))")
        downloads.enqueue(repoID: repo, revision: detail.sha ?? "main", variant: v)
    }
    while downloads.jobs.contains(where: \.isActive) { try? await Task.sleep(for: .seconds(1)) }
    for j in downloads.jobs { print("  \(j.repoID): \(j.state)") }

    // 2. Scan
    let models = await ModelScanner.scanAll(customFolders: [])

    // 3. Launch each pair
    let servers = ServerManager()
    var results: [String] = []
    for (repo, kind) in pairs {
        guard let model = models.first(where: { $0.repoID == repo && $0.source == .huggingFaceCache }) else { results.append("\(repo) \(kind): NOT FOUND after download"); continue }
        let comp = CompatibilityRules.evaluate(model.traits, for: kind, engine: engines.first { $0.kind == kind })
        print("\n== \(repo) on \(kind.displayName): \(model.format.rawValue) vision=\(model.traits.isVision) → \(comp.level.label)")
        let prefer = ProcessInfo.processInfo.environment["PREFER"] ?? ""
        guard let engine = engines.first(where: { $0.kind == kind && (prefer.isEmpty || $0.executable.path.contains(prefer)) }) ?? engines.first(where: { $0.kind == kind }) else { results.append("\(repo) \(kind): engine missing"); continue }
        var s = LaunchSettings(engine: kind, port: Shell.firstFreePort(startingAt: 8090))
        s.contextLength = 4096
        await servers.launch(model: model, engine: engine, settings: s)
        guard let server = servers.servers.first else { continue }
        let deadline = Date().addingTimeInterval(600)
        while Date() < deadline, case .starting = server.status { try? await Task.sleep(for: .seconds(1)) }
        print("engine:", engine.executable.path)
        print("status:", server.status, "| model id:", server.apiModelID)
        print("cmd:", server.commandLine)
        var line = "\(repo) on \(kind.displayName): \(server.status.label)"
        if server.status == .running {
            var req = URLRequest(url: URL(string: server.baseURL + "/chat/completions")!)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.timeoutInterval = 300
            var body: [String: Any] = ["model": server.apiModelID, "max_tokens": 40,
                                       "messages": [["role": "user", "content": "Say hello in five words."]]]
            if kind == .mlxVLM {
                // 1x1 red PNG as an image part
                let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg=="
                body["messages"] = [["role": "user", "content": [
                    ["type": "text", "text": "What color is this image?"],
                    ["type": "image_url", "image_url": ["url": "data:image/png;base64,\(png)"]]]]]
            }
            req.httpBody = try! JSONSerialization.data(withJSONObject: body)
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                let message = (json?["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any]
                // Reasoning models may spend a short token budget on "reasoning" and leave content empty.
                let msg = (message?["content"] as? String) ?? (message?["reasoning"] as? String).map { "[reasoning] " + $0 }
                let returnedModel = json?["model"] as? String
                line += " | HTTP \(code) | model=\(returnedModel ?? "-") | reply=\(msg.map { String($0.prefix(80)).replacingOccurrences(of: "\n", with: " ") } ?? String(decoding: data.prefix(200), as: UTF8.self))"
            } catch { line += " | request error \(error.localizedDescription)" }
        } else {
            print("--- log tail ---\n" + server.log.split(separator: "\n").suffix(25).joined(separator: "\n"))
        }
        await servers.stop(server, engines: engines)
        try? await Task.sleep(for: .seconds(3))
        let pid = server.process?.processIdentifier
        line += " | stopped, process running=\(server.process?.isRunning ?? false)\(pid.map { " pid \($0)" } ?? "")"
        servers.remove(server)
        results.append(line)
    }
    print("\n===== RESULTS =====")
    results.forEach { print($0) }
    exit(0)
}

Task { await run() }
RunLoop.main.run()
