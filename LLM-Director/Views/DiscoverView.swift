import SwiftUI

struct DiscoverView: View {
    @Environment(AppState.self) private var state
    @State private var query = ""
    @State private var filter: HFFilter = .gguf
    @State private var sort: HFSort = .downloads
    @State private var results: [HFModelSummary] = []
    @State private var selected: HFModelSummary.ID?
    @State private var isLoading = false
    @State private var error: String?

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                VStack(spacing: 6) {
                    TextField("Search Hugging Face (e.g. qwen3 coder)", text: $query)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { Task { await runSearch() } }
                    HStack {
                        Picker("Format", selection: $filter) {
                            ForEach(HFFilter.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        Picker("Sort", selection: $sort) {
                            ForEach(HFSort.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 150)
                    }
                }
                .padding(8)
                Divider()
                List(results, selection: $selected) { item in
                    SearchRow(item: item).tag(item.id)
                }
                .overlay {
                    if isLoading { ProgressView() }
                    else if let error { EmptyStateView(title: "Search failed", symbol: "wifi.exclamationmark", message: error) }
                    else if results.isEmpty { EmptyStateView(title: "Find models", symbol: "magnifyingglass", message: "Search Hugging Face for GGUF or MLX models.") }
                }
            }
            .frame(minWidth: 340, idealWidth: 400)

            Group {
                if let id = selected {
                    RepoDetailView(repoID: id).id(id)
                } else {
                    EmptyStateView(title: "Select a repository", symbol: "shippingbox",
                                   message: "Each downloadable variant is matched against the engines installed on this Mac.")
                }
            }
            .frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Discover")
        .toolbar { ToolbarItem { HFAccountButton() } }
        .onChange(of: filter) { Task { await runSearch() } }
        .onChange(of: sort) { Task { await runSearch() } }
        .task { if results.isEmpty { await runSearch() } }
    }

    private func runSearch() async {
        isLoading = true
        error = nil
        do {
            results = try await HuggingFaceClient.search(query, filter: filter, sort: sort)
        } catch {
            self.error = error.localizedDescription
        }
        isLoading = false
    }
}

struct SearchRow: View {
    @Environment(AppState.self) private var state
    var item: HFModelSummary
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(item.id).font(.body.weight(.medium)).lineLimit(1).truncationMode(.middle)
                if item.isGated { Image(systemName: "lock.fill").font(.caption).foregroundStyle(.orange).help("Gated: requires accepting a license") }
                if state.models.contains(where: { $0.repoID == item.id }) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).help("On this Mac")
                }
            }
            HStack(spacing: 10) {
                Label("\(item.downloads ?? 0)", systemImage: "arrow.down.circle")
                Label("\(item.likes ?? 0)", systemImage: "heart")
                if let p = item.pipeline_tag { Text(p) }
                if let lib = item.library_name { Text(lib) }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

struct RepoDetailView: View {
    @Environment(AppState.self) private var state
    var repoID: String
    @State private var detail: HFModelDetail?
    @State private var variants: [RemoteVariant] = []
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text(repoID).font(.title2.bold()).textSelection(.enabled)
                    Spacer()
                    Link(destination: URL(string: "https://huggingface.co/\(repoID)")!) {
                        Label("Open on Hugging Face", systemImage: "safari")
                    }
                }
                if let detail {
                    HStack(spacing: 6) {
                        if let a = detail.config?.model_type { Pill(text: a) }
                        if let p = detail.pipeline_tag { Pill(text: p, color: p == "image-text-to-text" ? .purple : .secondary) }
                        if let l = detail.library_name { Pill(text: l, color: .accentColor) }
                        if detail.gated?.isGated == true { Pill(text: "Gated", color: .orange) }
                    }
                    if detail.gated?.isGated == true && Keychain.huggingFaceToken == nil {
                        Label("This repo is gated. Accept its license on huggingface.co and add a token in Settings (⌘,).",
                              systemImage: "lock").foregroundStyle(.orange)
                    }
                    if variants.isEmpty {
                        Label("No GGUF, MLX or safetensors weights found in this repository.", systemImage: "questionmark.folder")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(variants) { v in
                        VariantCard(repoID: repoID, revision: detail.sha ?? "main", variant: v)
                    }
                } else if let error {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                } else {
                    ProgressView("Loading file list…")
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task {
            do {
                let d = try await HuggingFaceClient.detail(repoID)
                detail = d
                variants = HuggingFaceClient.variants(for: d)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

struct VariantCard: View {
    @Environment(AppState.self) private var state
    var repoID: String
    var revision: String
    var variant: RemoteVariant
    @State private var showFiles = false

    /// Downloads land in the Hugging Face cache, so judge compatibility from there.
    private var cacheTraits: ModelTraits {
        var t = variant.traits
        t.source = .huggingFaceCache
        return t
    }

    var body: some View {
        let installed = DownloadManager.isInstalled(repoID: repoID, revision: revision, variant: variant)
        let job = state.downloads.jobs.first { $0.repoID == repoID && $0.variant.id == variant.id && $0.isActive }
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Pill(text: variant.label, color: .accentColor)
                    Text(variant.detail).font(.callout).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(Format.bytes(variant.size)).font(.callout.monospacedDigit())
                    if installed {
                        Label("Downloaded", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else if let job {
                        ProgressView(value: job.fraction).frame(width: 80)
                        Button("Cancel") { state.downloads.cancel(job) }
                    } else {
                        Button {
                            state.downloads.enqueue(repoID: repoID, revision: revision, variant: variant)
                        } label: {
                            Label("Download", systemImage: "arrow.down.circle")
                        }
                    }
                }
                // Compatibility of this variant with each engine
                HStack(spacing: 12) {
                    ForEach(EngineKind.allCases) { kind in
                        let c = state.compatibility(cacheTraits, kind)
                        let isInstalled = state.engine(kind) != nil
                        HStack(spacing: 3) {
                            Image(systemName: c.level.symbol).foregroundStyle(c.level.color)
                            Text(kind.displayName)
                                .foregroundStyle(isInstalled ? .primary : .secondary)
                        }
                        .font(.caption)
                        .opacity(isInstalled ? 1 : 0.55)
                        .help("\(kind.displayName): \(c.level.label)\(isInstalled ? "" : " · not installed")\n" + c.reasons.joined(separator: "\n"))
                    }
                }
                DisclosureGroup("Files (\(variant.files.count))", isExpanded: $showFiles) {
                    ForEach(variant.files, id: \.path) { f in
                        HStack {
                            Text(f.path).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(Format.bytes(f.size)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }
                .font(.caption)
            }
        }
    }
}
