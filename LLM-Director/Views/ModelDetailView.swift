import SwiftUI

struct ModelDetailView: View {
    @Environment(AppState.self) private var state
    var model: LocalModel
    @State private var launchEngine: EngineKind?
    @State private var showLaunch = false
    @State private var confirmDelete = false
    @State private var expandedEngine: EngineKind?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                runSection
                compatibilitySection
                locationSection
                filesSection
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(isPresented: $showLaunch) {
            if let kind = launchEngine {
                LaunchSheet(model: model, initialEngine: kind)
            }
        }
        .confirmationDialog("Delete \(model.name)?", isPresented: $confirmDelete) {
            Button(model.source == .ollama ? "Remove with ollama rm" : "Move to Trash", role: .destructive) {
                Task { await state.delete(model) }
            }
        } message: {
            Text(model.source == .ollama
                 ? "Runs `ollama rm \(model.ollamaTag ?? "")`. Blobs shared with other Ollama models are kept."
                 : "Moves \(model.containerURL.path) (\(Format.bytes(model.sizeBytes))) to the Trash.")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(model.name).font(.title2.bold()).textSelection(.enabled)
                Spacer()
                Button { state.toggleFavorite(model) } label: {
                    Image(systemName: state.favorites.contains(model.id) ? "star.fill" : "star")
                        .foregroundStyle(state.favorites.contains(model.id) ? .yellow : .secondary)
                }
                .buttonStyle(.borderless)
                .help("Favorite")
                Button(role: .destructive) { confirmDelete = true } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
                    .help("Delete model")
            }
            HStack(spacing: 6) {
                Pill(text: model.source.rawValue)
                Pill(text: model.format.rawValue, color: .accentColor)
                if let q = model.traits.quantization { Pill(text: q) }
                if let a = model.traits.architecture { Pill(text: a) }
                if model.traits.isVision { Pill(text: "Vision", color: .purple) }
                Text(Format.bytes(model.sizeBytes)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            ForEach(model.notes, id: \.self) { note in
                Label(note, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var runSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                let options = state.launchableEngines(for: model)
                if options.isEmpty {
                    Label("No installed engine can run this model. See the compatibility list below for what to install.",
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                } else {
                    HStack {
                        Picker("Engine", selection: Binding(get: { launchEngine ?? state.defaultEngine(for: model) ?? options[0] },
                                                            set: { launchEngine = $0 })) {
                            ForEach(options) { kind in
                                Text("\(kind.displayName) — \(state.compatibility(model.traits, kind).level.label)").tag(kind)
                            }
                        }
                        .frame(maxWidth: 320)
                        Button {
                            launchEngine = launchEngine ?? state.defaultEngine(for: model) ?? options[0]
                            showLaunch = true
                        } label: {
                            Label("Launch Server…", systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    if options.count > 1 {
                        Text("This model runs on \(options.count) installed engines — choose one above.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                ForEach(state.servers(for: model)) { server in
                    HStack {
                        StatusDot(status: server.status)
                        Text("\(server.engine.displayName) · \(server.status.label)")
                        CopyableCode(text: server.baseURL)
                        Button("Stop") { Task { await state.stop(server) } }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Label("Run", systemImage: "play.circle")
        }
    }

    private var compatibilitySection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(EngineKind.allCases) { kind in
                    let c = state.compatibility(model.traits, kind)
                    let installed = state.engine(kind) != nil
                    DisclosureGroup(isExpanded: Binding(get: { expandedEngine == kind }, set: { expandedEngine = $0 ? kind : nil })) {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(c.reasons, id: \.self) { r in
                                Label(r, systemImage: "doc.text.magnifyingglass").font(.callout)
                            }
                            if let e = state.engine(kind) {
                                Label("Engine: \(e.executable.path)\(e.version.map { " (\($0))" } ?? "")", systemImage: "terminal")
                                    .font(.caption).foregroundStyle(.secondary)
                            } else {
                                Label("Not installed — \(kind.installHint)", systemImage: "arrow.down.app")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.leading, 18).padding(.vertical, 4)
                        .textSelection(.enabled)
                    } label: {
                        HStack {
                            Image(systemName: kind.symbol).frame(width: 18)
                            Text(kind.displayName).frame(width: 90, alignment: .leading)
                            CompatibilityBadge(level: c.level)
                            Spacer()
                            Text(installed ? "Installed" : "Not installed")
                                .font(.caption)
                                .foregroundStyle(installed ? .green : .secondary)
                        }
                    }
                    .padding(.vertical, 4)
                    if kind != EngineKind.allCases.last { Divider() }
                }
            }
        } label: {
            Label("Engine compatibility (expand for evidence)", systemImage: "checklist")
        }
    }

    private var locationSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                CopyableCode(text: model.loadURL.path, title: "Load path (what engines receive)")
                if model.containerURL != model.loadURL {
                    CopyableCode(text: model.containerURL.path, title: "Container")
                }
                if let mm = model.mmprojFile { CopyableCode(text: mm.path, title: "Vision projector (mmproj)") }
                if let repo = model.repoID, model.source == .huggingFaceCache {
                    Link("View \(repo) on Hugging Face", destination: URL(string: "https://huggingface.co/\(repo)")!)
                }
                Button("Show in Finder") { state.reveal(model.containerURL) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Label("Location", systemImage: "folder")
        }
    }

    private var filesSection: some View {
        GroupBox {
            DisclosureGroup("\(model.files.count) files · \(Format.bytes(model.sizeBytes)) on disk") {
                if model.ggufVariants.count > 1 {
                    VStack(alignment: .leading) {
                        Text("GGUF quantizations").font(.caption.bold())
                        ForEach(model.ggufVariants) { v in
                            HStack {
                                Pill(text: v.label, color: .accentColor)
                                Text(v.firstFile.lastPathComponent).font(.caption).lineLimit(1)
                                if v.shardCount > 1 { Text("\(v.shardCount) shards").font(.caption2).foregroundStyle(.secondary) }
                                Spacer()
                                Text(Format.bytes(v.size)).font(.caption.monospacedDigit())
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                ForEach(model.files) { f in
                    HStack {
                        Text(f.name).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(Format.bytes(f.size)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
        } label: {
            Label("Files", systemImage: "doc.on.doc")
        }
    }
}

// MARK: - Launch sheet

struct LaunchSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    var model: LocalModel
    @State private var settings: LaunchSettings
    @State private var useCustomContext = false

    static let contextPresets = [4096, 8192, 16384, 32768, 65536, 131072, 262144]

    init(model: LocalModel, initialEngine: EngineKind) {
        self.model = model
        _settings = State(initialValue: LaunchSettings(engine: initialEngine, port: initialEngine.conventionalPort))
    }

    var body: some View {
        let options = state.launchableEngines(for: model)
        VStack(alignment: .leading, spacing: 0) {
            Text("Launch \(model.name)").font(.headline).padding()
            Form {
                Picker("Engine", selection: $settings.engine) {
                    ForEach(options) { kind in
                        Text("\(kind.displayName) (\(state.compatibility(model.traits, kind).level.label))").tag(kind)
                    }
                }
                .onChange(of: settings.engine) { _, kind in
                    let fresh = state.defaultSettings(for: model, engine: kind)
                    settings.port = fresh.port
                }
                let comp = state.compatibility(model.traits, settings.engine)
                if comp.level == .likely {
                    Label(comp.reasons.joined(separator: " "), systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }

                if model.ggufVariants.count > 1 && [.llamaCpp, .ollama, .lmStudio].contains(settings.engine) {
                    Picker("Quantization", selection: Binding(get: { settings.ggufPath ?? model.ggufVariants[0].firstFile.path },
                                                              set: { settings.ggufPath = $0 })) {
                        ForEach(model.ggufVariants) { v in
                            Text("\(v.label) — \(Format.bytes(v.size))").tag(v.firstFile.path)
                        }
                    }
                }

                TextField("Port", value: $settings.port, format: .number.grouping(.never))
                if settings.engine.isSharedDaemon {
                    Text("\(settings.engine.displayName) serves all its models on one port; the default is \(settings.engine.conventionalPort).")
                        .font(.caption).foregroundStyle(.secondary)
                } else if !Shell.isPortFree(settings.port) {
                    Label("Port \(settings.port) is in use.", systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.caption)
                }

                Picker("Context length", selection: Binding(get: { settings.contextLength ?? 0 }, set: { settings.contextLength = $0 == 0 ? nil : $0 })) {
                    Text("Engine default").tag(0)
                    ForEach(Self.contextPresets, id: \.self) { Text("\($0 / 1024)K tokens").tag($0) }
                }
                if settings.engine == .mlxLM {
                    Text("mlx-lm sizes its cache dynamically; this value is only used for the OpenCode limit.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                if settings.engine == .llamaCpp {
                    TextField("GPU layers (-ngl)", value: $settings.gpuLayers, format: .number)
                    if model.mmprojFile != nil {
                        Toggle("Enable image input (load mmproj)", isOn: $settings.useMMProj)
                    }
                }

                Toggle("Allow connections from other devices (bind 0.0.0.0)", isOn: $settings.allowLAN)
                if [.llamaCpp, .mlxVLM, .vllm].contains(settings.engine) {
                    TextField("API key (optional)", text: $settings.apiKey)
                }
                if settings.engine != .ollama {
                    TextField("Extra arguments", text: $settings.extraArguments, prompt: Text(extraPrompt))
                        .font(.system(.body, design: .monospaced))
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Launch") {
                    let s = settings
                    dismiss()
                    Task { await state.launch(model, settings: s) }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!state.compatibility(model.traits, settings.engine).canLaunch)
            }
            .padding()
        }
        .frame(width: 520)
        .onAppear {
            settings = state.defaultSettings(for: model, engine: settings.engine)
        }
    }

    private var extraPrompt: String {
        switch settings.engine {
        case .llamaCpp: "e.g. --flash-attn on -ctk q8_0 -ctv q8_0"
        case .mlxLM: "e.g. --chat-template-args '{\"enable_thinking\":false}'"
        case .mlxVLM: "e.g. --kv-bits 8"
        case .vllm: "e.g. --enable-auto-tool-choice --tool-call-parser hermes"
        case .lmStudio: "e.g. --gpu max"
        case .ollama: ""
        }
    }
}
