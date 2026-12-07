import SwiftUI

/// Explains how OpenCode and other OpenAI-compatible clients connect to a running server.
struct ConnectView: View {
    @Environment(AppState.self) private var state
    @State private var selectedServer: ServerInstance.ID?
    @State private var setDefault = true
    @State private var message: String?

    var candidates: [ServerInstance] {
        state.servers.servers.filter { $0.status == .running && !$0.apiModelID.isEmpty }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Every server LLM Director starts speaks the OpenAI Chat Completions API at **http://127.0.0.1:<port>/v1**. Any app that lets you set an \"OpenAI-compatible\" base URL can use it. No API key is needed unless you set one at launch — clients that insist on a key accept any placeholder.")
                    .fixedSize(horizontal: false, vertical: true)

                if candidates.isEmpty {
                    GroupBox {
                        Label("No server is running. Launch a model from the Library first — the configuration below fills in automatically.", systemImage: "info.circle")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    Picker("Server", selection: Binding(get: { selectedServer ?? candidates.first?.id }, set: { selectedServer = $0 })) {
                        ForEach(candidates) { s in
                            Text("\(s.modelName) — \(s.engine.displayName) :\(s.port)").tag(Optional(s.id))
                        }
                    }
                    .frame(maxWidth: 520)
                }

                let server = candidates.first { $0.id == (selectedServer ?? candidates.first?.id) }
                let endpoint = server.map { state.endpoint(for: $0) }
                    ?? OpenCodeIntegration.Endpoint(baseURL: "http://127.0.0.1:8080/v1", modelID: "<model-id>",
                                                    displayName: "Local model", contextLength: 32768, apiKey: "")

                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("OpenCode reads providers from **\(OpenCodeIntegration.globalConfigURL.path)** (global) or **opencode.json** in a project. LLM Director registers a provider called `llm-director` using the `@ai-sdk/openai-compatible` package, so the model appears in OpenCode's `/models` list as `llm-director/\(endpoint.modelID)`.")
                            .fixedSize(horizontal: false, vertical: true)
                        if server != nil {
                            HStack {
                                Button {
                                    do {
                                        let r = try OpenCodeIntegration.write(endpoint, setDefault: setDefault)
                                        message = "Updated \(r.config.path)" + (r.backup.map { ". Backup: \($0.lastPathComponent)" } ?? "")
                                    } catch { message = error.localizedDescription }
                                } label: { Label("Write to OpenCode Config", systemImage: "square.and.pencil") }
                                .buttonStyle(.borderedProminent)
                                Toggle("Make it OpenCode's default model", isOn: $setDefault)
                            }
                            if let message { Text(message).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                        }
                        CopyableCode(text: OpenCodeIntegration.snippet(for: endpoint, setDefault: setDefault), title: "opencode.json")
                        Text("Then start OpenCode in your project and pick the model with `/models`, or run:")
                            .font(.callout)
                        CopyableCode(text: "opencode -m llm-director/\(endpoint.modelID)")
                        Label("The server's port is part of the config. If you relaunch on a different port, press “Write to OpenCode Config” again.", systemImage: "exclamationmark.circle")
                            .font(.caption).foregroundStyle(.secondary)
                        Label("Agentic coding needs tool calling and a large context. llama.cpp is launched with --jinja; for vLLM add --enable-auto-tool-choice --tool-call-parser <parser>; for Ollama the context length you choose is baked into a derived model.", systemImage: "wrench.and.screwdriver")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    Label("OpenCode", systemImage: "chevron.left.forwardslash.chevron.right")
                }

                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        CopyableCode(text: OpenCodeIntegration.curlExample(endpoint), title: "Test with curl")
                        CopyableCode(text: OpenCodeIntegration.environmentExample(endpoint), title: "Environment variables (OpenAI SDKs, Aider, LiteLLM, many CLIs)")
                        Text("Other apps:").font(.callout.bold())
                        VStack(alignment: .leading, spacing: 4) {
                            bullet("Continue / Cline / Roo Code (VS Code)", "provider “OpenAI Compatible”, base URL \(endpoint.baseURL), model \(endpoint.modelID)")
                            bullet("Zed", "settings.json → language_models.openai_compatible with api_url \(endpoint.baseURL)")
                            bullet("Aider", "aider --model openai/\(endpoint.modelID) with the environment variables above")
                            bullet("Python", "OpenAI(base_url=\"\(endpoint.baseURL)\", api_key=\"local\")")
                            bullet("Ollama-native clients", "use http://127.0.0.1:11434 when the server runs on Ollama")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    Label("Other OpenAI-compatible apps", systemImage: "app.connected.to.app.below.fill")
                }
            }
            .padding(20)
            .frame(maxWidth: 900, alignment: .leading)
        }
        .navigationTitle("Connect Apps")
    }

    private func bullet(_ title: String, _ detail: String) -> some View {
        Text("**• \(title):** \(detail)")
            .font(.callout)
            .textSelection(.enabled)
    }
}
