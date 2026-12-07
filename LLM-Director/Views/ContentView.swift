import SwiftUI

struct ContentView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        NavigationSplitView {
            List(selection: $state.selection) {
                ForEach(SidebarItem.allCases) { item in
                    Label(item.title, systemImage: item.symbol)
                        .badge(badge(for: item))
                        .tag(item)
                }
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(state.models.count) models · \(Format.bytes(state.totalModelBytes))")
                    Text("\(Set(state.engines.map(\.kind)).count) engines · \(state.servers.running.count) servers")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
            }
        } detail: {
            switch state.selection ?? .library {
            case .library: LibraryView()
            case .discover: DiscoverView()
            case .downloads: DownloadsView()
            case .servers: ServersView()
            case .engines: EnginesView()
            case .connect: ConnectView()
            }
        }
        .alert("Something went wrong", isPresented: Binding(get: { state.lastError != nil }, set: { if !$0 { state.lastError = nil } })) {
            Button("OK") { state.lastError = nil }
        } message: {
            Text(state.lastError ?? "")
        }
    }

    private func badge(for item: SidebarItem) -> Int {
        switch item {
        case .library: state.models.count
        case .downloads: state.downloads.jobs.filter(\.isActive).count
        case .servers: state.servers.running.count
        default: 0
        }
    }
}
