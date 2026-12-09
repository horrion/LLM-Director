import Foundation

/// Finds inference engines installed on this Mac by searching the login-shell PATH,
/// Homebrew, Python/conda environments, uv/pipx tool dirs and app bundles.
nonisolated enum EngineDiscovery {
    static var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    /// Directories searched for executables, in priority order, de-duplicated.
    static func searchDirectories() -> [URL] {
        let fm = FileManager.default
        var dirs: [String] = Shell.loginPATH.split(separator: ":").map(String.init)
        let h = home.path
        dirs += ["/opt/homebrew/bin", "/usr/local/bin", "\(h)/.local/bin", "\(h)/bin",
                 "\(h)/.lmstudio/bin", "\(h)/.pyenv/shims", "\(h)/.cargo/bin"]
        // conda / mamba installs and their environments
        for base in ["miniconda3", "anaconda3", "miniforge3", "mambaforge", "micromamba", ".conda"] {
            let root = "\(h)/\(base)"
            dirs.append("\(root)/bin")
            if let envs = try? fm.contentsOfDirectory(atPath: "\(root)/envs") {
                dirs += envs.map { "\(root)/envs/\($0)/bin" }
            }
        }
        dirs.append("/opt/homebrew/Caskroom/miniforge/base/bin")
        // Common virtualenv locations
        for venvRoot in ["\(h)/.venv", "\(h)/venv", "\(h)/.virtualenvs"] {
            dirs.append("\(venvRoot)/bin")
            if let envs = try? fm.contentsOfDirectory(atPath: venvRoot) {
                dirs += envs.map { "\(venvRoot)/\($0)/bin" }
            }
        }
        var seen = Set<String>()
        return dirs.compactMap { dir in
            let std = (dir as NSString).standardizingPath
            guard !std.isEmpty, seen.insert(std).inserted else { return nil }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: std, isDirectory: &isDir), isDir.boolValue else { return nil }
            return URL(fileURLWithPath: std)
        }
    }

    static func findExecutables(named name: String, in dirs: [URL]) -> [URL] {
        let fm = FileManager.default
        var results: [URL] = []
        var seenReal = Set<String>()
        for dir in dirs {
            let candidate = dir.appendingPathComponent(name)
            guard fm.isExecutableFile(atPath: candidate.path) else { continue }
            let real = candidate.resolvingSymlinksInPath().path
            if seenReal.insert(real).inserted { results.append(candidate) }
        }
        return results
    }

    /// Reads a script's `#!` interpreter line, if any.
    static func shebangInterpreter(of url: URL) -> URL? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 256),
              let text = String(data: data, encoding: .utf8), text.hasPrefix("#!") else { return nil }
        let line = text.dropFirst(2).split(separator: "\n").first.map(String.init) ?? ""
        let parts = line.split(separator: " ").map(String.init)
        guard let first = parts.first else { return nil }
        if first.hasSuffix("/env"), parts.count > 1 { return nil }
        return URL(fileURLWithPath: first)
    }

    @concurrent
    static func discover() async -> [DetectedEngine] {
        let dirs = searchDirectories()
        var engines: [DetectedEngine] = []

        // llama.cpp
        for exe in findExecutables(named: "llama-server", in: dirs) {
            let out = await Shell.run(exe, ["--version"], timeout: 8)
            let version = out.flatMap { r in
                r.combined.split(separator: "\n").first(where: { $0.contains("version") }).map {
                    String($0).replacingOccurrences(of: "version:", with: "").trimmingCharacters(in: .whitespaces)
                }
            }
            engines.append(DetectedEngine(kind: .llamaCpp, executable: exe, version: version,
                                          evidence: ["llama-server found at \(exe.path)", resolvedNote(exe)].compactMap { $0 }))
        }

        // Ollama: CLI on PATH, or the binary inside Ollama.app
        var ollamaExes = findExecutables(named: "ollama", in: dirs)
        for app in ["/Applications/Ollama.app", "\(home.path)/Applications/Ollama.app"] {
            let bundled = URL(fileURLWithPath: app + "/Contents/Resources/ollama")
            if FileManager.default.isExecutableFile(atPath: bundled.path),
               !ollamaExes.contains(where: { $0.resolvingSymlinksInPath() == bundled.resolvingSymlinksInPath() }) {
                ollamaExes.append(bundled)
            }
        }
        for exe in ollamaExes {
            let out = await Shell.run(exe, ["--version"], timeout: 8)
            let version = out.flatMap { r in
                r.combined.split(separator: "\n").first(where: { $0.contains("version is") })
                    .map { String($0.split(separator: " ").last ?? "") }
            }
            engines.append(DetectedEngine(kind: .ollama, executable: exe, version: version,
                                          evidence: ["ollama found at \(exe.path)", resolvedNote(exe)].compactMap { $0 }))
        }

        // LM Studio's lms CLI (on PATH after `lms bootstrap`, otherwise inside the app bundle)
        var lmsExes = findExecutables(named: "lms", in: dirs)
        for app in ["/Applications/LM Studio.app", "\(home.path)/Applications/LM Studio.app"] {
            let bundled = URL(fileURLWithPath: app + "/Contents/Resources/app/.webpack/lms")
            if lmsExes.isEmpty, FileManager.default.isExecutableFile(atPath: bundled.path) { lmsExes.append(bundled) }
        }
        for exe in lmsExes {
            var ev = ["lms CLI found at \(exe.path)"]
            var version: String?
            for app in ["/Applications/LM Studio.app", "\(home.path)/Applications/LM Studio.app"] {
                if let info = NSDictionary(contentsOfFile: app + "/Contents/Info.plist") {
                    version = info["CFBundleShortVersionString"] as? String
                    ev.append("LM Studio.app \(version ?? "") at \(app)")
                }
            }
            let setUp = ModelScanner.lmStudioIsSetUp
            ev.append(setUp ? "LM Studio home: \(ModelScanner.lmStudioHome.path)"
                            : "LM Studio has not been set up yet (\(ModelScanner.lmStudioHome.path) is missing). Open LM Studio once.")
            engines.append(DetectedEngine(kind: .lmStudio, executable: exe, version: version, evidence: ev,
                                          flavor: setUp ? nil : "not set up — open LM Studio once"))
        }

        // vLLM
        for exe in findExecutables(named: "vllm", in: dirs) {
            let real = exe.resolvingSymlinksInPath().path
            let interpreter = shebangInterpreter(of: exe.resolvingSymlinksInPath())
            let isMetal = real.contains("vllm-metal") || (interpreter?.path.contains("vllm-metal") ?? false)
            var version: String?
            if let py = interpreter {
                version = await moduleVersion(python: py, module: "vllm")
            }
            engines.append(DetectedEngine(kind: .vllm, executable: exe, version: version,
                                          evidence: ["vllm found at \(exe.path)", resolvedNote(exe),
                                                     interpreter.map { "Python: \($0.path)" }].compactMap { $0 },
                                          flavor: isMetal ? "vllm-metal (MLX backend)" : nil))
        }

        // MLX-LM / MLX-VLM: console scripts first, then Python interpreters that have the modules.
        var mlxFoundVia: [EngineKind: Set<String>] = [:]
        for (kind, script, module) in [(EngineKind.mlxLM, "mlx_lm.server", "mlx_lm"), (.mlxVLM, "mlx_vlm.server", "mlx_vlm")] {
            for exe in findExecutables(named: script, in: dirs) {
                let interpreter = shebangInterpreter(of: exe.resolvingSymlinksInPath())
                let version = await interpreter.asyncMap { await moduleVersion(python: $0, module: module) } ?? nil
                engines.append(DetectedEngine(kind: kind, executable: exe, version: version,
                                              evidence: ["\(script) found at \(exe.path)",
                                                         interpreter.map { "Python: \($0.path)" }].compactMap { $0 }))
                if let interpreter { mlxFoundVia[kind, default: []].insert(interpreter.resolvingSymlinksInPath().path) }
            }
        }
        for python in findExecutables(named: "python3", in: dirs) {
            let realPython = python.resolvingSymlinksInPath().path
            guard let result = await Shell.run(python, ["-c",
                "import importlib.util as u;print(','.join(m for m in ('mlx_lm','mlx_vlm') if u.find_spec(m)))"], timeout: 10),
                  result.succeeded else { continue }
            let modules = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ",").map(String.init)
            for module in modules {
                let kind: EngineKind = module == "mlx_lm" ? .mlxLM : .mlxVLM
                if mlxFoundVia[kind]?.contains(realPython) == true { continue }
                mlxFoundVia[kind, default: []].insert(realPython)
                let version = await moduleVersion(python: python, module: module)
                engines.append(DetectedEngine(kind: kind, executable: python, baseArguments: ["-m", "\(module).server"],
                                              version: version,
                                              evidence: ["Python module \(module) importable from \(python.path)"]))
            }
        }
        return engines
    }

    private static func resolvedNote(_ url: URL) -> String? {
        let real = url.resolvingSymlinksInPath()
        return real.path == url.path ? nil : "→ \(real.path)"
    }

    @concurrent
    static func moduleVersion(python: URL, module: String) async -> String? {
        let code = "import importlib.metadata as m\nfor n in ('\(module.replacingOccurrences(of: "_", with: "-"))','\(module)'):\n  try:\n    print(m.version(n)); break\n  except Exception: pass"
        guard let r = await Shell.run(python, ["-c", code], timeout: 10), r.succeeded else { return nil }
        let v = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty ? nil : v
    }
}

extension Optional {
    nonisolated func asyncMap<T>(_ transform: (Wrapped) async -> T) async -> T? {
        switch self {
        case .some(let value): return await transform(value)
        case .none: return nil
        }
    }
}
