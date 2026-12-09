import Foundation
import Observation
import AppKit

enum SidebarItem: String, Hashable, CaseIterable, Identifiable {
    case library, discover, downloads, servers, engines, connect
    var id: String { rawValue }
    var title: String {
        switch self {
        case .library: "Library"
        case .discover: "Discover"
        case .downloads: "Downloads"
        case .servers: "Servers"
        case .engines: "Engines"
        case .connect: "Connect Apps"
        }
    }
    var symbol: String {
        switch self {
        case .library: "books.vertical"
        case .discover: "magnifyingglass"
        case .downloads: "arrow.down.circle"
        case .servers: "server.rack"
        case .engines: "gearshape.2"
        case .connect: "link"
        }
    }
}

@Observable
final class AppState {
    var selection: SidebarItem? = .library
    var engines: [DetectedEngine] = []
    var models: [LocalModel] = []
    var isScanningEngines = false
    var isScanningModels = false
    var lastError: String?

    /// Hugging Face account behind the active token (nil = not signed in or not checked yet).
    var hfAccount: HFAccount?
    var hfTokenSource: TokenSource?
    var hfAccountError: String?

    let servers = ServerManager()
    let downloads = DownloadManager()

    var favorites: Set<String> {
        didSet { UserDefaults.standard.set(Array(favorites), forKey: "favorites") }
    }
    var customFolders: [URL] {
        didSet { UserDefaults.standard.set(customFolders.map(\.path), forKey: "customFolders") }
    }
    /// Which installation to use when an engine is installed more than once (DetectedEngine.id per kind).
    var preferredInstallation: [EngineKind: String] {
        didSet {
            UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: preferredInstallation.map { ($0.key.rawValue, $0.value) }),
                                      forKey: "preferredInstallation")
        }
    }
    /// Remembered engine choice per model id.
    var preferredEngine: [String: EngineKind] {
        didSet {
            UserDefaults.standard.set(preferredEngine.mapValues(\.rawValue), forKey: "preferredEngine")
        }
    }

    init() {
        let d = UserDefaults.standard
        favorites = Set((d.stringArray(forKey: "favorites") ?? []).map(ModelScanner.migrateLegacyID))
        customFolders = (d.stringArray(forKey: "customFolders") ?? []).map { URL(fileURLWithPath: $0) }
        preferredEngine = Dictionary((d.dictionary(forKey: "preferredEngine") as? [String: String] ?? [:])
            .compactMapValues(EngineKind.init(rawValue:))
            .map { (ModelScanner.migrateLegacyID($0.key), $0.value) }, uniquingKeysWith: { _, new in new })
        preferredInstallation = Dictionary(uniqueKeysWithValues:
            (d.dictionary(forKey: "preferredInstallation") as? [String: String] ?? [:])
                .compactMap { k, v in EngineKind(rawValue: k).map { ($0, v) } })
        downloads.onJobCompleted = { [weak self] in
            Task { await self?.refreshModels() }
        }
    }

    func refreshAll() async {
        async let e: Void = refreshEngines()
        async let m: Void = refreshModels()
        async let h: Void = refreshHFAccount()
        _ = await (e, m, h)
        await servers.refreshExternal()
    }

    func refreshEngines() async {
        isScanningEngines = true
        engines = await EngineDiscovery.discover()
        isScanningEngines = false
    }

    func refreshModels() async {
        isScanningModels = true
        models = await ModelScanner.scanAll(customFolders: customFolders)
        isScanningModels = false
    }

    // MARK: Hugging Face account

    func refreshHFAccount() async {
        hfTokenSource = Keychain.activeToken?.source
        guard hfTokenSource != nil else { hfAccount = nil; hfAccountError = nil; return }
        do {
            hfAccount = try await HuggingFaceClient.whoami()
            hfAccountError = nil
        } catch {
            hfAccount = nil
            hfAccountError = error.localizedDescription
        }
    }

    /// Verifies a token with Hugging Face and stores it in the Keychain only if it works.
    func signInToHuggingFace(token: String) async throws {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try await HuggingFaceClient.whoami(token: trimmed)
        Keychain.setHuggingFaceToken(trimmed)
        await refreshHFAccount()
    }

    func signOutOfHuggingFace() async {
        Keychain.setHuggingFaceToken(nil)
        await refreshHFAccount()
    }

    // MARK: Engines & compatibility

    /// The installation used for launches: the user's choice, else the first one found.
    func engine(_ kind: EngineKind) -> DetectedEngine? {
        let all = installations(kind)
        return all.first { $0.id == preferredInstallation[kind] } ?? all.first
    }
    func installations(_ kind: EngineKind) -> [DetectedEngine] { engines.filter { $0.kind == kind } }

    func useInstallation(_ engine: DetectedEngine) {
        preferredInstallation[engine.kind] = engine.id
    }

    func compatibility(_ traits: ModelTraits, _ kind: EngineKind) -> Compatibility {
        CompatibilityRules.evaluate(traits, for: kind, engine: engine(kind))
    }

    /// Installed engines that can launch this model, best match first.
    func launchableEngines(for model: LocalModel) -> [EngineKind] {
        EngineKind.allCases
            .filter { engine($0) != nil }
            .map { ($0, compatibility(model.traits, $0).level) }
            .filter { $0.1 >= .likely }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
    }

    func defaultEngine(for model: LocalModel) -> EngineKind? {
        let options = launchableEngines(for: model)
        if let pref = preferredEngine[model.id], options.contains(pref) { return pref }
        return options.first
    }

    func defaultSettings(for model: LocalModel, engine kind: EngineKind) -> LaunchSettings {
        let used = Set(servers.running.map(\.port))
        let port = kind.isSharedDaemon ? kind.conventionalPort : Shell.firstFreePort(startingAt: kind.conventionalPort, excluding: used)
        var s = LaunchSettings(engine: kind, port: port)
        s.ggufPath = model.ggufVariants.first?.firstFile.path
        return s
    }

    func servers(for model: LocalModel) -> [ServerInstance] {
        servers.servers.filter { $0.modelID == model.id && $0.isAlive }
    }

    func launch(_ model: LocalModel, settings: LaunchSettings) async {
        guard let engine = engine(settings.engine) else { return }
        preferredEngine[model.id] = settings.engine
        selection = .servers
        await servers.launch(model: model, engine: engine, settings: settings)
    }

    func stop(_ server: ServerInstance) async {
        await servers.stop(server, engines: engines)
    }

    // MARK: Organizing

    func toggleFavorite(_ model: LocalModel) {
        if favorites.contains(model.id) { favorites.remove(model.id) } else { favorites.insert(model.id) }
    }

    func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// Removes a model. Files go to the Trash; Ollama models are removed with `ollama rm`.
    func delete(_ model: LocalModel) async {
        do {
            switch model.source {
            case .ollama:
                guard let tag = model.ollamaTag, let ollama = engine(.ollama) else {
                    throw HFError(message: "Ollama is not installed, cannot remove \(model.name).")
                }
                let r = await Shell.run(ollama.executable, ["rm", tag], timeout: 60)
                if r?.succeeded != true { throw HFError(message: "ollama rm failed: \(r?.combined ?? "")") }
            default:
                try FileManager.default.trashItem(at: model.containerURL, resultingItemURL: nil)
            }
        } catch {
            lastError = error.localizedDescription
        }
        await refreshModels()
    }

    func addCustomFolder(_ url: URL) {
        guard !customFolders.contains(url) else { return }
        customFolders.append(url)
        Task { await refreshModels() }
    }

    func removeCustomFolder(_ url: URL) {
        customFolders.removeAll { $0 == url }
        Task { await refreshModels() }
    }

    // MARK: Integration

    func endpoint(for server: ServerInstance) -> OpenCodeIntegration.Endpoint {
        OpenCodeIntegration.Endpoint(baseURL: server.baseURL, modelID: server.apiModelID,
                                     displayName: "\(server.modelName) (\(server.engine.displayName))",
                                     contextLength: server.settings.contextLength, apiKey: server.settings.apiKey)
    }

    var totalModelBytes: Int64 { models.reduce(0) { $0 + $1.sizeBytes } }
}
