import SwiftUI

struct ServersView: View {
    @Environment(AppState.self) private var state
    @State private var selected: ServerInstance.ID?

    var body: some View {
        HSplitView {
            List(selection: $selected) {
                let ours = state.servers.servers.filter { !$0.isExternal }
                let external = state.servers.servers.filter(\.isExternal)
                Section("Started by LLM Director") {
                    if ours.isEmpty { Text("None yet — launch a model from the Library.").foregroundStyle(.secondary) }
                    ForEach(ours) { ServerRow(server: $0).tag($0.id) }
                }
                Section("Detected on this Mac") {
                    if external.isEmpty { Text("No other servers on common ports.").foregroundStyle(.secondary) }
                    ForEach(external) { ServerRow(server: $0).tag($0.id) }
                }
            }
            .frame(minWidth: 300, idealWidth: 340)

            Group {
                if let id = selected, let server = state.servers.servers.first(where: { $0.id == id }) {
                    ServerDetailView(server: server)
                } else {
                    EmptyStateView(title: "Select a server", symbol: "server.rack",
                                   message: "See its model, settings, logs and the URL to use from OpenCode.")
                }
            }
            .frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Servers")
        .toolbar {
            Button { Task { await state.servers.refreshExternal() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                .help("Look for servers running on common ports")
        }
        .task {
            if selected == nil { selected = state.servers.servers.first?.id }
            await state.servers.refreshExternal()
        }
    }
}

struct ServerRow: View {
    var server: ServerInstance
    var body: some View {
        HStack {
            StatusDot(status: server.status)
            VStack(alignment: .leading) {
                Text(server.modelName).lineLimit(1).truncationMode(.middle)
                Text(verbatim: "\(server.engine.displayName) · :\(String(server.port)) · \(server.status.label)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

struct ServerDetailView: View {
    @Environment(AppState.self) private var state
    var server: ServerInstance
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                StatusDot(status: server.status)
                Text(server.modelName).font(.title2.bold()).lineLimit(1).truncationMode(.middle)
                Spacer()
                if server.isAlive && !server.isExternal {
                    Button(role: .destructive) { Task { await state.stop(server) } } label: { Label("Stop", systemImage: "stop.fill") }
                } else if !server.isExternal {
                    if let id = server.modelID, let model = state.models.first(where: { $0.id == id }) {
                        Button { Task { state.servers.remove(server); await state.launch(model, settings: server.settings) } } label: {
                            Label("Restart", systemImage: "arrow.clockwise")
                        }
                    }
                    Button("Remove") { state.servers.remove(server) }
                }
            }
            if case .failed(let msg) = server.status {
                Text(msg).font(.callout).foregroundStyle(.red).textSelection(.enabled).lineLimit(6)
            } else if case .starting(let msg) = server.status {
                HStack { ProgressView().controlSize(.small); Text(msg) }
            }

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                GridRow { Text("Engine").foregroundStyle(.secondary); Text(server.engine.displayName) }
                GridRow {
                    Text("Base URL").foregroundStyle(.secondary)
                    CopyableCode(text: server.baseURL)
                }
                GridRow {
                    Text("Model ID").foregroundStyle(.secondary)
                    CopyableCode(text: server.apiModelID.isEmpty ? "(none loaded)" : server.apiModelID)
                }
                if !server.isExternal {
                    GridRow { Text("Bind").foregroundStyle(.secondary); Text(verbatim: "\(server.settings.host):\(String(server.port))") }
                    GridRow { Text("Context").foregroundStyle(.secondary); Text(server.settings.contextLength.map { "\($0) tokens" } ?? "engine default") }
                    GridRow { Text("Started").foregroundStyle(.secondary); Text("\(server.startedAt, style: .relative) ago") }
                } else if server.externalModels.count > 1 {
                    GridRow { Text("Models").foregroundStyle(.secondary); Text(server.externalModels.joined(separator: ", ")).lineLimit(3) }
                }
            }

            if server.status == .running && !server.apiModelID.isEmpty {
                HStack {
                    Button {
                        do {
                            let r = try OpenCodeIntegration.write(state.endpoint(for: server), setDefault: true)
                            message = "Wrote \(r.config.path)" + (r.backup.map { " (backup: \($0.lastPathComponent))" } ?? "")
                        } catch { message = error.localizedDescription }
                    } label: { Label("Use in OpenCode", systemImage: "chevron.left.forwardslash.chevron.right") }
                    .help("Adds this server to ~/.config/opencode/opencode.json and makes it the default model")
                    Button("Copy OpenCode Config") { copyToPasteboard(OpenCodeIntegration.snippet(for: state.endpoint(for: server))) }
                    Button("Connection Details…") { state.selection = .connect }
                }
                if let message { Text(message).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
            }

            if !server.commandLine.isEmpty {
                CopyableCode(text: server.commandLine, title: "Command")
            }
            if !server.isExternal {
                Text("Log").font(.caption).foregroundStyle(.secondary)
                LogView(text: server.log)
            } else {
                Spacer()
            }
        }
        .padding(20)
    }
}

struct LogView: View {
    var text: String
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(text.isEmpty ? " " : text)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                Color.clear.frame(height: 1).id("bottom")
            }
            .background(.black.opacity(0.85))
            .foregroundStyle(.white)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .onChange(of: text) { proxy.scrollTo("bottom") }
            .onAppear { proxy.scrollTo("bottom") }
        }
    }
}
