import Foundation

/// Scans the places models usually live on a Mac and describes what it finds.
nonisolated enum ModelScanner {
    static var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    static var huggingFaceHub: URL {
        let env = ProcessInfo.processInfo.environment
        if let cache = env["HF_HUB_CACHE"] { return URL(fileURLWithPath: cache) }
        if let hfHome = env["HF_HOME"] { return URL(fileURLWithPath: hfHome).appendingPathComponent("hub") }
        return home.appendingPathComponent(".cache/huggingface/hub")
    }

    static var ollamaModels: URL {
        if let dir = ProcessInfo.processInfo.environment["OLLAMA_MODELS"] { return URL(fileURLWithPath: dir) }
        return home.appendingPathComponent(".ollama/models")
    }

    /// LM Studio's home folder. LM Studio records a custom location in ~/.lmstudio-home-pointer.
    static var lmStudioHome: URL {
        let pointer = home.appendingPathComponent(".lmstudio-home-pointer")
        if let text = try? String(contentsOf: pointer, encoding: .utf8) {
            let path = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !path.isEmpty { return URL(fileURLWithPath: (path as NSString).expandingTildeInPath) }
        }
        return home.appendingPathComponent(".lmstudio")
    }

    /// True once LM Studio has been opened and has created its home folder.
    static var lmStudioIsSetUp: Bool { isDirectory(lmStudioHome) }

    static var lmStudioModelDirs: [URL] {
        var dirs = [lmStudioHome.appendingPathComponent("models"), home.appendingPathComponent(".cache/lm-studio/models")]
        // LM Studio's "Models Directory" setting can point elsewhere.
        if let settings = readJSON(lmStudioHome.appendingPathComponent("settings.json")),
           let custom = settings["downloadsFolder"] as? String, !custom.isEmpty {
            dirs.insert(URL(fileURLWithPath: (custom as NSString).expandingTildeInPath), at: 0)
        }
        var seen = Set<String>()
        return dirs.filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    @concurrent
    static func scanAll(customFolders: [URL]) async -> [LocalModel] {
        var models: [LocalModel] = []
        models += scanHuggingFaceCache()
        models += scanOllama()
        for dir in lmStudioModelDirs { models += scanLMStudio(root: dir) }
        for folder in customFolders { models += scanCustomFolder(folder) }
        return models.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: Hugging Face cache

    static func scanHuggingFaceCache() -> [LocalModel] {
        let fm = FileManager.default
        guard let repos = try? fm.contentsOfDirectory(at: huggingFaceHub, includingPropertiesForKeys: nil) else { return [] }
        var result: [LocalModel] = []
        for repoDir in repos where repoDir.lastPathComponent.hasPrefix("models--") {
            let repoID = repoDir.lastPathComponent.dropFirst("models--".count).replacingOccurrences(of: "--", with: "/")
            let snapshots = repoDir.appendingPathComponent("snapshots")
            guard let snaps = try? fm.contentsOfDirectory(at: snapshots, includingPropertiesForKeys: [.contentModificationDateKey]),
                  !snaps.isEmpty else { continue }
            // Prefer the revision refs/main points at, else the newest snapshot.
            let mainRef = (try? String(contentsOf: repoDir.appendingPathComponent("refs/main"), encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let snapshot = snaps.first(where: { $0.lastPathComponent == mainRef }) ?? snaps.max { modDate($0) < modDate($1) }!
            guard var model = analyzeDirectory(snapshot, source: .huggingFaceCache, name: repoID) else { continue }
            model.id = stableID(huggingFaceRepo: repoID)
            model.repoID = repoID
            model.containerURL = repoDir
            // Disk usage = unique blobs (snapshots are symlinks).
            model.sizeBytes = directorySize(repoDir.appendingPathComponent("blobs"))
            if let incomplete = try? fm.contentsOfDirectory(atPath: repoDir.appendingPathComponent("blobs").path)
                .filter({ $0.hasSuffix(".incomplete") }), !incomplete.isEmpty {
                model.notes.append("\(incomplete.count) incomplete download(s) in blobs/.")
            }
            if snaps.count > 1 { model.notes.append("\(snaps.count) revisions cached; showing \(snapshot.lastPathComponent.prefix(8)).") }
            result.append(model)
        }
        return result
    }

    // MARK: Ollama

    static func scanOllama() -> [LocalModel] {
        let fm = FileManager.default
        let manifests = ollamaModels.appendingPathComponent("manifests")
        guard let enumerator = fm.enumerator(at: manifests, includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey]) else { return [] }
        var result: [LocalModel] = []
        for case let file as URL in enumerator {
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let rel = file.path.replacingOccurrences(of: manifests.path + "/", with: "").split(separator: "/").map(String.init)
            guard rel.count >= 4 else { continue }
            let (host, namespace, modelName, tag) = (rel[0], rel[1], rel[2...(rel.count - 2)].joined(separator: "/"), rel.last!)
            let display: String
            if host == "registry.ollama.ai" {
                display = (namespace == "library" ? modelName : "\(namespace)/\(modelName)") + ":" + tag
            } else {
                display = "\(host)/\(namespace)/\(modelName):\(tag)"
            }
            guard let data = try? Data(contentsOf: file),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let layers = json["layers"] as? [[String: Any]] else { continue }
            var files: [ModelFile] = []
            var modelBlob: URL?
            var hasProjector = false
            var total: Int64 = 0
            for layer in layers {
                guard let digest = layer["digest"] as? String else { continue }
                let size = (layer["size"] as? NSNumber)?.int64Value ?? 0
                let blob = ollamaModels.appendingPathComponent("blobs/" + digest.replacingOccurrences(of: ":", with: "-"))
                let media = (layer["mediaType"] as? String ?? "").replacingOccurrences(of: "application/vnd.ollama.image.", with: "")
                let present = FileManager.default.fileExists(atPath: blob.path)
                files.append(ModelFile(name: "\(media) · \(digest.prefix(19))…" + (present ? "" : " (missing)"), url: blob, size: present ? size : 0))
                if present { total += size }
                if media == "model" { modelBlob = blob }
                if media == "projector" { hasProjector = true }
            }
            guard let blob = modelBlob else { continue }
            let missing = !FileManager.default.fileExists(atPath: blob.path)
            let isGGUF = !missing && hasGGUFMagic(blob)
            var traits = ModelTraits(format: .ollamaBlob, source: .ollama, isVision: hasProjector,
                                     hasMMProj: hasProjector, ollamaBlobIsGGUF: isGGUF, weightsMissing: missing)
            traits.quantization = nil
            var model = LocalModel(id: "ollama|\(display)", name: display, source: .ollama, traits: traits,
                                   loadURL: blob, containerURL: file, files: files, sizeBytes: total,
                                   ollamaTag: display, modified: modDate(file))
            if isGGUF {
                model.ggufVariants = [GGUFVariant(label: tag, firstFile: blob, shardCount: 1, size: files.first(where: { $0.url == blob })?.size ?? 0)]
            }
            if missing {
                model.notes.append("⚠︎ Weights missing: \(blob.lastPathComponent) is not on disk. Only the manifest remains — run `ollama pull \(display)` or delete it.")
            }
            model.notes.append("Blobs may be shared with other Ollama models; deleting uses `ollama rm`.")
            result.append(model)
        }
        return result
    }

    // MARK: LM Studio

    static func scanLMStudio(root: URL) -> [LocalModel] {
        let fm = FileManager.default
        guard let publishers = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return [] }
        var result: [LocalModel] = []
        for publisher in publishers where isDirectory(publisher) {
            guard let repos = try? fm.contentsOfDirectory(at: publisher, includingPropertiesForKeys: nil) else { continue }
            for repo in repos where isDirectory(repo) {
                let key = "\(publisher.lastPathComponent)/\(repo.lastPathComponent)"
                guard var model = analyzeDirectory(repo, source: .lmStudio, name: key) else { continue }
                model.id = stableID(lmStudioKey: key)
                model.lmStudioKey = key
                model.repoID = key
                result.append(model)
            }
        }
        return result
    }

    // MARK: Stable identifiers

    /// IDs that survive new revisions and re-downloads, so favorites and engine choices stick (issue #14).
    static func stableID(huggingFaceRepo repoID: String) -> String { "hf|\(repoID)" }
    static func stableID(lmStudioKey key: String) -> String { "lmstudio|\(key)" }

    /// Converts IDs saved by 0.1 (which contained the snapshot path) to stable IDs.
    static func migrateLegacyID(_ id: String) -> String {
        let parts = id.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return id }
        let path = parts[1]
        switch parts[0] {
        case ModelSource.huggingFaceCache.rawValue:
            // …/models--org--name/snapshots/<rev>
            guard let repoDir = path.split(separator: "/").first(where: { $0.hasPrefix("models--") }) else { return id }
            let repoID = repoDir.dropFirst("models--".count).replacingOccurrences(of: "--", with: "/")
            return stableID(huggingFaceRepo: repoID)
        case ModelSource.lmStudio.rawValue:
            let comps = path.split(separator: "/")
            guard comps.count >= 2 else { return id }
            return stableID(lmStudioKey: "\(comps[comps.count - 2])/\(comps[comps.count - 1])")
        default:
            return id
        }
    }

    // MARK: Custom folders

    static func scanCustomFolder(_ folder: URL) -> [LocalModel] {
        let fm = FileManager.default
        if let model = analyzeDirectory(folder, source: .customFolder, name: folder.lastPathComponent) {
            return [model]
        }
        guard let children = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        var result: [LocalModel] = []
        for child in children {
            if isDirectory(child) {
                if let m = analyzeDirectory(child, source: .customFolder, name: child.lastPathComponent) { result.append(m) }
                else {
                    // one more level: publisher/model layout
                    for grand in (try? fm.contentsOfDirectory(at: child, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [] where isDirectory(grand) {
                        if let m = analyzeDirectory(grand, source: .customFolder, name: "\(child.lastPathComponent)/\(grand.lastPathComponent)") { result.append(m) }
                    }
                }
            }
        }
        return result
    }

    // MARK: Directory analysis

    /// Inspects a model directory and classifies its weights. Returns nil if it holds no model weights.
    static func analyzeDirectory(_ dir: URL, source: ModelSource, name: String) -> LocalModel? {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return nil }
        var files: [ModelFile] = []
        for case let url as URL in enumerator {
            if enumerator.level > 3 { enumerator.skipDescendants(); continue }
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { continue }
            let real = url.resolvingSymlinksInPath()
            let size = (try? fm.attributesOfItem(atPath: real.path)[.size] as? NSNumber)?.int64Value ?? 0
            let rel = url.path.replacingOccurrences(of: dir.path + "/", with: "")
            files.append(ModelFile(name: rel, url: url, size: size))
        }
        let names = files.map { $0.name.lowercased() }
        let ggufs = files.filter { $0.name.lowercased().hasSuffix(".gguf") && !isMMProj($0.name) }
        let mmproj = files.filter { $0.name.lowercased().hasSuffix(".gguf") && isMMProj($0.name) }
            .sorted { a, b in a.name.lowercased().contains("f16") && !b.name.lowercased().contains("f16") }.first
        let hasSafetensors = names.contains { $0.hasSuffix(".safetensors") }
        let hasBin = names.contains { $0.hasSuffix(".bin") && $0.contains("pytorch_model") }

        let config = readJSON(dir.appendingPathComponent("config.json"))
        let modelType = (config?["model_type"] as? String)
            ?? ((config?["text_config"] as? [String: Any])?["model_type"] as? String)
        let isVisionConfig = config?["vision_config"] != nil || config?["vision_tower"] != nil
            || config?["mm_vision_tower"] != nil || names.contains("preprocessor_config.json")

        var traits: ModelTraits
        var variants: [GGUFVariant] = []
        if !ggufs.isEmpty {
            variants = groupGGUF(ggufs)
            traits = ModelTraits(format: .gguf, source: source, architecture: modelType,
                                 isVision: mmproj != nil || isVisionConfig, hasMMProj: mmproj != nil,
                                 ggufShardCount: variants.first?.shardCount ?? 1,
                                 quantization: variants.count == 1 ? variants[0].label : "\(variants.count) quants")
        } else if hasSafetensors {
            let mlxQuant = config?["quantization"] as? [String: Any]
            // mlx-lm writes a top-level "quantization" block; unquantized MLX repos are recognised by name.
            let isMLX = mlxQuant != nil || name.lowercased().contains("mlx")
            var quant: String?
            if let bits = (mlxQuant?["bits"] ?? (config?["quantization_config"] as? [String: Any])?["bits"]) as? NSNumber {
                quant = "\(bits.intValue)-bit"
            } else if let torch = (config?["torch_dtype"] ?? config?["dtype"]) as? String {
                quant = torch
            }
            traits = ModelTraits(format: isMLX ? .mlx : .safetensors, source: source, architecture: modelType,
                                 isVision: isVisionConfig, quantization: quant)
        } else if hasBin && config != nil {
            traits = ModelTraits(format: .pytorch, source: source, architecture: modelType, isVision: isVisionConfig)
        } else {
            return nil
        }
        let total = files.reduce(Int64(0)) { $0 + $1.size }
        let loadURL = variants.first?.firstFile ?? dir
        return LocalModel(id: "\(source.rawValue)|\(dir.path)", name: name, source: source, traits: traits,
                          loadURL: loadURL, containerURL: dir, files: files.sorted { $0.name < $1.name },
                          sizeBytes: total, ggufVariants: variants, mmprojFile: mmproj?.url, modified: modDate(dir))
    }

    static func isMMProj(_ name: String) -> Bool {
        let n = name.lowercased()
        return n.contains("mmproj") || n.contains("projector")
    }

    /// Groups GGUF files into loadable variants, collapsing `-00001-of-00003` shards.
    static func groupGGUF(_ files: [ModelFile]) -> [GGUFVariant] {
        let shardRegex = /-(\d{5})-of-(\d{5})\.gguf$/
        var groups: [String: [ModelFile]] = [:]
        for f in files {
            let key = f.name.replacing(shardRegex, with: ".gguf")
            groups[key, default: []].append(f)
        }
        return groups.map { key, members in
            let sorted = members.sorted { $0.name < $1.name }
            return GGUFVariant(label: quantLabel(from: key), firstFile: sorted[0].url,
                               shardCount: members.count, size: members.reduce(0) { $0 + $1.size })
        }.sorted { $0.size < $1.size }
    }

    /// Extracts a quantization label like Q4_K_M, IQ3_XXS, BF16, MXFP4 from a filename.
    static func quantLabel(from filename: String) -> String {
        let base = (filename as NSString).lastPathComponent
        let pattern = /(?i)(?:UD-)?(I?Q\d(?:_[0-9A-Z]+)*|BF16|F16|F32|FP16|MXFP4(?:_MOE)?|TQ\d_\d)/
        if let match = base.firstMatch(of: pattern) { return String(match.output.0).uppercased() }
        return (base as NSString).deletingPathExtension
    }

    // MARK: helpers

    static func hasGGUFMagic(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        return (try? h.read(upToCount: 4)) == Data("GGUF".utf8)
    }

    static func readJSON(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    static func modDate(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    static func directorySize(_ dir: URL) -> Int64 {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: dir, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in e {
            let v = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey])
            if v?.isRegularFile == true { total += Int64(v?.totalFileAllocatedSize ?? 0) }
        }
        return total
    }
}
