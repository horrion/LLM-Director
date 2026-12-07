import SwiftUI

struct LibraryView: View {
    @Environment(AppState.self) private var state
    @State private var selectedID: LocalModel.ID?
    @State private var search = ""
    @State private var sourceFilter: ModelSource?
    @State private var formatFilter: WeightFormat?
    @State private var engineFilter: EngineKind?
    @State private var sort: SortOrder = .name
    @State private var favoritesOnly = false

    enum SortOrder: String, CaseIterable { case name = "Name", size = "Size", modified = "Recently modified" }

    var filtered: [LocalModel] {
        var list = state.models.filter { m in
            (search.isEmpty || m.name.localizedCaseInsensitiveContains(search))
                && (sourceFilter == nil || m.source == sourceFilter)
                && (formatFilter == nil || m.format == formatFilter)
                && (engineFilter == nil || state.compatibility(m.traits, engineFilter!).canLaunch)
                && (!favoritesOnly || state.favorites.contains(m.id))
        }
        switch sort {
        case .name: break
        case .size: list.sort { $0.sizeBytes > $1.sizeBytes }
        case .modified: list.sort { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
        }
        return list
    }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                filterBar
                Divider()
                List(filtered, selection: $selectedID) { model in
                    ModelRow(model: model).tag(model.id)
                }
                .overlay {
                    if state.isScanningModels && state.models.isEmpty {
                        ProgressView("Scanning model folders…")
                    } else if filtered.isEmpty {
                        EmptyStateView(title: "No models", symbol: "tray",
                                       message: state.models.isEmpty ? "No models found in the Hugging Face cache, Ollama, LM Studio or your custom folders. Use Discover to download one." : "Nothing matches the current filters.")
                    }
                }
            }
            .frame(minWidth: 340, idealWidth: 420)

            Group {
                if let id = selectedID, let model = state.models.first(where: { $0.id == id }) {
                    ModelDetailView(model: model)
                } else {
                    EmptyStateView(title: "Select a model", symbol: "cube.box",
                                   message: "See where its files are, which engines can run it, and launch it as a local API server.")
                }
            }
            .frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Library")
        .toolbar {
            ToolbarItem {
                Button { Task { await state.refreshModels() } } label: {
                    if state.isScanningModels { ProgressView().controlSize(.small) } else { Label("Rescan", systemImage: "arrow.clockwise") }
                }
                .help("Rescan model folders")
            }
        }
    }

    private var filterBar: some View {
        VStack(spacing: 6) {
            TextField("Search models", text: $search)
                .textFieldStyle(.roundedBorder)
            HStack {
                Picker("Source", selection: $sourceFilter) {
                    Text("All sources").tag(ModelSource?.none)
                    ForEach(ModelSource.allCases, id: \.self) { Text($0.rawValue).tag(ModelSource?.some($0)) }
                }
                Picker("Format", selection: $formatFilter) {
                    Text("All formats").tag(WeightFormat?.none)
                    ForEach(WeightFormat.allCases, id: \.self) { Text($0.rawValue).tag(WeightFormat?.some($0)) }
                }
            }
            .labelsHidden()
            HStack {
                Picker("Runs on", selection: $engineFilter) {
                    Text("Any engine").tag(EngineKind?.none)
                    ForEach(EngineKind.allCases) { Text("Runs on \($0.displayName)").tag(EngineKind?.some($0)) }
                }
                Picker("Sort", selection: $sort) {
                    ForEach(SortOrder.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Toggle(isOn: $favoritesOnly) { Image(systemName: "star.fill") }
                    .toggleStyle(.button)
                    .help("Favorites only")
            }
            .labelsHidden()
        }
        .padding(8)
    }
}

struct ModelRow: View {
    @Environment(AppState.self) private var state
    var model: LocalModel
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: model.source.symbol).foregroundStyle(.secondary).help(model.source.rawValue)
                Text(model.name).font(.body.weight(.medium)).lineLimit(1).truncationMode(.middle)
                if state.favorites.contains(model.id) { Image(systemName: "star.fill").foregroundStyle(.yellow).font(.caption) }
                Spacer()
                if !state.servers(for: model).isEmpty {
                    Image(systemName: "play.circle.fill").foregroundStyle(.green).help("Running")
                }
                Text(Format.bytes(model.sizeBytes)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            HStack(spacing: 4) {
                Pill(text: model.format.rawValue, color: .accentColor)
                if let q = model.traits.quantization { Pill(text: q) }
                if model.traits.isVision { Pill(text: "Vision", color: .purple) }
                if model.traits.weightsMissing { Pill(text: "Weights missing", color: .red) }
                EngineChips(traits: model.traits)
            }
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button(state.favorites.contains(model.id) ? "Remove from Favorites" : "Add to Favorites") { state.toggleFavorite(model) }
            Button("Show in Finder") { state.reveal(model.containerURL) }
            Button("Copy Path") { copyToPasteboard(model.loadURL.path) }
        }
    }
}
